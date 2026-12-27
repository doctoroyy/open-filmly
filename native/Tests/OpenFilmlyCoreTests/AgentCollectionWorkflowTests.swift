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
}
