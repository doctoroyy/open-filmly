package com.openfilmly.core.network

import java.io.RandomAccessFile

/**
 * 支持随机分段读取的数据源抽象，供本地 HTTP Range 代理向 ExoPlayer / LibVLC 稳定推流。
 */
interface RangeSource {
    val contentLength: Long
    val contentType: String
    suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray
}

/**
 * 内存字节数组数据源，适合字幕、小文件及单元测试。
 */
class MemoryRangeSource(
    private val data: ByteArray,
    override val contentType: String = "application/octet-stream"
) : RangeSource {
    override val contentLength: Long get() = data.size.toLong()

    override suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray {
        val safeStart = startInclusive.coerceIn(0L, contentLength)
        val safeEnd = endInclusive.coerceIn(safeStart, maxOf(safeStart, contentLength - 1))
        if (safeStart >= contentLength || safeEnd < safeStart) return ByteArray(0)
        return data.copyOfRange(safeStart.toInt(), safeEnd.toInt() + 1)
    }
}

/**
 * 本地磁盘文件分段数据源。
 */
class FileRangeSource(
    private val filePath: String,
    override val contentType: String = "video/mp4"
) : RangeSource {
    private val file = java.io.File(filePath)
    override val contentLength: Long get() = if (file.exists()) file.length() else 0L

    override suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray {
        if (!file.exists() || contentLength <= 0L) return ByteArray(0)
        val safeStart = startInclusive.coerceIn(0L, contentLength - 1)
        val safeEnd = endInclusive.coerceIn(safeStart, contentLength - 1)
        val length = (safeEnd - safeStart + 1).toInt()
        val buffer = ByteArray(length)
        RandomAccessFile(file, "r").use { raf ->
            raf.seek(safeStart)
            var totalRead = 0
            while (totalRead < length) {
                val read = raf.read(buffer, totalRead, length - totalRead)
                if (read < 0) break
                totalRead += read
            }
            return if (totalRead == length) buffer else buffer.copyOf(totalRead)
        }
    }
}
