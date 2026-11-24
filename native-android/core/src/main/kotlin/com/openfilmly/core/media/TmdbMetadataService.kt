package com.openfilmly.core.media

import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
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
    private val http: HttpTransport,
    private val baseUrl: String = "https://api.themoviedb.org/3",
    private val imageBaseUrl: String = "https://image.tmdb.org/t/p/w500"
) {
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
