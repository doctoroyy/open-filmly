import XCTest
@testable import OpenFilmlyCore

final class AgentCurationTests: XCTestCase {
    func testCardScopeDoesNotConsumeTheRequestedCount() throws {
        let task = try XCTUnwrap(AgentCuration.parse("从这几部里选一部没看过的科幻电影"))
        XCTAssertEqual(task.count, 1)
        XCTAssertTrue(task.usePrevious)
        XCTAssertFalse(task.keepOrder)
        XCTAssertEqual(task.filters["genre"], .string("科幻"))
        XCTAssertEqual(task.filters["unwatchedOnly"], .bool(true))
        let copy = try XCTUnwrap(AgentCuration.parse("把这几部建成「三部曲」片单"))
        XCTAssertTrue(copy.keepOrder)
        XCTAssertNil(copy.count)
        XCTAssertEqual(copy.collectionName, "三部曲")
    }

    func testModelCannotChooseDuplicateOrUnlistedItems() throws {
        let valid = try XCTUnwrap(AgentCuration.validate(#"{"picks":[2,1],"reason":"先轻松再烧脑"}"#, count: 2, available: 3))
        XCTAssertEqual(valid.picks, [2, 1])
        for response in [
            #"{"picks":[1,1],"reason":"重复"}"#, #"{"picks":[1,4],"reason":"越界"}"#,
            #"{"picks":[0,1],"reason":"越界"}"#, #"{"picks":[1],"reason":"数量不符"}"#,
            #"{"picks":[1,2],"reason":"  "}"#, #"{"picks":[1,2],"reason":"file:///private"}"#,
        ] {
            XCTAssertNil(AgentCuration.validate(response, count: 2, available: 3), response)
        }
    }

    func testModelOnlyReceivesNecessaryMetadataAndVisiblePreferences() throws {
        let entries: AnyCodableValue = .array([
            .object(["key": .string("类型"), "content": .string("喜欢科幻"), "extra": .string("hidden")]),
            .object(["key": .string("smb://hidden"), "content": .string("地址")]),
            .object(["key": .string("设备"), "content": .string("token=hidden")]),
        ])
        let visible = AgentContextPolicy.modelPreferences(entries)
        XCTAssertEqual(visible, [["key": .string("类型"), "content": .string("喜欢科幻")]])
        let request = AgentCuration.request(
            prompt: "按我的偏好选一部", history: [.init(isModel: false, content: "/hidden")],
            memory: ["savedPreferences": entries],
            details: [["id": .string("hidden"), "title": .string("星际穿越"), "overview": .string("https://hidden")]],
            count: 1
        )
        let payload = try XCTUnwrap(request.messages.last?.text)
        XCTAssertFalse(payload.contains("hidden"))
        XCTAssertTrue(payload.contains("喜欢科幻"))
        XCTAssertTrue(payload.contains("星际穿越"))
        XCTAssertTrue(request.tools.isEmpty)
    }
}
