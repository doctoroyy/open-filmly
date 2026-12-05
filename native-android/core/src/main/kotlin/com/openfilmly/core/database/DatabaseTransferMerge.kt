package com.openfilmly.core.database

import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.FilmlyDateCoding
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File
import java.util.UUID

// ─────────────────────────────────────────────────────────────────────────────
// 设置页「数据迁移」用的合并式导入 / 快照导出，逐条对应 Flutter
// `lib/services/data/database_transfer_service.dart`（Swift 对照：`DatabaseTransferService+Merge.swift`）。
//
// 导入是**合并**而不是替换：保留当前设备已有的媒体，同一媒体整行以导入方为准、收藏取两端并集，
// 播放进度取较新的一条，其余配置键以导入方为准。
// ─────────────────────────────────────────────────────────────────────────────

/** 一次数据库导入 / 导出拷贝的行数统计（对应 Flutter `DatabaseTransferResult`）。 */
data class DatabaseTransferResult(
    val mediaRows: Int,
    val episodeRows: Int,
    val configRows: Int,
)

/** 数据迁移的可读错误：[message] 即面向用户的中文说明。 */
class DatabaseTransferException(message: String) : Exception(message)

/** 合并规则里不依赖数据库连接的纯函数部分。 */
object DatabaseTransferMerge {
    private const val SQLITE_MAGIC = "SQLite format 3\u0000"

    private val lenientJson = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        coerceInputValues = true
    }

    /** 文件头是否为 SQLite 3 数据库（挡掉用户在系统文件选择器里误选的其他文件）。 */
    fun isSqliteFile(file: File): Boolean = runCatching {
        if (!file.isFile || file.length() < SQLITE_MAGIC.length) return@runCatching false
        val header = ByteArray(SQLITE_MAGIC.length)
        file.inputStream().use { input ->
            var read = 0
            while (read < header.size) {
                val n = input.read(header, read, header.size - read)
                if (n < 0) break
                read += n
            }
            read == header.size && header.contentEquals(SQLITE_MAGIC.toByteArray(Charsets.ISO_8859_1))
        }
    }.getOrDefault(false)

    /**
     * Flutter `_mergeConfigValue`：播放进度键（`playback_progress:*`）在两端都有记录且都能解析出
     * `updatedAt` 时保留较新的一条（时间相同取导入方）；其余情况一律以导入方为准。
     */
    fun mergeConfigValue(key: String, incoming: String, current: String?): String {
        if (current == null || !key.startsWith(PlaybackProgressRepository.KEY_PREFIX)) return incoming
        val incomingAt = updatedAtMillis(incoming) ?: return incoming
        val currentAt = updatedAtMillis(current) ?: return incoming
        return if (currentAt > incomingAt) current else incoming
    }

    /** 进度 JSON 里的 `updatedAt`（毫秒时间戳）；不是 JSON 对象或时间无法解析时返回 `null`。 */
    internal fun updatedAtMillis(raw: String): Long? {
        val obj = runCatching { lenientJson.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return null
        val text = (obj["updatedAt"] as? JsonPrimitive)?.content?.trim().orEmpty()
        if (text.isEmpty()) return null
        return MediaLibraryBrowser.parseDateMillis(text).takeIf { it != 0L }
    }

    /** 宽松解析 `app_config` JSON；无法解析时返回 `null`。 */
    fun decodeAppConfig(raw: String): AppConfig? =
        runCatching { lenientJson.decodeFromString<AppConfig>(raw) }.getOrNull()

    /** 把完整配置（含凭据明文）编码成 `app_config` JSON——与 Flutter / Apple 版导出的数据库同一口径。 */
    fun encodeAppConfig(config: AppConfig): String = lenientJson.encodeToString(config)

    /**
     * 导入方的配置整体生效；但 Android 原生版把凭据存在 SecretStore 里，自己导出的备份里凭据是空的，
     * 所以导入方留空的凭据沿用本机已保存的同名凭据（同一个文件源 id / 同一家模型服务商）。
     * 导入方带明文凭据（Flutter / Apple 版导出的库、Android 版的迁移导出）时以导入方为准。
     */
    fun reconcileSecrets(incoming: AppConfig, local: AppConfig): AppConfig {
        val localSources = local.resourceSources.associateBy { it.id }
        val incomingLlm = incoming.effectiveLlmSettings
        val localLlm = local.effectiveLlmSettings
        return incoming.copy(
            tmdbApiKey = incoming.tmdbApiKey.ifEmpty { local.tmdbApiKey },
            smbPassword = incoming.smbPassword.ifEmpty { local.smbPassword },
            webdavPassword = incoming.webdavPassword.ifEmpty { local.webdavPassword },
            embyPassword = incoming.embyPassword.ifEmpty { local.embyPassword },
            openlistPassword = incoming.openlistPassword.ifEmpty { local.openlistPassword },
            resourceSources = incoming.resourceSources.map { source ->
                if (source.password.isNotEmpty()) source
                else source.copy(password = localSources[source.id]?.password.orEmpty())
            },
            llm = incomingLlm.copy(
                providers = incomingLlm.providers.mapValues { (id, credential) ->
                    if (credential.apiKey.isNotEmpty()) credential
                    else credential.copy(apiKey = localLlm.providers[id]?.apiKey.orEmpty())
                }
            ),
            geminiApiKey = "",
        )
    }
}

/**
 * 把 [fromPath] 指向的 SQLite 快照合并进当前数据库（Flutter `importFromPath` + `mergeFrom`）。
 *
 * 源文件全程只读：先拷到 [tempDirectory] 下的临时副本再打开，合并结束后删除副本。
 *
 * @param openSource 为给定路径创建（尚未打开的）SQLite 驱动；App 传 `AndroidSqlDriver`，单测传 `JdbcSqlDriver`。
 * @param configRepository 传入 App 正在使用的配置仓储，用于让导入的 `app_config` 与 SecretStore 里的凭据对齐；
 *   不传则只做原样的键值合并。
 */
suspend fun DatabaseTransferService.mergeImport(
    fromPath: String,
    openSource: (String) -> SqlDriver,
    configRepository: ConfigRepository? = null,
    tempDirectory: File = File(System.getProperty("java.io.tmpdir") ?: "."),
): DatabaseTransferResult {
    val sourceFile = File(fromPath)
    val workDir = File(tempDirectory, "filmly_merge_import_${UUID.randomUUID()}")
    val copy = File(workDir, "source.sqlite")
    try {
        withContext(Dispatchers.IO) {
            if (!sourceFile.isFile) throw DatabaseTransferException("迁移文件不存在：$fromPath")
            if (!DatabaseTransferMerge.isSqliteFile(sourceFile)) {
                throw DatabaseTransferException("所选文件不是 Open Filmly 数据库")
            }
            workDir.mkdirs()
            sourceFile.copyTo(copy, overwrite = true)
            // WAL 模式下尚未回写主文件的内容在边车里，一并带上。
            val wal = File("$fromPath-wal")
            if (wal.isFile) runCatching { wal.copyTo(File(copy.path + "-wal"), overwrite = true) }
        }
        val source = openSource(copy.absolutePath)
        try {
            try {
                source.open()
            } catch (_: Exception) {
                throw DatabaseTransferException("所选文件不是 Open Filmly 数据库")
            }
            return mergeFrom(source, configRepository)
        } finally {
            runCatching { source.close() }
        }
    } finally {
        withContext(Dispatchers.IO) { workDir.deleteRecursively() }
    }
}

/**
 * 合并一个已打开的源库（Flutter `mergeFrom`）。对外公开以便测试与将来的其他传输通道复用。
 */
suspend fun DatabaseTransferService.mergeFrom(
    source: SqlDriver,
    configRepository: ConfigRepository? = null,
): DatabaseTransferResult {
    database.ensureInitialized()

    val sourceTables = try {
        source.query("SELECT name FROM sqlite_master WHERE type = 'table';")
            .mapNotNull { it.string("name")?.lowercase() }
            .toSet()
    } catch (_: Exception) {
        throw DatabaseTransferException("所选文件不是 Open Filmly 数据库")
    }
    if ("media" !in sourceTables) throw DatabaseTransferException("所选文件不是 Open Filmly 数据库")

    val mediaRows = source.query("SELECT * FROM media;").filter { !it.string("id").isNullOrEmpty() }
    val episodeRows = if ("episodes" in sourceTables) {
        source.query("SELECT * FROM episodes;").filter {
            !it.string("id").isNullOrEmpty() && !it.string("show_id").isNullOrEmpty()
        }
    } else {
        emptyList()
    }
    val configRows = if ("config" in sourceTables) {
        source.query("SELECT key, value FROM config;").filter { it.string("key") != null }
    } else {
        emptyList()
    }

    // 合并前先读出本机的完整配置（含 SecretStore 里的凭据），供导入后对齐凭据使用。
    val localConfig = configRepository?.let { repo -> runCatching { repo.loadConfig() }.getOrNull() }

    val now = FilmlyDateCoding.nowString()
    var importedEpisodes = 0
    var incomingAppConfig: String? = null

    database.driver.withTransaction { tx ->
        // 1. 媒体：整行以导入方为准，但收藏状态取两端并集。
        //    不用 `INSERT OR REPLACE`：替换会先删旧行，外键级联会把这部剧在本机的分集一起删掉。
        val existingMedia = HashMap<String, Boolean>()
        for (row in tx.query("SELECT id, is_favorite FROM media;")) {
            existingMedia[row.requiredString("id")] = row.bool("is_favorite")
        }
        for (row in mediaRows) {
            val id = row.requiredString("id")
            val wasFavorite = existingMedia[id]
            val favorite = row.bool("is_favorite") || wasFavorite == true
            val values = listOf(
                SqlValue.of(row.requiredString("title")),
                SqlValue.of(row.requiredString("year")),
                SqlValue.of(row.requiredString("type", "unknown")),
                SqlValue.of(row.requiredString("path")),
                SqlValue.of(row.string("full_path")),
                SqlValue.of(row.string("poster_path")),
                SqlValue.of(row.string("rating")),
                SqlValue.of(row.string("details")),
                SqlValue.of(row.string("file_hash")),
                SqlValue.of(row.string("date_added")?.takeIf { it.isNotEmpty() } ?: now),
                SqlValue.of(row.string("last_updated")?.takeIf { it.isNotEmpty() } ?: now),
                SqlValue.of(favorite),
            )
            if (wasFavorite != null) {
                tx.execute(
                    """
                    UPDATE media SET
                        title = ?, year = ?, type = ?, path = ?, full_path = ?, poster_path = ?,
                        rating = ?, details = ?, file_hash = ?, date_added = ?, last_updated = ?, is_favorite = ?
                    WHERE id = ?
                    """.trimIndent(),
                    values + SqlValue.of(id)
                )
            } else {
                tx.execute(
                    """
                    INSERT INTO media (
                        title, year, type, path, full_path, poster_path,
                        rating, details, file_hash, date_added, last_updated, is_favorite, id
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """.trimIndent(),
                    values + SqlValue.of(id)
                )
            }
            existingMedia[id] = favorite
        }

        // 2. 分集：按 id 覆盖写入。所属剧集行缺失的孤儿分集会被外键拒绝，跳过即可，不中断整次导入。
        val existingEpisodes = tx.query("SELECT id FROM episodes;").mapTo(HashSet()) { it.requiredString("id") }
        for (row in episodeRows) {
            val id = row.requiredString("id")
            val showId = row.requiredString("show_id")
            if (showId !in existingMedia) continue
            val values = listOf(
                SqlValue.of(showId),
                SqlValue.of(row.requiredInt("season_number", 1)),
                SqlValue.of(row.requiredInt("episode_number", 1)),
                SqlValue.of(row.requiredString("title")),
                SqlValue.of(row.requiredString("path")),
                SqlValue.of(row.string("full_path")),
                SqlValue.of(row.string("date_added")?.takeIf { it.isNotEmpty() } ?: now),
            )
            if (id in existingEpisodes) {
                tx.execute(
                    """
                    UPDATE episodes SET
                        show_id = ?, season_number = ?, episode_number = ?, title = ?,
                        path = ?, full_path = ?, date_added = ?
                    WHERE id = ?
                    """.trimIndent(),
                    values + SqlValue.of(id)
                )
            } else {
                tx.execute(
                    """
                    INSERT INTO episodes (show_id, season_number, episode_number, title, path, full_path, date_added, id)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """.trimIndent(),
                    values + SqlValue.of(id)
                )
                existingEpisodes += id
            }
            importedEpisodes++
        }

        // 3. 配置：播放进度取较新的一条，其余键以导入方为准。
        val currentConfig = HashMap<String, String>()
        for (row in tx.query("SELECT key, value FROM config;")) {
            currentConfig[row.requiredString("key")] = row.requiredString("value")
        }
        for (row in configRows) {
            val key = row.requiredString("key")
            val incoming = row.requiredString("value")
            if (key == ConfigRepository.CONFIG_KEY) incomingAppConfig = incoming
            val value = DatabaseTransferMerge.mergeConfigValue(key, incoming, currentConfig[key])
            tx.execute(
                "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
                listOf(SqlValue.of(key), SqlValue.of(value))
            )
        }
    }

    // 导入的条目要能被全文检索命中。索引只是可重建的派生数据，失败不影响导入结果。
    runCatching { database.rebuildSearchIndex() }

    // 让导入的配置与 SecretStore 对齐：明文凭据移入 SecretStore，留空的凭据沿用本机已保存的。
    val rawIncomingConfig = incomingAppConfig
    if (configRepository != null && rawIncomingConfig != null) {
        val incoming = DatabaseTransferMerge.decodeAppConfig(rawIncomingConfig)
        if (incoming != null) {
            configRepository.saveConfig(
                DatabaseTransferMerge.reconcileSecrets(incoming, localConfig ?: AppConfig())
            )
        }
    }

    return DatabaseTransferResult(
        mediaRows = mediaRows.size,
        episodeRows = importedEpisodes,
        configRows = configRows.size,
    )
}

/**
 * 写出完整的 SQLite 快照（Flutter `exportToPath`）。先写到同目录的临时文件再改名，
 * 避免导出中途被打断时留下半截备份。
 *
 * @param fullConfig 非空时把快照里的 `app_config` 改写为这份完整配置（含凭据明文）。
 *   Android 原生版的凭据平时存在 SecretStore 里、不在数据库中；用于跨设备迁移的导出需要把它们带上，
 *   这样导出的文件与 Flutter / Apple 版导出的数据库同一口径，在另一台设备导入后文件源与 TMDB 可以直接使用。
 *   留空（例如导入前的本机自动备份）则保持数据库里的脱敏形态。
 * @param openSnapshot 配合 [fullConfig] 使用：为快照文件创建（尚未打开的）SQLite 驱动。
 */
suspend fun DatabaseTransferService.exportSnapshot(
    toPath: String,
    fullConfig: AppConfig? = null,
    openSnapshot: ((String) -> SqlDriver)? = null,
): File {
    database.ensureInitialized()
    val output = File(toPath)
    val temporary = File("$toPath.tmp")
    fun sidecars(file: File) = listOf("-wal", "-shm", "-journal").map { File(file.path + it) }

    try {
        withContext(Dispatchers.IO) {
            output.parentFile?.mkdirs()
            if (temporary.exists()) temporary.delete()
            sidecars(temporary).forEach { it.delete() }
        }
        database.driver.backupTo(temporary.absolutePath)

        if (fullConfig != null && openSnapshot != null) {
            val snapshot = openSnapshot(temporary.absolutePath)
            try {
                snapshot.open()
                snapshot.execute(
                    "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
                    listOf(
                        SqlValue.of(ConfigRepository.CONFIG_KEY),
                        SqlValue.of(DatabaseTransferMerge.encodeAppConfig(fullConfig)),
                    )
                )
                // 驱动可能以 WAL 模式打开：关闭前把改动回写主文件，保证导出的是单个自包含文件。
                runCatching { snapshot.query("PRAGMA wal_checkpoint(TRUNCATE);") }
            } finally {
                runCatching { snapshot.close() }
            }
        }

        return withContext(Dispatchers.IO) {
            sidecars(temporary).forEach { it.delete() }
            if (output.exists()) output.delete()
            if (!temporary.renameTo(output)) {
                temporary.copyTo(output, overwrite = true)
                temporary.delete()
            }
            output
        }
    } catch (error: Throwable) {
        withContext(Dispatchers.IO) {
            temporary.delete()
            sidecars(temporary).forEach { it.delete() }
        }
        throw error
    }
}
