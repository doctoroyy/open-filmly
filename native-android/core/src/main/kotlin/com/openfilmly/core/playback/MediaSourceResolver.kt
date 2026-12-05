package com.openfilmly.core.playback

import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.EmbySession
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.OpenListConfig
import com.openfilmly.core.network.OpenListService
import com.openfilmly.core.network.PlaybackEmby
import com.openfilmly.core.network.PlaybackWebDav
import com.openfilmly.core.network.PlaybackWebDavClient
import com.openfilmly.core.network.PlaybackWebDavConfig
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbRangeSource
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.SmbServiceException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import java.io.File
import java.util.Locale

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

data class OpenListMediaSource(
    val baseUrl: String,
    val path: String
)

data class EmbyMediaSource(
    val baseUrl: String,
    val itemId: String
)

/**
 * 统一解析 `detailsJson["source"]` 与文件路径，兼容 SMB / WebDAV / Emby 及剧集分集继承
 * （1:1 对齐 Flutter `MediaLibraryEntryFactory.smbSourceFor / webDavSourceFor / embySourceFor / episodePlayableMedia`）。
 */
object MediaSourceMetadata {
    private val lenient = Json { ignoreUnknownKeys = true; isLenient = true }

    private fun sourceObject(media: Media): JsonObject? {
        val raw = media.detailsJson
        if (raw.isNullOrBlank()) return null
        return runCatching { lenient.parseToJsonElement(raw).jsonObject["source"] as? JsonObject }.getOrNull()
    }

    private fun JsonObject.text(key: String): String = (this[key] as? JsonPrimitive)?.contentOrNull.orEmpty()

    fun smbSourceFor(media: Media): SmbMediaSource? {
        val src = sourceObject(media)
        if (src != null && src.text("kind").lowercase(Locale.ROOT) == "smb") {
            val host = src.text("host")
            val sourcePath = src.text("path")
            // 早期行的 share 可能为空；路径本身已带共享名（`/wd-downloads/...`）时足够取流。
            // 旧版假分集留下的占位（`tv:` / `webdav:`）不是文件。
            if (host.isNotEmpty() && sourcePath.isNotEmpty() &&
                !sourcePath.startsWith("tv:") && !sourcePath.startsWith("webdav:")
            ) {
                return SmbMediaSource(
                    host = host,
                    path = sourcePath,
                    share = src.text("share"),
                    domain = src.text("domain"),
                    username = src.text("username")
                )
            }
        }

        // 兼容早期仅把 `smb://host/share/...` 存在 path 里的条目。
        for (rawUri in listOf(media.path, media.fullPath.orEmpty())) {
            if (!rawUri.lowercase(Locale.ROOT).startsWith("smb://")) continue
            val withoutScheme = rawUri.substring("smb://".length)
            val firstSlash = withoutScheme.indexOf('/')
            if (firstSlash <= 0) continue
            val host = withoutScheme.substring(0, firstSlash).substringAfterLast('@').substringBefore(':').trim()
            val serverPath = withoutScheme.substring(firstSlash)
            if (host.isEmpty() || serverPath.isEmpty()) continue
            val firstSegment = serverPath.split('/').firstOrNull { it.isNotEmpty() }.orEmpty()
            return SmbMediaSource(host = host, path = serverPath, share = firstSegment)
        }
        return null
    }

    fun webDavSourceFor(media: Media): WebDavMediaSource? {
        val src = sourceObject(media) ?: return null
        if (src.text("kind").lowercase(Locale.ROOT) != "webdav") return null
        val base = src.text("base")
        val path = src.text("path")
        return if (base.isNotEmpty() && path.isNotEmpty()) WebDavMediaSource(base, path) else null
    }

    fun openListSourceFor(media: Media): OpenListMediaSource? {
        val src = sourceObject(media) ?: return null
        if (src.text("kind").lowercase(Locale.ROOT) != "openlist") return null
        val base = src.text("base")
        val path = src.text("path")
        return if (base.isNotEmpty() && path.isNotEmpty()) OpenListMediaSource(base, path) else null
    }

    fun embySourceFor(media: Media): EmbyMediaSource? {
        val src = sourceObject(media) ?: return null
        val kind = src.text("kind").lowercase(Locale.ROOT)
        if (kind != "emby" && kind != "jellyfin") return null
        val base = src.text("base")
        val itemId = src.text("itemId")
        return if (base.isNotEmpty() && itemId.isNotEmpty()) EmbyMediaSource(base, itemId) else null
    }

    /**
     * 构造可独立交给解析器的分集载体：继承父级剧集的 SMB / WebDAV / Emby 来源，但指向分集文件。
     * 不这么做的话，网络剧集只会暴露一个不能播放的 id。
     */
    fun episodePlayableMedia(episode: Episode, show: Media): Media {
        val title = episode.title.ifBlank { show.title }

        smbSourceFor(show)?.let { smb ->
            val filePath = bestEpisodeFilePath(episode)
            val details = buildJsonObject {
                put(
                    "source",
                    buildJsonObject {
                        put("kind", "smb")
                        put("host", smb.host)
                        put("path", filePath)
                        put("share", smb.share)
                        put("domain", smb.domain)
                        put("username", smb.username)
                    }
                )
            }.toString()
            return Media(
                id = episode.id,
                title = title,
                type = MediaType.UNKNOWN,
                path = episode.path,
                fullPath = episode.fullPath,
                posterPath = show.posterPath,
                detailsJson = details
            )
        }

        webDavSourceFor(show)?.let { dav ->
            val davPath = episode.fullPath?.takeIf { it.isNotEmpty() } ?: episode.path
            val details = buildJsonObject {
                put(
                    "source",
                    buildJsonObject {
                        put("kind", "webdav")
                        put("base", dav.baseUrl)
                        put("path", davPath)
                    }
                )
            }.toString()
            return Media(
                id = episode.id,
                title = title,
                type = MediaType.UNKNOWN,
                path = episode.path,
                fullPath = episode.fullPath,
                posterPath = show.posterPath,
                detailsJson = details
            )
        }

        openListSourceFor(show)?.let { ol ->
            val olPath = episode.fullPath?.takeIf { it.isNotEmpty() } ?: episode.path
            val details = buildJsonObject {
                put(
                    "source",
                    buildJsonObject {
                        put("kind", "openlist")
                        put("base", ol.baseUrl)
                        put("path", olPath)
                    }
                )
            }.toString()
            return Media(
                id = episode.id,
                title = title,
                type = MediaType.UNKNOWN,
                path = episode.path,
                fullPath = episode.fullPath,
                posterPath = show.posterPath,
                detailsJson = details
            )
        }

        embySourceFor(show)?.let { emby ->
            val itemId = episode.fullPath?.takeIf { it.isNotEmpty() } ?: episode.path
            val details = buildJsonObject {
                put(
                    "source",
                    buildJsonObject {
                        put("kind", "emby")
                        put("base", emby.baseUrl)
                        put("itemId", itemId)
                    }
                )
            }.toString()
            return Media(
                id = episode.id,
                title = title,
                type = MediaType.UNKNOWN,
                path = episode.path,
                fullPath = episode.fullPath,
                posterPath = show.posterPath,
                detailsJson = details
            )
        }

        // 本地分集：path / fullPath 直接可播。
        return Media(
            id = episode.id,
            title = title,
            type = MediaType.UNKNOWN,
            path = episode.path,
            fullPath = episode.fullPath,
            posterPath = show.posterPath
        )
    }

    /** 选出分集最可播的文件路径（真实文件 / smb 直链优先于 `tv:smb:…:s09` 这类旧占位）。 */
    private fun bestEpisodeFilePath(episode: Episode): String {
        val candidates = listOfNotNull(episode.path, episode.fullPath).map { it.trim() }
            .filter { it.isNotEmpty() && !it.startsWith("tv:") && !it.startsWith("webdav:") }
        candidates.firstOrNull { it.lowercase(Locale.ROOT).startsWith("smb://") || TitleCleanup.isVideoFile(it) }
            ?.let { return it }
        return candidates.firstOrNull() ?: (episode.fullPath ?: episode.path)
    }
}

// ───────────────────────────── 解析错误 ─────────────────────────────

/** 片源解析错误（消息均为可直接展示的中文）。 */
sealed class PlaybackResolverException(message: String, cause: Throwable? = null) : Exception(message, cause) {
    class SmbNotConfigured(message: String, cause: Throwable? = null) : PlaybackResolverException(message, cause)
    class LocalFileNotFound(val path: String) :
        PlaybackResolverException("找不到媒体文件，可能已被移动或删除：$path")
    class NoPlayableSource : PlaybackResolverException("当前媒体条目没有可用的播放路径")
    class SmbFileNotFound(val path: String) :
        PlaybackResolverException("在 SMB 共享上找不到该文件，可能已被移动或删除：$path")
    class OpenListNotConfigured(detail: String? = null) : PlaybackResolverException(
        if (detail.isNullOrEmpty()) "OpenList 源未配置或连接失败，请先在资源库中添加 OpenList 服务器"
        else "OpenList 源连接失败：$detail"
    )
    class EmbyNotConnected(detail: String? = null) : PlaybackResolverException(
        if (detail.isNullOrEmpty()) "Emby 源未连接，请先在片源设置中登录 Emby / Jellyfin"
        else "Emby 源连接失败：$detail"
    )
    class NoEpisodes : PlaybackResolverException("该剧暂无剧集，请先扫描片源或手动匹配元数据")
}

/**
 * 根据 [Media]（兼容 `detailsJson["source"]` 与路径前缀）与来源配置，解析出播放内核可直接打开的 [PlaybackSource]。
 *
 * 解析顺序与 Flutter `PlaybackSourceResolver.resolve` 一致：SMB（经本地 HTTP Range 代理）→ WebDAV → Emby → 本地路径。
 *
 * @param smbConfigForHost 按主机查找已保存的 SMB 凭据（多台 NAS 时避免拿错账号）；返回 `null` 时回退到 [smbConfigProvider]。
 */
class PlaybackSourceResolver(
    private val smbService: SmbService? = null,
    private val proxyServer: LocalHttpRangeProxyServer? = null,
    private val smbConfigProvider: (() -> SmbConfig?)? = null,
    private val smbConfigForHost: ((String) -> SmbConfig?)? = null,
    private val webDavConfigProvider: (() -> PlaybackWebDavConfig?)? = null,
    private val webDavClientFactory: ((PlaybackWebDavConfig) -> PlaybackWebDavClient)? = null,
    private val embySessionProvider: (suspend () -> EmbySession?)? = null,
    private val openListConfigForBase: ((String) -> OpenListConfig?)? = null,
    private val openListService: OpenListService? = null,
    private val localFileExists: (String) -> Boolean = { File(it).exists() }
) {
    companion object {
        /** 外挂字幕转码上限（与 Flutter 一致：超过 16 MiB 的字幕不做内存转码）。 */
        const val MAX_SUBTITLE_BYTES: Long = 16L * 1024 * 1024

        /** 用应用配置 + 默认 HTTP 传输构造解析器（对应 Flutter `playbackSourceResolverProvider`）。 */
        fun forConfig(
            smbService: SmbService,
            proxyServer: LocalHttpRangeProxyServer,
            http: HttpTransport,
            config: () -> AppConfig,
            embySessionProvider: (suspend () -> EmbySession?)? = null
        ): PlaybackSourceResolver = PlaybackSourceResolver(
            smbService = smbService,
            proxyServer = proxyServer,
            smbConfigProvider = { PlayerSourceCredentials.smbConfig(config(), host = null) },
            smbConfigForHost = { host -> PlayerSourceCredentials.smbConfig(config(), host) },
            webDavConfigProvider = { PlayerSourceCredentials.webDavConfig(config()) },
            webDavClientFactory = { PlaybackWebDavClient(http, it) },
            embySessionProvider = embySessionProvider,
            openListConfigForBase = { base -> PlayerSourceCredentials.openListConfig(config(), base) },
            openListService = OpenListService(http)
        )
    }

    /**
     * 旧入口（保持签名兼容）：解析并包装成 [PlaybackSourceDescriptor]。
     * [config] 仅在本解析器没有注入任何凭据来源时用作凭据来源。
     */
    suspend fun resolve(
        media: Media,
        episode: Episode?,
        config: AppConfig,
        startPositionMs: Long
    ): PlaybackSourceDescriptor {
        val delegate = if (smbConfigProvider == null && smbConfigForHost == null && webDavConfigProvider == null && openListConfigForBase == null) {
            PlaybackSourceResolver(
                smbService = smbService,
                proxyServer = proxyServer,
                smbConfigProvider = { PlayerSourceCredentials.smbConfig(config, host = null) },
                smbConfigForHost = { host -> PlayerSourceCredentials.smbConfig(config, host) },
                webDavConfigProvider = { PlayerSourceCredentials.webDavConfig(config) },
                webDavClientFactory = webDavClientFactory,
                embySessionProvider = embySessionProvider,
                openListConfigForBase = { base -> PlayerSourceCredentials.openListConfig(config, base) },
                openListService = openListService ?: OpenListService(),
                localFileExists = localFileExists
            )
        } else {
            this
        }
        val effectiveTitle = episode?.let { MediaSourceMetadata.episodePlayableMedia(it, media).title } ?: media.title
        return delegate.resolve(media, episode).toDescriptor(title = effectiveTitle, startPositionMs = startPositionMs)
    }

    /** 根据媒体记录及可选分集解析最终播放地址与外挂字幕。 */
    suspend fun resolve(media: Media, episode: Episode? = null): PlaybackSource {
        val effective = episode?.let { MediaSourceMetadata.episodePlayableMedia(it, media) } ?: media

        // 1. SMB：经本地 HTTP Range 代理取流。
        MediaSourceMetadata.smbSourceFor(effective)?.let { smbSource ->
            val playPath = SmbService.normalizePlayPath(smbSource.path)
            return resolveSmbStream(smbSource, playPath, fallbackUri = effective.path)
        }

        // 2. WebDAV：播放内核直接按 HTTP(S) 取流，凭据随片源一并返回。
        MediaSourceMetadata.webDavSourceFor(effective)?.let { davSource ->
            val cfg = webDavConfigProvider?.invoke()
            // 优先用当前配置的根地址与凭据；凭据被清空或来自缓存条目时回退到入库时记录的根地址。
            val base = cfg?.url?.takeIf { it.isNotEmpty() } ?: davSource.baseUrl
            val subtitles = findWebDavSubtitles(base, davSource.path, cfg)
            return PlaybackSource(
                uri = PlaybackWebDav.buildFileUrl(base, davSource.path),
                httpHeaders = cfg?.authHeaders ?: emptyMap(),
                subtitles = subtitles,
                sourceKind = ResourceSourceType.WEBDAV
            )
        }

        // 2.5 OpenList：起播时实时请求 /api/fs/get 换取带 sign 的直链、网盘自定义 Header 与同目录外挂字幕。
        MediaSourceMetadata.openListSourceFor(effective)?.let { olSource ->
            return resolveOpenListStream(olSource)
        }

        // 3. Emby / Jellyfin。
        MediaSourceMetadata.embySourceFor(effective)?.let { embySource ->
            return resolveEmbyStream(embySource.itemId)
        }

        val targetPath = effective.fullPath?.takeIf { it.isNotEmpty() } ?: effective.path
        if (targetPath.isEmpty()) throw PlaybackResolverException.NoPlayableSource()
        // 剧集占位 id（`tv:…`）不是可播放文件，调用方必须先选定具体分集。
        if (targetPath.startsWith("tv:")) throw PlaybackResolverException.NoEpisodes()
        // 未登录时不能把 `emby|…` / `webdav|…` 当成本地文件去播。
        if (targetPath.startsWith("emby|") || effective.path.startsWith("emby|")) {
            throw PlaybackResolverException.EmbyNotConnected()
        }

        val lower = targetPath.lowercase(Locale.ROOT)
        if (lower.startsWith("emby://")) {
            return resolveEmbyStream(targetPath.substring("emby://".length).trim('/'))
        }

        if (lower.startsWith("webdav://") || lower.startsWith("webdavs://") ||
            lower.startsWith("http://") || lower.startsWith("https://")
        ) {
            val cfg = webDavConfigProvider?.invoke()
            if (lower.startsWith("webdav://") || lower.startsWith("webdavs://")) {
                val secure = lower.startsWith("webdavs://")
                val subPath = targetPath.substring(if (secure) "webdavs://".length else "webdav://".length)
                return if (cfg != null && cfg.url.isNotEmpty()) {
                    PlaybackSource(
                        uri = PlaybackWebDav.buildFileUrl(cfg.url, subPath),
                        httpHeaders = cfg.authHeaders,
                        sourceKind = ResourceSourceType.WEBDAV
                    )
                } else {
                    PlaybackSource(
                        uri = (if (secure) "https://" else "http://") + subPath,
                        sourceKind = ResourceSourceType.WEBDAV
                    )
                }
            }
            // 只有直链确实落在已配置的 WebDAV 根地址下才附带凭据，避免把账号发给无关主机。
            val headers = if (cfg != null && cfg.basicAuthHeader != null && PlaybackWebDav.isUnder(targetPath, cfg.url)) {
                cfg.authHeaders
            } else {
                emptyMap()
            }
            return PlaybackSource(uri = targetPath, httpHeaders = headers, sourceKind = ResourceSourceType.WEBDAV)
        }

        // 4. 本地文件 / content URI。
        if (lower.startsWith("content://")) {
            return PlaybackSource(uri = targetPath, sourceKind = ResourceSourceType.LOCAL)
        }
        val localPath = PlaybackUriClassifier.localFilePath(targetPath) ?: targetPath

        // 跨设备迁移来的 `/Volumes/<share>/…`（macOS 挂载路径）在本机不存在时，改走 SMB 流。
        if (localPath.startsWith("/Volumes/") && !localFileExists(localPath) && smbService != null && proxyServer != null) {
            val stored = smbConfigProvider?.invoke()
            if (stored != null && stored.host.isNotBlank()) {
                val playPath = "/" + localPath.removePrefix("/Volumes/")
                val firstSegment = playPath.split('/').firstOrNull { it.isNotEmpty() }.orEmpty()
                val remapped = SmbMediaSource(
                    host = stored.host,
                    path = playPath,
                    share = firstSegment,
                    domain = stored.domain,
                    username = stored.username
                )
                return resolveSmbStream(remapped, playPath, fallbackUri = localPath)
            }
        }

        return PlaybackSource(
            uri = PlaybackUrlBuilder.fileUri(localPath),
            subtitles = localSidecarSubtitles(localPath),
            sourceKind = ResourceSourceType.LOCAL
        )
    }

    // ───────────────────────────── SMB ─────────────────────────────

    private suspend fun resolveSmbStream(source: SmbMediaSource, playPath: String, fallbackUri: String): PlaybackSource {
        val service = smbService
        if (service != null) ensureSmbConnected(service, source)
        val proxy = proxyServer
        if (service == null || proxy == null) {
            return PlaybackSource(uri = fallbackUri, sourceKind = ResourceSourceType.SMB)
        }
        // 起播前先确认文件可打开：否则播放器只会拿到一个笼统的 HTTP 500。
        try {
            service.length(playPath)
        } catch (_: SmbServiceException.FileNotFound) {
            throw PlaybackResolverException.SmbFileNotFound(playPath)
        } catch (e: SmbServiceException) {
            throw PlaybackResolverException.SmbNotConfigured(e.message ?: "SMB 源连接失败", e)
        }
        proxy.start()
        val subtitles = findSmbSubtitles(service, proxy, playPath)
        val displayName = ExternalSubtitleFinder.basename(playPath)
        val url = proxy.urlFor(key = "smb:$playPath", displayName = displayName) {
            SmbRangeSource(service, playPath, LocalHttpRangeProxyServer.guessContentType(playPath))
        }
        return PlaybackSource(uri = url, subtitles = subtitles, sourceKind = ResourceSourceType.SMB)
    }

    /** 冷启动后按需用已保存的凭据重连目标 NAS（对齐 Flutter `_ensureSmbConnected`）。 */
    private suspend fun ensureSmbConnected(service: SmbService, source: SmbMediaSource) {
        val active = service.config
        if (service.isConnected && active != null && active.host.equals(source.host, ignoreCase = true)) return

        val wantedHost = source.host.trim()
        val stored = (if (wantedHost.isEmpty()) null else smbConfigForHost?.invoke(wantedHost))
            ?: smbConfigProvider?.invoke()
        if (stored == null || stored.host.isBlank()) {
            throw PlaybackResolverException.SmbNotConfigured("SMB 源未连接，请先在片源中添加对应的 SMB 服务器并填写凭据")
        }
        val targetHost = wantedHost.ifEmpty { stored.host }
        if (!stored.host.equals(targetHost, ignoreCase = true)) {
            // 已保存的凭据属于另一台 NAS——不要悄悄拿去登录别的主机。
            throw PlaybackResolverException.SmbNotConfigured(
                "该片源位于 $targetHost，但已保存的 SMB 凭据属于 ${stored.host}，请先添加对应的 SMB 源"
            )
        }

        // 播放路径始终以共享名开头（`/share/dir/file`），连接时不绑定默认共享，
        // 否则同一会话内切换到另一个共享上的影片会被错误地拼到旧共享下。
        val effective = SmbConfig(
            host = targetHost,
            port = stored.port,
            username = stored.username.ifEmpty { source.username.ifEmpty { "guest" } },
            password = stored.password,
            domain = stored.domain.ifEmpty { source.domain },
            share = ""
        )
        try {
            service.connect(effective)
        } catch (e: Exception) {
            throw PlaybackResolverException.SmbNotConfigured(
                e.message?.takeIf { it.startsWith("SMB") } ?: "SMB 源连接失败：${e.message ?: e.javaClass.simpleName}",
                e
            )
        }
    }

    private suspend fun findSmbSubtitles(
        service: SmbService,
        proxy: LocalHttpRangeProxyServer,
        playPath: String
    ): List<PlaybackSubtitleSource> {
        val parent = ExternalSubtitleFinder.posixDirname(playPath)
        val entries = runCatching { service.listDirectory(parent) }.getOrNull() ?: return emptyList()
        val matched = ExternalSubtitleFinder.findAmongSiblings(playPath, entries.filter { !it.isDirectory }.map { it.path })
        return matched.map { sub ->
            val fileName = ExternalSubtitleFinder.basename(sub.path)
            val normalized = runCatching {
                val length = service.length(sub.path)
                if (length <= 0 || length > MAX_SUBTITLE_BYTES) null
                else service.readRange(sub.path, 0, length - 1).takeIf { it.isNotEmpty() }
            }.getOrNull()
            val url = if (normalized != null) {
                // GBK / GB18030 字幕先转成 UTF-8，再以内存资源提供给播放内核。
                proxy.urlForBytes(SubtitleTextNormalizer.toUtf8(normalized), displayName = fileName)
            } else {
                proxy.urlFor(key = "smb:${sub.path}", displayName = fileName) {
                    SmbRangeSource(service, sub.path, LocalHttpRangeProxyServer.guessContentType(sub.path))
                }
            }
            PlaybackSubtitleSource(uri = url, title = sub.label, language = sub.languageHint)
        }
    }

    // ───────────────────────────── WebDAV ─────────────────────────────

    private suspend fun findWebDavSubtitles(
        base: String,
        mediaPath: String,
        config: PlaybackWebDavConfig?
    ): List<PlaybackSubtitleSource> {
        if (config == null) return emptyList()
        val client = webDavClientFactory?.invoke(config) ?: return emptyList()
        val normalizedMediaPath = if (mediaPath.startsWith("/")) mediaPath else "/$mediaPath"
        val entries = runCatching { client.listDir(ExternalSubtitleFinder.posixDirname(normalizedMediaPath)) }.getOrNull()
            ?: return emptyList()
        val matched = ExternalSubtitleFinder.findAmongSiblings(
            normalizedMediaPath,
            entries.filter { !it.isDirectory }.map { it.path }
        )
        return matched.map { sub ->
            val fileName = ExternalSubtitleFinder.basename(sub.path)
            val proxied = runCatching {
                val proxy = proxyServer ?: return@runCatching null
                val bytes = client.readBytes(sub.path)
                if (bytes.isEmpty() || bytes.size > MAX_SUBTITLE_BYTES) return@runCatching null
                proxy.start()
                proxy.urlForBytes(SubtitleTextNormalizer.toUtf8(bytes), displayName = fileName)
            }.getOrNull()
            PlaybackSubtitleSource(
                uri = proxied ?: PlaybackWebDav.buildFileUrl(base, sub.path),
                title = sub.label,
                language = sub.languageHint
            )
        }
    }

    // ───────────────────────────── OpenList ─────────────────────────────

    private suspend fun resolveOpenListStream(source: OpenListMediaSource): PlaybackSource {
        val cfg = openListConfigForBase?.invoke(source.baseUrl) ?: OpenListConfig(baseUrl = source.baseUrl)
        if (cfg.normalizedBaseUrl.isEmpty()) throw PlaybackResolverException.OpenListNotConfigured()
        val service = openListService ?: OpenListService()
        val info = try {
            service.getFileInfo(cfg, source.path)
        } catch (e: Exception) {
            throw PlaybackResolverException.OpenListNotConfigured(e.message ?: e.javaClass.simpleName)
        }
        val subtitles = findOpenListSubtitles(cfg, source.path, service)
        return PlaybackSource(
            uri = info.rawUrl,
            httpHeaders = info.headers,
            subtitles = subtitles,
            sourceKind = ResourceSourceType.OPENLIST
        )
    }

    private suspend fun findOpenListSubtitles(
        config: OpenListConfig,
        mediaPath: String,
        service: OpenListService
    ): List<PlaybackSubtitleSource> {
        val normalized = OpenListService.normalizeFilePath(mediaPath)
        val parentDir = ExternalSubtitleFinder.posixDirname(normalized)
        val entries = runCatching { service.listDir(config, parentDir) }.getOrNull() ?: return emptyList()
        val matched = ExternalSubtitleFinder.findAmongSiblings(
            normalized,
            entries.filter { !it.isDirectory }.map { it.path }
        )
        return matched.mapNotNull { sub ->
            val info = runCatching { service.getFileInfo(config, sub.path) }.getOrNull() ?: return@mapNotNull null
            if (info.rawUrl.isEmpty()) return@mapNotNull null
            PlaybackSubtitleSource(uri = info.rawUrl, title = sub.label, language = sub.languageHint)
        }
    }

    // ───────────────────────────── Emby ─────────────────────────────

    private suspend fun resolveEmbyStream(itemId: String): PlaybackSource {
        val provider = embySessionProvider ?: throw PlaybackResolverException.EmbyNotConnected()
        val session = try {
            provider()
        } catch (e: Exception) {
            throw PlaybackResolverException.EmbyNotConnected(e.message ?: e.javaClass.simpleName)
        } ?: throw PlaybackResolverException.EmbyNotConnected()
        // 访问令牌内嵌在取流地址里，播放内核不需要额外请求头。
        return PlaybackSource(uri = PlaybackEmby.streamUrl(session, itemId), sourceKind = ResourceSourceType.EMBY)
    }

    // ───────────────────────────── 本地 ─────────────────────────────

    /** 同目录外挂字幕（保持原始文件地址；编码归一化在挂载字幕时由 [SubtitleFileNormalizer] 完成）。 */
    private fun localSidecarSubtitles(localPath: String): List<PlaybackSubtitleSource> =
        ExternalSubtitleFinder.findFor(localPath).map {
            PlaybackSubtitleSource(uri = it.uri, title = it.label, language = it.languageHint)
        }
}

/** 从应用配置里取播放用的来源凭据（对应 Flutter `playbackSourceResolverProvider` 的三个闭包）。 */
object PlayerSourceCredentials {
    private fun cleanHost(raw: String): String {
        var value = raw.trim()
        value = value.replace(Regex("(?i)^smb://"), "")
        value = value.substringBefore('/')
        value = value.substringAfterLast('@')
        // `host:port` → host（IPv6 字面量不处理端口）。
        if (value.count { it == ':' } == 1) value = value.substringBefore(':')
        return value
    }

    /**
     * 按主机查找已保存的 SMB 凭据：先匹配已启用的 SMB 片源，再回退到旧版单一 SMB 配置（`smbHost` 等）。
     * [host] 为 `null` 时返回「默认」凭据（旧版配置，否则第一条已启用的 SMB 片源）。
     */
    fun smbConfig(config: AppConfig, host: String?): SmbConfig? {
        val wanted = host?.let(::cleanHost)?.lowercase(Locale.ROOT)
        val legacyHost = cleanHost(config.smbHost)
        val sources = config.resourceSources.filter {
            it.type == ResourceSourceType.SMB && it.enabled && cleanHost(it.endpoint).isNotEmpty()
        }
        val matched = wanted?.let { w -> sources.firstOrNull { cleanHost(it.endpoint).lowercase(Locale.ROOT) == w } }
        if (matched != null) {
            val sameAsLegacy = cleanHost(matched.endpoint).equals(legacyHost, ignoreCase = true)
            return SmbConfig(
                host = cleanHost(matched.endpoint),
                port = matched.port.trim().toIntOrNull()?.takeIf { it > 0 } ?: 445,
                username = matched.username.ifEmpty {
                    if (sameAsLegacy && config.smbUsername.isNotEmpty()) config.smbUsername else "guest"
                },
                password = matched.password.ifEmpty { if (sameAsLegacy) config.smbPassword else "" },
                domain = matched.domain.ifEmpty { if (sameAsLegacy) config.smbDomain else "" }
            )
        }
        if (legacyHost.isNotEmpty() && (wanted == null || wanted == legacyHost.lowercase(Locale.ROOT))) {
            return SmbConfig(
                host = legacyHost,
                username = config.smbUsername.ifEmpty { "guest" },
                password = config.smbPassword,
                domain = config.smbDomain
            )
        }
        // 没有按主机命中时：退回第一条已启用的 SMB 源（解析器会校验主机是否一致，不一致会明确报错）。
        if (wanted == null) {
            sources.firstOrNull()?.let { return smbConfig(config, cleanHost(it.endpoint)) }
        }
        return null
    }

    /** 当前 WebDAV 凭据：旧版单一配置优先，否则取第一条已启用的 WebDAV 片源。 */
    fun webDavConfig(config: AppConfig): PlaybackWebDavConfig? {
        if (config.webdavUrl.isNotEmpty()) {
            return PlaybackWebDavConfig(config.webdavUrl, config.webdavUsername, config.webdavPassword)
        }
        val source = config.resourceSources.firstOrNull {
            it.type == ResourceSourceType.WEBDAV && it.enabled && it.endpoint.isNotBlank()
        } ?: return null
        val raw = source.endpoint.trim()
        val withScheme = if (raw.startsWith("http://") || raw.startsWith("https://")) {
            raw
        } else {
            val port = source.port.trim().toIntOrNull()?.takeIf { it > 0 }?.let { ":$it" }.orEmpty()
            "${source.protocolScheme.ifBlank { "https" }}://$raw$port"
        }
        val extra = source.path.trim('/')
        val url = if (extra.isEmpty()) withScheme else "${withScheme.trimEnd('/')}/$extra"
        return PlaybackWebDavConfig(url, source.username, source.password)
    }

    /** 当前 Emby / Jellyfin 凭据：旧版单一配置优先，否则取第一条已启用的 Emby / Jellyfin 片源。 */
    fun embyConfig(config: AppConfig): com.openfilmly.core.network.PlaybackEmbyConfig? {
        if (config.embyUrl.isNotEmpty()) {
            return com.openfilmly.core.network.PlaybackEmbyConfig(config.embyUrl, config.embyUsername, config.embyPassword)
        }
        val source = config.resourceSources.firstOrNull {
            (it.type == ResourceSourceType.EMBY || it.type == ResourceSourceType.JELLYFIN) &&
                it.enabled && it.endpoint.isNotBlank()
        } ?: return null
        val raw = source.endpoint.trim().trimEnd('/')
        val url = if (raw.startsWith("http://") || raw.startsWith("https://")) {
            raw
        } else {
            val port = source.port.trim().toIntOrNull()?.takeIf { it > 0 } ?: 8096
            "${source.protocolScheme.ifBlank { "http" }}://$raw:$port"
        }
        return com.openfilmly.core.network.PlaybackEmbyConfig(url, source.username, source.password)
    }

    /** 按根地址查找已保存的 OpenList 凭据：优先匹配主机/根地址相同的启用来源，其次回退单字段配置或首个启用来源。 */
    fun openListConfig(config: AppConfig, targetBaseUrl: String? = null): OpenListConfig? {
        val wantedNorm = targetBaseUrl?.let { OpenListConfig.normalizeBaseUrl(it).lowercase(Locale.ROOT) }.orEmpty()
        val sources = config.resourceSources.filter {
            it.type == ResourceSourceType.OPENLIST && it.enabled && it.endpoint.isNotBlank()
        }
        val matched = if (wantedNorm.isNotEmpty()) {
            sources.firstOrNull {
                val cand = OpenListConfig.fromResourceSource(it).normalizedBaseUrl.lowercase(Locale.ROOT)
                cand == wantedNorm || cand.contains(wantedNorm.substringAfter("://").substringBefore('/'))
            }
        } else null
        if (matched != null) return OpenListConfig.fromResourceSource(matched)
        if (config.openlistUrl.isNotBlank()) {
            return OpenListConfig(config.openlistUrl, config.openlistUsername, config.openlistPassword)
        }
        sources.firstOrNull()?.let { return OpenListConfig.fromResourceSource(it) }
        return if (wantedNorm.isNotEmpty()) OpenListConfig(baseUrl = targetBaseUrl!!) else null
    }
}
