import Foundation

/// 工具执行结构化返回值。
public struct AgentToolExecutionResult: Sendable {
    public let summary: String
    public let items: [AgentResultItem]
    public let evidences: [AgentResultEvidence]
    public let actions: [AgentResultAction]
    public let plan: MediaAgentPlan?
    public let trace: AgentToolTrace

    public init(
        summary: String,
        items: [AgentResultItem] = [],
        evidences: [AgentResultEvidence] = [],
        actions: [AgentResultAction] = [],
        plan: MediaAgentPlan? = nil,
        trace: AgentToolTrace
    ) {
        self.summary = summary
        self.items = items
        self.evidences = evidences
        self.actions = actions
        self.plan = plan
        self.trace = trace
    }
}

/// Filmly Agent 工具声明注册表与执行分发器。
public final class AgentToolRegistry: Sendable {
    public let mediaRepository: MediaRepository
    public let intelligenceStore: IntelligenceStore
    public let healthService: LibraryHealthService
    public let namingService: MediaNamingService
    public let searchService: SemanticSearchService
    public let memoryService: PersonalMemoryService
    public let collectionService: SmartCollectionService
    public let indexer: LibraryIntelligenceIndexer

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
        self.healthService = LibraryHealthService(mediaRepository: mediaRepository)
        self.namingService = MediaNamingService(mediaRepository: mediaRepository)
        self.searchService = SemanticSearchService(mediaRepository: mediaRepository, intelligenceStore: intelligenceStore)
        self.memoryService = PersonalMemoryService(mediaRepository: mediaRepository, intelligenceStore: intelligenceStore)
        self.collectionService = SmartCollectionService(mediaRepository: mediaRepository, intelligenceStore: intelligenceStore)
        self.indexer = LibraryIntelligenceIndexer(mediaRepository: mediaRepository, intelligenceStore: intelligenceStore)
    }

    public static let declarations: [LlmToolDeclaration] = [
        LlmToolDeclaration(
            name: "search_library",
            description: "按关键词、台词或剧情描述语义检索本地电影/剧集与引用时间戳",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([
                    "query": .object(["type": .string("string"), "description": .string("搜索关键词或台词描述")]),
                ]),
                "required": .array([.string("query")]),
            ]
        ),
        LlmToolDeclaration(
            name: "audit_library",
            description: "检查片库中的重复条目、缺失海报和脏标题",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ]
        ),
        LlmToolDeclaration(
            name: "propose_rename",
            description: "生成待用户审批的标题规范化重命名预览计划",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ]
        ),
        LlmToolDeclaration(
            name: "check_compatibility",
            description: "巡检所有媒体文件的视频/音频编码与直放兼容等级",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ]
        ),
        LlmToolDeclaration(
            name: "build_smart_collection",
            description: "根据名称和过滤关键词生成智能合集",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([
                    "name": .object(["type": .string("string")]),
                    "query": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("name"), .string("query")]),
            ]
        ),
        LlmToolDeclaration(
            name: "index_library",
            description: "为所有片库项目重建字幕片段与向量语义索引",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ]
        ),
        LlmToolDeclaration(
            name: "refresh_memory",
            description: "梳理并更新用户的个人观影偏好记忆画像",
            parametersJsonSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ]
        ),
    ]

    public func execute(toolName: String, arguments: [String: Any] = [:]) async throws -> AgentToolExecutionResult {
        let start = Date()
        let argsData = (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data("{}".utf8)
        let argsJson = String(data: argsData, encoding: .utf8) ?? "{}"

        switch toolName {
        case "search_library":
            let query = (arguments["query"] as? String) ?? ""
            let result = try await searchService.ask(query: query)
            let evidences = result.citations.map {
                AgentResultEvidence(
                    mediaId: $0.mediaId,
                    title: $0.title,
                    snippet: $0.excerpt,
                    timestampMs: $0.timestampMs,
                    score: $0.score
                )
            }
            let items = result.matchedMediaIds.compactMap { id -> AgentResultItem? in
                guard let cit = result.citations.first(where: { $0.mediaId == id }) else { return nil }
                return AgentResultItem(title: cit.title, subtitle: cit.excerpt, mediaId: id, badge: "命中")
            }
            let actions = result.matchedMediaIds.prefix(2).compactMap { id -> AgentResultAction? in
                guard let cit = result.citations.first(where: { $0.mediaId == id }) else { return nil }
                return AgentResultAction(label: "查看《\(cit.title)》", actionType: "open_media", targetId: id)
            }
            return AgentToolExecutionResult(
                summary: result.answer,
                items: items,
                evidences: evidences,
                actions: actions,
                trace: makeTrace(toolName, args: argsJson, summary: "命中 \(items.count) 条", start: start, ok: true)
            )

        case "audit_library":
            let report = try await healthService.audit()
            let items = report.issues.map {
                AgentResultItem(title: $0.title, subtitle: $0.detail, mediaId: $0.mediaId, badge: $0.category)
            }
            let summary = "片库共 \(report.totalItems) 部作品：发现疑似重复 \(report.duplicateCount) 项、缺少海报 \(report.missingPosterCount) 项、待规范命名 \(report.dirtyTitleCount) 项。"
            var actions: [AgentResultAction] = []
            if report.dirtyTitleCount > 0 {
                actions.append(AgentResultAction(label: "生成重命名方案", actionType: "run_command", payloadJson: "{\"command\":\"/rename\"}"))
            }
            return AgentToolExecutionResult(
                summary: summary,
                items: items,
                actions: actions,
                trace: makeTrace(toolName, args: argsJson, summary: summary, start: start, ok: true)
            )

        case "propose_rename":
            let previews = try await namingService.buildRenamePreviewItems()
            let plan = MediaAgentPlan(
                operation: .fixNaming,
                title: "标题规范化变更计划",
                summary: previews.isEmpty ? "当前所有标题均已规范，无需更改。" : "拟清洗 \(previews.count) 个包含发布组/分辨率标签的作品名称。",
                items: previews
            )
            let items = previews.map {
                AgentResultItem(title: $0.afterValue ?? $0.title, subtitle: "原名：\($0.beforeValue ?? $0.title)", mediaId: $0.mediaId, badge: "待命名")
            }
            return AgentToolExecutionResult(
                summary: plan.summary,
                items: items,
                plan: previews.isEmpty ? nil : plan,
                trace: makeTrace(toolName, args: argsJson, summary: "生成 \(previews.count) 项变更", start: start, ok: true)
            )

        case "check_compatibility":
            let all = try await mediaRepository.fetchAllMedia()
            var vlcCount = 0
            var items: [AgentResultItem] = []
            for m in all {
                let profile = PlaybackCompatibilityService.analyze(media: m)
                try await intelligenceStore.technicalProfiles.upsert(profile)
                if profile.compatibilityLevel != "direct_play" { vlcCount += 1 }
                items.append(
                    AgentResultItem(
                        title: m.title,
                        subtitle: "\(profile.resolutionLabel) · \(profile.videoCodec.uppercased())/\(profile.audioCodec.uppercased())",
                        mediaId: m.id,
                        badge: profile.compatibilityLevel == "direct_play" ? "AV直放" : "VLC硬解"
                    )
                )
            }
            let summary = "完成 \(all.count) 部作品编码巡检，其中 \(vlcCount) 部建议使用 VLCKit 直解。"
            return AgentToolExecutionResult(
                summary: summary,
                items: items,
                trace: makeTrace(toolName, args: argsJson, summary: summary, start: start, ok: true)
            )

        case "build_smart_collection":
            let name = (arguments["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let query = (arguments["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedName = (name?.isEmpty == false) ? name! : (query.isEmpty ? "精选智能合集" : "合集 · \(query)")
            let collection = try await collectionService.createOrUpdateCollection(name: resolvedName, query: query)
            let actions = [AgentResultAction(label: "打开合集「\(collection.name)」", actionType: "open_collection", targetId: collection.id)]
            let summary = "已创建智能合集「\(collection.name)」，共收录 \(collection.mediaIds.count) 部作品。"
            return AgentToolExecutionResult(
                summary: summary,
                actions: actions,
                trace: makeTrace(toolName, args: argsJson, summary: summary, start: start, ok: true)
            )

        case "index_library":
            let idxResult = try await indexer.indexAllMedia()
            let summary = "已完成 \(idxResult.indexedMediaCount) 部作品索引，提取 \(idxResult.totalTranscripts) 条字幕、\(idxResult.totalSegments) 个结构片段与 \(idxResult.totalEmbeddings) 条语义向量。"
            return AgentToolExecutionResult(
                summary: summary,
                trace: makeTrace(toolName, args: argsJson, summary: summary, start: start, ok: true)
            )

        case "refresh_memory":
            let profile = try await memoryService.refreshProfile()
            return AgentToolExecutionResult(
                summary: "个人观影记忆已更新：\(profile.summaryText)",
                trace: makeTrace(toolName, args: argsJson, summary: "事件数 \(profile.totalWatchEvents)", start: start, ok: true)
            )

        default:
            let msg = "未知工具名称：\(toolName)"
            return AgentToolExecutionResult(
                summary: msg,
                trace: makeTrace(toolName, args: argsJson, summary: msg, start: start, ok: false)
            )
        }
    }

    private func makeTrace(_ name: String, args: String, summary: String, start: Date, ok: Bool) -> AgentToolTrace {
        let elapsed = max(1, Int(Date().timeIntervalSince(start) * 1000))
        return AgentToolTrace(
            toolName: name,
            argumentsJson: args,
            outputSummary: summary,
            durationMs: elapsed,
            succeeded: ok
        )
    }
}
