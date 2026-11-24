package com.openfilmly.core.playback

import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbRangeSource
import com.openfilmly.core.network.SmbService
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put

data class SmbMediaSource(
    val host: String,
    val path: String,
    val share: String = "",
    val domain: String = "",
    val username: String = ""
)

data class WebDavMediaSource(
    val baseUrl: String,
    val path: String
)

data class EmbyMediaSource(
    val baseUrl: String,
    val itemId: String
)

/**
 * 统一解析 `detailsJson["source"]` 与文件路径，兼容 SMB/WebDAV/Emby 及剧集分集继承。
 */
object MediaSourceMetadata {
    private val lenient = Json { ignoreUnknownKeys = true; isLenient = true }

    fun smbSourceFor(media: Media): SmbMediaSource? {
        val raw = media.detailsJson
        if (!raw.isNullOrBlank()) {
            val obj = runCatching { lenient.parseToJsonElement(raw).jsonObject }.getOrNull()
            val src = obj?.get("source") as? JsonObject
            val kind = (src?.get("kind") as? JsonPrimitive)?.contentOrNull?.lowercase().orEmpty()
            if (kind == "smb") {
                val host = (src?.get("host") as? JsonPrimitive)?.contentOrNull.orEmpty()
                val rawPath = ((src?.get("path") ?: src?.get("url")) as? JsonPrimitive)?.contentOrNull
                    ?: media.fullPath
                    ?: media.path
                val normPath = SmbService.normalizePlayPath(rawPath)
                if (host.isNotBlank() && normPath.isNotBlank()) {
                    return SmbMediaSource(
                        host = host,
                        path = normPath,
                        share = (src?.get("share") as? JsonPrimitive)?.contentOrNull.orEmpty(),
                        domain = (src?.get("domain") as? JsonPrimitive)?.contentOrNull.orEmpty(),
                        username = (src?.get("username") as? JsonPrimitive)?.contentOrNull.orEmpty()
                    )
                }
            }
        }
        val candidate = listOfNotNull(media.fullPath, media.path)
            .firstOrNull { it.lowercase().startsWith("smb://") } ?: return null
        val host = Regex("^smb://([^/@]+@)?([^/:]+)").find(candidate)?.groupValues?.getOrNull(2).orEmpty()
        val path = SmbService.normalizePlayPath(candidate)
        return if (host.isNotBlank() && path.isNotBlank()) SmbMediaSource(host = host, path = path) else null
    }

    fun webDavSourceFor(media: Media): WebDavMediaSource? {
        val raw = media.detailsJson ?: return null
        val src = runCatching { lenient.parseToJsonElement(raw).jsonObject["source"] as? JsonObject }.getOrNull()
            ?: return null
        val kind = (src["kind"] as? JsonPrimitive)?.contentOrNull?.lowercase().orEmpty()
        if (kind != "webdav") return null
        val base = (src["base"] as? JsonPrimitive)?.contentOrNull.orEmpty()
        val path = (src["path"] as? JsonPrimitive)?.contentOrNull.orEmpty()
        return if (base.isNotBlank() && path.isNotBlank()) WebDavMediaSource(base, path) else null
    }

    fun embySourceFor(media: Media): EmbyMediaSource? {
        val raw = media.detailsJson ?: return null
        val src = runCatching { lenient.parseToJsonElement(raw).jsonObject["source"] as? JsonObject }.getOrNull()
            ?: return null
        val kind = (src["kind"] as? JsonPrimitive)?.contentOrNull?.lowercase().orEmpty()
        if (kind != "emby" && kind != "jellyfin") return null
        val base = (src["base"] as? JsonPrimitive)?.contentOrNull.orEmpty()
        val itemId = (src["itemId"] as? JsonPrimitive)?.contentOrNull.orEmpty()
        return if (base.isNotBlank() && itemId.isNotBlank()) EmbyMediaSource(base, itemId) else null
    }

    fun episodePlayableMedia(episode: Episode, show: Media): Media {
        val epPath = listOfNotNull(episode.path, episode.fullPath)
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() && !it.startsWith("tv:") } ?: episode.path

        smbSourceFor(show)?.let { smb ->
            val playPath = SmbService.normalizePlayPath(epPath)
            val details = buildJsonObject {
                put(
                    "source",
                    buildJsonObject {
                        put("kind", "smb")
                        put("host", smb.host)
                        put("path", playPath)
                        put("share", smb.share)
                        put("domain", smb.domain)
                        put("username", smb.username)
                    }
                )
            }.toString()
            return show.copy(
                id = episode.id,
                title = episode.title.ifBlank { show.title },
                path = if (epPath.lowercase().startsWith("smb://")) epPath else "smb://${smb.host}$playPath",
                fullPath = playPath,
                detailsJson = details
            )
        }
        return show.copy(
            id = episode.id,
            title = episode.title.ifBlank { show.title },
            path = epPath,
            fullPath = epPath
        )
    }
}

/**
 * 将 Media/Episode 解析为 ExoPlayer / LibVLC 可直接播放的 [PlaybackSourceDescriptor]。
 */
class PlaybackSourceResolver(
    private val smbService: SmbService,
    private val proxyServer: LocalHttpRangeProxyServer
) {
    suspend fun resolve(
        media: Media,
        episode: Episode?,
        config: AppConfig,
        startPositionMs: Long
    ): PlaybackSourceDescriptor {
        val effective = if (episode != null) MediaSourceMetadata.episodePlayableMedia(episode, media) else media

        MediaSourceMetadata.smbSourceFor(effective)?.let { smbSrc ->
            val srcEntry = config.resourceSources.firstOrNull {
                it.type == ResourceSourceType.SMB &&
                    it.enabled &&
                    it.endpoint.trim().equals(smbSrc.host, ignoreCase = true)
            }
            val effectiveCfg = SmbConfig(
                host = smbSrc.host,
                port = srcEntry?.port?.toIntOrNull() ?: 445,
                username = srcEntry?.username?.ifBlank { null } ?: smbSrc.username.ifBlank { config.smbUsername.ifBlank { "guest" } },
                password = srcEntry?.password?.ifBlank { null } ?: config.smbPassword,
                domain = srcEntry?.domain?.ifBlank { null } ?: smbSrc.domain.ifBlank { config.smbDomain },
                share = smbSrc.share.ifBlank { srcEntry?.path?.trim('/') ?: config.smbShare }
            )
            if (!smbService.isConnected || smbService.currentConfig != effectiveCfg) {
                smbService.connect(effectiveCfg)
            }
            if (!proxyServer.isRunning) {
                proxyServer.start()
            }
            val rangeSrc = SmbRangeSource(smbService, smbSrc.path, mimeForPath(smbSrc.path))
            val url = proxyServer.registerSource(rangeSrc)
            return PlaybackSourceDescriptor(
                urlOrPath = url,
                title = effective.title,
                startPositionMs = startPositionMs
            )
        }

        val rawPath = effective.fullPath?.takeIf { it.isNotBlank() } ?: effective.path
        return PlaybackSourceDescriptor(
            urlOrPath = rawPath,
            title = effective.title,
            startPositionMs = startPositionMs
        )
    }

    private fun mimeForPath(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
        "mp4", "m4v", "mov" -> "video/mp4"
        "webm" -> "video/webm"
        else -> "video/x-matroska"
    }
}
