package com.openfilmly.core

import com.openfilmly.core.agent.AgentContextPolicy
import com.openfilmly.core.agent.AgentJson
import com.openfilmly.core.agent.agentInt
import com.openfilmly.core.agent.agentObject
import com.openfilmly.core.agent.agentObjectList
import com.openfilmly.core.agent.agentString
import com.openfilmly.core.database.AgentConversationStore
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentModelHistoryTests {
    private val cards = listOf(
        AgentResultItem(title = "沙丘", mediaId = "m-1984", subtitle = "1984 · ★ 6.5 · PRIVATE"),
        AgentResultItem(title = "沙丘", mediaId = "m-2021", subtitle = "2021 · ★ 8.1",
            metadata = mapOf("posterPath" to "/PRIVATE", "url" to "smb://PRIVATE")),
        AgentResultItem(title = "C:\\PRIVATE", mediaId = "/PRIVATE", subtitle = "PRIVATE"),
    )

    @Test
    fun reopenedSessionKeepsDisplayedOrderAndLastSuccessfulFiltersOnly() = runTest {
        val database = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            val store = AgentConversationStore(database)
            store.create("a", "test")
            store.appendMessage("a", "u", AgentConversationRole.USER, "/find 科幻")
            store.appendMessage("a", "r", AgentConversationRole.ASSISTANT, "共找到 3 部\nhttps://PRIVATE",
                toolTraces = listOf(
                    AgentToolTrace(toolName = "search_library",
                        argumentsJson = """{"genre":"科幻","minYear":1980,"sourceKind":"smb://PRIVATE","mediaIds":["PRIVATE"]}""",
                        outputSummary = "PRIVATE"),
                    AgentToolTrace(toolName = "recommend_media", argumentsJson = """{"genre":"PRIVATE"}""", succeeded = false),
                ), resultItems = cards)
            val reopened = AgentConversationStore(database).listMessages("a")
            val other = reopened.last().copy(conversationId = "b", content = "PRIVATE")
            val history = AgentContextPolicy.modelHistory(reopened + other, "a")
            assertEquals(listOf(false, true), history.map { it.isModel })
            assertEquals("/find 科幻", history.first().content)
            val text = history.last().content
            assertFalse(text.contains("PRIVATE"))
            val context = AgentJson.decodeObject(text.substringAfterLast('\n'))
            val rows = context["items"].agentObjectList
            assertEquals(listOf(1, 2, 3), rows.map { it["position"].agentInt })
            assertEquals(listOf("m-1984", "m-2021", null), rows.map { it["mediaId"].agentString })
            assertEquals("沙丘", rows[1]["title"].agentString)
            assertEquals("2021", rows[1]["year"].agentString)
            assertEquals("8.1", rows[1]["rating"].agentString)
            assertEquals(AgentJson.obj("genre" to "科幻", "minYear" to 1980), context["filters"].agentObject)
            assertTrue(AgentContextPolicy.modelHistory(reopened, "b").isEmpty())
        } finally {
            database.driver.close()
        }
    }

    @Test
    fun olderCardsAreNotReusedAfterEmptyReplyOrInterruption() {
        val first = AgentConversationMessage(conversationId = "a", role = AgentConversationRole.ASSISTANT,
            content = "找到两部", items = cards)
        val barriers = listOf(
            first.copy(id = "empty", items = emptyList()),
            first.copy(id = "cancel", status = AgentConversationMessageStatus.CANCELLED),
            first.copy(id = "error", status = AgentConversationMessageStatus.ERROR),
            first.copy(id = "user", role = AgentConversationRole.USER),
        )
        for (last in barriers) {
            val history = AgentContextPolicy.modelHistory(listOf(first, last), "a")
            assertFalse(history.any { "m-1984" in it.content })
        }
    }

    @Test
    fun cardOnlyReplyIsBoundedAndKeepsFullCount() {
        val history = List(20) {
            AgentConversationMessage(conversationId = "a", role = AgentConversationRole.ASSISTANT,
                content = if (it == 19) "" else "字".repeat(20_000),
                items = List(30) { AgentResultItem(title = "片".repeat(1000), mediaId = "m-$it") })
        }
        val projected = AgentContextPolicy.modelHistory(history, "a")
        assertEquals(12, projected.size)
        assertTrue(projected.dropLast(1).all { it.content.length <= 1024 })
        val payload = AgentJson.decodeObject(AgentContextPolicy.compactHistory(projected).last().content.substringAfterLast('\n'))
        assertEquals(30, payload["total"].agentInt)
        assertEquals(12, payload["items"].agentObjectList.size)
        assertEquals(80, payload["items"].agentObjectList.first()["title"].agentString?.length)
    }
}
