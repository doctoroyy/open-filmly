import Foundation

/// 媒体库核心数据库与 Schema 迁移管理（v1 → v3 + FTS5 全文检索索引）。
public final class AppDatabase: Sendable {
    public static let currentSchemaVersion = 3
    public let db: SQLiteDatabase

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    /// 打开内存或磁盘数据库并执行 Schema 建表与迁移。
    public static func open(path: String = ":memory:") async throws -> AppDatabase {
        let sqlite = try SQLiteDatabase(path: path)
        let appDb = AppDatabase(db: sqlite)
        try await appDb.migrate()
        return appDb
    }

    public func close() async {
        await db.close()
    }

    /// 按 `PRAGMA user_version` 执行幂等迁移，兼容从旧版 SQLite（如 v1 缺少 `episodes` 或 v2 缺少 `is_favorite`）升级。
    public func migrate() async throws {
        let version = try await db.scalarInt("PRAGMA user_version;")
        let existingTables = try await db.tableNames()

        if version == 0 && !existingTables.contains("media") {
            try await db.inTransaction { tx in
                try tx.executeBatch("""
                CREATE TABLE IF NOT EXISTS media (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    year TEXT NOT NULL DEFAULT '',
                    type TEXT NOT NULL,
                    path TEXT NOT NULL,
                    full_path TEXT,
                    poster_path TEXT,
                    rating TEXT,
                    details TEXT,
                    file_hash TEXT,
                    date_added TEXT NOT NULL,
                    last_updated TEXT NOT NULL,
                    is_favorite INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS episodes (
                    id TEXT PRIMARY KEY NOT NULL,
                    show_id TEXT NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                    season_number INTEGER NOT NULL,
                    episode_number INTEGER NOT NULL,
                    title TEXT NOT NULL DEFAULT '',
                    path TEXT NOT NULL,
                    full_path TEXT,
                    date_added TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_episodes_show_id ON episodes(show_id);
                CREATE TABLE IF NOT EXISTS config (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                );
                CREATE VIRTUAL TABLE IF NOT EXISTS media_fts USING fts5(
                    id UNINDEXED,
                    title,
                    year,
                    details,
                    tokenize = 'unicode61'
                );
                PRAGMA user_version = \(Self.currentSchemaVersion);
                """)
            }
            return
        }

        // 兼容升级已存在旧版本数据库：按版本号逐步补齐缺失表、列与 FTS5 索引。
        try await db.inTransaction { tx in
            if !existingTables.contains("episodes") {
                try tx.executeBatch("""
                CREATE TABLE IF NOT EXISTS episodes (
                    id TEXT PRIMARY KEY NOT NULL,
                    show_id TEXT NOT NULL REFERENCES media(id) ON DELETE CASCADE,
                    season_number INTEGER NOT NULL,
                    episode_number INTEGER NOT NULL,
                    title TEXT NOT NULL DEFAULT '',
                    path TEXT NOT NULL,
                    full_path TEXT,
                    date_added TEXT NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_episodes_show_id ON episodes(show_id);
                """)
            }
            if !existingTables.contains("config") {
                try tx.executeBatch("""
                CREATE TABLE IF NOT EXISTS config (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                );
                """)
            }
            let columns = try tx.query("PRAGMA table_info(media);").map { $0.string("name") }
            if !columns.contains("is_favorite") {
                try tx.execute("ALTER TABLE media ADD COLUMN is_favorite INTEGER NOT NULL DEFAULT 0;")
            }
            if !existingTables.contains("media_fts") {
                try tx.executeBatch("""
                CREATE VIRTUAL TABLE IF NOT EXISTS media_fts USING fts5(
                    id UNINDEXED,
                    title,
                    year,
                    details,
                    tokenize = 'unicode61'
                );
                INSERT INTO media_fts(id, title, year, details)
                SELECT id, title, year, COALESCE(details, '') FROM media;
                """)
            }
            try tx.execute("PRAGMA user_version = \(Self.currentSchemaVersion);")
        }
    }
}
