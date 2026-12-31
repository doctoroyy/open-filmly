package com.openfilmly.core

import com.openfilmly.core.agent.AgentJson
import com.openfilmly.core.agent.AgentPlanService
import com.openfilmly.core.agent.AgentToolbox
import com.openfilmly.core.agent.agentObjectList
import com.openfilmly.core.database.AgentConversationStore
import com.openfilmly.core.database.AgentPlanRunRepository
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentConversationRecallTests {
    private suspend fun withHistory(test: suspend (AgentConversationStore, AgentToolbox) -> Unit) {
        val app = AppDatabase(JdbcSqlDriver(":memory:"))
        val db = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            val library = MediaRepository(app)
            val progress = PlaybackProgressRepository(app)
            val intel = IntelligenceStore(db)
            val plans = AgentPlanService(
                mediaRepository = library, progressRepository = progress, runs = AgentPlanRunRepository(db),
                intelligenceStore = intel, intelligenceDatabase = db,
            )
            library.upsertAll(listOf(
                Media("old", "Interstellar", "2014", MediaType.MOVIE, path = "/private/a", genres = listOf("科幻")),
                Media("new", "飞驰人生", "2019", MediaType.MOVIE, path = "/private/b", genres = listOf("喜剧")),
                Media("other", "另一个故事", "2025", MediaType.TV, path = "/private/c"),
                Media("unsafe", "smb://private/film", "2024", MediaType.TV, path = "/private/d"),
                Media("smb://private/id", "隐私片名", "2024", MediaType.TV, path = "/private/e"),
            ))
            val history = AgentConversationStore(db)
            history.create("first", "private topic")
            history.create("second", "private alias")
            test(history, AgentToolbox(app, progress, intel, plans))
        } finally {
            app.driver.close()
            db.driver.close()
        }
    }

    private fun card(id: String) = AgentResultItem(
        title = "private old title", subtitle = "private old subtitle", mediaId = id,
        metadata = mapOf("posterPath" to "smb://private", "episodeId" to "private"),
    )

    @Test
    fun fetchByIdsBindsParametersAcrossBatchesAndPreservesInputOrder() = runTest {
        withHistory { _, tools ->
            val ids = listOf("new", "other") + List(220) { "missing-$it" } + listOf("old", "new", "' OR 1=1 --")
            assertEquals(listOf("new", "other", "old"), tools.mediaRepository.findByIds(ids).map { it.id })
            assertTrue(tools.mediaRepository.findByIds(emptyList()).isEmpty())
        }
    }

    @Test
    fun onlyCurrentLibraryMetadataCanMatchAndResultsAreOrderedAndDeduplicated() = runTest {
        withHistory { history, tools ->
            history.appendMessage("first", "m1", AgentConversationRole.ASSISTANT, "private chat",
                resultItems = listOf(card("old")), createdAtEpochMs = 10)
            history.appendMessage("second", "m2", AgentConversationRole.ASSISTANT, "private chat",
                resultItems = listOf(card("new"), card("old"), card("stale"), card("unsafe"), card("smb://private/id")),
                createdAtEpochMs = 20)
            val name = "recall_conversations"
            assertTrue(tools.modelToolDeclarations.any { it.name == name })
            assertFalse(requireNotNull(AgentToolbox.find(name)).isWriteProposal)
            val recent = tools.invoke(name, AgentJson.emptyObject)
            assertTrue(recent.success)
            assertEquals(listOf("new", "old"), recent.resultItems.map { it.mediaId })
            assertEquals(listOf("飞驰人生", "Interstellar"), recent.resultItems.map { it.title })
            assertTrue(recent.resultItems.all { it.metadata.isEmpty() })
            assertTrue(recent.output["items"].agentObjectList.all { it.keys == setOf("id", "title", "year") })
            assertFalse("private" in recent.toString())
            assertEquals("new", tools.invoke(name, AgentJson.obj("limit" to 1)).resultItems.single().mediaId)
            for (term in listOf("科幻", "INTERstellar", "2014", "电影 2014", "2014年的科幻电影", "2016年之前的科幻片")) {
                val hit = tools.invoke(name, AgentJson.obj("query" to term))
                assertEquals("old", hit.resultItems.single().mediaId)
            }
            assertTrue(tools.invoke(name, AgentJson.obj("query" to "private")).resultItems.isEmpty())
            val invalid = tools.invoke(name, AgentJson.obj("query" to "smb://private"))
            assertFalse(invalid.success)
            assertFalse("private" in invalid.toString())
        }
    }

    @Test
    fun doesNotRestoreDeletedTruncatedCancelledOrPreferenceTurns() = runTest {
        withHistory { history, tools ->
            val name = "recall_conversations"
            history.appendMessage("first", "original", AgentConversationRole.ASSISTANT, "secret", resultItems = listOf(card("old")))
            history.appendMessage("second", "copy", AgentConversationRole.ASSISTANT, "secret",
                toolTraces = listOf(AgentToolTrace(toolName = name)), resultItems = listOf(card("old")))
            history.appendMessage("second", "memory", AgentConversationRole.ASSISTANT, "secret",
                toolTraces = listOf(AgentToolTrace(toolName = "remember_preference")), resultItems = listOf(card("other")))
            history.appendMessage("second", "cancelled", AgentConversationRole.ASSISTANT, "secret",
                status = AgentConversationMessageStatus.CANCELLED, resultItems = listOf(card("other")))
            history.appendMessage("second", "user", AgentConversationRole.USER, "secret", resultItems = listOf(card("other")))
            history.appendMessage("second", "last", AgentConversationRole.ASSISTANT, "secret", resultItems = listOf(card("new")))
            history.truncateFrom("second", "last")
            assertEquals("old", tools.invoke(name, AgentJson.emptyObject).resultItems.single().mediaId)
            history.deleteById("first")
            val result = tools.invoke(name, AgentJson.emptyObject)
            assertTrue(result.success)
            assertTrue(result.resultItems.isEmpty())
            assertFalse("secret" in result.toString())
        }
    }
}
