package com.openfilmly.core.network

import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.playback.PlaybackUrlBuilder
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.w3c.dom.Element
import org.xml.sax.InputSource
import java.io.StringReader
import java.net.URI
import java.util.Base64
import javax.xml.parsers.DocumentBuilderFactory

// 播放链路用到的 WebDAV / Emby 取流辅助（对应 Flutter `webdav_service.dart` / `emby_service.dart` 中与取流相关的部分）。
// 片源浏览 UI 用的 `WebDavService` / `EmbyService` 归 android-sources，这里不改它们的既有签名。

// ───────────────────────────── WebDAV ─────────────────────────────

/** WebDAV 连接参数（对应 Flutter `WebDavConfig`）。 */
data class PlaybackWebDavConfig(
    /** WebDAV 根地址，例如 `https://dav.example.com/dav`。 */
    val url: String,
    val username: String = "",
    val password: String = ""
) {
    val isComplete: Boolean get() = url.trim().isNotEmpty()

    /** HTTP Basic 鉴权头的值；没有凭据时为 `null`。 */
    val basicAuthHeader: String?
        get() {
            if (username.isEmpty() && password.isEmpty()) return null
            val token = Base64.getEncoder().encodeToString("$username:$password".toByteArray(Charsets.UTF_8))
            return "Basic $token"
        }

    /** 交给播放内核 / HTTP 客户端的鉴权头。 */
    val authHeaders: Map<String, String>
        get() = basicAuthHeader?.let { mapOf("Authorization" to it) } ?: emptyMap()
}

/** WebDAV 目录项；[path] 是相对 WebDAV 根地址的路径（已解码，以 `/` 开头）。 */
data class PlaybackWebDavEntry(
    val name: String,
    val path: String,
    val isDirectory: Boolean,
    val size: Long? = null
)

object PlaybackWebDav {
    /** 补全 scheme（缺省 https，与 Flutter `_normalizeBase` 一致）。 */
    fun normalizeBase(url: String): String {
        val trimmed = url.trim()
        return if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) trimmed else "https://$trimmed"
    }

    /**
     * 拼出文件的绝对地址：根地址 + 逐段百分号编码的相对路径（空格、中文都能正确取流）。
     */
    fun buildFileUrl(baseUrl: String, relativePath: String): String {
        val base = normalizeBase(baseUrl)
        val schemeEnd = base.indexOf("://") + 3
        val pathStart = base.indexOf('/', schemeEnd).let { if (it < 0) base.length else it }
        val origin = base.substring(0, pathStart)
        val basePath = base.substring(pathStart).substringBefore('?').substringBefore('#').trimEnd('/')
        val segments = relativePath.split('/').filter { it.isNotEmpty() }.joinToString("/") { encodeComponent(it) }
        return "$origin$basePath/$segments"
    }

    /** 对应 Dart `Uri.encodeComponent`：保留 `A-Z a-z 0-9 - _ . ! ~ * ' ( )`。 */
    fun encodeComponent(raw: String): String {
        val out = StringBuilder(raw.length * 3)
        for (byte in raw.toByteArray(Charsets.UTF_8)) {
            val c = byte.toInt() and 0xFF
            val ch = c.toChar()
            if (ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' || ch in "-_.!~*'()") {
                out.append(ch)
            } else {
                out.append('%').append("0123456789ABCDEF"[c shr 4]).append("0123456789ABCDEF"[c and 0x0F])
            }
        }
        return out.toString()
    }

    /** [candidate] 是否位于 WebDAV 根地址 [base] 之下（同 scheme / 主机 / 端口，且路径以根路径为前缀）。 */
    fun isUnder(candidate: String, base: String): Boolean {
        val baseUri = runCatching { URI(normalizeBase(base)) }.getOrNull() ?: return false
        val target = runCatching { URI(candidate) }.getOrNull()
            ?: runCatching { URI(candidate.replace(" ", "%20")) }.getOrNull()
            ?: return false
        if (!baseUri.scheme.equals(target.scheme, ignoreCase = true)) return false
        if (!(baseUri.host ?: "").equals(target.host ?: "", ignoreCase = true)) return false
        if (baseUri.port != target.port) return false
        val basePath = baseUri.path.orEmpty()
        if (basePath.isEmpty() || basePath == "/") return true
        val prefix = if (basePath.endsWith("/")) basePath else "$basePath/"
        return (target.path.orEmpty() + "/").startsWith(prefix)
    }
}

/**
 * 播放链路用的最小 WebDAV 客户端：列目录（找同名字幕）与整文件读取（字幕转码）。
 * 视频本身由播放内核直接按 HTTP(S) 取流，不经过这里。
 */
class PlaybackWebDavClient(
    private val http: HttpTransport,
    val config: PlaybackWebDavConfig
) {
    /** 列出 [dirPath]（相对根地址）下的直接子项。 */
    suspend fun listDir(dirPath: String = "/"): List<PlaybackWebDavEntry> {
        val url = PlaybackWebDav.buildFileUrl(config.url, dirPath).trimEnd('/') + "/"
        val response = http.execute(
            HttpRequest(
                url = url,
                method = "PROPFIND",
                headers = config.authHeaders + mapOf("Depth" to "1", "Content-Type" to "application/xml"),
                connectTimeoutMs = 15_000,
                readTimeoutMs = 20_000
            )
        )
        if (response.statusCode != 207 && !response.isSuccessful) {
            throw java.io.IOException("WebDAV PROPFIND 失败：HTTP ${response.statusCode}")
        }
        val basePath = decodedPath(PlaybackWebDav.normalizeBase(config.url)).trimEnd('/')
        val requestPath = decodedPath(url).trimEnd('/')
        return parse(response.bodyText(), basePath, requestPath)
    }

    /** 读取整个文件（仅用于字幕等小文件）。 */
    suspend fun readBytes(path: String): ByteArray {
        val response = http.execute(
            HttpRequest(
                url = PlaybackWebDav.buildFileUrl(config.url, path),
                headers = config.authHeaders,
                connectTimeoutMs = 15_000,
                readTimeoutMs = 30_000
            )
        )
        if (!response.isSuccessful) throw java.io.IOException("WebDAV 读取失败：HTTP ${response.statusCode}")
        return response.body
    }

    private fun parse(xml: String, basePath: String, requestPath: String): List<PlaybackWebDavEntry> {
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = true
            runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
        }
        val document = factory.newDocumentBuilder().parse(InputSource(StringReader(xml)))
        val responses = document.getElementsByTagNameNS("*", "response")
        val entries = mutableListOf<PlaybackWebDavEntry>()
        for (i in 0 until responses.length) {
            val node = responses.item(i) as? Element ?: continue
            val href = firstText(node, "href")?.trim().orEmpty()
            if (href.isEmpty()) continue
            val absolutePath = decodedPath(href)
            val normalized = absolutePath.trimEnd('/')
            if (normalized == requestPath) continue
            val isDirectory = node.getElementsByTagNameNS("*", "collection").length > 0 || absolutePath.endsWith("/")
            val relative = if (basePath.isNotEmpty() && normalized.startsWith("$basePath/")) {
                normalized.substring(basePath.length)
            } else {
                normalized
            }
            val name = normalized.substringAfterLast('/')
            if (name.isEmpty()) continue
            entries += PlaybackWebDavEntry(
                name = name,
                path = if (relative.startsWith("/")) relative else "/$relative",
                isDirectory = isDirectory,
                size = firstText(node, "getcontentlength")?.trim()?.toLongOrNull()
            )
        }
        return entries
    }

    private fun firstText(parent: Element, localName: String): String? {
        val list = parent.getElementsByTagNameNS("*", localName)
        return if (list.length > 0) list.item(0)?.textContent else null
    }

    /** 取出 URL / href 的路径部分并做百分号解码（`+` 保持原样）。 */
    private fun decodedPath(urlOrPath: String): String {
        var path = urlOrPath
        val schemeEnd = path.indexOf("://")
        if (schemeEnd > 0) {
            val slash = path.indexOf('/', schemeEnd + 3)
            path = if (slash < 0) "/" else path.substring(slash)
        }
        path = path.substringBefore('?').substringBefore('#')
        return PlaybackUrlBuilder.percentDecode(path)
    }
}

// ───────────────────────────── Emby / Jellyfin ─────────────────────────────

/** Emby / Jellyfin 连接参数（对应 Flutter `EmbyConfig`）。 */
data class PlaybackEmbyConfig(
    val url: String,
    val username: String = "",
    val password: String = ""
) {
    val isComplete: Boolean get() = url.trim().isNotEmpty()
}

object PlaybackEmby {
    fun normalizeBase(url: String): String {
        var result = url.trim()
        if (!result.startsWith("http://") && !result.startsWith("https://")) result = "http://$result"
        return result.trimEnd('/')
    }

    /** 直连取流地址（访问令牌以 `api_key` 查询参数内嵌，播放内核不需要额外请求头）。 */
    fun streamUrl(session: EmbySession, itemId: String): String =
        "${normalizeBase(session.serverBaseUrl)}/Videos/$itemId/stream" +
            "?static=true&api_key=${PlaybackWebDav.encodeComponent(session.accessToken)}"
}

/**
 * 按需登录 Emby / Jellyfin 并缓存会话（应用重启后首次播放 Emby 条目时惰性重连，对应 Flutter 解析器里的
 * `if (!session.isConnected) await session.connect(config)`）。
 */
class PlaybackEmbySessionCache(private val service: EmbyService) {
    private val mutex = Mutex()
    private var cachedConfig: PlaybackEmbyConfig? = null
    private var cachedSession: EmbySession? = null

    suspend fun session(config: PlaybackEmbyConfig): EmbySession = mutex.withLock {
        cachedSession?.takeIf { cachedConfig == config }?.let { return@withLock it }
        val source = ResourceSource(
            name = "Emby",
            type = ResourceSourceType.EMBY,
            endpoint = PlaybackEmby.normalizeBase(config.url),
            username = config.username,
            password = config.password
        )
        val session = service.authenticate(source)
        cachedConfig = config
        cachedSession = session
        session
    }

    suspend fun invalidate() = mutex.withLock {
        cachedConfig = null
        cachedSession = null
    }
}
