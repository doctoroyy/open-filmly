package com.openfilmly.core.llm

import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.JdkHttpTransport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import java.io.BufferedReader
import java.io.IOException
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL

// ─────────────────────────────────────────────────────────────────────────────
// JSON 取值辅助：语义对齐 Dart 的 `map['k']?.toString()` / `as num?` / `is Map` 判定。
// ─────────────────────────────────────────────────────────────────────────────

internal object LlmJson {
    val json = Json { ignoreUnknownKeys = true }
    val emptyObject = JsonObject(emptyMap())

    /** 解析任意 JSON 文本；格式错误时抛 [SerializationException]。 */
    fun parse(raw: String): JsonElement = json.parseToJsonElement(raw)

    /** 解析为 JSON 对象；不是对象或格式错误时返回 null。 */
    fun parseObject(raw: String?): JsonObject? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        return runCatching { parse(trimmed) as? JsonObject }.getOrNull()
    }

    /** 文本是否为一段完整合法的 JSON。 */
    fun isCompleteJson(raw: String): Boolean = runCatching { parse(raw) }.isSuccess

    /**
     * 把工具调用参数规整为 JSON 对象文本（对应 Flutter `asStringDynamicMap`）：
     * 对象原样输出；字符串按 JSON 解析后为对象才保留；其余一律 `{}`。
     */
    fun argumentsJson(raw: JsonElement?): String = when (raw) {
        is JsonObject -> raw.toString()
        is JsonPrimitive -> if (raw.isString) parseObject(raw.content)?.toString() ?: "{}" else "{}"
        else -> "{}"
    }

    /** 同上，输入为流式拼接出来的原始文本。 */
    fun argumentsJson(raw: String): String = parseObject(raw)?.toString() ?: "{}"
}

internal fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject

internal fun JsonObject.arr(key: String): JsonArray? = this[key] as? JsonArray

/** Dart `map[key]?.toString()`：null / JSON null → null；基本类型取内容；对象与数组取其 JSON 文本。 */
internal fun JsonObject.str(key: String): String? = when (val value = this[key]) {
    null, JsonNull -> null
    is JsonPrimitive -> value.content
    else -> value.toString()
}

/** Dart `(map[key] as num?)?.toInt()`，但对非数字值返回 null 而不是抛类型错误。 */
internal fun JsonObject.int(key: String): Int? {
    val primitive = this[key] as? JsonPrimitive ?: return null
    if (primitive is JsonNull || primitive.isString) return null
    return primitive.longOrNull?.toInt() ?: primitive.doubleOrNull?.toInt()
}

// ─────────────────────────────────────────────────────────────────────────────
// 错误脱敏与映射（移植自 Flutter `LlmHttpSupport`，并同步 Swift `LlmErrorMapping` 的修正）。
// ─────────────────────────────────────────────────────────────────────────────

/** 供三个适配器、设置页与各调用方复用的错误脱敏与映射工具。 */
object LlmHttpSupport {
    private val bearerToken = Regex("""Bearer\s+[^\s"']+""")
    private val googleKey = Regex("""AIza[0-9A-Za-z_\-]{10,}""")
    private val skKey = Regex("""sk-[0-9A-Za-z_\-]{10,}""")
    private val namedKey = Regex(
        """(?:api[_-]?key|x-api-key|x-goog-api-key)\s*[:=]\s*[^\s,;]+""",
        RegexOption.IGNORE_CASE
    )
    private val queryKey = Regex("""([?&]key=)[^\s&"']+""")

    /** 对错误文本进行严格脱敏，确保绝不在异常信息或日志中泄露 API Key。 */
    fun sanitizeErrorText(raw: String, apiKey: String? = null): String {
        var sanitized = raw
        val trimmedKey = apiKey?.trim().orEmpty()
        if (trimmedKey.isNotEmpty()) {
            sanitized = sanitized.replace(trimmedKey, "***")
        }
        // 兜底清除常见服务商 Key 前缀、Bearer 令牌与 URL 查询串中的 key
        sanitized = bearerToken.replace(sanitized) { "Bearer ***" }
        sanitized = googleKey.replace(sanitized) { "***" }
        sanitized = skKey.replace(sanitized) { "***" }
        sanitized = namedKey.replace(sanitized) { "api_key=***" }
        sanitized = queryKey.replace(sanitized) { "${it.groupValues[1]}***" }
        return sanitized.trim()
    }

    /** 从上游错误响应体中提取可读摘要，已做脱敏与长度截断。 */
    fun extractUpstreamDetail(body: String, apiKey: String? = null): String {
        val trimmed = body.trim()
        if (trimmed.isEmpty()) return ""
        val decoded = runCatching { LlmJson.parse(trimmed) }.getOrNull() ?: return ""
        // 部分网关（如 Gemini 批量接口）会把错误对象包在数组里
        val root = when (decoded) {
            is JsonObject -> decoded
            is JsonArray -> decoded.firstOrNull() as? JsonObject
            else -> null
        } ?: return ""

        var rawMessage: String? = when (val error = root["error"]) {
            is JsonObject -> error.str("message")
            is JsonPrimitive -> if (error.isString) error.content else null
            else -> null
        }
        if (rawMessage == null) {
            rawMessage = root.str("message") ?: root.str("detail")
        }
        if (rawMessage.isNullOrBlank()) return ""
        val clean = sanitizeErrorText(rawMessage, apiKey)
        return if (clean.length > 160) "${clean.take(160)}…" else clean
    }

    /** 将 HTTP 状态码统一映射为 [LlmException]。 */
    fun mapStatusError(statusCode: Int, body: String, apiKey: String? = null): LlmException {
        val detail = extractUpstreamDetail(body, apiKey)
        val detailSuffix = if (detail.isEmpty()) "" else "（$detail）"

        if (statusCode == 401 || statusCode == 403) {
            return LlmException(
                kind = LlmErrorKind.AUTH,
                message = "API Key 无效或无访问权限（HTTP $statusCode），请检查 AI 设置。",
                statusCode = statusCode
            )
        }
        if (statusCode == 429) {
            return LlmException(
                kind = LlmErrorKind.RATE_LIMIT,
                message = "请求过于频繁或配额已耗尽（HTTP 429），请稍后重试或切换模型。",
                statusCode = statusCode
            )
        }
        if (statusCode == 400 || statusCode == 422) {
            if (looksLikeAuthError(body)) {
                return LlmException(
                    kind = LlmErrorKind.AUTH,
                    message = "API Key 无效或无访问权限（HTTP $statusCode），请检查 AI 设置。",
                    statusCode = statusCode
                )
            }
            return LlmException(
                kind = LlmErrorKind.BAD_REQUEST,
                message = "模型请求参数有误（HTTP $statusCode）$detailSuffix",
                statusCode = statusCode
            )
        }
        if (statusCode in 500..599) {
            return LlmException(
                kind = LlmErrorKind.SERVER,
                message = "模型服务端暂时异常（HTTP $statusCode），请稍后重试。",
                statusCode = statusCode
            )
        }
        return LlmException(
            kind = LlmErrorKind.UNKNOWN,
            message = "模型请求失败（HTTP $statusCode）$detailSuffix",
            statusCode = statusCode
        )
    }

    /**
     * 将传输层或解析层异常统一映射为 [LlmException]。
     * 协程取消不是业务错误：调用方应先判断 [isCancellation] 并原样向上抛出。
     */
    fun mapTransportError(error: Throwable, apiKey: String? = null): LlmException {
        var cursor: Throwable? = error
        var depth = 0
        while (cursor != null && depth < 6) {
            when (cursor) {
                is LlmException -> return cursor
                is SocketTimeoutException, is TimeoutCancellationException -> return LlmException(
                    kind = LlmErrorKind.TIMEOUT,
                    message = "连接模型服务超时，请检查网络或代理设置后重试。"
                )
                is SerializationException -> return LlmException(
                    kind = LlmErrorKind.UNKNOWN,
                    message = "模型返回格式异常，无法解析响应内容。"
                )
                is IOException -> return LlmException(
                    kind = LlmErrorKind.NETWORK,
                    message = "无法连接到模型服务，请检查网络、本地服务或代理设置。"
                )
            }
            cursor = cursor.cause
            depth += 1
        }
        val detail = sanitizeErrorText(describe(error), apiKey)
        return LlmException(
            kind = LlmErrorKind.UNKNOWN,
            message = if (detail.isEmpty()) "模型调用发生未知错误，请稍后重试。" else "模型调用异常：$detail"
        )
    }

    /** 异常的可读描述（等价 Dart 的 `'$error'`）。 */
    fun describe(error: Throwable): String =
        error.message?.trim()?.takeIf { it.isNotEmpty() } ?: error.toString()

    /** 是否为协程取消（超时取消属于业务超时，不算）。 */
    fun isCancellation(error: Throwable): Boolean =
        error is CancellationException && error !is TimeoutCancellationException

    private fun looksLikeAuthError(body: String): Boolean {
        val lower = body.lowercase()
        return lower.contains("api_key_invalid") ||
            lower.contains("api key not valid") ||
            lower.contains("api key expired") ||
            lower.contains("invalid api key") ||
            lower.contains("incorrect api key")
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// 流式 HTTP 传输。
// ─────────────────────────────────────────────────────────────────────────────

/** 一次流式 HTTP 响应：状态码、Content-Type 与可逐行读取的正文。 */
interface LlmStreamResponse {
    val statusCode: Int

    /** 小写标准化后的 Content-Type。 */
    val contentType: String

    /** 读取下一行（不含换行符）；流结束返回 null。 */
    suspend fun readLine(): String?

    /** 读取剩余全部正文。 */
    suspend fun readRemaining(): String
}

/**
 * 支持边收边读的 HTTP 传输。[HttpTransport] 的实现类同时实现本接口即可获得真正的流式输出；
 * 未实现时各适配器退化为「整段响应收完后按行回放」，事件协议不变（单测的 Mock 传输走这条路径）。
 */
interface LlmStreamTransport {
    /** 发起请求，并在连接存续期间以 [consume] 消费响应；[consume] 返回或被取消后连接即关闭。 */
    suspend fun <T> stream(request: HttpRequest, consume: suspend (LlmStreamResponse) -> T): T
}

/** 把整段缓冲响应包装成 [LlmStreamResponse]。 */
internal class LlmBufferedStreamResponse(response: HttpResponse) : LlmStreamResponse {
    override val statusCode: Int = response.statusCode
    override val contentType: String = (response.headerIgnoreCase("content-type") ?: "").lowercase()
    private val lines: List<String> = response.bodyText().lines()
    private var cursor = 0

    override suspend fun readLine(): String? = if (cursor < lines.size) lines[cursor++] else null

    override suspend fun readRemaining(): String {
        val rest = lines.subList(cursor, lines.size).joinToString("\n")
        cursor = lines.size
        return rest
    }
}

/**
 * 基于 JDK `HttpURLConnection` 的流式传输（JVM 与 Android 通用，零三方依赖）。
 * 协程被取消时立即断开连接，使阻塞中的读取马上返回，实现「停止生成」的即时中止。
 */
object LlmJdkStreamTransport : LlmStreamTransport {
    override suspend fun <T> stream(
        request: HttpRequest,
        consume: suspend (LlmStreamResponse) -> T
    ): T = coroutineScope {
        val connection = withContext(Dispatchers.IO) {
            (URL(request.url).openConnection() as HttpURLConnection).apply {
                requestMethod = request.method
                connectTimeout = request.connectTimeoutMs
                readTimeout = request.readTimeoutMs
                instanceFollowRedirects = true
                request.headers.forEach { (k, v) -> setRequestProperty(k, v) }
            }
        }
        // 取消看门狗：外层协程被取消时在 IO 线程断开连接（主线程上关闭套接字会触发 StrictMode 网络异常）。
        val watchdog = launch(Dispatchers.IO) {
            try {
                awaitCancellation()
            } finally {
                runCatching { connection.disconnect() }
            }
        }
        var reader: BufferedReader? = null
        try {
            val (status, type) = withContext(Dispatchers.IO) {
                request.body?.let { payload ->
                    connection.doOutput = true
                    connection.outputStream.use { it.write(payload) }
                }
                val code = connection.responseCode
                val stream = if (code >= 400) connection.errorStream else connection.inputStream
                reader = stream?.let { BufferedReader(InputStreamReader(it, Charsets.UTF_8)) }
                code to (connection.contentType ?: "").lowercase()
            }
            val activeReader = reader
            consume(object : LlmStreamResponse {
                override val statusCode: Int = status
                override val contentType: String = type

                override suspend fun readLine(): String? =
                    withContext(Dispatchers.IO) { activeReader?.readLine() }

                override suspend fun readRemaining(): String =
                    withContext(Dispatchers.IO) { activeReader?.readText().orEmpty() }
            })
        } finally {
            watchdog.cancel()
            withContext(NonCancellable + Dispatchers.IO) {
                runCatching { reader?.close() }
                runCatching { connection.disconnect() }
            }
        }
    }
}

/**
 * 三个适配器共用的 HTTP 调用器：统一超时、状态码映射、取消传播与 Key 脱敏
 * （对应 Flutter `LlmHttpSupport.postJson` / `openStream` / `decodeUtf8Lines`）。
 */
internal class LlmHttpCaller(
    private val http: HttpTransport,
    private val apiKey: String,
    private val timeoutMs: Int = DEFAULT_TIMEOUT_MS,
) {
    private val streamTransport: LlmStreamTransport? =
        (http as? LlmStreamTransport) ?: if (http is JdkHttpTransport) LlmJdkStreamTransport else null

    private fun buildRequest(url: String, headers: Map<String, String>, body: JsonObject) = HttpRequest(
        url = url,
        method = "POST",
        headers = headers,
        body = body.toString().encodeToByteArray(),
        connectTimeoutMs = timeoutMs,
        readTimeoutMs = timeoutMs
    )

    /** 发送非流式 JSON POST 请求并返回 2xx 响应体文本；非 2xx 与传输异常均抛出已脱敏的 [LlmException]。 */
    suspend fun postJson(url: String, headers: Map<String, String>, body: JsonObject): String =
        guarded(streaming = false) {
            val response = http.execute(buildRequest(url, headers, body))
            val text = response.bodyText()
            if (!response.isSuccessful) {
                throw LlmHttpSupport.mapStatusError(response.statusCode, text, apiKey)
            }
            text
        }

    /**
     * 发起流式 POST 请求。非 2xx 时读完错误体并抛出 [LlmException]；
     * 否则把响应交给 [consume]（其中抛出的异常同样被映射与脱敏）。
     */
    suspend fun <T> postStream(
        url: String,
        headers: Map<String, String>,
        body: JsonObject,
        consume: suspend (LlmStreamResponse) -> T
    ): T = guarded(streaming = true) {
        val request = buildRequest(url, headers, body)
        val handle: suspend (LlmStreamResponse) -> T = { response ->
            if (response.statusCode !in 200..299) {
                throw LlmHttpSupport.mapStatusError(response.statusCode, response.readRemaining(), apiKey)
            }
            consume(response)
        }
        val transport = streamTransport
        if (transport != null) {
            transport.stream(request, handle)
        } else {
            handle(LlmBufferedStreamResponse(http.execute(request)))
        }
    }

    /** 解析 SSE `data:` 载荷；格式错误时映射为已脱敏的 [LlmException]。 */
    fun decodeJsonPayload(raw: String): JsonElement =
        try {
            LlmJson.parse(raw)
        } catch (error: Throwable) {
            throw LlmHttpSupport.mapTransportError(error, apiKey)
        }

    /** 把完整响应体解析为 JSON 对象；不是对象时抛出 [invalidFormatMessage]。 */
    fun decodeObjectBody(raw: String, invalidFormatMessage: String): JsonObject {
        val decoded = try {
            LlmJson.parse(raw)
        } catch (error: Throwable) {
            throw LlmHttpSupport.mapTransportError(error, apiKey)
        }
        return decoded as? JsonObject
            ?: throw LlmException(kind = LlmErrorKind.UNKNOWN, message = invalidFormatMessage)
    }

    private suspend fun <T> guarded(streaming: Boolean, block: suspend () -> T): T =
        try {
            block()
        } catch (error: LlmException) {
            throw error
        } catch (error: Throwable) {
            if (LlmHttpSupport.isCancellation(error)) throw error
            // 取消时底层连接被主动断开会表现为 IOException：此时应传播取消而不是报网络错误。
            currentCoroutineContext().ensureActive()
            if (streaming && error is SocketTimeoutException) {
                throw LlmException(
                    kind = LlmErrorKind.TIMEOUT,
                    message = "流式读取模型响应超时，请检查网络或重试。"
                )
            }
            throw LlmHttpSupport.mapTransportError(error, apiKey)
        }

    companion object {
        /** 单次请求或流式空闲超时（与 Flutter `requestTimeout` 一致：60 秒）。 */
        const val DEFAULT_TIMEOUT_MS = 60_000
    }
}
