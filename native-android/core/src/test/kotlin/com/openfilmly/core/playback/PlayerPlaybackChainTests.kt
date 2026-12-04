package com.openfilmly.core.playback

import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.EmbySession
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.MemoryRangeSource
import com.openfilmly.core.network.PlaybackWebDav
import com.openfilmly.core.network.PlaybackWebDavClient
import com.openfilmly.core.network.PlaybackWebDavConfig
import com.openfilmly.core.network.RangeSource
import com.openfilmly.core.network.SmbClientSession
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbFileEntry
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.SmbServiceException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.Charset
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.io.path.createTempDirectory

// ───────────────────────────── 测试桩 ─────────────────────────────

/** 按路径提供文件的 SMB 会话桩（目录列举按父目录过滤）。 */
private class PlayerMockSmbSession(private val files: Map<String, ByteArray>) : SmbClientSession {
    override suspend fun close() {}

    override suspend fun listShares(): List<SmbFileEntry> = emptyList()

    override suspend fun listDirectory(path: String): List<SmbFileEntry> {
        val dir = path.trimEnd('/')
        return files.keys.filter { ExternalSubtitleFinder.posixDirname(it) == dir }.sorted().map {
            SmbFileEntry(
                name = it.substringAfterLast('/'),
                path = it,
                share = "",
                isDirectory = false,
                sizeBytes = files.getValue(it).size.toLong()
            )
        }
    }

    override suspend fun fileSize(path: String): Long =
        files[path]?.size?.toLong() ?: throw SmbServiceException.FileNotFound(path)

    override suspend fun readRange(path: String, startInclusive: Long, endInclusive: Long): ByteArray {
        val data = files[path] ?: throw SmbServiceException.FileNotFound(path)
        val lower = maxOf(0, startInclusive.toInt())
        val upper = minOf(data.size - 1, endInclusive.toInt())
        return if (upper >= lower) data.copyOfRange(lower, upper + 1) else ByteArray(0)
    }
}

private val gb18030: Charset = Charset.forName("GB18030")
private val mkvMagic = byteArrayOf(0x1A, 0x45, 0xDF.toByte(), 0xA3.toByte(), 0x01, 0x02, 0x03, 0x04)

private data class HttpResult(val status: Int, val body: ByteArray, val headers: Map<String, String>) {
    fun text(): String = String(body, Charsets.UTF_8)
    fun header(name: String): String? = headers.entries.firstOrNull { it.key.equals(name, ignoreCase = true) }?.value
}

private fun http(url: String, range: String? = null, method: String = "GET"): HttpResult {
    val connection = URL(url).openConnection() as HttpURLConnection
    connection.connectTimeout = 10_000
    connection.readTimeout = 20_000
    connection.requestMethod = method
    connection.useCaches = false
    if (range != null) connection.setRequestProperty("Range", range)
    return try {
        val status = connection.responseCode
        val stream = if (status >= 400) connection.errorStream else connection.inputStream
        val body = stream?.use { it.readBytes() } ?: ByteArray(0)
        val headers = connection.headerFields.filterKeys { it != null }.mapValues { it.value.joinToString(", ") }
        HttpResult(status, body, headers)
    } finally {
        connection.disconnect()
    }
}

// ───────────────────────────── 片源解析 ─────────────────────────────

/** 片源解析规则测试。媒体行的格式取自真实迁移库（旧 Flutter SQLite 写入的 `path` / `full_path` / `details.source`）。 */
class PlayerSourceResolverTests {
    private class SmbStack(files: Map<String, ByteArray>) {
        val connects = CopyOnWriteArrayList<SmbConfig>()
        val service = SmbService { config ->
            connects += config
            PlayerMockSmbSession(files)
        }
        val proxy = LocalHttpRangeProxyServer()
    }

    private val stored = SmbConfig(host = "192.168.31.252", username = "xiaoyu", password = "pw")

    // 迁移库里的 SMB 电影：path 是 smb:// 直链，full_path 与 details.source.path 以共享名开头。
    @Test
    fun `smb movie row resolves to proxy url with normalized cjk subtitle`() = runBlocking {
        val moviePath = "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv"
        val subtitleText = "1\n00:00:01,000 --> 00:00:03,000\n我想玩个游戏\n"
        val stack = SmbStack(
            mapOf(
                moviePath to mkvMagic,
                "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.chs.srt" to subtitleText.toByteArray(gb18030),
                "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.en.srt" to
                    "1\n00:00:01,000 --> 00:00:03,000\nI want to play a game\n".toByteArray(),
                "/wd/电影/Saw I-VII/Saw.2.1080p.BluRay.x265-n0m1.chs.srt" to "other".toByteArray()
            )
        )
        try {
            val resolver = PlaybackSourceResolver(stack.service, stack.proxy, smbConfigProvider = { stored })
            val media = Media(
                id = "smb://192.168.31.252$moviePath",
                title = "电锯惊魂",
                type = MediaType.MOVIE,
                path = "smb://192.168.31.252$moviePath",
                fullPath = moviePath,
                detailsJson = """{"source":{"kind":"smb","host":"192.168.31.252","path":"/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv","share":"wd","domain":"","username":"xiaoyu"}}"""
            )
            val source = resolver.resolve(media)

            assertEquals(ResourceSourceType.SMB, source.sourceKind)
            assertTrue(source.uri, source.uri.startsWith("http://127.0.0.1:"))
            assertTrue(source.uri, source.uri.endsWith("/Saw.1080p.BluRay.x265-n0m1.mkv"))
            assertTrue(source.httpHeaders.isEmpty())

            // 连接时不绑定默认共享，凭据来自已保存配置。
            assertEquals(1, stack.connects.size)
            assertEquals("192.168.31.252", stack.connects.first().host)
            assertEquals("xiaoyu", stack.connects.first().username)
            assertEquals("pw", stack.connects.first().password)
            assertEquals("", stack.connects.first().share)

            // 视频经代理可按 Range 读取。
            val head = http(source.uri, range = "bytes=0-3")
            assertEquals(206, head.status)
            assertArrayEquals(mkvMagic.copyOfRange(0, 4), head.body)
            assertEquals("video/x-matroska", head.header("Content-Type"))

            // 只匹配同名字幕，简体中文排在最前；GBK 内容被转成 UTF-8 后以内存资源提供。
            assertEquals(listOf("chs", "en"), source.subtitles.map { it.language })
            assertEquals("外挂 · 简体中文 (Saw.1080p.BluRay.x265-n0m1.chs.srt)", source.subtitles.first().title)
            val subtitleUrl = source.subtitles.first().uri
            assertTrue(subtitleUrl, subtitleUrl.contains("/stream/memory-"))
            val subtitle = http(subtitleUrl)
            assertEquals(subtitleText, subtitle.text())
            assertEquals("application/x-subrip; charset=utf-8", subtitle.header("Content-Type"))

            // 重复解析同一文件返回同一个地址（不会无限登记新 token）。
            assertEquals(source.uri, resolver.resolve(media).uri)
        } finally {
            stack.proxy.stop()
        }
    }

    // 迁移库里的 SMB 剧集：剧的 source.path 是不带前导斜杠的目录，分集 path 是 smb:// 直链。
    @Test
    fun `smb episode inherits show source and plays episode file`() = runBlocking {
        val episodePath = "/wd/电视剧/绝命毒师/S05.第五季/S05E02.Madrigal.mkv"
        val stack = SmbStack(mapOf(episodePath to mkvMagic))
        try {
            val resolver = PlaybackSourceResolver(stack.service, stack.proxy, smbConfigProvider = { stored })
            val show = Media(
                id = "tv:smb:MTkyLjE2OC4zMS4yNTJ8d2Q:绝命毒师",
                title = "绝命毒师",
                type = MediaType.TV,
                path = "tv:smb:MTkyLjE2OC4zMS4yNTJ8d2Q:绝命毒师",
                fullPath = "wd/电视剧/绝命毒师",
                detailsJson = """{"source":{"kind":"smb","host":"192.168.31.252","path":"wd/电视剧/绝命毒师","share":"wd","domain":"","username":"xiaoyu"}}"""
            )
            val episode = Episode(
                id = "smb://192.168.31.252$episodePath",
                showId = show.id,
                seasonNumber = 5,
                episodeNumber = 2,
                title = "Madrigal",
                path = "smb://192.168.31.252$episodePath",
                fullPath = episodePath
            )

            val source = resolver.resolve(show, episode)
            assertEquals(ResourceSourceType.SMB, source.sourceKind)
            assertArrayEquals(mkvMagic, http(source.uri).body)

            // 旧版留下的占位分集路径（`tv:smb:…:s05`）不能当文件用：改用 fullPath。
            val placeholder = episode.copy(path = "tv:smb:xxx:s05")
            assertArrayEquals(mkvMagic, http(resolver.resolve(show, placeholder).uri).body)

            // 旧入口（带 AppConfig 的签名）保持可用，并带上标题与续播位置。
            val descriptor = resolver.resolve(show, episode, AppConfig(), 42_000L)
            assertEquals(source.uri, descriptor.urlOrPath)
            assertEquals("Madrigal", descriptor.title)
            assertEquals(42_000L, descriptor.startPositionMs)

            // 只给剧本身（没有选定分集）时不能把 `tv:` 占位 id 当文件播放。
            try {
                PlaybackSourceResolver().resolve(
                    Media(id = "tv:怪奇物语", title = "怪奇物语", type = MediaType.TV, path = "tv:怪奇物语")
                )
                fail("tv: 占位路径应当报错")
            } catch (error: PlaybackResolverException.NoEpisodes) {
                assertTrue(error.message!!.contains("暂无剧集"))
            }
        } finally {
            stack.proxy.stop()
        }
    }

    // 同一会话先后播放两个共享上的影片：不重复连接，且两个都能取到流。
    @Test
    fun `switching between shares in one session keeps working`() = runBlocking {
        val first = "/wd/电影/A.mkv"
        val second = "/wd-downloads/aria2-downloads/B.mkv"
        val stack = SmbStack(mapOf(first to "AAAA".toByteArray(), second to "BBBB".toByteArray()))
        try {
            val resolver = PlaybackSourceResolver(stack.service, stack.proxy, smbConfigProvider = { stored })
            fun media(path: String, share: String) = Media(
                id = "smb://192.168.31.252$path",
                title = path,
                type = MediaType.MOVIE,
                path = "smb://192.168.31.252$path",
                fullPath = path,
                detailsJson = """{"source":{"kind":"smb","host":"192.168.31.252","path":"$path","share":"$share"}}"""
            )
            val a = resolver.resolve(media(first, "wd"))
            val b = resolver.resolve(media(second, "wd-downloads"))
            assertNotEquals(a.uri, b.uri)
            assertEquals("AAAA", http(a.uri).text())
            assertEquals("BBBB", http(b.uri).text())
            // 第一个地址在切换之后仍然有效（返回上一部继续播）。
            assertEquals("AAAA", http(a.uri).text())

            assertEquals("同一主机只应连接一次", 1, stack.connects.size)
            assertEquals("", stack.connects.first().share)
        } finally {
            stack.proxy.stop()
        }
    }

    @Test
    fun `smb errors are specific`() = runBlocking {
        val stack = SmbStack(emptyMap())
        try {
            val media = Media(
                id = "m",
                title = "缺失",
                type = MediaType.MOVIE,
                path = "smb://192.168.31.252/wd/电影/missing.mkv",
                detailsJson = """{"source":{"kind":"smb","host":"192.168.31.252","path":"/wd/电影/missing.mkv","share":"wd"}}"""
            )

            // 1. 没有任何已保存凭据。
            try {
                PlaybackSourceResolver(stack.service, stack.proxy).resolve(media)
                fail("未配置凭据应当报错")
            } catch (error: PlaybackResolverException.SmbNotConfigured) {
                assertTrue(error.message!!.contains("SMB"))
            }

            // 2. 已保存的凭据属于另一台 NAS：不能悄悄拿去登录。
            val other = SmbConfig(host = "10.0.0.9", username = "someone", password = "secret")
            try {
                PlaybackSourceResolver(stack.service, stack.proxy, smbConfigProvider = { other }).resolve(media)
                fail("主机不一致应当报错")
            } catch (error: PlaybackResolverException.SmbNotConfigured) {
                assertTrue(error.message!!.contains("192.168.31.252"))
                assertTrue(error.message!!.contains("10.0.0.9"))
                assertFalse(error.message!!.contains("secret"))
            }
            assertFalse(stack.service.isConnected)

            // 3. 按主机查到正确凭据后能连上，但文件不存在 → 明确的「找不到文件」。
            val resolver = PlaybackSourceResolver(
                stack.service,
                stack.proxy,
                smbConfigProvider = { other },
                smbConfigForHost = { host -> if (host == "192.168.31.252") stored else null }
            )
            try {
                resolver.resolve(media)
                fail("文件不存在应当报错")
            } catch (error: PlaybackResolverException.SmbFileNotFound) {
                assertEquals("/wd/电影/missing.mkv", error.path)
            }

            // 4. 连接本身失败（NAS 不可达）：错误里带着底层的中文原因，而不是一直转圈。
            val unreachable = PlaybackSourceResolver(
                SmbService { throw SmbServiceException.ConnectionFailed("连接 192.168.31.252 超时，请确认 NAS 已开机且与本设备处于同一网络") },
                stack.proxy,
                smbConfigProvider = { stored }
            )
            try {
                unreachable.resolve(media)
                fail("连接失败应当报错")
            } catch (error: PlaybackResolverException.SmbNotConfigured) {
                assertTrue(error.message!!, error.message!!.contains("超时"))
                assertTrue(error.message!!, error.message!!.startsWith("SMB 连接失败"))
            }
        } finally {
            stack.proxy.stop()
        }
    }

    // 按主机挑凭据：多台 NAS 时不能拿错账号；旧版单一配置与片源列表都要能用。
    @Test
    fun `credentials are picked per host from app config`() {
        val config = AppConfig(
            smbHost = "192.168.31.252",
            smbUsername = "legacy",
            smbPassword = "legacy-pass",
            webdavUrl = "",
            resourceSources = listOf(
                ResourceSource(
                    name = "书房 NAS", type = ResourceSourceType.SMB, endpoint = "smb://10.0.0.8/media",
                    port = "1445", username = "bob", password = "bob-pass", domain = "HOME"
                ),
                ResourceSource(
                    name = "客厅 NAS", type = ResourceSourceType.SMB, endpoint = "192.168.31.252", username = "", password = ""
                ),
                ResourceSource(
                    name = "停用", type = ResourceSourceType.SMB, endpoint = "10.0.0.7", username = "x", enabled = false
                ),
                ResourceSource(
                    name = "DAV", type = ResourceSourceType.WEBDAV, endpoint = "nas.example.com", protocolScheme = "https",
                    port = "5006", path = "/dav/", username = "u", password = "p"
                ),
                ResourceSource(
                    name = "Jellyfin", type = ResourceSourceType.JELLYFIN, endpoint = "10.0.0.5", protocolScheme = "http",
                    username = "j", password = "jp"
                )
            )
        )
        val study = PlayerSourceCredentials.smbConfig(config, "10.0.0.8")!!
        assertEquals(SmbConfig(host = "10.0.0.8", port = 1445, username = "bob", password = "bob-pass", domain = "HOME"), study)

        // 片源条目没填账号、但主机与旧版配置相同：沿用旧版账号。
        val living = PlayerSourceCredentials.smbConfig(config, "192.168.31.252")!!
        assertEquals("legacy", living.username)
        assertEquals("legacy-pass", living.password)
        assertEquals(445, living.port)

        assertNull("停用的片源不参与匹配", PlayerSourceCredentials.smbConfig(config, "10.0.0.7"))
        assertNull(PlayerSourceCredentials.smbConfig(config, "172.16.0.1"))
        assertEquals("192.168.31.252", PlayerSourceCredentials.smbConfig(config, host = null)!!.host)
        assertEquals(
            "10.0.0.8",
            PlayerSourceCredentials.smbConfig(config.copy(smbHost = ""), host = null)!!.host
        )

        assertEquals(
            PlaybackWebDavConfig("https://nas.example.com:5006/dav", "u", "p"),
            PlayerSourceCredentials.webDavConfig(config)
        )
        assertEquals(
            PlaybackWebDavConfig("https://legacy.example.com/dav", "lu", "lp"),
            PlayerSourceCredentials.webDavConfig(
                config.copy(webdavUrl = "https://legacy.example.com/dav", webdavUsername = "lu", webdavPassword = "lp")
            )
        )
        assertEquals("http://10.0.0.5:8096", PlayerSourceCredentials.embyConfig(config)!!.url)
        assertNull(PlayerSourceCredentials.embyConfig(AppConfig()))
    }

    // 跨设备迁移来的 `/Volumes/<share>/…` 本地路径在本机不存在时，改走 SMB 流。
    @Test
    fun `missing volumes path falls back to smb stream`() = runBlocking {
        val volumePath = "/Volumes/__filmly_test_share__/IMDB TOP 250/001.肖申克的救赎/Shawshank.mkv"
        val smbPath = "/__filmly_test_share__/IMDB TOP 250/001.肖申克的救赎/Shawshank.mkv"
        val stack = SmbStack(mapOf(smbPath to mkvMagic))
        try {
            val resolver = PlaybackSourceResolver(stack.service, stack.proxy, smbConfigProvider = { stored })
            val media = Media(id = volumePath, title = "肖申克的救赎", type = MediaType.MOVIE, path = volumePath, fullPath = volumePath)
            val source = resolver.resolve(media)
            assertEquals(ResourceSourceType.SMB, source.sourceKind)
            assertArrayEquals(mkvMagic, http(source.uri).body)

            // 没有 SMB 能力时保持本地文件地址，由播放器报「找不到媒体文件」。
            val plain = PlaybackSourceResolver().resolve(media)
            assertEquals(ResourceSourceType.LOCAL, plain.sourceKind)
            assertTrue(plain.uri, plain.uri.startsWith("file:///Volumes/"))
        } finally {
            stack.proxy.stop()
        }
    }

    @Test
    fun `local file keeps raw sidecar uris with flutter labels`() = runBlocking {
        val dir = createTempDirectory("filmly_resolver").toFile()
        try {
            val video = File(dir, "沙丘 2.mkv").apply { writeBytes(mkvMagic) }
            val chs = File(dir, "沙丘 2.chs.srt").apply {
                writeBytes("1\n00:00:01,000 --> 00:00:02,000\n香料必须流动\n".toByteArray(gb18030))
            }
            File(dir, "沙丘 2.srt").writeText("1\n00:00:01,000 --> 00:00:02,000\nThe spice must flow\n")
            File(dir, "沙丘 3.chs.srt").writeText("别的片子")
            File(dir, "沙丘 2.nfo").writeText("不是字幕")

            val source = PlaybackSourceResolver().resolve(
                Media(id = "local", title = "沙丘 2", type = MediaType.MOVIE, path = video.path, fullPath = video.path)
            )
            assertEquals(ResourceSourceType.LOCAL, source.sourceKind)
            assertTrue(source.uri, source.uri.startsWith("file:///"))
            assertFalse("空格与中文必须被编码", source.uri.contains(' '))
            assertEquals(
                video.path.replace('\\', '/'),
                PlaybackUriClassifier.localFilePath(source.uri)?.replace('\\', '/')
            )
            assertEquals(2, source.subtitles.size)
            assertEquals("外挂 · 简体中文 (沙丘 2.chs.srt)", source.subtitles[0].title)
            assertEquals("外挂 · 沙丘 2.srt", source.subtitles[1].title)
            // 保持原始文件地址（编码归一化在挂载时做），而不是代理地址。
            assertEquals(
                chs.path.replace('\\', '/'),
                PlaybackUriClassifier.localFilePath(source.subtitles[0].uri)?.replace('\\', '/')
            )
            assertTrue(source.subtitles.all { it.uri.startsWith("file://") })

            // `file://` 形式的入库路径与 content URI。
            val viaFileUri = PlaybackSourceResolver().resolve(
                Media(id = "local2", title = "沙丘 2", type = MediaType.MOVIE, path = source.uri)
            )
            assertEquals(source.uri, viaFileUri.uri)
            assertEquals(2, viaFileUri.subtitles.size)

            val winUri = PlaybackUrlBuilder.fileUri("C:\\Users\\demo\\沙丘 2.mkv")
            assertEquals("file:///C:/Users/demo/%E6%B2%99%E4%B8%98%202.mkv", winUri)
            assertEquals("C:/Users/demo/沙丘 2.mkv", PlaybackUriClassifier.localFilePath(winUri))
            val content = PlaybackSourceResolver().resolve(
                Media(id = "c", title = "相册视频", type = MediaType.MOVIE, path = "content://media/external/video/media/42")
            )
            assertEquals("content://media/external/video/media/42", content.uri)
            assertTrue(content.subtitles.isEmpty())

            try {
                PlaybackSourceResolver().resolve(Media(id = "e", title = "空", type = MediaType.MOVIE, path = ""))
                fail("空路径应当报错")
            } catch (error: PlaybackResolverException.NoPlayableSource) {
                assertTrue(error.message!!.isNotEmpty())
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `webdav details source encodes path and finds subtitles`() = runBlocking {
        val subtitleText = "1\n00:00:01,000 --> 00:00:02,000\n降临\n"
        val propfind = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
              <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>8</D:getcontentlength></D:prop></D:propstat></D:response>
              <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.chs.srt</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>40</D:getcontentlength></D:prop></D:propstat></D:response>
            </D:multistatus>
        """.trimIndent()
        val requests = CopyOnWriteArrayList<HttpRequest>()
        val transport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                requests += request
                assertEquals("Basic dTpw", request.headers["Authorization"])
                return when {
                    request.method == "PROPFIND" -> HttpResponse(207, body = propfind.toByteArray())
                    request.url.endsWith(".chs.srt") -> HttpResponse(200, body = subtitleText.toByteArray(gb18030))
                    else -> HttpResponse(404)
                }
            }
        }
        val proxy = LocalHttpRangeProxyServer()
        try {
            val resolver = PlaybackSourceResolver(
                proxyServer = proxy,
                webDavConfigProvider = { PlaybackWebDavConfig("https://nas.example.com/dav", "u", "p") },
                webDavClientFactory = { PlaybackWebDavClient(transport, it) }
            )
            val media = Media(
                id = "webdav|https://old.example.com/dav|/电影/Arrival 2016.mkv",
                title = "降临",
                type = MediaType.MOVIE,
                path = "webdav|https://old.example.com/dav|/电影/Arrival 2016.mkv",
                fullPath = "/电影/Arrival 2016.mkv",
                detailsJson = """{"source":{"kind":"webdav","base":"https://old.example.com/dav","path":"/电影/Arrival 2016.mkv"}}"""
            )
            val source = resolver.resolve(media)

            // 用当前配置的根地址 + 逐段百分号编码。
            assertEquals(ResourceSourceType.WEBDAV, source.sourceKind)
            assertEquals("https://nas.example.com/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv", source.uri)
            assertEquals("Basic dTpw", source.httpHeaders["Authorization"])
            assertEquals(
                "https://nas.example.com/dav/%E7%94%B5%E5%BD%B1/",
                requests.first { it.method == "PROPFIND" }.url
            )

            assertEquals(1, source.subtitles.size)
            assertEquals("外挂 · 简体中文 (Arrival 2016.chs.srt)", source.subtitles.first().title)
            val subtitleUrl = source.subtitles.first().uri
            assertTrue(subtitleUrl, subtitleUrl.startsWith("http://127.0.0.1:"))
            assertEquals(subtitleText, http(subtitleUrl).text())

            // 凭据被清空：回退到入库时记录的根地址，不带鉴权头，也不去列目录。
            val anonymous = PlaybackSourceResolver(proxyServer = proxy).resolve(media)
            assertEquals("https://old.example.com/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv", anonymous.uri)
            assertTrue(anonymous.httpHeaders.isEmpty())
            assertTrue(anonymous.subtitles.isEmpty())

            // 剧集继承 WebDAV 来源并指向分集文件。
            val show = Media(
                id = "tv:webdav:x:三体",
                title = "三体",
                type = MediaType.TV,
                path = "tv:webdav:x:三体",
                detailsJson = """{"source":{"kind":"webdav","base":"https://old.example.com/dav","path":"/剧集/三体"}}"""
            )
            val episode = Episode(
                id = "webdav|https://old.example.com/dav|/剧集/三体/S01E01.mkv",
                showId = show.id, seasonNumber = 1, episodeNumber = 1, title = "",
                path = "webdav|https://old.example.com/dav|/剧集/三体/S01E01.mkv",
                fullPath = "/剧集/三体/S01E01.mkv"
            )
            assertEquals(
                "https://old.example.com/dav/%E5%89%A7%E9%9B%86/%E4%B8%89%E4%BD%93/S01E01.mkv",
                PlaybackSourceResolver().resolve(show, episode).uri
            )
        } finally {
            proxy.stop()
        }
    }

    /** 根因 6：WebDAV Basic 凭据要写进 URL 的 userinfo 交给 libVLC（它没有通用的自定义请求头选项）。 */
    @Test
    fun `webdav basic credentials are embedded into the url for libvlc`() = runBlocking {
        val headers = PlaybackWebDavConfig("https://nas.example.com/dav", "xiao yu@home", "p@ss:w/rd?#").authHeaders
        val embedded = PlaybackUrlBuilder.embeddingBasicCredentials(
            "https://nas.example.com:5006/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv?x=1",
            headers
        )
        assertEquals(
            "https://xiao%20yu%40home:p%40ss%3Aw%2Frd%3F%23@nas.example.com:5006/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv?x=1",
            embedded
        )
        // 还原出来的凭据与原始账号密码一致（URL 结构没有被特殊字符破坏）。
        val uri = java.net.URI(embedded)
        assertEquals("nas.example.com", uri.host)
        assertEquals(5006, uri.port)
        assertEquals("xiao yu@home:p@ss:w/rd?#", uri.userInfo)
        assertEquals("xiao yu@home" to "p@ss:w/rd?#", PlaybackUrlBuilder.basicCredentials(headers))

        // 请求头大小写不敏感；已有 userinfo 会被替换而不是叠加。
        assertEquals(
            "http://u:p@h/a.mkv",
            PlaybackUrlBuilder.embeddingBasicCredentials("http://old:cred@h/a.mkv", mapOf("authorization" to "basic dTpw"))
        )
        // 非 Basic / 没有凭据 / 非 HTTP / 用户名为空：原样返回。
        val plain = "https://h/a.mkv"
        assertEquals(plain, PlaybackUrlBuilder.embeddingBasicCredentials(plain, emptyMap()))
        assertEquals(plain, PlaybackUrlBuilder.embeddingBasicCredentials(plain, mapOf("Authorization" to "Bearer abc")))
        assertEquals(plain, PlaybackUrlBuilder.embeddingBasicCredentials(plain, mapOf("Authorization" to "Basic !!!")))
        assertEquals(plain, PlaybackUrlBuilder.embeddingBasicCredentials(plain, mapOf("Authorization" to "Basic OnBhc3M=")))
        assertEquals(
            "file:///a.mkv",
            PlaybackUrlBuilder.embeddingBasicCredentials("file:///a.mkv", mapOf("Authorization" to "Basic dTpw"))
        )
        // 没有账号密码时不产生鉴权头。
        assertTrue(PlaybackWebDavConfig("https://h/dav").authHeaders.isEmpty())
        assertEquals("https://h/dav/a%20b.mkv", PlaybackWebDav.buildFileUrl("h/dav/", "a b.mkv"))
    }

    @Test
    fun `direct http link only gets credentials under configured webdav root`() = runBlocking {
        val resolver = PlaybackSourceResolver(
            webDavConfigProvider = { PlaybackWebDavConfig("https://nas.example.com/dav", "u", "p") }
        )
        val inside = resolver.resolve(
            Media(id = "a", title = "a", type = MediaType.MOVIE, path = "https://nas.example.com/dav/Movies/a.mkv")
        )
        assertEquals("Basic dTpw", inside.httpHeaders["Authorization"])

        val outside = resolver.resolve(
            Media(id = "b", title = "b", type = MediaType.MOVIE, path = "https://cdn.other.example/video/b.mp4")
        )
        assertEquals("https://cdn.other.example/video/b.mp4", outside.uri)
        assertTrue("不能把 WebDAV 账号发给无关主机", outside.httpHeaders.isEmpty())

        val sibling = resolver.resolve(
            Media(id = "c", title = "c", type = MediaType.MOVIE, path = "https://nas.example.com/davx/c.mp4")
        )
        assertTrue(sibling.httpHeaders.isEmpty())

        val scheme = resolver.resolve(
            Media(id = "d", title = "d", type = MediaType.MOVIE, path = "webdavs://电影/a b.mkv")
        )
        assertEquals("https://nas.example.com/dav/%E7%94%B5%E5%BD%B1/a%20b.mkv", scheme.uri)
        assertEquals("Basic dTpw", scheme.httpHeaders["Authorization"])
    }

    @Test
    fun `emby details source builds stream url or fails clearly`() = runBlocking {
        val media = Media(
            id = "emby|http://emby.local:8096|9988",
            title = "Emby Film",
            type = MediaType.MOVIE,
            path = "emby|http://emby.local:8096|9988",
            fullPath = "9988",
            detailsJson = """{"source":{"kind":"emby","base":"http://emby.local:8096","itemId":"9988"}}"""
        )
        val session = EmbySession(userId = "u1", accessToken = "tok", serverBaseUrl = "http://emby.local:8096/")
        val source = PlaybackSourceResolver(embySessionProvider = { session }).resolve(media)
        assertEquals(ResourceSourceType.EMBY, source.sourceKind)
        assertEquals("http://emby.local:8096/Videos/9988/stream?static=true&api_key=tok", source.uri)

        // 剧集分集：itemId 取分集的 fullPath。
        val show = media.copy(id = "emby|http://emby.local:8096|500", type = MediaType.TV)
        val episode = Episode(
            id = "emby-ep|501", showId = show.id, seasonNumber = 1, episodeNumber = 1, title = "Pilot",
            path = "501", fullPath = "501"
        )
        assertTrue(
            PlaybackSourceResolver(embySessionProvider = { session }).resolve(show, episode).uri
                .startsWith("http://emby.local:8096/Videos/501/stream?")
        )

        // 未登录时不能把 `emby|…` 当成本地文件路径去播。
        try {
            PlaybackSourceResolver().resolve(media)
            fail("未登录 Emby 应当报错")
        } catch (error: PlaybackResolverException.EmbyNotConnected) {
            assertTrue(error.message!!.contains("Emby"))
        }
        // 没有 source 元数据、只剩 `emby|…` 路径的旧行同样要明确报错。
        try {
            PlaybackSourceResolver().resolve(media.copy(detailsJson = null))
            fail("应当报错")
        } catch (_: PlaybackResolverException.EmbyNotConnected) {
        }
        // 登录失败：带上原因。
        try {
            PlaybackSourceResolver(embySessionProvider = { throw IllegalStateException("认证失败（HTTP 401）") }).resolve(media)
            fail("登录失败应当报错")
        } catch (error: PlaybackResolverException.EmbyNotConnected) {
            assertTrue(error.message!!, error.message!!.contains("401"))
        }
    }
}

// ───────────────────────────── 本地 Range 代理 ─────────────────────────────

class PlayerRangeProxyTests {
    @Test
    fun `range semantics for streamed and memory resources`() = runBlocking {
        val payload = ByteArray(4096) { (it and 0xFF).toByte() }
        val proxy = LocalHttpRangeProxyServer()
        proxy.start()
        try {
            val url = proxy.urlFor("/share/目录/影片 [1080p].mkv", "影片 [1080p]'s cut.mkv") {
                MemoryRangeSource(payload, "video/x-matroska")
            }
            // 文件名里的中文、空格、方括号、撇号都必须被编码。
            val last = url.substringAfterLast('/')
            assertFalse(last, last.any { it in " []'" || it.code > 127 })
            assertTrue(last, last.endsWith(".mkv"))
            // 同一路径重复注册返回同一地址。
            assertEquals(url, proxy.urlFor("/share/目录/影片 [1080p].mkv", "影片 [1080p]'s cut.mkv") { error("不应重复创建") })

            // 无 Range → 200 全量。
            val full = http(url)
            assertEquals(200, full.status)
            assertArrayEquals(payload, full.body)
            assertEquals("bytes", full.header("Accept-Ranges"))

            val middle = http(url, "bytes=100-199")
            assertEquals(206, middle.status)
            assertEquals("bytes 100-199/4096", middle.header("Content-Range"))
            assertArrayEquals(payload.copyOfRange(100, 200), middle.body)

            val openEnded = http(url, "bytes=4000-")
            assertEquals(206, openEnded.status)
            assertArrayEquals(payload.copyOfRange(4000, 4096), openEnded.body)

            // 结尾越界的请求被截断到文件末尾。
            val clamped = http(url, "bytes=4090-9999")
            assertEquals("bytes 4090-4095/4096", clamped.header("Content-Range"))
            assertEquals(6, clamped.body.size)

            // 后缀 Range（MKV 索引 / MP4 moov 常在文件末尾）。
            val suffix = http(url, "bytes=-16")
            assertEquals(206, suffix.status)
            assertArrayEquals(payload.copyOfRange(4080, 4096), suffix.body)

            val unsatisfiable = http(url, "bytes=5000-6000")
            assertEquals(416, unsatisfiable.status)
            assertEquals("bytes */4096", unsatisfiable.header("Content-Range"))

            val head = http(url, "bytes=0-9", method = "HEAD")
            assertEquals(206, head.status)
            assertTrue(head.body.isEmpty())
            assertEquals("10", head.header("Content-Length"))

            // 内存资源（转码后的字幕）。
            val memory = http(proxy.urlForBytes("你好".toByteArray(), "中文 字幕.ass"))
            assertEquals("你好", memory.text())
            assertEquals("text/x-ssa; charset=utf-8", memory.header("Content-Type"))

            // 旧接口：自定义 token，不带文件名。
            val legacy = proxy.registerSource(MemoryRangeSource(payload, "video/mp4"), "demo-vid")
            assertEquals("http://127.0.0.1:${proxy.port}/stream/demo-vid", legacy)
            assertEquals(206, http(legacy, "bytes=0-0").status)

            // 未注册的 token。
            assertEquals(404, http("http://127.0.0.1:${proxy.port}/stream/999/x.mkv").status)
            assertEquals(404, http("http://127.0.0.1:${proxy.port}/other").status)
        } finally {
            proxy.stop()
        }
    }

    @Test
    fun `source error surfaces as 500 instead of hanging or an empty 200`() = runBlocking {
        val proxy = LocalHttpRangeProxyServer()
        proxy.start()
        try {
            val broken = object : RangeSource {
                override val contentLength: Long get() = 0L
                override val contentType: String = "video/x-matroska"
                override suspend fun resolveLength(): Long = throw SmbServiceException.FileNotFound("/share/missing.mkv")
                override suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray = ByteArray(0)
            }
            val response = http(proxy.urlFor("/share/missing.mkv", "missing.mkv") { broken })
            assertEquals(500, response.status)
            assertTrue(response.text(), response.text().contains("找不到 SMB 文件"))
        } finally {
            proxy.stop()
        }
    }

    @Test
    fun `restart keeps previously issued urls valid`() = runBlocking {
        val proxy = LocalHttpRangeProxyServer()
        // 并发启动只绑定一个监听端口。
        val ports = coroutineScope {
            (1..4).map { async(Dispatchers.IO) { proxy.start() } }.awaitAll()
        }
        assertEquals(1, ports.toSet().size)
        val portBefore = proxy.port
        assertTrue(portBefore > 0)
        val url = proxy.urlFor("/a.mkv", "a.mkv") { MemoryRangeSource("payload".toByteArray(), "video/x-matroska") }

        // 模拟监听被系统回收（应用进后台）后重新起播。
        proxy.stop()
        assertFalse(proxy.isRunning)
        assertEquals(0, proxy.port)
        proxy.start()
        assertEquals("重启后应复用原端口", portBefore, proxy.port)

        val response = http(url)
        assertEquals(200, response.status)
        assertEquals("payload", response.text())

        // 退出播放器后可以清掉登记的数据源。
        proxy.clearSources()
        assertEquals(404, http(url).status)
        proxy.stop()
    }
}
