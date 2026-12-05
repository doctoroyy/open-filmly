package com.openfilmly.core.media

import com.openfilmly.core.database.SqlDriver
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.math.abs
import java.net.URLEncoder
import java.nio.charset.StandardCharsets

/**
 * TMDB 元数据刮削服务：支持电影/剧集检索、限流防重与本地媒体字段增强。
 */
data class TmdbSearchMatch(
    val tmdbId: Int,
    val title: String,
    val year: String,
    val type: MediaType,
    val overview: String,
    val posterPath: String?,
    val backdropPath: String?,
    val rating: String?,
    val genres: List<String> = emptyList(),
    val releaseDate: String? = null
)

class TmdbMetadataService(
    internal val http: HttpTransport,
    internal val baseUrl: String = "https://api.themoviedb.org/3",
    internal val imageBaseUrl: String = "https://image.tmdb.org/t/p/w500"
) {
    /**
     * 不带尺寸档位的图片基址（如 `https://image.tmdb.org/t/p`）。
     * 详情页接口（见 `TmdbMetadataServiceDetail.kt`）按 `"$imageRootUrl/<size><path>"` 拼接各档位图片地址。
     */
    val imageRootUrl: String = imageBaseUrl.trim().trimEnd('/').replace(Regex("/(?:w\\d+|original)$"), "")

    companion object {
        const val DEFAULT_API_BASE_URL = "https://api.themoviedb.org/3"
        const val DEFAULT_IMAGE_BASE_URL = "https://image.tmdb.org/t/p"

        /** 归一化 TMDB API 基址（自定义反代）；为空或不合法时回退官方默认基址。对应 Flutter `normalizeApiBaseUri`。 */
        fun normalizeApiBaseUrl(raw: String?): String = normalizeHttpBase(raw) ?: DEFAULT_API_BASE_URL

        /** 归一化 TMDB 图片基址（镜像）；为空或不合法时回退官方默认基址。对应 Flutter `normalizeImageBaseUrl`。 */
        fun normalizeImageBaseUrl(raw: String?): String = normalizeHttpBase(raw) ?: DEFAULT_IMAGE_BASE_URL

        private fun normalizeHttpBase(raw: String?): String? {
            val normalized = raw?.trim().orEmpty().trimEnd('/')
            if (normalized.isEmpty()) return null
            val uri = runCatching { java.net.URI(normalized) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return null
            if (uri.host.isNullOrEmpty()) return null
            return normalized
        }

        /**
         * 按应用配置（自定义 API 反代基址、图片镜像基址）构建客户端，对应 Flutter `tmdbMetadataProvider`。
         */
        fun configured(
            http: HttpTransport,
            apiBaseUrl: String? = null,
            imageBaseUrl: String? = null
        ): TmdbMetadataService = TmdbMetadataService(
            http = http,
            baseUrl = normalizeApiBaseUrl(apiBaseUrl),
            imageBaseUrl = normalizeImageBaseUrl(imageBaseUrl) + "/w500"
        )
    }

    private val json = Json { ignoreUnknownKeys = true }
    private val cacheMutex = Mutex()
    private val searchCache = mutableMapOf<String, TmdbSearchMatch?>()

    private val genreMap = mapOf(
        28 to "动作", 12 to "冒险", 16 to "动画", 35 to "喜剧", 80 to "犯罪",
        99 to "纪录片", 18 to "剧情", 10751 to "家庭", 14 to "奇幻", 36 to "历史",
        27 to "恐怖", 10402 to "音乐", 9648 to "悬疑", 10749 to "爱情", 878 to "科幻",
        53 to "惊悚", 10752 to "战争", 37 to "西部", 10759 to "动作冒险", 10765 to "科幻奇幻"
    )

    suspend fun searchBestMatch(
        query: String,
        year: String = "",
        preferredType: MediaType = MediaType.UNKNOWN,
        apiKey: String
    ): TmdbSearchMatch? {
        if (apiKey.isBlank() || query.isBlank()) return null

        val cacheKey = "${preferredType.rawValue}|$year|$query".lowercase()
        cacheMutex.withLock {
            if (searchCache.containsKey(cacheKey)) {
                return searchCache[cacheKey]
            }
        }

        val endpoint = when (preferredType) {
            MediaType.MOVIE -> "search/movie"
            MediaType.TV -> "search/tv"
            MediaType.UNKNOWN -> "search/multi"
        }

        val encodedQuery = URLEncoder.encode(query, StandardCharsets.UTF_8.name())
        val yearParam = if (year.isNotBlank()) {
            when (preferredType) {
                MediaType.MOVIE -> "&year=$year"
                MediaType.TV -> "&first_air_date_year=$year"
                MediaType.UNKNOWN -> ""
            }
        } else ""

        val url = "$baseUrl/$endpoint?api_key=${URLEncoder.encode(apiKey, "UTF-8")}" +
            "&query=$encodedQuery&language=zh-CN$yearParam"

        val resp = http.execute(HttpRequest(url = url))
        if (!resp.isSuccessful) return null

        val match = parseSearchResponse(resp.bodyText(), preferredType)
        cacheMutex.withLock {
            searchCache[cacheKey] = match
        }
        return match
    }

    suspend fun enrichMedia(media: Media, apiKey: String): Media {
        val match = searchBestMatch(
            query = media.title,
            year = media.year,
            preferredType = media.type,
            apiKey = apiKey
        ) ?: return media

        return media.copy(
            title = match.title.ifBlank { media.title },
            year = match.year.ifBlank { media.year },
            type = if (match.type != MediaType.UNKNOWN) match.type else media.type,
            overview = match.overview.ifBlank { media.overview.orEmpty() }.ifBlank { null },
            posterPath = match.posterPath?.let { fullImageUrl(it) } ?: media.posterPath,
            backdropPath = match.backdropPath?.let { fullImageUrl(it) } ?: media.backdropPath,
            rating = match.rating ?: media.rating,
            genres = if (match.genres.isNotEmpty()) match.genres else media.genres,
            tmdbId = match.tmdbId,
            releaseDate = match.releaseDate ?: media.releaseDate
        )
    }

    fun fullImageUrl(path: String): String =
        if (path.startsWith("http://") || path.startsWith("https://")) path
        else "$imageBaseUrl${if (path.startsWith("/")) "" else "/"}$path"

    internal fun parseSearchResponse(rawJson: String, preferredType: MediaType): TmdbSearchMatch? {
        val root = runCatching { json.parseToJsonElement(rawJson).jsonObject }.getOrNull() ?: return null
        val results = root["results"]?.jsonArray ?: return null
        val first = results.firstOrNull()?.jsonObject ?: return null

        val id = first["id"]?.jsonPrimitive?.intOrNull ?: return null
        val mediaTypeStr = first["media_type"]?.jsonPrimitive?.content ?: preferredType.rawValue
        val resolvedType = when {
            mediaTypeStr == "tv" -> MediaType.TV
            mediaTypeStr == "movie" -> MediaType.MOVIE
            preferredType != MediaType.UNKNOWN -> preferredType
            first.containsKey("first_air_date") -> MediaType.TV
            else -> MediaType.MOVIE
        }

        val title = first["title"]?.jsonPrimitive?.content
            ?: first["name"]?.jsonPrimitive?.content
            ?: first["original_title"]?.jsonPrimitive?.content
            ?: first["original_name"]?.jsonPrimitive?.content
            ?: return null

        val dateStr = first["release_date"]?.jsonPrimitive?.content
            ?: first["first_air_date"]?.jsonPrimitive?.content
        val year = dateStr?.take(4)?.takeIf { it.length == 4 }.orEmpty()

        val genreNames = first["genre_ids"]?.jsonArray?.mapNotNull { el ->
            el.jsonPrimitive.intOrNull?.let { genreMap[it] }
        } ?: emptyList()

        val voteAvg = first["vote_average"]?.jsonPrimitive?.content?.toDoubleOrNull()
        val rating = voteAvg?.takeIf { it > 0.0 }?.let { String.format(java.util.Locale.US, "%.1f", it) }

        return TmdbSearchMatch(
            tmdbId = id,
            title = title,
            year = year,
            type = resolvedType,
            overview = first["overview"]?.jsonPrimitive?.content.orEmpty(),
            posterPath = first["poster_path"]?.jsonPrimitive?.content?.takeIf { it.isNotBlank() && it != "null" },
            backdropPath = first["backdrop_path"]?.jsonPrimitive?.content?.takeIf { it.isNotBlank() && it != "null" },
            rating = rating,
            genres = genreNames,
            releaseDate = dateStr?.takeIf { it.isNotBlank() }
        )
    }
}

/** 离线 SQLite 元数据库条目（与 `scripts/build_offline_catalog.py` 生成的 `offline_catalog.db` 一致）。 */
data class OfflineCatalogEntry(
    val tmdbId: Int,
    val mediaType: MediaType,
    val title: String,
    val originalTitle: String = "",
    val year: String = "",
    val overview: String = "",
    val posterPath: String? = null,
    val backdropPath: String? = null,
    val rating: String? = null,
    val genres: List<String> = emptyList()
)

/** 可插拔本地 SQLite 离线影视元数据库（0 费用、断网可用、在线命中自动回写缓存）。 */
class OfflineMetadataCatalog(private val driver: SqlDriver) {
    private val json = Json { ignoreUnknownKeys = true }
    @Volatile private var schemaReady = false

    suspend fun ensureInitialized() {
        if (schemaReady) return
        driver.open()
        driver.execute(
            """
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
            """.trimIndent()
        )
        driver.execute("CREATE INDEX IF NOT EXISTS idx_catalog_norm_title ON catalog_entries(normalized_title);")
        schemaReady = true
    }

    suspend fun entryCount(): Int {
        ensureInitialized()
        val rows = driver.query("SELECT COUNT(*) AS cnt FROM catalog_entries;")
        return rows.firstOrNull()?.int("cnt") ?: 0
    }

    suspend fun upsert(entry: OfflineCatalogEntry, popularity: Double = 0.0) {
        ensureInitialized()
        val genresJson = buildJsonArray { entry.genres.forEach { add(JsonPrimitive(it)) } }.toString()
        val norm = normalizeTitle(entry.title.ifBlank { entry.originalTitle })
        val now = FilmlyDateCoding.nowString()
        driver.execute(
            """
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
            """.trimIndent(),
            listOf(
                SqlValue.of(entry.tmdbId),
                SqlValue.of(entry.mediaType.rawValue),
                SqlValue.of(entry.title),
                SqlValue.of(entry.originalTitle),
                SqlValue.of(norm),
                SqlValue.of(entry.year),
                SqlValue.of(entry.overview),
                SqlValue.of(entry.posterPath),
                SqlValue.of(entry.backdropPath),
                SqlValue.of(entry.rating),
                SqlValue.of(genresJson),
                SqlValue.of(popularity),
                SqlValue.of(now)
            )
        )
    }

    suspend fun searchBestMatch(
        query: String,
        type: MediaType = MediaType.UNKNOWN,
        year: String? = null,
        imageBaseUrl: String = TmdbMetadataService.DEFAULT_IMAGE_BASE_URL
    ): TmdbSearchMatch? {
        ensureInitialized()
        val cleaned = query.trim()
        if (cleaned.isEmpty()) return null
        val norm = normalizeTitle(cleaned)
        val like = "%$cleaned%"
        val normLike = "%$norm%"
        val sql = buildString {
            append("SELECT tmdb_id, media_type, title, year, overview, poster_path, backdrop_path, rating, genres_json FROM catalog_entries ")
            append("WHERE (normalized_title = ? OR title LIKE ? OR original_title LIKE ? OR normalized_title LIKE ?)")
            if (type != MediaType.UNKNOWN) append(" AND media_type = ?")
            append(" ORDER BY (CASE WHEN normalized_title = ? THEN 0 ELSE 1 END), popularity DESC LIMIT 10;")
        }
        val args = mutableListOf<SqlValue>(
            SqlValue.of(norm),
            SqlValue.of(like),
            SqlValue.of(like),
            SqlValue.of(normLike)
        )
        if (type != MediaType.UNKNOWN) args += SqlValue.of(type.rawValue)
        args += SqlValue.of(norm)
        val rows = driver.query(sql, args)
        val targetYear = year?.take(4)?.toIntOrNull()
        return rows.mapNotNull { row ->
            val id = row.int("tmdb_id") ?: return@mapNotNull null
            val rowYear = row.requiredString("year")
            val diff = if (targetYear != null) rowYear.take(4).toIntOrNull()?.let { abs(it - targetYear) } ?: 50 else 50
            val genres = runCatching {
                json.parseToJsonElement(row.requiredString("genres_json", "[]").ifBlank { "[]" }).jsonArray
                    .mapNotNull { it.jsonPrimitive.contentOrNull }
            }.getOrDefault(emptyList())
            diff to TmdbSearchMatch(
                tmdbId = id,
                title = row.requiredString("title"),
                year = rowYear,
                type = MediaType.fromRaw(row.requiredString("media_type", "movie")),
                overview = row.requiredString("overview"),
                posterPath = resolveArtwork(row.string("poster_path"), "w500", imageBaseUrl),
                backdropPath = resolveArtwork(row.string("backdrop_path"), "w780", imageBaseUrl),
                rating = row.string("rating")?.takeIf { it.isNotBlank() },
                genres = genres,
                releaseDate = rowYear.takeIf { it.isNotBlank() }
            )
        }.minByOrNull { it.first }?.second
    }

    companion object {
        fun normalizeTitle(raw: String): String {
            val lower = raw.trim().lowercase()
            return lower.replace(Regex("""[^\p{L}\p{N}]+"""), "").ifEmpty { lower }
        }

        private fun resolveArtwork(raw: String?, size: String, imageBaseUrl: String): String? {
            val trimmed = raw?.trim().orEmpty()
            if (trimmed.isEmpty()) return null
            if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) return trimmed
            val clean = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
            return "${imageBaseUrl.trimEnd('/')}/$size$clean"
        }
    }
}
