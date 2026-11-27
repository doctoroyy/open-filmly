package com.openfilmly.core.media

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter

// ─────────────────────────────────────────────────────────────────────────────
// 详情页的 TMDB 持久化缓存（`config` 键值表，TTL 30 天）与「修正影片匹配」落库逻辑。
// 对应 Flutter `tmdb_credits_cache_service.dart` / `tmdb_season_cache_service.dart` /
// `LibraryMetadataSyncService.manualMatch` / `MediaRepository.consolidateTvShow`
//（Swift 侧对应 `MediaDetailSupport.swift` 后半部分）。
// 缓存键与 JSON 结构同 Flutter 版完全一致，旧库迁移过来的缓存可以直接读取。
// ─────────────────────────────────────────────────────────────────────────────

private val cacheJson = Json { ignoreUnknownKeys = true; isLenient = true }

/** 30 天。 */
const val TMDB_DETAIL_CACHE_TTL_MS: Long = 30L * 24 * 60 * 60 * 1000

/**
 * 与 Flutter 版共用的缓存时间戳编解码：
 * 写入沿用 Dart `DateTime.toIso8601String()` 的本地无时区格式，读取兼容带 / 不带时区两种写法。
 */
object TmdbCacheTimestamp {
    private val localFormat = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS")

    fun encode(epochMs: Long, zone: ZoneId = ZoneId.systemDefault()): String =
        LocalDateTime.ofInstant(Instant.ofEpochMilli(epochMs), zone).format(localFormat) + "000"

    /** 解析失败返回 `null`（此时整条缓存视为无效）。 */
    fun decode(raw: String?, zone: ZoneId = ZoneId.systemDefault()): Long? {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty()) return null
        val millis = MediaLibraryBrowser.parseDateMillis(text, zone)
        // `parseDateMillis` 以 0 表示解析失败；真实的 1970-01-01 时间戳不会出现在缓存里。
        return if (millis == 0L) null else millis
    }
}

/** TMDB 演员表的持久化缓存记录。 */
data class TmdbCachedCredits(
    val cast: List<TmdbCastMember>,
    val updatedAtEpochMs: Long,
) {
    fun isExpired(nowEpochMs: Long = System.currentTimeMillis(), ttlMs: Long = TMDB_DETAIL_CACHE_TTL_MS): Boolean =
        nowEpochMs - updatedAtEpochMs >= ttlMs
}

/**
 * 演员数据持久化缓存（按 `tmdbId + type` 存进 `config` 表，键形如 `tmdb_credits:movie:242`）。
 *
 * - 缓存未过期：直接秒出；
 * - 缓存已过期：先返回旧缓存，由调用方决定是否后台刷新；
 * - 没有 API Key 但本地有缓存：仍可离线展示；
 * - 请求失败且无缓存：向上抛出，供详情页显示「演员信息加载失败 · 重试」。
 */
class TmdbCreditsCacheService(
    private val configRepository: ConfigRepository,
    private val tmdbService: TmdbMetadataService,
    val ttlMs: Long = TMDB_DETAIL_CACHE_TTL_MS,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    companion object {
        private const val KEY_PREFIX = "tmdb_credits:"

        fun cacheKey(tmdbId: Int, type: MediaType): String =
            "$KEY_PREFIX${if (type == MediaType.TV) "tv" else "movie"}:$tmdbId"

        /** 解析缓存 JSON；结构不合法或缺少时间戳时返回 `null`。 */
        fun decode(raw: String): TmdbCachedCredits? {
            val obj = runCatching { cacheJson.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return null
            val updatedAt = TmdbCacheTimestamp.decode(detailString(obj["updatedAt"])) ?: return null
            val castRaw = obj["cast"] as? JsonArray ?: return null
            val cast = castRaw.mapNotNull { it as? JsonObject }.map { item ->
                val profile = detailString(item["profileUrl"])?.trim()
                TmdbCastMember(
                    name = detailString(item["name"])?.trim().orEmpty(),
                    character = detailString(item["character"])?.trim().orEmpty(),
                    profileUrl = profile?.takeIf { it.isNotEmpty() },
                )
            }.filter { it.name.isNotEmpty() }
            return TmdbCachedCredits(cast = cast, updatedAtEpochMs = updatedAt)
        }

        fun encode(entry: TmdbCachedCredits): String = JsonObject(
            mapOf(
                "updatedAt" to JsonPrimitive(TmdbCacheTimestamp.encode(entry.updatedAtEpochMs)),
                "cast" to JsonArray(
                    entry.cast.map { member ->
                        JsonObject(
                            mapOf(
                                "name" to JsonPrimitive(member.name),
                                "character" to JsonPrimitive(member.character),
                                "profileUrl" to (member.profileUrl?.let { JsonPrimitive(it) } ?: JsonNull),
                            )
                        )
                    }
                ),
            )
        ).toString()
    }

    /** 读取本地缓存（无论是否过期都返回）。 */
    suspend fun readCache(tmdbId: Int, type: MediaType): TmdbCachedCredits? {
        val raw = try {
            configRepository.getString(cacheKey(tmdbId, type))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } ?: return null
        return decode(raw)
    }

    suspend fun writeCache(
        tmdbId: Int,
        type: MediaType,
        cast: List<TmdbCastMember>,
        updatedAtEpochMs: Long = clock(),
    ) {
        configRepository.setString(cacheKey(tmdbId, type), encode(TmdbCachedCredits(cast, updatedAtEpochMs)))
    }

    /**
     * 从 TMDB 拉取最新演员表并写入缓存（结果为空时不覆盖已有缓存，避免瞬时异常冲掉有效数据）。
     * 网络错误或 HTTP 非 200 时抛出 [TmdbCreditsFetchException]。
     */
    suspend fun fetchAndCache(
        tmdbId: Int,
        type: MediaType,
        apiKey: String,
        limit: Int = 12,
        profileImageSize: String = "w185",
    ): List<TmdbCastMember> {
        val fresh = tmdbService.fetchCreditsForDetail(
            tmdbId = tmdbId,
            type = type,
            apiKey = apiKey,
            limit = limit,
            profileImageSize = profileImageSize,
        )
        if (fresh.isNotEmpty()) writeCache(tmdbId, type, fresh)
        return fresh
    }

    fun isExpired(entry: TmdbCachedCredits): Boolean = entry.isExpired(nowEpochMs = clock(), ttlMs = ttlMs)
}

/** TMDB 整季分集元数据的持久化缓存记录。 */
data class TmdbCachedSeason(
    val episodes: Map<Int, TmdbEpisodeDetails>,
    val updatedAtEpochMs: Long,
) {
    fun isExpired(nowEpochMs: Long = System.currentTimeMillis(), ttlMs: Long = TMDB_DETAIL_CACHE_TTL_MS): Boolean =
        nowEpochMs - updatedAtEpochMs >= ttlMs
}

/**
 * 整季分集元数据持久化缓存（按 `tmdbId + 季号` 存进 `config` 表，键形如 `tmdb_season:66732:1`）。
 * 每季只发一次 `GET /tv/{id}/season/{s}`，取代按集逐个并发请求。
 */
class TmdbSeasonCacheService(
    private val configRepository: ConfigRepository,
    private val tmdbService: TmdbMetadataService,
    val ttlMs: Long = TMDB_DETAIL_CACHE_TTL_MS,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    companion object {
        private const val KEY_PREFIX = "tmdb_season:"

        fun cacheKey(tmdbId: Int, seasonNumber: Int): String = "$KEY_PREFIX$tmdbId:$seasonNumber"

        fun decode(raw: String): TmdbCachedSeason? {
            val obj = runCatching { cacheJson.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return null
            val updatedAt = TmdbCacheTimestamp.decode(detailString(obj["updatedAt"])) ?: return null
            val episodesRaw = obj["episodes"] as? JsonObject ?: return null

            val episodes = LinkedHashMap<Int, TmdbEpisodeDetails>()
            for ((rawNumber, value) in episodesRaw) {
                val number = rawNumber.toIntOrNull() ?: continue
                val item = value as? JsonObject ?: continue
                val still = detailString(item["stillUrl"])?.trim()
                val rating = detailString(item["rating"])?.trim()
                episodes[number] = TmdbEpisodeDetails(
                    name = detailString(item["name"]).orEmpty(),
                    overview = detailString(item["overview"]).orEmpty(),
                    stillUrl = still?.takeIf { it.isNotEmpty() },
                    airDate = detailString(item["airDate"]).orEmpty(),
                    rating = rating?.takeIf { it.isNotEmpty() },
                )
            }
            return TmdbCachedSeason(episodes = episodes, updatedAtEpochMs = updatedAt)
        }

        fun encode(entry: TmdbCachedSeason): String = JsonObject(
            mapOf(
                "updatedAt" to JsonPrimitive(TmdbCacheTimestamp.encode(entry.updatedAtEpochMs)),
                "episodes" to JsonObject(
                    entry.episodes.entries.associate { (number, details) ->
                        number.toString() to JsonObject(
                            mapOf(
                                "name" to JsonPrimitive(details.name),
                                "overview" to JsonPrimitive(details.overview),
                                "stillUrl" to (details.stillUrl?.let { JsonPrimitive(it) } ?: JsonNull),
                                "airDate" to JsonPrimitive(details.airDate),
                                "rating" to (details.rating?.let { JsonPrimitive(it) } ?: JsonNull),
                            )
                        )
                    }
                ),
            )
        ).toString()
    }

    /** 读取本地缓存（无论是否过期都返回）。 */
    suspend fun readCache(tmdbId: Int, seasonNumber: Int): TmdbCachedSeason? {
        val raw = try {
            configRepository.getString(cacheKey(tmdbId, seasonNumber))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } ?: return null
        return decode(raw)
    }

    suspend fun writeCache(
        tmdbId: Int,
        seasonNumber: Int,
        episodes: Map<Int, TmdbEpisodeDetails>,
        updatedAtEpochMs: Long = clock(),
    ) {
        configRepository.setString(
            cacheKey(tmdbId, seasonNumber),
            encode(TmdbCachedSeason(episodes, updatedAtEpochMs))
        )
    }

    /** 从 TMDB 按季批量拉取分集数据并写入缓存（结果为空时不覆盖已有缓存）。 */
    suspend fun fetchAndCache(tmdbId: Int, seasonNumber: Int, apiKey: String): Map<Int, TmdbEpisodeDetails> {
        val fresh = tmdbService.fetchSeasonEpisodes(tvId = tmdbId, seasonNumber = seasonNumber, apiKey = apiKey)
        if (fresh.isNotEmpty()) writeCache(tmdbId, seasonNumber, fresh)
        return fresh
    }

    fun isExpired(entry: TmdbCachedSeason): Boolean = entry.isExpired(nowEpochMs = clock(), ttlMs = ttlMs)
}

// ───────────────────────────── 手动修正匹配 ─────────────────────────────

/**
 * 详情页「修正影片匹配」的落库逻辑，移植自 Flutter
 * `LibraryMetadataSyncService.manualMatch` 与 `MediaRepository.consolidateTvShow`。
 */
class MediaDetailMetadataSync(
    private val appDatabase: AppDatabase,
    private val tmdbService: TmdbMetadataService,
    private val mediaRepository: MediaRepository = MediaRepository(appDatabase),
    private val episodeRepository: EpisodeRepository = EpisodeRepository(appDatabase),
) {
    /**
     * 用给定的 TMDB ID 与类型拉取详情并重置作品元数据，同时按需补偿或清理剧集。
     * 作品不存在或 TMDB 无此条目时返回 `false`；网络异常向上抛出。
     */
    suspend fun manualMatch(mediaId: String, tmdbId: Int, type: MediaType, apiKey: String): Boolean {
        val media = mediaRepository.findById(mediaId) ?: return false
        val payload = tmdbService.fetchManualMatchPayload(media, tmdbId, type, apiKey) ?: return false

        val path = media.fullPath ?: media.path
        val updated = Media.fromStored(
            id = media.id,
            title = payload.title,
            year = payload.year,
            type = payload.type.rawValue,
            path = media.path,
            fullPath = media.fullPath,
            posterPath = payload.posterPath ?: media.posterPath,
            rating = payload.rating ?: media.rating,
            details = payload.detailsJson,
            fileHash = media.fileHash,
            dateAdded = media.dateAdded,
            lastUpdated = FilmlyDateCoding.nowString(),
            isFavorite = media.isFavorite,
        )
        mediaRepository.upsert(updated)

        // 手动匹配到同一个 TMDB 剧集后，把同源里被拆散的各季合并到这一条上。
        if (payload.type == MediaType.TV) {
            consolidateTvShow(updated)
        }

        if (payload.type == MediaType.TV) {
            val parsed = MediaDetailLibrary.episodeTagFromPath(path)
            if (parsed != null) {
                // 原条目本身就是一个单集文件：把它登记为这部剧的一集。
                episodeRepository.upsert(
                    Episode(
                        id = "${updated.id}_s${parsed.seasonNumber}e${parsed.episodeNumber}",
                        showId = updated.id,
                        seasonNumber = parsed.seasonNumber,
                        episodeNumber = parsed.episodeNumber,
                        title = parsed.title,
                        path = path,
                        fullPath = path,
                    )
                )
            } else if (episodeRepository.listByShowId(updated.id).isEmpty()) {
                // 原条目没有任何分集信息时补一个默认的 S01E01，保证用户能直接播放。
                // （Flutter 版无条件补这一集，已有真实剧集的剧会多出一条指向目录的占位行；这里只在确实没有剧集时才补。）
                episodeRepository.upsert(
                    Episode(
                        id = "${updated.id}_s1e1",
                        showId = updated.id,
                        seasonNumber = 1,
                        episodeNumber = 1,
                        title = updated.title,
                        path = updated.path,
                        fullPath = updated.fullPath,
                        dateAdded = FilmlyDateCoding.nowString(),
                    )
                )
            }
        } else if (payload.type == MediaType.MOVIE) {
            // 改判为电影后清掉关联的全部剧集。
            episodeRepository.deleteByShowId(updated.id)
        }
        return true
    }

    /**
     * 把同一来源下「片名归一化后相同」或「TMDB id 相同」的其他剧集行并入 [canonical]：
     * 剧集保留各自的物理路径但改挂到同一部剧上，多余的剧集行被删除。返回被合并掉的行数。
     */
    suspend fun consolidateTvShow(canonical: Media): Int {
        if (canonical.type != MediaType.TV) return 0
        val allShows = mediaRepository.fetchAllRaw().filter { it.type == MediaType.TV }
        val canonicalScope = sourceScope(canonical)
        val canonicalTitle = normalizedShowTitle(canonical.title)
        val canonicalTmdb = canonical.tmdbId
        val duplicates = allShows.filter { item ->
            when {
                item.id == canonical.id -> false
                sourceScope(item) != canonicalScope -> false
                canonicalTitle.isNotEmpty() && normalizedShowTitle(item.title) == canonicalTitle -> true
                canonicalTmdb != null && item.tmdbId == canonicalTmdb -> true
                else -> false
            }
        }
        if (duplicates.isEmpty()) return 0

        // 保留 canonical 的 id（调用方持有它），元数据取这一组里质量最高的那一行。
        val donor = (listOf(canonical) + duplicates).sortedWith(
            compareByDescending<Media> { metadataQuality(it) }
                .thenBy { isWeakShowTitle(it.title) }
                .thenBy { it.id }
        ).first()

        val merged = Media.fromStored(
            id = canonical.id,
            title = if (isWeakShowTitle(donor.title)) canonical.title else donor.title,
            year = donor.year.ifEmpty { canonical.year },
            type = canonical.type.rawValue,
            path = canonical.path,
            fullPath = canonical.fullPath,
            posterPath = donor.posterPath ?: canonical.posterPath,
            rating = donor.rating ?: canonical.rating,
            details = mergeDetails(donor.detailsJson, canonical.detailsJson),
            fileHash = donor.fileHash ?: canonical.fileHash,
            dateAdded = donor.dateAdded.ifEmpty { canonical.dateAdded },
            lastUpdated = FilmlyDateCoding.nowString(),
            isFavorite = canonical.isFavorite || duplicates.any { it.isFavorite },
        )
        mediaRepository.upsert(merged)

        for (duplicate in duplicates) {
            appDatabase.driver.execute(
                "UPDATE episodes SET show_id = ? WHERE show_id = ?",
                listOf(SqlValue.of(canonical.id), SqlValue.of(duplicate.id))
            )
            mediaRepository.deleteById(duplicate.id)
        }
        return duplicates.size
    }

    companion object {
        private val bareSeasonTitleRegex = Regex(
            """^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$""",
            RegexOption.IGNORE_CASE
        )
        private val trailingSeasonTitleRegex = Regex(
            """(?:^|[\s._\-])(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$""",
            RegexOption.IGNORE_CASE
        )
        private val trailingSeasonTokenRegex = Regex(
            """[\s._\-]*(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)\s*$""",
            RegexOption.IGNORE_CASE
        )
        private val nonTitleCharsRegex = Regex("""[^\u4e00-\u9fff\u3400-\u4dbfa-z0-9]+""")

        /** 只是季标记（`S01` / `第一季`）或以季标记结尾的标题不能当剧名。 */
        fun isWeakShowTitle(title: String): Boolean {
            val trimmed = title.trim()
            if (trimmed.isEmpty()) return true
            return bareSeasonTitleRegex.matches(trimmed) || trailingSeasonTitleRegex.containsMatchIn(trimmed)
        }

        /** 归一化剧名：去掉结尾的季标记，使 "Game Of Thrones S01" 与 "Game Of Thrones S05" 能合并。 */
        fun normalizedShowTitle(title: String): String =
            title.trim().lowercase()
                .replace(trailingSeasonTokenRegex, "")
                .replace(nonTitleCharsRegex, "")

        /** 来源作用域：只有同一来源（同一 SMB 主机 + 共享 / 同一 WebDAV 或 Emby 基址 / 本地）内的行才会合并。 */
        fun sourceScope(media: Media): String {
            val raw = media.detailsJson
            if (raw.isNullOrEmpty()) return "local"
            val source = runCatching {
                (cacheJson.parseToJsonElement(raw) as? JsonObject)?.get("source") as? JsonObject
            }.getOrNull() ?: return "local"
            fun text(key: String): String = (source[key] as? JsonPrimitive)?.contentOrNull.orEmpty()
            val kind = if (source["kind"] == null || source["kind"] is JsonNull) "local" else text("kind")
            return when (kind) {
                "smb" -> "smb|${text("host").lowercase()}|${text("share").lowercase()}"
                "webdav" -> "webdav|${text("base").trim().lowercase()}"
                "emby" -> "emby|${text("base").trim().lowercase()}"
                else -> kind
            }
        }

        fun metadataQuality(media: Media): Int {
            var score = 0
            if (media.tmdbId != null) score += 100
            if (!media.posterPath.isNullOrEmpty()) score += 30
            if (!media.rating.isNullOrEmpty()) score += 10
            if (!media.detailsJson.isNullOrEmpty()) score += 5
            if (media.isFavorite) score += 2
            return score
        }

        /** 元数据取自 [donor]，播放来源（`source`）保留 [canonicalSource] 的。 */
        fun mergeDetails(donor: String?, canonicalSource: String?): String? {
            fun parse(raw: String?): JsonObject? =
                raw?.let { runCatching { cacheJson.parseToJsonElement(it) as? JsonObject }.getOrNull() }

            val donorMap = parse(donor)
            val sourceMap = parse(canonicalSource)
            if (donorMap == null && sourceMap == null) return donor ?: canonicalSource
            val merged = LinkedHashMap<String, JsonElement>()
            if (donorMap != null) merged.putAll(donorMap)
            sourceMap?.get("source")?.takeIf { it !is JsonNull }?.let { merged["source"] = it }
            return JsonObject(merged).toString()
        }
    }
}
