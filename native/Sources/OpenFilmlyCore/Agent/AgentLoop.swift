import Foundation

// MARK: - 本地确定性规则规划器

public enum LocalRuleAgentPlanner {
    /// 根据斜杠指令或自然语言关键词决定本地工具流水线（无外网 LLM 或斜杠快捷触发时使用）。
    public static func resolveAction(for prompt: String) -> (toolName: String, arguments: [String: Any], operation: MediaAgentOperation)? {
        let parsed = AgentSlashCommand.parse(prompt)
        if let cmd = parsed.command {
            switch cmd {
            case .audit:
                return ("audit_library", [:], .auditLibrary)
            case .rename:
                return ("propose_rename", [:], .fixNaming)
            case .compat:
                return ("check_compatibility", [:], .checkCompatibility)
            case .index:
                return ("index_library", [:], .indexIntelligence)
            case .memory:
                return ("refresh_memory", [:], .custom)
            case .collection:
                let tokens = parsed.argument.split(separator: " ", maxSplits: 1).map(String.init)
                let name = tokens.first ?? "智能影单"
                let q = tokens.count > 1 ? tokens[1] : name
                return ("build_smart_collection", ["name": name, "query": q], .buildSmartCollection)
            case .help:
                return nil
            }
        }

        let lower = prompt.lowercased()
        if lower.contains("体检") || lower.contains("重复") || lower.contains("健康") {
            return ("audit_library", [:], .auditLibrary)
        }
        if lower.contains("重命名") || lower.contains("规范") || lower.contains("文件名") {
            return ("propose_rename", [:], .fixNaming)
        }
        if lower.contains("兼容") || lower.contains("codec") || lower.contains("hdr") || lower.contains("编码") {
            return ("check_compatibility", [:], .checkCompatibility)
        }
        if lower.contains("索引") || lower.contains("index") {
            return ("index_library", [:], .indexIntelligence)
        }
        if lower.contains("记忆") || lower.contains("偏好") || lower.contains("口味") {
            return ("refresh_memory", [:], .custom)
        }
        if lower.contains("合集") || lower.contains("影单") {
            return ("build_smart_collection", ["name": "精选推荐合集", "query": prompt], .buildSmartCollection)
        }
        return ("search_library", ["query": prompt], .custom)
    }
}

// MARK: - Media Agent 规划、审批、执行与回滚流水线

/// 管理可预览、可持久化备份并可完整回滚的媒体库 Agent 执行周期。
public final class AgentLoopCoordinator: Sendable {
    private let appDatabase: AppDatabase
    private let intelligenceStore: IntelligenceStore
    private let registry: AgentToolRegistry
    private let transfer: DatabaseTransferService
    private let snapshotDirectory: URL

    public init(
        appDatabase: AppDatabase,
        intelligenceStore: IntelligenceStore,
        snapshotDirectory: URL? = nil
    ) {
        self.appDatabase = appDatabase
        self.intelligenceStore = intelligenceStore
        self.registry = AgentToolRegistry(
            mediaRepository: MediaRepository(appDatabase: appDatabase),
            intelligenceStore: intelligenceStore
        )
        self.transfer = DatabaseTransferService(appDatabase: appDatabase)
        self.snapshotDirectory = snapshotDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenFilmlyAgentSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.snapshotDirectory, withIntermediateDirectories: true)
    }

    /// 审批并执行指定 `MediaAgentRun` 中的选中计划项；执行前自动导出 JSON 安全快照以支持秒级完整回滚。
    public func approveAndExecute(runId: String, selectedItemIds: Set<String>? = nil) async throws -> MediaAgentRun {
        guard var run = try await intelligenceStore.agentRuns.findById(runId),
              var plan = run.plan else {
            throw NSError(domain: "AgentLoopCoordinator", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "找不到待执行的 Agent 计划（runId: \(runId)）",
            ])
        }

        run.status = .executing
        run.updatedAt = Date()
        try await intelligenceStore.agentRuns.upsert(run)

        // 执行前保存轻量 JSON 状态快照（兼容内存库与磁盘库）
        let bundle = try await transfer.exportJsonBundle()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let snapshotData = try encoder.encode(bundle)
        let snapshotURL = snapshotDirectory.appendingPathComponent("snapshot_\(runId).json")
        try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        try snapshotData.write(to: snapshotURL, options: [.atomic])
        run.backupPath = snapshotURL.path

        var applied = 0
        for index in plan.items.indices {
            let item = plan.items[index]
            let isSelected = selectedItemIds?.contains(item.id) ?? item.selected
            plan.items[index].selected = isSelected
            guard isSelected, let mediaId = item.mediaId else { continue }

            if item.action == "rename_title", let after = item.afterValue, !after.isEmpty,
               var media = try await registry.mediaRepository.findById(mediaId) {
                media.title = after
                media.lastUpdated = FilmlyDateCoding.libraryString(from: Date())
                try await registry.mediaRepository.upsertMedia(media)
                applied += 1
            }
        }

        run.plan = plan
        run.appliedCount = applied
        run.status = .completed
        run.updatedAt = Date()
        try await intelligenceStore.agentRuns.upsert(run)
        return run
    }

    /// 从执行前的快照彻底回滚媒体库状态。
    public func rollback(runId: String) async throws -> MediaAgentRun {
        guard var run = try await intelligenceStore.agentRuns.findById(runId) else {
            throw NSError(domain: "AgentLoopCoordinator", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "找不到对应的运行记录（runId: \(runId)）",
            ])
        }
        guard let backupPath = run.backupPath, FileManager.default.fileExists(atPath: backupPath) else {
            throw NSError(domain: "AgentLoopCoordinator", code: 410, userInfo: [
                NSLocalizedDescriptionKey: "回滚快照文件已丢失或从未生成",
            ])
        }

        let data = try Data(contentsOf: URL(fileURLWithPath: backupPath))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(LibraryExportBundle.self, from: data)
        try await transfer.importJsonBundle(bundle, replaceExisting: true)

        run.status = .rolledBack
        run.updatedAt = Date()
        try await intelligenceStore.agentRuns.upsert(run)
        return run
    }
}

// MARK: - 多轮对话编排服务（支持 LLM Function Calling 与本地规则兜底）

/// 统一驱动 AI 工作台的多轮对话流：消息持久化、工具调用轨迹、可审批计划创建与 LLM 汇总。
public final class AgentConversationService: Sendable {
    public let appDatabase: AppDatabase
    public let intelligenceStore: IntelligenceStore
    public let registry: AgentToolRegistry
    public let coordinator: AgentLoopCoordinator

    public init(appDatabase: AppDatabase, intelligenceStore: IntelligenceStore) {
        self.appDatabase = appDatabase
        self.intelligenceStore = intelligenceStore
        self.registry = AgentToolRegistry(
            mediaRepository: MediaRepository(appDatabase: appDatabase),
            intelligenceStore: intelligenceStore
        )
        self.coordinator = AgentLoopCoordinator(
            appDatabase: appDatabase,
            intelligenceStore: intelligenceStore
        )
    }

    public func sendMessage(
        conversationId: String,
        prompt: String,
        llmClient: LlmClient? = nil,
        isEntitled: Bool = true
    ) async throws -> AgentConversationMessage {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)

        // 确保对话存在
        let existingConvs = try await intelligenceStore.conversations.fetchConversations(limit: 200)
        if !existingConvs.contains(where: { $0.id == conversationId }) {
            let title = trimmed.isEmpty ? "新对话" : String(trimmed.prefix(24))
            _ = try await intelligenceStore.conversations.createConversation(id: conversationId, title: title)
        }

        let userMsg = AgentConversationMessage(
            conversationId: conversationId,
            role: .user,
            content: trimmed
        )
        try await intelligenceStore.conversations.appendMessage(userMsg)

        // 1. `/help` 特判
        let parsed = AgentSlashCommand.parse(trimmed)
        if parsed.command == .help {
            let helpLines = AgentSlashCommand.allCases.map { "• `\($0.rawValue)`（\($0.title)）：\($0.usageHint)" }
            let reply = AgentConversationMessage(
                conversationId: conversationId,
                role: .assistant,
                content: "可用工作台指令：\n" + helpLines.joined(separator: "\n")
            )
            try await intelligenceStore.conversations.appendMessage(reply)
            return reply
        }

        var collectedItems: [AgentResultItem] = []
        var collectedEvidences: [AgentResultEvidence] = []
        var collectedActions: [AgentResultAction] = []
        var collectedTraces: [AgentToolTrace] = []
        var createdRunId: String?
        var finalText = ""

        // 2. 若已解锁且明确传入 llmClient，且不是纯快捷斜杠命令，优先尝试多轮工具调用
        if isEntitled, let llmClient, parsed.command == nil {
            let history = try await intelligenceStore.conversations.fetchMessages(conversationId: conversationId)
            var llmMessages: [LlmMessage] = [
                LlmMessage(role: .system, text: "你是 Open Filmly 智能影视管家。请优先调用提供的工具检查片库、台词与编码兼容性，再用简体中文简明总结结论；若生成了修改方案，引导用户在预览卡片中确认执行。"),
            ]
            for msg in history.suffix(8) {
                llmMessages.append(
                    LlmMessage(
                        role: msg.role == .user ? .user : .assistant,
                        text: msg.content
                    )
                )
            }

            if let response = try? await llmClient.complete(
                LlmRequest(messages: llmMessages, temperature: 0.2, tools: AgentToolRegistry.declarations)
            ) {
                if !response.toolCalls.isEmpty {
                    var toolSummaries: [String] = []
                    for call in response.toolCalls.prefix(3) {
                        let out = try await registry.execute(toolName: call.name, arguments: call.decodedArguments())
                        collectedItems.append(contentsOf: out.items)
                        collectedEvidences.append(contentsOf: out.evidences)
                        collectedActions.append(contentsOf: out.actions)
                        collectedTraces.append(out.trace)
                        toolSummaries.append("[\(call.name)] \(out.summary)")

                        if let plan = out.plan {
                            let run = MediaAgentRun(
                                conversationId: conversationId,
                                operation: plan.operation,
                                status: .awaitingApproval,
                                prompt: trimmed,
                                plan: plan
                            )
                            try await intelligenceStore.agentRuns.upsert(run)
                            createdRunId = run.id
                            collectedActions.append(
                                AgentResultAction(label: "审批并执行方案", actionType: "approve_plan", targetId: run.id)
                            )
                        }
                    }

                    // 第二轮带回工具结果做最终自然语言回答
                    var round2 = llmMessages
                    round2.append(LlmMessage(role: .assistant, text: "已调用工具执行结果：\n" + toolSummaries.joined(separator: "\n")))
                    round2.append(LlmMessage(role: .user, text: "请基于以上真实工具输出，为用户提供清晰的结论与建议。"))
                    if let summaryResp = try? await llmClient.complete(LlmRequest(messages: round2, temperature: 0.2)),
                       !summaryResp.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        finalText = summaryResp.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        finalText = toolSummaries.joined(separator: "\n\n")
                    }
                } else if !response.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    finalText = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // 3. 本地确定性规则引擎执行（斜杠命令 / 离线兜底 / Mock 测试稳定路由）
        if finalText.isEmpty, let planned = LocalRuleAgentPlanner.resolveAction(for: trimmed) {
            let out = try await registry.execute(toolName: planned.toolName, arguments: planned.arguments)
            collectedItems = out.items
            collectedEvidences = out.evidences
            collectedActions = out.actions
            collectedTraces = [out.trace]
            finalText = out.summary

            if let plan = out.plan {
                let run = MediaAgentRun(
                    conversationId: conversationId,
                    operation: planned.operation,
                    status: .awaitingApproval,
                    prompt: trimmed,
                    plan: plan
                )
                try await intelligenceStore.agentRuns.upsert(run)
                createdRunId = run.id
                collectedActions.append(
                    AgentResultAction(label: "审批并执行（\(plan.items.count) 项）", actionType: "approve_plan", targetId: run.id)
                )
            }
        }

        let assistantMsg = AgentConversationMessage(
            conversationId: conversationId,
            role: .assistant,
            content: finalText.isEmpty ? "收到，暂无更多需要执行的操作。" : finalText,
            status: .completed,
            runId: createdRunId,
            items: collectedItems,
            evidences: collectedEvidences,
            actions: collectedActions,
            toolTraces: collectedTraces
        )
        try await intelligenceStore.conversations.appendMessage(assistantMsg)
        return assistantMsg
    }
}
