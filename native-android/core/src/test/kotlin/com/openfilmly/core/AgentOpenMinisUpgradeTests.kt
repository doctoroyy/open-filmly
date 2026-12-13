package com.openfilmly.core

import com.openfilmly.core.agent.AgentContextPolicy
import com.openfilmly.core.agent.AgentErrorKind
import com.openfilmly.core.agent.AgentEvent
import com.openfilmly.core.agent.AgentJson
import com.openfilmly.core.agent.AgentLoopSeverity
import com.openfilmly.core.agent.AgentModelContextMessage
import com.openfilmly.core.agent.AgentModelException
import com.openfilmly.core.agent.AgentModelGateway
import com.openfilmly.core.agent.AgentModelRequest
import com.openfilmly.core.agent.AgentModelResponse
import com.openfilmly.core.agent.AgentModelStreamEvent
import com.openfilmly.core.agent.AgentModelToolCall
import com.openfilmly.core.agent.AgentPlanService
import com.openfilmly.core.agent.AgentResultItemAction
import com.openfilmly.core.agent.AgentResultSelection
import com.openfilmly.core.agent.AgentResultSelectionAction
import com.openfilmly.core.agent.AgentSystemPromptBuilder
import com.openfilmly.core.agent.AgentToolLoopDetector
import com.openfilmly.core.agent.AgentToolPreflight
import com.openfilmly.core.agent.AgentToolbox
import com.openfilmly.core.agent.AgentTurnLoop
import com.openfilmly.core.agent.agentBool
import com.openfilmly.core.agent.agentInt
import com.openfilmly.core.agent.agentResultItem
import com.openfilmly.core.agent.agentString
import com.openfilmly.core.database.AgentConversationStore
import com.openfilmly.core.database.AgentPlanRunRepository
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.llm.AnthropicLlmClient
import com.openfilmly.core.llm.GeminiLlmClient
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmRole
import com.openfilmly.core.llm.LlmStreamEvent
import com.openfilmly.core.llm.OpenAiCompatibleLlmClient
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * OpenMinis 风格 Filmly Agent 架构升级全量单元测试（与 Swift `AgentOpenMinisUpgradeTests.swift` 1:1 对齐）。
 */
class AgentOpenMinisUpgradeTests {

    private class Fixture(
        val appDb: AppDatabase,
        val intelDb: IntelligenceDatabase,
        val intel: IntelligenceStore,
        val mediaRepo: MediaRepository,
        val progressRepo: PlaybackProgressRepository,
        val runs: AgentPlanRunRepository,
        val toolbox: AgentToolbox,
    ) {
        suspend fun close() {
            appDb.driver.close()
            intelDb.driver.close()
        }
    }

    private suspend fun makeFixture(): Fixture {
        val appDb = AppDatabase(JdbcSqlDriver(":memory:"))
        val intelDb = IntelligenceDatabase(JdbcSqlDriver(":memory:"))
        val intel = IntelligenceStore(intelDb)
        val mediaRepo = MediaRepository(appDb)
        val progressRepo = PlaybackProgressRepository(appDb)
        val runs = AgentPlanRunRepository(intelDb)
        val planService = AgentPlanService(
            mediaRepository = mediaRepo,
            progressRepository = progressRepo,
            runs = runs,
            intelligenceStore = intel,
            intelligenceDatabase = intelDb,
        )
        val toolbox = AgentToolbox(
            appDatabase = appDb,
            progressRepository = progressRepo,
            intelligenceStore = intel,
            planService = planService,
        )
        return Fixture(appDb, intelDb, intel, mediaRepo, progressRepo, runs, toolbox)
    }

    private class FakeSseHttpTransport(
        private val sseBody: String,
    ) : HttpTransport {
        override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(
            statusCode = 200,
            headers = mapOf("Content-Type" to "text/event-stream"),
            body = sseBody.toByteArray(Charsets.UTF_8),
        )
    }

    @Test
    fun preflightRepairsTruncatedJsonAndCoercesScalars() {
        val repaired = AgentToolPreflight.repair(
            toolName = "search_library",
            rawArgumentsJson = """{"query":"星际穿越","limit":"8","unwatchedOnly":"true","minRating":"8.5""",
        )
        assertTrue(repaired.repairedJson)
        assertEquals("星际穿越", repaired.arguments["query"].agentString)
        assertEquals(8, repaired.arguments["limit"].agentInt)
        assertEquals(true, repaired.arguments["unwatchedOnly"].agentBool)
        assertEquals(8.5, repaired.arguments["minRating"]?.toString()?.toDoubleOrNull() ?: 0.0, 1e-6)
        assertNull(AgentToolPreflight.validate("search_library", repaired.arguments))
    }

    @Test
    fun preflightFixesFuzzyRequiredKeyAndValidatesEnums() {
        val repaired = AgentToolPreflight.repair(
            toolName = "search_dialogue",
            rawArgumentsJson = """{"qurey":"不要温和地走进那个良夜"}""",
        )
        assertEquals("不要温和地走进那个良夜", repaired.arguments["query"].agentString)
        assertTrue(repaired.repairedFields.any { it.contains("qurey->query") })
        assertNull(AgentToolPreflight.validate("search_dialogue", repaired.arguments))

        val badEnum = AgentToolPreflight.validate(
            toolName = "library_overview",
            arguments = AgentJson.obj("scope" to "invalid_scope"),
        )
        assertNotNull(badEnum)

        val unknownTool = AgentToolPreflight.validate(
            toolName = "delete_all_files",
            arguments = AgentJson.emptyObject,
        )
        assertNotNull(unknownTool)
    }

    @Test
    fun loopDetectorWarnsBlocksNoProgressAndDetectsPingPong() {
        val detector = AgentToolLoopDetector()
        val args = AgentJson.obj("query" to "不存在的片名")

        repeat(3) {
            detector.record("search_library", args, "未找到相关影片", isUnknown = false)
        }
        assertEquals(AgentLoopSeverity.WARNING, detector.check("search_library", args).level)

        repeat(2) {
            detector.record("search_library", args, "未找到相关影片", isUnknown = false)
        }
        assertEquals(AgentLoopSeverity.CRITICAL, detector.check("search_library", args).level)

        // 乒乓死循环 A -> B -> A -> B -> A
        val pingPong = AgentToolLoopDetector()
        val aArgs = AgentJson.obj("scope" to "stats")
        val bArgs = AgentJson.obj("scope" to "health")
        pingPong.record("library_overview", aArgs, "stats", isUnknown = false)
        pingPong.record("library_overview", bArgs, "health", isUnknown = false)
        pingPong.record("library_overview", aArgs, "stats", isUnknown = false)
        pingPong.record("library_overview", bArgs, "health", isUnknown = false)
        assertEquals(AgentLoopSeverity.CRITICAL, pingPong.check("library_overview", aArgs).level)

        // 未知工具连续调用熔断
        val unknownDetector = AgentToolLoopDetector()
        repeat(3) {
            unknownDetector.record("phantom_tool", AgentJson.emptyObject, "unknown", isUnknown = true)
        }
        assertEquals(AgentLoopSeverity.CRITICAL, unknownDetector.check("phantom_tool", AgentJson.emptyObject).level)
    }

    @Test
    fun contextPolicyEncodesTruncatedToolResultAndCompactsHistory() {
        val hugeText = "A".repeat(9_000)
        val payload = AgentJson.obj(
            "success" to true,
            "summary" to "共找到 50 部影片",
            "blob" to hugeText,
        )
        val encoded = AgentContextPolicy.encodeToolResult(payload, maxChars = 1_200)
        val parsed = AgentJson.decodeObject(encoded)
        assertEquals(true, parsed["success"].agentBool)
        assertEquals("共找到 50 部影片", parsed["summary"].agentString)
        assertEquals(true, parsed["truncated"].agentBool)

        val longHistory = (1..20).map { i ->
            AgentModelContextMessage(isModel = i % 2 == 0, content = "第 $i 条消息：" + "电影推荐".repeat(60))
        }
        val compacted = AgentContextPolicy.compactHistory(longHistory, tokenBudget = 900, maxMessages = 16)
        assertTrue(compacted.isNotEmpty())
        assertTrue(compacted.size < longHistory.size)
        assertEquals(longHistory.last().content, compacted.last().content)
    }

    @Test
    fun memoryStorePersistsAndInjectsIntoSystemPrompt() = runTest {
        val fx = makeFixture()
        try {
            val saveRes = fx.toolbox.invoke(
                "remember_preference",
                AgentJson.obj(
                    "action" to "save",
                    "key" to "preferred_director",
                    "content" to "偏爱诺兰与维伦纽瓦的硬核科幻",
                    "category" to "preference",
                ),
            )
            assertTrue(saveRes.success)

            val prompt = AgentSystemPromptBuilder.build(fx.toolbox)
            assertTrue(prompt.contains("用户长期观影偏好记忆"))
            assertTrue(prompt.contains("诺兰"))

            val listRes = fx.toolbox.invoke("remember_preference", AgentJson.obj("action" to "list"))
            assertTrue(listRes.success)
            assertEquals(1, listRes.output["count"].agentInt)

            val delRes = fx.toolbox.invoke(
                "remember_preference",
                AgentJson.obj("action" to "delete", "key" to "preferred_director"),
            )
            assertTrue(delRes.success)
            assertNull(fx.toolbox.memoryStore.get("preferred_director"))
        } finally {
            fx.close()
        }
    }

    @Test
    fun resultSelectionParsesOrdinalCommandsAndRoutesOnPreviousCards() = runTest {
        assertEquals(
            AgentResultSelection(AgentResultSelectionAction.PLAY, 0),
            AgentResultSelection.parse("播放第1部"),
        )
        assertEquals(
            AgentResultSelection(AgentResultSelectionAction.PLAY, 1),
            AgentResultSelection.parse("放第二部"),
        )
        assertEquals(
            AgentResultSelection(AgentResultSelectionAction.FAVORITE, 2),
            AgentResultSelection.parse("收藏第3个"),
        )
        assertEquals(
            AgentResultSelection(AgentResultSelectionAction.UNFAVORITE, 0),
            AgentResultSelection.parse("取消收藏第一部"),
        )
        assertNull(AgentResultSelection.parse("帮我推荐几部像第一部那样好看的科幻电影"))

        val fx = makeFixture()
        try {
            val movie = Media(
                id = "m-interstellar",
                title = "星际穿越",
                year = "2014",
                type = MediaType.MOVIE,
                path = "/movies/Interstellar.mkv",
            )
            fx.mediaRepo.upsert(movie)

            val cards = listOf(
                agentResultItem(
                    action = AgentResultItemAction.OPEN_MEDIA,
                    mediaId = movie.id,
                    title = movie.title,
                    subtitle = "2014",
                    category = "电影",
                )
            )
            val loop = AgentTurnLoop(toolbox = fx.toolbox, model = null)

            // 越界序号安全拦截
            val outOfBoundsEvents = loop.runTurn("播放第3部", previousResults = cards).toList()
            val outOfBoundsComplete = outOfBoundsEvents.filterIsInstance<AgentEvent.TurnComplete>().single()
            assertTrue(outOfBoundsComplete.finalText.contains("只有 1 项"))

            // 合法序号直接路由 play_media
            val playEvents = loop.runTurn("播放第1部", previousResults = cards).toList()
            val toolStart = playEvents.filterIsInstance<AgentEvent.ToolCallStart>().single()
            assertEquals("play_media", toolStart.toolName)
            val complete = playEvents.filterIsInstance<AgentEvent.TurnComplete>().single()
            assertTrue(complete.resultItems.any { it.mediaId == movie.id })
        } finally {
            fx.close()
        }
    }

    @Test
    fun conversationStoreTruncateFromRemovesTargetAndSubsequentMessages() = runTest {
        val fx = makeFixture()
        try {
            val store = AgentConversationStore(fx.intelDb)
            store.create(id = "conv-1", title = "测试会话")
            store.appendMessage("conv-1", "m1", AgentConversationRole.USER, "你好")
            store.appendMessage("conv-1", "m2", AgentConversationRole.ASSISTANT, "你好！请问想看什么？")
            store.appendMessage("conv-1", "m3", AgentConversationRole.USER, "推荐科幻片")
            store.appendMessage("conv-1", "m4", AgentConversationRole.ASSISTANT, "推荐《星际穿越》")

            store.truncateFrom("conv-1", "m3")
            val remaining = store.listMessages("conv-1")
            assertEquals(listOf("m1", "m2"), remaining.map { it.id })
        } finally {
            fx.close()
        }
    }

    @Test
    fun streamingClientsEmitReasoningDeltaWithoutPollutingText() = runTest {
        // 1. OpenAI-compatible reasoning_content
        val openAiSse = """
            data: {"choices":[{"delta":{"reasoning_content":"先检索片库"},"finish_reason":null}]}

            data: {"choices":[{"delta":{"content":"找到 1 部影片。"},"finish_reason":"stop"}]}

            data: [DONE]

        """.trimIndent()
        val openAiClient = OpenAiCompatibleLlmClient(
            providerId = "deepseek",
            apiKey = "sk-test",
            baseUrl = "https://api.deepseek.com/v1",
            model = "deepseek-reasoner",
            http = FakeSseHttpTransport(openAiSse),
        )
        val openAiEvents = openAiClient.streamEvents(
            LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "找片")))
        ).toList()
        assertEquals(
            "先检索片库",
            openAiEvents.filterIsInstance<LlmStreamEvent.ReasoningDelta>().joinToString("") { it.delta },
        )
        assertEquals(
            "找到 1 部影片。",
            openAiEvents.filterIsInstance<LlmStreamEvent.Done>().single().response.text,
        )

        // 2. Anthropic thinking_delta
        val anthropicSse = """
            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"分析用户偏好"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"推荐《降临》。"}}

            event: message_stop
            data: {"type":"message_stop"}

        """.trimIndent()
        val anthropicClient = AnthropicLlmClient(
            apiKey = "sk-ant-test",
            model = "claude-3-7-sonnet",
            http = FakeSseHttpTransport(anthropicSse),
        )
        val anthropicEvents = anthropicClient.streamEvents(
            LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "推荐")))
        ).toList()
        assertEquals(
            "分析用户偏好",
            anthropicEvents.filterIsInstance<LlmStreamEvent.ReasoningDelta>().joinToString("") { it.delta },
        )
        assertEquals(
            "推荐《降临》。",
            anthropicEvents.filterIsInstance<LlmStreamEvent.Done>().single().response.text,
        )

        // 3. Gemini thought: true part
        val geminiSse = """
            data: {"candidates":[{"content":{"parts":[{"thought":true,"text":"检查评分分布"},{"text":"为你挑出《沙丘》。"}]},"finishReason":"STOP"}]}

        """.trimIndent()
        val geminiClient = GeminiLlmClient(
            apiKey = "AIzaTestKey",
            model = "gemini-2.5-flash",
            http = FakeSseHttpTransport(geminiSse),
        )
        val geminiEvents = geminiClient.streamEvents(
            LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "挑片")))
        ).toList()
        assertEquals(
            "检查评分分布",
            geminiEvents.filterIsInstance<LlmStreamEvent.ReasoningDelta>().joinToString("") { it.delta },
        )
        assertEquals(
            "为你挑出《沙丘》。",
            geminiEvents.filterIsInstance<LlmStreamEvent.Done>().single().response.text,
        )
    }

    @Test
    fun turnLoopRunsConcurrentReadOnlyToolsInOrderAndRetriesTransientErrors() = runTest {
        val fx = makeFixture()
        try {
            var attempts = 0
            val gateway = object : AgentModelGateway {
                override val providerId: String = "mock"
                override val modelName: String = "mock-reasoner"

                override suspend fun complete(request: AgentModelRequest): AgentModelResponse =
                    AgentModelResponse("fallback")

                override fun streamEvents(request: AgentModelRequest): Flow<AgentModelStreamEvent> = flow {
                    attempts += 1
                    if (attempts == 1) {
                        throw AgentModelException(AgentErrorKind.SERVER, "上游服务临时过载")
                    }
                    if (attempts == 2) {
                        emit(AgentModelStreamEvent.ReasoningDelta("并行拉取统计与合集"))
                        val c1 = AgentModelToolCall("c1", "library_overview", """{"scope":"stats"}""")
                        val c2 = AgentModelToolCall("c2", "list_collections", """{}""")
                        emit(AgentModelStreamEvent.ToolCall(c1))
                        emit(AgentModelStreamEvent.ToolCall(c2))
                        emit(AgentModelStreamEvent.Done(AgentModelResponse("", listOf(c1, c2))))
                    } else {
                        emit(AgentModelStreamEvent.TextDelta("已完成并发体检汇总。"))
                        emit(AgentModelStreamEvent.Done(AgentModelResponse("已完成并发体检汇总。")))
                    }
                }
            }

            val loop = AgentTurnLoop(
                toolbox = fx.toolbox,
                model = gateway,
                retryDelaysMs = listOf(0L),
            )
            val events = loop.runTurn("看看片库概况和合集").toList()

            assertEquals(3, attempts)
            assertEquals(
                "并行拉取统计与合集",
                events.filterIsInstance<AgentEvent.ReasoningDelta>().joinToString("") { it.delta },
            )
            val results = events.filterIsInstance<AgentEvent.ToolCallResult>()
            assertEquals(listOf("library_overview", "list_collections"), results.map { it.toolName })
            val complete = events.filterIsInstance<AgentEvent.TurnComplete>().single()
            assertEquals("已完成并发体检汇总。", complete.finalText)
            assertFalse(complete.finalText.contains("并行拉取统计与合集"))
        } finally {
            fx.close()
        }
    }

    @Test
    fun turnLoopSynthesizesFinalReplyWhenStepBudgetExhausted() = runTest {
        val fx = makeFixture()
        try {
            var callCount = 0
            val gateway = object : AgentModelGateway {
                override val providerId: String = "mock"
                override val modelName: String = "mock-step-limit"

                override suspend fun complete(request: AgentModelRequest): AgentModelResponse =
                    AgentModelResponse("unused")

                override fun streamEvents(request: AgentModelRequest): Flow<AgentModelStreamEvent> = flow {
                    callCount += 1
                    if (request.tools.isNotEmpty()) {
                        val call = AgentModelToolCall("c-$callCount", "library_overview", """{"scope":"stats"}""")
                        emit(AgentModelStreamEvent.ToolCall(call))
                        emit(AgentModelStreamEvent.Done(AgentModelResponse("", listOf(call))))
                    } else {
                        emit(AgentModelStreamEvent.TextDelta("步数达上限，已汇总当前片库结果。"))
                        emit(AgentModelStreamEvent.Done(AgentModelResponse("步数达上限，已汇总当前片库结果。")))
                    }
                }
            }

            val loop = AgentTurnLoop(
                toolbox = fx.toolbox,
                model = gateway,
                maxSteps = 2,
                retryDelaysMs = emptyList(),
            )
            val events = loop.runTurn("深度分析片库").toList()
            assertEquals(3, callCount) // 2 轮工具调用 + 1 轮无工具收尾汇总
            val complete = events.filterIsInstance<AgentEvent.TurnComplete>().single()
            assertEquals("步数达上限，已汇总当前片库结果。", complete.finalText)
        } finally {
            fx.close()
        }
    }
}
