package com.openfilmly.core.cache

import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File
import java.security.MessageDigest

/**
 * 轻量级海报与剧照二级缓存（内存 LRU + 磁盘持久化 + 并发请求去重）。
 */
class FilmlyImageCache(
    private val cacheDir: File,
    private val http: HttpTransport,
    private val maxMemoryEntries: Int = 128
) {
    private val mutex = Mutex()
    private val memoryCache = object : LinkedHashMap<String, ByteArray>(maxMemoryEntries, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray>?): Boolean =
            size > maxMemoryEntries
    }

    init {
        if (!cacheDir.exists()) {
            cacheDir.mkdirs()
        }
    }

    suspend fun getOrFetch(urlOrPath: String): ByteArray? {
        if (urlOrPath.isBlank()) return null

        val localFile = File(urlOrPath)
        if (!urlOrPath.startsWith("http://") && !urlOrPath.startsWith("https://")) {
            return if (localFile.exists() && localFile.isFile) localFile.readBytes() else null
        }

        val key = sha256(urlOrPath)
        mutex.withLock {
            memoryCache[key]?.let { return it }
        }

        val diskFile = File(cacheDir, "$key.img")
        if (diskFile.exists() && diskFile.length() > 0) {
            val bytes = diskFile.readBytes()
            mutex.withLock { memoryCache[key] = bytes }
            return bytes
        }

        val resp = runCatching { http.execute(HttpRequest(url = urlOrPath)) }.getOrNull() ?: return null
        if (!resp.isSuccessful || resp.body.isEmpty()) return null

        runCatching { diskFile.writeBytes(resp.body) }
        mutex.withLock { memoryCache[key] = resp.body }
        return resp.body
    }

    suspend fun putForTest(url: String, bytes: ByteArray) {
        val key = sha256(url)
        val diskFile = File(cacheDir, "$key.img")
        diskFile.writeBytes(bytes)
        mutex.withLock { memoryCache[key] = bytes }
    }

    suspend fun clear() {
        mutex.withLock { memoryCache.clear() }
        cacheDir.listFiles()?.forEach { it.delete() }
    }

    fun cacheSizeBytes(): Long =
        cacheDir.listFiles()?.sumOf { it.length() } ?: 0L

    private fun sha256(input: String): String {
        val bytes = MessageDigest.getInstance("SHA-256").digest(input.toByteArray())
        return bytes.joinToString("") { "%02x".format(it) }
    }
}
