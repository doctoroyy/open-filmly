package com.openfilmly.core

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
import com.openfilmly.core.agent.agentInt
import com.openfilmly.core.agent.agentObjectList
import com.openfilmly.core.agent.agentResultItem
import com.openfilmly.core.agent.agentString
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
    @Test
    fun liveWeekendSchedulePlansTwoDifferentSearches() = kotlinx.coroutines.runBlocking {
        val modelName = System.getenv("FILMLY_LIVE_MODEL")
        org.junit.Assume.assumeTrue(!modelName.isNullOrBlank())
        val f = makeFixture()
        try {
            f.mediaRepo.upsertAll(listOf(Media("fun", "夏日笑声", type = MediaType.MOVIE, path = "/fun.mkv",
                rating = "8.2", genres = listOf("喜剧"))))
            val gateway = AgentLlmClientGateway(OpenAiCompatibleLlmClient("openai", "local",
                "http://127.0.0.1:18080/v1", modelName!!, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 180000))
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
                "http://127.0.0.1:18080/v1", modelName!!, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 180000))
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
                "http://127.0.0.1:18080/v1", modelName!!, http = com.openfilmly.core.network.JdkHttpTransport(), timeoutMs = 180000))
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
                data: {"choices":[{"delta":{"content":"库里有《沙丘2》，"}}]}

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
