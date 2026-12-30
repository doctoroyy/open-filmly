package com.openfilmly.core

import com.openfilmly.core.agent.*
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class AgentFilterReviewTests {
    @Test fun bindsOnlyTheCurrentStepToUserEvidence() {
        val goal = "不要恐怖片，先看冒险片，再试历史片"
        val call = AgentModelToolCall("id", "search_library", """{"minRating":7.1,"limit":4}""")
        assertEquals(AgentJson.obj("genre" to "冒险", "limit" to 4),
            AgentFilterReview.fromPlan("查冒险片", goal, null, call))
        assertEquals(AgentJson.obj("genre" to "历史", "limit" to 4),
            AgentFilterReview.fromPlan("查历史片", goal, null, call))
        assertNull(AgentFilterReview.fromPlan("查恐怖片", goal, null, call))
        assertNull(AgentFilterReview.fromPlan("排除冒险片", goal, null, call))
        assertNull(AgentFilterReview.fromPlan("查动作片", goal, null, call))
        assertEquals(7.1, AgentFilterReview.fromPlan("查冒险片", goal, "不低于7.1分", call)?.get("minRating").agentDouble)
    }
    @Test fun onlyMatchesMissingFieldsAndNeverOverwritesAnUpdatedThreshold() = runTest {
        val replies = ArrayDeque(listOf(
            """{"genre":"纪录","mediaType":"movie","minRating":9,"mediaIds":["fake"],"minYear":2019}""",
            "```\n{\"genre\":\"纪录\",\"mediaType\":\"movie\",\"minRating\":9}\n```",
        ))
        val gateway = object : AgentModelGateway {
            override val providerId = "test"
            override val modelName = "test"
            var count = 0
            override suspend fun complete(request: AgentModelRequest): AgentModelResponse {
                assertTrue(request.tools.isEmpty())
                count++
                return AgentModelResponse(replies.removeFirst())
            }
        }
        val call = AgentModelToolCall("id", "search_library", """{"minRating":7}""")
        val prior = listOf(AgentModelContextMessage(false, "找9分以上的纪录电影"))
        val patch = AgentFilterReview.review(gateway, call, "只把评分改到7分", prior)
        assertEquals(AgentJson.obj("genre" to "纪录", "mediaType" to "movie"), patch)
        assertNull(AgentFilterReview.review(gateway, call, "找7分以上的", emptyList()))
        assertNull(AgentFilterReview.review(gateway, call.copy(name = "play_media"), "纪录电影", prior))
        assertEquals(1, gateway.count)
        val missing = call.copy(argumentsJson = """{"mediaType":"movie"}""")
        val updated = AgentFilterReview.review(gateway, missing, "换成7分以上", prior)
        assertEquals(7.0, updated?.get("minRating").agentDouble)
        assertEquals("纪录", updated?.get("genre").agentString)
    }
}
