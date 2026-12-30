import Foundation
import XCTest
@testable import OpenFilmlyCore

final class AgentModelHistoryTests: XCTestCase {
    private let cards: [AgentResultItem] = [
        .init(title: "沙丘", subtitle: "1984 · ★ 6.5 · PRIVATE", mediaId: "m-1984"),
        .init(title: "沙丘", subtitle: "2021 · ★ 8.1", mediaId: "m-2021",
              metadata: ["posterPath": "/PRIVATE", "url": "smb://PRIVATE"]),
        .init(title: "C:\\PRIVATE", subtitle: "PRIVATE", mediaId: "/PRIVATE"),
    ]

    func testReopenedSessionKeepsDisplayedOrderAndLastSuccessfulFiltersOnly() async throws {
        let database = try await IntelligenceStore.open()
        let store = AgentConversationStore(store: database)
        _ = try await store.create(id: "a", title: "test")
        _ = try await store.appendMessage(conversationId: "a", id: "u", role: .user, content: "/find 科幻")
        _ = try await store.appendMessage(
            conversationId: "a", id: "r", role: .assistant, content: "共找到 3 部\nhttps://PRIVATE",
            toolTraces: [
                .init(toolName: "search_library",
                      argumentsJson: #"{"genre":"科幻","minYear":1980,"sourceKind":"smb://PRIVATE","mediaIds":["PRIVATE"]}"#,
                      outputSummary: "PRIVATE"),
                .init(toolName: "recommend_media", argumentsJson: #"{"genre":"PRIVATE"}"#, succeeded: false),
            ], resultItems: cards
        )
        let reopened = try await AgentConversationStore(store: database).listMessages("a")
        let other = AgentConversationMessage(conversationId: "b", role: .assistant, content: "PRIVATE")
        let history = AgentContextPolicy.modelHistory(reopened + [other], conversationId: "a")
        XCTAssertEqual(history.map(\.isModel), [false, true])
        XCTAssertEqual(history.first?.content, "/find 科幻")
        let text = try XCTUnwrap(history.last?.content)
        XCTAssertFalse(text.contains("PRIVATE"))
        let context = AgentJson.decodeObject(text.components(separatedBy: "\n").last)
        let rows = try XCTUnwrap(context["items"]?.objectListValue)
        XCTAssertEqual(rows.compactMap { $0["position"]?.intValue }, [1, 2, 3])
        XCTAssertEqual(rows.map { $0["mediaId"]?.stringValue }, ["m-1984", "m-2021", nil])
        let second = try XCTUnwrap(rows.dropFirst().first)
        XCTAssertEqual(second["title"]?.stringValue, "沙丘")
        XCTAssertEqual(second["year"]?.stringValue, "2021")
        XCTAssertEqual(second["rating"]?.stringValue, "8.1")
        XCTAssertEqual(context["filters"]?.objectValue, ["genre": .string("科幻"), "minYear": .int(1980)])
        XCTAssertTrue(AgentContextPolicy.modelHistory(reopened, conversationId: "b").isEmpty)
    }

    func testNoOlderCardsAfterEmptyReplyOrInterruption() {
        let first = AgentConversationMessage(conversationId: "a", role: .assistant, content: "找到两部", items: cards)
        let barriers: [AgentConversationMessage] = [
            .init(conversationId: "a", role: .assistant, content: "未找到"),
            .init(conversationId: "a", role: .assistant, content: "停止", status: .cancelled, items: cards),
            .init(conversationId: "a", role: .assistant, content: "出错", status: .error, items: cards),
            .init(conversationId: "a", role: .user, content: "继续", items: cards),
        ]
        for last in barriers {
            let history = AgentContextPolicy.modelHistory([first, last], conversationId: "a")
            XCTAssertFalse(history.contains { $0.content.contains("m-1984") })
        }
    }

    func testCardOnlyReplyIsBoundedAndKeepsFullCount() {
        let items = (0..<30).map { AgentResultItem(title: String(repeating: "片", count: 1000), mediaId: "m-\($0)") }
        let history = (0..<20).map { index in
            AgentConversationMessage(conversationId: "a", role: .assistant,
                                     content: index == 19 ? "" : String(repeating: "字", count: 20_000), items: items)
        }
        let projected = AgentContextPolicy.modelHistory(history, conversationId: "a")
        XCTAssertEqual(projected.count, 12)
        XCTAssertTrue(projected.dropLast().allSatisfy { $0.content.count <= 1024 })
        let text = AgentContextPolicy.compactHistory(projected).last?.content
        let payload = AgentJson.decodeObject(text?.components(separatedBy: "\n").last)
        XCTAssertEqual(payload["total"]?.intValue, 30)
        XCTAssertEqual(payload["items"]?.objectListValue.count, 12)
        XCTAssertEqual(payload["items"]?.objectListValue.first?["title"]?.stringValue?.count, 80)
    }
}
