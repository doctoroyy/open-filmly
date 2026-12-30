import XCTest
@testable import OpenFilmlyCore

final class AgentTasteEvidenceTests: XCTestCase {
    func testOppositePreferencesSelectDifferentStoriesWithinOneGenre() throws {
        let stories = [
            "侦探调查飞机失踪谜案，层层反转，结局令人震惊。",
            "母女经营小镇餐厅，在温暖的日常里彼此理解。",
            "暑假回乡的孩子陪伴祖父，平静治愈的田园生活。",
            "刑警追捕连环凶手，真相一再反转，节奏紧张。",
        ]
        let cases = [
            ("喜欢温馨治愈的家庭日常，避免紧张刺激的破案故事", [1, 2]),
            ("爱看紧张刺激、结局反转的破案故事，不喜欢温馨家庭日常", [0, 3]),
        ]
        for (text, expected) in cases {
            let route = try XCTUnwrap(AgentPreferenceIntent.route("记住" + text))
            XCTAssertEqual(route.arguments["key"]?.stringValue, "观影偏好")
            let profile = AgentTasteEvidence([AgentMemoryEntry(key: "观影偏好", content: text)])
            let matches = stories.map { profile.match($0) }
            XCTAssertEqual(matches.indices.filter { matches[$0].supported }, expected)
            for index in expected {
                XCTAssertGreaterThan(matches[index].score, 0)
                XCTAssertTrue(matches[index].hits.allSatisfy { stories[index].contains($0) && text.contains($0) })
            }
            XCTAssertEqual(profile.match(nil).score, 0)
            XCTAssertFalse(profile.match("治愈日常和紧张反转").supported)
        }
    }

    func testTemporaryConditionsDisableSavedOverviewScope() throws {
        let standard = try XCTUnwrap(AgentCuration.parse("按我的口味，挑两部建一个叫「周末」的片单。"))
        XCTAssertTrue(standard.useTasteEvidence)
        for prompt in ["按我的偏好推荐两部，这次不要日常", "按我的口味挑一部，今晚想要看轻松的", "按我的偏好从这几部里挑一部"] {
            let task = try XCTUnwrap(AgentCuration.parse(prompt))
            XCTAssertFalse(task.useTasteEvidence, prompt)
        }
    }
}
