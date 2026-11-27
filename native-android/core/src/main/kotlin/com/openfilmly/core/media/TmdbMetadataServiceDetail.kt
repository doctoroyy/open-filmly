package com.openfilmly.core.media

import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import java.net.SocketTimeoutException
import java.net.URLEncoder

// ─────────────────────────────────────────────────────────────────────────────
// 详情页专用的 TMDB 模型与接口，逐条对应 Flutter `lib/services/metadata/tmdb_metadata_service.dart` 的
// `searchAll` / `fetchSeasonEpisodes` / `fetchEpisodeDetails` / `fetchCredits(throwOnError: true)` / `fetchDetails`
//（Swift 侧对应 `TmdbMetadataService+Detail.swift`）。
//
// 请求语义沿用 Flutter `_get`：只对传输层异常（超时 / 断连 / TLS）重试，任何 HTTP 状态码都原样交给调用方判断，
// 因此 404（TMDB 上不存在这一季）不会被白白重试三次。
// ─────────────────────────────────────────────────────────────────────────────

/** 手动修正匹配时由 TMDB 详情生成的元数据载体（对应 Flutter `TmdbMetadataPayload`）。 */
data class TmdbMetadataPayload(
    val title: String,
    val year: String,
    val type: MediaType,
    /** 完整的 w500 海报地址；TMDB 无海报时为 null。 */
    val posterPath: String?,
    val rating: String?,
    /** 写入 `media.details` 的 JSON：`source` / `tmdbId` / `overview` / `backdrop_path` / `release_date` / `genres`。 */
    val detailsJson: String,
)

/** 手动搜索结果项（对应 Flutter `TmdbSearchResult`）。 */
data class TmdbSearchResult(
    val id: Int,
    val title: String,
    val overview: String,
    /** 完整的 w500 海报地址。 */
    val posterPath: String?,
    val releaseDate: String,
    val type: MediaType,
)

/** 单集 TMDB 元数据（分集卡片与单集详情弹层）。 */
data class TmdbEpisodeDetails(
    val name: String,
    val overview: String,
    /** 完整的 w500 剧照地址。 */
    val stillUrl: String?,
    val airDate: String,
    val rating: String?,
)

/** 单个演员（详情页「相关演员」横向列表）。 */
data class TmdbCastMember(
    val name: String,
    val character: String,
    val profileUrl: String?,
)

/** TMDB 演员信息请求失败的原因分类。 */
enum class TmdbCreditsErrorKind {
    /** 未配置 TMDB API Key。 */
    MISSING_API_KEY,

    /** TMDB API Key 无效或无权限（HTTP 401 / 403）。 */
    INVALID_API_KEY,

    /** 连接或读取 TMDB 超时。 */
    TIMEOUT,

    /** 底层网络异常（断网、代理失败、DNS / TLS 异常等）。 */
    NETWORK,

    /** 其他 HTTP 非 200 响应或数据解析异常。 */
    HTTP_ERROR,
}

/** TMDB credits 接口请求失败（网络错误、超时或 HTTP 非 200）。 */
class TmdbCreditsFetchException(
    override val message: String,
    val statusCode: Int? = null,
    val kind: TmdbCreditsErrorKind = TmdbCreditsErrorKind.NETWORK,
    cause: Throwable? = null,
) : Exception(message, cause) {
    override fun toString(): String =
        if (statusCode != null) "TmdbCreditsFetchException($statusCode, $kind): $message"
        else "TmdbCreditsFetchException($kind): $message"
}

private val detailJson = Json { ignoreUnknownKeys = true; isLenient = true }

// ───────────────────────────── 手动搜索（全部 / 电影 / 电视剧） ─────────────────────────────

/**
 * 手动搜索 TMDB，返回所有命中条目。
 *
 * - [type] 为 `null` 或 [MediaType.UNKNOWN] 时电影与电视剧都搜；
 * - 关键词含非 ASCII 字符时只查 `zh-CN`，否则先 `en-US` 再 `zh-CN`；
 * - 单个请求失败被静默忽略；
 * - 结果按 `id + type` 去重，并按「有海报优先，其次发行日期倒序」稳定排序。
 */
suspend fun TmdbMetadataService.searchAll(
    query: String,
    apiKey: String,
    type: MediaType? = null,
): List<TmdbSearchResult> {
    val results = ArrayList<TmdbSearchResult>()
    val typesToSearch = if (type != null && type != MediaType.UNKNOWN) {
        listOf(type)
    } else {
        listOf(MediaType.MOVIE, MediaType.TV)
    }
    val hasNonAscii = query.any { it.code > 127 }
    val languages = if (hasNonAscii) listOf("zh-CN") else listOf("en-US", "zh-CN")

    for (searchType in typesToSearch) {
        val endpoint = if (searchType == MediaType.MOVIE) "/search/movie" else "/search/tv"
        for (language in languages) {
            val response = try {
                detailGet(endpoint, listOf("api_key" to apiKey, "query" to query, "language" to language))
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                continue
            }
            if (response.statusCode != 200) continue
            val rawResults = detailParseObject(response)?.get("results") as? JsonArray ?: continue
            if (rawResults.isEmpty()) continue

            for (raw in rawResults) {
                val item = raw as? JsonObject ?: continue
                val id = (item["id"] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull ?: continue
                if (results.any { it.id == id && it.type == searchType }) continue

                val title = if (searchType == MediaType.MOVIE) {
                    detailString(item["title"]) ?: detailString(item["original_title"])
                } else {
                    detailString(item["name"]) ?: detailString(item["original_name"])
                }.orEmpty()
                val releaseDate = detailString(
                    if (searchType == MediaType.MOVIE) item["release_date"] else item["first_air_date"]
                ).orEmpty()
                results += TmdbSearchResult(
                    id = id,
                    title = title,
                    overview = detailString(item["overview"]).orEmpty(),
                    posterPath = detailImageUrl(item["poster_path"]),
                    releaseDate = releaseDate,
                    type = searchType,
                )
            }
        }
    }

    return results.sortedWith(
        compareByDescending<TmdbSearchResult> { it.posterPath != null }
            .thenByDescending { it.releaseDate }
    )
}

// ───────────────────────────── 季 / 集元数据 ─────────────────────────────

/**
 * 一次请求拉取整季分集（中文标题 + 简介 + 剧照），以 `episode_number` 为键。
 * HTTP 非 200 或结构异常时返回空 Map；传输层失败时抛出。
 */
suspend fun TmdbMetadataService.fetchSeasonEpisodes(
    tvId: Int,
    seasonNumber: Int,
    apiKey: String,
): Map<Int, TmdbEpisodeDetails> {
    val response = detailGet(
        "/tv/$tvId/season/$seasonNumber",
        listOf("api_key" to apiKey, "language" to "zh-CN")
    )
    if (response.statusCode != 200) return emptyMap()
    val list = detailParseObject(response)?.get("episodes") as? JsonArray ?: return emptyMap()

    val out = LinkedHashMap<Int, TmdbEpisodeDetails>()
    for (raw in list) {
        val item = raw as? JsonObject ?: continue
        val number = detailString(item["episode_number"])?.toIntOrNull() ?: continue
        out[number] = detailMapEpisode(item)
    }
    return out
}

/** 拉取单集元数据；TMDB 上不存在（HTTP 非 200）时返回 `null`，传输层失败时抛出。 */
suspend fun TmdbMetadataService.fetchEpisodeDetailsIfAvailable(
    tvId: Int,
    seasonNumber: Int,
    episodeNumber: Int,
    apiKey: String,
): TmdbEpisodeDetails? {
    val response = detailGet(
        "/tv/$tvId/season/$seasonNumber/episode/$episodeNumber",
        listOf("api_key" to apiKey, "language" to "zh-CN")
    )
    if (response.statusCode != 200) return null
    val decoded = detailParseObject(response) ?: return null
    return detailMapEpisode(decoded)
}

// ───────────────────────────── 演员 ─────────────────────────────

/**
 * 详情页「相关演员」栏的主演列表。
 *
 * 失败时抛出带分类的 [TmdbCreditsFetchException]，供界面区分
 * 「正常无演员数据」与「超时 / 断网 / Key 无效 / 其他 HTTP 错误」。
 */
suspend fun TmdbMetadataService.fetchCreditsForDetail(
    tmdbId: Int,
    type: MediaType,
    apiKey: String,
    limit: Int = 12,
    profileImageSize: String = "w185",
): List<TmdbCastMember> {
    val kind = if (type == MediaType.TV) "tv" else "movie"
    val response = try {
        detailGet("/$kind/$tmdbId/credits", listOf("api_key" to apiKey, "language" to "zh-CN"))
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: SocketTimeoutException) {
        throw TmdbCreditsFetchException("连接 TMDB 超时：$error", kind = TmdbCreditsErrorKind.TIMEOUT, cause = error)
    } catch (error: Exception) {
        throw TmdbCreditsFetchException("获取演员信息失败：$error", kind = TmdbCreditsErrorKind.NETWORK, cause = error)
    }

    if (response.statusCode != 200) {
        val errorKind = if (response.statusCode == 401 || response.statusCode == 403) {
            TmdbCreditsErrorKind.INVALID_API_KEY
        } else {
            TmdbCreditsErrorKind.HTTP_ERROR
        }
        throw TmdbCreditsFetchException(
            "TMDB credits 接口返回 HTTP ${response.statusCode}",
            statusCode = response.statusCode,
            kind = errorKind,
        )
    }

    val decoded = try {
        detailJson.parseToJsonElement(response.bodyText())
    } catch (error: Exception) {
        throw TmdbCreditsFetchException(
            "解析演员 JSON 失败：$error",
            kind = TmdbCreditsErrorKind.HTTP_ERROR,
            cause = error,
        )
    }
    val cast = (decoded as? JsonObject)?.get("cast") as? JsonArray ?: return emptyList()

    return cast.asSequence()
        .mapNotNull { it as? JsonObject }
        .take(maxOf(0, limit))
        .map { item ->
            TmdbCastMember(
                name = detailString(item["name"]).orEmpty(),
                character = detailString(item["character"]).orEmpty(),
                profileUrl = detailImageUrl(item["profile_path"], size = profileImageSize),
            )
        }
        .filter { it.name.isNotEmpty() }
        .toList()
}

// ───────────────────────────── 手动修正匹配 ─────────────────────────────

/**
 * 用指定的 TMDB ID 与类型拉取详情，生成与 Flutter `fetchDetails` 同构的元数据载体：
 * `detailsJson` 保留原条目的 `source`（SMB / WebDAV / Emby 播放凭证），
 * 并写入 `tmdbId` / `overview` / `backdrop_path`（TMDB 原始相对路径）/ `release_date` / `genres`。
 * TMDB 无此条目（HTTP 非 200）时返回 `null`；传输层失败时抛出。
 */
suspend fun TmdbMetadataService.fetchManualMatchPayload(
    media: Media,
    tmdbId: Int,
    type: MediaType,
    apiKey: String,
): TmdbMetadataPayload? {
    val endpoint = if (type == MediaType.TV) "/tv/$tmdbId" else "/movie/$tmdbId"
    val response = detailGet(endpoint, listOf("api_key" to apiKey, "language" to "zh-CN"))
    if (response.statusCode != 200) return null
    val details = detailParseObject(response) ?: return null
    return TmdbDetailParsing.manualMatchPayload(media, tmdbId, type, details, imageRootUrl)
}

/** TMDB 详情 JSON → 元数据载体的纯解析逻辑（便于单测）。 */
object TmdbDetailParsing {
    fun manualMatchPayload(
        media: Media,
        tmdbId: Int,
        type: MediaType,
        details: JsonObject,
        imageRootUrl: String = TmdbMetadataService.DEFAULT_IMAGE_BASE_URL,
    ): TmdbMetadataPayload {
        val title: String
        val rawDate: String
        when (type) {
            MediaType.MOVIE -> {
                title = detailString(details["title"]) ?: detailString(details["name"]) ?: media.title
                rawDate = detailString(details["release_date"]) ?: detailString(details["first_air_date"]) ?: ""
            }

            MediaType.TV -> {
                title = detailString(details["name"]) ?: detailString(details["title"]) ?: media.title
                rawDate = detailString(details["first_air_date"]) ?: detailString(details["release_date"]) ?: ""
            }

            MediaType.UNKNOWN -> {
                title = media.title
                rawDate = ""
            }
        }
        val extractedYear = if (rawDate.length >= 4) rawDate.substring(0, 4) else ""
        val year = if (type == MediaType.UNKNOWN) media.year else extractedYear

        val out = LinkedHashMap<String, JsonElement>()
        // 重新生成 details 时保留原条目的播放来源。
        existingSource(media.detailsJson)?.let { out["source"] = it }
        out["tmdbId"] = JsonPrimitive(tmdbId)
        detailString(details["overview"])?.let { out["overview"] = JsonPrimitive(it) }
        detailString(details["backdrop_path"])?.let { out["backdrop_path"] = JsonPrimitive(it) }
        if (type != MediaType.UNKNOWN && rawDate.isNotEmpty()) out["release_date"] = JsonPrimitive(rawDate)
        out["genres"] = JsonArray(genreNames(details["genres"]).map { JsonPrimitive(it) })

        return TmdbMetadataPayload(
            title = title,
            year = year.ifEmpty { media.year },
            type = type,
            posterPath = imageUrl(details["poster_path"], imageRootUrl),
            rating = MediaLibraryBrowser.formatRating(detailString(details["vote_average"])),
            detailsJson = JsonObject(out).toString(),
        )
    }

    /** 整季接口响应里的单集对象 / 单集接口响应 → [TmdbEpisodeDetails]。 */
    fun episode(
        decoded: JsonObject,
        imageRootUrl: String = TmdbMetadataService.DEFAULT_IMAGE_BASE_URL,
    ): TmdbEpisodeDetails = TmdbEpisodeDetails(
        name = detailString(decoded["name"]).orEmpty(),
        overview = detailString(decoded["overview"]).orEmpty(),
        stillUrl = imageUrl(decoded["still_path"], imageRootUrl),
        airDate = detailString(decoded["air_date"]).orEmpty(),
        rating = MediaLibraryBrowser.formatRating(detailString(decoded["vote_average"])),
    )

    internal fun imageUrl(rawPath: JsonElement?, imageRootUrl: String, size: String = "w500"): String? {
        val value = detailString(rawPath)
        if (value.isNullOrEmpty() || value == "null") return null
        return "$imageRootUrl/$size$value"
    }

    private fun existingSource(detailsJson: String?): JsonElement? {
        if (detailsJson.isNullOrBlank()) return null
        val obj = runCatching { detailJson.parseToJsonElement(detailsJson) as? JsonObject }.getOrNull()
        return obj?.get("source")?.takeIf { it !is JsonNull }
    }

    private fun genreNames(raw: JsonElement?): List<String> {
        val list = raw as? JsonArray ?: return emptyList()
        return list.mapNotNull { genre ->
            when (genre) {
                is JsonObject -> detailString(genre["name"])
                is JsonPrimitive -> detailString(genre)
                else -> null
            }?.takeIf { it.isNotEmpty() }
        }
    }
}

// ───────────────────────────── 内部辅助 ─────────────────────────────

/**
 * GET 请求：仅对传输层异常重试（最多 [maxAttempts] 次，间隔 250ms × 次数），任意 HTTP 状态码原样返回。
 */
internal suspend fun TmdbMetadataService.detailGet(
    endpoint: String,
    query: List<Pair<String, String>>,
    maxAttempts: Int = 3,
): HttpResponse {
    val url = detailBuildUrl(baseUrl, endpoint, query)
    var lastError: Exception? = null
    val attempts = maxOf(1, maxAttempts)
    for (attempt in 1..attempts) {
        try {
            return http.execute(HttpRequest(url = url, connectTimeoutMs = 20_000, readTimeoutMs = 20_000))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            lastError = error
        }
        if (attempt < attempts) delay(250L * attempt)
    }
    throw lastError ?: IllegalStateException("TMDB request failed: $url")
}

internal fun detailBuildUrl(baseUrl: String, endpoint: String, query: List<Pair<String, String>>): String {
    val base = baseUrl.trim().trimEnd('/')
    val path = if (endpoint.startsWith("/")) endpoint else "/$endpoint"
    val encoded = query.joinToString("&") { (key, value) ->
        "${detailEncode(key)}=${detailEncode(value)}"
    }
    return if (encoded.isEmpty()) "$base$path" else "$base$path?$encoded"
}

private fun detailEncode(value: String): String =
    URLEncoder.encode(value, "UTF-8").replace("+", "%20")

private fun detailParseObject(response: HttpResponse): JsonObject? =
    runCatching { detailJson.parseToJsonElement(response.bodyText()) as? JsonObject }.getOrNull()

private fun TmdbMetadataService.detailMapEpisode(decoded: JsonObject): TmdbEpisodeDetails =
    TmdbDetailParsing.episode(decoded, imageRootUrl)

private fun TmdbMetadataService.detailImageUrl(rawPath: JsonElement?, size: String = "w500"): String? =
    TmdbDetailParsing.imageUrl(rawPath, imageRootUrl, size)

/** 等价于 Dart 的 `value?.toString()`：`null` / JSON null 归一为 `null`，数字与布尔取字面量。 */
internal fun detailString(value: JsonElement?): String? = when (value) {
    null, is JsonNull -> null
    is JsonPrimitive -> value.content
    else -> null
}
