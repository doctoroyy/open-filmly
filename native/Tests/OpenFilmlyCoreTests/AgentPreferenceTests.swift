import XCTest
@testable import OpenFilmlyCore

final class AgentPreferenceTests: XCTestCase {
    func testPreferencesAffectNextSessionUntilUpdatedOrForgotten() async throws {
        let app = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let repo = MediaRepository(appDatabase: app)
        let progress = PlaybackProgressRepository(appDatabase: app)
        let plans = AgentPlanService(
            mediaRepository: repo, progressRepository: progress,
            runs: AgentPlanRunRepository(database: intel.database), intelligenceStore: intel
        )
        try await repo.upsertAllMedia([
            Media(id: "sf", title: "远星", type: .movie, path: "/sf", rating: "7", genres: ["科幻"]),
            Media(id: "fun", title: "喜事", type: .movie, path: "/fun", rating: "8", genres: ["喜剧"]),
            Media(id: "dark", title: "暗夜", type: .movie, path: "/dark", rating: "9", genres: ["恐怖"]),
        ])
        // 每条指令都重建工具和会话，确保状态来自数据库。
        @discardableResult
        func ask(_ prompt: String) async -> (text: String, items: [AgentResultItem]) {
            let toolbox = AgentToolbox(
                appDatabase: app, progressRepository: progress, intelligenceStore: intel, planService: plans
            )
            let loop = AgentLoop(toolbox: toolbox, isEntitled: false)
            for await event in loop.runTurn(prompt: prompt) {
                if case .turnComplete(let text, _, let items, _) = event { return (text, items) }
            }
            XCTFail(prompt)
            return ("", [])
        }
        let initial = await ask("/recommend")
        XCTAssertEqual(initial.items.first?.mediaId, "dark")
        await ask("记住我喜欢科幻片")
        await ask("以后别推荐恐怖片")
        let memory = await ask("查看我的偏好")
        XCTAssertTrue(memory.text.contains("喜欢科幻") && memory.text.contains("恐怖"))
        let picks = await ask("/recommend")
        XCTAssertEqual(picks.items.map(\.mediaId), ["sf", "fun"])
        XCTAssertTrue(picks.items.first?.subtitle.contains("已保存偏好") == true)
        let override = await ask("推荐一部恐怖片")
        XCTAssertEqual(override.items.map(\.mediaId), ["dark"])
        let normal = await ask("/recommend")
        XCTAssertFalse(normal.items.contains { $0.mediaId == "dark" })
        await ask("把我的偏好改成喜剧")
        let updated = await ask("/recommend")
        XCTAssertEqual(updated.items.first?.mediaId, "fun")
        let list = await ask("查看偏好")
        XCTAssertFalse(list.text.contains("喜欢科幻"))
        await ask("忘记恐怖片偏好")
        let restored = await ask("/recommend")
        XCTAssertTrue(restored.items.contains { $0.mediaId == "dark" })
        await ask("忘记我的偏好")
        let reset = await ask("/recommend")
        XCTAssertEqual(reset.items.first?.mediaId, "dark")
        let cleared = await ask("查看偏好")
        XCTAssertTrue(cleared.text.contains("还没有"))
    }

    func testAnonymousPreferencesAppendDeduplicateAndReplaceAsGroup() async throws {
        let intel = try await IntelligenceStore.open()
        let store = AgentMemoryStore(database: intel.database)
        try await store.save(key: "字幕偏好", content: "中文")
        try await store.saveLocal(key: "观影偏好", content: "喜欢科幻", category: "preference", mode: "append")
        let next = try await store.saveLocal(key: "观影偏好", content: "喜欢喜剧", category: "preference", mode: "append")
        XCTAssertEqual(next.key, "观影偏好#2")
        let repeated = try await store.saveLocal(key: "观影偏好", content: "喜欢喜剧", category: "preference", mode: "append")
        XCTAssertEqual(repeated.id, next.id)
        let relevant = await store.formatPromptFragment(limit: 1, query: "推荐科幻电影")
        XCTAssertTrue(relevant.contains("喜欢科幻"))
        try await store.saveLocal(key: "排除科幻", content: "不喜欢科幻", category: "preference", mode: "append")
        let reversed = try await store.listAll()
        XCTAssertFalse(reversed.contains { $0.content == "喜欢科幻" })
        try await store.saveLocal(key: "观影偏好", content: "喜欢动画", category: "preference", mode: "replace")
        let updated = try await store.listAll()
        XCTAssertEqual(Set(updated.map(\.key)), ["字幕偏好", "观影偏好", "排除科幻"])
        let deleted = try await store.deleteLocal(key: "观影偏好")
        XCTAssertTrue(deleted)
        let remaining = try await store.listAll()
        XCTAssertEqual(Set(remaining.map(\.key)), ["字幕偏好", "排除科幻"])
    }

    func testTemporaryRequestsAndQuestionsDoNotWritePreferences() {
        for prompt in ["今晚不要恐怖片", "推荐喜剧", "你记住了吗？", "忘记我的偏好吗？", "不要记住我喜欢喜剧",
                       "更新电影为《沙丘》", "把字幕改为英文", "把这部电影字幕改成中文"] {
            XCTAssertNil(AgentPreferenceIntent.route(prompt), prompt)
        }
    }

    func testNegationOnlyAffectsTheMatchingClause() throws {
        func genres(_ prompt: String) throws -> (liked: Set<String>, excluded: Set<String>) {
            let args = try XCTUnwrap(AgentPreferenceIntent.route(prompt)?.arguments)
            let entry = AgentMemoryEntry(
                key: try XCTUnwrap(args["key"]?.stringValue),
                content: try XCTUnwrap(args["content"]?.stringValue)
            )
            return AgentPreferenceIntent.genres([entry], requested: "")
        }
        XCTAssertEqual(try genres("记住我不要恐怖片").excluded, ["恐怖"])
        XCTAssertEqual(try genres("记住我不爱看科幻").excluded, ["科幻"])
        XCTAssertEqual(try genres("以后别再推荐恐怖片").excluded, ["恐怖"])
        let mixed = try genres("记住我喜欢科幻但不喜欢恐怖片")
        XCTAssertEqual(mixed.excluded, ["恐怖"])
        XCTAssertEqual(mixed.liked, ["科幻"])
        XCTAssertTrue(try genres("记住字幕偏好：科幻").liked.isEmpty)
    }

    func testPromptOmitsLocationsWithoutDeletingLocalPreferences() async throws {
        let intel = try await IntelligenceStore.open()
        let store = AgentMemoryStore(database: intel.database)
        try await store.save(key: "片源", content: "smb://PRIVATE/电影")
        try await store.save(key: "C:\\PRIVATE", content: "原声")
        try await store.save(key: "我的设备", content: "电视", category: "password=PRIVATE")
        let empty = await store.formatPromptFragment()
        XCTAssertTrue(empty.isEmpty)
        try await store.save(key: "观影偏好", content: "喜欢科幻")
        let fragment = await store.formatPromptFragment()
        XCTAssertTrue(fragment.contains("喜欢科幻"))
        XCTAssertFalse(fragment.contains("PRIVATE"))
        let all = try await store.listAll()
        XCTAssertEqual(all.count, 4)
    }
}
