package com.openfilmly.core

import com.openfilmly.core.agent.*
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class AgentFilterReviewTests {
    @Test fun onlyMatchesMissingFieldsAndNeverOverwritesAnUpdatedThreshold() = runTest {
        val gateway = object : AgentModelGateway {
            override val providerId = "test"
            override val modelName = "test"
            var count = 0
            override suspend fun complete(request: AgentModelRequest): AgentModelResponse {
                assertTrue(request.tools.isEmpty())
                count++
                return AgentModelResponse("""{"genre":"纪录","mediaType":"movie","minRating":9,"mediaIds":["fake"],"minYear":2019}""")
            }
        }
        val call = AgentModelToolCall("id", "search_library", """{"minRating":7}""")
        val prior = listOf(AgentModelContextMessage(false, "找9分以上的纪录电影"))
        val patch = AgentFilterReview.review(gateway, call, "只把评分改到7分", prior)
        assertEquals(AgentJson.obj("genre" to "纪录", "mediaType" to "movie"), patch)
        assertNull(AgentFilterReview.review(gateway, call, "找7分以上的", emptyList()))
        assertNull(AgentFilterReview.review(gateway, call.copy(name = "play_media"), "纪录电影", prior))
        assertEquals(1, gateway.count)
    }
}
