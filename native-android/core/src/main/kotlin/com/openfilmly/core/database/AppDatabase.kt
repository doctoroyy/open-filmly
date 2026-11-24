package com.openfilmly.core.database

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * 主媒体库与基础配置数据库（Schema v3）。
 * 兼容旧版 v1/v2 表结构升级，并在支持 FTS5/FTS4 的设备上启用全文检索索引。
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

    companion object {
        const val CURRENT_SCHEMA_VERSION = 3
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

        val versionRows = driver.query("SELECT COALESCE(MAX(version), 0) AS ver FROM schema_migrations")
        val existingVersion = versionRows.firstOrNull()?.int("ver") ?: 0

        if (existingVersion < 1) {
            migrateToV1()
            recordMigration(1)
        }
        if (existingVersion < 2) {
            migrateToV2()
            recordMigration(2)
        }
        if (existingVersion < 3) {
            migrateToV3()
            recordMigration(3)
        }

        ensureFtsAvailability()
    }

    private suspend fun recordMigration(version: Int) {
        val now = java.time.Instant.now().toString()
        driver.execute(
            "INSERT OR REPLACE INTO schema_migrations (version, applied_at) VALUES (?, ?)",
            listOf(SqlValue.of(version), SqlValue.of(now))
        )
    }

    private suspend fun migrateToV1() {
        driver.withTransaction { tx ->
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS media (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    year TEXT NOT NULL DEFAULT '',
                    type TEXT NOT NULL DEFAULT 'unknown',
                    path TEXT NOT NULL UNIQUE,
                    full_path TEXT,
                    poster_path TEXT,
                    rating TEXT,
                    details_json TEXT,
                    overview TEXT,
                    backdrop_path TEXT,
                    release_date TEXT,
                    genres TEXT NOT NULL DEFAULT '[]',
                    tmdb_id INTEGER,
                    file_hash TEXT,
                    date_added TEXT NOT NULL,
                    last_updated TEXT NOT NULL,
                    is_favorite INTEGER NOT NULL DEFAULT 0
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS episodes (
                    id TEXT PRIMARY KEY,
                    show_id TEXT NOT NULL,
                    season_number INTEGER NOT NULL,
                    episode_number INTEGER NOT NULL,
                    title TEXT NOT NULL DEFAULT '',
                    path TEXT NOT NULL UNIQUE,
                    full_path TEXT,
                    date_added TEXT NOT NULL,
                    FOREIGN KEY(show_id) REFERENCES media(id) ON DELETE CASCADE
                );
                """.trimIndent()
            )
            tx.execute("CREATE INDEX IF NOT EXISTS idx_media_title ON media(title);")
            tx.execute("CREATE INDEX IF NOT EXISTS idx_media_type ON media(type);")
            tx.execute("CREATE INDEX IF NOT EXISTS idx_episodes_show_id ON episodes(show_id);")
        }
    }

    private suspend fun migrateToV2() {
        ensureColumn("media", "overview", "TEXT")
        ensureColumn("media", "backdrop_path", "TEXT")
        ensureColumn("media", "release_date", "TEXT")
        ensureColumn("media", "genres", "TEXT NOT NULL DEFAULT '[]'")
        ensureColumn("media", "tmdb_id", "INTEGER")
        ensureColumn("media", "file_hash", "TEXT")
        ensureColumn("media", "is_favorite", "INTEGER NOT NULL DEFAULT 0")
        driver.execute("CREATE INDEX IF NOT EXISTS idx_media_favorite ON media(is_favorite);")
        driver.execute("CREATE INDEX IF NOT EXISTS idx_media_tmdb ON media(tmdb_id);")
    }

    private suspend fun migrateToV3() {
        driver.withTransaction { tx ->
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS app_config (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS playback_progress (
                    media_id TEXT PRIMARY KEY,
                    position_ms INTEGER NOT NULL,
                    duration_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL,
                    completed INTEGER NOT NULL DEFAULT 0
                );
                """.trimIndent()
            )
            tx.execute(
                "CREATE INDEX IF NOT EXISTS idx_playback_progress_updated ON playback_progress(updated_at_ms DESC);"
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS media_search_index (
                    media_id TEXT PRIMARY KEY,
                    searchable TEXT NOT NULL
                );
                """.trimIndent()
            )
        }
    }

    private suspend fun ensureColumn(table: String, column: String, definition: String) {
        val cols = driver.query("PRAGMA table_info($table);")
        val exists = cols.any { it.string("name")?.equals(column, ignoreCase = true) == true }
        if (!exists) {
            driver.execute("ALTER TABLE $table ADD COLUMN $column $definition;")
        }
    }

    private suspend fun ensureFtsAvailability() {
        // 先尝试创建 FTS5，若部分设备 SQLite 未编译 FTS5 则优雅降级到 FTS4 或 LIKE 检索表
        val fts5Ok = runCatching {
            driver.execute(
                """
                CREATE VIRTUAL TABLE IF NOT EXISTS media_fts
                USING fts5(media_id UNINDEXED, title, overview, genres);
                """.trimIndent()
            )
            true
        }.getOrDefault(false)

        if (fts5Ok) {
            supportsFts5 = true
            supportsFts4 = false
            return
        }

        val fts4Ok = runCatching {
            driver.execute(
                """
                CREATE VIRTUAL TABLE IF NOT EXISTS media_fts4
                USING fts4(media_id, title, overview, genres);
                """.trimIndent()
            )
            true
        }.getOrDefault(false)

        supportsFts5 = false
        supportsFts4 = fts4Ok
    }
}
