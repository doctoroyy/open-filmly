import Foundation
import XCTest
@testable import OpenFilmlyCore

/// Filmly Agent 对话页运行时（斜杠命令、统一事件流、审批计划、流式工具调用）的回归测试。
final class AgentSessionRuntimeTests: XCTestCase {
    private struct Fixture {
        let appDb: AppDatabase
        let intel: IntelligenceStore
        let mediaRepo: MediaRepository
        let progressRepo: PlaybackProgressRepository
        let runs: AgentPlanRunRepository
        let planService: AgentPlanService
        let toolbox: AgentToolbox
    }

    private func makeFixture() async throws -> Fixture {
        let appDb = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let mediaRepo = MediaRepository(appDatabase: appDb)
        let progressRepo = PlaybackProgressRepository(appDatabase: appDb)
        let runs = AgentPlanRunRepository(database: intel.database)
        let planService = AgentPlanService(
            mediaRepository: mediaRepo,
            progressRepository: progressRepo,
            runs: runs,
            intelligenceStore: intel
        )
        let toolbox = AgentToolbox(
            appDatabase: appDb,
            progressRepository: progressRepo,
            intelligenceStore: intel,
            planService: planService
        )
        try await mediaRepo.upsertAllMedia([
            Media(
                id: "m-dune", title: "沙丘2", year: "2024", type: .movie,
                path: "/NAS/Movies/Dune.Part.Two.2024.2160p.HEVC.mkv",
                posterPath: "/dune.jpg", rating: "8.6", overview: "厄拉科斯的复仇之路", genres: ["科幻", "冒险"],
                tmdbId: 693134
            ),
            Media(
                id: "m-opp", title: "奥本海默", year: "2023", type: .movie,
                path: "/NAS/Movies/Oppenheimer.2023.1080p.mkv",
                posterPath: "/opp.jpg", rating: "8.8", overview: "曼哈顿计划", genres: ["剧情", "历史"],
                tmdbId: 872585
            ),
            Media(
                id: "m-raw", title: "Home.Video.720p", year: "", type: .movie,
                path: "smb://nas/share/Home.Video.720p.mp4"
            ),
        ])
        return Fixture(
            appDb: appDb, intel: intel, mediaRepo: mediaRepo, progressRepo: progressRepo,
            runs: runs, planService: planService, toolbox: toolbox
        )
    }

    private func collect(_ stream: AsyncStream<AgentEvent>) async -> [AgentEvent] {
        var events: [AgentEvent] = []
        for await event in stream { events.append(event) }
        return events
    }

    func testSlashCommandCatalogMatchesFlutter() {
        XCTAssertEqual(AgentSlashCommands.all.map(\.command), ["/find", "/audit", "/recommend", "/rename", "/memory", "/learning", "/clear"])
        XCTAssertEqual(AgentSlashCommands.parse("  /find 诺兰 2024 ")?.argument, "诺兰 2024")
        XCTAssertEqual(AgentSlashCommands.parse("/AUDIT")?.type, .audit)
        XCTAssertNil(AgentSlashCommands.parse("/collection 科幻"))
        XCTAssertEqual(AgentSlashCommands.matchSuggestions("/re").map(\.command), ["/recommend", "/rename"])
        XCTAssertTrue(AgentSlashCommands.matchSuggestions("/find 科幻").isEmpty)
        XCTAssertTrue(AgentSlashCommands.shouldSendImmediately(.audit))
        XCTAssertFalse(AgentSlashCommands.shouldSendImmediately(.find))
    }

    func testRecallUsesCurrentMediaAndExcludesRecallResults() async throws {
        let fixture = try await makeFixture()
        let conversations = fixture.intel.conversations
        let session = try await conversations.createConversation(title: "PRIVATE TITLE")
        try await conversations.appendMessage(AgentConversationMessage(
            conversationId: session.id, role: .assistant, content: "PRIVATE CHAT",
            items: [
                AgentResultItem(title: "PRIVATE OLD TITLE", mediaId: "m-dune", metadata: ["path": "/private"]),
                AgentResultItem(title: "Gone", mediaId: "gone"),
            ]
        ))
        try await conversations.appendMessage(AgentConversationMessage(
            conversationId: session.id, role: .assistant, content: "PRIVATE RECALL",
            items: [AgentResultItem(title: "奥本海默", mediaId: "m-opp")],
            toolTraces: [AgentToolTrace(toolName: "recall_conversations", outputSummary: "回顾历史", durationMs: 1)]
        ))
        let result = await fixture.toolbox.invoke("recall_conversations", arguments: [:])
        XCTAssertTrue(result.success)
        XCTAssertEqual(result.resultItems.map(\.mediaId), ["m-dune"])
        XCTAssertEqual(result.resultItems.first?.title, "沙丘2")
        XCTAssertEqual(result.resultItems.first?.metadata, [:])
        XCTAssertFalse(AgentJson.encode(result.output).contains("PRIVATE"))
        let byDate = await fixture.toolbox.invoke("recall_conversations", arguments: ["query": .string("2024年的电影")])
        XCTAssertEqual(byDate.resultItems.map(\.mediaId), ["m-dune"])
        let path = await fixture.toolbox.invoke("recall_conversations", arguments: ["query": .string("/private")])
        XCTAssertFalse(path.success)
    }

    func testLocalIntentRouting() {
        XCTAssertEqual(AgentLoop.routeLocalIntent("体检我的影视库健康度")?.toolName, "library_overview")
        XCTAssertEqual(AgentLoop.routeLocalIntent("推荐几部高分未看的科幻片")?.toolName, "recommend_media")
        XCTAssertEqual(AgentLoop.routeLocalIntent("查看我的观看记忆与口味")?.toolName, "get_watch_memory")
        let collection = AgentLoop.routeLocalIntent("帮我建一个「诺兰精选」合集")
        XCTAssertEqual(collection?.toolName, "propose_smart_collection")
        XCTAssertEqual(collection?.arguments["collectionName"]?.stringValue, "诺兰精选")
        let deletion = AgentLoop.routeLocalIntent("删除重复的文件")
        XCTAssertEqual(deletion?.arguments["scope"]?.stringValue, "duplicates")
        XCTAssertNotNil(deletion?.customReplyPrefix)
        XCTAssertNil(AgentLoop.routeLocalIntent("今天天气怎么样"))
        XCTAssertEqual(AgentLoop.parseAuditScope("统计一下有多少"), "stats")
    }

    // 已有高分剧情片、无评分录像和正在看的科幻片。新增片目用于区分筛选条件和软偏好。
    private func makeDiscoveryFixture() async throws -> Fixture {
        let fixture = try await makeFixture()
        try await fixture.progressRepo.upsertProgress(
            PlaybackProgress(mediaId: "m-dune", positionMs: 420_000, durationMs: 9_000_000)
        )
        func sciFi(_ id: String, _ title: String, _ rating: String?, _ type: MediaType = .movie) -> Media {
            Media(id: id, title: title, year: "2023", type: type, path: "/NAS/\(id).mkv",
                  rating: rating, genres: ["科幻"])
        }
        try await fixture.mediaRepo.upsertAllMedia([
            sciFi("m-space", "星际穿越", "9.4"),
            sciFi("m-moon", "月球", "8.0"),
            sciFi("m-mars", "火星", "7.9"),
            sciFi("m-unknown", "深空", nil),
            sciFi("s-three", "三体", "9.6", .tv),
        ])
        return fixture
    }

    private func discover(
        _ loop: AgentLoop, _ prompt: String, previousResults: [AgentResultItem] = []
    ) async -> [AgentResultItem] {
        let events = await collect(loop.runTurn(prompt: prompt, previousResults: previousResults))
        guard case .turnComplete(let text, _, let items, let plan)? = events.last else {
            XCTFail("未完成：\(prompt)")
            return []
        }
        XCTAssertFalse(text.isEmpty, prompt)
        XCTAssertNil(plan)
        return items
    }

    func testStarterRecommendationFiltersLibraryAndFavoritesActualSecondCard() async throws {
        let fixture = try await makeDiscoveryFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        let cards = await discover(loop, "推荐几部高分未看的科幻片")
        XCTAssertEqual(cards.map(\.mediaId), ["m-space", "m-moon"])

        let events = await collect(loop.runTurn(prompt: "收藏第二部", previousResults: cards))
        guard case .turnComplete(_, let traces, let saved, _)? = events.last else {
            return XCTFail("未完成收藏")
        }
        XCTAssertEqual(traces.map(\.toolName), ["toggle_favorite"])
        XCTAssertEqual(saved.map(\.mediaId), ["m-moon"])
        let moon = try await fixture.mediaRepo.findById("m-moon")
        let space = try await fixture.mediaRepo.findById("m-space")
        XCTAssertEqual(moon?.isFavorite, true)
        XCTAssertEqual(space?.isFavorite, false)
    }

    func testRefinementFiltersOnlyThePreviousCardsAndNeverFallsBackToAllMedia() async throws {
        let fixture = try await makeDiscoveryFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        let cards = await discover(loop, "推荐几部高分未看的科幻片")
        let prompt = "只保留9分以上的"
        let refined = await discover(loop, prompt, previousResults: cards)
        XCTAssertEqual(refined.map(\.mediaId), ["m-space"])
        let noContext = await discover(loop, prompt)
        XCTAssertTrue(noContext.isEmpty)
    }

    func testRecommendationsRespectCountAndDoNotFillWithUnrelatedMovies() async throws {
        let fixture = try await makeDiscoveryFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        let one = await discover(loop, "推荐一部高分未看的科幻片")
        XCTAssertEqual(one.map(\.mediaId), ["m-space"])
        let none = await discover(loop, "推荐几部高分未看的恐怖片")
        XCTAssertTrue(none.isEmpty)
        let choice = await discover(loop, "我想看一部9分以上的科幻电影")
        XCTAssertEqual(choice.map(\.mediaId), ["m-space"])
        let excluded = await discover(loop, "推荐高分未看的电影，不要科幻片。")
        XCTAssertEqual(excluded.map(\.mediaId), ["m-opp"])
    }

    func testEpisodeProgressExcludesParentFromUnwatchedDiscovery() async throws {
        let fixture = try await makeDiscoveryFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox)
        let query = "找没看过的科幻剧集"
        let before = await discover(loop, query)
        XCTAssertEqual(before.map(\.mediaId), ["s-three"])
        try await EpisodeRepository(appDatabase: fixture.appDb).upsertEpisodes([
            Episode(id: "e-three", showId: "s-three", seasonNumber: 1, episodeNumber: 1, path: "/three.mkv")
        ])
        try await fixture.progressRepo.upsertProgress(
            PlaybackProgress(mediaId: "e-three", positionMs: 45_000, durationMs: 3_000_000)
        )
        let after = await discover(loop, query)
        let recommendations = await discover(loop, "推荐未看的科幻剧集")
        XCTAssertTrue(after.isEmpty)
        XCTAssertTrue(recommendations.isEmpty)
    }

    func testNaturalSearchCombinesFiltersWithoutImposingRatingOnOrdinarySearch() async throws {
        let fixture = try await makeDiscoveryFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        let movies = await discover(loop, "找没看过的科幻电影")
        XCTAssertEqual(Set(movies.compactMap(\.mediaId)), ["m-space", "m-moon", "m-mars", "m-unknown"])
        for prompt in ["帮我找沙丘", "/find 沙丘"] {
            let cards = await discover(loop, prompt)
            XCTAssertEqual(cards.map(\.mediaId), ["m-dune"], prompt)
        }
    }

    func testSearchPersonalizesRelevanceBeforeLimitAndPreservesExplicitRatingSort() async throws {
        let fixture = try await makeFixture()
        let baseline = await fixture.toolbox.invoke("search_library", arguments: ["limit": .int(1)])
        XCTAssertEqual(baseline.resultItems.map(\.mediaId), ["m-raw"])
        XCTAssertNil(baseline.output["personalized"])
        try await fixture.toolbox.memoryStore.save(key: "观影偏好", content: "喜欢科幻")
        try await fixture.toolbox.memoryStore.save(key: "排除剧情", content: "不喜欢剧情")

        let relevance = await fixture.toolbox.invoke("search_library", arguments: ["sortBy": .string("relevance"), "limit": .int(1)])
        XCTAssertEqual(relevance.resultItems.map(\.mediaId), ["m-dune"])
        XCTAssertEqual(relevance.output["personalized"], .bool(true))
        let all = await fixture.toolbox.invoke("search_library", arguments: [:])
        XCTAssertEqual(all.resultItems.map(\.mediaId), ["m-dune", "m-raw", "m-opp"])

        let rating = await fixture.toolbox.invoke("search_library", arguments: ["sortBy": .string("rating"), "limit": .int(1)])
        XCTAssertEqual(rating.resultItems.map(\.mediaId), ["m-opp"])
        XCTAssertNil(rating.output["personalized"])
    }

    func testSlashDiscoveryRetainsFiltersAndLiteralTitles() async throws {
        let fixture = try await makeDiscoveryFixture()
        try await fixture.mediaRepo.upsertAllMedia([
            Media(id: "m-search", title: "搜索", type: .movie, path: "/search.mkv"),
        ])
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        let literal = await discover(loop, "/find 搜索")
        XCTAssertEqual(literal.map(\.mediaId), ["m-search"])
        let movies = await discover(loop, "/find 没看过的科幻电影")
        XCTAssertEqual(Set(movies.compactMap(\.mediaId)), ["m-space", "m-moon", "m-mars", "m-unknown"])
        let picks = await discover(loop, "/recommend 高分未看的科幻片")
        XCTAssertEqual(picks.map(\.mediaId), ["m-space", "m-moon"])
    }

    func testAuditSlashCommandEmitsUnifiedEventStream() async throws {
        let fixture = try await makeFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        XCTAssertEqual(loop.modeLabel, "本地模式")

        let events = await collect(loop.runTurn(prompt: "/audit"))
        var sawStart = false
        var sawResult = false
        var finalText = ""
        var traces: [AgentToolTrace] = []
        var items: [AgentResultItem] = []
        for event in events {
            switch event {
            case .toolCallStart(_, let toolName, let displayName, _):
                sawStart = true
                XCTAssertEqual(toolName, "library_overview")
                XCTAssertEqual(displayName, "媒体库体检与统计")
            case .toolCallResult(_, _, _, let success, _, _, _):
                sawResult = success
            case .turnComplete(let text, let toolTraces, let resultItems, let plan):
                finalText = text
                traces = toolTraces
                items = resultItems
                XCTAssertNil(plan)
            default:
                break
            }
        }
        XCTAssertTrue(sawStart && sawResult)
        XCTAssertTrue(finalText.contains("媒体库只读体检完成（共检查 3 项）"))
        XCTAssertEqual(traces.count, 1)
        // 远程来源无法做可达性检查，应带「无法检查」证据标签
        XCTAssertTrue(items.contains { $0.mediaId == "m-raw" || $0.evidenceLevel != .info })
    }

    func testFreeTextWithoutModelReportsNotConfiguredOrNotEntitled() async throws {
        let fixture = try await makeFixture()
        let locked = await collect(AgentLoop(toolbox: fixture.toolbox, isEntitled: false).runTurn(prompt: "今天天气怎么样"))
        guard case .error(_, _, let lockedKind)? = locked.last else { return XCTFail("应返回错误事件") }
        XCTAssertEqual(lockedKind, .notEntitled)

        let offline = await collect(AgentLoop(toolbox: fixture.toolbox, isEntitled: true).runTurn(prompt: "今天天气怎么样"))
        guard case .error(_, let isMissingKey, let offlineKind)? = offline.last else { return XCTFail("应返回错误事件") }
        XCTAssertEqual(offlineKind, .notConfigured)
        XCTAssertTrue(isMissingKey)
    }

    func testRenameDryRunPlanApprovalNeverWritesLibrary() async throws {
        let fixture = try await makeFixture()
        let events = await collect(AgentLoop(toolbox: fixture.toolbox).runTurn(prompt: "/rename"))
        var proposed: AgentPlan?
        for event in events {
            if case .planProposal(let plan) = event { proposed = plan }
        }
        let plan = try XCTUnwrap(proposed)
        XCTAssertEqual(plan.operation, .namingDryRun)
        XCTAssertEqual(plan.title, "命名规范 dry-run")
        // 未匹配身份的条目被拦截，不进入计划
        XCTAssertEqual(Set(plan.preview.compactMap(\.mediaId)), ["m-dune", "m-opp"])
        XCTAssertTrue(plan.preview.contains { $0.detail.contains("→ 沙丘2 (2024).mkv") })

        // 确认前排除一条
        let excluded = try await fixture.planService.excludeFromPlan(plan.id, mediaId: "m-opp")
        XCTAssertEqual(excluded.plan.preview.compactMap(\.mediaId), ["m-dune"])

        let confirmed = try await fixture.planService.confirm(plan.id)
        XCTAssertEqual(confirmed.status, .confirmed)
        let executed = try await fixture.planService.execute(plan.id)
        XCTAssertEqual(executed.status, .succeeded)
        XCTAssertTrue(executed.resultSummary?.contains("将改名 1 项") == true)
        XCTAssertTrue(executed.resultSummary?.contains("已排除 1 项") == true)
        XCTAssertFalse(executed.operation.canUndo)

        // dry-run 不改动媒体库
        let untouched = try await fixture.mediaRepo.findById("m-dune")
        XCTAssertEqual(untouched?.path, "/NAS/Movies/Dune.Part.Two.2024.2160p.HEVC.mkv")
        XCTAssertEqual(untouched?.title, "沙丘2")
    }

    func testSmartCollectionPlanExecuteUndoAndCancel() async throws {
        let fixture = try await makeFixture()
        let outcome = await fixture.toolbox.invoke(
            "propose_smart_collection",
            arguments: ["collectionName": .string("科幻精选"), "query": .string("科幻")]
        )
        let plan = try XCTUnwrap(outcome.plan)
        XCTAssertEqual(plan.preview.compactMap(\.mediaId), ["m-dune"])
        let created = try await fixture.runs.getById(plan.id)
        XCTAssertEqual(created?.status, .planned)

        _ = try await fixture.planService.confirm(plan.id)
        let executed = try await fixture.planService.execute(plan.id)
        XCTAssertEqual(executed.status, .succeeded)
        let collections = try await fixture.intel.smartCollections.fetchAll()
        XCTAssertEqual(collections.first?.name, "科幻精选")
        XCTAssertEqual(collections.first?.mediaIds, ["m-dune"])

        let undone = try await fixture.planService.undo(plan.id)
        XCTAssertEqual(undone.status, .undone)
        let remaining = try await fixture.intel.smartCollections.fetchAll()
        XCTAssertTrue(remaining.isEmpty)

        // 取消另一份待审批计划
        let second = try await fixture.planService.plan(.smartCollection, query: "剧情", collectionName: "剧情片")
        let cancelled = try await fixture.planService.cancel(second.id)
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertEqual(cancelled.resultSummary, "计划已取消，未执行任何操作。")
    }

    func testConversationStorePersistsTracesItemsAndPlanLink() async throws {
        let fixture = try await makeFixture()
        let store = AgentConversationStore(store: fixture.intel)
        let conversation = try await store.create(id: "conversation-1", title: "体检")
        try await store.appendMessage(conversationId: conversation.id, id: "message-1", role: .user, content: "/audit")
        try await store.appendMessage(
            conversationId: conversation.id,
            id: "message-2",
            role: .assistant,
            content: "完成",
            toolTraces: [AgentToolTrace(id: "call-1", toolName: "library_overview", outputSummary: "体检 3 项", durationMs: 12)],
            resultItems: [
                AgentResultItem(
                    action: .playAt, mediaId: "m-dune", title: "沙丘2", subtitle: "继续播放",
                    category: "继续观看", evidence: .candidate, posterPath: "/dune.jpg", startMs: 90_000
                ),
            ],
            planId: "plan-1",
            status: .cancelled
        )
        let messages = try await store.listMessages(conversation.id)
        XCTAssertEqual(messages.map(\.id), ["message-1", "message-2"])
        let reply = try XCTUnwrap(messages.last)
        XCTAssertEqual(reply.runId, "plan-1")
        XCTAssertEqual(reply.status, .cancelled)
        XCTAssertEqual(reply.toolTraces.first?.id, "call-1")
        let item = try XCTUnwrap(reply.items.first)
        XCTAssertTrue(item.isPlayable)
        XCTAssertEqual(item.startMs, 90_000)
        XCTAssertEqual(item.evidenceLevel, .candidate)
        XCTAssertEqual(item.posterPath, "/dune.jpg")

        try await store.rename(conversation.id, title: "媒体库体检")
        let renamed = try await store.list()
        XCTAssertEqual(renamed.first?.title, "媒体库体检")
        try await store.deleteById(conversation.id)
        let afterDelete = try await store.list()
        XCTAssertTrue(afterDelete.isEmpty)
        let orphanMessages = try await store.listMessages(conversation.id)
        XCTAssertTrue(orphanMessages.isEmpty)
    }

    // MARK: 在线 ReAct：流式工具调用 → 工具结果回传 → 流式最终回答

    private final class ScriptedSseTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [String]
        private(set) var requests: [[String: Any]] = []

        init(_ bodies: [String]) {
            self.bodies = bodies
        }

        func send(_ request: URLRequest) async throws -> HTTPResponseData {
            let next = record(request)
            return HTTPResponseData(statusCode: 200, headers: ["Content-Type": "text/event-stream"], body: Data(next.utf8))
        }

        private func record(_ request: URLRequest) -> String {
            lock.withLock {
                if let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    requests.append(json)
                }
                return bodies.isEmpty ? "data: [DONE]\n\n" : bodies.removeFirst()
            }
        }
    }

    func testRemoteRecommendationPreservesUserFiltersMissingFromModelToolCall() async throws {
        let fixture = try await makeDiscoveryFixture()
        let first = #"""
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"pick","type":"function","function":{"name":"recommend_media","arguments":"{\"preference\":\"科幻\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """#
        let second = """
        data: {"choices":[{"delta":{"content":"请查看推荐。"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let transport = ScriptedSseTransport([first, second])
        let client = OpenAICompatibleLlmClient(apiKey: "sk-test-key-000000000000", transport: transport)
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client)
        let cards = await discover(loop, "推荐几部高分未看的科幻片")
        let expected = ["m-space", "m-moon"]
        XCTAssertEqual(cards.compactMap(\.mediaId), expected)
        XCTAssertEqual(transport.requests.count, 2)
        let messages = try XCTUnwrap(transport.requests.last?["messages"] as? [[String: Any]])
        let tool = try XCTUnwrap(messages.first { ($0["role"] as? String) == "tool" })
        XCTAssertEqual(tool["tool_call_id"] as? String, "pick")
        let content = try XCTUnwrap(tool["content"] as? String)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
        let picks = try XCTUnwrap(payload["recommendations"] as? [[String: Any]])
        XCTAssertEqual(picks.compactMap { $0["id"] as? String }, expected)
    }

    private actor FilterReviewClient: LlmClient {
        let providerId = "test"
        let modelName = "test"
        var toolBatches: [[LlmToolCall]]
        private(set) var reviewRequests: [LlmRequest] = []
        private(set) var toolRequests: [LlmRequest] = []

        init(_ toolBatches: [[LlmToolCall]]) { self.toolBatches = toolBatches }

        func complete(_ request: LlmRequest) async throws -> LlmResponse {
            if request.tools.isEmpty {
                reviewRequests.append(request)
                return LlmResponse(text: #"{"genre":"剧情","minRating":9,"unwatchedOnly":true,"maxYear":2024}"#)
            }
            toolRequests.append(request)
            guard !toolBatches.isEmpty else { return LlmResponse(text: "已找到候选影片。") }
            return LlmResponse(text: "", toolCalls: toolBatches.removeFirst())
        }
    }

    func testRemoteFilterReviewOnlyFillsAgreedConditionsOnFirstSearch() async throws {
        let fixture = try await makeDiscoveryFixture()
        let first = LlmToolCall(name: "search_library", argumentsJson: #"{"genre":"科幻","mediaType":"movie"}"#)
        let fallback = LlmToolCall(name: "search_library", argumentsJson: #"{"genre":"科幻"}"#)
        let client = FilterReviewClient([[first], [fallback]])
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client)
        let events = await collect(loop.runTurn(prompt: "接着找9分以上的", history: [
            AgentModelContextMessage(isModel: false, content: "推荐没看过的科幻电影"),
        ]))
        guard case .turnComplete(_, let traces, _, _)? = events.last else { return XCTFail("未完成搜索") }
        XCTAssertEqual(traces.count, 2)
        let firstArgs = AgentJson.decodeObject(try XCTUnwrap(traces.first?.argumentsJson))
        XCTAssertEqual(firstArgs["genre"], .string("科幻"))
        XCTAssertEqual(firstArgs["minRating"]?.stringValue.flatMap(Double.init), 9)
        XCTAssertEqual(firstArgs["unwatchedOnly"], .bool(true))
        XCTAssertNil(firstArgs["maxYear"])
        XCTAssertEqual(AgentJson.decodeObject(traces.last?.argumentsJson), ["genre": .string("科幻")])
        let reviews = await client.reviewRequests
        XCTAssertEqual(reviews.count, 1)
        XCTAssertTrue(reviews.first?.messages.last?.text.contains("推荐没看过的科幻电影\n接着找9分以上的") == true)
    }

    func testRemoteFilterReviewSkipsMultipleSearchesAndTheirFallback() async throws {
        let fixture = try await makeDiscoveryFixture()
        let scifi = LlmToolCall(name: "search_library", argumentsJson: #"{"genre":"科幻"}"#)
        let history = LlmToolCall(name: "search_library", argumentsJson: #"{"genre":"历史"}"#)
        let fallback = LlmToolCall(name: "search_library", argumentsJson: #"{"genre":"科幻","mediaType":"movie"}"#)
        let client = FilterReviewClient([[scifi, history], [fallback]])
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client)
        let events = await collect(loop.runTurn(prompt: "找9分以上的电影"))
        guard case .turnComplete(_, let traces, _, _)? = events.last else { return XCTFail("未完成搜索") }
        XCTAssertEqual(traces.count, 3)
        XCTAssertTrue(traces.allSatisfy { AgentJson.decodeObject($0.argumentsJson)["minRating"] == nil })
        let reviews = await client.reviewRequests
        XCTAssertTrue(reviews.isEmpty)
    }

    func testRemoteSearchChecksFiltersAgainstEachActivePlanStep() async throws {
        let fixture = try await makeDiscoveryFixture()
        func plan(_ current: Int) -> LlmToolCall {
            LlmToolCall(name: "update_task_plan", argumentsJson: AgentJson.encode([
                "steps": .array([.string("搜索科幻电影"), .string("搜索喜剧电影")]),
                "current": .int(current), "reason": .string("按用户要求分组搜索"),
            ]))
        }
        let first = LlmToolCall(id: "scifi", name: "search_library", argumentsJson: #"{"mediaType":"movie","minRating":9,"maxYear":2023}"#)
        let second = LlmToolCall(id: "comedy", name: "recommend_media", argumentsJson: #"{"minYear":2020,"minRating":8}"#)
        let client = FilterReviewClient([[plan(1)], [first], [plan(2)], [second]])
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client)
        let events = await collect(loop.runTurn(prompt: "帮我找科幻电影和喜剧电影各一组，2023 也可以", history: [
            AgentModelContextMessage(isModel: false, content: "之前提到 2020"),
        ]))
        guard case .turnComplete(_, let traces, _, _)? = events.last else { return XCTFail("未完成搜索") }
        let checked = traces.filter { AgentFilterReview.discovery.contains($0.toolName) }
        XCTAssertEqual(checked.count, 2)
        let firstArgs = AgentJson.decodeObject(try XCTUnwrap(checked.first?.argumentsJson))
        let secondArgs = AgentJson.decodeObject(try XCTUnwrap(checked.last?.argumentsJson))
        XCTAssertEqual(firstArgs["genre"], .string("科幻"))
        XCTAssertNil(firstArgs["minRating"])
        XCTAssertEqual(firstArgs["maxYear"]?.intValue, 2023)
        XCTAssertEqual(secondArgs["genre"], .string("喜剧"))
        XCTAssertNil(secondArgs["minRating"])
        XCTAssertEqual(secondArgs["minYear"]?.intValue, 2020)
        let reviews = await client.reviewRequests
        XCTAssertTrue(reviews.isEmpty)
        let requests = await client.toolRequests
        let messages = try XCTUnwrap(requests.last?.messages)
        XCTAssertTrue(messages.flatMap(\.toolCalls).contains(second))
        let reply = try XCTUnwrap(messages.first { $0.toolCallId == second.id })
        XCTAssertEqual(AgentJson.decodeObject(reply.text)["appliedFilters"]?.objectValue, secondArgs)
    }

    func testRemoteReactLoopStreamsToolCallsAndFinalAnswer() async throws {
        let fixture = try await makeFixture()
        let first = """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_abc","type":"function","function":{"name":"search_library","arguments":"{\\"que"}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ry\\":\\"沙丘\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """
        let second = """
        data: {"choices":[{"delta":{"content":"库里有《沙丘2》，!"}}]}

        data: {"choices":[{"delta":{"content":"[假海报](https://example.com/cover"}}]}

        data: {"choices":[{"delta":{"content":"(fake).jpg)"}}]}

        data: {"choices":[{"delta":{"content":"点击海报查看。"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let transport = ScriptedSseTransport([first, second])
        let client = OpenAICompatibleLlmClient(apiKey: "sk-test-key-000000000000", transport: transport)
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client, modeLabel: "OpenAI · gpt-4o-mini")
        XCTAssertTrue(loop.hasApiKey)

        let events = await collect(
            loop.runTurn(prompt: "有沙丘吗", history: [AgentModelContextMessage(isModel: false, content: "你好")])
        )
        var deltas = ""
        var completion: (text: String, traces: [AgentToolTrace], items: [AgentResultItem])?
        for event in events {
            switch event {
            case .textDelta(let delta): deltas += delta
            case .turnComplete(let text, let traces, let items, _): completion = (text, traces, items)
            case .error(let message, _, _): XCTFail("不应出错：\(message)")
            default: break
            }
        }
        let done = try XCTUnwrap(completion)
        XCTAssertEqual(deltas, "库里有《沙丘2》，点击海报查看。")
        XCTAssertEqual(done.text, deltas)
        XCTAssertEqual(done.traces.map(\.toolName), ["search_library"])
        XCTAssertEqual(done.items.map(\.mediaId), ["m-dune"])

        // 第二轮请求必须携带助手的 tool_calls 与对应的 tool 结果消息
        XCTAssertEqual(transport.requests.count, 2)
        let followUp = try XCTUnwrap(transport.requests.last?["messages"] as? [[String: Any]])
        let assistant = try XCTUnwrap(followUp.first { ($0["tool_calls"] as? [[String: Any]])?.isEmpty == false })
        let toolCallId = ((assistant["tool_calls"] as? [[String: Any]])?.first?["id"]) as? String
        XCTAssertEqual(toolCallId, "call_abc")
        let toolMessage = try XCTUnwrap(followUp.first { ($0["role"] as? String) == "tool" })
        XCTAssertEqual(toolMessage["tool_call_id"] as? String, "call_abc")
        XCTAssertTrue((toolMessage["content"] as? String)?.contains("\"count\":1") == true)
    }

    func testRemoteImageOnlyCompletionFallsBackToRealCardTitle() async throws {
        struct ImageCompletionClient: LlmClient {
            let providerId = "test"
            let modelName = "test"

            func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
                if request.messages.contains(where: { $0.role == .tool }) {
                    throw LlmClientError.invalidResponse("stream unavailable")
                }
                let call = LlmToolCall(name: "search_library", argumentsJson: #"{"query":"沙丘"}"#)
                return AsyncThrowingStream { continuation in
                    continuation.yield(.toolCall(call))
                    continuation.finish()
                }
            }

            func complete(_ request: LlmRequest) async throws -> LlmResponse {
                LlmResponse(text: "![虚构海报](https://example.com/cover.jpg)")
            }
        }
        let fixture = try await makeFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: ImageCompletionClient())
        let events = await collect(loop.runTurn(prompt: "请展示沙丘的卡片"))
        guard case .turnComplete(let text, _, let cards, _)? = events.last else { return XCTFail("未完成搜索") }
        XCTAssertEqual(cards.map(\.mediaId), ["m-dune"])
        XCTAssertEqual(text, "找到影片：沙丘2。")
        let streamed = events.compactMap { event -> String? in
            if case .textDelta(let text) = event { return text }
            return nil
        }.joined()
        XCTAssertEqual(streamed, text)
    }

    func testAuthFailureMapsToAuthErrorKind() async throws {
        final class UnauthorizedTransport: HTTPTransport, Sendable {
            func send(_ request: URLRequest) async throws -> HTTPResponseData {
                HTTPResponseData(statusCode: 401, body: Data(#"{"error":{"message":"Incorrect API key sk-test-key-000000000000"}}"#.utf8))
            }
        }
        let fixture = try await makeFixture()
        let client = OpenAICompatibleLlmClient(apiKey: "sk-test-key-000000000000", transport: UnauthorizedTransport())
        let events = await collect(AgentLoop(toolbox: fixture.toolbox, llmClient: client).runTurn(prompt: "随便聊聊"))
        guard case .error(let message, _, let kind)? = events.last else { return XCTFail("应返回错误事件") }
        XCTAssertEqual(kind, .auth)
        XCTAssertFalse(message.contains("sk-test-key"))
    }

    func testAnthropicAndGeminiSerializeToolRoundTrip() throws {
        let call = LlmToolCall(id: "toolu_1", name: "search_library", argumentsJson: #"{"query":"沙丘"}"#, thoughtSignature: "sig-1")
        let messages = [
            LlmMessage(role: .system, text: "sys"),
            LlmMessage(role: .user, text: "有沙丘吗"),
            LlmMessage(role: .assistant, text: "", toolCalls: [call]),
            LlmMessage(role: .tool, text: #"{"count":1}"#, toolCallId: "toolu_1", toolName: "search_library"),
        ]

        let anthropic = AnthropicLlmClient.encodeMessages(messages)
        XCTAssertEqual(anthropic.count, 3)
        let toolUse = try XCTUnwrap((anthropic[1]["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(toolUse["type"] as? String, "tool_use")
        XCTAssertEqual((toolUse["input"] as? [String: Any])?["query"] as? String, "沙丘")
        let toolResult = try XCTUnwrap((anthropic[2]["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(toolResult["tool_use_id"] as? String, "toolu_1")
        XCTAssertEqual(anthropic[2]["role"] as? String, "user")

        let gemini = GeminiLlmClient.encodeContents(messages)
        XCTAssertEqual(gemini.count, 3)
        let callPart = try XCTUnwrap((gemini[1]["parts"] as? [[String: Any]])?.first)
        XCTAssertEqual((callPart["functionCall"] as? [String: Any])?["name"] as? String, "search_library")
        XCTAssertEqual(callPart["thoughtSignature"] as? String, "sig-1")
        let responsePart = try XCTUnwrap((gemini[2]["parts"] as? [[String: Any]])?.first)
        let functionResponse = try XCTUnwrap(responsePart["functionResponse"] as? [String: Any])
        XCTAssertEqual(functionResponse["name"] as? String, "search_library")
        XCTAssertEqual((functionResponse["response"] as? [String: Any])?["count"] as? Int, 1)
    }

    func testPlayMediaAndToggleFavoriteTools() async throws {
        let fixture = try await makeFixture()
        try await fixture.progressRepo.upsertProgress(
            PlaybackProgress(mediaId: "m-dune", positionMs: 420_000, durationMs: 9_000_000)
        )

        let playOut = await fixture.toolbox.invoke("play_media", arguments: ["query": .string("沙丘2")])
        XCTAssertTrue(playOut.success)
        XCTAssertEqual(playOut.resultItems.first?.mediaId, "m-dune")
        XCTAssertEqual(playOut.resultItems.first?.startMs, 420_000)
        XCTAssertEqual(playOut.resultItems.first?.metadata["autoPlay"], "true")
        XCTAssertTrue(playOut.resultItems.first?.isPlayable == true)

        let favOn = await fixture.toolbox.invoke("toggle_favorite", arguments: ["query": .string("沙丘2")])
        XCTAssertTrue(favOn.success)
        XCTAssertEqual(favOn.output["isFavorite"]?.boolValue, true)
        let savedOn = try await fixture.mediaRepo.findById("m-dune")
        XCTAssertEqual(savedOn?.isFavorite, true)

        let favOff = await fixture.toolbox.invoke(
            "toggle_favorite",
            arguments: ["mediaId": .string("m-dune"), "favorite": .bool(false)]
        )
        XCTAssertTrue(favOff.success)
        XCTAssertEqual(favOff.output["isFavorite"]?.boolValue, false)
        let savedOff = try await fixture.mediaRepo.findById("m-dune")
        XCTAssertEqual(savedOff?.isFavorite, false)
    }

    func testListSourcesNeverLeaksSecretsAndFiltersSearchLibrary() async throws {
        let fixture = try await makeFixture()
        var cfg = AppConfig()
        cfg.smbHost = "192.168.1.10"
        cfg.smbPassword = "super-secret-smb-pass"
        cfg.openlistUrl = "https://alist.example.com"
        cfg.openlistPassword = "secret-openlist-token"
        cfg.resourceSources = [
            ResourceSource(
                name: "家里 NAS",
                type: .webdav,
                endpoint: "https://user:rawpass123@dav.example.com/media",
                username: "alice",
                password: "rawpass123"
            ),
        ]

        let frozenCfg = cfg
        let toolboxWithConfig = AgentToolbox(
            appDatabase: fixture.appDb,
            progressRepository: fixture.progressRepo,
            intelligenceStore: fixture.intel,
            planService: fixture.planService,
            episodeRepository: EpisodeRepository(appDatabase: fixture.appDb),
            configProvider: { frozenCfg }
        )

        let sourcesOut = await toolboxWithConfig.invoke("list_sources", arguments: [:])
        XCTAssertTrue(sourcesOut.success)
        XCTAssertGreaterThanOrEqual(sourcesOut.output["count"]?.intValue ?? 0, 3)
        let encoded = String(data: try JSONEncoder().encode(sourcesOut.output), encoding: .utf8) ?? ""
        XCTAssertFalse(encoded.contains("super-secret-smb-pass"))
        XCTAssertFalse(encoded.contains("secret-openlist-token"))
        XCTAssertFalse(encoded.contains("rawpass123"))

        try await fixture.mediaRepo.setFavorite(id: "m-dune", isFavorite: true)
        let favMovies = await toolboxWithConfig.invoke(
            "search_library",
            arguments: ["favoritesOnly": .bool(true), "mediaType": .string("movie")]
        )
        XCTAssertTrue(favMovies.success)
        XCTAssertEqual(favMovies.resultItems.map(\.mediaId), ["m-dune"])

        let favTv = await toolboxWithConfig.invoke(
            "search_library",
            arguments: ["favoritesOnly": .bool(true), "mediaType": .string("tv")]
        )
        XCTAssertTrue(favTv.success)
        XCTAssertTrue(favTv.resultItems.isEmpty)
    }

    func testUpgradedLocalIntentAndEmbeddedLlamaRouting() {
        XCTAssertEqual(AgentLoop.routeLocalIntent("查看已接入片源")?.toolName, "list_sources")
        XCTAssertEqual(AgentLoop.routeLocalIntent("收藏《沙丘2》")?.toolName, "toggle_favorite")
        XCTAssertEqual(AgentLoop.routeLocalIntent("播放沙丘2")?.toolName, "play_media")
        XCTAssertEqual(AgentLoop.routeLocalIntent("把你的名字加入收藏")?.arguments["query"]?.stringValue, "你的名字")
        XCTAssertEqual(AgentLoop.routeLocalIntent("播放《收藏》")?.toolName, "play_media")
        for prompt in ["不要收藏《沙丘2》", "收藏《沙丘2》了吗？"] {
            XCTAssertNotEqual(AgentLoop.routeLocalIntent(prompt)?.toolName, "toggle_favorite")
        }

        let declarations = ["list_sources", "toggle_favorite", "play_media", "propose_smart_collection"].map {
            LlmToolDeclaration(name: $0, description: $0, parametersJsonSchema: [:])
        }

        let llamaSrc = EmbeddedLlamaLlmClient.routeLocalToolCall(
            messages: [LlmMessage(role: .user, text: "查看已接入片源")],
            tools: declarations
        )
        XCTAssertEqual(llamaSrc?.name, "list_sources")

        let llamaFav = EmbeddedLlamaLlmClient.routeLocalToolCall(
            messages: [LlmMessage(role: .user, text: "收藏 沙丘2")],
            tools: declarations
        )
        XCTAssertEqual(llamaFav?.name, "toggle_favorite")

        let llamaPlay = EmbeddedLlamaLlmClient.routeLocalToolCall(
            messages: [LlmMessage(role: .user, text: "继续播放 沙丘2")],
            tools: declarations
        )
        XCTAssertEqual(llamaPlay?.name, "play_media")

        let llamaCol = EmbeddedLlamaLlmClient.routeLocalToolCall(
            messages: [LlmMessage(role: .user, text: "帮我建一个「赛博朋克精选」合集")],
            tools: declarations
        )
        XCTAssertEqual(llamaCol?.name, "propose_smart_collection")
        XCTAssertTrue(llamaCol?.argumentsJson.contains("赛博朋克精选") == true)
    }

    func testFollowUpAmbiguousFavoriteReturnsCandidatesOnceAndVerifiesById() async throws {
        let fixture = try await makeFixture()
        try await fixture.mediaRepo.upsertAllMedia([
            Media(id: "m-dune-prequel", title: "沙丘前传", year: "2025", type: .movie, path: "/dune-prequel.mkv"),
        ])
        func sseCall(_ id: String, _ query: String) -> String {
            #"""
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"\#(id)","type":"function","function":{"name":"toggle_favorite","arguments":"{\"query\":\"\#(query)\",\"favorite\":true}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """#
        }
        let transport = ScriptedSseTransport([
            sseCall("a", "沙丘2"),
            sseCall("b", "沙丘"),
            sseCall("c", "沙丘"),
        ])
        let client = OpenAICompatibleLlmClient(apiKey: "test", transport: transport)
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client)
        let events = await collect(loop.runTurn(
            prompt: "按顺序收藏刚才的两部",
            history: [AgentModelContextMessage(isModel: true, content: "沙丘2、沙丘前传")]
        ))
        guard case .turnComplete(_, let traces, let cards, _)? = events.last else { return XCTFail() }
        XCTAssertEqual(transport.requests.count, 3)
        let bodies = try transport.requests.map { String(data: try JSONSerialization.data(withJSONObject: $0), encoding: .utf8) ?? "" }
        XCTAssertTrue(bodies[1].contains("verified"))
        XCTAssertTrue(bodies[2].contains("candidates"))
        XCTAssertEqual(traces[1].toolName, "get_media_detail")
        XCTAssertEqual(traces.map(\.succeeded), [true, true, false, false])
        let savedDune = try await fixture.mediaRepo.findById("m-dune")
        let savedPrequel = try await fixture.mediaRepo.findById("m-dune-prequel")
        XCTAssertEqual(savedDune?.isFavorite, true)
        XCTAssertEqual(savedPrequel?.isFavorite, false)
        XCTAssertEqual(cards.count, 2)
    }

    func testAmbiguousActionWaitsForUserAndChangesOnlySelectedMovie() async throws {
        let fixture = try await makeFixture()
        try await fixture.mediaRepo.upsertAllMedia([
            Media(id: "other", title: "沙丘2", year: "1984", type: .movie, path: "/other.mkv")
        ])
        let loop = AgentLoop(toolbox: fixture.toolbox)
        let events = await collect(loop.runTurn(prompt: "收藏《沙丘2》"))
        guard case .turnComplete(let reply, let traces, let cards, _)? = events.last else { return XCTFail() }
        XCTAssertEqual(Set(cards.compactMap(\.mediaId)), ["other", "m-dune"])
        XCTAssertEqual(traces.map(\.succeeded), [false])
        XCTAssertTrue(reply.contains("收藏第二部"))

        let body = #"""
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"play_media","arguments":"{\"query\":\"沙丘\"}"}},{"index":1,"id":"b","type":"function","function":{"name":"toggle_favorite","arguments":"{\"mediaId\":\"m-dune\",\"favorite\":true}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """#
        let transport = ScriptedSseTransport([body])
        let client = OpenAICompatibleLlmClient(apiKey: "test", transport: transport)
        let online = AgentLoop(toolbox: fixture.toolbox, llmClient: client)
        let streamed = await collect(online.runTurn(prompt: "播放沙丘"))
        guard case .turnComplete(_, let calls, let candidates, _)? = streamed.last else { return XCTFail() }
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(calls.map(\.toolName), ["play_media"])
        XCTAssertEqual(candidates.count, 2)
        XCTAssertFalse(candidates.contains { $0.metadata["autoPlay"] == "true" })
        for id in cards.compactMap(\.mediaId) {
            let media = try await fixture.mediaRepo.findById(id)
            XCTAssertEqual(media?.isFavorite, false)
        }
        let selected = await collect(loop.runTurn(prompt: "收藏第二部", previousResults: cards))
        guard case .turnComplete(_, let saved, _, _)? = selected.last else { return XCTFail() }
        XCTAssertEqual(saved.map(\.succeeded), [true])
        for (index, id) in cards.compactMap(\.mediaId).enumerated() {
            let media = try await fixture.mediaRepo.findById(id)
            XCTAssertEqual(media?.isFavorite, index == 1)
        }
    }

    func testExplicitEpisodeAndSceneMustNeverFallBackToAnotherTarget() async throws {
        let fixture = try await makeFixture()
        let repo = EpisodeRepository(appDatabase: fixture.appDb)
        try await fixture.mediaRepo.upsertAllMedia([
            Media(id: "series", title: "你的剧", year: "2023", type: .tv, path: "/series")
        ])
        try await repo.upsertEpisodes([
            Episode(id: "s1", showId: "series", seasonNumber: 1, episodeNumber: 2, path: "/s1.mkv"),
            Episode(id: "s2", showId: "series", seasonNumber: 2, episodeNumber: 2, path: "/s2.mkv")
        ])
        try await fixture.progressRepo.upsertProgress(
            PlaybackProgress(mediaId: "s2", positionMs: 87000, durationMs: 600000)
        )
        let loop = AgentLoop(toolbox: AgentToolbox(
            appDatabase: fixture.appDb, progressRepository: fixture.progressRepo, intelligenceStore: fixture.intel,
            planService: fixture.planService, episodeRepository: repo
        ))
        for prompt in ["播放《你的剧》第2季第8集", "播放《你的剧》第2集", "播放《沙丘2》第2集"] {
            let events = await collect(loop.runTurn(prompt: prompt))
            guard case .turnComplete(_, let calls, let cards, _)? = events.last else { return XCTFail(prompt) }
            XCTAssertEqual(calls.map(\.succeeded), [false], prompt)
            XCTAssertTrue(cards.isEmpty, prompt)
        }
        let ok = await collect(loop.runTurn(prompt: "从头播放《你的剧》第2季第2集"))
        guard case .turnComplete(_, _, let cards, _)? = ok.last else { return XCTFail() }
        var scene = try XCTUnwrap(cards.first)
        XCTAssertEqual(scene.metadata["episodeId"], "s2")
        XCTAssertEqual(scene.startMs, 0)
        scene.metadata["startMs"] = "51234"
        let replay = await collect(loop.runTurn(prompt: "播放第一部", previousResults: [scene]))
        guard case .turnComplete(_, _, let result, _)? = replay.last else { return XCTFail() }
        XCTAssertEqual(result.first?.metadata["episodeId"], "s2")
        XCTAssertEqual(result.first?.startMs, 51234)
    }
}
