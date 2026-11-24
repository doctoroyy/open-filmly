package com.openfilmly.core.database

import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaLibraryQuery
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.concurrent.ConcurrentHashMap

private val repositoryJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
}

/**
 * 媒体主表仓库：负责持久化、迁移查询、FTS 全文检索与海报/收藏更新。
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
        val genresJson = repositoryJson.encodeToString(media.genres)
        tx.execute(
            """
            INSERT INTO media (
                id, title, year, type, path, full_path, poster_path, rating,
                details_json, overview, backdrop_path, release_date, genres,
                tmdb_id, file_hash, date_added, last_updated, is_favorite
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                year = excluded.year,
                type = excluded.type,
                path = excluded.path,
                full_path = excluded.full_path,
                poster_path = COALESCE(excluded.poster_path, media.poster_path),
                rating = COALESCE(excluded.rating, media.rating),
                details_json = COALESCE(excluded.details_json, media.details_json),
                overview = COALESCE(excluded.overview, media.overview),
                backdrop_path = COALESCE(excluded.backdrop_path, media.backdrop_path),
                release_date = COALESCE(excluded.release_date, media.release_date),
                genres = excluded.genres,
                tmdb_id = COALESCE(excluded.tmdb_id, media.tmdb_id),
                file_hash = COALESCE(excluded.file_hash, media.file_hash),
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
                SqlValue.of(media.detailsJson),
                SqlValue.of(media.overview),
                SqlValue.of(media.backdropPath),
                SqlValue.of(media.releaseDate),
                SqlValue.of(genresJson),
                SqlValue.of(media.tmdbId),
                SqlValue.of(media.fileHash),
                SqlValue.of(media.dateAdded.ifBlank { FilmlyDateCoding.nowString() }),
                SqlValue.of(media.lastUpdated.ifBlank { FilmlyDateCoding.nowString() }),
                SqlValue.of(media.isFavorite)
            )
        )

        val genresText = media.genres.joinToString(" ")
        val searchable = listOfNotNull(media.title, media.overview, genresText, media.year)
            .joinToString(" ")
            .lowercase()

        tx.execute(
            "INSERT OR REPLACE INTO media_search_index (media_id, searchable) VALUES (?, ?)",
            listOf(SqlValue.of(media.id), SqlValue.of(searchable))
        )

        if (database.supportsFts5) {
            tx.execute("DELETE FROM media_fts WHERE media_id = ?", listOf(SqlValue.of(media.id)))
            tx.execute(
                "INSERT INTO media_fts (media_id, title, overview, genres) VALUES (?, ?, ?, ?)",
                listOf(
                    SqlValue.of(media.id),
                    SqlValue.of(media.title),
                    SqlValue.of(media.overview.orEmpty()),
                    SqlValue.of(genresText)
                )
            )
        } else if (database.supportsFts4) {
            tx.execute("DELETE FROM media_fts4 WHERE media_id = ?", listOf(SqlValue.of(media.id)))
            tx.execute(
                "INSERT INTO media_fts4 (media_id, title, overview, genres) VALUES (?, ?, ?, ?)",
                listOf(
                    SqlValue.of(media.id),
                    SqlValue.of(media.title),
                    SqlValue.of(media.overview.orEmpty()),
                    SqlValue.of(genresText)
                )
            )
        }
    }

    suspend fun findById(id: String): Media? {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media WHERE id = ? LIMIT 1", listOf(SqlValue.of(id)))
            .firstOrNull()?.let(::rowToMedia)
    }

    suspend fun findByPath(path: String): Media? {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media WHERE path = ? LIMIT 1", listOf(SqlValue.of(path)))
            .firstOrNull()?.let(::rowToMedia)
    }

    suspend fun findByTmdbId(tmdbId: Int, type: MediaType? = null): Media? {
        database.ensureInitialized()
        val rows = if (type != null) {
            database.driver.query(
                "SELECT * FROM media WHERE tmdb_id = ? AND type = ? LIMIT 1",
                listOf(SqlValue.of(tmdbId), SqlValue.of(type.rawValue))
            )
        } else {
            database.driver.query(
                "SELECT * FROM media WHERE tmdb_id = ? LIMIT 1",
                listOf(SqlValue.of(tmdbId))
            )
        }
        return rows.firstOrNull()?.let(::rowToMedia)
    }

    suspend fun all(): List<Media> = query(MediaLibraryQuery(limit = 5000, offset = 0))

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
            val like = "%${trimmedSearch.lowercase()}%"
            conditions += "(LOWER(title) LIKE ? OR LOWER(COALESCE(overview,'')) LIKE ? OR LOWER(genres) LIKE ?)"
            args += SqlValue.of(like)
            args += SqlValue.of(like)
            args += SqlValue.of(like)
        }

        val whereClause = if (conditions.isEmpty()) "" else "WHERE ${conditions.joinToString(" AND ")}"
        val fetchLimit = if (query.shelf != null) maxOf(query.limit * 3, 500) else query.limit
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

    suspend fun searchFts(rawQuery: String, limit: Int = 40): List<Media> {
        database.ensureInitialized()
        val trimmed = rawQuery.trim()
        if (trimmed.isEmpty()) return emptyList()

        val sanitizedTokens = trimmed
            .replace(Regex("""["'*\(\):^]"""), " ")
            .trim()
            .split(Regex("""\s+"""))
            .filter { it.isNotBlank() }

        if ((database.supportsFts5 || database.supportsFts4) && sanitizedTokens.isNotEmpty()) {
            val tableName = if (database.supportsFts5) "media_fts" else "media_fts4"
            val ftsExpr = sanitizedTokens.joinToString(" ") { "\"$it\"*" }
            val ftsRows = runCatching {
                database.driver.query(
                    """
                    SELECT m.* FROM media m
                    INNER JOIN $tableName f ON f.media_id = m.id
                    WHERE $tableName MATCH ?
                    ORDER BY m.last_updated DESC
                    LIMIT ?
                    """.trimIndent(),
                    listOf(SqlValue.of(ftsExpr), SqlValue.of(limit))
                )
            }.getOrNull()

            if (!ftsRows.isNullOrEmpty()) {
                return ftsRows.map(::rowToMedia)
            }
        }

        val like = "%${trimmed.lowercase()}%"
        val fallbackRows = database.driver.query(
            """
            SELECT m.* FROM media m
            LEFT JOIN media_search_index s ON s.media_id = m.id
            WHERE COALESCE(s.searchable, LOWER(m.title)) LIKE ?
               OR LOWER(m.title) LIKE ?
               OR LOWER(COALESCE(m.overview, '')) LIKE ?
            ORDER BY m.last_updated DESC, m.title ASC
            LIMIT ?
            """.trimIndent(),
            listOf(SqlValue.of(like), SqlValue.of(like), SqlValue.of(like), SqlValue.of(limit))
        )
        return fallbackRows.map(::rowToMedia)
    }

    suspend fun setFavorite(id: String, favorite: Boolean) {
        database.ensureInitialized()
        database.driver.execute(
            "UPDATE media SET is_favorite = ?, last_updated = ? WHERE id = ?",
            listOf(SqlValue.of(favorite), SqlValue.of(FilmlyDateCoding.nowString()), SqlValue.of(id))
        )
    }

    suspend fun updatePosterPath(id: String, posterPath: String?) {
        database.ensureInitialized()
        database.driver.execute(
            "UPDATE media SET poster_path = ?, last_updated = ? WHERE id = ?",
            listOf(SqlValue.of(posterPath), SqlValue.of(FilmlyDateCoding.nowString()), SqlValue.of(id))
        )
    }

    suspend fun deleteById(id: String) {
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            tx.execute("DELETE FROM media WHERE id = ?", listOf(SqlValue.of(id)))
            tx.execute("DELETE FROM media_search_index WHERE media_id = ?", listOf(SqlValue.of(id)))
            if (database.supportsFts5) {
                tx.execute("DELETE FROM media_fts WHERE media_id = ?", listOf(SqlValue.of(id)))
            } else if (database.supportsFts4) {
                tx.execute("DELETE FROM media_fts4 WHERE media_id = ?", listOf(SqlValue.of(id)))
            }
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

    private fun rowToMedia(row: SqlRow): Media {
        val base = Media.fromStored(
            id = row.requiredString("id"),
            title = row.requiredString("title"),
            year = row.requiredString("year"),
            type = row.requiredString("type", "unknown"),
            path = row.requiredString("path"),
            fullPath = row.string("full_path"),
            posterPath = row.string("poster_path"),
            rating = row.string("rating"),
            details = row.string("details_json"),
            fileHash = row.string("file_hash"),
            dateAdded = row.requiredString("date_added"),
            lastUpdated = row.requiredString("last_updated"),
            isFavorite = row.bool("is_favorite")
        )
        val colGenres = runCatching {
            val raw = row.string("genres").orEmpty()
            if (raw.isBlank()) emptyList() else repositoryJson.decodeFromString<List<String>>(raw)
        }.getOrDefault(emptyList())

        return base.copy(
            overview = row.string("overview") ?: base.overview,
            backdropPath = row.string("backdrop_path") ?: base.backdropPath,
            releaseDate = row.string("release_date") ?: base.releaseDate,
            genres = if (colGenres.isNotEmpty()) colGenres else base.genres,
            tmdbId = row.int("tmdb_id") ?: base.tmdbId
        )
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
        database.driver.withTransaction { tx ->
            items.forEach { ep ->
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
                        SqlValue.of(ep.dateAdded.ifBlank { FilmlyDateCoding.nowString() })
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
 * 应用配置仓库：将明文参数写入 app_config 表，将 API Key 与密码拆分存入 SecretStore。
 */
class ConfigRepository(
    private val database: AppDatabase,
    private val secretStore: SecretStore
) {
    companion object {
        private const val CONFIG_KEY = "app_config_json"
        private const val SECRET_TMDB = "filmly.secret.tmdb_api_key"
        private const val SECRET_LLM_PREFIX = "filmly.secret.llm."
        private const val SECRET_SOURCE_PREFIX = "filmly.secret.source."
        private const val SECRET_PREFERRED_PLAYER = "filmly.pref.player"
    }

    suspend fun loadConfig(): AppConfig {
        database.ensureInitialized()
        val jsonText = database.driver.query(
            "SELECT value FROM app_config WHERE key = ? LIMIT 1",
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
            tmdbApiKey = restoredTmdbKey,
            resourceSources = restoredSources,
            llm = restoredLlm,
            geminiApiKey = ""
        )
    }

    suspend fun saveConfig(config: AppConfig) {
        database.ensureInitialized()

        secretStore.setSecret(SECRET_TMDB, config.tmdbApiKey)

        config.resourceSources.forEach { source ->
            secretStore.setSecret("$SECRET_SOURCE_PREFIX${source.id}", source.password)
        }

        val effectiveLlm = config.effectiveLlmSettings
        effectiveLlm.providers.forEach { (providerId, providerCfg) ->
            secretStore.setSecret("$SECRET_LLM_PREFIX$providerId", providerCfg.apiKey)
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
            resourceSources = config.resourceSources.map { it.copy(password = "") },
            llm = effectiveLlm.copy(providers = redactedProviders)
        )
        val payload = repositoryJson.encodeToString(redactedConfig)

        database.driver.execute(
            "INSERT OR REPLACE INTO app_config (key, value) VALUES (?, ?)",
            listOf(SqlValue.of(CONFIG_KEY), SqlValue.of(payload))
        )
    }

    suspend fun readRawStoredJson(): String? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT value FROM app_config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(CONFIG_KEY))
        ).firstOrNull()?.string("value")
    }

    suspend fun saveThemeMode(mode: String) {
        val current = loadConfig()
        saveConfig(current.copy(themeMode = mode))
    }

    suspend fun getPreferredPlayer(): String {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT value FROM app_config WHERE key = ? LIMIT 1",
            listOf(SqlValue.of(SECRET_PREFERRED_PLAYER))
        ).firstOrNull()?.string("value") ?: "exoplayer"
    }

    suspend fun savePreferredPlayer(player: String) {
        database.ensureInitialized()
        database.driver.execute(
            "INSERT OR REPLACE INTO app_config (key, value) VALUES (?, ?)",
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
 */
class PlaybackProgressRepository(private val database: AppDatabase) {

    suspend fun upsert(progress: PlaybackProgress) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO playback_progress (media_id, position_ms, duration_ms, updated_at_ms, completed)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(media_id) DO UPDATE SET
                position_ms = excluded.position_ms,
                duration_ms = excluded.duration_ms,
                updated_at_ms = excluded.updated_at_ms,
                completed = excluded.completed;
            """.trimIndent(),
            listOf(
                SqlValue.of(progress.mediaId),
                SqlValue.of(progress.positionMs),
                SqlValue.of(progress.durationMs),
                SqlValue.of(progress.updatedAtEpochMs),
                SqlValue.of(progress.completed)
            )
        )
    }

    suspend fun get(mediaId: String): PlaybackProgress? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM playback_progress WHERE media_id = ? LIMIT 1",
            listOf(SqlValue.of(mediaId))
        ).firstOrNull()?.let { row ->
            PlaybackProgress(
                mediaId = row.requiredString("media_id"),
                positionMs = row.requiredInt("position_ms"),
                durationMs = row.requiredInt("duration_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms"),
                completed = row.bool("completed")
            )
        }
    }

    suspend fun delete(mediaId: String) {
        database.ensureInitialized()
        database.driver.execute(
            "DELETE FROM playback_progress WHERE media_id = ?",
            listOf(SqlValue.of(mediaId))
        )
    }

    suspend fun listContinueWatching(
        mediaRepository: MediaRepository,
        limit: Int = 20
    ): List<ContinueWatchingItem> {
        database.ensureInitialized()
        val rows = database.driver.query(
            """
            SELECT * FROM playback_progress
            WHERE completed = 0 AND position_ms > 0
            ORDER BY updated_at_ms DESC
            LIMIT ?
            """.trimIndent(),
            listOf(SqlValue.of(limit * 2))
        )
        val result = mutableListOf<ContinueWatchingItem>()
        for (row in rows) {
            val progress = PlaybackProgress(
                mediaId = row.requiredString("media_id"),
                positionMs = row.requiredInt("position_ms"),
                durationMs = row.requiredInt("duration_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms"),
                completed = row.bool("completed")
            )
            if (!progress.shouldSurface) continue
            val media = mediaRepository.findById(progress.mediaId) ?: continue
            result += ContinueWatchingItem(media = media, progress = progress)
            if (result.size >= limit) break
        }
        return result
    }
}

/**
 * 数据库导出与导入迁移服务：备份与恢复后自动校验 Schema 并触发旧版数据升级。
 */
class DatabaseTransferService(private val database: AppDatabase) {
    suspend fun exportDatabase(destinationPath: String) {
        database.ensureInitialized()
        database.driver.backupTo(destinationPath)
    }

    suspend fun importDatabase(sourcePath: String) {
        database.driver.restoreFrom(sourcePath)
        database.reopenAndMigrate()
    }
}
