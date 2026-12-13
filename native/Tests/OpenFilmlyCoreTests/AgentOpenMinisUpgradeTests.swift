import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 借鉴 OpenMinis 架构升级后的 Filmly Agent 核心能力验收测试：
/// - Tool Preflight 与 JSON 截断/类型/拼写修复
/// - Tool Loop Detector（未知工具 / 无进展重复 / 乒乓循环熔断）
/// - Context Policy（token 估算、工具输出裁剪、长历史压缩）
/// - 跨会话持久化观影记忆（remember_preference + System Prompt 注入）
/// - 并发只读工具保序执行、瞬态错误阶梯重试、思考过程 reasoningDelta 流式透传、步数耗尽收敛总结
final class AgentOpenMinisUpgradeTests: XCTestCase {
    private struct Fixture {
        let appDb: AppDatabase
        let intel: IntelligenceStore
        let mediaRepo: MediaRepository
        let progressRepo: PlaybackProgressRepository
        let runs: AgentPlanRunRepository
        let planService: AgentPlanService
        let toolbox: AgentToolbox
        let memoryStore: AgentMemoryStore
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
        let memoryStore = AgentMemoryStore(database: intel.database)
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
        ])
        return Fixture(
            appDb: appDb, intel: intel, mediaRepo: mediaRepo, progressRepo: progressRepo,
            runs: runs, planService: planService, toolbox: toolbox, memoryStore: memoryStore
        )
    }

    private func collect(_ stream: AsyncStream<AgentEvent>) async -> [AgentEvent] {
        var events: [AgentEvent] = []
        for await event in stream { events.append(event) }
        return events
    }

    // MARK: - 1. Tool Preflight & JSON Repair

    func testToolPreflightRepairsTruncatedJsonCoercesTypesAndFixesTypo() {
        let defs = AgentToolbox.definitions

        // 截断 JSON 自动闭合
        let truncated = AgentToolPreflight.repair(
            toolName: "search_library",
            rawArgumentsJson: #"{"query": "沙丘"#,
            definitions: defs
        )
        XCTAssertEqual(truncated.arguments["query"]?.stringValue, "沙丘")
        XCTAssertFalse(truncated.repairs.isEmpty)

        // 标量类型纠正：string -> int / bool，int -> string
        let coerced = AgentToolPreflight.repair(
            toolName: "search_library",
            rawArgumentsJson: #"{"query": 2024, "limit": "5", "unwatchedOnly": "true"}"#,
            definitions: defs
        )
        XCTAssertEqual(coerced.arguments["query"]?.stringValue, "2024")
        XCTAssertEqual(coerced.arguments["limit"]?.intValue, 5)
        XCTAssertEqual(coerced.arguments["unwatchedOnly"]?.boolValue, true)

        // 必填字段 Levenshtein 距离 <= 1 模糊纠错
        let typo = AgentToolPreflight.repair(
            toolName: "search_dialogue",
            rawArgumentsJson: #"{"qurey": "恐惧是思维杀手"}"#,
            definitions: defs
        )
        XCTAssertEqual(typo.arguments["query"]?.stringValue, "恐惧是思维杀手")
        XCTAssertNil(AgentToolPreflight.validate(toolName: "search_dialogue", arguments: typo.arguments, definitions: defs))

        // 必填字段空白或缺失直接拦截
        let missingError = AgentToolPreflight.validate(
            toolName: "search_dialogue",
            arguments: ["query": .string("   ")],
            definitions: defs
        )
        XCTAssertNotNil(missingError)
        XCTAssertTrue(missingError?.contains("query") == true)

        // 未知工具拦截
        let unknownError = AgentToolPreflight.validate(
            toolName: "non_existent_tool",
            arguments: [:],
            definitions: defs
        )
        XCTAssertNotNil(unknownError)
    }

    // MARK: - 2. Tool Loop Detector

    func testToolLoopDetectorWarnsBlocksAndDetectsPingPongAndUnknown() {
        let detector = AgentToolLoopDetector(
            config: AgentToolLoopConfig(warningThreshold: 2, criticalThreshold: 3, unknownToolThreshold: 2)
        )

        // 无进展重复调用：第 1 次放行，第 2 次警告，第 3 次熔断
        XCTAssertEqual(detector.check(toolName: "search_library", arguments: ["query": .string("空")]).level, .none)
        detector.record(toolName: "search_library", arguments: ["query": .string("空")], resultSummary: "未找到", isUnknown: false)

        let secondCheck = detector.check(toolName: "search_library", arguments: ["query": .string("空")])
        XCTAssertEqual(secondCheck.level, .none)
        detector.record(toolName: "search_library", arguments: ["query": .string("空")], resultSummary: "未找到", isUnknown: false)

        let warnCheck = detector.check(toolName: "search_library", arguments: ["query": .string("空")])
        XCTAssertEqual(warnCheck.level, .warning)
        detector.record(toolName: "search_library", arguments: ["query": .string("空")], resultSummary: "未找到", isUnknown: false)

        let blockCheck = detector.check(toolName: "search_library", arguments: ["query": .string("空")])
        XCTAssertEqual(blockCheck.level, .critical)

        // 未知工具重复熔断
        let unknownDetector = AgentToolLoopDetector(
            config: AgentToolLoopConfig(warningThreshold: 2, criticalThreshold: 3, unknownToolThreshold: 2)
        )
        unknownDetector.record(toolName: "bad_tool", arguments: [:], resultSummary: "unknown", isUnknown: true)
        unknownDetector.record(toolName: "bad_tool", arguments: [:], resultSummary: "unknown", isUnknown: true)
        XCTAssertEqual(unknownDetector.check(toolName: "bad_tool", arguments: [:]).level, .critical)

        // 乒乓循环检测 A -> B -> A -> B
        let pingPong = AgentToolLoopDetector(
            config: AgentToolLoopConfig(warningThreshold: 2, criticalThreshold: 3, unknownToolThreshold: 2)
        )
        pingPong.record(toolName: "tool_a", arguments: [:], resultSummary: "same_a", isUnknown: false)
        pingPong.record(toolName: "tool_b", arguments: [:], resultSummary: "same_b", isUnknown: false)
        pingPong.record(toolName: "tool_a", arguments: [:], resultSummary: "same_a", isUnknown: false)
        pingPong.record(toolName: "tool_b", arguments: [:], resultSummary: "same_b", isUnknown: false)
        XCTAssertEqual(pingPong.check(toolName: "tool_a", arguments: [:]).level, .critical)
    }

    // MARK: - 3. Context Policy

    func testContextPolicyTrimsLargeToolPayloadAndCompactsLongHistory() {
        let largeItems: [AnyCodableValue] = (0..<60).map { idx in
            .object([
                "id": .string("m-\(idx)"),
                "title": .string("很长的电影片名示例第\(idx)部"),
                "overview": .string(String(repeating: "简介内容填充文本", count: 25)),
            ])
        }
        let payload: [String: AnyCodableValue] = [
            "success": .bool(true),
            "summary": .string("找到 60 部影片"),
            "items": .array(largeItems),
        ]
        let trimmed = AgentContextPolicy.encodeToolResult(payload, maxChars: 1200)
        XCTAssertLessThanOrEqual(trimmed.count, 1300)
        XCTAssertTrue(trimmed.contains("找到 60 部影片"))
        XCTAssertTrue(trimmed.contains("truncated"))

        // 长历史压缩：保留最近轮次，早期折叠成一条摘要上下文
        var history: [AgentModelContextMessage] = []
        for idx in 0..<24 {
            history.append(AgentModelContextMessage(
                isModel: idx % 2 == 1,
                content: "第\(idx)条历史对话内容：" + String(repeating: "讨论科幻片与字幕设置 ", count: 18)
            ))
        }
        let compacted = AgentContextPolicy.compactHistory(history, budgetTokens: 600, keepRecentCount: 6)
        XCTAssertEqual(compacted.count, 7)
        XCTAssertTrue(compacted[0].content.contains("早期对话要点"))
        XCTAssertEqual(compacted.last?.content, history.last?.content)
    }

    // MARK: - 4. Persistent Memory Tool & System Prompt Injection

    func testRememberPreferencePersistsAcrossTurnsAndInjectsSystemPrompt() async throws {
        let fixture = try await makeFixture()

        let saveOut = await fixture.toolbox.invoke(
            "remember_preference",
            arguments: [
                "action": .string("save"),
                "key": .string("偏好类型"),
                "content": .string("喜欢硬核科幻与诺兰电影，不看恐怖片"),
            ]
        )
        XCTAssertTrue(saveOut.success)

        let listOut = await fixture.toolbox.invoke("remember_preference", arguments: ["action": .string("list")])
        XCTAssertTrue(listOut.success)
        XCTAssertEqual(listOut.output["count"]?.intValue, 1)

        let memoryOut = await fixture.toolbox.invoke("get_watch_memory", arguments: [:])
        XCTAssertTrue(memoryOut.success)
        let savedMemories = memoryOut.output["savedPreferences"]?.objectListValue ?? []
        XCTAssertEqual(savedMemories.count, 1)
        XCTAssertEqual(savedMemories.first?["key"]?.stringValue, "偏好类型")

        let prompt = await AgentSystemPromptBuilder.build(toolbox: fixture.toolbox)
        XCTAssertTrue(prompt.contains("喜欢硬核科幻与诺兰电影"))
        XCTAssertTrue(prompt.contains("以本轮最新指令为准"))

        let delOut = await fixture.toolbox.invoke(
            "remember_preference",
            arguments: ["action": .string("delete"), "key": .string("偏好类型")]
        )
        XCTAssertTrue(delOut.success)
        let afterDelete = try await fixture.memoryStore.listAll()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    // MARK: - 5. Streaming Reasoning, Auto-Retry, Concurrent Read Tools & Step Budget Synthesis

    private final class ScriptedResponseTransport: HTTPTransport, @unchecked Sendable {
        enum Step {
            case status(Int, String)
            case sse(String)
        }
        private let lock = NSLock()
        private var steps: [Step]
        private(set) var requestBodies: [[String: Any]] = []

        init(_ steps: [Step]) {
            self.steps = steps
        }

        func send(_ request: URLRequest) async throws -> HTTPResponseData {
            let next: Step = lock.withLock {
                if let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    requestBodies.append(json)
                }
                return steps.isEmpty ? .sse("data: [DONE]\n\n") : steps.removeFirst()
            }
            switch next {
            case .status(let code, let body):
                return HTTPResponseData(statusCode: code, body: Data(body.utf8))
            case .sse(let sse):
                return HTTPResponseData(statusCode: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
            }
        }
    }

    func testAutoRetryReasoningStreamingAndConcurrentReadToolOrder() async throws {
        let fixture = try await makeFixture()
        let firstToolRound = """
        data: {"choices":[{"delta":{"reasoning_content":"先同时查询片库和观看记忆。"}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"search_library","arguments":"{\\"query\\":\\"沙丘\\"}"}},{"index":1,"id":"c2","type":"function","function":{"name":"get_watch_memory","arguments":"{}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """
        let finalRound = """
        data: {"choices":[{"delta":{"reasoning_content":"结果齐备，总结回答。"}}]}

        data: {"choices":[{"delta":{"content":"找到《沙丘2》，并已读取观看记忆。"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let transport = ScriptedResponseTransport([
            .status(503, #"{"error":{"message":"Service temporarily overloaded"}}"#),
            .sse(firstToolRound),
            .sse(finalRound),
        ])
        let client = OpenAICompatibleLlmClient(apiKey: "sk-test-key-000000000000", transport: transport)
        let loop = AgentLoop(
            toolbox: fixture.toolbox,
            llmClient: client,
            retryDelaysNanoseconds: [0, 0]
        )

        let events = await collect(loop.runTurn(prompt: "帮我查沙丘并看下我的观看记忆"))

        var reasoningText = ""
        var finalText = ""
        var toolNames: [String] = []
        for event in events {
            switch event {
            case .reasoningDelta(let delta): reasoningText += delta
            case .turnComplete(let text, let traces, _, _):
                finalText = text
                toolNames = traces.map(\.toolName)
            case .error(let msg, _, _):
                XCTFail("自动重试后不应失败：\(msg)")
            default:
                break
            }
        }

        XCTAssertTrue(reasoningText.contains("先同时查询片库"))
        XCTAssertEqual(finalText, "找到《沙丘2》，并已读取观看记忆。")
        XCTAssertEqual(toolNames, ["search_library", "get_watch_memory"])

        // 确认第 3 次请求里两条 tool 消息严格保持 c1 -> c2 顺序
        let lastMessages = try XCTUnwrap(transport.requestBodies.last?["messages"] as? [[String: Any]])
        let toolMsgs = lastMessages.filter { ($0["role"] as? String) == "tool" }
        XCTAssertEqual(toolMsgs.compactMap { $0["tool_call_id"] as? String }, ["c1", "c2"])
    }

    func testStepBudgetExhaustionRunsFinalSynthesisWithoutTools() async throws {
        let fixture = try await makeFixture()
        let toolRound = """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"search_library","arguments":"{\\"query\\":\\"沙丘\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """
        let synthesisRound = """
        data: {"choices":[{"delta":{"content":"根据已查到的信息，片库里有《沙丘2》。"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let transport = ScriptedResponseTransport([.sse(toolRound), .sse(synthesisRound)])
        let client = OpenAICompatibleLlmClient(apiKey: "sk-test-key-000000000000", transport: transport)
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client, maxSteps: 1, retryDelaysNanoseconds: [])

        let events = await collect(loop.runTurn(prompt: "帮我查沙丘"))
        guard case .turnComplete(let text, _, _, _)? = events.last else {
            return XCTFail("应返回 turnComplete")
        }
        XCTAssertTrue(text.contains("《沙丘2》"))
        // 收敛请求不应再下发 tools，确保模型直接生成最终文本
        let synthesisBody = try XCTUnwrap(transport.requestBodies.last)
        XCTAssertNil(synthesisBody["tools"])
    }

    func testLoopBlocksRepeatedNoProgressToolCallAndRecoversInEndToEndTurn() async throws {
        let fixture = try await makeFixture()
        let repeatedSearch = """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"search_library","arguments":"{\\"query\\":\\"不存在的电影\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """
        let finalReply = """
        data: {"choices":[{"delta":{"content":"片库里确实没有这部影片。"},"finish_reason":"stop"}]}

        data: [DONE]

        """
        let transport = ScriptedResponseTransport([
            .sse(repeatedSearch),
            .sse(repeatedSearch),
            .sse(repeatedSearch),
            .sse(repeatedSearch),
            .sse(finalReply),
        ])
        let client = OpenAICompatibleLlmClient(apiKey: "sk-test-key-000000000000", transport: transport)
        let loop = AgentLoop(toolbox: fixture.toolbox, llmClient: client, maxSteps: 8, retryDelaysNanoseconds: [])

        let events = await collect(loop.runTurn(prompt: "找不存在的电影"))
        guard case .turnComplete(let text, let traces, _, _)? = events.last else {
            return XCTFail("应返回 turnComplete")
        }
        XCTAssertEqual(text, "片库里确实没有这部影片。")
        XCTAssertTrue(traces.contains { !$0.succeeded && $0.outputSummary.contains("LOOP BLOCKED") })
    }

    func testAnthropicAndGeminiStreamingEmitReasoningDeltaWithoutPollutingText() async throws {
        let anthropicSse = """
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"先分析用户偏好"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"推荐《沙丘2》"}}

        """
        let anthropicClient = AnthropicLlmClient(
            apiKey: "sk-ant-test-00000000",
            transport: ScriptedResponseTransport([.sse(anthropicSse)])
        )
        var anthThinking = ""
        var anthText = ""
        for try await ev in try await anthropicClient.streamEvents(LlmRequest(messages: [LlmMessage(role: .user, text: "hi")])) {
            if case .reasoningDelta(let d) = ev { anthThinking += d }
            if case .textDelta(let d) = ev { anthText += d }
        }
        XCTAssertEqual(anthThinking, "先分析用户偏好")
        XCTAssertEqual(anthText, "推荐《沙丘2》")

        let geminiSse = """
        data: {"candidates":[{"content":{"parts":[{"text":"思考片段","thought":true},{"text":"正式答复"}]},"finishReason":"STOP"}]}

        """
        let geminiClient = GeminiLlmClient(
            apiKey: "AIzaTestKey00000000000",
            transport: ScriptedResponseTransport([.sse(geminiSse)])
        )
        var gemThinking = ""
        var gemText = ""
        for try await ev in try await geminiClient.streamEvents(LlmRequest(messages: [LlmMessage(role: .user, text: "hi")])) {
            if case .reasoningDelta(let d) = ev { gemThinking += d }
            if case .textDelta(let d) = ev { gemText += d }
        }
        XCTAssertEqual(gemThinking, "思考片段")
        XCTAssertEqual(gemText, "正式答复")
    }

    func testConversationStoreTruncateFromDeletesTargetAndFollowingMessages() async throws {
        let fixture = try await makeFixture()
        let store = AgentConversationStore(store: fixture.intel)
        let conv = try await store.create(id: "conv-trunc", title: "测试截断")
        try await store.appendMessage(conversationId: conv.id, id: "m1", role: .user, content: "问题1")
        try await store.appendMessage(conversationId: conv.id, id: "m2", role: .assistant, content: "回答1")
        try await store.appendMessage(conversationId: conv.id, id: "m3", role: .user, content: "问题2")
        try await store.appendMessage(conversationId: conv.id, id: "m4", role: .assistant, content: "回答2")

        try await store.truncateFrom(conversationId: conv.id, messageId: "m3")
        let remaining = try await store.listMessages(conv.id)
        XCTAssertEqual(remaining.map(\.id), ["m1", "m2"])
    }

    func testMissingExplicitMediaNeverPlaysUnrelatedRecentMovie() async throws {
        let fixture = try await makeFixture()
        let result = await fixture.toolbox.invoke("play_media", arguments: ["mediaId": .string("deleted")])
        XCTAssertFalse(result.success)
        XCTAssertTrue(result.resultItems.isEmpty)
        XCTAssertTrue(result.summary.contains("重新搜索"))
        let conflict = await fixture.toolbox.invoke("toggle_favorite", arguments: [
            "mediaId": .string("deleted"), "query": .string("沙丘2"), "favorite": .bool(true)
        ])
        XCTAssertFalse(conflict.success)
        let saved = try await fixture.mediaRepo.findById("m-dune")
        XCTAssertEqual(saved?.isFavorite, false)
    }

    func testResumeAndTitleSearchRemainAvailableWithoutAnExplicitID() async throws {
        let fixture = try await makeFixture()
        let noHistory = await fixture.toolbox.invoke("play_media", arguments: [:])
        XCTAssertTrue(noHistory.success)
        try await fixture.progressRepo.upsertProgress(
            PlaybackProgress(mediaId: "m-opp", positionMs: 70_000, durationMs: 6_000_000)
        )
        let resume = await fixture.toolbox.invoke("play_media", arguments: [:])
        XCTAssertEqual(resume.resultItems.first?.mediaId, "m-opp")
        XCTAssertEqual(resume.resultItems.first?.startMs, 70_000)
        let partial = await fixture.toolbox.invoke("play_media", arguments: ["query": .string("沙丘")])
        XCTAssertEqual(partial.resultItems.first?.mediaId, "m-dune")
        XCTAssertEqual(partial.resultItems.first?.metadata["isFavorite"], "false")
        let missing = await fixture.toolbox.invoke("play_media", arguments: ["query": .string("不存在的电影")])
        XCTAssertTrue(missing.resultItems.isEmpty)
    }

    func testOrdinalBoundariesAndEpisodeNames() {
        XCTAssertNil(AgentResultSelection("播放第2集"))
        XCTAssertNil(AgentResultSelection("播放《第二部》"))
        XCTAssertEqual(AgentResultSelection("打开第十一部")?.position, 11)
        XCTAssertEqual(AgentResultSelection("播放第两部")?.position, 2)
        XCTAssertEqual(AgentResultSelection("播放第十十部")?.position, 0)
        XCTAssertNil(AgentResultSelection("播放第1个")?.route(in: [.init(title: "无效", mediaId: " ")]))
    }

    func testFollowUpUsesExactCardOrderAndUpdatesFavorite() async throws {
        let fixture = try await makeFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox, isEntitled: false)
        let cards = [
            AgentResultItem(title: "同名电影", mediaId: "m-opp"),
            AgentResultItem(title: "同名电影", mediaId: "m-dune")
        ]
        for (prompt, target, state) in [("请帮我播放第二部", "m-dune", nil as Bool?),
                                       ("收藏第 1 个", "m-opp", true),
                                       ("取消收藏第一部", "m-opp", false)] {
            let events = await collect(loop.runTurn(prompt: prompt, previousResults: cards))
            guard case .turnComplete(_, let traces, let results, _)? = events.last else {
                return XCTFail(prompt)
            }
            XCTAssertEqual(traces.map(\.toolName), [state == nil ? "play_media" : "toggle_favorite"])
            XCTAssertEqual(results.map(\.mediaId), [target])
            if let state {
                let media = try await fixture.mediaRepo.findById(target)
                XCTAssertEqual(media?.isFavorite, state)
            } else {
                XCTAssertEqual(results.first?.metadata["autoPlay"], "true")
            }
        }
    }

    func testInvalidFollowUpAsksWithoutRunningTools() async throws {
        let fixture = try await makeFixture()
        let loop = AgentLoop(toolbox: fixture.toolbox)
        let cards = [AgentResultItem(title: "来源"), AgentResultItem(title: "电影", mediaId: "m-opp")]
        for prompt in ["播放第一个", "收藏第0部", "播放第十部", "播放第99部", "播放第99999999999999999999999部"] {
            let events = await collect(loop.runTurn(prompt: prompt, previousResults: cards))
            guard case .turnComplete(let text, let traces, let results, _)? = events.last else {
                return XCTFail(prompt)
            }
            XCTAssertTrue(text.contains("片名"), text)
            XCTAssertTrue(traces.isEmpty)
            XCTAssertTrue(results.isEmpty)
        }
    }
}
