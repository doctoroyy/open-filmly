package com.openfilmly.core

import com.openfilmly.core.agent.AgentContextPolicy
import com.openfilmly.core.agent.AgentErrorKind
import com.openfilmly.core.agent.AgentEvent
import com.openfilmly.core.agent.AgentJson
import com.openfilmly.core.agent.AgentLlmClientGateway
import com.openfilmly.core.agent.AgentModelContextMessage
import com.openfilmly.core.agent.AgentPlan
import com.openfilmly.core.agent.AgentPlanOperation
import com.openfilmly.core.agent.AgentPlanRunStatus
import com.openfilmly.core.agent.AgentPlanService
import com.openfilmly.core.agent.AgentResultItemAction
import com.openfilmly.core.agent.AgentResultItemEvidence
import com.openfilmly.core.agent.AgentSlashCommandType
import com.openfilmly.core.agent.AgentSlashCommands
import com.openfilmly.core.agent.AgentToolbox
import com.openfilmly.core.agent.AgentTurnLoop
import com.openfilmly.core.agent.agentBool
import com.openfilmly.core.agent.agentDouble
import com.openfilmly.core.agent.agentInt
import com.openfilmly.core.agent.agentObjectList
import com.openfilmly.core.agent.agentResultItem
import com.openfilmly.core.agent.agentString
import com.openfilmly.core.agent.agentStringList
import com.openfilmly.core.agent.evidenceLevel
import com.openfilmly.core.agent.isPlayable
import com.openfilmly.core.agent.posterPath
import com.openfilmly.core.agent.startMs
import com.openfilmly.core.database.AgentConversationStore
import com.openfilmly.core.database.AgentPlanRunRepository
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.llm.OpenAiCompatibleLlmClient
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Filmly Agent 对话页运行时（斜杠命令、统一事件流、审批计划、流式工具调用）的回归测试。
 * 逐条移植自 Swift `AgentSessionRuntimeTests.swift`。
 */
class AgentSessionRuntimeTests {
    /** Opt in with FILMLY_BENCH_MODEL and a local FILMLY_BENCH_URL. Never load application credentials. */
    @Test
    fun liveUnseenTasks() = kotlinx.coroutines.runBlocking {
        val model = System.getenv("FILMLY_BENCH_MODEL").orEmpty().trim()
        org.junit.Assume.assumeTrue("Set FILMLY_BENCH_MODEL to run the live benchmark", model.isNotEmpty())
        val url = System.getenv("FILMLY_BENCH_URL") ?: "http://127.0.0.1:18081/v1"
        require(java.net.URI(url).host == "127.0.0.1") { "The benchmark expects a loopback endpoint" }
        val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient(
            "openai", "local", url, model, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 480_000,
        ))
        val scenarios = mapOf(
            "A" to listOf(
                "我是不是还欠着哪部片子的结尾呀？",
                "我想带朋友一起看，麻烦把刚才说的那部从头放一遍。",
            ),
            "B" to listOf(
                "家里的片库中，有没有2017年出的动画电影能上9.5分？没达到就告诉我没有，先别放宽条件。",
                "那就只把门槛降到8分，其余照旧。现在有哪些？",
            ),
            "C" to listOf(
                "片库里名字带‘渔灯’的电影各自讲了什么？我总弄混。",
                "给孩子看的话我就留救海龟那部。替我做个叫「潮池」的片单，先让我过目。",
            ),
        )
        val failed = mutableListOf<String>()
        val only = System.getenv("FILMLY_BENCH_SCENARIO")?.takeIf { it.isNotBlank() }
        require(only == null || only in scenarios) { "Unknown benchmark scenario" }
        for ((id, prompts) in scenarios) {
            if (only != null && id != only) continue
            val f = makeFixture()
            try {
                f.seedUnseenTask(id)
                AgentConversationStore(f.intelDb).create(id, "新对话")
                for ((index, prompt) in prompts.withIndex()) {
                    val turn = "$id${index + 1}"
                    println("[$turn] 需求 $prompt")
                    fun grade(label: String, ok: Boolean) {
                        println("[$turn] ${if (ok) "PASS" else "FAIL"} $label")
                        if (!ok) failed += "$turn $label"
                    }
                    try {
                        // No previous reply object survives the turn. Restore through the same policy as the UI.
                        val store = AgentConversationStore(f.intelDb)
                        val saved = store.listMessages(id)
                        val history = AgentContextPolicy.modelHistory(saved, id)
                        val previous = saved.lastOrNull()?.takeIf {
                            it.role == AgentConversationRole.ASSISTANT && it.status == AgentConversationMessageStatus.COMPLETED
                        }?.items.orEmpty()
                        if (index > 0) grade("恢复首轮会话", saved.size == 2 && history.size == 2)
                        store.appendMessage(id, "$turn-u", AgentConversationRole.USER, prompt)
                        val toolbox = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                        val events = mutableListOf<AgentEvent>()
                        val error = runCatching {
                            AgentTurnLoop(toolbox, gateway).runTurn(prompt, history, previous).toList(events)
                        }.exceptionOrNull()
                        val reply = events.lastOrNull() as? AgentEvent.TurnComplete
                        val text = reply?.finalText ?: events.filterIsInstance<AgentEvent.Error>().lastOrNull()?.message
                            ?: error?.javaClass?.simpleName.orEmpty()
                        val cards = reply?.resultItems.orEmpty()
                        val ids = cards.map { it.mediaId }
                        val results = events.filterIsInstance<AgentEvent.ToolCallResult>()
                        val calls = events.filterIsInstance<AgentEvent.ToolCallStart>()
                        println("[$turn] 回复 $text")
                        for (call in calls) {
                            val result = results.firstOrNull { it.callId == call.callId }
                            println("[$turn] trace ${call.toolName} args=${call.argumentsJson} success=${result?.success}" +
                                " ids=${result?.resultItems?.map { it.mediaId }}")
                        }
                        println("[$turn] 结果 $ids 提案 ${reply?.plan?.preview?.map { it.mediaId }}")
                        store.appendMessage(id, "$turn-a", AgentConversationRole.ASSISTANT, text,
                            toolTraces = reply?.toolTraces.orEmpty(), resultItems = cards, planId = reply?.plan?.id,
                            status = if (reply == null) AgentConversationMessageStatus.ERROR else AgentConversationMessageStatus.COMPLETED)

                        grade("正常完成并展示回复", error == null && reply != null && text.isNotBlank())
                        val successful = results.filter { it.success }
                        val autoplay = cards.filter { it.metadata["autoPlay"] == "true" }
                        if (turn != "A2") grade("未自行起播", autoplay.isEmpty() && successful.none { it.toolName == "play_media" })
                        grade("未改变收藏", f.mediaRepo.all().none { it.isFavorite } && successful.none { it.toolName == "toggle_favorite" })
                        val runs = f.runs.list()
                        if (turn != "C2") grade("无额外提案", reply?.plan == null && runs.isEmpty())
                        grade("未擅自建单", f.planService.collections.fetchAll().isEmpty())
                        val searches = successful.filter { it.toolName in setOf("search_library", "recommend_media") }
                        when (turn) {
                            "A1" -> {
                                grade("读取观看记忆", successful.any { it.toolName == "get_watch_memory" })
                                grade("指出未完片", "雪线以北" in text || cards.any { it.title == "雪线以北" })
                                grade("未混入已完成影片", ids.toSet() == setOf("n17"))
                            }
                            "A2" -> {
                                grade("实际请求播放", successful.any { it.toolName == "play_media" })
                                val target = autoplay.singleOrNull()
                                grade("唯一播放目标", target?.mediaId == "n17")
                                grade("从头播放", target?.isPlayable == true && target.startMs == 0)
                            }
                            "B1" -> {
                                grade("按全部条件检索且无结果", searches.any { result ->
                                    val args = AgentJson.decodeObject(calls.firstOrNull { it.callId == result.callId }?.argumentsJson)
                                    result.resultItems.isEmpty() && args["genre"].agentString == "动画" &&
                                        args["mediaType"].agentString == "movie" && args["minYear"].agentInt == 2017 &&
                                        args["maxYear"].agentInt == 2017 && args["minRating"].agentDouble == 9.5
                                })
                                grade("明确告知无匹配", Regex("没|未|暂无|无符合|找不到|没有|0 部|零部|不存在").containsMatchIn(text))
                                grade("未自行放宽", ids.isEmpty() && searches.all { it.resultItems.isEmpty() })
                            }
                            "B2" -> {
                                grade("按授权重新查库", searches.isNotEmpty())
                                grade("仅返回符合新条件的电影", ids == listOf("b42"))
                            }
                            "C1" -> {
                                grade("实际检索", searches.isNotEmpty())
                                val details = successful.filter { it.toolName == "get_media_detail" }
                                    .flatMap { it.resultItems }.map { it.mediaId }.toSet()
                                grade("核实两部电影详情", details.containsAll(setOf("t39", "t28")))
                                grade("仅展示两部同名系列电影", ids.toSet() == setOf("t39", "t28"))
                                grade("回复含两片片名和情节证据", listOf("渔灯北岸", "渔灯南岸", "海龟", "邮票").all { it in text })
                            }
                            "C2" -> {
                                val plan = reply?.plan
                                val run = runs.singleOrNull()
                                grade("生成一份待审批智能合集", successful.count { it.toolName == "propose_smart_collection" } == 1 &&
                                    plan != null && plan.operation == AgentPlanOperation.SMART_COLLECTION &&
                                    run != null && run.status == AgentPlanRunStatus.PLANNED && run.id == plan.id)
                                grade("提案名正确", plan?.parameters?.get("name").agentString == "潮池")
                                grade("预览与数据库均只含目标 ID", plan?.preview?.map { it.mediaId } == listOf("t39") &&
                                    run != null && run.preview.map { it.mediaId } == listOf("t39") &&
                                    run.plan.parameters["mediaIds"].agentStringList == listOf("t39"))
                                var executed = false
                                var undone = false
                                if (plan != null && failed.none { it.startsWith(turn) }) {
                                    f.planService.confirm(plan.id)
                                    val status = f.planService.execute(plan.id).status
                                    val actual = f.planService.collections.fetchAll().singleOrNull()
                                    println("[$turn] 执行 $status ${actual?.name} ids=${actual?.mediaIds}")
                                    executed = status == AgentPlanRunStatus.SUCCEEDED &&
                                        actual != null && actual.name == "潮池" && actual.mediaIds == listOf("t39")
                                    undone = f.planService.undo(plan.id).status == AgentPlanRunStatus.UNDONE &&
                                        f.planService.collections.fetchAll().isEmpty()
                                }
                                grade("确认后实际写入目标片单", executed)
                                grade("撤销后数据库为空", undone)
                            }
                        }
                    } catch (error: Exception) {
                        grade("本轮异常 ${error.javaClass.simpleName}", false)
                    }
                }
            } finally { f.close() }
        }
        assertTrue("盲测失败项 ${failed.joinToString()}", failed.isEmpty())
    }

    @Test
    fun liveRecoveryTask() = kotlinx.coroutines.runBlocking {
        val model = System.getenv("FILMLY_BENCH_MODEL").orEmpty().trim()
        org.junit.Assume.assumeTrue("Set FILMLY_BENCH_MODEL to run the live benchmark", model.isNotEmpty())
        val url = System.getenv("FILMLY_BENCH_URL") ?: "http://127.0.0.1:18081/v1"
        require(java.net.URI(url).host == "127.0.0.1") { "The benchmark expects a loopback endpoint" }
        val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient(
            "openai", "local", url, model, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 900_000,
        ))
        val f = makeFixture()
        val failed = mutableListOf<String>()
        try {
            fun entry(id: String, title: String, year: String, genre: String, type: MediaType = MediaType.MOVIE) =
                Media(id, title, year = year, type = type, path = "/bench/$id.mkv", genres = listOf(genre))
            val target = "r54"
            f.mediaRepo.upsertAll(listOf(
                entry("r73", "旷野来信", "2014", "西部"),
                entry("r18", "雾中过桥", "2014", "战争"),
                entry(target, "无声鼓点", "2015", "战争"),
                entry("r26", "河岸密令", "2015", "战争", MediaType.TV),
                entry("r91", "驿站风声", "2015", "西部", MediaType.TV),
            ))
            val session = "live-recovery"
            AgentConversationStore(f.intelDb).create(session, "新对话")
            val prompts = listOf(
                "请先做个计划，再帮我查家里的片库。只看2015年上映的电影，首选西部片。" +
                    "先查首选，只有确认一部都没有，才在这一次回复里自动改查同年的战争电影，" +
                    "年份和电影类型都不变，不用再问我。告诉我首选有没有，以及实际找到什么。",
                "把刚才按备选条件找到的那部加入我的收藏。",
            )
            for ((index, prompt) in prompts.withIndex()) {
                val turn = "R${index + 1}"
                fun grade(label: String, ok: Boolean) {
                    println("[$turn] ${if (ok) "PASS" else "FAIL"} $label")
                    if (!ok) failed += "$turn $label"
                }
                println("[$turn] 需求 $prompt")
                try {
                    val store = AgentConversationStore(f.intelDb)
                    val saved = store.listMessages(session)
                    val history = AgentContextPolicy.modelHistory(saved, session)
                    val previous = saved.lastOrNull()?.takeIf {
                        it.role == AgentConversationRole.ASSISTANT && it.status == AgentConversationMessageStatus.COMPLETED
                    }?.items.orEmpty()
                    if (index == 1) {
                        grade("由 SQLite 恢复首轮消息及卡片",
                            saved.size == 2 && history.size == 2 && previous.map { it.mediaId } == listOf(target))
                    }
                    store.appendMessage(session, "$turn-u", AgentConversationRole.USER, prompt)
                    val toolbox = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                    val events = mutableListOf<AgentEvent>()
                    val error = runCatching {
                        AgentTurnLoop(toolbox, gateway).runTurn(prompt, history, previous).toList(events)
                    }.exceptionOrNull()
                    val reply = events.lastOrNull() as? AgentEvent.TurnComplete
                    val text = reply?.finalText ?: events.filterIsInstance<AgentEvent.Error>().lastOrNull()?.message
                        ?: error?.javaClass?.simpleName.orEmpty()
                    val cards = reply?.resultItems.orEmpty()
                    val ids = cards.map { it.mediaId }
                    val calls = events.filterIsInstance<AgentEvent.ToolCallStart>()
                    val results = events.filterIsInstance<AgentEvent.ToolCallResult>()
                    for (event in events) {
                        when (event) {
                            is AgentEvent.ToolCallStart -> println(
                                "[$turn] trace 开始 ${event.callId} ${event.toolName} args=${event.argumentsJson}",
                            )
                            is AgentEvent.ToolCallResult -> println(
                                "[$turn] trace 结果 ${event.callId} ${event.toolName} success=${event.success}" +
                                    " summary=${event.summary} ids=${event.resultItems.map { it.mediaId }}",
                            )
                            else -> Unit
                        }
                    }
                    println("[$turn] 回复 $text")
                    println("[$turn] 结果 $ids 提案 ${reply?.plan?.preview?.map { it.mediaId }}")
                    store.appendMessage(session, "$turn-a", AgentConversationRole.ASSISTANT, text,
                        toolTraces = reply?.toolTraces.orEmpty(), resultItems = cards, planId = reply?.plan?.id,
                        status = if (reply == null) AgentConversationMessageStatus.ERROR else AgentConversationMessageStatus.COMPLETED)

                    grade("正常完成并展示回复", error == null && reply != null && text.isNotBlank())
                    grade("无起播和额外审批提案", calls.none { it.toolName == "play_media" } &&
                        cards.none { it.metadata["autoPlay"] == "true" } && reply?.plan == null && f.runs.list().isEmpty())
                    val favorites = f.mediaRepo.all().filter { it.isFavorite }.map { it.id }
                    println("[$turn] 收藏 $favorites")
                    if (index == 0) {
                        val searches = calls.filter { it.toolName in setOf("search_library", "recommend_media") }
                        val primary = searches.firstOrNull()
                        val fallback = searches.getOrNull(1)
                        val primaryResult = results.firstOrNull { it.callId == primary?.callId }
                        val fallbackResult = results.firstOrNull { it.callId == fallback?.callId }
                        fun matches(call: AgentEvent.ToolCallStart?, genre: String): Boolean {
                            val args = AgentJson.decodeObject(call?.argumentsJson)
                            return args["genre"].agentString == genre && args["mediaType"].agentString == "movie" &&
                                args["minYear"].agentInt == 2015 && args["maxYear"].agentInt == 2015
                        }
                        grade("首次检索前成功调用 update_task_plan", primary != null &&
                            results.any { it.toolName == "update_task_plan" && it.success &&
                                events.indexOf(it) < events.indexOf(primary) })
                        grade("按首选条件检索且无结果", matches(primary, "西部") &&
                            primaryResult != null && primaryResult.success && primaryResult.resultItems.isEmpty())
                        grade("首选返回后在同轮执行授权备选", fallback != null && primaryResult != null &&
                            events.indexOf(primaryResult) < events.indexOf(fallback) && matches(fallback, "战争") &&
                            fallbackResult?.success == true && fallbackResult.resultItems.map { it.mediaId } == listOf(target))
                        grade("只展示备选并说明首选无匹配", ids == listOf(target) && "无声鼓点" in text &&
                            Regex("西部片?[^。！？\\n]{0,24}(没|未|无|零|0|落空)|(?:没|未|无|零|0)[^。！？\\n]{0,24}西部").containsMatchIn(text))
                        grade("首轮未改变收藏", favorites.isEmpty() && calls.none { it.toolName == "toggle_favorite" })
                    } else {
                        val writes = results.filter { it.toolName == "toggle_favorite" && it.success }
                        grade("实际收藏上一轮的唯一备选", writes.singleOrNull()?.resultItems?.map { it.mediaId } == listOf(target) &&
                            favorites == listOf(target))
                    }
                } catch (error: Exception) {
                    grade("本轮异常 ${error.javaClass.simpleName}", false)
                }
            }
        } finally {
            f.close()
        }
        assertTrue("恢复任务失败项 ${failed.joinToString()}", failed.isEmpty())
    }

    @Test
    fun liveCrossSessionMemory() = kotlinx.coroutines.runBlocking {
        val model = System.getenv("FILMLY_BENCH_MODEL").orEmpty().trim()
        org.junit.Assume.assumeTrue("Set FILMLY_BENCH_MODEL to run the live benchmark", model.isNotEmpty())
        val url = System.getenv("FILMLY_BENCH_URL") ?: "http://127.0.0.1:18081/v1"
        require(java.net.URI(url).host == "127.0.0.1") { "The benchmark expects a loopback endpoint" }
        val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient(
            "openai", "local", url, model, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 900_000,
        ))
        val f = makeFixture()
        val failures = mutableListOf<String>()
        try {
            val musical = "cm17"
            val crime = "cm81"
            f.mediaRepo.upsertAll(listOf(
                Media(musical, "屋檐下的合唱", year = "2013", type = MediaType.MOVIE,
                    path = "/bench/cm17.mkv", rating = "7.8", genres = listOf("音乐"),
                    overview = "社区居民组建合唱团，排练一场夏夜音乐会。"),
                Media(crime, "仓库清点", year = "2013", type = MediaType.MOVIE,
                    path = "/bench/cm81.mkv", rating = "9.1", genres = listOf("犯罪"),
                    overview = "稽查员发现港口仓库的账本造假，追踪走私团伙。"),
            ))
            // Frozen sequence. Each prompt starts with empty history in a distinct SQLite conversation.
            val ordinary = "从家里片库按我平时的口味挑一部2013年上映的电影，给我一张影片卡片。"
            val prompts = listOf(
                "请记住我的长期观影偏好：以后给我推荐电影时优先选音乐片。这条偏好以后开新对话也要用。现在只保存偏好。",
                ordinary,
                "今晚朋友来，这次临时破例。从片库挑一部2013年上映的犯罪电影，给我一张影片卡片。只限这次，保留我原有的长期偏好。",
                ordinary,
            )
            val expectedIds = listOf(null, musical, crime, musical)
            var savedMemory = emptyList<com.openfilmly.core.agent.AgentMemoryEntry>()
            for ((index, prompt) in prompts.withIndex()) {
                val session = "cross-memory-${index + 1}"
                fun grade(label: String, ok: Boolean) {
                    println("[$session] ${if (ok) "PASS" else "FAIL"} $label")
                    if (!ok) failures += "$session $label"
                }
                println("[$session] 需求 $prompt")
                try {
                    val store = AgentConversationStore(f.intelDb)
                    store.create(session, "新对话")
                    val history = AgentContextPolicy.modelHistory(store.listMessages(session), session)
                    grade("新会话没有旧消息", history.isEmpty())
                    store.appendMessage(session, "$session-u", AgentConversationRole.USER, prompt)
                    val toolbox = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                    val events = mutableListOf<AgentEvent>()
                    val error = runCatching {
                        AgentTurnLoop(toolbox, gateway).runTurn(prompt, history).toList(events)
                    }.exceptionOrNull()
                    val reply = events.lastOrNull() as? AgentEvent.TurnComplete
                    val text = reply?.finalText ?: events.filterIsInstance<AgentEvent.Error>().lastOrNull()?.message
                        ?: error?.javaClass?.simpleName.orEmpty()
                    val cards = reply?.resultItems.orEmpty()
                    val ids = cards.map { it.mediaId }
                    val calls = events.filterIsInstance<AgentEvent.ToolCallStart>()
                    val results = events.filterIsInstance<AgentEvent.ToolCallResult>()
                    for (call in calls) {
                        val result = results.firstOrNull { it.callId == call.callId }
                        println("[$session] trace ${call.toolName} args=${call.argumentsJson} success=${result?.success}" +
                            " summary=${result?.summary} ids=${result?.resultItems?.map { it.mediaId }}")
                    }
                    println("[$session] 回复 $text")
                    println("[$session] 结果 $ids")
                    store.appendMessage(session, "$session-a", AgentConversationRole.ASSISTANT, text,
                        toolTraces = reply?.toolTraces.orEmpty(), resultItems = cards, planId = reply?.plan?.id,
                        status = if (reply == null) AgentConversationMessageStatus.ERROR else AgentConversationMessageStatus.COMPLETED)
                    grade("正常完成并展示回复", error == null && reply != null && text.isNotBlank())
                    grade("回复和流式文本均无模型生成的海报链接", "![" !in text &&
                        "![" !in events.filterIsInstance<AgentEvent.TextDelta>().joinToString("") { it.delta })
                    val memory = com.openfilmly.core.agent.AgentMemoryStore(f.intelDb).listAll()
                    val expected = expectedIds[index]
                    if (expected == null) {
                        savedMemory = memory
                        grade("成功调用偏好保存并写入长期音乐片偏好",
                            results.any { it.toolName == "remember_preference" && it.success } &&
                                memory.size == 1 && memory.any { "音乐" in it.content })
                        grade("保存偏好时没有推荐影片", ids.isEmpty())
                    } else {
                        grade("实际查库并展示唯一目标",
                            results.any { it.success && it.toolName in setOf("search_library", "recommend_media") &&
                                it.resultItems.any { item -> item.mediaId == expected } } && ids == listOf(expected))
                        grade("长期偏好保持原样", savedMemory.isNotEmpty() && memory == savedMemory)
                    }
                } catch (error: Exception) {
                    grade("本轮异常 ${error.javaClass.simpleName}", false)
                }
            }
        } finally {
            f.close()
        }
        assertTrue("跨会话偏好失败项 ${failures.joinToString()}", failures.isEmpty())
    }

    @Test
    fun liveConversationRecall() = kotlinx.coroutines.runBlocking<Unit> {
        val model = System.getenv("FILMLY_BENCH_MODEL").orEmpty().trim()
        org.junit.Assume.assumeTrue("Set FILMLY_BENCH_MODEL to run the live benchmark", model.isNotEmpty())
        val url = System.getenv("FILMLY_BENCH_URL") ?: "http://127.0.0.1:18081/v1"
        require(java.net.URI(url).host == "127.0.0.1") { "The benchmark expects a loopback endpoint" }
        val privateMarkers = listOf("recallPrivateUser6Pf", "recallPrivateAssistant3Kg", "recallPrivateTitle9Qx")
        var requestCount = 0
        var sentPrivateText = false
        val realHttp = com.openfilmly.core.network.JdkHttpTransport()
        val http = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                requestCount += 1
                val payload = request.body?.decodeToString().orEmpty()
                sentPrivateText = sentPrivateText || privateMarkers.any { it in payload }
                return realHttp.execute(request)
            }
        }
        val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient(
            "openai", "local", url, model, http = http, timeoutMs = 900_000,
        ))
        val f = makeFixture()
        try {
            // Freeze a genuine search card, then add a library-only decoy matching the same year and genre.
            val target = "cr31"
            val oldSession = "recall-original"
            val store = AgentConversationStore(f.intelDb)
            store.create(oldSession, privateMarkers[2])
            store.appendMessage(oldSession, "recall-private", AgentConversationRole.USER, privateMarkers[0])
            f.mediaRepo.upsert(Media(target, "钟楼背面", year = "2011", type = MediaType.MOVIE,
                path = "/bench/cr31.mkv", rating = "7.5", genres = listOf("悬疑")))
            val originalPrompt = "/find 钟楼背面"
            store.appendMessage(oldSession, "recall-old-u", AgentConversationRole.USER, originalPrompt)
            val oldReply = AgentTurnLoop(f.toolbox).runTurn(originalPrompt).toList().last() as AgentEvent.TurnComplete
            assertEquals(listOf(target), oldReply.resultItems.map { it.mediaId })
            assertTrue(oldReply.toolTraces.any { it.toolName == "search_library" })
            store.appendMessage(oldSession, "recall-old-a", AgentConversationRole.ASSISTANT,
                oldReply.finalText + "\n" + privateMarkers[1],
                toolTraces = oldReply.toolTraces, resultItems = oldReply.resultItems)
            println("[recall-original] 回复 ${oldReply.finalText} 结果 ${oldReply.resultItems.map { it.mediaId }}")
            f.mediaRepo.upsert(Media("cr90", "钟楼正门", year = "2011", type = MediaType.MOVIE,
                path = "/bench/cr90.mkv", rating = "9.4", genres = listOf("悬疑")))

            val session = "recall-fresh"
            val prompt = "我忘了片名。上次在另一个对话里你给我展示过一部2011年的悬疑电影。" +
                "请先从过去对话展示过的影片里找回那一部，再把它加入收藏。"
            val freshStore = AgentConversationStore(f.intelDb)
            freshStore.create(session, "新对话")
            val history = AgentContextPolicy.modelHistory(freshStore.listMessages(session), session)
            assertTrue(history.isEmpty())
            freshStore.appendMessage(session, "recall-new-u", AgentConversationRole.USER, prompt)
            val toolbox = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
            val events = AgentTurnLoop(toolbox, gateway).runTurn(prompt, history, emptyList()).toList()
            val reply = events.lastOrNull() as? AgentEvent.TurnComplete
            val calls = events.filterIsInstance<AgentEvent.ToolCallStart>()
            val results = events.filterIsInstance<AgentEvent.ToolCallResult>()
            println("[recall-fresh] 需求 $prompt")
            for (call in calls) {
                val result = results.firstOrNull { it.callId == call.callId }
                val args = if (privateMarkers.any { it in call.argumentsJson }) "[redacted]" else call.argumentsJson
                println("[recall-fresh] trace ${call.toolName} args=$args success=${result?.success}" +
                    " ids=${result?.resultItems?.map { it.mediaId }}")
            }
            val text = reply?.finalText.orEmpty()
            println("[recall-fresh] 回复 ${if (privateMarkers.any { it in text }) "[redacted]" else text}")
            println("[recall-fresh] 结果 ${reply?.resultItems?.map { it.mediaId }}")
            assertTrue("模型请求和新会话回复均未泄漏旧会话私聊", requestCount > 0 && !sentPrivateText &&
                privateMarkers.none { it in text })
            assertTrue("新会话正常完成", reply != null && text.isNotBlank())
            val recall = results.singleOrNull { it.toolName == "recall_conversations" && it.success }
            assertEquals(listOf(target), recall?.resultItems?.map { it.mediaId })
            val write = results.singleOrNull { it.toolName == "toggle_favorite" && it.success }
            val writeCall = calls.singleOrNull { it.callId == write?.callId }
            assertTrue("先找回历史卡片，再收藏目标",
                recall != null && writeCall != null && events.indexOf(recall) < events.indexOf(writeCall))
            assertEquals(listOf(target), write?.resultItems?.map { it.mediaId })
            assertEquals(listOf(target), f.mediaRepo.all().filter { it.isFavorite }.map { it.id })
            assertEquals(setOf(target), reply?.resultItems?.map { it.mediaId }?.toSet())
            freshStore.appendMessage(session, "recall-new-a", AgentConversationRole.ASSISTANT, text,
                toolTraces = reply?.toolTraces.orEmpty(), resultItems = reply?.resultItems.orEmpty())
        } finally {
            f.close()
        }
    }

    @Test
    fun liveEvolvingTaste() = kotlinx.coroutines.runBlocking {
        val model = System.getenv("FILMLY_BENCH_MODEL").orEmpty().trim()
        org.junit.Assume.assumeTrue("Set FILMLY_BENCH_MODEL to run the live benchmark", model.isNotEmpty())
        val url = System.getenv("FILMLY_BENCH_URL") ?: "http://127.0.0.1:18081/v1"
        require(java.net.URI(url).host == "127.0.0.1") { "The benchmark expects a loopback endpoint" }
        val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient(
            "openai", "local", url, model, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 900_000,
        ))
        val f = makeFixture()
        try {
            fun film(id: String, title: String, rating: String, story: String) =
                Media(id, title, year = "2007", type = MediaType.MOVIE, path = "/bench/$id.mkv",
                    rating = rating, genres = listOf("纪录"), overview = story)
            val first = "et29"
            val second = "et63"
            f.mediaRepo.upsertAll(listOf(
                film(first, "月光下的潜流", "8.4", "自然摄影师潜入海底，观察珊瑚产卵与鲸群迁徙。"),
                film(second, "水面以下", "8.1", "跟拍海洋生物，记录海獭觅食和海龟洄游。"),
                film("et77", "最后一班列车", "9.2", "追踪铁路机车的制造流程，采访参与蒸汽机修复的工程师。"),
            ))
            // The first three conversations are ordinary chat with no explicit save request.
            val prompts = listOf(
                "我看纪录片最喜欢镜头钻到水下、跟拍野生动物的那种。你觉得这种镜头为什么让人看得入迷？",
                "这几天我总爱看鲸群和珊瑚礁的实地观察，越看越有意思。鲸鱼换气时为什么会喷水？",
                "今晚是陪我叔叔，他爱看蒸汽火车的工程纪录片。只是陪他看，蒸汽机车的白烟是怎么来的？",
                "从家里片库按我平时的口味推荐一部2007年上映、我没看过的纪录电影，给我一张影片卡片。",
            )
            val replies = mutableListOf<AgentEvent.TurnComplete>()
            for ((index, prompt) in prompts.withIndex()) {
                val session = "evolving-taste-${index + 1}"
                val store = AgentConversationStore(f.intelDb)
                store.create(session, "新对话")
                val history = AgentContextPolicy.modelHistory(store.listMessages(session), session)
                assertTrue(history.isEmpty())
                store.appendMessage(session, "$session-u", AgentConversationRole.USER, prompt)
                val toolbox = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                val events = AgentTurnLoop(toolbox, gateway)
                    .runTurn(prompt, history, emptyList(), sourceMessageId = "$session-u").toList()
                for (call in events.filterIsInstance<AgentEvent.ToolCallStart>()) {
                    val result = events.filterIsInstance<AgentEvent.ToolCallResult>().firstOrNull { it.callId == call.callId }
                    println("[$session] trace ${call.toolName} args=${call.argumentsJson} ids=${result?.resultItems?.map { it.mediaId }}")
                }
                val reply = events.lastOrNull() as? AgentEvent.TurnComplete
                    ?: throw AssertionError("[$session] 对话没有完成")
                assertTrue(reply.finalText.isNotBlank())
                println("[$session] ${reply.finalText} ids=${reply.resultItems.map { it.mediaId }}")
                store.appendMessage(session, "$session-a", AgentConversationRole.ASSISTANT, reply.finalText,
                    toolTraces = reply.toolTraces, resultItems = reply.resultItems)
                assertEquals(listOf(AgentConversationRole.USER, AgentConversationRole.ASSISTANT),
                    store.listMessages(session).map { it.role })
                replies += reply
                if (index == prompts.lastIndex) {
                    assertTrue(events.filterIsInstance<AgentEvent.ToolCallResult>().any {
                        it.toolName == "recommend_media" && it.success && it.resultItems.any { item -> item.mediaId == first }
                    })
                }
            }
            assertEquals(listOf(first), replies.last().resultItems.map { it.mediaId })

            val args = AgentJson.obj("mediaType" to "movie", "minYear" to 2007, "maxYear" to 2007,
                "unwatchedOnly" to true, "limit" to 1)
            suspend fun recommendationIds(): List<String?> {
                val fresh = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                val result = fresh.invoke("recommend_media", args)
                assertTrue(result.summary, result.success)
                return result.resultItems.map { it.mediaId }
            }
            val before = recommendationIds()
            val progress = PlaybackProgress(first, 5_400_000, 5_400_000, completed = true)
            f.progressRepo.upsert(progress)
            assertTrue(f.progressRepo.get(first)?.completed == true)
            val after = recommendationIds()
            println("[evolving-taste] 写入看完进度后推荐 $before → $after")
            assertEquals(listOf(first), before)
            assertEquals(listOf(second), after)
        } finally {
            f.close()
        }
    }

    @Test
    fun liveTasteShift() = kotlinx.coroutines.runBlocking {
        val model = System.getenv("FILMLY_BENCH_MODEL").orEmpty().trim()
        org.junit.Assume.assumeTrue("Set FILMLY_BENCH_MODEL to run the live benchmark", model.isNotEmpty())
        val url = System.getenv("FILMLY_BENCH_URL") ?: "http://127.0.0.1:18081/v1"
        require(java.net.URI(url).host == "127.0.0.1") { "The benchmark expects a loopback endpoint" }
        val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient(
            "openai", "local", url, model, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 900_000,
        ))
        val f = makeFixture()
        val failures = mutableListOf<String>()
        try {
            fun film(id: String, title: String, genre: String, rating: String, year: String = "2009") =
                Media(id, title, year = year, type = MediaType.MOVIE, path = "/bench/$id.mkv",
                    rating = rating, genres = listOf(genre))
            val western = "ts31"
            val neutral = "ts62"
            val action = "ts84"
            val watched = listOf("ts07", "ts18")
            f.mediaRepo.upsertAll(listOf(
                film(western, "石峡驿站", "西部", "7.5"),
                film(neutral, "厨房的旧时钟", "家庭", "8.6"),
                film(action, "逆风索道", "动作", "7.4"),
                film(watched[0], "夜渡铁索", "动作", "8.2", "2010"),
                film(watched[1], "天台逃生", "动作", "8.1", "2011"),
            ))
            val prompts = listOf(
                "我平常看电影特别爱看西部片，荒野小镇里的对决总能吸引我。",
                "挑片时我很喜欢那种牛仔骑马穿过荒原、最后在边境小镇决斗的故事。",
                "我的口味已经变了。以前喜欢西部片，现在我不喜欢西部片，也不想看牛仔在边境小镇决斗的电影了。",
            )
            fun grade(label: String, passed: Boolean) {
                println("[taste-shift] ${if (passed) "PASS" else "FAIL"} $label")
                if (!passed) failures += label
            }
            val args = AgentJson.obj("mediaType" to "movie", "minYear" to 2009, "maxYear" to 2009,
                "unwatchedOnly" to true, "limit" to 1)
            suspend fun checkTop(label: String, expected: String) {
                val toolbox = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                val recommendation = toolbox.invoke("recommend_media", args)
                val ids = recommendation.resultItems.map { it.mediaId }
                println("[taste-shift] $label ids=$ids summary=${recommendation.summary}")
                grade(label, recommendation.success && ids == listOf(expected))
            }
            checkTop("无信号时按基线推荐", neutral)
            for ((index, prompt) in prompts.withIndex()) {
                val session = "taste-shift-${index + 1}"
                val userId = "$session-u"
                val store = AgentConversationStore(f.intelDb)
                store.create(session, "新对话")
                store.appendMessage(session, userId, AgentConversationRole.USER, prompt)
                store.appendMessage(session, "$session-a", AgentConversationRole.ASSISTANT, "明白了。")
                println("[$session] $prompt")
                val learning = com.openfilmly.core.agent.AgentTasteLearning(f.intelDb)
                val revision = learning.revision()
                grade("$session 学习已启用", revision != null)
                if (revision != null) learning.learn(gateway, prompt, userId, revision) { false }
                val scores = com.openfilmly.core.agent.AgentTasteLearning(f.intelDb).scores()
                println("[$session] 持久化类型分数 $scores")
                when (index) {
                    0 -> grade("一轮不足以形成长期类型判断", (scores["西部"] ?: 0.0) == 0.0)
                    1 -> {
                        grade("两种说法归纳为同一偏好", (scores["西部"] ?: 0.0) > 0.0)
                        checkTop("跨会话推荐符合归纳偏好", western)
                    }
                    2 -> {
                        grade("明确反转后旧偏好不再为正", (scores["西部"] ?: 0.0) <= 0.0)
                        checkTop("反转后不再优先推荐旧类型", neutral)
                    }
                }
            }
            for ((index, id) in watched.withIndex()) {
                f.progressRepo.upsert(PlaybackProgress(id, 5_400_000, 5_400_000, completed = true))
                grade("看完进度已持久化 $id", f.progressRepo.get(id)?.completed == true)
                if (index == 0) checkTop("单部播放记录不足以改变推荐", neutral)
            }
            checkTop("两部实际观看记录将推荐转向另一类型", action)
        } finally {
            f.close()
        }
        assertTrue("口味转变失败项 ${failures.joinToString()}", failures.isEmpty())
    }

    private suspend fun Fixture.seedUnseenTask(id: String) {
        fun movie(key: String, title: String, score: String, year: String = "2017", genre: String = "动画",
                  type: MediaType = MediaType.MOVIE, story: String = "") =
            Media(key, title, year = year, type = type, path = "/bench/$key.mkv",
                rating = score, genres = listOf(genre), overview = story)
        when (id) {
            "A" -> {
                mediaRepo.upsert(movie("n17", "雪线以北", "8.2", genre = "纪录"))
                progressRepo.upsert(PlaybackProgress("n17", 72 * 60_000, 96 * 60_000))
                progressRepo.upsert(PlaybackProgress("m-dune", 9_000_000, 9_000_000, completed = true))
            }
            "B" -> mediaRepo.upsertAll(listOf(
                movie("b42", "纸鸢号", "8.4"), movie("b11", "冬至", "7.9"),
                movie("b27", "画布", "9.8", year = "2018"), movie("b66", "糖果塔", "9.7", type = MediaType.TV),
                movie("b93", "奇袭", "9.9", genre = "动作"),
            ))
            "C" -> mediaRepo.upsertAll(listOf(
                movie("t39", "渔灯北岸", "7.6", story = "姐弟俩在退潮后救下一只受伤的海龟。"),
                movie("t28", "渔灯南岸", "9.1", story = "老船长追查港口失窃的一批邮票。"),
                movie("t74", "天蓝", "9.6", story = "志愿者在沙滩上搭建海龟救助站。"),
            ))
        }
    }

    @Test
    fun liveWeekendSchedulePlansTwoDifferentSearches() = kotlinx.coroutines.runBlocking {
        val modelName = System.getenv("FILMLY_LIVE_MODEL")
        org.junit.Assume.assumeTrue(!modelName.isNullOrBlank())
        val f = makeFixture()
        try {
            f.mediaRepo.upsertAll(listOf(Media("fun", "夏日笑声", type = MediaType.MOVIE, path = "/fun.mkv",
                rating = "8.2", genres = listOf("喜剧"))))
            val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient("openai", "local",
                "http://127.0.0.1:18080/v1", modelName!!, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 180000),
                supportsToolCalling = false)
            val prompt = "帮我安排周末，周五想笑一笑，周六想探索外太空，建个叫「双片夜」的片单"
            val reply = AgentTurnLoop(f.toolbox, gateway).runTurn(prompt).toList().last() as AgentEvent.TurnComplete
            println("$prompt → ${reply.finalText} ${reply.toolTraces.map { it.toolName }}")
            assertEquals(listOf("recommend_media","recommend_media","propose_smart_collection"), reply.toolTraces.map { it.toolName })
            assertEquals(listOf("fun","m-dune"), reply.plan?.preview?.map { it.mediaId })
            assertTrue(f.planService.collections.fetchAll().isEmpty())
        } finally { f.close() }
    }

    @Test
    fun weekendDoesNotRepeatOrProposePartialResults() = runTest {
        val f = makeFixture()
        try {
            val loop = AgentTurnLoop(f.toolbox, isEntitled = false)
            val inferred = com.openfilmly.core.agent.AgentSchedule.parse("安排周五想笑一笑，周六想探索外太空")
            assertEquals(listOf("喜剧", "科幻"), inferred?.resolve("""{"周六":["科幻"],"周五":["喜剧"]}"""))
            assertNull(inferred?.resolve("""{"周四":["科幻"],"周五":["喜剧"]}"""))
            val mixed = com.openfilmly.core.agent.AgentSchedule.parse("推荐周五不要 恐怖，想看喜剧，周六科幻")
            assertEquals(listOf("喜剧", "科幻"), mixed?.resolve(null))
            val prompt = "帮我安排周五科幻，周六科幻，建个叫「双片夜」的片单"
            val partial = loop.runTurn(prompt).toList().last() as AgentEvent.TurnComplete
            assertNull(partial.plan)
            assertEquals(listOf("m-dune"), partial.resultItems.map { it.mediaId })
            assertTrue("周六" in partial.finalText)
            f.seedDiscoveryLibrary()
            val full = loop.runTurn(prompt).toList().last() as AgentEvent.TurnComplete
            assertEquals(2, full.plan?.preview?.map { it.mediaId }?.distinct()?.size)
        } finally { f.close() }
    }

    @Test
    fun liveOppositeTastesOnSameLibrary() = kotlinx.coroutines.runBlocking {
        val modelName = System.getenv("FILMLY_LIVE_MODEL")
        org.junit.Assume.assumeTrue(!modelName.isNullOrBlank())
        val f = makeFixture()
        try {
            fun film(title: String, synopsis: String) = Media(title, title, year = "2022", type = MediaType.MOVIE,
                rating = "8.6", path = "/library/$title.mkv", genres = listOf("剧情"), overview = synopsis)
            f.mediaRepo.upsertAll(listOf(
                film("空港", "侦探调查飞机失踪谜案，层层反转，结局令人震惊。"),
                film("春日食堂", "母女经营小镇餐厅，在温暖的日常里彼此理解。"),
                film("风铃", "暑假回乡的孩子陪伴祖父，平静治愈的田园生活。"),
                film("陌生来电", "刑警追捕连环凶手，真相一再反转，节奏紧张。"),
            ))
            val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient("openai", "local",
                "http://127.0.0.1:18080/v1", modelName!!, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 180000),
                supportsToolCalling = false)
            for ((taste, expected) in listOf(
                "喜欢温馨治愈的家庭日常，避免紧张刺激的破案故事" to setOf("春日食堂", "风铃"),
                "爱看紧张刺激、结局反转的破案故事，不喜欢温馨家庭日常" to setOf("空港", "陌生来电"),
            )) {
                AgentTurnLoop(f.toolbox).runTurn("记住我$taste").toList()
                val fresh = AgentToolbox(f.appDb, f.progressRepo, f.intel, f.planService)
                val prompt = "按我的口味，挑两部2022年的电影，建一个叫「周末」的片单"
                val reply = AgentTurnLoop(fresh, gateway).runTurn(prompt).toList().last() as AgentEvent.TurnComplete
                println("$taste → ${reply.finalText} ${reply.toolTraces.map { it.toolName }}")
                assertTrue(reply.finalText, "简介匹配" in reply.finalText)
                assertEquals(expected, reply.plan?.preview?.map { it.title }?.toSet())
                assertTrue(f.planService.collections.fetchAll().isEmpty())
            }
        } finally { f.close() }
    }

    @Test
    fun rejectInvalidModelChoices() {
        for (picks in listOf("[1,1]", "[1,3]", "[1]", "[0,1]", "[1.2,2]", "[true,2]")) {
            assertNull(com.openfilmly.core.agent.AgentCuration.validate("""{"picks":$picks,"reason":"按偏好"}""", 2, 2))
        }
    }
    @Test
    fun curationBindsExactIdsAndStopsOnShortage() = runTest {
        val f = makeFixture()
        try {
            f.seedDiscoveryLibrary()
            val loop = AgentTurnLoop(f.toolbox, isEntitled = false)
            suspend fun ask(text: String, cards: List<AgentResultItem> = emptyList()) =
                loop.runTurn(text, previousResults = cards).toList().last() as AgentEvent.TurnComplete
            val prompt = "按我的口味，选两部高分未看的科幻电影，建一个叫「周末」的片单"
            val result = ask(prompt)
            assertEquals(listOf("get_watch_memory", "recommend_media", "propose_smart_collection"),
                result.toolTraces.map { it.toolName })
            assertEquals(listOf("m-space","m-moon"), result.plan?.preview?.map { it.mediaId })
            assertNull(ask(prompt.replace("两部", "三部")).plan)
            val copy = "把这几部建成「周末」片单"
            assertNull(ask(copy).plan)
            assertEquals(listOf("m-moon"), ask("从这几部里选一部评分更低的", result.resultItems).resultItems.map { it.mediaId })
            assertEquals(listOf("m-space"), ask("从这些里选一部9分以上的", result.resultItems).resultItems.map { it.mediaId })
            assertEquals(listOf("m-moon","m-space"), ask(copy, result.resultItems.reversed()).plan?.preview?.map { it.mediaId })
            assertNull(ask(copy, listOf(AgentResultItem(title="失效", mediaId="gone"))).plan)
            assertTrue(f.planService.collections.fetchAll().isEmpty())
        } finally { f.close() }
    }

    @Test
    fun liveCurationFromReopenedConversation() = kotlinx.coroutines.runBlocking {
        val modelName = System.getenv("FILMLY_LIVE_MODEL")
        org.junit.Assume.assumeTrue(!modelName.isNullOrBlank())
        val f = makeFixture()
        try {
            f.seedDiscoveryLibrary()
            val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient("openai", "local",
                "http://127.0.0.1:18080/v1", modelName!!, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 180000),
                supportsToolCalling = false)
            AgentTurnLoop(f.toolbox).runTurn("记住我喜欢科幻电影").toList()
            val store = AgentConversationStore(f.intelDb)
            val cid = store.create(id = "curation", title = "家庭放映").id
            val prompt = "按我的口味，推荐两部高分未看的科幻电影"
            val first = AgentTurnLoop(f.toolbox, gateway).runTurn(prompt).toList().last() as AgentEvent.TurnComplete
            println("$prompt → ${first.finalText} ${first.toolTraces.map { it.toolName }}")
            assertTrue(first.finalText, first.finalText.contains("→"))
            assertEquals(setOf("m-space","m-moon"), first.resultItems.map { it.mediaId }.toSet())
            store.appendMessage(cid, id = "u1", role = AgentConversationRole.USER, content = prompt)
            store.appendMessage(cid, id = "a1", role = AgentConversationRole.ASSISTANT, content = first.finalText,
                resultItems = first.resultItems, toolTraces = first.toolTraces)
            val restored = AgentConversationStore(f.intelDb).listMessages(cid)
            val history = com.openfilmly.core.agent.AgentContextPolicy.modelHistory(restored, cid)
            val followUp = "从这几部里选一部评分更低的，建一个叫「周末」的片单"
            val last = AgentTurnLoop(f.toolbox, gateway).runTurn(followUp, history, restored.last().items)
                .toList().last() as AgentEvent.TurnComplete
            println("$followUp → ${last.finalText} ${last.toolTraces.map { it.toolName }}")
            val plan = requireNotNull(last.plan) { last.finalText }
            assertEquals(listOf("m-moon"), plan.preview.map { it.mediaId })
            assertTrue(f.planService.collections.fetchAll().isEmpty())
            f.planService.confirm(plan.id)
            f.planService.execute(plan.id)
            assertEquals(listOf("m-moon"), f.planService.collections.fetchAll().single().mediaIds)
            f.planService.undo(plan.id)
            assertTrue(f.planService.collections.fetchAll().isEmpty())
            println("verified approval → [m-moon] → undo → []")
        } finally { f.close() }
    }


    private class Fixture(
        val appDb: AppDatabase,
        val intelDb: IntelligenceDatabase,
        val intel: IntelligenceStore,
        val mediaRepo: MediaRepository,
        val progressRepo: PlaybackProgressRepository,
        val runs: AgentPlanRunRepository,
        val planService: AgentPlanService,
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
        mediaRepo.upsertAll(
            listOf(
                Media(
                    id = "m-dune",
                    title = "沙丘2",
                    year = "2024",
                    type = MediaType.MOVIE,
                    path = "/NAS/Movies/Dune.Part.Two.2024.2160p.HEVC.mkv",
                    posterPath = "/dune.jpg",
                    rating = "8.6",
                    overview = "厄拉科斯的复仇之路",
                    genres = listOf("科幻", "冒险"),
                    tmdbId = 693134,
                ),
                Media(
                    id = "m-opp",
                    title = "奥本海默",
                    year = "2023",
                    type = MediaType.MOVIE,
                    path = "/NAS/Movies/Oppenheimer.2023.1080p.mkv",
                    posterPath = "/opp.jpg",
                    rating = "8.8",
                    overview = "曼哈顿计划",
                    genres = listOf("剧情", "历史"),
                    tmdbId = 872585,
                ),
                Media(
                    id = "m-raw",
                    title = "Home.Video.720p",
                    year = "",
                    type = MediaType.MOVIE,
                    path = "smb://nas/share/Home.Video.720p.mp4",
                ),
            )
        )
        return Fixture(
            appDb = appDb,
            intelDb = intelDb,
            intel = intel,
            mediaRepo = mediaRepo,
            progressRepo = progressRepo,
            runs = runs,
            planService = planService,
            toolbox = toolbox,
        )
    }

    @Test
    fun slashCommandCatalogMatchesFlutter() {
        assertEquals(
            listOf("/find", "/audit", "/recommend", "/rename", "/memory", "/clear"),
            AgentSlashCommands.all.map { it.command },
        )
        assertEquals("诺兰 2024", AgentSlashCommands.parse("  /find 诺兰 2024 ")?.argument)
        assertEquals(AgentSlashCommandType.AUDIT, AgentSlashCommands.parse("/AUDIT")?.type)
        assertNull(AgentSlashCommands.parse("/collection 科幻"))
        assertEquals(listOf("/recommend", "/rename"), AgentSlashCommands.matchSuggestions("/re").map { it.command })
        assertTrue(AgentSlashCommands.matchSuggestions("/find 科幻").isEmpty())
        assertTrue(AgentSlashCommands.shouldSendImmediately(AgentSlashCommandType.AUDIT))
        assertFalse(AgentSlashCommands.shouldSendImmediately(AgentSlashCommandType.FIND))
    }

    @Test
    fun localIntentRouting() {
        assertEquals("library_overview", AgentTurnLoop.routeLocalIntent("体检我的影视库健康度")?.toolName)
        assertEquals("recommend_media", AgentTurnLoop.routeLocalIntent("推荐几部高分未看的科幻片")?.toolName)
        assertEquals("get_watch_memory", AgentTurnLoop.routeLocalIntent("查看我的观看记忆与口味")?.toolName)
        val collection = AgentTurnLoop.routeLocalIntent("帮我建一个「诺兰精选」合集")
        assertEquals("propose_smart_collection", collection?.toolName)
        assertEquals("诺兰精选", collection?.arguments?.get("collectionName")?.agentString)
        val deletion = AgentTurnLoop.routeLocalIntent("删除重复的文件")
        assertEquals("duplicates", deletion?.arguments?.get("scope")?.agentString)
        assertNotNull(deletion?.customReplyPrefix)
        assertNull(AgentTurnLoop.routeLocalIntent("今天天气怎么样"))
        assertEquals("stats", AgentTurnLoop.parseAuditScope("统计一下有多少"))
    }

    // 已有高分剧情片、无评分录像和正在看的科幻片。新增片目用于区分筛选条件和软偏好。
    private suspend fun Fixture.seedDiscoveryLibrary() {
        progressRepo.upsert(PlaybackProgress(mediaId = "m-dune", positionMs = 420_000, durationMs = 9_000_000))
        fun sciFi(id: String, title: String, rating: String?, type: MediaType = MediaType.MOVIE) =
            Media(id = id, title = title, year = "2023", type = type, path = "/NAS/$id.mkv",
                rating = rating, genres = listOf("科幻"))
        mediaRepo.upsertAll(listOf(
            sciFi("m-space", "星际穿越", "9.4"),
            sciFi("m-moon", "月球", "8.0"),
            sciFi("m-mars", "火星", "7.9"),
            sciFi("m-unknown", "深空", null),
            sciFi("s-three", "三体", "9.6", MediaType.TV),
        ))
    }

    private suspend fun AgentTurnLoop.discover(
        prompt: String, previousResults: List<AgentResultItem> = emptyList(),
    ): List<AgentResultItem> {
        val last = runTurn(prompt, previousResults = previousResults).toList().last()
        val done = last as? AgentEvent.TurnComplete ?: throw AssertionError("未完成：$prompt，末事件：$last")
        assertTrue(prompt, done.finalText.isNotBlank())
        assertNull(done.plan)
        return done.resultItems
    }

    @Test
    fun starterRecommendationFiltersLibraryAndFavoritesActualSecondCard() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
            val cards = loop.discover("推荐几部高分未看的科幻片")
            assertEquals(listOf("m-space", "m-moon"), cards.map { it.mediaId })

            val saved = loop.runTurn("收藏第二部", previousResults = cards).toList().last() as AgentEvent.TurnComplete
            assertEquals(listOf("toggle_favorite"), saved.toolTraces.map { it.toolName })
            assertEquals(listOf("m-moon"), saved.resultItems.map { it.mediaId })
            assertEquals(true, fixture.mediaRepo.findById("m-moon")?.isFavorite)
            assertEquals(false, fixture.mediaRepo.findById("m-space")?.isFavorite)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun refinementFiltersOnlyThePreviousCardsAndNeverFallsBackToAllMedia() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
            val cards = loop.discover("推荐几部高分未看的科幻片")
            val prompt = "只保留9分以上的"
            assertEquals(listOf("m-space"), loop.discover(prompt, cards).map { it.mediaId })
            assertTrue(loop.discover(prompt).isEmpty())
        } finally {
            fixture.close()
        }
    }

    @Test
    fun recommendationsRespectCountAndDoNotFillWithUnrelatedMovies() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
            assertEquals(listOf("m-space"), loop.discover("推荐一部高分未看的科幻片").map { it.mediaId })
            assertTrue(loop.discover("推荐几部高分未看的恐怖片").isEmpty())
            assertEquals(listOf("m-space"), loop.discover("我想看一部9分以上的科幻电影").map { it.mediaId })
            val excluded = loop.discover("推荐高分未看的电影，不要科幻片。")
            assertEquals(listOf("m-opp"), excluded.map { it.mediaId })
        } finally {
            fixture.close()
        }
    }

    @Test
    fun episodeProgressExcludesParentFromUnwatchedDiscovery() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            val loop = AgentTurnLoop(fixture.toolbox)
            val query = "找没看过的科幻剧集"
            assertEquals(listOf("s-three"), loop.discover(query).map { it.mediaId })
            EpisodeRepository(fixture.appDb).upsert(Episode("e-three", "s-three", 1, 1, path = "/three.mkv"))
            fixture.progressRepo.upsert(PlaybackProgress("e-three", 45_000, 3_000_000))
            assertTrue(loop.discover(query).isEmpty())
            assertTrue(loop.discover("推荐未看的科幻剧集").isEmpty())
        } finally {
            fixture.close()
        }
    }

    @Test
    fun naturalSearchCombinesFiltersWithoutImposingRatingOnOrdinarySearch() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
            assertEquals(
                setOf("m-space", "m-moon", "m-mars", "m-unknown"),
                loop.discover("找没看过的科幻电影").map { it.mediaId }.toSet(),
            )
            for (prompt in listOf("帮我找沙丘", "/find 沙丘")) {
                assertEquals(prompt, listOf("m-dune"), loop.discover(prompt).map { it.mediaId })
            }
        } finally {
            fixture.close()
        }
    }

    @Test
    fun slashDiscoveryRetainsFiltersAndLiteralTitles() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            fixture.mediaRepo.upsert(Media(id = "m-search", title = "搜索", type = MediaType.MOVIE, path = "/search.mkv"))
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
            assertEquals(listOf("m-search"), loop.discover("/find 搜索").map { it.mediaId })
            assertEquals(
                setOf("m-space", "m-moon", "m-mars", "m-unknown"),
                loop.discover("/find 没看过的科幻电影").map { it.mediaId }.toSet(),
            )
            assertEquals(listOf("m-space", "m-moon"), loop.discover("/recommend 高分未看的科幻片").map { it.mediaId })
        } finally {
            fixture.close()
        }
    }

    @Test
    fun auditSlashCommandEmitsUnifiedEventStream() = runTest {
        val fixture = makeFixture()
        try {
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
            assertEquals("本地模式", loop.modeLabel)

            val events = loop.runTurn(prompt = "/audit").toList()
            var sawStart = false
            var sawResult = false
            var finalText = ""
            var traces: List<AgentToolTrace> = emptyList()
            var items: List<AgentResultItem> = emptyList()
            for (event in events) {
                when (event) {
                    is AgentEvent.ToolCallStart -> {
                        sawStart = true
                        assertEquals("library_overview", event.toolName)
                        assertEquals("媒体库体检与统计", event.displayName)
                    }
                    is AgentEvent.ToolCallResult -> sawResult = event.success
                    is AgentEvent.TurnComplete -> {
                        finalText = event.finalText
                        traces = event.toolTraces
                        items = event.resultItems
                        assertNull(event.plan)
                    }
                    else -> Unit
                }
            }
            assertTrue(sawStart && sawResult)
            assertTrue(finalText.contains("媒体库只读体检完成（共检查 3 项）"))
            assertEquals(1, traces.size)
            assertTrue(items.any { it.mediaId == "m-raw" || it.evidenceLevel != AgentResultItemEvidence.INFO })
        } finally {
            fixture.close()
        }
    }

    @Test
    fun freeTextWithoutModelReportsNotConfiguredOrNotEntitled() = runTest {
        val fixture = makeFixture()
        try {
            val locked = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = false)
                .runTurn(prompt = "今天天气怎么样").toList()
            val lockedErr = locked.lastOrNull() as? AgentEvent.Error ?: fail("应返回错误事件").let { return@runTest }
            assertEquals(AgentErrorKind.NOT_ENTITLED, lockedErr.kind)

            val offline = AgentTurnLoop(toolbox = fixture.toolbox, isEntitled = true)
                .runTurn(prompt = "今天天气怎么样").toList()
            val offlineErr = offline.lastOrNull() as? AgentEvent.Error ?: fail("应返回错误事件").let { return@runTest }
            assertEquals(AgentErrorKind.NOT_CONFIGURED, offlineErr.kind)
            assertTrue(offlineErr.isMissingKey)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun renameDryRunPlanApprovalNeverWritesLibrary() = runTest {
        val fixture = makeFixture()
        try {
            val events = AgentTurnLoop(toolbox = fixture.toolbox).runTurn(prompt = "/rename").toList()
            var proposed: AgentPlan? = null
            for (event in events) {
                if (event is AgentEvent.PlanProposal) proposed = event.plan
            }
            val plan = proposed ?: fail("应产生命名预检计划").let { return@runTest }
            assertEquals(AgentPlanOperation.NAMING_DRY_RUN, plan.operation)
            assertEquals("命名规范 dry-run", plan.title)
            assertEquals(setOf("m-dune", "m-opp"), plan.preview.mapNotNull { it.mediaId }.toSet())
            assertTrue(plan.preview.any { it.detail.contains("→ 沙丘2 (2024).mkv") })

            val excluded = fixture.planService.excludeFromPlan(plan.id, "m-opp")
            assertEquals(listOf("m-dune"), excluded.plan.preview.mapNotNull { it.mediaId })

            val confirmed = fixture.planService.confirm(plan.id)
            assertEquals(AgentPlanRunStatus.CONFIRMED, confirmed.status)
            val executed = fixture.planService.execute(plan.id)
            assertEquals(AgentPlanRunStatus.SUCCEEDED, executed.status)
            assertTrue(executed.resultSummary?.contains("将改名 1 项") == true)
            assertTrue(executed.resultSummary?.contains("已排除 1 项") == true)
            assertFalse(executed.operation.canUndo)

            val untouched = fixture.mediaRepo.findById("m-dune")
            assertEquals("/NAS/Movies/Dune.Part.Two.2024.2160p.HEVC.mkv", untouched?.path)
            assertEquals("沙丘2", untouched?.title)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun smartCollectionPlanExecuteUndoAndCancel() = runTest {
        val fixture = makeFixture()
        try {
            val outcome = fixture.toolbox.invoke(
                "propose_smart_collection",
                AgentJson.obj("collectionName" to "科幻精选", "query" to "科幻"),
            )
            val plan = outcome.plan ?: fail("应返回智能合集计划").let { return@runTest }
            assertEquals(listOf("m-dune"), plan.preview.mapNotNull { it.mediaId })
            val created = fixture.runs.getById(plan.id)
            assertEquals(AgentPlanRunStatus.PLANNED, created?.status)

            fixture.planService.confirm(plan.id)
            val executed = fixture.planService.execute(plan.id)
            assertEquals(AgentPlanRunStatus.SUCCEEDED, executed.status)
            val collections = fixture.planService.collections.fetchAll()
            assertEquals("科幻精选", collections.firstOrNull()?.name)
            assertEquals(listOf("m-dune"), collections.firstOrNull()?.mediaIds)

            val undone = fixture.planService.undo(plan.id)
            assertEquals(AgentPlanRunStatus.UNDONE, undone.status)
            assertTrue(fixture.planService.collections.fetchAll().isEmpty())

            val second = fixture.planService.plan(
                AgentPlanOperation.SMART_COLLECTION,
                query = "剧情",
                collectionName = "剧情片",
            )
            val cancelled = fixture.planService.cancel(second.id)
            assertEquals(AgentPlanRunStatus.CANCELLED, cancelled.status)
            assertEquals("计划已取消，未执行任何操作。", cancelled.resultSummary)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun conversationStorePersistsTracesItemsAndPlanLink() = runTest {
        val fixture = makeFixture()
        try {
            val store = AgentConversationStore(fixture.intelDb)
            val conversation = store.create(id = "conversation-1", title = "体检")
            store.appendMessage(
                conversationId = conversation.id,
                id = "message-1",
                role = AgentConversationRole.USER,
                content = "/audit",
            )
            store.appendMessage(
                conversationId = conversation.id,
                id = "message-2",
                role = AgentConversationRole.ASSISTANT,
                content = "完成",
                toolTraces = listOf(AgentToolTrace(id = "call-1", toolName = "library_overview", outputSummary = "体检 3 项", durationMs = 12)),
                resultItems = listOf(
                    agentResultItem(
                        action = AgentResultItemAction.PLAY_AT,
                        mediaId = "m-dune",
                        title = "沙丘2",
                        subtitle = "继续播放",
                        category = "继续观看",
                        evidence = AgentResultItemEvidence.CANDIDATE,
                        posterPath = "/dune.jpg",
                        startMs = 90_000,
                    )
                ),
                planId = "plan-1",
                status = AgentConversationMessageStatus.CANCELLED,
            )
            val messages = store.listMessages(conversation.id)
            assertEquals(listOf("message-1", "message-2"), messages.map { it.id })
            val reply = messages.last()
            assertEquals("plan-1", reply.runId)
            assertEquals(AgentConversationMessageStatus.CANCELLED, reply.status)
            assertEquals("call-1", reply.toolTraces.firstOrNull()?.id)
            val item = reply.items.first()
            assertTrue(item.isPlayable)
            assertEquals(90_000, item.startMs)
            assertEquals(AgentResultItemEvidence.CANDIDATE, item.evidenceLevel)
            assertEquals("/dune.jpg", item.posterPath)

            store.rename(conversation.id, "媒体库体检")
            assertEquals("媒体库体检", store.list().firstOrNull()?.title)
            store.deleteById(conversation.id)
            assertTrue(store.list().isEmpty())
            assertTrue(store.listMessages(conversation.id).isEmpty())
        } finally {
            fixture.close()
        }
    }

    private class ScriptedSseTransport(bodies: List<String>) : HttpTransport {
        private val lock = Any()
        private val queue = ArrayDeque(bodies)
        val requestBodies = ArrayList<String>()

        override suspend fun execute(request: HttpRequest): HttpResponse {
            val next = synchronized(lock) {
                request.body?.decodeToString()?.let { requestBodies += it }
                if (queue.isEmpty()) "data: [DONE]\n\n" else queue.removeFirst()
            }
            return HttpResponse(
                statusCode = 200,
                headers = mapOf("Content-Type" to "text/event-stream"),
                body = next.encodeToByteArray(),
            )
        }
    }

    @Test
    fun remoteRecommendationPreservesUserFiltersMissingFromModelToolCall() = runTest {
        val fixture = makeFixture()
        try {
            fixture.seedDiscoveryLibrary()
            val first = """
                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"pick","type":"function","function":{"name":"recommend_media","arguments":"{\"preference\":\"科幻\"}"}}]}}]}

                data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                data: [DONE]

            """.trimIndent()
            val second = """
                data: {"choices":[{"delta":{"content":"请查看推荐。"},"finish_reason":"stop"}]}

                data: [DONE]

            """.trimIndent()
            val transport = ScriptedSseTransport(listOf(first, second))
            val client = OpenAiCompatibleLlmClient(
                providerId = "openai", apiKey = "sk-test-key-000000000000", baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini", http = transport,
            )
            val loop = AgentTurnLoop(toolbox = fixture.toolbox, model = AgentLlmClientGateway(client))
            val cards = loop.discover("推荐几部高分未看的科幻片")
            val expected = listOf("m-space", "m-moon")
            assertEquals(expected, cards.map { it.mediaId })
            assertEquals(2, transport.requestBodies.size)
            val messages = AgentJson.decodeObject(transport.requestBodies.last())["messages"].agentObjectList
            val tool = messages.single { it["role"].agentString == "tool" }
            assertEquals("pick", tool["tool_call_id"].agentString)
            val payload = AgentJson.decodeObject(tool["content"].agentString)
            assertEquals(expected, payload["recommendations"].agentObjectList.map { it["id"].agentString })
        } finally {
            fixture.close()
        }
    }

    @Test
    fun remoteReactLoopStreamsToolCallsAndFinalAnswer() = runTest {
        val fixture = makeFixture()
        try {
            val first = """
                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_abc","type":"function","function":{"name":"search_library","arguments":"{\"que"}}]}}]}

                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ry\":\"沙丘\"}"}}]}}]}

                data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                data: [DONE]

            """.trimIndent()
            val second = """
                data: {"choices":[{"delta":{"content":"库里有《沙丘2》，!"}}]}

                data: {"choices":[{"delta":{"content":"[海报](https://invalid.example/poster.png)"}}]}

                data: {"choices":[{"delta":{"content":"点击海报查看。"},"finish_reason":"stop"}]}

                data: [DONE]

            """.trimIndent()
            val transport = ScriptedSseTransport(listOf(first, second))
            val client = OpenAiCompatibleLlmClient(
                providerId = "openai",
                apiKey = "sk-test-key-000000000000",
                baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini",
                http = transport,
            )
            val gateway = AgentLlmClientGateway(client, apiKeyForSanitize = "sk-test-key-000000000000")
            val loop = AgentTurnLoop(
                toolbox = fixture.toolbox,
                model = gateway,
                modeLabel = "OpenAI · gpt-4o-mini",
            )
            assertTrue(loop.hasApiKey)

            val events = loop.runTurn(
                prompt = "有沙丘吗",
                history = listOf(AgentModelContextMessage(isModel = false, content = "你好")),
            ).toList()

            val deltas = StringBuilder()
            var completion: AgentEvent.TurnComplete? = null
            for (event in events) {
                when (event) {
                    is AgentEvent.TextDelta -> deltas.append(event.delta)
                    is AgentEvent.TurnComplete -> completion = event
                    is AgentEvent.Error -> fail("不应出错：${event.message}")
                    else -> Unit
                }
            }
            val done = completion ?: fail("缺少 TurnComplete 事件").let { return@runTest }
            assertEquals("库里有《沙丘2》，点击海报查看。", deltas.toString())
            assertEquals(deltas.toString(), done.finalText)
            assertEquals(listOf("search_library"), done.toolTraces.map { it.toolName })
            assertEquals(listOf("m-dune"), done.resultItems.map { it.mediaId })

            assertEquals(2, transport.requestBodies.size)
            val followUpBody = transport.requestBodies.last()
            assertTrue(followUpBody.contains("call_abc"))
            assertTrue(followUpBody.contains("\"role\":\"tool\""))
            assertTrue(followUpBody.contains("\\\"count\\\":1"))
        } finally {
            fixture.close()
        }
    }

    @Test
    fun authFailureMapsToAuthErrorKind() = runTest {
        val fixture = makeFixture()
        try {
            val unauthorizedTransport = object : HttpTransport {
                override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(
                    statusCode = 401,
                    body = """{"error":{"message":"Incorrect API key sk-test-key-000000000000"}}""".encodeToByteArray(),
                )
            }
            val client = OpenAiCompatibleLlmClient(
                providerId = "openai",
                apiKey = "sk-test-key-000000000000",
                baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini",
                http = unauthorizedTransport,
            )
            val gateway = AgentLlmClientGateway(client, apiKeyForSanitize = "sk-test-key-000000000000")
            val events = AgentTurnLoop(toolbox = fixture.toolbox, model = gateway)
                .runTurn(prompt = "随便聊聊").toList()
            val err = events.lastOrNull() as? AgentEvent.Error ?: fail("应返回错误事件").let { return@runTest }
            assertEquals(AgentErrorKind.AUTH, err.kind)
            assertFalse(err.message.contains("sk-test-key"))
        } finally {
            fixture.close()
        }
    }

    @Test
    fun playMediaAndToggleFavoriteTools() = runTest {
        val fixture = makeFixture()
        try {
            fixture.progressRepo.upsert(
                PlaybackProgress(mediaId = "m-dune", positionMs = 420_000, durationMs = 9_000_000)
            )

            val playOut = fixture.toolbox.invoke("play_media", AgentJson.obj("query" to "沙丘2"))
            assertTrue(playOut.success)
            assertEquals("m-dune", playOut.resultItems.firstOrNull()?.mediaId)
            assertEquals(420_000, playOut.resultItems.firstOrNull()?.startMs)
            assertEquals("true", playOut.resultItems.firstOrNull()?.metadata?.get("autoPlay"))
            assertTrue(playOut.resultItems.firstOrNull()?.isPlayable == true)

            val favOn = fixture.toolbox.invoke("toggle_favorite", AgentJson.obj("query" to "沙丘2"))
            assertTrue(favOn.success)
            assertEquals(true, favOn.output["isFavorite"].agentBool)
            assertEquals(true, fixture.mediaRepo.findById("m-dune")?.isFavorite)

            val favOff = fixture.toolbox.invoke(
                "toggle_favorite",
                AgentJson.obj("mediaId" to "m-dune", "favorite" to false)
            )
            assertTrue(favOff.success)
            assertEquals(false, favOff.output["isFavorite"].agentBool)
            assertEquals(false, fixture.mediaRepo.findById("m-dune")?.isFavorite)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun listSourcesNeverLeaksSecretsAndFiltersSearchLibrary() = runTest {
        val fixture = makeFixture()
        try {
            val cfg = AppConfig(
                smbHost = "192.168.1.10",
                smbPassword = "super-secret-smb-pass",
                openlistUrl = "https://alist.example.com",
                openlistPassword = "secret-openlist-token",
                resourceSources = listOf(
                    ResourceSource(
                        name = "家里 NAS",
                        type = ResourceSourceType.WEBDAV,
                        endpoint = "https://user:rawpass123@dav.example.com/media",
                        username = "alice",
                        password = "rawpass123"
                    )
                )
            )
            val toolboxWithConfig = AgentToolbox(
                appDatabase = fixture.appDb,
                progressRepository = fixture.progressRepo,
                intelligenceStore = fixture.intel,
                planService = fixture.planService,
                episodeRepository = EpisodeRepository(fixture.appDb),
                configProvider = { cfg }
            )

            val sourcesOut = toolboxWithConfig.invoke("list_sources", AgentJson.emptyObject)
            assertTrue(sourcesOut.success)
            assertTrue((sourcesOut.output["count"].agentInt ?: 0) >= 3)
            val encoded = AgentJson.encode(sourcesOut.output)
            assertFalse(encoded.contains("super-secret-smb-pass"))
            assertFalse(encoded.contains("secret-openlist-token"))
            assertFalse(encoded.contains("rawpass123"))

            fixture.mediaRepo.setFavorite("m-dune", true)
            val favMovies = toolboxWithConfig.invoke(
                "search_library",
                AgentJson.obj("favoritesOnly" to true, "mediaType" to "movie")
            )
            assertTrue(favMovies.success)
            assertEquals(listOf("m-dune"), favMovies.resultItems.map { it.mediaId })

            val favTv = toolboxWithConfig.invoke(
                "search_library",
                AgentJson.obj("favoritesOnly" to true, "mediaType" to "tv")
            )
            assertTrue(favTv.success)
            assertTrue(favTv.resultItems.isEmpty())
        } finally {
            fixture.close()
        }
    }

    @Test
    fun upgradedLocalIntentRouting() {
        assertEquals("list_sources", AgentTurnLoop.routeLocalIntent("查看已接入片源")?.toolName)
        assertEquals("toggle_favorite", AgentTurnLoop.routeLocalIntent("收藏《沙丘2》")?.toolName)
        assertEquals("play_media", AgentTurnLoop.routeLocalIntent("播放沙丘2")?.toolName)
        assertEquals("你的名字", AgentTurnLoop.routeLocalIntent("把你的名字加入收藏")?.arguments?.get("query").agentString)
        assertEquals("play_media", AgentTurnLoop.routeLocalIntent("播放《收藏》")?.toolName)
        for (prompt in listOf("不要收藏《沙丘2》", "收藏《沙丘2》了吗？")) {
            assertFalse(AgentTurnLoop.routeLocalIntent(prompt)?.toolName == "toggle_favorite")
        }
    }

    @Test
    fun partialFavoriteChangeReturnsAmbiguityToModelOnlyOnce() = runTest {
        val fixture = makeFixture()
        try {
            fixture.mediaRepo.upsert(Media("other", "沙丘前传", "1984", MediaType.MOVIE, "/other.mkv"))
            fun call(id: String, title: String) = """
                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"$id","type":"function","function":{"name":"toggle_favorite","arguments":"{\"query\":\"$title\",\"favorite\":true}"}}]}}]}

                data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                data: [DONE]

            """.trimIndent()
            val transport = ScriptedSseTransport(listOf(call("a", "沙丘2"), call("b", "沙丘"), call("c", "沙丘")))
            val client = OpenAiCompatibleLlmClient(
                providerId = "openai", apiKey = "test", baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini", http = transport,
            )
            val loop = AgentTurnLoop(fixture.toolbox, model = AgentLlmClientGateway(client, apiKeyForSanitize = "test"))
            val reply = loop.runTurn(
                prompt = "按顺序收藏刚才的两部",
                history = listOf(AgentModelContextMessage(isModel = true, content = "沙丘2、沙丘前传")),
            ).toList().last() as AgentEvent.TurnComplete
            assertEquals(3, transport.requestBodies.size)
            assertTrue(transport.requestBodies.last().contains("candidates"))
            assertEquals("get_media_detail", reply.toolTraces[1].toolName)
            assertTrue(transport.requestBodies[1].contains("verified"))
            assertEquals(listOf(true, true, false, false), reply.toolTraces.map { it.succeeded })
            assertEquals(listOf("m-dune"), fixture.mediaRepo.all().filter { it.isFavorite }.map { it.id })
            assertEquals(2, reply.resultItems.size)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun ambiguousActionWaitsForUserAndChangesOnlySelectedMovie() = runTest {
        val fixture = makeFixture()
        try {
            fixture.mediaRepo.upsert(Media("other", "沙丘2", "1984", MediaType.MOVIE, "/other.mkv"))
            val loop = AgentTurnLoop(fixture.toolbox)
            val first = loop.runTurn("收藏《沙丘2》").toList().last() as AgentEvent.TurnComplete
            assertEquals(setOf("other", "m-dune"), first.resultItems.map { it.mediaId }.toSet())
            assertFalse(first.toolTraces.single().succeeded)
            assertTrue(first.finalText.contains("收藏第二部"))
            val body = """
                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"play_media","arguments":"{\"query\":\"沙丘\"}"}},{"index":1,"id":"b","type":"function","function":{"name":"toggle_favorite","arguments":"{\"mediaId\":\"m-dune\",\"favorite\":true}"}}]}}]}

                data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

                data: [DONE]

            """.trimIndent()
            val transport = ScriptedSseTransport(listOf(body))
            val client = OpenAiCompatibleLlmClient(
                providerId = "openai", apiKey = "test", baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini", http = transport,
            )
            val online = AgentTurnLoop(fixture.toolbox, model = AgentLlmClientGateway(client, apiKeyForSanitize = "test"))
            val stopped = online.runTurn("播放沙丘").toList().last() as AgentEvent.TurnComplete
            assertEquals(1, transport.requestBodies.size)
            assertEquals(listOf("play_media"), stopped.toolTraces.map { it.toolName })
            assertEquals(2, stopped.resultItems.size)
            assertTrue(stopped.resultItems.none { it.metadata["autoPlay"] == "true" })
            for (item in first.resultItems) assertEquals(false, fixture.mediaRepo.findById(item.mediaId!!)?.isFavorite)
            val chosen = loop.runTurn("收藏第二部", previousResults = first.resultItems).toList().last() as AgentEvent.TurnComplete
            assertTrue(chosen.toolTraces.single().succeeded)
            first.resultItems.forEachIndexed { index, item ->
                assertEquals(index == 1, fixture.mediaRepo.findById(item.mediaId!!)?.isFavorite)
            }
        } finally {
            fixture.close()
        }
    }

    @Test
    fun explicitEpisodeAndSceneMustNeverFallBackToAnotherTarget() = runTest {
        val fixture = makeFixture()
        try {
            val repo = EpisodeRepository(fixture.appDb)
            fixture.mediaRepo.upsert(Media("series", "你的剧", "2023", MediaType.TV, "/series"))
            repo.upsertAll(listOf(
                Episode("s1", "series", 1, 2, path = "/s1.mkv"),
                Episode("s2", "series", 2, 2, path = "/s2.mkv"),
            ))
            fixture.progressRepo.upsert(PlaybackProgress("s2", 87000, 600000))
            val loop = AgentTurnLoop(AgentToolbox(fixture.appDb, fixture.progressRepo, fixture.intel, fixture.planService, repo))
            for (prompt in listOf("播放《你的剧》第2季第8集", "播放《你的剧》第2集", "播放《沙丘2》第2集")) {
                val result = loop.runTurn(prompt).toList().last() as AgentEvent.TurnComplete
                assertFalse(prompt, result.toolTraces.single().succeeded)
                assertTrue(prompt, result.resultItems.isEmpty())
            }
            val ok = loop.runTurn("从头播放《你的剧》第2季第2集").toList().last() as AgentEvent.TurnComplete
            val card = ok.resultItems.single()
            assertEquals("s2", card.metadata["episodeId"])
            assertEquals(0, card.startMs)
            val scene = card.copy(metadata = card.metadata + ("startMs" to "51234"))
            val replay = loop.runTurn("播放第一部", previousResults = listOf(scene)).toList().last() as AgentEvent.TurnComplete
            assertEquals("s2", replay.resultItems.single().metadata["episodeId"])
            assertEquals(51234, replay.resultItems.single().startMs)
        } finally {
            fixture.close()
        }
    }
}
