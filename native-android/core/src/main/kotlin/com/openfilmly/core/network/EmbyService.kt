package com.openfilmly.core.network

import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.ResourceSource
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.net.URLEncoder

/**
 * Emby / Jellyfin 服务端连接认证结果与条目模型。
 */
data class EmbyConfig(
    val serverUrl: String,
    val username: String,
    val password: String = ""
) {
    val normalizedServerUrl: String get() = EmbyService.normalizeBaseUrl(serverUrl)
}

data class EmbyMediaItem(
    val id: String,
    val name: String,
    val originalTitle: String? = null,
    val type: String,
    val overview: String? = null,
    val productionYear: Int? = null,
    val communityRating: Double? = null,
    val indexNumber: Int? = null,
    val parentIndexNumber: Int? = null,
    val hasPrimaryImage: Boolean = false,
    val hasBackdropImage: Boolean = false
) {
    val isSeries: Boolean get() = type.equals("Series", ignoreCase = true)
    val isMovie: Boolean get() = type.equals("Movie", ignoreCase = true)
    val isEpisode: Boolean get() = type.equals("Episode", ignoreCase = true)
}

data class EmbySession(
    val userId: String,
    val accessToken: String,
    val serverBaseUrl: String
)

class EmbyService(private val http: HttpTransport) {
    private val json = Json { ignoreUnknownKeys = true }

    companion object {
        fun normalizeBaseUrl(raw: String): String {
            val trimmed = raw.trim().trimEnd('/')
            if (trimmed.isEmpty()) return ""
            return if (trimmed.startsWith("http://", ignoreCase = true) ||
                trimmed.startsWith("https://", ignoreCase = true)
            ) {
                trimmed
            } else {
                "http://$trimmed"
            }
        }
    }

    /**
     * 使用用户名与密码登录 Emby/Jellyfin 服务器。
     */
    suspend fun authenticate(config: EmbyConfig): EmbySession {
        val base = normalizeBaseUrl(config.serverUrl)
        require(base.isNotEmpty()) { "服务器地址不能为空" }
        require(config.username.isNotBlank()) { "用户名不能为空" }
        val authHeader = """MediaBrowser Client="OpenFilmly", Device="Android", DeviceId="openfilmly-android", Version="1.0.0""""
        val payload = buildJsonObject {
            put("Username", config.username.trim())
            put("Pw", config.password)
        }.toString()
        val response = http.execute(
            HttpRequest(
                method = "POST",
                url = "$base/Users/AuthenticateByName",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "X-Emby-Authorization" to authHeader
                ),
                body = payload.toByteArray(Charsets.UTF_8)
            )
        )
        if (response.statusCode !in 200..299) {
            throw java.io.IOException("Emby 认证失败（HTTP ${response.statusCode}）")
        }
        val root = json.parseToJsonElement(response.bodyText()).jsonObject
        val token = root["AccessToken"]?.jsonPrimitive?.contentOrNull.orEmpty()
        val userId = root["User"]?.jsonObject?.get("Id")?.jsonPrimitive?.contentOrNull.orEmpty()
        if (token.isEmpty() || userId.isEmpty()) {
            throw java.io.IOException("Emby 返回会话信息不完整")
        }
        return EmbySession(userId = userId, accessToken = token, serverBaseUrl = base)
    }

    /**
     * 分页拉取当前用户可见的电影与剧集列表。
     */
    suspend fun fetchLibrary(session: EmbySession, pageSize: Int = 500): List<EmbyMediaItem> {
        val base = normalizeBaseUrl(session.serverBaseUrl)
        val collected = mutableListOf<EmbyMediaItem>()
        var startIndex = 0
        while (true) {
            val url = "$base/Users/${session.userId}/Items" +
                "?IncludeItemTypes=Movie,Series&Recursive=true" +
                "&Fields=Overview,OriginalTitle,ProductionYear,CommunityRating,ImageTags,BackdropImageTags" +
                "&StartIndex=$startIndex&Limit=$pageSize"
            val response = http.execute(
                HttpRequest(
                    method = "GET",
                    url = url,
                    headers = mapOf("X-Emby-Token" to session.accessToken)
                )
            )
            if (response.statusCode !in 200..299) {
                throw java.io.IOException("读取 Emby 媒体库失败（HTTP ${response.statusCode}）")
            }
            val root = json.parseToJsonElement(response.bodyText()).jsonObject
            val items = root["Items"]?.jsonArray.orEmpty().mapNotNull { parseEmbyItem(it.jsonObject) }
            collected += items
            val totalCount = root["TotalRecordCount"]?.jsonPrimitive?.intOrNull ?: collected.size
            startIndex += items.size
            if (items.isEmpty() || startIndex >= totalCount) break
        }
        return collected
    }

    /**
     * 拉取指定剧集下的所有分集条目。
     */
    suspend fun fetchEpisodes(session: EmbySession, seriesId: String): List<EmbyMediaItem> {
        val base = normalizeBaseUrl(session.serverBaseUrl)
        val url = "$base/Shows/$seriesId/Episodes?UserId=${session.userId}" +
            "&Fields=Overview,ImageTags,ParentIndexNumber,IndexNumber"
        val response = http.execute(
            HttpRequest(
                method = "GET",
                url = url,
                headers = mapOf("X-Emby-Token" to session.accessToken)
            )
        )
        if (response.statusCode !in 200..299) {
            throw java.io.IOException("读取 Emby 分集失败（HTTP ${response.statusCode}）")
        }
        val root = json.parseToJsonElement(response.bodyText()).jsonObject
        return root["Items"]?.jsonArray.orEmpty().mapNotNull { parseEmbyItem(it.jsonObject) }
    }

    fun primaryImageUrl(session: EmbySession, itemId: String, maxWidth: Int = 500): String {
        val base = normalizeBaseUrl(session.serverBaseUrl)
        return "$base/Items/$itemId/Images/Primary?maxWidth=$maxWidth&api_key=${session.accessToken}"
    }

    fun backdropImageUrl(session: EmbySession, itemId: String, maxWidth: Int = 1280): String {
        val base = normalizeBaseUrl(session.serverBaseUrl)
        return "$base/Items/$itemId/Images/Backdrop?maxWidth=$maxWidth&api_key=${session.accessToken}"
    }

    private fun parseEmbyItem(obj: JsonObject): EmbyMediaItem? {
        val id = obj["Id"]?.jsonPrimitive?.contentOrNull.orEmpty()
        val name = obj["Name"]?.jsonPrimitive?.contentOrNull.orEmpty()
        val type = obj["Type"]?.jsonPrimitive?.contentOrNull.orEmpty()
        if (id.isEmpty() || type.isEmpty()) return null
        val imageTags = obj["ImageTags"]?.jsonObject
        val backdropTags = obj["BackdropImageTags"]?.jsonArray
        return EmbyMediaItem(
            id = id,
            name = name,
            originalTitle = obj["OriginalTitle"]?.jsonPrimitive?.contentOrNull,
            type = type,
            overview = obj["Overview"]?.jsonPrimitive?.contentOrNull,
            productionYear = obj["ProductionYear"]?.jsonPrimitive?.intOrNull,
            communityRating = obj["CommunityRating"]?.jsonPrimitive?.doubleOrNull,
            indexNumber = obj["IndexNumber"]?.jsonPrimitive?.intOrNull,
            parentIndexNumber = obj["ParentIndexNumber"]?.jsonPrimitive?.intOrNull,
            hasPrimaryImage = imageTags?.containsKey("Primary") == true,
            hasBackdropImage = !backdropTags.isNullOrEmpty()
        )
    }

    suspend fun authenticate(source: ResourceSource): EmbySession {
        val base = normalizeBaseUrl(source)
        val payload = buildJsonObject {
            put("Username", source.username)
            put("Pw", source.password)
        }.toString().encodeToByteArray()

        val resp = http.execute(
            HttpRequest(
                url = "$base/Users/AuthenticateByName",
                method = "POST",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "X-Emby-Authorization" to
                        """MediaBrowser Client="OpenFilmly", Device="Android", DeviceId="openfilmly-android", Version="1.0.0""""
                ),
                body = payload
            )
        )
        if (!resp.isSuccessful) {
            throw IllegalStateException("Emby/Jellyfin 登录失败: HTTP ${resp.statusCode}")
        }

        val root = json.parseToJsonElement(resp.bodyText()).jsonObject
        val token = root["AccessToken"]?.jsonPrimitive?.content
            ?: throw IllegalStateException("Emby 响应缺少 AccessToken")
        val userId = root["User"]?.jsonObject?.get("Id")?.jsonPrimitive?.content
            ?: throw IllegalStateException("Emby 响应缺少 User.Id")

        return EmbySession(userId = userId, accessToken = token, serverBaseUrl = base)
    }

    suspend fun fetchLibraryItems(session: EmbySession, limit: Int = 200): List<Media> {
        val url = "${session.serverBaseUrl}/Users/${session.userId}/Items" +
            "?Recursive=true&IncludeItemTypes=Movie,Series&Fields=Overview,Genres,ProductionYear&Limit=$limit"
        val resp = http.execute(
            HttpRequest(
                url = url,
                headers = mapOf("X-Emby-Token" to session.accessToken)
            )
        )
        if (!resp.isSuccessful) {
            throw IllegalStateException("拉取 Emby 媒体库失败: HTTP ${resp.statusCode}")
        }
        return parseItemsResponse(resp.bodyText(), session)
    }

    internal fun parseItemsResponse(rawJson: String, session: EmbySession): List<Media> {
        val root = json.parseToJsonElement(rawJson).jsonObject
        val items = root["Items"]?.jsonArray ?: return emptyList()

        return items.mapNotNull { el ->
            val obj = el.jsonObject
            val id = obj["Id"]?.jsonPrimitive?.content ?: return@mapNotNull null
            val name = obj["Name"]?.jsonPrimitive?.content ?: return@mapNotNull null
            val typeStr = obj["Type"]?.jsonPrimitive?.content ?: ""
            val mediaType = when {
                typeStr.equals("Series", ignoreCase = true) -> MediaType.TV
                typeStr.equals("Movie", ignoreCase = true) -> MediaType.MOVIE
                else -> MediaType.UNKNOWN
            }
            val year = obj["ProductionYear"]?.jsonPrimitive?.content.orEmpty()
            val overview = obj["Overview"]?.jsonPrimitive?.content
            val rating = obj["CommunityRating"]?.jsonPrimitive?.content
            val genres = obj["Genres"]?.jsonArray?.mapNotNull { g ->
                g.jsonPrimitive.content.takeIf { it.isNotBlank() }
            } ?: emptyList()

            val streamUrl = "${session.serverBaseUrl}/Videos/$id/stream?Static=true&api_key=${URLEncoder.encode(session.accessToken, "UTF-8")}"
            val posterUrl = "${session.serverBaseUrl}/Items/$id/Images/Primary?maxWidth=600"

            Media(
                id = "emby-$id",
                title = name,
                year = year,
                type = mediaType,
                path = streamUrl,
                fullPath = streamUrl,
                posterPath = posterUrl,
                rating = rating,
                overview = overview,
                genres = genres
            )
        }
    }

    private fun normalizeBaseUrl(source: ResourceSource): String {
        val raw = source.endpoint.trim().trimEnd('/')
        return if (raw.startsWith("http://") || raw.startsWith("https://")) {
            raw
        } else {
            val scheme = source.protocolScheme.ifBlank { "http" }
            val portInt = source.port.trim().toIntOrNull() ?: 0
            val portPart = if (portInt > 0) ":$portInt" else ":8096"
            "$scheme://$raw$portPart"
        }
    }
}
