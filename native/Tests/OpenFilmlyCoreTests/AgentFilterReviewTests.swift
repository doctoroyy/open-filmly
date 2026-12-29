import XCTest
@testable import OpenFilmlyCore

final class AgentFilterReviewTests: XCTestCase {
    private actor MockReviewerClient: LlmClient {
        nonisolated let providerId = "test"
        nonisolated let modelName = "reviewer"
        var callCount = 0
        var replies: [String]

        init(_ replies: [String]) {
            self.replies = replies
        }

        func complete(_ request: LlmRequest) async throws -> LlmResponse {
            XCTAssertTrue(request.tools.isEmpty)
            callCount += 1
            let text = replies.isEmpty ? "{}" : replies.removeFirst()
            return LlmResponse(text: text)
        }
    }

    func testBindsActiveStepToUserEvidenceAndRespectsExcludedGenres() {
        let goal = "不要恐怖片，先看冒险片，再试历史片"
        let call = LlmToolCall(id: "id", name: "search_library", argumentsJson: #"{"minRating":7.1,"limit":4}"#)
        XCTAssertEqual(
            AgentFilterReview.argumentsForActiveStep("查冒险片", call: call, prompt: goal, previousPrompt: nil),
            ["genre": .string("冒险"), "limit": .int(4)]
        )
        XCTAssertEqual(
            AgentFilterReview.argumentsForActiveStep("查历史片", call: call, prompt: goal, previousPrompt: nil),
            ["genre": .string("历史"), "limit": .int(4)]
        )
        // Excluded genre must never be injected as an included genre, and unexcluded genre must never become excludeGenre.
        XCTAssertNil(AgentFilterReview.argumentsForActiveStep("查恐怖片", call: call, prompt: goal, previousPrompt: nil))
        XCTAssertNil(AgentFilterReview.argumentsForActiveStep("排除冒险片", call: call, prompt: goal, previousPrompt: nil))
        XCTAssertNil(AgentFilterReview.argumentsForActiveStep("查动作片", call: call, prompt: goal, previousPrompt: nil))
        XCTAssertEqual(
            AgentFilterReview.argumentsForActiveStep("查冒险片", call: call, prompt: goal, previousPrompt: "不低于7.1分")?["minRating"],
            .double(7.1)
        )
    }

    func testReviewMatchesMissingFieldsAndReplacesSupersededNumericThreshold() async throws {
        let client = MockReviewerClient([
            #"{"genre":"纪录","mediaType":"movie","minRating":9,"mediaIds":["fake"],"minYear":2019}"#,
            "```\n{\"genre\":\"纪录\",\"mediaType\":\"movie\",\"minRating\":9}\n```",
        ])
        let call = LlmToolCall(id: "id", name: "search_library", argumentsJson: #"{"minRating":7}"#)
        let prior = [AgentModelContextMessage(isModel: false, content: "找9分以上的纪录电影")]
        let patch = try await AgentFilterReview.review(client: client, call: call, prompt: "只把评分改到7分", history: prior)
        XCTAssertEqual(patch, ["genre": .string("纪录"), "mediaType": .string("movie")])

        let emptyPatch = try await AgentFilterReview.review(client: client, call: call, prompt: "找7分以上的", history: [])
        XCTAssertTrue(emptyPatch.isEmpty)
        let nonDiscovery = LlmToolCall(id: "id", name: "play_media", argumentsJson: #"{"minRating":7}"#)
        let skipped = try await AgentFilterReview.review(client: client, call: nonDiscovery, prompt: "纪录电影", history: prior)
        XCTAssertTrue(skipped.isEmpty)
        let countAfterFirst = await client.callCount
        XCTAssertEqual(countAfterFirst, 1)

        // Reviewer returns integer 9 while prior parsed minRating is Double(9.0); latest prompt updated it to 7.
        let missingThreshold = LlmToolCall(id: "id", name: "search_library", argumentsJson: #"{"mediaType":"movie"}"#)
        let updated = try await AgentFilterReview.review(client: client, call: missingThreshold, prompt: "换成7分以上", history: prior)
        XCTAssertEqual(updated["minRating"], .double(7.0))
        XCTAssertEqual(updated["genre"], .string("纪录"))
    }
}
