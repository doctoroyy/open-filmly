package com.openfilmly.core

import com.openfilmly.core.agent.AgentEvent
import com.openfilmly.core.agent.AgentMemoryEntry
import com.openfilmly.core.agent.AgentMemoryStore
import com.openfilmly.core.agent.agentString
import com.openfilmly.core.agent.AgentPlanService
import com.openfilmly.core.agent.AgentPreferenceIntent
import com.openfilmly.core.agent.AgentToolbox
import com.openfilmly.core.agent.AgentTurnLoop
import com.openfilmly.core.database.AgentPlanRunRepository
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentPreferenceTests {
    @Test
    fun preferencesAffectNextSessionUntilUpdatedOrForgotten() = runTest {
        val app = AppDatabase(JdbcSqlDriver(":memory:"))
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            val intel = IntelligenceStore(db)
            val repo = MediaRepository(app)
            val progress = PlaybackProgressRepository(app)
            val plans = AgentPlanService(
                mediaRepository = repo, progressRepository = progress, runs = AgentPlanRunRepository(db),
                intelligenceStore = intel, intelligenceDatabase = db,
            )
            repo.upsertAll(listOf(
                Media("sf", "远星", type = MediaType.MOVIE, path = "/sf", rating = "7", genres = listOf("科幻")),
                Media("fun", "喜事", type = MediaType.MOVIE, path = "/fun", rating = "8", genres = listOf("喜剧")),
                Media("dark", "暗夜", type = MediaType.MOVIE, path = "/dark", rating = "9", genres = listOf("恐怖")),
            ))
            // 每条指令都重建工具和会话，确保状态来自数据库。
            suspend fun ask(prompt: String): AgentEvent.TurnComplete {
                val loop = AgentTurnLoop(AgentToolbox(app, progress, intel, plans), isEntitled = false)
                return loop.runTurn(prompt).toList().last() as AgentEvent.TurnComplete
            }
            assertEquals("dark", ask("/recommend").resultItems.first().mediaId)
            ask("记住我喜欢科幻片")
            ask("以后别推荐恐怖片")
            val search = AgentToolbox(app, progress, intel, plans)
            suspend fun ranked(sort: String) = search.invoke("search_library",
                com.openfilmly.core.agent.AgentJson.obj("sortBy" to sort, "limit" to 1))
                .resultItems.single().mediaId
            assertEquals("sf", ranked("relevance"))
            assertEquals("dark", ranked("rating"))
            val memory = ask("查看我的偏好").finalText
            assertTrue("喜欢科幻" in memory && "恐怖" in memory)
            val picks = ask("/recommend").resultItems
            assertEquals(listOf("sf", "fun"), picks.map { it.mediaId })
            assertTrue("已保存偏好" in picks.first().subtitle)
            assertEquals("dark", ask("推荐一部恐怖片").resultItems.single().mediaId)
            assertFalse(ask("/recommend").resultItems.any { it.mediaId == "dark" })
            ask("把我的偏好改成喜剧")
            assertEquals("fun", ask("/recommend").resultItems.first().mediaId)
            assertFalse("喜欢科幻" in ask("查看偏好").finalText)
            ask("忘记恐怖片偏好")
            assertTrue(ask("/recommend").resultItems.any { it.mediaId == "dark" })
            ask("忘记我的偏好")
            assertEquals("dark", ask("/recommend").resultItems.first().mediaId)
            assertTrue("还没有" in ask("查看偏好").finalText)
        } finally {
            app.driver.close()
            db.driver.close()
        }
    }

    @Test
    fun temporaryRequestsAndQuestionsDoNotWritePreferences() {
        for (prompt in listOf("今晚不要恐怖片", "推荐喜剧", "你记住了吗？", "忘记我的偏好吗？", "不要记住我喜欢喜剧",
            "更新电影为《沙丘》", "把字幕改为英文", "把这部电影字幕改成中文")) {
            assertNull(prompt, AgentPreferenceIntent.route(prompt))
        }
    }

    @Test
    fun negationOnlyAffectsTheMatchingClause() {
        fun genres(prompt: String): AgentPreferenceIntent.Genres {
            val args = requireNotNull(AgentPreferenceIntent.route(prompt)).arguments
            val entry = AgentMemoryEntry(requireNotNull(args["key"].agentString), requireNotNull(args["content"].agentString))
            return AgentPreferenceIntent.genres(listOf(entry), requested = "")
        }
        assertEquals(setOf("恐怖"), genres("记住我不要恐怖片").excluded)
        assertEquals(setOf("科幻"), genres("记住我不爱看科幻").excluded)
        assertEquals(setOf("恐怖"), genres("以后别再推荐恐怖片").excluded)
        val mixed = genres("记住我喜欢科幻但不喜欢恐怖片")
        assertEquals(setOf("恐怖"), mixed.excluded)
        assertEquals(setOf("科幻"), mixed.liked)
        assertTrue(genres("记住字幕偏好：科幻").liked.isEmpty())
    }

    @Test
    fun promptOmitsLocationsWithoutDeletingLocalPreferences() = runTest {
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            val store = AgentMemoryStore(db)
            store.upsert("片源", "smb://PRIVATE/电影")
            store.upsert("C:\\PRIVATE", "原声")
            store.upsert("我的设备", "电视", "password=PRIVATE")
            assertNull(store.renderPromptBlock())
            store.upsert("观影偏好", "喜欢科幻")
            val fragment = requireNotNull(store.renderPromptBlock())
            assertTrue("喜欢科幻" in fragment)
            assertFalse("PRIVATE" in fragment)
            assertEquals(4, store.listAll().size)
        } finally {
            db.driver.close()
        }
    }

    @Test
    fun anonymousFactsSurviveReopenReverseAndForgetIndependently() = runTest {
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            suspend fun remember(text: String) {
                val args = requireNotNull(AgentPreferenceIntent.route(text)).arguments
                AgentMemoryStore(db).savePreference(
                    requireNotNull(args["key"].agentString), requireNotNull(args["content"].agentString),
                    "preference", args["mode"].agentString.orEmpty(),
                )
            }
            val store = AgentMemoryStore(db)
            remember("记住我偏爱历史片")
            remember("记住我喜欢纪录片")
            remember("记住我偏爱历史片")
            remember("记住字幕：双语")
            assertEquals(3, store.listAll().size)
            remember("以后别推荐历史片")
            assertFalse(store.listAll().any { "偏爱历史" in it.content })
            remember("记住我喜欢历史片")
            assertFalse(store.listAll().any { it.key == "排除历史" })
            assertTrue(store.forgetPreference("排除历史"))
            assertTrue(store.listAll().any { "纪录" in it.content })
            remember("记住我喜欢冒险")
            remember("把观影偏好改为音乐")
            assertEquals(setOf("音乐", "双语"), store.listAll().map { it.content }.toSet())
            remember("记住我喜欢动画片")
            assertTrue(store.forgetPreference("观影偏好"))
            assertEquals("字幕", store.listAll().single().key)
        } finally {
            db.driver.close()
        }
    }

    @Test
    fun retrievalRanksOlderRelevantFactsAndFiltersBeforeLimiting() = runTest {
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            val store = AgentMemoryStore(db)
            store.upsert("周末", "胶片修复版")
            repeat(18) { store.upsert("设置$it", "其他") }
            store.upsert("胶片修复", "smb://PRIVATE/胶片修复版")
            val block = requireNotNull(store.renderPromptBlock(limit = 1, query = "找胶片修复的电影"))
            assertTrue("胶片修复版" in block)
            assertFalse("PRIVATE" in block)
            assertFalse("其他" in block)
        } finally {
            db.driver.close()
        }
    }
}
