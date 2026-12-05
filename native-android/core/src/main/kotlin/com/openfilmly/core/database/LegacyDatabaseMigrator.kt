package com.openfilmly.core.database

import com.openfilmly.core.models.AppConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import java.io.File
import java.util.UUID

/** 旧版 Flutter SQLite 自动迁移执行结果。 */
data class LegacyMigrationResult(
    val migrated: Boolean,
    val sourcePath: String? = null,
    val mediaCount: Int = 0,
    val episodeCount: Int = 0,
    val configCount: Int = 0,
    val replacedDemoData: Boolean = false,
) {
    /** 迁移成功后给用户的提示（与 Apple 原生版文案一致）；未迁移时为 `null`。 */
    val bannerMessage: String?
        get() = if (migrated) "已自动恢复旧版媒体库：$mediaCount 部影片、$episodeCount 集剧集与播放记录" else null
}

/**
 * 无损、幂等的旧版 Flutter SQLite（`open_filmly.sqlite`）自动迁移器，对照 Swift `LegacyDatabaseMigrator` 移植。
 *
 * Flutter Android 版与原生版共用 applicationId，用户升级后旧库仍留在应用私有目录的
 * `app_flutter/open_filmly.sqlite`（path_provider 的 documents 目录）。原生库沿用了同一套表结构
 *（`media` / `episodes` / `config`），所以迁移就是「把旧库文件整体换入，再跑一次幂等的结构修补」。
 *
 * 仅在目标原生库尚为空白（或仅包含内置演示数据且无任何真实用户配置与观影记录）时触发，
 * 并通过临时目录副本导入，保证原始旧库文件 100% 只读无损；目标库已有真实数据时再次调用不做任何事。
 */
object LegacyDatabaseMigrator {
    const val LEGACY_DATABASE_FILE_NAME = "open_filmly.sqlite"

    /** Flutter Android 版 documents 目录（`<应用数据目录>/app_flutter`）相对应用数据目录的子路径。 */
    const val FLUTTER_DOCUMENTS_SUBDIRECTORY = "app_flutter"

    private val demoResourceEndpoints = setOf(
        "",
        "nas.home.local",
        "https://nas.home.local:5006",
        "http://192.168.31.252:8096",
    )

    /** 早期 Android 原生开发版启动时写入的展示用条目（没有 `demo-` 前缀），同样视为演示数据。 */
    private val showcaseMediaIds = listOf(
        "m-interstellar", "tv-severance", "m-dune2", "m-chihiro", "m-oppenheimer", "m-planet-earth",
    )

    private val lenientJson = Json {
        ignoreUnknownKeys = true
        coerceInputValues = true
    }

    /** 默认探测的旧版数据库候选路径。[appDataDirectory] 传 Android 的 `Context.getDataDir()`。 */
    fun defaultCandidatePaths(appDataDirectory: File): List<File> =
        listOf(File(File(appDataDirectory, FLUTTER_DOCUMENTS_SUBDIRECTORY), LEGACY_DATABASE_FILE_NAME))

    /**
     * 检查当前原生数据库是否为空库或仅含演示数据，若符合条件则从可用的旧版 Flutter 数据库无损迁移全量数据。
     *
     * @param configRepository 传入后用它读取当前配置（能还原已移入 SecretStore 的密钥），
     *   这样「用户只填了 TMDB Key、还没有影片」的库也不会被覆盖。
     * @param tempDirectory 存放旧库临时副本与回滚快照的目录（用完即删）。
     */
    suspend fun migrateIfNeeded(
        into: AppDatabase,
        candidatePaths: List<File>,
        configRepository: ConfigRepository? = null,
        tempDirectory: File = File(System.getProperty("java.io.tmpdir") ?: "."),
    ): LegacyMigrationResult {
        val appDatabase = into
        appDatabase.ensureInitialized()
        val eligibility = eligibilityOf(appDatabase, configRepository)
        if (!eligibility.eligible) {
            val counts = inspectCounts(appDatabase)
            return LegacyMigrationResult(
                migrated = false,
                mediaCount = counts.media,
                episodeCount = counts.episodes,
                configCount = counts.config,
            )
        }

        val targetPath = canonicalPath(File(appDatabase.driver.path))
        for (candidate in candidatePaths) {
            val usable = withContext(Dispatchers.IO) {
                canonicalPath(candidate) != targetPath && candidate.isFile && candidate.length() > 0
            }
            if (!usable) continue

            val workDir = File(tempDirectory, "filmly_legacy_migration_${UUID.randomUUID()}")
            try {
                val copy = File(workDir, candidate.name)
                val rollback = File(workDir, "rollback.db")
                withContext(Dispatchers.IO) {
                    workDir.mkdirs()
                    candidate.copyTo(copy, overwrite = true)
                    // 尚未回写主文件的内容在边车里（WAL，或回滚日志模式下崩溃留下的热日志），一并带上；
                    // 驱动的 restoreFrom 会跟着主文件一起换入，重新打开时由 SQLite 自动恢复。
                    for (suffix in listOf("-wal", "-shm", "-journal")) {
                        val sidecar = File(candidate.path + suffix)
                        if (sidecar.isFile) runCatching { sidecar.copyTo(File(copy.path + suffix), overwrite = true) }
                    }
                }

                appDatabase.driver.backupTo(rollback.absolutePath)
                val restored = runCatching {
                    appDatabase.driver.restoreFrom(copy.absolutePath)
                    appDatabase.reopenAndMigrate()
                    appDatabase.rebuildSearchIndex()
                    inspectCounts(appDatabase)
                }
                val counts = restored.getOrNull()
                if (counts != null && (counts.media > 0 || counts.episodes > 0 || counts.config > 0)) {
                    return LegacyMigrationResult(
                        migrated = true,
                        sourcePath = canonicalPath(candidate),
                        mediaCount = counts.media,
                        episodeCount = counts.episodes,
                        configCount = counts.config,
                        replacedDemoData = eligibility.hasDemoData,
                    )
                }
                // 候选库损坏、结构不匹配或是空库：回滚到迁移前的状态，继续尝试后续候选，不阻断应用启动。
                appDatabase.driver.restoreFrom(rollback.absolutePath)
                appDatabase.reopenAndMigrate()
            } catch (_: Exception) {
                runCatching { appDatabase.reopenAndMigrate() }
            } finally {
                withContext(Dispatchers.IO) { workDir.deleteRecursively() }
            }
        }
        return LegacyMigrationResult(migrated = false)
    }

    private class Eligibility(val eligible: Boolean, val hasDemoData: Boolean)

    private class Counts(val media: Int, val episodes: Int, val config: Int)

    private suspend fun scalarInt(db: AppDatabase, sql: String, args: List<SqlValue> = emptyList()): Int =
        db.driver.query(sql, args).firstOrNull()?.columns?.values?.firstOrNull()?.asIntOrNull ?: 0

    private suspend fun eligibilityOf(db: AppDatabase, configRepository: ConfigRepository?): Eligibility {
        val showcaseArgs = showcaseMediaIds.map { SqlValue.of(it) }
        val placeholders = showcaseMediaIds.joinToString(", ") { "?" }
        val mediaTotal = scalarInt(db, "SELECT COUNT(*) FROM media;")
        val nonDemoMedia = scalarInt(
            db,
            "SELECT COUNT(*) FROM media WHERE id NOT LIKE 'demo-%' AND id NOT IN ($placeholders);",
            showcaseArgs,
        )
        val nonDemoEpisodes = scalarInt(
            db,
            "SELECT COUNT(*) FROM episodes WHERE show_id NOT LIKE 'demo-%' AND show_id NOT IN ($placeholders);",
            showcaseArgs,
        )
        var nonDemoProgress = 0
        val progressPrefix = PlaybackProgressRepository.KEY_PREFIX
        for (row in db.driver.query("SELECT key FROM config WHERE key LIKE ?;", listOf(SqlValue.of("$progressPrefix%")))) {
            val mediaId = row.string("key")?.removePrefix(progressPrefix) ?: continue
            if (!mediaId.startsWith("demo-") && mediaId !in showcaseMediaIds) nonDemoProgress++
        }
        if (nonDemoMedia != 0 || nonDemoEpisodes != 0 || nonDemoProgress != 0) {
            return Eligibility(eligible = false, hasDemoData = false)
        }

        var hasConfigRow = false
        val rawConfig = db.driver.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1;",
            listOf(SqlValue.of(ConfigRepository.CONFIG_KEY)),
        ).firstOrNull()?.string("value")
        if (rawConfig != null) {
            hasConfigRow = true
            val config = if (configRepository != null) {
                runCatching { configRepository.loadConfig() }.getOrNull()
            } else {
                runCatching { lenientJson.decodeFromString<AppConfig>(rawConfig) }.getOrNull()
            }
            // 读不懂的配置按「真实用户数据」对待，宁可不迁移也不覆盖。
            if (config == null || !isDemoOnlyConfig(config)) {
                return Eligibility(eligible = false, hasDemoData = false)
            }
        }
        return Eligibility(eligible = true, hasDemoData = mediaTotal > 0 || hasConfigRow)
    }

    private fun isDemoOnlyConfig(config: AppConfig): Boolean {
        val smbHost = config.smbHost.trim()
        if (smbHost.isNotEmpty() && smbHost != "nas.home.local") return false
        if (config.tmdbApiKey.isNotBlank()) return false
        if (config.geminiApiKey.isNotBlank()) return false
        if (config.llm.hasAnyConfiguredProvider) return false
        if (config.webdavUrl.isNotBlank()) return false
        if (config.embyUrl.isNotBlank()) return false
        if (config.openlistUrl.isNotBlank()) return false
        return config.resourceSources.all { source ->
            source.id.startsWith("demo-") || source.endpoint.trim() in demoResourceEndpoints
        }
    }

    private suspend fun inspectCounts(db: AppDatabase): Counts = Counts(
        media = scalarInt(db, "SELECT COUNT(*) FROM media;"),
        episodes = scalarInt(db, "SELECT COUNT(*) FROM episodes;"),
        config = scalarInt(db, "SELECT COUNT(*) FROM config;"),
    )

    private fun canonicalPath(file: File): String =
        runCatching { file.canonicalPath }.getOrDefault(file.absolutePath)
}
