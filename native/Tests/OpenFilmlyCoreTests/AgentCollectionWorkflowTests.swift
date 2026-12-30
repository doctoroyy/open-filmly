import XCTest
@testable import OpenFilmlyCore

final class AgentCollectionWorkflowTests: XCTestCase {
    private func makeLoop() async throws -> (AgentLoop, AgentPlanService) {
        let database = try await AppDatabase.open()
        let store = try await IntelligenceStore.open()
        let library = MediaRepository(appDatabase: database)
        let progress = PlaybackProgressRepository(appDatabase: database)
        let plans = AgentPlanService(
            mediaRepository: library, progressRepository: progress,
            runs: AgentPlanRunRepository(database: store.database), intelligenceStore: store
        )
        let toolbox = AgentToolbox(
            appDatabase: database, progressRepository: progress, intelligenceStore: store, planService: plans
        )
        func item(_ id: String, _ title: String, _ rating: String, _ genre: String = "科幻", _ type: MediaType = .movie) -> Media {
            Media(id: id, title: title, year: "2024", type: type, path: "/Movies/\(id).mkv", rating: rating, genres: [genre])
        }
        try await library.upsertAllMedia([
            item("watched", "已看", "9.9"), item("series", "连载", "9.8", "科幻", .tv),
            item("comedy", "喜剧", "9.7", "喜剧"), item("low", "低分", "7.9"),
            item("unknown", "无评分", ""),
            item("first", "星际穿越", "9.4"), item("second", "月球", "8.6"), item("third", "深空", "8.1"),
        ])
        try await progress.upsertProgress(PlaybackProgress(mediaId: "watched", positionMs: 420_000, durationMs: 9_000_000))
        return (AgentLoop(toolbox: toolbox, isEntitled: false), plans)
    }

    func testPersonalizedPicksBecomeExactlyTheApprovedCollectionAndCanBeUndone() async throws {
        let (loop, plans) = try await makeLoop()
        var events: [AgentEvent] = []
        let prompt = "按我的口味，选两部高分未看的科幻电影，建一个叫「周末」的片单"
        for await event in loop.runTurn(prompt: prompt) { events.append(event) }
        guard case .turnComplete(_, let traces, let cards, let proposal)? = events.last else {
            return XCTFail("未返回可审批片单")
        }
        XCTAssertEqual(traces.map(\.toolName), ["get_watch_memory", "recommend_media", "propose_smart_collection"])
        XCTAssertTrue(traces.allSatisfy(\.succeeded))
        let plan = try XCTUnwrap(proposal)
        let proposalIds = events.compactMap { event -> String? in
            if case .planProposal(let proposed) = event { return proposed.id }
            return nil
        }
        XCTAssertEqual(proposalIds, [plan.id])
        XCTAssertEqual(plan.operation, .smartCollection)
        XCTAssertEqual(plan.parameters["name"]?.stringValue, "周末")
        let chosen = ["first", "second"]
        XCTAssertEqual(cards.compactMap(\.mediaId), chosen)
        XCTAssertEqual(plan.preview.compactMap(\.mediaId), chosen)
        let saved = try await plans.runs.getById(plan.id)
        XCTAssertEqual(saved?.status, .planned)
        do {
            _ = try await plans.execute(plan.id)
            XCTFail("未经审批不得创建片单")
        } catch is AgentPlanError {}
        let before = try await plans.intelligenceStore.smartCollections.fetchAll()
        XCTAssertTrue(before.isEmpty)

        _ = try await plans.confirm(plan.id)
        let executed = try await plans.execute(plan.id)
        XCTAssertEqual(executed.status, .succeeded)
        let collections = try await plans.intelligenceStore.smartCollections.fetchAll()
        XCTAssertEqual(collections.map(\.name), ["周末"])
        XCTAssertEqual(collections.first?.mediaIds, chosen)
        let undone = try await plans.undo(plan.id)
        XCTAssertEqual(undone.status, .undone)
        let after = try await plans.intelligenceStore.smartCollections.fetchAll()
        XCTAssertTrue(after.isEmpty)
    }

    func testCollectionWithoutReferencedCardsNeverFallsBackToWholeLibrary() async throws {
        let (loop, plans) = try await makeLoop()
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: "把这几部建成「周末」片单") { events.append(event) }
        guard case .turnComplete(let text, let traces, let cards, let plan)? = events.last else {
            return XCTFail("缺少上轮卡片时应提示先选片")
        }
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(cards.isEmpty)
        XCTAssertFalse(traces.contains { $0.toolName == "propose_smart_collection" })
        XCTAssertNil(plan)
        let runs = try await plans.runs.list()
        XCTAssertTrue(runs.isEmpty)
    }

    func testOfflineRatingOrderUsesLibraryDetailsAndOnlyProposesTheSelectedIDs() async throws {
        let (loop, _) = try await makeLoop()
        let cards = [
            AgentResultItem(title: "无评分", subtitle: "★ 1.0", mediaId: "unknown"),
            AgentResultItem(title: "星际穿越", subtitle: "★ 2.0", mediaId: "first"),
            AgentResultItem(title: "月球", subtitle: "★ 9.9", mediaId: "second"),
        ]
        let prompt = "从这几部里选一部评分更低的，建一个叫「周末」的片单"
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: prompt, previousResults: cards) { events.append(event) }
        guard case .turnComplete(let text, let traces, let selected, let plan)? = events.last else {
            return XCTFail("未返回评分选片结果")
        }
        XCTAssertEqual(traces.filter { $0.toolName == "get_media_detail" }.count, 3)
        XCTAssertTrue(text.contains("从低到高"))
        XCTAssertEqual(selected.compactMap(\.mediaId), ["second"])
        XCTAssertEqual(plan?.preview.compactMap(\.mediaId), ["second"])

        events.removeAll()
        for await event in loop.runTurn(prompt: "从这些中选两部评分的最高的", previousResults: Array(cards.reversed())) {
            events.append(event)
        }
        guard case .turnComplete(_, _, let descending, _)? = events.last else { return XCTFail() }
        XCTAssertEqual(descending.compactMap(\.mediaId), ["first", "second"])
    }

    func testInsufficientRatingsCannotProduceAnApprovalPlan() async throws {
        let (loop, plans) = try await makeLoop()
        let cards = [
            AgentResultItem(title: "无评分", mediaId: "unknown"),
            AgentResultItem(title: "月球", mediaId: "second"),
        ]
        var events: [AgentEvent] = []
        let prompt = "从这几部里选两部评分最低的，建一个叫「周末」的片单"
        for await event in loop.runTurn(prompt: prompt, previousResults: cards) { events.append(event) }
        guard case .turnComplete(let text, let traces, _, let plan)? = events.last else { return XCTFail() }
        XCTAssertTrue(text.contains("有效评分"))
        XCTAssertFalse(traces.contains { $0.toolName == "propose_smart_collection" })
        XCTAssertNil(plan)
        let runs = try await plans.runs.list()
        XCTAssertTrue(runs.isEmpty)
    }

    private actor ScriptedClient: LlmClient {
        nonisolated let providerId = "test"
        nonisolated let modelName = "scripted"
        var requests: [LlmRequest] = []
        var rounds: [[LlmToolCall]]
        let reply: String

        init(_ rounds: [[LlmToolCall]], reply: String = "") {
            self.rounds = rounds
            self.reply = reply
        }

        func complete(_ request: LlmRequest) async throws -> LlmResponse {
            requests.append(request)
            if rounds.isEmpty { return LlmResponse(text: reply) }
            return LlmResponse(text: "", toolCalls: rounds.removeFirst())
        }
    }

    func testOnlineScheduleReplansAfterEmptySearchAndOnlyProposesVerifiedMovies() async throws {
        let (local, plans) = try await makeLoop()
        let client = ScriptedClient([
            [
                .init(name: "update_task_plan", argumentsJson: #"{"steps":["找片","建单"],"current":1,"reason":"按时段选片"}"#),
                .init(name: "search_library", argumentsJson: #"{"query":"一部不存在的电影"}"#),
            ],
            [
                .init(name: "update_task_plan", argumentsJson: #"{"steps":["查看片库","建单"],"current":1,"reason":"片名无匹配，核对类型"}"#),
                .init(name: "search_library", argumentsJson: #"{"mediaType":"movie","limit":12}"#),
            ],
            [
                .init(name: "present_selection", argumentsJson: #"{"mediaIds":["first","comedy"]}"#),
                .init(name: "propose_smart_collection", argumentsJson: #"{"mediaIds":["comedy","first"],"collectionName":"双片夜"}"#),
            ],
        ], reply: "周五看喜剧，周六看星际穿越。请确认片单。")
        let loop = AgentLoop(toolbox: local.toolbox, llmClient: client)
        let prompt = "帮我安排周末，周五想笑一笑，周六想探索外太空，建个叫「双片夜」的片单"
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: prompt) { events.append(event) }
        guard case .turnComplete(let text, let traces, let cards, let plan)? = events.last else { return XCTFail() }
        XCTAssertEqual(traces.filter { $0.toolName == "update_task_plan" && $0.succeeded }.count, 2)
        XCTAssertTrue(events.contains { if case .thinking(let message?) = $0 { return message.contains("核对类型") }; return false })
        let requests = await client.requests
        let schemas = try XCTUnwrap(requests.first?.tools)
        XCTAssertTrue(schemas.contains { $0.name == "update_task_plan" })
        XCTAssertTrue(schemas.contains { $0.name == "present_selection" })
        let collection = try XCTUnwrap(schemas.first { $0.name == "propose_smart_collection" })
        XCTAssertTrue(collection.parametersJsonSchema["required"]?.stringListValue.contains("mediaIds") == true)
        let response = try XCTUnwrap(requests.dropFirst().first?.messages.last)
        XCTAssertEqual(response.toolName, "search_library")
        XCTAssertEqual(AgentJson.decodeObject(response.text)["empty"], .bool(true))
        XCTAssertNotNil(AgentJson.decodeObject(response.text)["nextStep"])
        XCTAssertEqual(cards.compactMap(\.mediaId), ["comedy", "first"])
        XCTAssertTrue(text.contains("周五") && text.contains("周六"))
        XCTAssertEqual(plan?.preview.compactMap(\.mediaId), ["comedy", "first"])
        XCTAssertEqual(plan?.parameters["name"]?.stringValue, "双片夜")
        let saved = try await plans.runs.list()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.status, .planned)
    }

    func testOnlineSelectionRequiresEvidenceAndCanReusePriorCardsInOrder() async throws {
        let (local, plans) = try await makeLoop()
        let client = ScriptedClient([
            [
                .init(name: "update_task_plan", argumentsJson: #"{"steps":["查看"],"current":2,"reason":"核对"}"#),
                .init(name: "present_selection", argumentsJson: #"{"mediaIds":["second","second"]}"#),
                .init(name: "propose_smart_collection", argumentsJson: #"{"mediaIds":["comedy"],"collectionName":"未核实"}"#),
                .init(name: "propose_smart_collection", argumentsJson: #"{"collectionName":"缺少编号"}"#),
            ],
            [
                .init(name: "search_library", argumentsJson: #"{"minRating":9}"#),
                .init(name: "present_selection", argumentsJson: #"{"mediaIds":["second","first"]}"#),
            ],
        ], reply: "按顺序展示月球和星际穿越。")
        let loop = AgentLoop(toolbox: local.toolbox, llmClient: client)
        let previous = [AgentResultItem(title: "月球", mediaId: "second")]
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: "按我的口味挑两部，先展示月球", previousResults: previous) { events.append(event) }
        guard case .turnComplete(_, let traces, let cards, let plan)? = events.last else { return XCTFail() }
        XCTAssertEqual(traces.map(\.succeeded), [false, false, false, false, true, true])
        XCTAssertEqual(cards.compactMap(\.mediaId), ["second", "first"])
        XCTAssertNil(plan)
        let requests = await client.requests
        let failures = try XCTUnwrap(requests.dropFirst().first?.messages.filter { $0.role == .tool })
        XCTAssertEqual(failures.count, 4)
        XCTAssertTrue(failures.allSatisfy { AgentJson.decodeObject($0.text)["nextStep"] != nil })
        let saved = try await plans.runs.list()
        XCTAssertTrue(saved.isEmpty)
    }

    func testScheduleDoesNotRepeatMoviesOrCreatePartialPlans() async throws {
        let (loop, plans) = try await makeLoop()
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: "安排周五看没看过的科幻片，周六看没看过的科幻片") { events.append(event) }
        guard case .turnComplete(_, _, let movies, let plan)? = events.last else { return XCTFail() }
        XCTAssertEqual(movies.compactMap(\.mediaId), ["first", "second"])
        XCTAssertNil(plan)
        events.removeAll()
        for await event in loop.runTurn(prompt: "安排周五喜剧，周六喜剧，建个叫「双片夜」的片单") { events.append(event) }
        guard case .turnComplete(let text, let traces, let partial, let incomplete)? = events.last else { return XCTFail() }
        XCTAssertEqual(partial.compactMap(\.mediaId), ["comedy"])
        XCTAssertTrue(text.contains("周六"))
        XCTAssertNil(incomplete)
        XCTAssertFalse(traces.contains { $0.toolName == "propose_smart_collection" })
        let saved = try await plans.runs.list()
        XCTAssertTrue(saved.isEmpty)
    }

    func testFailedSelectionPreservesObservedCardsAndRejectsDuplicateCollectionProposals() async throws {
        let (local, plans) = try await makeLoop()
        let client = ScriptedClient([
            [
                .init(name: "search_library", argumentsJson: #"{"minRating":9}"#),
            ],
            [
                // Failed present_selection (unknown ID) must not wipe observed cards from search_library.
                .init(name: "present_selection", argumentsJson: #"{"mediaIds":["nonexistent"]}"#),
                // First proposal succeeds; second duplicate proposal in the same turn must be rejected.
                .init(name: "propose_smart_collection", argumentsJson: #"{"mediaIds":["first"],"collectionName":"首单"}"#),
                .init(name: "propose_smart_collection", argumentsJson: #"{"mediaIds":["first"],"collectionName":"重复单"}"#),
            ],
        ], reply: "已生成片单。")
        let loop = AgentLoop(toolbox: local.toolbox, llmClient: client)
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: "帮我建一个高分片单") { events.append(event) }
        guard case .turnComplete(_, let traces, let cards, let plan)? = events.last else { return XCTFail() }
        XCTAssertEqual(traces.map(\.succeeded), [true, false, true, false])
        XCTAssertEqual(cards.compactMap(\.mediaId), ["first"])
        XCTAssertEqual(plan?.parameters["name"]?.stringValue, "首单")
        let runs = try await plans.runs.list()
        XCTAssertEqual(runs.count, 1)

        // Failed present_selection alone must fall back to observed search cards rather than returning empty.
        let failedOnlyClient = ScriptedClient([
            [.init(name: "search_library", argumentsJson: #"{"genre":"喜剧"}"#)],
            [.init(name: "present_selection", argumentsJson: #"{"mediaIds":["unknown-id"]}"#)],
        ], reply: "已检索喜剧片。")
        let failedOnlyLoop = AgentLoop(toolbox: local.toolbox, llmClient: failedOnlyClient)
        var failedEvents: [AgentEvent] = []
        for await event in failedOnlyLoop.runTurn(prompt: "找喜剧片") { failedEvents.append(event) }
        guard case .turnComplete(_, _, let preservedCards, _)? = failedEvents.last else { return XCTFail() }
        XCTAssertEqual(preservedCards.compactMap(\.mediaId), ["comedy"])
    }

    func testPresentSelectionRejectsRenamedMediaAndAppliedFiltersReportsEffectiveArguments() async throws {
        let (local, _) = try await makeLoop()
        let turnTools = AgentTurnTools(previous: [AgentResultItem(title: "旧片名", mediaId: "first")])
        let renamed = await turnTools.invoke("present_selection", args: ["mediaIds": .array([.string("first")])], toolbox: local.toolbox)
        XCTAssertFalse(renamed.success)
        XCTAssertTrue(renamed.summary.contains("片名已变化"))

        // Verify appliedFilters contains both model-supplied args and merged constraints.
        let client = ScriptedClient([
            [.init(name: "recommend_media", argumentsJson: #"{"limit":2}"#)],
        ], reply: "推荐完成。")
        let loop = AgentLoop(toolbox: local.toolbox, llmClient: client)
        var events: [AgentEvent] = []
        for await event in loop.runTurn(prompt: "推荐几部高分未看的科幻片") { events.append(event) }
        guard case .turnComplete = events.last else { return XCTFail() }
        let requests = await client.requests
        let toolMsg = try XCTUnwrap(requests.dropFirst().first?.messages.last { $0.role == .tool })
        let applied = AgentJson.decodeObject(toolMsg.text)["appliedFilters"]?.objectValue
        XCTAssertEqual(applied?["limit"], .int(2))
        XCTAssertEqual(applied?["genre"], .string("科幻"))
        XCTAssertEqual(applied?["unwatchedOnly"], .bool(true))
    }
}
