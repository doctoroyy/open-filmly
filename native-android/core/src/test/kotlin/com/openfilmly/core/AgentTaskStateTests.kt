package com.openfilmly.core

import com.openfilmly.core.agent.*
import com.openfilmly.core.database.*
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class AgentTaskStateTests {
    @Test
    fun rejectsFabricatedIdsAndUsesReplannedVerifiedSubset() = runTest {
        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val memory = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        try {
            val store = IntelligenceStore(memory)
            val repo = MediaRepository(db)
            val progress = PlaybackProgressRepository(db)
            val plans = AgentPlanService(mediaRepository = repo, progressRepository = progress,
                runs = AgentPlanRunRepository(memory), intelligenceStore = store, intelligenceDatabase = memory)
            val toolbox = AgentToolbox(db, progress, store, plans)
            repo.upsertAll(listOf("one", "two", "hidden").map {
                Media(it, it, type = MediaType.MOVIE, path = "/$it", genres = listOf(if (it == "hidden") "剧情" else "喜剧"))
            })
            val calls = listOf(
                "update_task_plan" to """{"steps":["检索","核实"],"current":1,"reason":"检查候选"}""",
                "search_library" to """{"genre":"悬疑"}""",
                "update_task_plan" to """{"steps":["按用户备选条件重新查库","核实"],"current":1,"reason":"首选无结果"}""",
                "search_library" to """{"genre":"喜剧"}""",
                "propose_smart_collection" to """{"collectionName":"x","mediaIds":["hidden"]}""",
                "present_selection" to """{"mediaIds":["one","one"]}""",
                "present_selection" to """{"mediaIds":["two"]}""",
                "propose_smart_collection" to """{"collectionName":"x","mediaIds":["two"]}""",
            )
            val model = object : AgentModelGateway {
                override val providerId = "test"
                override val modelName = "test"
                var n = 0
                override suspend fun complete(request: AgentModelRequest): AgentModelResponse {
                    if (n == 2) assertTrue(request.messages.last().text.contains("\"empty\":true"))
                    if (n == 5 || n == 6) assertTrue(request.messages.last().text.contains("verification_failed"))
                    if (n == calls.size) return AgentModelResponse("请审核")
                    val (name,args) = calls[n++]
                    return AgentModelResponse("", listOf(AgentModelToolCall("test$n", name, args)))
                }
            }
            val done = AgentTurnLoop(toolbox, model).runTurn("先找悬疑，不行就找喜剧，挑一个建片单")
                .toList().last() as AgentEvent.TurnComplete
            assertEquals(listOf("two"), done.resultItems.map { it.mediaId })
            assertEquals(listOf("two"), done.plan?.preview?.map { it.mediaId })
            assertEquals(2, done.toolTraces.count { !it.succeeded })
            assertEquals(1, plans.runs.list().size)
            assertTrue(plans.collections.fetchAll().isEmpty())
            val next = AgentTaskState(emptyList())
            assertFalse(next.invoke(toolbox, "present_selection", AgentJson.obj("mediaIds" to listOf("two"))).success)
        } finally {
            db.driver.close()
            memory.driver.close()
        }
    }
}
