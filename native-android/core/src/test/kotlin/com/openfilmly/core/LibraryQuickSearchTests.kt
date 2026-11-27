package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.intelligence.LibraryQuickSearchService
import com.openfilmly.core.intelligence.SubtitleIndexingService
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 命令面板本地混合检索（对应 Flutter `SemanticSearchService.search` 的打分与去重规则）。 */
class LibraryQuickSearchTests {

    @Test
    fun `title matches outrank scene hits and scene hits carry timestamps`() = runTest {
        val mainDb = AppDatabase(JdbcSqlDriver(":memory:"))
        val intelDb = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepository = MediaRepository(mainDb)
        val store = IntelligenceStore(intelDb)

        val godfather = Media(
            id = "/nas/教父3.mkv",
            title = "教父3",
            year = "1990",
            type = MediaType.MOVIE,
            path = "/nas/教父3.mkv",
            overview = "迈克尔·柯里昂试图让家族生意合法化。"
        )
        val other = Media(
            id = "/nas/长安.mkv",
            title = "长安三万里",
            year = "2023",
            type = MediaType.MOVIE,
            path = "/nas/长安.mkv",
            overview = "高适回忆与李白的一生往事，也提到了教父般的引路人。"
        )
        mediaRepository.upsertAll(listOf(godfather, other))
        SubtitleIndexingService(store).indexSubtitleText(
            other,
            """
                1
                00:12:03,000 --> 00:12:08,000
                雨夜的长安城里，教父一样的老人递给他一壶酒。

                2
                00:12:10,000 --> 00:12:14,000
                他接过酒，没有说话。
            """.trimIndent()
        )

        val service = LibraryQuickSearchService(mediaRepository, store)
        assertTrue(service.search("   ", mediaMatches = emptyList()).isEmpty())

        val results = service.search("教父", mediaMatches = listOf(godfather, other))
        // 片名前缀命中（9 分）排第一，简介命中（4 分）排在对白 / 场景命中之前或之后都必须低于片名命中。
        assertEquals(godfather.id, results.first().mediaId)
        assertFalse(results.first().isScene)
        assertEquals("媒体库元数据匹配", results.first().reason)

        val scenes = results.filter { it.isScene }
        assertTrue(scenes.isNotEmpty())
        assertTrue(scenes.all { it.mediaId == other.id && it.title == "长安三万里" })
        // 对白逐句命中与所在的场景分段命中各保留一条（片段文本不同，不会互相去重）。
        assertTrue(scenes.any { it.startMs == 723_000 && it.reason == "对白时间轴匹配" })
        assertTrue(scenes.any { it.startMs == 723_000 && it.reason == "场景分段匹配" })

        // 去重：同一作品 + 同一时间点 + 同一片段文本只保留一条。
        val keys = results.map { Triple(it.mediaId, it.startMs, it.snippet) }
        assertEquals(keys.size, keys.toSet().size)
        // 按分数降序。
        assertEquals(results.map { it.score }.sortedDescending(), results.map { it.score })
    }
}
