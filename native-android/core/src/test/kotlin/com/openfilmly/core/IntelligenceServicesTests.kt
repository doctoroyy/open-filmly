package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.intelligence.AskFilmlyService
import com.openfilmly.core.intelligence.PlaybackMemoryService
import com.openfilmly.core.intelligence.SmartCollectionGenerator
import com.openfilmly.core.intelligence.SpoilerFreeCompanionService
import com.openfilmly.core.intelligence.SubtitleIndexingService
import com.openfilmly.core.intelligence.TechnicalAuditService
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.WatchEventKind
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class IntelligenceServicesTests {

    @Test
    fun `subtitle indexing, ask filmly, and strict spoiler-free boundary work end to end`() = runTest {
        val mainDb = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(mainDb)
        val intelDb = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        val store = IntelligenceStore(intelDb)

        val movie = Media(
            id = "m-inception",
            title = "盗梦空间",
            year = "2010",
            type = MediaType.MOVIE,
            path = "/movies/Inception.2010.2160p.HDR.x265.Atmos.mkv",
            rating = "9.4",
            overview = "柯布率领盗梦小队潜入意识深处执行植入任务。",
            genres = listOf("科幻", "悬疑"),
            isFavorite = true
        )
        mediaRepo.upsert(movie)

        val subtitleSrt = """
            1
            00:01:00,000 --> 00:01:05,000
            欢迎进入梦境建筑第一层，这里下雨了。

            2
            00:45:00,000 --> 00:45:06,000
            重大反转揭晓：陀螺其实不是柯布的图腾，婚戒才是真正图腾！
        """.trimIndent()

        val indexer = SubtitleIndexingService(store)
        val indexedCount = indexer.indexSubtitleText(movie, subtitleSrt, extensionHint = "srt")
        assertEquals(2, indexedCount)

        // 验证 Ask Filmly 能用自然语言命中第一层梦境线索并带时间戳引用
        val askService = AskFilmlyService(mediaRepo, store)
        val askRes = askService.ask("梦境建筑 下雨")
        assertFalse(askRes.citations.isEmpty())
        assertEquals("盗梦空间", askRes.citations.first().title)
        assertEquals(60_000, askRes.citations.first().timestampMs)

        // 验证无剧透伴看在 05:00 时绝不泄露 45:00 的未来结局台词
        val companion = SpoilerFreeCompanionService(store)
        val safeReply = companion.askAtPosition(
            media = movie,
            currentPositionMs = 300_000,
            durationMs = 8_880_000,
            question = "陀螺到底有什么秘密？"
        )
        assertTrue(safeReply.spoilerSafe)
        assertTrue(safeReply.filteredSegmentCount > 0)
        assertFalse(safeReply.citations.joinToString("\n") { it.excerpt }.contains("婚戒才是真正图腾"))
        assertFalse(safeReply.answer.contains("婚戒才是真正图腾"))
        assertTrue(safeReply.answer.contains("05:00"))

        // 验证技术画像体检、观影记忆与智能片单生成
        val auditService = TechnicalAuditService(mediaRepo, store)
        auditService.inferAndSaveTechnicalProfile(movie, fileSizeBytes = 18_000_000_000L)
        val auditReport = auditService.auditLibrary()
        assertEquals(1, auditReport.uhd4kCount)
        assertEquals(1, auditReport.hdrCount)

        val collections = SmartCollectionGenerator(mediaRepo, store).generateAndSave()
        assertTrue(collections.any { it.id == "sc-4k-hdr" })
        assertTrue(collections.any { it.id == "sc-favorites" })

        val memory = PlaybackMemoryService(store)
        memory.recordEvent(movie.id, WatchEventKind.COMPLETED, positionMs = 8_000_000, durationMs = 8_000_000)
        assertTrue(memory.summarizeRecentMemory().contains("完播 1 次"))
        memory.clearAllMemory()
        assertEquals("暂无个人观影记忆记录。", memory.summarizeRecentMemory())

        mainDb.driver.close()
        intelDb.driver.close()
    }
}
