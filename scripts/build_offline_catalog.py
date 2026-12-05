#!/usr/bin/env python3
"""Open Filmly 离线 SQLite 元数据库（offline_catalog.db）一键构建工具。

支持从三种来源合并生成标准 `catalog_entries` 表（与 Swift/Kotlin `OfflineMetadataCatalog` 100% 对齐）：
1. `--from-filmly-db <path>`：以只读方式从现有 Open Filmly 数据库快照导出已刮削片目（含中文标题、简介、海报、评分）；
2. `--from-tmdb-exports <dir>`：导入 TMDB 官方每日公开 ID 导出（`movie_ids_*.json.gz` / `tv_series_ids_*.json.gz`），按热度保留 Top N；
3. `--from-jsonl <path>`：导入社区公开 JSONL 元数据文件（每行包含 `tmdb_id`/`id`, `media_type`, `title`, `original_title`, `year`, `overview`, `poster_path`, `rating`, `genres`）。

示例：
    python3 scripts/build_offline_catalog.py \
        --output offline_catalog.db \
        --from-filmly-db /tmp/open_filmly_snapshot.db \
        --from-tmdb-exports ~/Downloads/tmdb-exports \
        --top-n 50000
"""

import argparse
import gzip
import json
import os
import re
import sqlite3
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple


SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS catalog_entries (
    tmdb_id INTEGER NOT NULL,
    media_type TEXT NOT NULL,
    title TEXT NOT NULL,
    original_title TEXT NOT NULL DEFAULT '',
    normalized_title TEXT NOT NULL DEFAULT '',
    year TEXT NOT NULL DEFAULT '',
    overview TEXT NOT NULL DEFAULT '',
    poster_path TEXT,
    backdrop_path TEXT,
    rating TEXT,
    genres_json TEXT NOT NULL DEFAULT '[]',
    popularity REAL NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (tmdb_id, media_type)
);
CREATE INDEX IF NOT EXISTS idx_catalog_norm_title ON catalog_entries(normalized_title);
CREATE INDEX IF NOT EXISTS idx_catalog_title ON catalog_entries(title);
CREATE INDEX IF NOT EXISTS idx_catalog_orig_title ON catalog_entries(original_title);
"""

UPSERT_SQL = """
INSERT INTO catalog_entries (
    tmdb_id, media_type, title, original_title, normalized_title,
    year, overview, poster_path, backdrop_path, rating, genres_json, popularity, updated_at
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(tmdb_id, media_type) DO UPDATE SET
    title = CASE WHEN excluded.title != '' THEN excluded.title ELSE catalog_entries.title END,
    original_title = CASE WHEN excluded.original_title != '' THEN excluded.original_title ELSE catalog_entries.original_title END,
    normalized_title = CASE WHEN excluded.normalized_title != '' THEN excluded.normalized_title ELSE catalog_entries.normalized_title END,
    year = CASE WHEN excluded.year != '' THEN excluded.year ELSE catalog_entries.year END,
    overview = CASE WHEN excluded.overview != '' THEN excluded.overview ELSE catalog_entries.overview END,
    poster_path = COALESCE(NULLIF(excluded.poster_path, ''), catalog_entries.poster_path),
    backdrop_path = COALESCE(NULLIF(excluded.backdrop_path, ''), catalog_entries.backdrop_path),
    rating = COALESCE(NULLIF(excluded.rating, ''), catalog_entries.rating),
    genres_json = CASE WHEN excluded.genres_json != '[]' THEN excluded.genres_json ELSE catalog_entries.genres_json END,
    popularity = MAX(catalog_entries.popularity, excluded.popularity),
    updated_at = excluded.updated_at;
"""


def normalize_title(raw: str) -> str:
    lower = (raw or "").strip().lower()
    stripped = re.sub(r"[^\w\u4e00-\u9fff]+", "", lower)
    return stripped or lower


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def import_from_filmly_db(conn: sqlite3.Connection, source_db: Path) -> int:
    # 使用 SQLite 只读 URI，绝不修改或加锁原数据库
    uri = f"file:{source_db.resolve()}?mode=ro"
    src = sqlite3.connect(uri, uri=True)
    src.row_factory = sqlite3.Row
    count = 0
    ts = now_iso()
    rows_to_insert: List[Tuple[Any, ...]] = []
    try:
        for row in src.execute("SELECT title, year, type, poster_path, rating, details FROM media"):
            details_raw = row["details"] or ""
            details: Dict[str, Any] = {}
            if details_raw:
                try:
                    details = json.loads(details_raw)
                except Exception:
                    details = {}
            tmdb_id = details.get("tmdbId") or details.get("tmdb_id")
            if not tmdb_id:
                continue
            try:
                tmdb_id_int = int(tmdb_id)
            except Exception:
                continue
            title = (row["title"] or "").strip()
            if not title:
                continue
            media_type = (row["type"] or "movie").strip().lower()
            if media_type not in ("movie", "tv"):
                media_type = "movie"
            year = str(row["year"] or "")[:4]
            overview = str(details.get("overview") or "")
            poster = row["poster_path"] or None
            backdrop = details.get("backdropPath") or details.get("backdrop_path") or None
            rating = str(row["rating"]) if row["rating"] else None
            genres = details.get("genres") if isinstance(details.get("genres"), list) else []
            genres_json = json.dumps([str(g) for g in genres], ensure_ascii=False)
            rows_to_insert.append((
                tmdb_id_int, media_type, title, "", normalize_title(title),
                year, overview, poster, backdrop, rating, genres_json, 100.0, ts
            ))
            count += 1
    finally:
        src.close()

    with conn:
        conn.executemany(UPSERT_SQL, rows_to_insert)
    return count


def import_from_tmdb_exports(conn: sqlite3.Connection, export_dir: Path, top_n: int) -> int:
    total = 0
    ts = now_iso()
    for pattern, media_type in (("movie_ids_*.json.gz", "movie"), ("tv_series_ids_*.json.gz", "tv")):
        files = sorted(export_dir.glob(pattern))
        if not files:
            continue
        latest = files[-1]
        candidates: List[Tuple[float, int, str]] = []
        with gzip.open(latest, "rt", encoding="utf-8", errors="ignore") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    obj = json.loads(line)
                except Exception:
                    continue
                if obj.get("adult"):
                    continue
                item_id = obj.get("id")
                orig = (obj.get("original_title") or obj.get("original_name") or "").strip()
                pop = float(obj.get("popularity") or 0.0)
                if item_id and orig:
                    candidates.append((pop, int(item_id), orig))
        candidates.sort(key=lambda x: x[0], reverse=True)
        selected = candidates[:top_n]
        batch = [
            (item_id, media_type, orig, orig, normalize_title(orig), "", "", None, None, None, "[]", pop, ts)
            for pop, item_id, orig in selected
        ]
        with conn:
            conn.executemany(UPSERT_SQL, batch)
        total += len(batch)
    return total


def import_from_jsonl(conn: sqlite3.Connection, jsonl_path: Path) -> int:
    ts = now_iso()
    opener = gzip.open if jsonl_path.suffix == ".gz" else open
    batch: List[Tuple[Any, ...]] = []
    with opener(jsonl_path, "rt", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            obj = json.loads(line)
            tmdb_id = obj.get("tmdb_id") or obj.get("id")
            title = (obj.get("title") or obj.get("name") or obj.get("original_title") or "").strip()
            if not tmdb_id or not title:
                continue
            media_type = (obj.get("media_type") or obj.get("type") or "movie").lower()
            if media_type not in ("movie", "tv"):
                media_type = "movie"
            orig = (obj.get("original_title") or obj.get("original_name") or "").strip()
            year = str(obj.get("year") or obj.get("release_date") or "")[:4]
            overview = str(obj.get("overview") or "")
            poster = obj.get("poster_path") or None
            backdrop = obj.get("backdrop_path") or None
            rating = str(obj["rating"]) if obj.get("rating") is not None else None
            genres = obj.get("genres") if isinstance(obj.get("genres"), list) else []
            pop = float(obj.get("popularity") or 0.0)
            batch.append((
                int(tmdb_id), media_type, title, orig, normalize_title(title),
                year, overview, poster, backdrop, rating, json.dumps(genres, ensure_ascii=False), pop, ts
            ))
    with conn:
        conn.executemany(UPSERT_SQL, batch)
    return len(batch)


def main() -> None:
    parser = argparse.ArgumentParser(description="构建 Open Filmly 离线影视元数据库 (offline_catalog.db)")
    parser.add_argument("--output", required=True, help="输出 SQLite 文件路径，如 offline_catalog.db")
    parser.add_argument("--from-filmly-db", type=Path, help="从已有 Open Filmly 数据库快照导入（只读）")
    parser.add_argument("--from-tmdb-exports", type=Path, help="从 TMDB 官方每日导出的 .json.gz 目录导入")
    parser.add_argument("--from-jsonl", type=Path, help="从社区公开 JSONL/JSONL.GZ 元数据文件导入")
    parser.add_argument("--top-n", type=int, default=50000, help="TMDB 导出按热度保留前 N 条（默认 50000）")
    args = parser.parse_args()

    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(out_path))
    conn.executescript(SCHEMA_SQL)

    total = 0
    if args.from_filmly_db:
        n = import_from_filmly_db(conn, args.from_filmly_db)
        print(f"[filmly-db] 导入 {n} 条已刮削元数据")
        total += n
    if args.from_tmdb_exports:
        n = import_from_tmdb_exports(conn, args.from_tmdb_exports, args.top_n)
        print(f"[tmdb-exports] 导入 {n} 条公开热度索引")
        total += n
    if args.from_jsonl:
        n = import_from_jsonl(conn, args.from_jsonl)
        print(f"[jsonl] 导入 {n} 条公开元数据")
        total += n

    conn.execute("VACUUM;")
    final_count = conn.execute("SELECT COUNT(*) FROM catalog_entries;").fetchone()[0]
    conn.close()
    print(f"完成：{out_path} 共收录 {final_count} 条离线影视元数据（本次写入 {total} 条）")


if __name__ == "__main__":
    main()
