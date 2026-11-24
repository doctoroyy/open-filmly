package com.openfilmly.core.network

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.io.BufferedInputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * 本地 HTTP/1.1 Range 流媒体代理服务器（固定 512 KB 分块流式写出，绝不整片读入内存）。
 * 支持向 ExoPlayer 与 LibVLC 提供稳定的 `206 Partial Content` 字节范围拖动与加密源转码代理。
 */
class LocalHttpRangeProxyServer {
    companion object {
        const val STREAM_CHUNK_SIZE = 524_288L // 512 KB
    }

    private val sources = ConcurrentHashMap<String, RangeSource>()
    private var serverSocket: ServerSocket? = null
    private var scope: CoroutineScope? = null
    private var acceptJob: Job? = null

    val port: Int
        get() = serverSocket?.localPort ?: 0

    val isRunning: Boolean
        get() = serverSocket?.isClosed == false

    fun start(preferredPort: Int = 0): Int {
        if (isRunning) return port
        val socket = ServerSocket(preferredPort, 64, InetAddress.getByName("127.0.0.1"))
        serverSocket = socket
        val localScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        scope = localScope
        acceptJob = localScope.launch {
            while (!socket.isClosed) {
                val client = runCatching { socket.accept() }.getOrNull() ?: break
                launch { handleClient(client) }
            }
        }
        return socket.localPort
    }

    fun stop() {
        acceptJob?.cancel()
        acceptJob = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        scope?.cancel()
        scope = null
        sources.clear()
    }

    fun registerSource(source: RangeSource, customToken: String? = null): String {
        check(isRunning) { "请先调用 start() 启动本地 Range 代理" }
        val token = customToken ?: UUID.randomUUID().toString()
        sources[token] = source
        return "http://127.0.0.1:$port/stream/$token"
    }

    fun unregisterSource(token: String) {
        sources.remove(token)
    }

    private suspend fun handleClient(socket: Socket) {
        runCatching {
            socket.use { conn ->
                conn.soTimeout = 15_000
                val input = BufferedInputStream(conn.getInputStream())
                val headerBlock = readHeaders(input)
                if (headerBlock.isEmpty()) return

                val lines = headerBlock.split("\r\n")
                val requestLine = lines.firstOrNull().orEmpty().split(" ")
                if (requestLine.size < 2) {
                    writeSimpleResponse(conn.getOutputStream(), 400, "Bad Request")
                    return
                }

                val method = requestLine[0].uppercase()
                val path = requestLine[1].substringBefore('?')
                if (!path.startsWith("/stream/")) {
                    writeSimpleResponse(conn.getOutputStream(), 404, "Not Found")
                    return
                }

                val token = path.removePrefix("/stream/")
                val source = sources[token]
                if (source == null) {
                    writeSimpleResponse(conn.getOutputStream(), 404, "Stream Not Found")
                    return
                }

                val headers = linkedMapOf<String, String>()
                lines.drop(1).forEach { line ->
                    val idx = line.indexOf(':')
                    if (idx > 0) {
                        headers[line.substring(0, idx).trim().lowercase()] = line.substring(idx + 1).trim()
                    }
                }

                val totalLength = source.contentLength
                val rangeHeader = headers["range"]
                val out = conn.getOutputStream()

                if (rangeHeader != null && totalLength > 0L) {
                    val parsed = parseByteRange(rangeHeader, totalLength)
                    if (parsed == null) {
                        val headerText = buildString {
                            append("HTTP/1.1 416 Range Not Satisfiable\r\n")
                            append("Content-Range: bytes */$totalLength\r\n")
                            append("Connection: close\r\n\r\n")
                        }
                        out.write(headerText.toByteArray())
                        out.flush()
                        return
                    }
                    val (start, end) = parsed
                    val chunkLength = end - start + 1
                    val headerText = buildString {
                        append("HTTP/1.1 206 Partial Content\r\n")
                        append("Content-Type: ${source.contentType}\r\n")
                        append("Accept-Ranges: bytes\r\n")
                        append("Content-Range: bytes $start-$end/$totalLength\r\n")
                        append("Content-Length: $chunkLength\r\n")
                        append("Connection: close\r\n\r\n")
                    }
                    out.write(headerText.toByteArray())
                    out.flush()
                    if (method != "HEAD") {
                        streamRangeInChunks(source, start, end, out)
                    }
                } else {
                    val headerText = buildString {
                        append("HTTP/1.1 200 OK\r\n")
                        append("Content-Type: ${source.contentType}\r\n")
                        append("Accept-Ranges: bytes\r\n")
                        append("Content-Length: $totalLength\r\n")
                        append("Connection: close\r\n\r\n")
                    }
                    out.write(headerText.toByteArray())
                    out.flush()
                    if (method != "HEAD" && totalLength > 0L) {
                        streamRangeInChunks(source, 0L, totalLength - 1, out)
                    }
                }
            }
        }
    }

    private suspend fun streamRangeInChunks(
        source: RangeSource,
        start: Long,
        end: Long,
        out: OutputStream
    ) {
        var cursor = start
        while (cursor <= end) {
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
        val buffer = ArrayList<Byte>(512)
        while (true) {
            val b = input.read()
            if (b == -1) break
            buffer.add(b.toByte())
            val size = buffer.size
            if (size >= 4 &&
                buffer[size - 4] == '\r'.code.toByte() &&
                buffer[size - 3] == '\n'.code.toByte() &&
                buffer[size - 2] == '\r'.code.toByte() &&
                buffer[size - 1] == '\n'.code.toByte()
            ) {
                break
            }
        }
        return buffer.toByteArray().decodeToString()
    }

    private fun writeSimpleResponse(out: OutputStream, status: Int, text: String) {
        val body = text.encodeToByteArray()
        val raw = "HTTP/1.1 $status $text\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        out.write(raw.toByteArray())
        out.write(body)
        out.flush()
    }
}
