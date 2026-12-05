package com.openfilmly.core.network

import com.openfilmly.core.models.ResourceSource
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentHashMap

/**
 * OpenList（兼容 AList v3）连接配置。
 */
data class OpenListConfig(
    val baseUrl: String,
    val username: String = "",
    val password: String = "",
    val directoryPassword: String = ""
) {
    val normalizedBaseUrl: String
        get() = normalizeBaseUrl(baseUrl)

    companion object {
        fun normalizeBaseUrl(raw: String): String {
            val trimmed = raw.trim().trimEnd('/')
            if (trimmed.isEmpty()) return ""
            return if (trimmed.contains("://")) trimmed else "http://$trimmed"
        }

        fun fromResourceSource(source: ResourceSource): OpenListConfig {
            val ep = source.endpoint.trim()
            val fullUrl = when {
                ep.contains("://") -> ep
                source.port.isNotBlank() && !ep.contains(':') ->
                    "${source.protocolScheme.ifBlank { "http" }}://$ep:${source.port.trim()}"
                else -> "${source.protocolScheme.ifBlank { "http" }}://$ep"
            }
            return OpenListConfig(
                baseUrl = fullUrl,
                username = source.username,
                password = source.password
            )
        }
    }
}

/**
 * OpenList 目录条目（目录 `path` 以 `/` 结尾，与 `WebDavEntry` 口径一致）。
 */
data class OpenListEntry(
    val name: String,
    val path: String,
    val isDirectory: Boolean,
    val sizeBytes: Long = 0L,
    val sign: String = "",
    val thumb: String = ""
)

/**
 * OpenList 单文件实时直链与网盘自定义请求头。
 */
data class OpenListFileInfo(
    val name: String,
    val path: String,
    val rawUrl: String,
    val sign: String = "",
    val sizeBytes: Long = 0L,
    val headers: Map<String, String> = emptyMap()
)

class OpenListException(message: String, val code: Int = 0) : Exception(message)

/**
 * OpenList / AList v3 REST API 客户端（Android 与 Windows Desktop 共享）。
 *
 * 三种鉴权方式自动适配：
 * 1. `username` 和 `password` 均为空 → 匿名访问；
 * 2. `username` 为空且 `password` 非空 → 个人静态 API Token（直接写入 `Authorization`）；
 * 3. `username` 非空 → 调用 `/api/auth/login` 换取 JWT Token 并按配置缓存，业务 `code == 401` 时自动重登一次。
 */
class OpenListService(
    private val transport: HttpTransport = JdkHttpTransport()
) {
    private val json = Json { ignoreUnknownKeys = true }
    private val tokenCache = ConcurrentHashMap<String, String>()

    suspend fun testConnection(config: OpenListConfig): Boolean =
        runCatching {
            testConnectionOrThrow(config)
            true
        }.getOrDefault(false)

    suspend fun testConnection(source: ResourceSource): Boolean =
        testConnection(OpenListConfig.fromResourceSource(source))

    suspend fun testConnectionOrThrow(config: OpenListConfig) {
        listDir(config, "/")
    }

    suspend fun listDir(config: OpenListConfig, dirPath: String = "/"): List<OpenListEntry> {
        val normalizedDir = normalizeDirPath(dirPath)
        val payload = buildJsonObject {
            put("path", normalizedDir)
            put("password", config.directoryPassword)
            put("page", 1)
            put("per_page", 0)
            put("refresh", false)
        }
        val dataObj = sendAuthedJson(config, "/api/fs/list", payload)
        val contentEl = dataObj["content"]
        if (contentEl == null || contentEl is JsonNull) return emptyList()
        val array = contentEl.jsonArray
        val dirPrefix = if (normalizedDir == "/") "/" else "$normalizedDir/"

        return array.mapNotNull { el ->
            val obj = el.jsonObject
            val name = obj["name"]?.jsonPrimitive?.contentOrNull?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            val isDir = obj["is_dir"]?.jsonPrimitive?.booleanOrNull ?: false
            val size = obj["size"]?.jsonPrimitive?.longOrNull ?: 0L
            val sign = obj["sign"]?.jsonPrimitive?.contentOrNull.orEmpty()
            val thumb = obj["thumb"]?.jsonPrimitive?.contentOrNull.orEmpty()
            val rawPath = "$dirPrefix$name"
            val entryPath = if (isDir) (if (rawPath.endsWith("/")) rawPath else "$rawPath/") else rawPath
            OpenListEntry(
                name = name,
                path = entryPath,
                isDirectory = isDir,
                sizeBytes = size,
                sign = sign,
                thumb = thumb
            )
        }
    }

    suspend fun getFileInfo(config: OpenListConfig, filePath: String): OpenListFileInfo {
        val normalizedFile = normalizeFilePath(filePath)
        val payload = buildJsonObject {
            put("path", normalizedFile)
            put("password", config.directoryPassword)
        }
        val dataObj = sendAuthedJson(config, "/api/fs/get", payload)
        val name = dataObj["name"]?.jsonPrimitive?.contentOrNull ?: normalizedFile.substringAfterLast('/')
        val sign = dataObj["sign"]?.jsonPrimitive?.contentOrNull.orEmpty()
        val size = dataObj["size"]?.jsonPrimitive?.longOrNull ?: 0L
        val rawUrlField = dataObj["raw_url"]?.jsonPrimitive?.contentOrNull?.trim().orEmpty()
        val headers = parseHeaders(dataObj["header"])
        val base = config.normalizedBaseUrl

        val resolvedUrl = when {
            rawUrlField.startsWith("http://") || rawUrlField.startsWith("https://") -> rawUrlField
            rawUrlField.startsWith("/") -> "$base$rawUrlField"
            rawUrlField.isNotEmpty() -> "$base/$rawUrlField"
            else -> buildFallbackDirectUrl(base, normalizedFile, sign)
        }

        return OpenListFileInfo(
            name = name,
            path = normalizedFile,
            rawUrl = resolvedUrl,
            sign = sign,
            sizeBytes = size,
            headers = headers
        )
    }

    private suspend fun sendAuthedJson(
        config: OpenListConfig,
        endpointPath: String,
        body: JsonObject,
        allowReauth: Boolean = true
    ): JsonObject {
        val base = config.normalizedBaseUrl
        if (base.isEmpty()) throw OpenListException("OpenList 服务器地址不能为空")

        val authHeader = resolveAuthorizationHeader(config, forceRefresh = false)
        val respObj = postJson("$base$endpointPath", body, authHeader)
        val code = respObj["code"]?.jsonPrimitive?.intOrNull ?: 0
        if (code == 200) {
            return respObj["data"]?.takeIf { it !is JsonNull }?.jsonObject ?: JsonObject(emptyMap())
        }

        if (code == 401 && allowReauth && config.username.isNotBlank()) {
            tokenCache.remove(cacheKey(config))
            val freshToken = resolveAuthorizationHeader(config, forceRefresh = true)
            val retryObj = postJson("$base$endpointPath", body, freshToken)
            val retryCode = retryObj["code"]?.jsonPrimitive?.intOrNull ?: 0
            if (retryCode == 200) {
                return retryObj["data"]?.takeIf { it !is JsonNull }?.jsonObject ?: JsonObject(emptyMap())
            }
            val retryMsg = retryObj["message"]?.jsonPrimitive?.contentOrNull ?: "鉴权失败"
            throw OpenListException("OpenList 接口返回错误（$retryCode）：$retryMsg", retryCode)
        }

        val message = respObj["message"]?.jsonPrimitive?.contentOrNull ?: "未知错误"
        throw OpenListException("OpenList 接口返回错误（$code）：$message", code)
    }

    private fun cacheKey(config: OpenListConfig): String =
        "${config.normalizedBaseUrl}|${config.username}|${config.password}"

    private suspend fun resolveAuthorizationHeader(config: OpenListConfig, forceRefresh: Boolean): String? {
        val user = config.username.trim()
        val pass = config.password.trim()
        if (user.isEmpty() && pass.isEmpty()) return null
        if (user.isEmpty()) return pass

        val key = cacheKey(config)
        if (!forceRefresh) {
            tokenCache[key]?.takeIf { it.isNotEmpty() }?.let { return it }
        }

        val base = config.normalizedBaseUrl
        val loginBody = buildJsonObject {
            put("username", user)
            put("password", config.password)
        }
        val respObj = postJson("$base/api/auth/login", loginBody, authHeader = null)
        val code = respObj["code"]?.jsonPrimitive?.intOrNull ?: 0
        val token = respObj["data"]?.takeIf { it !is JsonNull }?.jsonObject
            ?.get("token")?.jsonPrimitive?.contentOrNull.orEmpty()
        if (code != 200 || token.isEmpty()) {
            val msg = respObj["message"]?.jsonPrimitive?.contentOrNull ?: "登录失败"
            throw OpenListException("OpenList 登录失败（$code）：$msg", code)
        }
        tokenCache[key] = token
        return token
    }

    private suspend fun postJson(url: String, body: JsonObject, authHeader: String?): JsonObject {
        val headers = linkedMapOf("Content-Type" to "application/json; charset=utf-8")
        if (!authHeader.isNullOrBlank()) {
            headers["Authorization"] = authHeader
        }
        val response = transport.execute(
            HttpRequest(
                url = url,
                method = "POST",
                headers = headers,
                body = body.toString().toByteArray(StandardCharsets.UTF_8)
            )
        )
        if (!response.isSuccessful) {
            throw OpenListException("OpenList 请求失败（HTTP ${response.statusCode}）：${response.bodyText().take(200)}", response.statusCode)
        }
        return runCatching { json.parseToJsonElement(response.bodyText()).jsonObject }
            .getOrElse { throw OpenListException("OpenList 响应 JSON 解析失败：${it.message}") }
    }

    companion object {
        fun normalizeDirPath(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty() || trimmed == "/") return "/"
            val withLead = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
            return withLead.trimEnd('/').ifEmpty { "/" }
        }

        fun normalizeFilePath(raw: String): String {
            val trimmed = raw.trim()
            val withLead = if (trimmed.startsWith("/")) trimmed else "/$trimmed"
            return withLead.trimEnd('/').ifEmpty { "/" }
        }

        fun parseHeaders(raw: kotlinx.serialization.json.JsonElement?): Map<String, String> {
            if (raw == null || raw is JsonNull || raw !is JsonObject) return emptyMap()
            val out = linkedMapOf<String, String>()
            for ((k, v) in raw) {
                when (v) {
                    is JsonPrimitive -> v.contentOrNull?.takeIf { it.isNotEmpty() }?.let { out[k] = it }
                    is JsonArray -> {
                        val joined = v.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
                            .filter { it.isNotEmpty() }
                            .joinToString(", ")
                        if (joined.isNotEmpty()) out[k] = joined
                    }
                    else -> Unit
                }
            }
            return out
        }

        fun buildFallbackDirectUrl(baseUrl: String, filePath: String, sign: String): String {
            val encodedPath = filePath.split('/')
                .filter { it.isNotEmpty() }
                .joinToString("/") { seg ->
                    URLEncoder.encode(seg, StandardCharsets.UTF_8.name()).replace("+", "%20")
                }
            val base = "$baseUrl/d/$encodedPath"
            if (sign.isEmpty()) return base
            val encodedSign = URLEncoder.encode(sign, StandardCharsets.UTF_8.name()).replace("+", "%20")
            return "$base?sign=$encodedSign"
        }
    }
}
