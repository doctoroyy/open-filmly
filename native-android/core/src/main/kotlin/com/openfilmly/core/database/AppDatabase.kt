package com.openfilmly.core.database

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * 主媒体库与基础配置数据库（Schema v3）。
 *
 * 表结构与 Flutter 版（drift，`open_filmly.sqlite`，`user_version = 3`）以及 Apple 原生版完全一致：
 * - `media(id, title, year, type, path, full_path, poster_path, rating, details, file_hash, date_added, last_updated, is_favorite)`
 * - `episodes(id, show_id, season_number, episode_number, title, path, full_path, date_added)`
 * - `config(key, value)`：`app_config` JSON、`playback_progress:<id>` 播放进度、`tmdb_credits:*` / `tmdb_season:*` 缓存等键值
 *
 * 因此三端的数据库文件可以互相导入导出，旧版 Flutter 库也能原样迁入（见 [LegacyDatabaseMigrator]）。
 * 额外的 `media_fts`（FTS5，不可用时降级为 FTS4 的 `media_fts4`）只是可重建的检索索引。
 *
 * 迁移按「现有表 / 列」做幂等修补，而不是只看版本号：既能打开旧 Flutter 库，
 * 也能升级早期 Android 原生开发版写出的结构（`details_json` 列、`app_config` / `playback_progress` 表）。
 */
class AppDatabase(val driver: SqlDriver) {
    private val initMutex = Mutex()
    private var initialized = false

    @Volatile
    var supportsFts5: Boolean = false
        private set

    @Volatile
    var supportsFts4: Boolean = false
        private set

    /** 当前可用的全文索引表名；设备 SQLite 既无 FTS5 也无 FTS4 时为 `null`（检索退化为 LIKE）。 */
    val ftsTableName: String?
        get() = when {
            supportsFts5 -> FTS5_TABLE
            supportsFts4 -> FTS4_TABLE
            else -> null
        }

    companion object {
        const val CURRENT_SCHEMA_VERSION = 3
        const val FTS5_TABLE = "media_fts"
        const val FTS4_TABLE = "media_fts4"
    }

    /**
     * 打开底层连接并完成版本迁移与全文索引探测。
     */
    suspend fun ensureInitialized() {
        if (initialized) return
        initMutex.withLock {
            if (initialized) return
            driver.open()
            migrate()
            initialized = true
        }
    }

    /**
     * 重新打开数据库（例如执行备份恢复之后）。
     */
    suspend fun reopenAndMigrate() {
        initMutex.withLock {
            initialized = false
            driver.open()
            migrate()
            initialized = true
        }
    }

    suspend fun currentVersion(): Int {
        ensureInitialized()
        val rows = driver.query("SELECT COALESCE(MAX(version), 0) AS ver FROM schema_migrations")
        return rows.firstOrNull()?.int("ver") ?: 0
    }

    /** 现有的表 / 视图名（小写）。 */
    suspend fun tableNames(): Set<String> {
        ensureInitialized()
        return readTableNames()
    }

    /** 清空并按 `media` 表全量重建全文索引（批量导入 / 迁移之后调用）。 */
    suspend fun rebuildSearchIndex() {
        ensureInitialized()
        val table = ftsTableName ?: return
        driver.withTransaction { tx ->
            tx.execute("DELETE FROM $table;")
            tx.execute(
                "INSERT INTO $table (id, title, year, details) " +
                    "SELECT id, title, year, COALESCE(details, '') FROM media;"
            )
        }
    }

    private suspend fun readTableNames(): Set<String> =
        driver.query("SELECT name FROM sqlite_master WHERE type IN ('table', 'view');")
            .mapNotNull { it.string("name")?.lowercase() }
            .toSet()

    private suspend fun columnNames(table: String): Set<String> =
        driver.query("PRAGMA table_info($table);")
            .mapNotNull { it.string("name")?.lowercase() }
            .toSet()

    private suspend fun migrate() {
        driver.execute("PRAGMA foreign_keys = ON;")
        driver.execute(
            """
            CREATE TABLE IF NOT EXISTS schema_migrations (
                version INTEGER PRIMARY KEY,
                applied_at TEXT NOT NULL
            );
            """.trimIndent()
        )

        val tables = readTableNames()
        ensureMediaTable(tables)
        driver.execute(
            """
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
            """.trimIndent()
        )
        driver.execute("CREATE INDEX IF NOT EXISTS idx_episodes_show_id ON episodes(show_id);")
        driver.execute(
            """
            CREATE TABLE IF NOT EXISTS config (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL
            );
            """.trimIndent()
        )
        absorbEarlyNativeTables(tables)
        ensureFtsAvailability(tables)

        val versionRows = driver.query("SELECT COALESCE(MAX(version), 0) AS ver FROM schema_migrations")
        val recorded = versionRows.firstOrNull()?.int("ver") ?: 0
        for (version in (recorded + 1)..CURRENT_SCHEMA_VERSION) {
            recordMigration(version)
        }
        // 与 Flutter（drift schemaVersion = 3）/ Apple 原生版共用的版本标记。
        driver.execute("PRAGMA user_version = $CURRENT_SCHEMA_VERSION;")
    }

    private suspend fun recordMigration(version: Int) {
        val now = java.time.Instant.now().toString()
        driver.execute(
            "INSERT OR REPLACE INTO schema_migrations (version, applied_at) VALUES (?, ?)",
            listOf(SqlValue.of(version), SqlValue.of(now))
        )
    }

    private suspend fun ensureMediaTable(tables: Set<String>) {
        if ("media" !in tables) {
            driver.execute(
                """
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
                """.trimIndent()
            )
            return
        }

        // 已存在的旧表：补齐缺失的列。
        var columns = columnNames("media")
        suspend fun ensureColumn(column: String, definition: String) {
            if (column !in columns) {
                driver.execute("ALTER TABLE media ADD COLUMN $column $definition;")
            }
        }
        ensureColumn("full_path", "TEXT")
        ensureColumn("poster_path", "TEXT")
        ensureColumn("rating", "TEXT")
        ensureColumn("file_hash", "TEXT")
        ensureColumn("is_favorite", "INTEGER NOT NULL DEFAULT 0")
        if ("details" !in columns) {
            driver.execute("ALTER TABLE media ADD COLUMN details TEXT;")
            columns = columnNames("media")
            // 早期 Android 原生开发版把元数据放在 `details_json` 与一组独立列里，这里并回 Flutter 口径的 `details`。
            if ("details_json" in columns) {
                driver.execute("UPDATE media SET details = details_json WHERE details_json IS NOT NULL AND details_json <> '';")
            }
            backfillDetailsFromSplitColumns(columns)
        }
    }

    private suspend fun backfillDetailsFromSplitColumns(columns: Set<String>) {
        val split = listOf("overview", "backdrop_path", "release_date", "genres", "tmdb_id").filter { it in columns }
        if (split.isEmpty()) return
        val rows = driver.query(
            "SELECT id, ${split.joinToString(", ")} FROM media WHERE details IS NULL OR details = '';"
        )
        if (rows.isEmpty()) return
        val json = Json { ignoreUnknownKeys = true }
        driver.withTransaction { tx ->
            for (row in rows) {
                val id = row.string("id") ?: continue
                val obj = LinkedHashMap<String, JsonElement>()
                row.long("tmdb_id")?.let { obj["tmdbId"] = JsonPrimitive(it) }
                row.string("overview")?.takeIf { it.isNotEmpty() }?.let { obj["overview"] = JsonPrimitive(it) }
                row.string("backdrop_path")?.takeIf { it.isNotEmpty() }?.let { obj["backdropPath"] = JsonPrimitive(it) }
                row.string("release_date")?.takeIf { it.isNotEmpty() }?.let { obj["releaseDate"] = JsonPrimitive(it) }
                val genres = row.string("genres")?.let { raw ->
                    runCatching { json.parseToJsonElement(raw) as? JsonArray }.getOrNull()
                }
                if (genres != null && genres.isNotEmpty()) obj["genres"] = genres
                if (obj.isEmpty()) continue
                tx.execute(
                    "UPDATE media SET details = ? WHERE id = ?",
                    listOf(SqlValue.of(JsonObject(obj).toString()), SqlValue.of(id))
                )
            }
        }
    }

    /** 把早期 Android 原生开发版的 `app_config` / `playback_progress` 表并入 Flutter 口径的 `config` 键值表。 */
    private suspend fun absorbEarlyNativeTables(tables: Set<String>) {
        if ("app_config" in tables) {
            driver.withTransaction { tx ->
                tx.execute(
                    """
                    INSERT OR IGNORE INTO config (key, value)
                    SELECT CASE key WHEN 'app_config_json' THEN 'app_config' ELSE key END, value FROM app_config;
                    """.trimIndent()
                )
                tx.execute("DROP TABLE app_config;")
            }
        }
        if ("playback_progress" in tables) {
            val rows = driver.query("SELECT * FROM playback_progress;")
            driver.withTransaction { tx ->
                for (row in rows) {
                    val mediaId = row.string("media_id") ?: continue
                    val payload = JsonObject(
                        mapOf(
                            "positionMs" to JsonPrimitive(row.requiredLong("position_ms")),
                            "durationMs" to JsonPrimitive(row.requiredLong("duration_ms")),
                            "updatedAt" to JsonPrimitive(
                                java.time.Instant.ofEpochMilli(row.requiredLong("updated_at_ms")).toString()
                            ),
                            "completed" to JsonPrimitive(row.bool("completed"))
                        )
                    ).toString()
                    tx.execute(
                        "INSERT OR IGNORE INTO config (key, value) VALUES (?, ?)",
                        listOf(SqlValue.of("playback_progress:$mediaId"), SqlValue.of(payload))
                    )
                }
                tx.execute("DROP TABLE playback_progress;")
            }
        }
        if ("media_search_index" in tables) {
            driver.execute("DROP TABLE media_search_index;")
        }
    }

    private suspend fun ensureFtsAvailability(tablesBefore: Set<String>) {
        // 先尝试 FTS5；部分设备的系统 SQLite 未编译 FTS5，则降级到 FTS4，再不行就只用 LIKE。
        val fts5Ok = ensureFtsTable(
            table = FTS5_TABLE,
            existedBefore = FTS5_TABLE in tablesBefore,
            createSql = "CREATE VIRTUAL TABLE IF NOT EXISTS $FTS5_TABLE " +
                "USING fts5(id UNINDEXED, title, year, details, tokenize = 'unicode61');"
        )
        if (fts5Ok) {
            supportsFts5 = true
            supportsFts4 = false
            return
        }
        val fts4Ok = ensureFtsTable(
            table = FTS4_TABLE,
            existedBefore = FTS4_TABLE in tablesBefore,
            createSql = "CREATE VIRTUAL TABLE IF NOT EXISTS $FTS4_TABLE USING fts4(id, title, year, details);"
        )
        supportsFts5 = false
        supportsFts4 = fts4Ok
    }

    private suspend fun ensureFtsTable(table: String, existedBefore: Boolean, createSql: String): Boolean =
        runCatching {
            var needsBackfill = !existedBefore
            if (existedBefore && "id" !in columnNames(table)) {
                // 早期 Android 原生开发版的索引列是 `media_id / title / overview / genres`，重建成三端一致的形状。
                driver.execute("DROP TABLE $table;")
                needsBackfill = true
            }
            driver.execute(createSql)
            if (needsBackfill) {
                driver.execute(
                    "INSERT INTO $table (id, title, year, details) " +
                        "SELECT id, title, year, COALESCE(details, '') FROM media;"
                )
            }
            true
        }.getOrDefault(false)
}
