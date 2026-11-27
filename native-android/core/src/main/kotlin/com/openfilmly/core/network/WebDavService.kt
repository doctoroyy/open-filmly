package com.openfilmly.core.network

import com.openfilmly.core.models.ResourceSource
import org.w3c.dom.Element
import org.xml.sax.InputSource
import java.io.StringReader
import java.net.URLDecoder
import java.util.Base64
import javax.xml.parsers.DocumentBuilderFactory

/**
 * WebDAV 目录项描述。
 */
data class WebDavConfig(
    val baseUrl: String,
    val username: String = "",
    val password: String = ""
) {
    val normalizedBaseUrl: String get() = WebDavService.normalizeBaseUrl(baseUrl)

    val authorizationHeader: String?
        get() {
            if (username.isBlank() && password.isBlank()) return null
            val raw = "$username:$password"
            val encoded = java.util.Base64.getEncoder().encodeToString(raw.toByteArray(Charsets.UTF_8))
            return "Basic $encoded"
        }
}

data class WebDavEntry(
    val href: String,
    val name: String,
    val isDirectory: Boolean,
    val contentLength: Long = 0L,
    val contentType: String = "",
    val path: String = href
)

/**
 * WebDAV 客户端服务：支持 PROPFIND XML（含多命名空间 D: / d: / 无前缀）解析、连通性校验与目录遍历。
 */
class WebDavService(private val http: HttpTransport) {

    companion object {
        /**
         * 规范化 WebDAV 基础地址（补齐协议、保留子路径并去除尾斜杠）。
         */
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

        /**
         * 规范化目录路径，确保以 `/` 开头和结尾（根目录返回 `/`）。
         */
        fun fixSlashes(path: String): String {
            val parts = path.replace('\\', '/').split('/').filter { it.isNotEmpty() && it != "." }
            return if (parts.isEmpty()) "/" else "/${parts.joinToString("/")}/"
        }

        /**
         * 基于规范化后的基础 URL 与相对路径构造可请求的完整 WebDAV 文件地址。
         */
        fun buildFileUrl(baseUrl: String, relativePath: String): String {
            val base = normalizeBaseUrl(baseUrl).trimEnd('/')
            val cleanRel = relativePath.replace('\\', '/').trimStart('/')
            if (cleanRel.isEmpty()) return "$base/"
            val encoded = cleanRel.split('/')
                .filter { it.isNotEmpty() }
                .joinToString("/") { segment ->
                    java.net.URLEncoder.encode(segment, "UTF-8").replace("+", "%20")
                }
            val trailingSlash = if (relativePath.endsWith("/")) "/" else ""
            return if (encoded.isEmpty()) "$base/" else "$base/$encoded$trailingSlash"
        }
    }

    /**
     * 使用 [WebDavConfig] 校验连通性与认证状态；失败抛出异常。
     */
    suspend fun testConnectionOrThrow(config: WebDavConfig) {
        val base = normalizeBaseUrl(config.baseUrl)
        require(base.isNotEmpty()) { "WebDAV 地址不能为空" }
        val headers = buildMap {
            put("Depth", "0")
            config.authorizationHeader?.let { put("Authorization", it) }
        }
        val propfindResp = http.execute(
            HttpRequest(
                method = "PROPFIND",
                url = "$base/",
                headers = headers
            )
        )
        if (propfindResp.statusCode in 200..299 || propfindResp.statusCode == 207) return
        val optionsResp = http.execute(
            HttpRequest(
                method = "OPTIONS",
                url = "$base/",
                headers = config.authorizationHeader?.let { mapOf("Authorization" to it) } ?: emptyMap()
            )
        )
        if (optionsResp.statusCode !in 200..299 && optionsResp.statusCode != 207) {
            throw java.io.IOException("WebDAV 连接失败（HTTP ${propfindResp.statusCode}）")
        }
    }

    /**
     * 列出 [WebDavConfig] 下指定目录 [dirPath] 的子条目，并重写为相对 `config.baseUrl` 的规范路径（避免重复拼接子路径前缀）。
     */
    suspend fun listDir(config: WebDavConfig, dirPath: String = "/"): List<WebDavEntry> {
        val base = normalizeBaseUrl(config.baseUrl)
        require(base.isNotEmpty()) { "WebDAV 地址不能为空" }
        val cleanDir = fixSlashes(dirPath)
        val url = buildFileUrl(base, cleanDir)
        val headers = buildMap {
            put("Depth", "1")
            put("Content-Type", "application/xml; charset=utf-8")
            config.authorizationHeader?.let { put("Authorization", it) }
        }
        val response = http.execute(
            HttpRequest(
                method = "PROPFIND",
                url = url,
                headers = headers
            )
        )
        if (response.statusCode !in 200..299 && response.statusCode != 207) {
            throw java.io.IOException("WebDAV 列目录失败（HTTP ${response.statusCode}）")
        }
        val basePath = runCatching { java.net.URI(base).rawPath.orEmpty() }.getOrDefault("").trimEnd('/')
        val requestPath = if (basePath.isEmpty()) cleanDir else "$basePath$cleanDir"
        val rawEntries = parseMultiStatusXml(response.bodyText(), requestPath = requestPath)
        return rawEntries
            .filter { entry ->
                val n = entry.name.trim()
                n.isNotEmpty() && n != "." && n != ".."
            }
            .map { entry ->
                val relativeEntryPath = "$cleanDir${entry.name}${if (entry.isDirectory) "/" else ""}"
                entry.copy(path = relativeEntryPath)
            }
            .sortedWith(compareByDescending<WebDavEntry> { it.isDirectory }.thenBy { it.name.lowercase() })
    }

    suspend fun testConnection(source: ResourceSource): Boolean {
        val url = normalizeBaseUrl(source)
        val resp = http.execute(
            HttpRequest(
                url = url,
                method = "PROPFIND",
                headers = buildHeaders(source, depth = "0")
            )
        )
        return resp.statusCode in 200..299 || resp.statusCode == 207
    }

    suspend fun listDirectory(source: ResourceSource, subPath: String = ""): List<WebDavEntry> {
        val base = normalizeBaseUrl(source).trimEnd('/')
        val cleanSub = subPath.trim('/')
        val url = if (cleanSub.isEmpty()) "$base/" else "$base/$cleanSub/"

        val resp = http.execute(
            HttpRequest(
                url = url,
                method = "PROPFIND",
                headers = buildHeaders(source, depth = "1")
            )
        )
        if (resp.statusCode != 207 && !resp.isSuccessful) {
            throw IllegalStateException("WebDAV PROPFIND 失败: HTTP ${resp.statusCode}")
        }
        return parseMultiStatusXml(resp.bodyText(), requestPath = java.net.URI(url).path)
    }

    internal fun parseMultiStatusXml(xml: String, requestPath: String = "/"): List<WebDavEntry> {
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = true
        }
        val doc = factory.newDocumentBuilder().parse(InputSource(StringReader(xml)))
        val responses = doc.getElementsByTagNameNS("*", "response")
        val normalizedReqPath = normalizePath(requestPath)

        val entries = mutableListOf<WebDavEntry>()
        for (i in 0 until responses.length) {
            val node = responses.item(i) as? Element ?: continue
            val href = firstTagText(node, "href")?.trim() ?: continue
            val decodedHref = runCatching { URLDecoder.decode(href, "UTF-8") }.getOrDefault(href)
            if (normalizePath(decodedHref) == normalizedReqPath) {
                continue
            }

            val isCollection = node.getElementsByTagNameNS("*", "collection").length > 0 ||
                decodedHref.endsWith("/")
            val displayName = firstTagText(node, "displayname")?.takeIf { it.isNotBlank() }
                ?: decodedHref.trimEnd('/').substringAfterLast('/')
            val length = firstTagText(node, "getcontentlength")?.toLongOrNull() ?: 0L
            val contentType = firstTagText(node, "getcontenttype").orEmpty()

            if (displayName.isNotBlank()) {
                entries += WebDavEntry(
                    href = decodedHref,
                    name = displayName,
                    isDirectory = isCollection,
                    contentLength = length,
                    contentType = contentType
                )
            }
        }
        return entries.sortedWith(compareByDescending<WebDavEntry> { it.isDirectory }.thenBy { it.name.lowercase() })
    }

    private fun firstTagText(parent: Element, localName: String): String? {
        val list = parent.getElementsByTagNameNS("*", localName)
        return if (list.length > 0) list.item(0)?.textContent else null
    }

    private fun normalizePath(raw: String): String {
        val pathOnly = raw.substringAfter("://", raw).let {
            if (raw.contains("://")) "/${it.substringAfter('/', "")}" else it
        }
        return "/${pathOnly.trim('/')}"
    }

    private fun normalizeBaseUrl(source: ResourceSource): String {
        val raw = source.endpoint.trim()
        val withScheme = if (raw.startsWith("http://") || raw.startsWith("https://")) {
            raw
        } else {
            val scheme = source.protocolScheme.ifBlank { "http" }
            val portInt = source.port.trim().toIntOrNull() ?: 0
            val portPart = if (portInt > 0) ":$portInt" else ""
            "$scheme://$raw$portPart"
        }
        val extraPath = source.path.trim('/')
        return if (extraPath.isEmpty()) withScheme else "${withScheme.trimEnd('/')}/$extraPath"
    }

    private fun buildHeaders(source: ResourceSource, depth: String): Map<String, String> {
        val map = linkedMapOf("Depth" to depth)
        if (source.username.isNotBlank() || source.password.isNotBlank()) {
            val rawCred = "${source.username}:${source.password}"
            val encoded = Base64.getEncoder().encodeToString(rawCred.toByteArray())
            map["Authorization"] = "Basic $encoded"
        }
        return map
    }
}
