package com.openfilmly.core.database

import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaLibraryQuery
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.ConcurrentHashMap

private val repositoryJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    coerceInputValues = true
}

/**
 * 媒体主表仓库：负责持久化、查询、全文检索与海报/收藏更新。
 *
 * `media` 表沿用 Flutter 版的列（元数据整体存放在 `details` JSON 里），
 * 模型上的 `overview / backdropPath / releaseDate / genres / tmdbId` 都从 `details` 解析而来。
 */
class MediaRepository(private val database: AppDatabase) {

    suspend fun upsert(media: Media) {
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            upsertInTx(tx, media)
        }
    }

    suspend fun upsertAll(items: List<Media>) {
        if (items.isEmpty()) return
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            items.forEach { upsertInTx(tx, it) }
        }
    }

    private suspend fun upsertInTx(tx: SqlTransaction, media: Media) {
        val details = resolvedDetailsJson(media)
        val now = FilmlyDateCoding.libraryString()
        val dateAdded = if (media.dateAdded.isBlank()) {
            now
        } else {
            FilmlyDateCoding.normalizedLibraryTimestamp(media.dateAdded)
        }
        val lastUpdated = if (media.lastUpdated.isBlank()) {
            now
        } else {
            FilmlyDateCoding.normalizedLibraryTimestamp(media.lastUpdated)
        }
        tx.execute(
            """
            INSERT INTO media (
                id, title, year, type, path, full_path, poster_path,
                rating, details, file_hash, date_added, last_updated, is_favorite
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                year = excluded.year,
                type = excluded.type,
                path = excluded.path,
                full_path = excluded.full_path,
                poster_path = excluded.poster_path,
                rating = excluded.rating,
                details = excluded.details,
                file_hash = excluded.file_hash,
                last_updated = excluded.last_updated,
                is_favorite = excluded.is_favorite;
            """.trimIndent(),
            listOf(
                SqlValue.of(media.id),
                SqlValue.of(media.title),
                SqlValue.of(media.year),
                SqlValue.of(media.type.rawValue),
                SqlValue.of(media.path),
                SqlValue.of(media.fullPath),
                SqlValue.of(media.posterPath),
                SqlValue.of(media.rating),
                SqlValue.of(details),
                SqlValue.of(media.fileHash),
                SqlValue.of(dateAdded),
                SqlValue.of(lastUpdated),
                SqlValue.of(media.isFavorite)
            )
        )

        val ftsTable = database.ftsTableName ?: return
        tx.execute("DELETE FROM $ftsTable WHERE id = ?", listOf(SqlValue.of(media.id)))
        tx.execute(
            "INSERT INTO $ftsTable (id, title, year, details) VALUES (?, ?, ?, ?)",
            listOf(
                SqlValue.of(media.id),
                SqlValue.of(media.title),
                SqlValue.of(media.year),
                SqlValue.of(buildFtsDetailsText(media, details))
            )
        )
    }

    suspend fun findById(id: String): Media? {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media WHERE id = ? LIMIT 1", listOf(SqlValue.of(id)))
            .firstOrNull()?.let(::rowToMedia)
    }

    /** 仅加载指定的影片，分批绑定以兼容 SQLite 参数数量上限；结果按请求顺序返回。 */
    internal suspend fun findByIds(ids: Collection<String>): List<Media> {
        if (ids.isEmpty()) return emptyList()
        database.ensureInitialized()
        return ids.distinct().chunked(200).flatMap { batch ->
            val placeholders = batch.joinToString(",") { "?" }
            val rows = database.driver.query(
                "SELECT * FROM media WHERE id IN ($placeholders)",
                batch.map { SqlValue.of(it) },
            ).associateBy { it.requiredString("id") }
            batch.mapNotNull { rows[it]?.let(::rowToMedia) }
        }
    }

    suspend fun findByPath(path: String): Media? {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media WHERE path = ? LIMIT 1", listOf(SqlValue.of(path)))
            .firstOrNull()?.let(::rowToMedia)
    }

    suspend fun findByTmdbId(tmdbId: Int, type: MediaType? = null): Media? {
        database.ensureInitialized()
        // tmdbId 存在 details JSON 里：先用 LIKE 粗筛，再按解析结果精确比对。
        val rows = database.driver.query(
            "SELECT * FROM media WHERE details LIKE ?",
            listOf(SqlValue.of("%\"tmdbId\"%$tmdbId%"))
        )
        return rows.asSequence()
            .map(::rowToMedia)
            .firstOrNull { it.tmdbId == tmdbId && (type == null || it.type == type) }
    }

    /** 全部条目，最近更新的在前。 */
    suspend fun all(): List<Media> {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media ORDER BY last_updated DESC, title ASC")
            .map(::rowToMedia)
    }

    /**
     * 全部条目，按入库（rowid）顺序、不做任何排序 / 截断。
     * 对应 Flutter `MediaRepository._loadAllRaw()`，是 [com.openfilmly.core.media.LibrarySnapshot] 的输入。
     */
    suspend fun fetchAllRaw(): List<Media> {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media ORDER BY rowid ASC").map(::rowToMedia)
    }

    suspend fun query(query: MediaLibraryQuery = MediaLibraryQuery()): List<Media> {
        database.ensureInitialized()
        val trimmedSearch = query.searchQuery.trim()
        if (trimmedSearch.isNotEmpty() && query.shelf == null && !query.favoritesOnly && query.type == null) {
            return searchFts(trimmedSearch, query.limit)
        }

        val conditions = mutableListOf<String>()
        val args = mutableListOf<SqlValue>()

        query.type?.let {
            conditions += "type = ?"
            args += SqlValue.of(it.rawValue)
        }
        if (query.favoritesOnly) {
            conditions += "is_favorite = 1"
        }
        if (trimmedSearch.isNotEmpty()) {
            val like = "%$trimmedSearch%"
            conditions += "(title LIKE ? OR year LIKE ? OR COALESCE(details, '') LIKE ? OR path LIKE ?)"
            repeat(4) { args += SqlValue.of(like) }
        }

        val whereClause = if (conditions.isEmpty()) "" else "WHERE ${conditions.joinToString(" AND ")}"
        val fetchLimit = if (query.shelf != null) -1 else query.limit
        val fetchOffset = if (query.shelf != null) 0 else query.offset
        args += SqlValue.of(fetchLimit)
        args += SqlValue.of(fetchOffset)

        val rows = database.driver.query(
            "SELECT * FROM media $whereClause ORDER BY last_updated DESC, title ASC LIMIT ? OFFSET ?",
            args
        )
        val mapped = rows.map(::rowToMedia)
        return if (query.shelf != null) {
            mapped.filter { LibraryShelfClassifier.matches(it, query.shelf) }
                .drop(query.offset)
                .take(query.limit)
        } else {
            mapped
        }
    }

    /** 全文检索，并辅以 LIKE 子串兜底，保证中文与部分年份匹配稳定命中。 */
    suspend fun searchFts(rawQuery: String, limit: Int = 40): List<Media> {
        database.ensureInitialized()
        val trimmed = rawQuery.trim()
        if (trimmed.isEmpty()) return emptyList()
        val safeLimit = maxOf(1, limit)

        val ordered = LinkedHashMap<String, Media>()

        val sanitizedTokens = trimmed
            .replace(Regex("""["'*\(\):^]"""), " ")
            .trim()
            .split(Regex("""\s+"""))
            .filter { it.isNotBlank() }
        val ftsTable = database.ftsTableName
        if (ftsTable != null && sanitizedTokens.isNotEmpty()) {
            val ftsExpr = sanitizedTokens.joinToString(" ") { "\"$it\"*" }
            val ftsRows = runCatching {
                database.driver.query(
                    """
                    SELECT m.* FROM media m
                    INNER JOIN $ftsTable f ON f.id = m.id
                    WHERE $ftsTable MATCH ?
                    ORDER BY m.last_updated DESC
                    LIMIT ?
                    """.trimIndent(),
                    listOf(SqlValue.of(ftsExpr), SqlValue.of(safeLimit))
                )
            }.getOrNull().orEmpty()
            for (row in ftsRows) {
                val media = rowToMedia(row)
                ordered.putIfAbsent(media.id, media)
            }
        }

        if (ordered.size < safeLimit) {
            val like = "%$trimmed%"
            val likeRows = database.driver.query(
                """
                SELECT * FROM media
                WHERE title LIKE ? OR year LIKE ? OR COALESCE(details, '') LIKE ? OR path LIKE ?
                ORDER BY last_updated DESC, title ASC
                LIMIT ?
                """.trimIndent(),
                listOf(SqlValue.of(like), SqlValue.of(like), SqlValue.of(like), SqlValue.of(like), SqlValue.of(safeLimit))
            )
            for (row in likeRows) {
                if (ordered.size >= safeLimit) break
                val media = rowToMedia(row)
                ordered.putIfAbsent(media.id, media)
            }
        }
        return ordered.values.toList()
    }

    suspend fun setFavorite(id: String, favorite: Boolean) {
        database.ensureInitialized()
        database.driver.execute(
            "UPDATE media SET is_favorite = ?, last_updated = ? WHERE id = ?",
            listOf(SqlValue.of(favorite), SqlValue.of(FilmlyDateCoding.libraryString()), SqlValue.of(id))
        )
    }

    suspend fun updatePosterPath(id: String, posterPath: String?) {
        database.ensureInitialized()
        database.driver.execute(
            "UPDATE media SET poster_path = ?, last_updated = ? WHERE id = ?",
            listOf(SqlValue.of(posterPath), SqlValue.of(FilmlyDateCoding.libraryString()), SqlValue.of(id))
        )
    }

    suspend fun deleteById(id: String) {
        database.ensureInitialized()
        val ftsTable = database.ftsTableName
        database.driver.withTransaction { tx ->
            // 旧 Flutter 库的 episodes 外键没有 ON DELETE CASCADE，这里先显式删分集。
            tx.execute("DELETE FROM episodes WHERE show_id = ?", listOf(SqlValue.of(id)))
            if (ftsTable != null) {
                tx.execute("DELETE FROM $ftsTable WHERE id = ?", listOf(SqlValue.of(id)))
            }
            tx.execute("DELETE FROM media WHERE id = ?", listOf(SqlValue.of(id)))
        }
    }

    /** 清空全部媒体与分集（全量重扫前使用）。 */
    suspend fun deleteAll() {
        database.ensureInitialized()
        val ftsTable = database.ftsTableName
        database.driver.withTransaction { tx ->
            tx.execute("DELETE FROM episodes")
            if (ftsTable != null) tx.execute("DELETE FROM $ftsTable")
            tx.execute("DELETE FROM media")
        }
    }

    suspend fun deleteByPathPrefix(prefix: String): Int {
        database.ensureInitialized()
        val escaped = "$prefix%"
        val targetRows = database.driver.query(
            "SELECT id FROM media WHERE path LIKE ?",
            listOf(SqlValue.of(escaped))
        )
        val ids = targetRows.mapNotNull { it.string("id") }
        ids.forEach { deleteById(it) }
        return ids.size
    }

    suspend fun count(): Int {
        database.ensureInitialized()
        return database.driver.query("SELECT COUNT(*) AS cnt FROM media")
            .firstOrNull()?.int("cnt") ?: 0
    }

    private fun rowToMedia(row: SqlRow): Media = Media.fromStored(
        id = row.requiredString("id"),
        title = row.requiredString("title"),
        year = row.requiredString("year"),
        type = row.requiredString("type", "unknown"),
        path = row.requiredString("path"),
        fullPath = row.string("full_path"),
        posterPath = row.string("poster_path"),
        rating = row.string("rating"),
        details = row.string("details"),
        fileHash = row.string("file_hash"),
        dateAdded = row.requiredString("date_added"),
        lastUpdated = row.requiredString("last_updated"),
        isFavorite = row.bool("is_favorite")
    )

    companion object {
        /**
         * 计算要写入 `details` 列的 JSON：
         * - 模型字段与 `detailsJson` 解析结果一致时原样写回（保持旧库字节级无损，保留 `source` 等未建模的键）；
         * - 调用方通过 `copy(overview = …, genres = …, tmdbId = …)` 改过字段时，把改动叠加进原 JSON；
         * - 没有任何元数据时返回 `null`。
         */
        internal fun resolvedDetailsJson(media: Media): String? {
            val raw = media.detailsJson?.takeIf { it.isNotBlank() }
            val base = raw?.let { runCatching { repositoryJson.parseToJsonElement(it) as? JsonObject }.getOrNull() }
            // 不是 JSON 对象：原样保留。
            if (raw != null && base == null) return raw
            if (raw != null) {
                val parsed = Media.fromStored(id = "", title = "", type = "", path = "", details = raw)
                val unchanged = parsed.overview == media.overview &&
                    parsed.backdropPath == media.backdropPath &&
                    parsed.releaseDate == media.releaseDate &&
                    parsed.genres == media.genres &&
                    parsed.tmdbId == media.tmdbId
                if (unchanged) return raw
            }

            val out = LinkedHashMap<String, JsonElement>()
            if (base != null) out.putAll(base)
            fun keyFor(camel: String, snake: String) = if (snake in out && camel !in out) snake else camel
            media.tmdbId?.let { out["tmdbId"] = JsonPrimitive(it) }
            media.overview?.takeIf { it.isNotEmpty() }?.let { out["overview"] = JsonPrimitive(it) }
            media.backdropPath?.takeIf { it.isNotEmpty() }?.let {
                out[keyFor("backdropPath", "backdrop_path")] = JsonPrimitive(it)
            }
            media.releaseDate?.takeIf { it.isNotEmpty() }?.let {
                out[keyFor("releaseDate", "release_date")] = JsonPrimitive(it)
            }
            if (media.genres.isNotEmpty()) {
                out["genres"] = JsonArray(media.genres.map { JsonPrimitive(it) })
            }
            return if (out.isEmpty()) null else JsonObject(out).toString()
        }

        private fun buildFtsDetailsText(media: Media, rawDetails: String?): String {
            val parts = mutableListOf<String>()
            media.overview?.takeIf { it.isNotEmpty() }?.let { parts += it }
            if (media.genres.isNotEmpty()) parts += media.genres.joinToString(" ")
            rawDetails?.takeIf { it.isNotEmpty() }?.let { parts += it }
            return parts.joinToString(" ")
        }
    }
}

/**
 * 剧集分集仓库：维护剧集与媒体主表之间的级联关系。
 */
class EpisodeRepository(private val database: AppDatabase) {

    suspend fun upsert(episode: Episode) {
        upsertAll(listOf(episode))
    }

    suspend fun upsertAll(items: List<Episode>) {
        if (items.isEmpty()) return
        database.ensureInitialized()
        val now = FilmlyDateCoding.libraryString()
        database.driver.withTransaction { tx ->
            items.forEach { ep ->
                val dateAdded = if (ep.dateAdded.isBlank()) {
                    now
                } else {
                    FilmlyDateCoding.normalizedLibraryTimestamp(ep.dateAdded)
                }
                tx.execute(
                    """
                    INSERT INTO episodes (id, show_id, season_number, episode_number, title, path, full_path, date_added)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        show_id = excluded.show_id,
                        season_number = excluded.season_number,
                        episode_number = excluded.episode_number,
                        title = excluded.title,
                        path = excluded.path,
                        full_path = excluded.full_path;
                    """.trimIndent(),
                    listOf(
                        SqlValue.of(ep.id),
                        SqlValue.of(ep.showId),
                        SqlValue.of(ep.seasonNumber),
                        SqlValue.of(ep.episodeNumber),
                        SqlValue.of(ep.title),
                        SqlValue.of(ep.path),
                        SqlValue.of(ep.fullPath),
                        SqlValue.of(dateAdded)
                    )
                )
            }
        }
    }

    suspend fun listByShowId(showId: String): List<Episode> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM episodes WHERE show_id = ? ORDER BY season_number ASC, episode_number ASC",
            listOf(SqlValue.of(showId))
        ).map { row ->
            Episode(
                id = row.requiredString("id"),
                showId = row.requiredString("show_id"),
                seasonNumber = row.requiredInt("season_number", 1),
                episodeNumber = row.requiredInt("episode_number", 1),
                title = row.requiredString("title"),
                path = row.requiredString("path"),
                fullPath = row.string("full_path"),
                dateAdded = row.requiredString("date_added")
            )
        }
    }

    suspend fun findByPath(path: String): Episode? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM episodes WHERE path = ? LIMIT 1",
            listOf(SqlValue.of(path))
        ).firstOrNull()?.let { row ->
            Episode(
                id = row.requiredString("id"),
                showId = row.requiredString("show_id"),
                seasonNumber = row.requiredInt("season_number", 1),
                episodeNumber = row.requiredInt("episode_number", 1),
                title = row.requiredString("title"),
                path = row.requiredString("path"),
                fullPath = row.string("full_path"),
                dateAdded = row.requiredString("date_added")
            )
        }
    }

    suspend fun deleteByShowId(showId: String) {
        database.ensureInitialized()
        database.driver.execute("DELETE FROM episodes WHERE show_id = ?", listOf(SqlValue.of(showId)))
    }

    suspend fun deleteById(id: String) {
        database.ensureInitialized()
        database.driver.execute("DELETE FROM episodes WHERE id = ?", listOf(SqlValue.of(id)))
    }
}

/**
 * 凭据安全存储接口：隔离 API Key 与 SMB/WebDAV 密码，不进入明文数据库导出文件。
 */
interface SecretStore {
    suspend fun getSecret(key: String): String?
    suspend fun setSecret(key: String, value: String?)
    suspend fun removeSecret(key: String)
}

/**
 * 单元测试专用的内存凭据存储。
 */
class InMemorySecretStore : SecretStore {
    private val map = ConcurrentHashMap<String, String>()

    override suspend fun getSecret(key: String): String? = map[key]

    override suspend fun setSecret(key: String, value: String?) {
        if (value.isNullOrEmpty()) {
            map.remove(key)
        } else {
            map[key] = value
        }
    }

    override suspend fun removeSecret(key: String) {
        map.remove(key)
    }

    fun snapshotKeys(): Set<String> = map.keys.toSet()
}

/**
 * 密钥掩码工具：用于在日志与设置面板中安全展示凭据前后缀。
 */
fun maskSecret(raw: String): String {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return ""
    if (trimmed.length <= 6) return "•".repeat(trimmed.length)
    return "${trimmed.take(3)}•••${trimmed.takeLast(3)}"
}

/**
 * 应用配置仓库：将明文参数写入 `config` 键值表的 `app_config` 键（与 Flutter 版同一份 JSON 协议），
 * 将 API Key 与密码拆分存入 SecretStore。旧库里以明文保存的凭据在首次保存时自动迁入 SecretStore。
 */
class ConfigRepository(
    private val database: AppDatabase,
    private val secretStore: SecretStore
) {
    companion object {
        const val CONFIG_KEY = "app_config"
        private const val SECRET_TMDB = "filmly.secret.tmdb_api_key"
        private const val SECRET_LLM_PREFIX = "filmly.secret.llm."
        private const val SECRET_SOURCE_PREFIX = "filmly.secret.source."
        private const val SECRET_PREFERRED_PLAYER = "filmly.pref.player"
        private const val SECRET_LEGACY_SMB = "filmly.secret.legacy.smb_password"
        private const val SECRET_LEGACY_WEBDAV = "filmly.secret.legacy.webdav_password"
        private const val SECRET_LEGACY_EMBY = "filmly.secret.legacy.emby_password"
        private const val SECRET_LEGACY_OPENLIST = "filmly.secret.legacy.openlist_password"
    }

    suspend fun loadConfig(): AppConfig {
        database.ensureInitialized()
        val jsonText = database.driver.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(CONFIG_KEY))
        ).firstOrNull()?.string("value")

        val sanitized = if (jsonText.isNullOrBlank()) {
            AppConfig()
        } else {
            runCatching { repositoryJson.decodeFromString<AppConfig>(jsonText) }.getOrDefault(AppConfig())
        }

        val restoredTmdbKey = secretStore.getSecret(SECRET_TMDB) ?: sanitized.tmdbApiKey
        val restoredSources = sanitized.resourceSources.map { source ->
            val pwd = secretStore.getSecret("$SECRET_SOURCE_PREFIX${source.id}") ?: source.password
            source.copy(password = pwd)
        }

        val currentLlm = sanitized.effectiveLlmSettings
        val restoredProviders = currentLlm.providers.toMutableMap()
        val knownProviderIds = (restoredProviders.keys + listOf(
            "gemini", "openai", "anthropic", "deepseek", "openrouter",
            "qwen", "moonshot", "zhipu", "siliconflow", "ollama", "custom",
            currentLlm.activeProviderId
        )).toSet()

        for (providerId in knownProviderIds) {
            val storedKey = secretStore.getSecret("$SECRET_LLM_PREFIX$providerId")
            if (!storedKey.isNullOrBlank()) {
                val existing = restoredProviders[providerId] ?: LlmProviderConfig()
                restoredProviders[providerId] = existing.copy(apiKey = storedKey)
            }
        }

        val restoredLlm = currentLlm.copy(providers = restoredProviders)
        return sanitized.copy(
            smbPassword = secretStore.getSecret(SECRET_LEGACY_SMB) ?: sanitized.smbPassword,
            webdavPassword = secretStore.getSecret(SECRET_LEGACY_WEBDAV) ?: sanitized.webdavPassword,
            embyPassword = secretStore.getSecret(SECRET_LEGACY_EMBY) ?: sanitized.embyPassword,
            openlistPassword = secretStore.getSecret(SECRET_LEGACY_OPENLIST) ?: sanitized.openlistPassword,
            tmdbApiKey = restoredTmdbKey,
            resourceSources = restoredSources,
            llm = restoredLlm,
            geminiApiKey = ""
        )
    }

    suspend fun saveConfig(config: AppConfig) {
        database.ensureInitialized()

        secretStore.setSecret(SECRET_TMDB, config.tmdbApiKey)
        // 旧版（Flutter）顶层的单来源密码同样移出数据库，避免首次保存时被脱敏逻辑清空而丢失。
        secretStore.setSecret(SECRET_LEGACY_SMB, config.smbPassword)
        secretStore.setSecret(SECRET_LEGACY_WEBDAV, config.webdavPassword)
        secretStore.setSecret(SECRET_LEGACY_EMBY, config.embyPassword)
        secretStore.setSecret(SECRET_LEGACY_OPENLIST, config.openlistPassword)

        config.resourceSources.forEach { source ->
            secretStore.setSecret("$SECRET_SOURCE_PREFIX${source.id}", source.password)
        }

        val effectiveLlm = config.effectiveLlmSettings
        val allKnownLlmIds = (effectiveLlm.providers.keys + LlmProviderPresets.all.map { it.id }).toSet()
        for (providerId in allKnownLlmIds) {
            secretStore.setSecret("$SECRET_LLM_PREFIX$providerId", effectiveLlm.providers[providerId]?.apiKey)
        }

        val redactedProviders = effectiveLlm.providers.mapValues { (_, cfg) ->
            cfg.copy(apiKey = "")
        }
        val redactedConfig = config.copy(
            tmdbApiKey = "",
            geminiApiKey = "",
            smbPassword = "",
            webdavPassword = "",
            embyPassword = "",
            openlistPassword = "",
            resourceSources = config.resourceSources.map { it.copy(password = "") },
            llm = effectiveLlm.copy(providers = redactedProviders)
        )
        val payload = repositoryJson.encodeToString(redactedConfig)

        database.driver.execute(
            "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
            listOf(SqlValue.of(CONFIG_KEY), SqlValue.of(payload))
        )
    }

    suspend fun readRawStoredJson(): String? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(CONFIG_KEY))
        ).firstOrNull()?.string("value")
    }

    // ── 通用键值（`tmdb_credits:*` / `tmdb_season:*` 等缓存键与 Flutter 版共用）──

    suspend fun getString(key: String): String? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(key))
        ).firstOrNull()?.string("value")
    }

    suspend fun setString(key: String, value: String) {
        database.ensureInitialized()
        database.driver.execute(
            "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
            listOf(SqlValue.of(key), SqlValue.of(value))
        )
    }

    suspend fun remove(key: String) {
        database.ensureInitialized()
        database.driver.execute("DELETE FROM config WHERE key = ?", listOf(SqlValue.of(key)))
    }

    /** 以 [prefix] 开头的全部键值。 */
    suspend fun entriesWithPrefix(prefix: String): Map<String, String> {
        database.ensureInitialized()
        val result = LinkedHashMap<String, String>()
        for (row in database.driver.query("SELECT key, value FROM config")) {
            val key = row.string("key") ?: continue
            if (key.startsWith(prefix)) result[key] = row.string("value").orEmpty()
        }
        return result
    }

    suspend fun removeWithPrefix(prefix: String) {
        val keys = entriesWithPrefix(prefix).keys
        if (keys.isEmpty()) return
        database.driver.withTransaction { tx ->
            keys.forEach { tx.execute("DELETE FROM config WHERE key = ?", listOf(SqlValue.of(it))) }
        }
    }

    suspend fun saveThemeMode(mode: String) {
        val current = loadConfig()
        saveConfig(current.copy(themeMode = mode))
    }

    suspend fun getPreferredPlayer(): String {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(SECRET_PREFERRED_PLAYER))
        ).firstOrNull()?.string("value") ?: "exoplayer"
    }

    suspend fun savePreferredPlayer(player: String) {
        database.ensureInitialized()
        database.driver.execute(
            "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
            listOf(SqlValue.of(SECRET_PREFERRED_PLAYER), SqlValue.of(player))
        )
    }

    suspend fun updateLlmSettings(settings: LlmSettings) {
        val current = loadConfig()
        saveConfig(current.copy(llm = settings))
    }
}

/**
 * 播放进度仓库：保存断点位置并生成「继续观看」队列。
 *
 * 与 Flutter 版一致，进度存放在 `config` 键值表的 `playback_progress:<mediaId>` 键下，
 * 值为 `{"positionMs", "durationMs", "updatedAt", "completed"}` JSON，旧库的记录可以直接读取。
 */
class PlaybackProgressRepository(private val database: AppDatabase) {

    companion object {
        const val KEY_PREFIX = "playback_progress:"

        private fun encode(progress: PlaybackProgress): String = progress.flutterCompatibleJson()

        /** 解码单条进度；兼容 Flutter 写出的无时区微秒时间戳（按本地时区解释）。 */
        internal fun decode(mediaId: String, raw: String): PlaybackProgress? {
            val obj = runCatching { repositoryJson.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return null
            fun number(key: String): Int {
                val primitive = obj[key] as? JsonPrimitive ?: return 0
                val value = primitive.content.toDoubleOrNull() ?: return 0
                return value.coerceIn(0.0, Int.MAX_VALUE.toDouble()).toInt()
            }
            val updatedAt = (obj["updatedAt"] as? JsonPrimitive)?.content.orEmpty()
            val completed = (obj["completed"] as? JsonPrimitive)?.content == "true"
            return PlaybackProgress(
                mediaId = mediaId,
                positionMs = number("positionMs"),
                durationMs = number("durationMs"),
                updatedAtEpochMs = MediaLibraryBrowser.parseDateMillis(updatedAt),
                completed = completed
            )
        }
    }

    suspend fun upsert(progress: PlaybackProgress) {
        database.ensureInitialized()
        database.driver.execute(
            "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
            listOf(SqlValue.of(KEY_PREFIX + progress.mediaId), SqlValue.of(encode(progress)))
        )
    }

    suspend fun get(mediaId: String): PlaybackProgress? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(KEY_PREFIX + mediaId))
        ).firstOrNull()?.string("value")?.let { decode(mediaId, it) }
    }

    /** 全部进度记录（mediaId → 进度），含已看完的。 */
    suspend fun getAll(): Map<String, PlaybackProgress> {
        database.ensureInitialized()
        val rows = database.driver.query(
            "SELECT key, value FROM config WHERE key LIKE ?",
            listOf(SqlValue.of("$KEY_PREFIX%"))
        )
        val result = LinkedHashMap<String, PlaybackProgress>()
        for (row in rows) {
            val key = row.string("key") ?: continue
            if (!key.startsWith(KEY_PREFIX)) continue
            val mediaId = key.substring(KEY_PREFIX.length)
            val decoded = decode(mediaId, row.string("value").orEmpty()) ?: continue
            result[mediaId] = decoded
        }
        return result
    }

    /** 单集的播放记录按 episode.id 存储。一次联表找出所属剧集，避免按剧逐次读库。 */
    internal suspend fun startedMediaIds(progress: Map<String, PlaybackProgress>): Set<String> {
        val ids = progress.filterValues { it.completed || it.positionMs > 0 }.keys.toMutableSet()
        if (ids.isEmpty()) return ids
        for ((episode, show) in episodeParentsWithProgress()) {
            if (episode in ids) ids += show
        }
        return ids
    }

    internal suspend fun episodeParentsWithProgress(): Map<String, String> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT e.id, e.show_id FROM episodes e JOIN config c ON c.key = ? || e.id",
            listOf(SqlValue.of(KEY_PREFIX)),
        ).associate { it.requiredString("id") to it.requiredString("show_id") }
    }

    suspend fun delete(mediaId: String) {
        database.ensureInitialized()
        database.driver.execute(
            "DELETE FROM config WHERE key = ?",
            listOf(SqlValue.of(KEY_PREFIX + mediaId))
        )
    }

    suspend fun clearAll() {
        database.ensureInitialized()
        val keys = getAll().keys
        database.driver.withTransaction { tx ->
            keys.forEach { tx.execute("DELETE FROM config WHERE key = ?", listOf(SqlValue.of(KEY_PREFIX + it))) }
        }
    }

    /**
     * 「继续观看」队列：未看完且进度 ≥ 30 秒，按最近观看倒序，跳过媒体库里找不到的条目后取前 [limit] 条。
     * 首页货架与最近播放页请用 [com.openfilmly.core.media.fetchResumeShelf]（与 Flutter 的截取顺序一致）。
     */
    suspend fun listContinueWatching(
        mediaRepository: MediaRepository,
        limit: Int = 20
    ): List<ContinueWatchingItem> {
        val sorted = getAll().values
            .filter { it.shouldSurface }
            .sortedWith(compareByDescending<PlaybackProgress> { it.updatedAtEpochMs }.thenBy { it.mediaId })
        val result = mutableListOf<ContinueWatchingItem>()
        for (progress in sorted) {
            if (result.size >= limit) break
            val media = mediaRepository.findById(progress.mediaId) ?: continue
            result += ContinueWatchingItem(media = media, progress = progress)
        }
        return result
    }
}

/**
 * 数据库导出与导入迁移服务：备份与恢复后自动校验 Schema 并触发旧版数据升级。
 */
class DatabaseTransferService(internal val database: AppDatabase) {
    suspend fun exportDatabase(destinationPath: String) {
        database.ensureInitialized()
        database.driver.backupTo(destinationPath)
    }

    suspend fun importDatabase(sourcePath: String) {
        database.driver.restoreFrom(sourcePath)
        database.reopenAndMigrate()
    }
}
