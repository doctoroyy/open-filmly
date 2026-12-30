import XCTest
@testable import OpenFilmlyCore

final class AgentScheduleTests: XCTestCase {
    private let prompt = "帮我安排周末，周五想笑一笑，周六想探索外太空，建个叫「双片夜」的片单"

    func testModelOnlyReceivesOrderedSlots() throws {
        let task = try XCTUnwrap(AgentSchedule.parse(prompt))
        XCTAssertEqual(task.slots, ["周五想笑一笑", "周六想探索外太空"])
        XCTAssertEqual(task.name, "双片夜")
        XCTAssertTrue(task.requiresModel)
        XCTAssertEqual(task.request.messages.map(\.role), [.system, .user])
        XCTAssertEqual(task.request.messages.map(\.text), [
            "你是排片助手。按顺序为每个时段选择一个最符合要求的电影类型。只输出JSON对象，genres是与时段一一对应的字符串数组。只能使用这些类型：\(AgentDiscovery.genres)。",
            "周五想笑一笑\n周六想探索外太空",
        ])
        for response in [
            #"{"周六":["科幻"],"周五":["喜剧"]}"#,
            #"{"genres":["喜剧","科幻"]}"#, #"["喜剧",["科幻"]]"#,
            "```json\n[[\"喜剧\"],[\"科幻\"]]\n```", "```\n{\"genres\":[[\"喜剧\"],\"科幻\"]}\n```",
        ] {
            XCTAssertEqual(task.resolve(response), ["喜剧", "科幻"], response)
        }
    }

    func testLocalTypesNeedNoModelAndPreserveOriginalOrder() throws {
        let task = try XCTUnwrap(AgentSchedule.parse("帮我挑星期日爱情，周一不想看 恐怖想看喜剧；周三科幻，星期四动作。"))
        XCTAssertNil(task.name)
        XCTAssertFalse(task.requiresModel)
        XCTAssertEqual(task.resolve(nil), ["爱情", "喜剧", "科幻", "动作"])
    }

    func testModelCannotChangeExplicitGenreOrSetCollectionName() throws {
        let task = try XCTUnwrap(AgentSchedule.parse("推荐周四动画，周五想笑一笑，周六冒险，别创建「晚场」片单"))
        XCTAssertNil(task.name)
        XCTAssertTrue(task.requiresModel)
        XCTAssertEqual(task.resolve(#"{"genres":["爱情","喜剧","音乐"],"name":"新片单"}"#), ["动画", "喜剧", "冒险"])
        XCTAssertNil(task.resolve(#"["无效","喜剧","冒险"]"#))
    }

    func testMissingMalformedAndAmbiguousGenresFailClosed() throws {
        let task = try XCTUnwrap(AgentSchedule.parse(prompt))
        XCTAssertNil(task.resolve(nil))
        for response in [
            "", "喜剧，科幻", #"{"other":["喜剧","科幻"]}"#, #"["喜剧"]"#, #"["喜剧","科幻","动作"]"#,
            #"["喜剧","科幻片"]"#, #"["喜剧",null]"#, #"["喜剧",[]]"#, #"["喜剧",["科幻","动作"]]"#,
            #"["喜剧",[["科幻"]]]"#, #"["喜剧",42]"#,
        ] {
            XCTAssertNil(task.resolve(response), response)
        }
    }

    func testInvalidDaysAndSensitiveInputs() throws {
        for prompt in [
            "周一喜剧，周二动作", "帮我安排周末看科幻和西部", "帮我选周一动作",
            "安排周一动画周二喜剧周三犯罪周四战争周五动作", "安排周一，周二科幻",
            "安排周一看 /films/private，周二科幻",
        ] {
            XCTAssertNil(AgentSchedule.parse(prompt), prompt)
        }
        let task = try XCTUnwrap(AgentSchedule.parse("安排周五动作，周六喜剧，并创建片单「周日再看」"))
        XCTAssertEqual(task.name, "周日再看")
        XCTAssertEqual(task.slots, ["周五动作", "周六喜剧"])
    }
}
