import Foundation
import XCTest
@testable import OpenFilmlyCore

final class AgentRuntimeTests: XCTestCase {
    func testEveryShortcutHasMatchingTitleAndUsageHint() {
        let expected = ["片库体检", "规范标题", "创建智能合集", "兼容性巡检", "构建 AI 索引", "观影记忆画像", "指令帮助"]
        let keywords = ["重复", "回滚", "/collection", "HDR", "字幕", "偏好", "指令"]
        XCTAssertEqual(AgentSlashCommand.allCases.map(\.title), expected)
        for (command, keyword) in zip(AgentSlashCommand.allCases, keywords) {
            XCTAssertTrue(command.usageHint.contains(keyword), command.rawValue)
        }
    }

    func testSlashCommandsAndPlanner() {
        let parsedCollection = AgentSlashCommand.parse("/collection 科幻经典 科幻")
        XCTAssertEqual(parsedCollection.command, .collection)
        XCTAssertEqual(parsedCollection.argument, "科幻经典 科幻")

        XCTAssertFalse(AgentSlashCommand.matching(prefix: "/re").isEmpty)
        XCTAssertEqual(LocalRuleAgentPlanner.resolveAction(for: "/audit")?.toolName, "audit_library")
        XCTAssertEqual(LocalRuleAgentPlanner.resolveAction(for: "/rename")?.toolName, "propose_rename")
    }

    func testAgentRenamePlanApprovalExecutionAndFullRollback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_agent_snap_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let appDb = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let mediaRepo = MediaRepository(appDatabase: appDb)

        let originalTitle = "Inception.2010.2160p.UHD.BluRay.x265-WiKi"
        try await mediaRepo.upsertMedia(
            Media(id: "mov-inc", title: originalTitle, year: "2010", type: .movie, path: "/Movies/inception.mkv")
        )

        let service = AgentConversationService(appDatabase: appDb, intelligenceStore: intel)
        let conv = try await intel.conversations.createConversation(title: "重命名治理")

        // 1. 通过斜杠指令触发 /rename 生成待审批计划
        let reply = try await service.sendMessage(conversationId: conv.id, prompt: "/rename")
        let runId = try XCTUnwrap(reply.runId)
        let pendingRun = try await intel.agentRuns.findById(runId)
        XCTAssertEqual(pendingRun?.status, .awaitingApproval)
        XCTAssertEqual(pendingRun?.plan?.items.first?.afterValue, "Inception")

        // 数据库尚未变更
        let untouched = try await mediaRepo.findById("mov-inc")
        XCTAssertEqual(untouched?.title, originalTitle)

        // 2. 审批执行
        let coordinator = AgentLoopCoordinator(appDatabase: appDb, intelligenceStore: intel, snapshotDirectory: tempDir)
        let executed = try await coordinator.approveAndExecute(runId: runId)
        XCTAssertEqual(executed.status, .completed)
        XCTAssertEqual(executed.appliedCount, 1)
        let renamed = try await mediaRepo.findById("mov-inc")
        XCTAssertEqual(renamed?.title, "Inception")

        // 3. 一键回滚应还原原始标题
        let rolledBack = try await coordinator.rollback(runId: runId)
        XCTAssertEqual(rolledBack.status, .rolledBack)
        let restored = try await mediaRepo.findById("mov-inc")
        XCTAssertEqual(restored?.title, originalTitle)

        await appDb.close()
        await intel.database.close()
    }

    func testAgentConversationWithRemoteLlmToolCalling() async throws {
        let appDb = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let mediaRepo = MediaRepository(appDatabase: appDb)
        try await mediaRepo.upsertMedia(
            Media(id: "m1", title: "Arrival", year: "2016", type: .movie, path: "/Movies/Arrival.mkv")
        )

        let transport = MockHTTPTransport { req in
            let bodyStr = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
            if bodyStr.contains("已调用工具执行结果") {
                return HTTPResponseData(statusCode: 200, body: Data("""
                {"choices":[{"message":{"role":"assistant","content":"已完成片库巡检，当前有 1 部影片缺少海报。"},"finish_reason":"stop"}]}
                """.utf8))
            }
            return HTTPResponseData(statusCode: 200, body: Data("""
            {"choices":[{"message":{"role":"assistant","content":"","tool_calls":[{"id":"c1","type":"function","function":{"name":"audit_library","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}
            """.utf8))
        }

        let llm = OpenAICompatibleLlmClient(apiKey: "sk-demo", transport: transport)
        let service = AgentConversationService(appDatabase: appDb, intelligenceStore: intel)
        let msg = try await service.sendMessage(
            conversationId: "conv-ai",
            prompt: "帮我全面检查下片库有什么问题",
            llmClient: llm,
            isEntitled: true
        )

        XCTAssertTrue(msg.content.contains("缺少海报"))
        XCTAssertEqual(msg.toolTraces.first?.toolName, "audit_library")
        XCTAssertEqual(msg.items.count, 1)

        await appDb.close()
        await intel.database.close()
    }
}
