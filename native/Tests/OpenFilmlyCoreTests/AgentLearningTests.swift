import Foundation
import XCTest
@testable import OpenFilmlyCore

final class AgentLearningTests: XCTestCase {
    func testViewingProfileDecaysAndDeduplicatesEpisodesAndCopies() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-90 * 86_400)
        let items = [
            Media(id: "show", title: "Show", type: .tv, path: "/show", genres: ["science fiction"], tmdbId: 42),
            Media(id: "copy", title: "Copy", type: .tv, path: "/copy", genres: ["科幻"], tmdbId: 42),
            Media(id: "comedy", title: "Comedy", type: .movie, path: "/comedy", genres: ["喜剧"]),
        ]
        let profile = AgentViewingProfile(media: items, progress: [
            "ep1": PlaybackProgress(mediaId: "ep1", positionMs: 3600000, durationMs: 3600000, updatedAt: now, completed: true),
            "ep2": PlaybackProgress(mediaId: "ep2", positionMs: 3600000, durationMs: 3600000, updatedAt: now, completed: true),
            "copy": PlaybackProgress(mediaId: "copy", positionMs: 3600000, durationMs: 3600000, updatedAt: old, completed: true),
            "comedy": PlaybackProgress(mediaId: "comedy", positionMs: 3600000, durationMs: 3600000, updatedAt: old, completed: true),
        ], episodeParents: ["ep1": "show", "ep2": "show"], now: now)
        XCTAssertEqual(profile.score(items[0]), 0.75, accuracy: 0.0001)
        XCTAssertEqual(profile.score(items[2]), 0.375, accuracy: 0.0001)
        XCTAssertEqual(profile.summary(), "科幻（弱）、喜剧（弱）")
    }

    func testSemanticEvidenceRequiresDifferentSessionsAndStopsWhenDisabled() async throws {
        struct Classifier: LlmClient {
            let providerId = "test"
            let modelName = "test"
            func complete(_ request: LlmRequest) async throws -> LlmResponse {
                LlmResponse(text: #"{"scope":"self","evidence":"一直喜欢科幻","likes":["科幻"],"dislikes":[],"positiveScene":"调查员拼凑线索追查离奇案件","negativeScene":""}"#)
            }
        }
        let store = try await IntelligenceStore.open()
        let learning = AgentSemanticPreferences(database: store.database)
        let first = try await store.conversations.createConversation()
        let second = try await store.conversations.createConversation()
        let prompt = "我一直喜欢科幻"
        for (id, session) in [("one", first), ("repeat", first), ("two", second)] {
            try await store.conversations.appendMessage(AgentConversationMessage(
                id: id, conversationId: session.id, role: .user, content: prompt
            ))
            await learning.learn(client: Classifier(), prompt: prompt, messageID: id)
            if id == "repeat" {
                let single = await learning.scores()
                XCTAssertTrue(single.isEmpty)
                let singleSignals = await learning.scenes()
                XCTAssertEqual(AgentSemanticPreferences.sceneScore("调查员拼凑线索追查离奇案件", signals: singleSignals), 0)
            }
        }
        let signals = await learning.scenes()
        XCTAssertEqual(signals.count, 3)
        XCTAssertEqual(AgentSemanticPreferences.sceneScore("调查员拼凑线索追查离奇案件", signals: signals), 3.65, accuracy: 0.01)
        XCTAssertTrue(signals.allSatisfy { $0.features.allSatisfy { UInt64($0, radix: 16) != nil } })
        let learned = await learning.scores()
        XCTAssertEqual(learned["科幻"] ?? 0, 3, accuracy: 0.01)
        let status = await learning.command("status")
        XCTAssertTrue(status.contains("科幻"))
        XCTAssertTrue(status.contains("剧情线索"))
        _ = await learning.command("off")
        let disabled = await learning.scores()
        XCTAssertTrue(disabled.isEmpty)
        let disabledSignals = await learning.scenes()
        XCTAssertTrue(disabledSignals.isEmpty)
        _ = await learning.command("on")
        try await store.conversations.deleteConversation(id: second.id)
        let deleted = await learning.scores()
        XCTAssertTrue(deleted.isEmpty)
    }
    func testControlsInvalidateAnInFlightClassifierAcrossInstances() async throws {
        actor PausedClassifier: LlmClient {
            let providerId = "test"
            let modelName = "test"
            let started: AsyncStream<Int>.Continuation
            var pending: CheckedContinuation<LlmResponse, Never>?

            init(started: AsyncStream<Int>.Continuation) { self.started = started }

            func complete(_ request: LlmRequest) async throws -> LlmResponse {
                await withCheckedContinuation { continuation in
                    pending = continuation
                    started.yield(request.maxOutputTokens)
                    started.finish()
                }
            }

            func resume() {
                pending?.resume(returning: LlmResponse(text: #"{"scope":"self","evidence":"一直喜欢科幻","likes":["科幻"],"dislikes":[],"positiveScene":"调查员拼凑线索追查离奇案件","negativeScene":""}"#))
                pending = nil
            }
        }
        let store = try await IntelligenceStore.open()
        let learner = AgentSemanticPreferences(database: store.database)
        let controller = AgentSemanticPreferences(database: store.database)
        let conversation = try await store.conversations.createConversation()
        let prompt = "我一直喜欢科幻"
        for (id, commands) in [("clear-turn", ["clear"]), ("off-turn", ["off", "on"])] {
            try await store.conversations.appendMessage(AgentConversationMessage(
                id: id, conversationId: conversation.id, role: .user, content: prompt
            ))
            let (started, continuation) = AsyncStream.makeStream(of: Int.self)
            let client = PausedClassifier(started: continuation)
            let task = Task { await learner.learn(client: client, prompt: prompt, messageID: id) }
            for await tokens in started { XCTAssertEqual(tokens, 320) }
            for command in commands { _ = await controller.command(command) }
            await client.resume()
            await task.value
            let signals = await learner.scenes()
            XCTAssertTrue(signals.isEmpty)
        }
    }

    func testReversalAndUncertaintyInvalidateEarlierScenesAndCanBeDeleted() async throws {
        struct Classifier: LlmClient {
            let providerId = "test"
            let modelName = "test"
            let evidence: String
            let likes: [AnyCodableValue]
            let dislikes: [AnyCodableValue]

            func complete(_ request: LlmRequest) async throws -> LlmResponse {
                LlmResponse(text: AgentJson.encode([
                    "scope": .string("self"), "evidence": .string(evidence),
                    "likes": .array(likes), "dislikes": .array(dislikes),
                    "positiveScene": .string("星际舰队追查离奇案件"),
                    "negativeScene": .string("怪兽摧毁飞船"),
                ]))
            }
        }
        let store = try await IntelligenceStore.open()
        let learning = AgentSemanticPreferences(database: store.database)
        let first = try await store.conversations.createConversation()
        let second = try await store.conversations.createConversation()
        let changed = try await store.conversations.createConversation()
        let positive = "我喜欢科幻和悬疑"
        for session in [first, second] {
            let message = AgentConversationMessage(conversationId: session.id, role: .user, content: positive)
            try await store.conversations.appendMessage(message)
            await learning.learn(client: Classifier(evidence: positive, likes: [.string("科幻"), .string("悬疑")], dislikes: []),
                                 prompt: positive, messageID: message.id)
        }
        let initialScores = await learning.scores()
        let initialScenes = await learning.scenes()
        XCTAssertNotNil(initialScores["科幻"])
        XCTAssertEqual(initialScenes.count, 2)

        let negative = "我现在不喜欢科幻"
        let reverse = AgentConversationMessage(conversationId: changed.id, role: .user, content: negative)
        try await store.conversations.appendMessage(reverse)
        await learning.learn(client: Classifier(evidence: negative, likes: [], dislikes: [.string("科幻")]),
                             prompt: negative, messageID: reverse.id)
        let reversedScores = await learning.scores()
        let reversedScenes = await learning.scenes()
        XCTAssertNil(reversedScores["科幻"])
        XCTAssertNotNil(reversedScores["悬疑"])
        XCTAssertEqual(reversedScenes.map(\.direction), [-1])

        let mixed = "我对科幻有时喜欢有时讨厌"
        let uncertain = AgentConversationMessage(conversationId: changed.id, role: .user, content: mixed)
        try await store.conversations.appendMessage(uncertain)
        await learning.learn(client: Classifier(evidence: mixed, likes: [.string("科幻")], dislikes: [.string("科幻")]),
                             prompt: mixed, messageID: uncertain.id)
        let mixedScenes = await learning.scenes()
        XCTAssertTrue(mixedScenes.isEmpty)

        try await store.conversations.deleteConversation(id: changed.id)
        let restoredScores = await learning.scores()
        let restoredScenes = await learning.scenes()
        XCTAssertNotNil(restoredScores["科幻"])
        XCTAssertEqual(restoredScenes.count, 2)
    }

}
