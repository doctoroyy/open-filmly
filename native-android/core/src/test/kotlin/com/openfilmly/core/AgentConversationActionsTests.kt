package com.openfilmly.core

import com.openfilmly.core.agent.AgentResultSelection
import com.openfilmly.core.agent.AgentSlashCommandType
import com.openfilmly.core.agent.AgentSlashCommands
import com.openfilmly.core.agent.AgentTurnLoop
import com.openfilmly.core.agent.agentFollowUps
import com.openfilmly.core.agent.agentStarterSuggestions
import com.openfilmly.core.agent.previousAgentResults
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentConversationActionsTests {
    private val reply = AgentConversationMessage(
        conversationId = "test",
        role = AgentConversationRole.ASSISTANT,
        content = "找到 2 部",
        items = listOf(AgentResultItem(title = "沙丘", mediaId = "a"), AgentResultItem(title = "沙丘", mediaId = "b")),
    )

    @Test
    fun onlyImmediatelyPrecedingCompletedReplyCanSupplyCards() {
        assertEquals(reply.items, listOf(reply).previousAgentResults())
        val barriers = listOf(
            reply.copy(items = emptyList()),
            reply.copy(role = AgentConversationRole.USER),
            reply.copy(role = AgentConversationRole.SYSTEM),
            reply.copy(status = AgentConversationMessageStatus.ERROR),
            reply.copy(status = AgentConversationMessageStatus.CANCELLED),
            reply.copy(status = AgentConversationMessageStatus.STREAMING),
        )
        for (barrier in barriers) {
            assertTrue(listOf(reply, barrier).previousAgentResults().isEmpty())
        }
    }

    @Test
    fun followUpsReferenceOrdinalsAndRespectLibraryFavoriteState() {
        val choices = reply.agentFollowUps(hasPlan = false, hasModel = false) { it == "a" }
        assertEquals(listOf("播放第一部", "取消收藏第一部", "播放第二部"), choices)
        assertEquals(listOf(0, 0, 1), choices.map { AgentResultSelection.parse(it)?.ordinalIndex })
        assertTrue(reply.agentFollowUps(hasPlan = true, hasModel = false) { false }.isEmpty())
        val interrupted = reply.copy(status = AgentConversationMessageStatus.CANCELLED)
        assertTrue(interrupted.agentFollowUps(hasPlan = false, hasModel = false) { false }.isEmpty())
    }

    @Test
    fun starterPromptsRouteLocallyAndRenameDoesNotFilterByLabel() {
        val starters = agentStarterSuggestions(null)
        assertEquals(listOf("library_overview", "recommend_media", "list_sources"),
            starters.take(3).map { AgentTurnLoop.routeLocalIntent(it.prompt)?.toolName })
        val rename = requireNotNull(AgentSlashCommands.parse(starters.last().prompt))
        assertEquals(AgentSlashCommandType.RENAME, rename.type)
        assertEquals("", rename.argument)
        val resume = agentStarterSuggestions("你的名字")[1]
        assertEquals("play_media", AgentTurnLoop.routeLocalIntent(resume.prompt)?.toolName)
    }
}
