package com.openfilmly.core.network

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * HTTP 请求封装与可测试传输层抽象，避免在核心逻辑中强耦合特定客户端库。
 */
data class HttpRequest(
    val url: String,
    val method: String = "GET",
    val headers: Map<String, String> = emptyMap(),
    val body: ByteArray? = null,
    val connectTimeoutMs: Int = 15_000,
    val readTimeoutMs: Int = 30_000
) {
    override fun equals(other: Any?): Boolean =
        this === other || (other is HttpRequest && url == other.url && method == other.method &&
            headers == other.headers && body.contentEquals(other.body))

    override fun hashCode(): Int = url.hashCode() * 31 + method.hashCode()
}

data class HttpResponse(
    val statusCode: Int,
    val headers: Map<String, String> = emptyMap(),
    val body: ByteArray = ByteArray(0)
) {
    val isSuccessful: Boolean get() = statusCode in 200..299
    fun bodyText(): String = body.decodeToString()
    fun headerIgnoreCase(name: String): String? =
        headers.entries.firstOrNull { it.key.equals(name, ignoreCase = true) }?.value

    override fun equals(other: Any?): Boolean =
        this === other || (other is HttpResponse && statusCode == other.statusCode &&
            headers == other.headers && body.contentEquals(other.body))

    override fun hashCode(): Int = statusCode * 31 + body.contentHashCode()
}

interface HttpTransport {
    suspend fun execute(request: HttpRequest): HttpResponse
}

/**
 * 基于标准 JDK HttpURLConnection 的 HTTP 传输实现（零三方网络库依赖，JVM 与 Android 通用）。
 */
class JdkHttpTransport : HttpTransport {
    override suspend fun execute(request: HttpRequest): HttpResponse = withContext(Dispatchers.IO) {
        val conn = (URL(request.url).openConnection() as HttpURLConnection).apply {
            requestMethod = request.method
            connectTimeout = request.connectTimeoutMs
            readTimeout = request.readTimeoutMs
            instanceFollowRedirects = true
            request.headers.forEach { (k, v) -> setRequestProperty(k, v) }
            if (request.body != null) {
                doOutput = true
                outputStream.use { it.write(request.body) }
            }
        }

        try {
            val status = conn.responseCode
            val stream: InputStream? = if (status >= 400) conn.errorStream else conn.inputStream
            val bytes = stream?.use { it.readBytes() } ?: ByteArray(0)
            val responseHeaders = linkedMapOf<String, String>()
            conn.headerFields.forEach { (k, v) ->
                if (!k.isNullOrBlank() && !v.isNullOrEmpty()) {
                    responseHeaders[k] = v.joinToString(", ")
                }
            }
            HttpResponse(statusCode = status, headers = responseHeaders, body = bytes)
        } finally {
            conn.disconnect()
        }
    }
}
