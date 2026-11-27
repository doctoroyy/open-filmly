package com.openfilmly.core.playback

import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbRangeSource
import com.openfilmly.core.network.SmbService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.HttpURLConnection
import java.net.URL

/**
 * 可选的真实 NAS 冒烟测试（默认跳过，不含任何凭据）。
 *
 * 通过环境变量启用：
 * - `FILMLY_LIVE_SMB_HOST` / `FILMLY_LIVE_SMB_PORT` / `FILMLY_LIVE_SMB_USER` / `FILMLY_LIVE_SMB_PASS`
 * - `FILMLY_LIVE_SMB_FILE`：形如 `/share/dir/file.mkv` 的共享内绝对路径
 */
class PlayerLiveSmbTests {
    private data class LiveEnv(val config: SmbConfig, val file: String)

    private fun liveEnvOrSkip(): LiveEnv {
        val host = System.getenv("FILMLY_LIVE_SMB_HOST").orEmpty().trim()
        val file = System.getenv("FILMLY_LIVE_SMB_FILE").orEmpty().trim()
        assumeTrue("未设置 FILMLY_LIVE_SMB_* 环境变量，跳过真实 NAS 冒烟测试", host.isNotEmpty() && file.isNotEmpty())
        val port = System.getenv("FILMLY_LIVE_SMB_PORT")?.toIntOrNull()?.takeIf { it > 0 } ?: 445
        val user = System.getenv("FILMLY_LIVE_SMB_USER")?.takeIf { it.isNotEmpty() } ?: "guest"
        val pass = System.getenv("FILMLY_LIVE_SMB_PASS").orEmpty()
        return LiveEnv(SmbConfig(host = host, port = port, username = user, password = pass), file)
    }

    private fun httpRange(url: String, range: String): Pair<Int, ByteArray> {
        val conn = URL(url).openConnection() as HttpURLConnection
        conn.connectTimeout = 15_000
        conn.readTimeout = 30_000
        conn.setRequestProperty("Range", range)
        return try {
            val code = conn.responseCode
            val stream = if (code >= 400) conn.errorStream else conn.inputStream
            code to (stream?.use { it.readBytes() } ?: ByteArray(0))
        } finally {
            conn.disconnect()
        }
    }

    @Test
    fun `live smb list read and proxy range streaming`() = runBlocking {
        val live = liveEnvOrSkip()
        val smb = SmbService()
        val proxy = LocalHttpRangeProxyServer()
        try {
            smb.connect(live.config)
            val parent = ExternalSubtitleFinder.posixDirname(live.file)
            val siblings = smb.listDirectory(parent)
            assertTrue("目录列表应包含目标文件", siblings.any { it.path == live.file })

            val size = smb.length(live.file)
            assertTrue(size > 1_000_000L)

            val head = smb.readRange(live.file, 0L, 1023L)
            assertEquals(1024, head.size)

            val big = smb.readRange(live.file, 1_000_000L, 1_000_000L + 2_500_000L - 1L)
            assertEquals(2_500_000, big.size)

            val tail = smb.readRange(live.file, size - 4096L, size - 1L)
            assertEquals(4096, tail.size)

            proxy.start()
            val url = proxy.urlFor("smb:${live.file}", ExternalSubtitleFinder.basename(live.file)) {
                SmbRangeSource(smb, live.file, LocalHttpRangeProxyServer.guessContentType(live.file))
            }

            val (hCode, hBody) = httpRange(url, "bytes=0-1023")
            assertEquals(206, hCode)
            assertArrayEquals(head, hBody)

            val (mCode, mBody) = httpRange(url, "bytes=1000000-3499999")
            assertEquals(206, mCode)
            assertArrayEquals(big, mBody)

            val (tCode, tBody) = httpRange(url, "bytes=-4096")
            assertEquals(206, tCode)
            assertArrayEquals(tail, tBody)

            val (ra, rb, rc) = coroutineScope {
                listOf(
                    async(Dispatchers.IO) { httpRange(url, "bytes=0-1023") },
                    async(Dispatchers.IO) { httpRange(url, "bytes=-4096") },
                    async(Dispatchers.IO) { httpRange(url, "bytes=1000000-3499999") }
                ).awaitAll()
            }
            assertArrayEquals(head, ra.second)
            assertArrayEquals(tail, rb.second)
            assertArrayEquals(big, rc.second)
        } finally {
            proxy.stop()
            smb.disconnect()
        }
    }
}
