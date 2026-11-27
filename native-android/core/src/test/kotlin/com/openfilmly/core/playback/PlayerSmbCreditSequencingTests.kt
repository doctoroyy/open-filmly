package com.openfilmly.core.playback

import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.NetworkSmb2Session
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbRangeSource
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.SmbServiceException
import com.openfilmly.core.network.SmbTimeouts
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.ServerSocket
import java.net.URL

/**
 * SMB 播放链路回归测试（对应 Swift `PlayerSmbCreditSequencingTests`，并补上超时 / 跨共享 / 权限错误）。
 * 全部走真实的 SMB2 线协议（环回上的 [StrictSmb2Server]），不是内存桩。
 */
class PlayerSmbCreditSequencingTests {
    private fun makePayload(size: Int): ByteArray = ByteArray(size) { index -> ((index * 131 + 17) and 0xFF).toByte() }

    private fun httpGet(url: String, range: String? = null): Pair<Int, ByteArray> {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = 10_000
        connection.readTimeout = 30_000
        if (range != null) connection.setRequestProperty("Range", range)
        return try {
            val status = connection.responseCode
            val stream = if (status >= 400) connection.errorStream else connection.inputStream
            status to (stream?.use { it.readBytes() } ?: ByteArray(0))
        } finally {
            connection.disconnect()
        }
    }

    /** 根因 1：连续多块大读取（播放器顺序拉流的真实形态）必须全程复用同一条 TCP 连接。 */
    @Test
    fun `multi credit reads advance message id and keep one connection`() = runBlocking {
        val payload = makePayload(3 * 1024 * 1024 + 12_345)
        val server = StrictSmb2Server(mapOf("/share/movie.mkv" to payload))
        try {
            val smb = SmbService()
            smb.connect(SmbConfig(host = "127.0.0.1", port = server.port, username = "guest"))
            val path = "/share/movie.mkv"

            val size = smb.length(path)
            assertEquals(payload.size.toLong(), size)

            // 一次调用内跨越多个 512KB 读取。
            val big = smb.readRange(path, 100_000, 100_000 + 2_000_000 - 1)
            assertArrayEquals(payload.copyOfRange(100_000, 2_100_000), big)

            // 再模拟代理按 512KB 分块的顺序拉流 + 末尾的索引读取。
            var cursor = 0L
            val assembled = ByteArrayOutputStream(payload.size)
            while (cursor < size) {
                val end = minOf(size - 1, cursor + 524_288 - 1)
                val chunk = smb.readRange(path, cursor, end)
                assertTrue(chunk.isNotEmpty())
                assembled.write(chunk)
                cursor += chunk.size
            }
            assertArrayEquals(payload, assembled.toByteArray())
            val tail = smb.readRange(path, size - 4096, size - 1)
            assertArrayEquals(payload.copyOfRange(payload.size - 4096, payload.size), tail)

            assertEquals("服务端不应检测到任何序列 / credit 违规", emptyList<String>(), server.violations)
            assertEquals("不应因为协议违规而反复重连", 1, server.connectionCount)
            assertTrue("SMB 2.1 下应当使用多 credit 大块读取", server.maxReadLength > 65_536)
            smb.disconnect()
        } finally {
            server.stop()
        }
    }

    /** 经本地 Range 代理并发取流（探测索引与顺序读同时发生）时同样不能触发重连。 */
    @Test
    fun `proxy streaming over strict server keeps one connection`() = runBlocking {
        val payload = makePayload(2 * 1024 * 1024 + 777)
        val server = StrictSmb2Server(mapOf("/share/movie.mkv" to payload))
        val proxy = LocalHttpRangeProxyServer()
        try {
            val smb = SmbService()
            smb.connect(SmbConfig(host = "127.0.0.1", port = server.port, username = "guest"))
            proxy.start()
            val url = proxy.urlFor("smb:/share/movie.mkv", "movie.mkv") {
                SmbRangeSource(smb, "/share/movie.mkv", "video/x-matroska")
            }

            val (full, tail, mid) = coroutineScope {
                listOf(
                    async(Dispatchers.IO) { httpGet(url) },
                    async(Dispatchers.IO) { httpGet(url, "bytes=-65536") },
                    async(Dispatchers.IO) { httpGet(url, "bytes=600000-1500000") }
                ).awaitAll()
            }
            assertEquals(200, full.first)
            assertArrayEquals(payload, full.second)
            assertEquals(206, tail.first)
            assertArrayEquals(payload.copyOfRange(payload.size - 65_536, payload.size), tail.second)
            assertEquals(206, mid.first)
            assertArrayEquals(payload.copyOfRange(600_000, 1_500_001), mid.second)
            assertEquals(emptyList<String>(), server.violations)
            assertEquals(1, server.connectionCount)
            smb.disconnect()
        } finally {
            proxy.stop()
            server.stop()
        }
    }

    /** 根因 3：同一会话先后播放两个共享（wd / wd-downloads）上的影片，路径不能被拼到上一个共享下。 */
    @Test
    fun `switching shares in one session resolves each path under its own share`() = runBlocking {
        val first = "AAAA-first".toByteArray()
        val second = "BBBB-second".toByteArray()
        val legacy = "CCCC-legacy".toByteArray()
        val server = StrictSmb2Server(
            mapOf(
                "/wd/电影/A.mkv" to first,
                "/wd-downloads/aria2-downloads/B.mkv" to second,
                "/wd/剧集/C.mkv" to legacy
            )
        )
        try {
            // 旧配置把默认共享绑成了 wd（浏览 UI 仍会这样连接）。
            val smb = SmbService()
            smb.connect(SmbConfig(host = "127.0.0.1", port = server.port, username = "guest", share = "wd"))

            assertArrayEquals(first, smb.readRange("/wd/电影/A.mkv", 0, 99))
            // 旧实现会把它解析成 wd 共享下的 `wd-downloads/aria2-downloads/B.mkv` → 404。
            assertEquals(second.size.toLong(), smb.length("/wd-downloads/aria2-downloads/B.mkv"))
            assertArrayEquals(second, smb.readRange("/wd-downloads/aria2-downloads/B.mkv", 0, 99))
            // 再切回第一个共享。
            assertArrayEquals(first, smb.readRange("/wd/电影/A.mkv", 0, 99))

            // 不带共享名的旧式相对路径仍然落在默认共享下（首段不是一个可连接的共享）。
            assertArrayEquals(legacy, smb.readRange("/剧集/C.mkv", 0, 99))
            // 探测过一次的「非共享」首段会被记住，不会每次读取都重新 TREE_CONNECT。
            smb.readRange("/剧集/C.mkv", 0, 3)
            assertEquals(1, server.treeConnects.count { it == "剧集" })

            // 目录列举同样按路径首段选择共享。
            val listed = smb.listDirectory("/wd-downloads/aria2-downloads")
            assertEquals(listOf("/wd-downloads/aria2-downloads/B.mkv"), listed.map { it.path })

            assertEquals(emptyList<String>(), server.violations)
            assertEquals("同一主机只应连接一次", 1, server.connectionCount)
            smb.disconnect()
        } finally {
            server.stop()
        }
    }

    /** 根因 2：NAS 不可达 / 假死时必须在限定时间内返回明确的中文错误，而不是无限转圈。 */
    @Test
    fun `unreachable or silent nas fails fast with a chinese message`() = runBlocking {
        // 1. 端口没人监听（NAS 关机 / SMB 服务未开）。
        val closedPort = ServerSocket(0).use { it.localPort }
        val refusedAt = System.currentTimeMillis()
        try {
            SmbService().connect(SmbConfig(host = "127.0.0.1", port = closedPort))
            fail("连接被拒绝应当报错")
        } catch (error: SmbServiceException.ConnectionFailed) {
            assertTrue(error.message!!, error.message!!.startsWith("SMB 连接失败："))
            assertTrue(error.message!!, error.message!!.contains("127.0.0.1"))
        }
        assertTrue(System.currentTimeMillis() - refusedAt < 5_000)

        // 2. 能建连但对端不回应（防火墙黑洞 / NAS 假死）：握手超时。
        val silent = StrictSmb2Server(emptyMap(), silent = true)
        try {
            val startedAt = System.currentTimeMillis()
            val service = SmbService { config ->
                NetworkSmb2Session(config, SmbTimeouts(connectMs = 2_000, handshakeMs = 600, roundTripMs = 600))
                    .also { it.connect() }
            }
            try {
                service.connect(SmbConfig(host = "127.0.0.1", port = silent.port))
                fail("握手超时应当报错")
            } catch (error: SmbServiceException.ConnectionFailed) {
                assertTrue(error.message!!, error.message!!.contains("握手超时"))
            }
            assertFalse(service.isConnected)
            assertTrue("应在超时时间附近返回", System.currentTimeMillis() - startedAt < 5_000)
        } finally {
            silent.stop()
        }

        // 3. 播放中途 NAS 不再回应：单次往返超时 → 重连重试一次 → 仍失败则报错（不会永远卡住）。
        val payload = makePayload(300_000)
        val stalling = StrictSmb2Server(mapOf("/share/movie.mkv" to payload), stallReadsFrom = 2)
        try {
            val service = SmbService { config ->
                NetworkSmb2Session(config, SmbTimeouts(connectMs = 2_000, handshakeMs = 2_000, roundTripMs = 500))
                    .also { it.connect() }
            }
            service.connect(SmbConfig(host = "127.0.0.1", port = stalling.port))
            assertArrayEquals(payload.copyOfRange(0, 1024), service.readRange("/share/movie.mkv", 0, 1023))
            val startedAt = System.currentTimeMillis()
            try {
                service.readRange("/share/movie.mkv", 2048, 4095)
                fail("读取超时应当报错")
            } catch (error: SmbServiceException.ConnectionFailed) {
                assertTrue(error.message!!, error.message!!.contains("响应超时"))
            }
            assertTrue(System.currentTimeMillis() - startedAt < 6_000)
            assertEquals("超时后应当重连并重试一次", 2, stalling.connectionCount)
        } finally {
            stalling.stop()
        }

        // 4. 主机名解析不了。
        try {
            SmbService().connect(SmbConfig(host = "filmly-nas-does-not-exist.invalid"))
            fail("无法解析的主机应当报错")
        } catch (error: SmbServiceException.ConnectionFailed) {
            assertTrue(error.message!!, error.message!!.contains("filmly-nas-does-not-exist.invalid"))
        }
    }

    /** 根因 2（权限部分）：认证失败 / 共享无权限 / 文件不存在要分别给出明确错误，且不触发重连重试。 */
    @Test
    fun `auth, permission and missing file errors are specific`() = runBlocking {
        val rejecting = StrictSmb2Server(mapOf("/share/a.mkv" to ByteArray(8)), rejectLogon = true)
        try {
            try {
                SmbService().connect(SmbConfig(host = "127.0.0.1", port = rejecting.port, username = "u", password = "bad"))
                fail("认证失败应当报错")
            } catch (error: SmbServiceException.AuthenticationFailed) {
                assertEquals("SMB 认证失败，请检查用户名或密码", error.message)
            }
        } finally {
            rejecting.stop()
        }

        val server = StrictSmb2Server(
            files = mapOf("/share/a.mkv" to ByteArray(8) { 7 }, "/private/b.mkv" to ByteArray(8)),
            deniedShares = setOf("private")
        )
        try {
            val smb = SmbService()
            smb.connect(SmbConfig(host = "127.0.0.1", port = server.port))
            try {
                smb.length("/private/b.mkv")
                fail("无权限的共享应当报错")
            } catch (error: SmbServiceException.AccessDenied) {
                assertTrue(error.message!!, error.message!!.contains("没有权限"))
                assertTrue(error.message!!, error.message!!.contains("private"))
            }
            try {
                smb.length("/share/missing.mkv")
                fail("不存在的文件应当报错")
            } catch (error: SmbServiceException.FileNotFound) {
                assertEquals("/share/missing.mkv", error.path)
            }
            // 上面两种错误都不应该导致重连；会话仍然可用。
            assertArrayEquals(ByteArray(8) { 7 }, smb.readRange("/share/a.mkv", 0, 7))
            assertEquals(1, server.connectionCount)
            assertEquals(emptyList<String>(), server.violations)

            // 断开后再读：明确的「尚未连接」。
            smb.disconnect()
            try {
                smb.length("/share/a.mkv")
                fail("断开后应当报错")
            } catch (error: SmbServiceException.NotConnected) {
                assertEquals("尚未连接到 SMB 服务器", error.message)
            }
        } finally {
            server.stop()
        }
    }

    /** 关闭会话要能打断正阻塞在读取上的请求（换片 / 退出播放器时不能被上一个请求拖住）。 */
    @Test
    fun `disconnect interrupts a blocked read`() = runBlocking {
        val server = StrictSmb2Server(mapOf("/share/movie.mkv" to makePayload(100_000)), stallReadsFrom = 1)
        try {
            val service = SmbService { config ->
                NetworkSmb2Session(config, SmbTimeouts(connectMs = 2_000, handshakeMs = 2_000, roundTripMs = 20_000))
                    .also { it.connect() }
            }
            service.connect(SmbConfig(host = "127.0.0.1", port = server.port))
            coroutineScope {
                val pending = async(Dispatchers.IO) {
                    runCatching { service.readRange("/share/movie.mkv", 0, 1023) }
                }
                withContext(Dispatchers.IO) {
                    while (server.readCount == 0) Thread.sleep(20)
                }
                val startedAt = System.currentTimeMillis()
                service.disconnect()
                val result = pending.await()
                assertTrue(result.isFailure)
                assertTrue("关闭应当立即打断读取", System.currentTimeMillis() - startedAt < 3_000)
            }
        } finally {
            server.stop()
        }
    }
}
