package com.openfilmly.core.network

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger

/**
 * 本地 HTTP/1.1 Range 流媒体代理服务器（固定 512 KB 分块流式写出，绝不整片读入内存）。
 *
 * 把任意 [RangeSource]（SMB2 / 内存字幕）暴露为 `http://127.0.0.1:<port>/stream/<token>/<文件名>`，
 * 支持 `HEAD`、`200 OK`、`206 Partial Content`、`416`，供 libVLC / ExoPlayer 拖动与探测索引。
 *
 * 与 Swift `LocalHttpRangeProxyServer` 的最终实现对齐：
 * - 地址末尾带真实文件名（播放内核靠扩展名识别容器与字幕格式）；
 * - 监听失效后重启时优先复用上一次的端口，已经交给播放器的地址仍然有效；
 * - 读取长度失败回 500 并带上原因，而不是 0 字节的 200。
 */
class LocalHttpRangeProxyServer {
    companion object {
        const val STREAM_CHUNK_SIZE = 524_288L // 512 KB

        /** 只保留 RFC 3986 unreserved 字符，其余（含中文、空格、方括号、`'` 等）全部百分号编码。 */
        fun encodePathComponent(raw: String): String {
            val out = StringBuilder(raw.length * 3)
            for (byte in raw.toByteArray(Charsets.UTF_8)) {
                val c = byte.toInt() and 0xFF
                val ch = c.toChar()
                if (ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' || ch == '-' || ch == '.' || ch == '_' || ch == '~') {
                    out.append(ch)
                } else {
                    out.append('%').append("0123456789ABCDEF"[c shr 4]).append("0123456789ABCDEF"[c and 0x0F])
                }
            }
            return if (out.isEmpty()) "file" else out.toString()
        }

        fun guessContentType(path: String): String =
            when (path.substringBefore('?').substringAfterLast('/').substringAfterLast('.', "").lowercase()) {
                "mp4", "m4v" -> "video/mp4"
                "mkv" -> "video/x-matroska"
                "mov" -> "video/quicktime"
                "webm" -> "video/webm"
                "ts", "m2ts" -> "video/mp2t"
                "avi" -> "video/x-msvideo"
                "srt" -> "application/x-subrip; charset=utf-8"
                "vtt" -> "text/vtt; charset=utf-8"
                "ass", "ssa" -> "text/x-ssa; charset=utf-8"
                "sub" -> "text/plain; charset=utf-8"
                else -> "application/octet-stream"
            }
    }

    private val sources = ConcurrentHashMap<String, RangeSource>()
    private val tokenByKey = ConcurrentHashMap<String, String>()
    private val activeClients = ConcurrentHashMap.newKeySet<Socket>()
    private val counter = AtomicInteger(0)
    private val startLock = Any()
    private val stateLock = Any()

    @Volatile
    private var serverSocket: ServerSocket? = null
    private var scope: CoroutineScope? = null
    private var acceptJob: Job? = null

    @Volatile
    private var lifecycleEpoch: Int = 0

    /** 上一次成功绑定的端口：监听被回收后重启时优先复用。 */
    @Volatile
    private var lastBoundPort: Int = 0

    val port: Int
        get() = serverSocket?.takeIf { !it.isClosed }?.localPort ?: 0

    val isRunning: Boolean
        get() = serverSocket?.isClosed == false

    /** 启动本地环回监听（幂等、线程安全）。端口退避休眠不持有 [stateLock]，避免阻塞 [stop]。 */
    fun start(preferredPort: Int = 0): Int = synchronized(startLock) {
        synchronized(stateLock) {
            if (isRunning) return@synchronized port
        }
        val expectedEpoch = lifecycleEpoch
        val loopback = InetAddress.getByName("127.0.0.1")
        var socket: ServerSocket? = null
        val wanted = if (preferredPort > 0) preferredPort else lastBoundPort
        if (wanted > 0) {
            // 旧监听刚关闭时端口可能还没释放，短暂重试几次再放弃（重试间隙不持有锁）。
            for (attempt in 0 until 6) {
                if (lifecycleEpoch != expectedEpoch) break
                socket = runCatching { bind(loopback, wanted) }.getOrNull()
                if (socket != null) break
                if (attempt < 5) runCatching { Thread.sleep(80) }
            }
        }
        val bound = socket ?: bind(loopback, 0)
        synchronized(stateLock) {
            if (isRunning) {
                runCatching { bound.close() }
                return@synchronized port
            }
            if (lifecycleEpoch != expectedEpoch) {
                runCatching { bound.close() }
                throw IllegalStateException("本地代理已在启动期间停止")
            }
            scope?.cancel()
            serverSocket = bound
            lastBoundPort = bound.localPort
            val localScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
            scope = localScope
            acceptJob = localScope.launch {
                while (!bound.isClosed) {
                    val client = runCatching { bound.accept() }.getOrNull() ?: break
                    launch { handleClient(client) }
                }
                // 监听在运行期失效：关掉它，让下一次 start() 重新绑定。
                runCatching { bound.close() }
            }
            bound.localPort
        }
    }

    private fun bind(address: InetAddress, port: Int): ServerSocket {
        val socket = ServerSocket()
        try {
            socket.reuseAddress = true
            socket.bind(InetSocketAddress(address, port), 64)
        } catch (e: Exception) {
            runCatching { socket.close() }
            throw e
        }
        return socket
    }

    /** 停止监听并主动关闭所有活跃客户端套接字。已登记的数据源保留，重新 [start] 后（同端口）旧地址继续可用。 */
    fun stop() = synchronized(stateLock) {
        lifecycleEpoch += 1
        acceptJob?.cancel()
        acceptJob = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        // 使用 ConcurrentHashMap 弱一致迭代器关闭活跃客户端，避免并发 remove 时 toList() 抛出 NoSuchElementException。
        val iterator = activeClients.iterator()
        while (iterator.hasNext()) {
            val client = iterator.next()
            iterator.remove()
            runCatching { client.close() }
        }
        scope?.cancel()
        scope = null
    }

    /** 清空全部已登记的数据源（退出播放器后释放内存字幕等）。 */
    fun clearSources() {
        sources.clear()
        tokenByKey.clear()
    }

    /**
     * 登记一个数据源并返回本地流地址。
     * @param displayName 追加在地址末尾的文件名（会做百分号编码），让播放内核能按扩展名识别格式。
     */
    fun registerSource(source: RangeSource, customToken: String? = null, displayName: String? = null): String {
        check(isRunning) { "请先调用 start() 启动本地 Range 代理" }
        val token = customToken ?: UUID.randomUUID().toString()
        sources[token] = source
        return buildUrl(token, displayName)
    }

    /** 为同一个 [key]（通常是 SMB 路径）分配稳定的访问地址，重复解析同一文件不会无限增长。 */
    fun urlFor(key: String, displayName: String? = null, factory: () -> RangeSource): String {
        check(isRunning) { "请先调用 start() 启动本地 Range 代理" }
        val token = tokenByKey.getOrPut(key) { "${counter.incrementAndGet()}" }
        sources.getOrPut(token, factory)
        return buildUrl(token, displayName)
    }

    /** 登记内存资源（主要用于转码为 UTF-8 的外挂字幕）并返回本地流地址。 */
    fun urlForBytes(data: ByteArray, displayName: String, contentType: String? = null): String {
        check(isRunning) { "请先调用 start() 启动本地 Range 代理" }
        val token = "memory-${counter.incrementAndGet()}"
        sources[token] = MemoryRangeSource(data, contentType ?: guessContentType(displayName))
        return buildUrl(token, displayName)
    }

    fun unregisterSource(token: String) {
        sources.remove(token)
        tokenByKey.entries.removeIf { it.value == token }
    }

    private fun buildUrl(token: String, displayName: String?): String {
        val suffix = if (displayName.isNullOrEmpty()) "" else "/${encodePathComponent(displayName)}"
        return "http://127.0.0.1:$port/stream/$token$suffix"
    }

    private suspend fun handleClient(socket: Socket) {
        activeClients.add(socket)
        try {
            runCatching {
                socket.use { conn ->
                    conn.soTimeout = 15_000
                    conn.tcpNoDelay = true
                    val input = BufferedInputStream(conn.getInputStream())
                    val out = conn.getOutputStream()
                    val headerBlock = readHeaders(input)
                    if (headerBlock.isEmpty()) return

                    val lines = headerBlock.split("\r\n")
                    val requestLine = lines.firstOrNull().orEmpty().split(" ")
                    if (requestLine.size < 2) {
                        writeSimpleResponse(out, 400, "Bad Request", "Bad Request")
                        return
                    }

                    val method = requestLine[0].uppercase()
                    val segments = requestLine[1].substringBefore('?').split('/').filter { it.isNotEmpty() }
                    if (segments.size < 2 || segments[0] != "stream") {
                        writeSimpleResponse(out, 404, "Not Found", "Not found")
                        return
                    }

                    val source = sources[segments[1]]
                    if (source == null) {
                        writeSimpleResponse(out, 404, "Not Found", "Unknown token")
                        return
                    }

                    val headers = linkedMapOf<String, String>()
                    lines.drop(1).forEach { line ->
                        val idx = line.indexOf(':')
                        if (idx > 0) {
                            headers[line.substring(0, idx).trim().lowercase()] = line.substring(idx + 1).trim()
                        }
                    }

                    val totalLength = try {
                        source.resolveLength()
                    } catch (e: Exception) {
                        writeSimpleResponse(out, 500, "Internal Server Error", "Stream error: ${e.message ?: e.javaClass.simpleName}")
                        return
                    }
                    val isHead = method == "HEAD"
                    val rangeHeader = headers["range"]?.trim().orEmpty()

                    val start: Long
                    val end: Long
                    val partial: Boolean
                    if (rangeHeader.isEmpty()) {
                        start = 0L
                        end = maxOf(0L, totalLength - 1)
                        partial = false
                    } else {
                        val parsed = parseByteRange(rangeHeader, totalLength)
                        if (parsed == null) {
                            val headerText = buildString {
                                append("HTTP/1.1 416 Range Not Satisfiable\r\n")
                                append("Content-Range: bytes */$totalLength\r\n")
                                append("Accept-Ranges: bytes\r\n")
                                append("Content-Length: 0\r\n")
                                append("Connection: close\r\n\r\n")
                            }
                            out.write(headerText.toByteArray())
                            out.flush()
                            return
                        }
                        start = parsed.first
                        end = parsed.second
                        partial = true
                    }

                    val length = if (totalLength <= 0L) 0L else end - start + 1
                    val headerText = buildString {
                        append(if (partial) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
                        append("Content-Type: ${source.contentType}\r\n")
                        append("Accept-Ranges: bytes\r\n")
                        if (partial) append("Content-Range: bytes $start-$end/$totalLength\r\n")
                        append("Content-Length: $length\r\n")
                        append("Connection: close\r\n\r\n")
                    }
                    out.write(headerText.toByteArray())
                    out.flush()
                    if (!isHead && length > 0L) {
                        // 对端因 seek / 暂停提前断开属于正常流控，写失败时直接结束本连接。
                        streamRangeInChunks(source, start, end, out)
                    }
                }
            }
        } finally {
            activeClients.remove(socket)
        }
    }

    private suspend fun streamRangeInChunks(
        source: RangeSource,
        start: Long,
        end: Long,
        out: OutputStream
    ) {
        var cursor = start
        while (cursor <= end && currentCoroutineContext().isActive) {
            val chunkEnd = minOf(end, cursor + STREAM_CHUNK_SIZE - 1L)
            val data = source.readRange(cursor, chunkEnd)
            if (data.isEmpty()) break
            out.write(data)
            out.flush()
            cursor += data.size.toLong()
        }
    }

    internal fun parseByteRange(header: String, totalLength: Long): Pair<Long, Long>? {
        val cleaned = header.trim()
        if (!cleaned.startsWith("bytes=", ignoreCase = true) || totalLength <= 0L) return null
        val spec = cleaned.substringAfter('=').substringBefore(',').trim()
        val dashIndex = spec.indexOf('-')
        if (dashIndex < 0) return null

        val startStr = spec.substring(0, dashIndex).trim()
        val endStr = spec.substring(dashIndex + 1).trim()
        if (startStr.isEmpty() && endStr.isEmpty()) return null

        return if (startStr.isEmpty()) {
            val suffix = endStr.toLongOrNull() ?: return null
            if (suffix <= 0L) return null
            val start = maxOf(0L, totalLength - suffix)
            start to (totalLength - 1)
        } else {
            val start = startStr.toLongOrNull() ?: return null
            if (start < 0L || start >= totalLength) return null
            val end = if (endStr.isEmpty()) {
                totalLength - 1
            } else {
                minOf(totalLength - 1, endStr.toLongOrNull() ?: return null)
            }
            if (end < start) return null
            start to end
        }
    }

    private fun readHeaders(input: BufferedInputStream): String {
        val buffer = ByteArrayOutputStream(512)
        var matched = 0
        while (buffer.size() < 65_536) {
            val b = input.read()
            if (b == -1) break
            buffer.write(b)
            matched = when {
                b == '\r'.code && (matched == 0 || matched == 2) -> matched + 1
                b == '\n'.code && (matched == 1 || matched == 3) -> matched + 1
                b == '\r'.code -> 1
                else -> 0
            }
            if (matched == 4) break
        }
        return buffer.toByteArray().decodeToString()
    }

    private fun writeSimpleResponse(out: OutputStream, status: Int, reason: String, text: String) {
        val body = text.encodeToByteArray()
        val raw = "HTTP/1.1 $status $reason\r\nContent-Type: text/plain; charset=utf-8\r\n" +
            "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        out.write(raw.toByteArray())
        out.write(body)
        out.flush()
    }
}
