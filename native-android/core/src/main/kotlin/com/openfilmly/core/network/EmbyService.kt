package com.openfilmly.core.network

import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.ResourceSource
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.net.URLEncoder

/**
 * Emby / Jellyfin 服务端连接认证结果与条目模型。
 */
data class EmbySession(
    val userId: String,
    val accessToken: String,
    val serverBaseUrl: String
)

class EmbyService(private val http: HttpTransport) {
    private val json = Json { ignoreUnknownKeys = true }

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
