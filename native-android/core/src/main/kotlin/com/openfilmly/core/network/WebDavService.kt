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
data class WebDavEntry(
    val href: String,
    val name: String,
    val isDirectory: Boolean,
    val contentLength: Long = 0L,
    val contentType: String = ""
)

/**
 * WebDAV 客户端服务：支持 PROPFIND XML（含多命名空间 D: / d: / 无前缀）解析、连通性校验与目录遍历。
 */
class WebDavService(private val http: HttpTransport) {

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
