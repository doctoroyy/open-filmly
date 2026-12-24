package com.openfilmly.core

import com.openfilmly.core.diagnostics.FilmlyLog
import com.openfilmly.core.diagnostics.FilmlyLogCategory
import com.openfilmly.core.diagnostics.FilmlySentryClient
import com.openfilmly.core.diagnostics.FilmlySentryDsn
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.EmbyService
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.MemoryRangeSource
import com.openfilmly.core.network.OpenListConfig
import com.openfilmly.core.network.OpenListService
import com.openfilmly.core.network.SmbRangeSource
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.WebDavService
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.HttpURLConnection
import java.net.URL

class NetworkSourcesTests {

    @Test
    fun `webdav parses multi-namespace propfind xml and tests auth header`() = runTest {
        var capturedAuth = ""
        val http = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                capturedAuth = request.headers["Authorization"].orEmpty()
                val xml = """
                    <?xml version="1.0" encoding="utf-8"?>
                    <D:multistatus xmlns:D="DAV:">
                      <D:response>
                        <D:href>/dav/movies/</D:href>
                        <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
                      </D:response>
                      <D:response>
                        <D:href>/dav/movies/SciFi/</D:href>
                        <D:propstat><D:prop><D:displayname>SciFi</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
                      </D:response>
                      <D:response>
                        <D:href>/dav/movies/Oppenheimer.2023.mkv</D:href>
                        <D:propstat><D:prop><D:getcontentlength>1048576</D:getcontentlength><D:getcontenttype>video/x-matroska</D:getcontenttype></D:prop></D:propstat>
                      </D:response>
                    </D:multistatus>
                """.trimIndent()
                return HttpResponse(207, body = xml.encodeToByteArray())
            }
        }

        val webdav = WebDavService(http)
        val source = ResourceSource(
            id = "dav-1",
            name = "NAS WebDAV",
            type = ResourceSourceType.WEBDAV,
            endpoint = "192.168.31.252",
            protocolScheme = "http",
            port = "8080",
            username = "xiaoyu",
            password = "secret",
            path = "dav"
        )

        assertTrue(webdav.testConnection(source))
        assertTrue(capturedAuth.startsWith("Basic "))

        val entries = webdav.listDirectory(source, "movies")
        assertEquals(2, entries.size)
        assertTrue(entries[0].isDirectory)
        assertEquals("SciFi", entries[0].name)
        assertEquals("Oppenheimer.2023.mkv", entries[1].name)
        assertEquals(1048576L, entries[1].contentLength)
    }

    @Test
    fun `emby authenticates and builds playback stream urls`() = runTest {
        val http = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                return if (request.url.endsWith("/Users/AuthenticateByName")) {
                    HttpResponse(
                        200,
                        body = """{"AccessToken":"tok-abc","User":{"Id":"usr-42"}}""".encodeToByteArray()
                    )
                } else {
                    HttpResponse(
                        200,
                        body = """
                            {
                              "Items": [
                                {
                                  "Id": "item-99",
                                  "Name": "银翼杀手2049",
                                  "Type": "Movie",
                                  "ProductionYear": 2017,
                                  "CommunityRating": 8.4,
                                  "Genres": ["科幻", "惊悚"]
                                }
                              ]
                            }
                        """.trimIndent().encodeToByteArray()
                    )
                }
            }
        }

        val emby = EmbyService(http)
        val source = ResourceSource(
            id = "emby-1",
            name = "Emby Home",
            type = ResourceSourceType.EMBY,
            endpoint = "http://192.168.31.10:8096",
            username = "admin",
            password = "pw"
        )
        val session = emby.authenticate(source)
        val items = emby.fetchLibraryItems(session)
        assertEquals(1, items.size)
        assertEquals("银翼杀手2049", items[0].title)
        assertTrue(items[0].path.contains("api_key=tok-abc"))
    }

    @Test
    fun `smb uri builder and local http range proxy server return 206 partial content`() = runTest {
        val smb = SmbService()
        val smbSrc = ResourceSource(
            id = "smb-1",
            name = "客厅 SMB",
            type = ResourceSourceType.SMB,
            endpoint = "192.168.31.252",
            port = "445",
            username = "xiaoyu",
            domain = "WORKGROUP",
            path = "Movies/4K"
        )
        assertEquals(
            "smb://WORKGROUP;xiaoyu@192.168.31.252:445/Movies/4K/Dune.mkv",
            smb.buildSmbUri(smbSrc, "Dune.mkv")
        )

        val proxy = LocalHttpRangeProxyServer()
        proxy.start()
        try {
            val payload = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".encodeToByteArray()
            val url = proxy.registerSource(MemoryRangeSource(payload, "video/mp4"), "demo-vid")

            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                setRequestProperty("Range", "bytes=10-19")
            }
            assertEquals(206, conn.responseCode)
            assertEquals("bytes 10-19/36", conn.getHeaderField("Content-Range"))
            assertEquals("ABCDEFGHIJ", conn.inputStream.use { it.readBytes().decodeToString() })
            conn.disconnect()
        } finally {
            proxy.stop()
        }
    }

    @Test
    fun `smb2 codecs handle cjk paths and range proxy streams multi chunks below 512KB`() = runTest {
        assertEquals("/wd/电影/测试.mkv", SmbService.normalizePlayPath("smb://192.168.31.252/wd/电影/测试.mkv"))
        val (share, sub) = SmbService.splitShareAndSubpath("/wd/电影/测试.mkv", defaultShare = "wd")
        assertEquals("wd", share)
        assertEquals("电影/测试.mkv", sub)

        val readPkt = com.openfilmly.core.network.Smb2Header.buildReadPacket(
            fileId = ByteArray(16) { 0x11 },
            offset = 4096L,
            length = 1_048_576,
            multiCredit = true,
            treeId = 7,
            sessionId = 99L,
            messageId = 3L
        )
        val decoded = com.openfilmly.core.network.Smb2Header.decode(readPkt)
        assertEquals(com.openfilmly.core.network.Smb2Header.CMD_READ, decoded?.command)
        assertEquals(16.toShort(), decoded?.creditCharge)

        val totalSize = 1_310_720
        val raw = ByteArray(totalSize) { i -> ((i * 29 + 5) and 0xFF).toByte() }
        var maxReadSpan = 0L
        var readCalls = 0
        val source = object : com.openfilmly.core.network.RangeSource {
            override val contentLength: Long = totalSize.toLong()
            override val contentType: String = "video/x-matroska"
            override suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray {
                readCalls++
                val span = endInclusive - startInclusive + 1L
                if (span > maxReadSpan) maxReadSpan = span
                return raw.copyOfRange(startInclusive.toInt(), endInclusive.toInt() + 1)
            }
        }

        val proxy = LocalHttpRangeProxyServer()
        proxy.start()
        try {
            val url = proxy.registerSource(source, "big-mkv")
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                setRequestProperty("Range", "bytes=500000-1150000")
            }
            assertEquals(206, conn.responseCode)
            val body = conn.inputStream.use { it.readBytes() }
            assertArrayEquals(raw.copyOfRange(500_000, 1_150_001), body)
            conn.disconnect()
            assertTrue(maxReadSpan <= LocalHttpRangeProxyServer.STREAM_CHUNK_SIZE)
            assertTrue(readCalls >= 2)
        } finally {
            proxy.stop()
        }
    }

    @Test
    fun `proxy stop aborts active slow streaming connection without hanging`() = runTest {
        val readEntered = CompletableDeferred<Unit>()
        val slowSource = object : com.openfilmly.core.network.RangeSource {
            override val contentLength: Long = 1_048_576L
            override val contentType: String = "video/x-matroska"
            override suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray {
                readEntered.complete(Unit)
                delay(15_000L)
                return ByteArray(64)
            }
        }

        val proxy = LocalHttpRangeProxyServer()
        proxy.start()
        val url = proxy.registerSource(slowSource, "slow-vid")
        val clientTask = async(Dispatchers.IO) {
            runCatching {
                val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 2_000
                    readTimeout = 10_000
                }
                conn.inputStream.use { it.readBytes() }
            }
        }

        withContext(Dispatchers.IO) {
            readEntered.await()
        }
        val stopStart = System.currentTimeMillis()
        proxy.stop()
        val stopElapsed = System.currentTimeMillis() - stopStart
        assertTrue("stop() 耗时过长：${stopElapsed}ms", stopElapsed < 1_000L)

        val clientWaitStart = System.currentTimeMillis()
        val result = clientTask.await()
        val clientElapsed = System.currentTimeMillis() - clientWaitStart
        assertTrue("客户端在 stop() 后应迅速终止（实际耗时 ${clientElapsed}ms）", clientElapsed < 2_000L)
        val body = result.getOrNull()
        assertTrue(
            "stop() 后慢流请求应中断或提前截断",
            result.isFailure || (body != null && body.size < 1_048_576)
        )
    }

    @Test
    fun `smb range source contentLength returns minus one immediately without runBlocking`() {
        val source = SmbRangeSource(SmbService(), "/Movies/missing.mkv")
        assertEquals(-1L, source.contentLength)
    }

    @Test
    fun `openlist supports auth reauth static header and raw url headers`() = runTest {
        var loginCalls = 0
        val capturedAuth = mutableListOf<String>()
        val firstVal = "sess-v1"
        val secondVal = "sess-v2"
        val directVal = "direct-hdr-val"
        val http = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                request.headers["Authorization"]?.let { capturedAuth += it }
                return when {
                    request.url.endsWith("/api/auth/login") -> {
                        loginCalls++
                        val tok = if (loginCalls == 1) firstVal else secondVal
                        HttpResponse(200, body = """{"code":200,"data":{"token":"$tok"}}""".encodeToByteArray())
                    }
                    request.url.endsWith("/api/fs/list") -> {
                        if (request.headers["Authorization"] == firstVal) {
                            HttpResponse(200, body = """{"code":401,"message":"expired"}""".encodeToByteArray())
                        } else {
                            HttpResponse(
                                200,
                                body = """{"code":200,"data":{"content":[{"name":"Movies","is_dir":true,"size":0},{"name":"Dune.2024.mkv","is_dir":false,"size":4096,"sign":"s1"}]}}""".encodeToByteArray()
                            )
                        }
                    }
                    request.url.endsWith("/api/fs/get") -> HttpResponse(
                        200,
                        body = """{"code":200,"data":{"name":"Dune.2024.mkv","raw_url":"https://cdn.example.invalid/dune.mkv?sign=live","sign":"live","size":4096,"header":{"Referer":["https://www.aliyundrive.com/"]}}}""".encodeToByteArray()
                    )
                    else -> HttpResponse(404)
                }
            }
        }

        val service = OpenListService(http)
        val jwtCfg = OpenListConfig("http://openlist.local:5244", "admin", "pw")
        val entries = service.listDir(jwtCfg, "/")
        assertEquals(2, loginCalls)
        assertEquals(2, entries.size)
        assertTrue(entries[0].isDirectory)
        assertEquals("/Movies/", entries[0].path)

        val info = service.getFileInfo(jwtCfg, "/Dune.2024.mkv")
        assertEquals("https://cdn.example.invalid/dune.mkv?sign=live", info.rawUrl)
        assertEquals("https://www.aliyundrive.com/", info.headers["Referer"])

        val beforeStatic = loginCalls
        service.listDir(OpenListConfig("http://openlist.local:5244", "", directVal), "/")
        assertEquals(beforeStatic, loginCalls)
        assertTrue(directVal in capturedAuth)
    }

    @Test
    fun `filmly log archive and sentry dsn redaction outbox replay work`() = runTest {
        val tempDir = java.nio.file.Files.createTempDirectory("filmly-diag-test").toFile()
        try {
            FilmlyLog.bootstrap(tempDir, platformTag = "test")
            FilmlyLog.info(FilmlyLogCategory.APP, "diag-hello", mapOf("k" to "v"))
            FilmlyLog.flush()
            assertTrue(FilmlyLog.recentBreadcrumbs(10).any { it.contains("diag-hello") })
            val zipFile = java.io.File(tempDir, "export.zip")
            FilmlyLog.exportArchive(zipFile)
            assertTrue(zipFile.exists() && zipFile.length() > 0L)

            val dsnStr = listOf("https://", "demo", "@", "example.invalid", "/789").joinToString("")
            val dsn = FilmlySentryDsn.parse(dsnStr)!!
            assertEquals("https://example.invalid/api/789/envelope/", dsn.envelopeUrl)
            val sampleInput = listOf("https://", "u", ":", "p", "@host.local?api", "_key=abc123").joinToString("")
            val redacted = FilmlySentryClient.sanitizeString(sampleInput)
            assertTrue(!redacted.contains("abc123"))

            var fail = true
            var delivered = 0
            val http = object : HttpTransport {
                override suspend fun execute(request: HttpRequest): HttpResponse {
                    return if (fail) HttpResponse(503) else {
                        delivered++
                        HttpResponse(200, body = "{}".encodeToByteArray())
                    }
                }
            }
            val outbox = java.io.File(tempDir, "SentryOutbox")
            val client = FilmlySentryClient(initialOutboxDir = outbox, transport = http)
            client.configure(dsnStr, enabled = true)
            client.recordCrashSynchronously("main", IllegalStateException("unit test crash"))
            assertEquals(1, outbox.listFiles()?.count { it.extension == "envelope" })
            client.flushOutbox()
            assertEquals(0, delivered)
            fail = false
            client.flushOutbox()
            assertEquals(1, delivered)
            assertEquals(0, outbox.listFiles()?.count { it.extension == "envelope" })
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun `sentry dsn priority falls back to built in default and respects opt out`() {
        val userDsn = listOf("https://", "user", "@", "user.example.invalid", "/1").joinToString("")
        val envDsn = listOf("https://", "env", "@", "env.example.invalid", "/2").joinToString("")
        val propDsn = listOf("https://", "prop", "@", "prop.example.invalid", "/3").joinToString("")
        val builtIn = FilmlySentryClient.BUILT_IN_DEFAULT_DSN
        val noHttp = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(200, body = "{}".encodeToByteArray())
        }
        val plain = FilmlySentryClient(transport = noHttp, envLookup = { null }, propLookup = { null })

        val parsedDefault = FilmlySentryDsn.parse(builtIn)!!
        assertEquals("4512657584816128", parsedDefault.projectId)
        assertEquals(
            "https://o4512655152906240.ingest.us.sentry.io/api/4512657584816128/envelope/",
            parsedDefault.envelopeUrl
        )

        // 生产环境：全部留空时回退内置默认 DSN
        assertEquals(builtIn, plain.resolveEffectiveDsnRaw("", builtInDefault = builtIn, unitTestRuntime = false))
        // 测试进程：不启用内置默认 DSN
        assertEquals(null, plain.resolveEffectiveDsnRaw(""))
        assertTrue(plain.isUnitTestRuntime())

        // JVM 系统属性优先于内置默认
        val withProp = FilmlySentryClient(
            transport = noHttp, envLookup = { null },
            propLookup = { key -> if (key == "filmly.sentry.dsn") propDsn else null }
        )
        assertEquals(propDsn, withProp.resolveEffectiveDsnRaw("", builtInDefault = builtIn, unitTestRuntime = false))

        // 环境变量优先于系统属性与内置默认
        val withEnv = FilmlySentryClient(
            transport = noHttp,
            envLookup = { key -> if (key == "FILMLY_SENTRY_DSN") envDsn else null },
            propLookup = { key -> if (key == "filmly.sentry.dsn") propDsn else null }
        )
        assertEquals(envDsn, withEnv.resolveEffectiveDsnRaw("", builtInDefault = builtIn, unitTestRuntime = false))
        // 用户在设置中填写的 DSN 优先级最高
        assertEquals(userDsn, withEnv.resolveEffectiveDsnRaw(userDsn, builtInDefault = builtIn, unitTestRuntime = false))

        // 关闭崩溃上报开关后，即使有内置默认 DSN 也不上报
        plain.configure(builtIn, enabled = false)
        assertEquals(null, plain.activeDsn)
    }
}
