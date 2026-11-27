package com.openfilmly.core.playback

import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.intelligence.PlayerCompanionService
import com.openfilmly.core.intelligence.PlayerTranscriptSubtitleExporter
import com.openfilmly.core.llm.LlmErrorKind
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.TranscriptSegment
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.charset.Charset
import kotlin.io.path.createTempDirectory

/**
 * 播放器纯逻辑与伴看问答单测（1:1 对齐 Swift `PlayerSupportTests` 与 `PlayerCompanionServiceTests`）。
 */
class PlayerSupportTests {
    private val gb18030: Charset = Charset.forName("GB18030")

    @Test
    fun `subtitle preference prefers simplified then chinese then any sidecar`() {
        val english = MediaTrackInfo(id = "2", title = "English", language = "eng")
        val traditional = MediaTrackInfo(id = "3", title = "繁體", language = "chi")
        val simplified = MediaTrackInfo(id = "4", title = "简体中文", language = "und")
        val disabled = MediaTrackInfo(id = "-1", title = "Disable")
        val sidecarEnglish = PlaybackSubtitleSource(uri = "file:///m.en.srt", title = "外挂 · English (m.en.srt)", language = "en")
        val sidecarChinese = PlaybackSubtitleSource(uri = "file:///m.chs.srt", title = "外挂 · 简体中文 (m.chs.srt)", language = "chs")

        // 简体外挂 > 简体内嵌
        assertEquals(
            PreferredSubtitleSelection.External(sidecarChinese),
            SubtitlePreference.choose(listOf(english, simplified), listOf(sidecarEnglish, sidecarChinese))
        )
        // 简体内嵌 > 任意语言外挂
        assertEquals(
            PreferredSubtitleSelection.Embedded(simplified),
            SubtitlePreference.choose(listOf(disabled, english, traditional, simplified), listOf(sidecarEnglish))
        )
        // 只有繁体内嵌时选繁体
        assertEquals(
            PreferredSubtitleSelection.Embedded(traditional),
            SubtitlePreference.choose(listOf(english, traditional), emptyList())
        )
        // 没有中文时：有外挂就加载外挂，否则不替换播放器默认选择
        assertEquals(
            PreferredSubtitleSelection.External(sidecarEnglish),
            SubtitlePreference.choose(listOf(english), listOf(sidecarEnglish))
        )
        assertNull(SubtitlePreference.choose(listOf(disabled, english), emptyList()))
        // 外挂添加后在轨道列表里出现的那条不参与内嵌打分
        val slave = MediaTrackInfo(id = "9", title = "简体中文", language = "und", isExternal = true)
        assertNull(SubtitlePreference.choose(listOf(slave), emptyList()))

        assertEquals("embedded:4", PreferredSubtitleSelection.Embedded(simplified).key)
        assertEquals("external:file:///m.chs.srt", PreferredSubtitleSelection.External(sidecarChinese).key)
    }

    @Test
    fun `formatting covers speed, duration, rate, episodes and track labels`() {
        assertEquals("1x", PlayerFormatting.formatRate(1.0))
        assertEquals("2x", PlayerFormatting.formatRate(2.0))
        assertEquals("1.25x", PlayerFormatting.formatRate(1.25))
        assertEquals("0.50x", PlayerFormatting.formatRate(0.5))
        assertEquals(4.0, PlayerFormatting.clampRate(9.0), 0.0001)
        assertEquals(0.25, PlayerFormatting.clampRate(0.01), 0.0001)
        assertEquals(1.3, PlayerFormatting.clampRate(1.0 + 0.1 + 0.1 + 0.1), 0.0001)

        assertEquals("01:05", PlayerFormatting.formatDuration(65_000L))
        assertEquals("1:02:05", PlayerFormatting.formatDuration(3_725_000L))
        assertEquals("00:01:05", PlayerFormatting.formatLongClock(65_000L))

        assertEquals("3.0 MB/s", PlayerFormatting.formatTransferRate(3.0 * 1024 * 1024, showZero = false))
        assertEquals("512 KB/s", PlayerFormatting.formatTransferRate(512.0 * 1024, showZero = false))
        assertEquals("0.5 KB/s", PlayerFormatting.formatTransferRate(512.0, showZero = false))
        assertEquals("0 KB/s", PlayerFormatting.formatTransferRate(0.0, showZero = true))
        assertEquals("", PlayerFormatting.formatTransferRate(0.0, showZero = false))

        val episode = Episode(id = "e", showId = "s", seasonNumber = 1, episodeNumber = 3, title = "Pilot", path = "/p")
        assertEquals("S01E03 - Pilot", PlayerFormatting.episodeLabel(episode))
        assertEquals("试播集", PlayerFormatting.displayEpisodeTitle(episode, tmdbName = "试播集"))
        assertEquals("Pilot", PlayerFormatting.displayEpisodeTitle(episode, tmdbName = null))
        val noisy = Episode(id = "n", showId = "s", seasonNumber = 1, episodeNumber = 7, title = "Show S01E07 1080p AMZN WEB-DL", path = "/p")
        assertEquals("第7集", PlayerFormatting.displayEpisodeTitle(noisy, tmdbName = ""))
        val untitled = Episode(id = "u", showId = "s", seasonNumber = 1, episodeNumber = 9, title = "  ", path = "/p")
        assertEquals("第9集", PlayerFormatting.displayEpisodeTitle(untitled, tmdbName = null))
        assertEquals("S12E01", PlayerFormatting.episodeLabel(Episode(id = "x", showId = "s", seasonNumber = 12, episodeNumber = 1, path = "/p")))

        assertEquals(
            "DTS-HD MA 5.1 (eng)",
            PlayerFormatting.trackLabel(MediaTrackInfo(id = "1", title = "DTS-HD MA 5.1", language = "eng"), fallbackPrefix = "音轨")
        )
        assertEquals("字幕 3", PlayerFormatting.trackLabel(MediaTrackInfo(id = "3", title = ""), fallbackPrefix = "字幕"))
        assertEquals("关闭", PlayerFormatting.trackLabel(MediaTrackInfo(id = "-1", title = "Disable"), fallbackPrefix = "字幕"))
    }

    @Test
    fun `uri classifier distinguishes network, local and content uris`() {
        assertTrue(PlaybackUriClassifier.isNetworkUri("http://127.0.0.1:5000/stream/1/a.mkv"))
        assertTrue(PlaybackUriClassifier.isNetworkUri("smb://nas/share/a.mkv"))
        assertFalse(PlaybackUriClassifier.isNetworkUri("/Volumes/wd/a.mkv"))
        assertFalse(PlaybackUriClassifier.isNetworkUri("file:///Volumes/wd/a.mkv"))

        assertEquals("/Volumes/wd/电影/a b.mkv", PlaybackUriClassifier.localFilePath("/Volumes/wd/电影/a b.mkv"))
        assertEquals(
            "/Volumes/wd/电影/a b.mkv",
            PlaybackUriClassifier.localFilePath(PlaybackUrlBuilder.fileUri("/Volumes/wd/电影/a b.mkv"))
        )
        assertNull(PlaybackUriClassifier.localFilePath("http://127.0.0.1/a.mkv"))
        assertNull(PlaybackUriClassifier.localFilePath("smb://nas/share/a.mkv"))
        assertNull(PlaybackUriClassifier.localFilePath("content://media/external/video/media/42"))
        assertNull(PlaybackUriClassifier.localFilePath("  "))
    }

    @Test
    fun `transfer rate estimator smooths and decays`() {
        val estimator = TransferRateEstimator()
        estimator.sample(nowMs = 1_000_000L, bufferMs = 0L, positionMs = 0L, isPlaying = false, isBuffering = true, isOpening = true)
        assertEquals(0.0, estimator.bytesPerSecond, 0.01)

        // 0.8s 内缓冲前沿推进 1.6s → 8 Mbps 名义码率的 2 倍速 = 2,000,000 B/s
        estimator.sample(nowMs = 1_000_800L, bufferMs = 1_600L, positionMs = 0L, isPlaying = false, isBuffering = true, isOpening = true)
        assertEquals(2_000_000.0, estimator.bytesPerSecond, 1.0)

        // 平稳播放（缓冲不再增长）按播放时长推进估算 1,000,000 B/s，并与上一值做指数平滑
        estimator.sample(nowMs = 1_001_600L, bufferMs = 1_600L, positionMs = 800L, isPlaying = true, isBuffering = false, isOpening = false)
        assertEquals(2_000_000.0 * 0.55 + 1_000_000.0 * 0.45, estimator.bytesPerSecond, 1.0)

        // 暂停时保留上一次读数
        val held = estimator.bytesPerSecond
        estimator.sample(nowMs = 1_002_400L, bufferMs = 1_600L, positionMs = 800L, isPlaying = false, isBuffering = false, isOpening = false)
        assertEquals(held, estimator.bytesPerSecond, 0.01)

        // 缓冲中卡住超过 1.5s 才归零
        estimator.sample(nowMs = 1_003_000L, bufferMs = 1_600L, positionMs = 800L, isPlaying = false, isBuffering = true, isOpening = false)
        assertEquals(held, estimator.bytesPerSecond, 0.01)
        estimator.sample(nowMs = 1_005_000L, bufferMs = 1_600L, positionMs = 800L, isPlaying = false, isBuffering = true, isOpening = false)
        assertEquals(0.0, estimator.bytesPerSecond, 0.01)
    }

    @Test
    fun `episode panel pages by episode number`() {
        fun ep(season: Int, number: Int) =
            Episode(id = "s${season}e$number", showId = "show", seasonNumber = season, episodeNumber = number, path = "/p")

        val episodes = (24 downTo 1).map { ep(1, it) } + listOf(ep(2, 5), ep(2, 6), ep(2, 12))
        val first = PlayerEpisodePanelLayout(episodes, requestedSeason = 1, requestedPage = 0)
        assertEquals(listOf(1, 2), first.seasonNumbers)
        assertEquals(24, first.seasonEpisodes.size)
        assertEquals(3, first.pageCount)
        assertEquals((1..10).toList(), first.pageEpisodes.map { it.episodeNumber })
        assertEquals(listOf("1-10", "11-20", "21-24"), (0 until 3).map(first::pageLabel))

        val last = PlayerEpisodePanelLayout(episodes, requestedSeason = 1, requestedPage = 9)
        assertEquals(2, last.page)
        assertEquals(listOf(21, 22, 23, 24), last.pageEpisodes.map { it.episodeNumber })

        val second = PlayerEpisodePanelLayout(episodes, requestedSeason = 2, requestedPage = 1)
        assertEquals(2, second.pageCount)
        assertEquals(listOf(12), second.pageEpisodes.map { it.episodeNumber })
        assertEquals(listOf(5, 6), PlayerEpisodePanelLayout(episodes, 2, 0).pageEpisodes.map { it.episodeNumber })

        assertEquals(1, PlayerEpisodePanelLayout(episodes, requestedSeason = 7, requestedPage = 0).panelSeason)
        assertTrue(PlayerEpisodePanelLayout(emptyList(), requestedSeason = 1, requestedPage = 0).seasonNumbers.isEmpty())

        assertEquals(0, PlayerEpisodePanelLayout.pageIndex(1))
        assertEquals(0, PlayerEpisodePanelLayout.pageIndex(10))
        assertEquals(1, PlayerEpisodePanelLayout.pageIndex(11))
        assertEquals(0, PlayerEpisodePanelLayout.pageIndex(0))
    }

    @Test
    fun `smart skip markers and playlist logic`() {
        val segments = listOf(
            ContentSegment(mediaId = "m", kind = "intro", startMs = 10_000, endMs = 70_000, title = "片头"),
            ContentSegment(mediaId = "m", kind = "scene", startMs = 70_000, endMs = 600_000, title = "Opening heist"),
            ContentSegment(mediaId = "m", kind = "scene", startMs = 600_000, endMs = 900_000, title = "正片"),
            ContentSegment(mediaId = "m", kind = "credits", startMs = 2_400_000, endMs = 2_520_000, title = "End Credits")
        )
        val markers = PlayerSmartSkipMarker.markers(segments)
        assertEquals(listOf("intro", "intro", "outro"), markers.map { it.kind })
        assertEquals(listOf("跳过片头", "跳过片头", "跳过片尾"), markers.map { it.label })

        assertNull(PlayerSmartSkipMarker.active(markers, 5_000L))
        assertEquals(70_000, PlayerSmartSkipMarker.active(markers, 10_000L)?.endMs)
        assertNull(PlayerSmartSkipMarker.active(listOf(markers[0]), 68_600L))
        assertNull(PlayerSmartSkipMarker.active(markers, 700_000L))
        assertEquals("跳过片尾", PlayerSmartSkipMarker.active(markers, 2_450_000L)?.label)

        assertTrue(PlayerPlaylistLogic.hasNext(0, 2))
        assertFalse(PlayerPlaylistLogic.hasNext(1, 2))
        assertEquals(PlayerPlaylistLogic.CompletionAction.START_AUTO_NEXT_COUNTDOWN, PlayerPlaylistLogic.onCompleted(0, 2))
        assertEquals(PlayerPlaylistLogic.CompletionAction.SHOW_FINISHED_TOAST, PlayerPlaylistLogic.onCompleted(1, 2))
        assertEquals(4, PlayerPlaylistLogic.tickCountdown(5))
        assertEquals(0, PlayerPlaylistLogic.tickCountdown(1))
    }

    @Test
    fun `episode to open picks most recently watched`() {
        fun ep(number: Int) =
            Episode(id = "e$number", showId = "show", seasonNumber = 1, episodeNumber = number, path = "/p$number")

        val episodes = listOf(ep(1), ep(2), ep(3))
        assertNull(PlayerEpisodeSelection.episodeToOpen(emptyList(), emptyMap()))

        val untouched = PlayerEpisodeSelection.episodeToOpen(episodes, emptyMap())!!
        assertEquals("e1", untouched.episode.id)
        assertNull(untouched.resumeMs)

        val older = PlaybackProgress(mediaId = "e1", positionMs = 600_000, durationMs = 2_400_000, updatedAtEpochMs = 100_000L)
        val newer = PlaybackProgress(mediaId = "e2", positionMs = 300_000, durationMs = 2_400_000, updatedAtEpochMs = 200_000L)
        val resumed = PlayerEpisodeSelection.episodeToOpen(episodes, mapOf("e1" to older, "e2" to newer))!!
        assertEquals("e2", resumed.episode.id)
        assertEquals(300_000, resumed.resumeMs)

        val finished = PlaybackProgress(mediaId = "e3", positionMs = 2_400_000, durationMs = 2_400_000, updatedAtEpochMs = 300_000L, completed = true)
        val replay = PlayerEpisodeSelection.episodeToOpen(episodes, mapOf("e2" to newer, "e3" to finished))!!
        assertEquals("e3", replay.episode.id)
        assertNull(replay.resumeMs)
    }

    @Test
    fun `subtitle file normalizer writes utf8 copy once and cleans up`() {
        val dir = createTempDirectory("filmly_subnorm").toFile()
        try {
            val text = "1\n00:00:01,000 --> 00:00:03,000\n你好，世界\n"
            val source = File(dir, "电影.chs.srt").apply { writeBytes(text.toByteArray(gb18030)) }

            val normalizer = SubtitleFileNormalizer(File(dir, "out"))
            val copy = normalizer.normalizedCopy(source)
            assertNotEquals(source.path, copy.path)
            assertTrue(copy.name.endsWith("电影.chs.srt"))
            assertEquals(text, copy.readText(Charsets.UTF_8))
            assertArrayEquals(text.toByteArray(gb18030), source.readBytes())
            assertEquals(copy, normalizer.normalizedCopy(source))

            val utf8Source = File(dir, "b.srt").apply {
                writeBytes(byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte()) + text.toByteArray(Charsets.UTF_8))
            }
            assertEquals(text, normalizer.normalizedCopy(utf8Source).readText(Charsets.UTF_8))

            normalizer.cleanup()
            assertFalse(copy.exists())
            try {
                normalizer.normalizedCopy(File(dir, "missing.srt"))
                fail("不存在的字幕文件应抛异常")
            } catch (_: Exception) {
            }
        } finally {
            dir.deleteRecursively()
        }
    }
}

class PlayerCompanionServiceTests {
    private suspend fun seededStore(): Pair<IntelligenceDatabase, IntelligenceStore> {
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        val store = IntelligenceStore(db)
        store.replaceTranscriptSegments(
            mediaId = "asset",
            segments = listOf(
                TranscriptSegment(mediaId = "asset", sequence = 1, startMs = 10_000, endMs = 14_000, text = "保罗是厄崔迪家族的继承人", language = "zh"),
                TranscriptSegment(mediaId = "asset", sequence = 2, startMs = 60_000, endMs = 64_000, text = "香料只产于厄拉科斯", language = "zh"),
                TranscriptSegment(mediaId = "asset", sequence = 3, startMs = 118_000, endMs = 122_000, text = "这句话跨过了当前进度", language = "zh"),
                TranscriptSegment(mediaId = "asset", sequence = 4, startMs = 3_000_000, endMs = 3_004_000, text = "结局：保罗成为皇帝", language = "zh")
            )
        )
        return db to store
    }

    @Test
    fun `only uses subtitles that ended before current position`() = runBlocking {
        val (db, store) = seededStore()
        try {
            val service = PlayerCompanionService(store)
            val answer = service.answer(assetId = "asset", question = "保罗是谁？", positionMs = 120_000)
            assertTrue(answer.text.startsWith("根据你已经看到的内容："))
            assertTrue(answer.text.contains("继承人"))
            assertFalse("不能剧透当前进度之后的内容", answer.text.contains("皇帝"))
            assertFalse("还没播完的那一句也不能用", answer.citations.any { it.text.contains("跨过") })
            assertEquals(10_000, answer.citations.first().startMs)

            val fallback = service.answer(assetId = "asset", question = "xyz", positionMs = 120_000)
            assertEquals(listOf(10_000, 60_000), fallback.citations.map { it.startMs })

            val early = service.answer(assetId = "asset", question = "保罗是谁？", positionMs = 5_000)
            assertEquals(PlayerCompanionService.EMPTY_CONTEXT_TEXT, early.text)
            assertTrue(early.citations.isEmpty())

            val unknown = service.answer(assetId = "missing", question = "保罗是谁？", positionMs = 120_000)
            assertTrue(unknown.citations.isEmpty())
        } finally {
            db.driver.close()
        }
    }

    @Test
    fun `model gets only safe context and errors propagate`() = runBlocking {
        val (db, store) = seededStore()
        try {
            val service = PlayerCompanionService(store)
            var capturedPrompt = ""
            val modelAnswer = service.answer(
                assetId = "asset",
                question = "香料从哪里来？",
                positionMs = 120_000,
                responder = { prompt ->
                    capturedPrompt = prompt
                    "  来自厄拉科斯。 "
                }
            )
            assertEquals("来自厄拉科斯。", modelAnswer.text)
            assertTrue(capturedPrompt.contains("用户当前播放到 00:02:00"))
            assertTrue(capturedPrompt.contains("[00:01:00-00:01:04] 香料只产于厄拉科斯"))
            assertTrue(capturedPrompt.contains("用户问题：香料从哪里来？"))
            assertFalse("发给模型的上下文同样不能包含未看内容", capturedPrompt.contains("皇帝"))

            val emptyReply = service.answer("asset", "香料", 120_000) { "   " }
            assertTrue(emptyReply.text.startsWith("根据你已经看到的内容："))

            try {
                service.answer("asset", "香料", 120_000) {
                    throw LlmException(LlmErrorKind.AUTH, "API Key 无效")
                }
                fail("模型错误应当抛出")
            } catch (error: LlmException) {
                assertEquals(LlmErrorKind.AUTH, error.kind)
            }

            val untouched = service.answer("asset", "香料", 1_000) {
                fail("进度前无内容不应调用模型")
                ""
            }
            assertEquals(PlayerCompanionService.EMPTY_CONTEXT_TEXT, untouched.text)
        } finally {
            db.driver.close()
        }
    }

    @Test
    fun `question terms and srt export`() {
        assertEquals(listOf("他是谁", "他", "是", "谁", "who", "is", "paul"), PlayerCompanionService.terms("他是谁？ Who is Paul"))
        assertTrue(PlayerCompanionService.terms(" ？！ ").isEmpty())

        val dir = createTempDirectory("filmly_srt").toFile()
        try {
            val segments = listOf(
                TranscriptSegment(mediaId = "a", sequence = 2, startMs = 3_661_500, endMs = 3_663_000, text = "第二句"),
                TranscriptSegment(mediaId = "a", sequence = 1, startMs = 1_000, endMs = 2_500, text = " 第一句 "),
                TranscriptSegment(mediaId = "a", sequence = 3, startMs = 5_000, endMs = 6_000, text = "   ")
            )
            val file = PlayerTranscriptSubtitleExporter.writeSrt(segments, "smb://nas/共享/a b.mkv", dir)
            assertNotNull(file)
            assertTrue(file!!.name.endsWith(".ai.srt"))
            assertEquals(
                "1\n00:00:01,000 --> 00:00:02,500\n第一句\n\n2\n01:01:01,500 --> 01:01:03,000\n第二句\n\n",
                file.readText(Charsets.UTF_8)
            )
            assertNull(PlayerTranscriptSubtitleExporter.writeSrt(emptyList(), "a", dir))
        } finally {
            dir.deleteRecursively()
        }
    }
}
