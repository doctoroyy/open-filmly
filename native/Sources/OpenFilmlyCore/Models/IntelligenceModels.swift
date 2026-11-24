import Foundation

// MARK: - 任务调度与索引资产

/// 后台智能任务状态。
public enum AiJobStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case running
    case completed
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: return true
        case .pending, .running: return false
        }
    }

    public var displayLabel: String {
        switch self {
        case .pending: return "排队中"
        case .running: return "处理中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        }
    }
}

/// 后台智能任务类型。
public enum AiTaskType: String, Codable, Sendable, CaseIterable {
    case transcriptIngest = "transcript_ingest"
    case contentSegment = "content_segment"
    case embedding = "embedding"
    case technicalProfile = "technical_profile"
    case smartCollection = "smart_collection"
    case agentRun = "agent_run"
    case libraryHealth = "library_health"
    case metadataSuggest = "metadata_suggest"
    case companion = "companion"
    case indexLibrary = "index_library"
}

/// AI 后台作业记录。
public struct AiJob: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var taskType: AiTaskType
    public var mediaId: String?
    public var targetId: String?
    public var status: AiJobStatus
    public var progress: Double
    public var message: String?
    public var errorMessage: String?
    public var payloadJson: String?
    public var resultJson: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        taskType: AiTaskType,
        mediaId: String? = nil,
        targetId: String? = nil,
        status: AiJobStatus = .pending,
        progress: Double = 0,
        message: String? = nil,
        errorMessage: String? = nil,
        payloadJson: String? = nil,
        resultJson: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.taskType = taskType
        self.mediaId = mediaId
        self.targetId = targetId
        self.status = status
        self.progress = min(1.0, max(0.0, progress))
        self.message = message
        self.errorMessage = errorMessage
        self.payloadJson = payloadJson
        self.resultJson = resultJson
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 单个媒体条目对应的 AI 索引资产摘要。
public struct IntelligenceAsset: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String
    public var episodeId: String?
    public var sourceType: String
    public var language: String
    public var transcriptCount: Int
    public var segmentCount: Int
    public var embeddingCount: Int
    public var status: String
    public var checksum: String?
    public var indexedAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        episodeId: String? = nil,
        sourceType: String = "subtitle",
        language: String = "zh-CN",
        transcriptCount: Int = 0,
        segmentCount: Int = 0,
        embeddingCount: Int = 0,
        status: String = "ready",
        checksum: String? = nil,
        indexedAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.sourceType = sourceType
        self.language = language
        self.transcriptCount = transcriptCount
        self.segmentCount = segmentCount
        self.embeddingCount = embeddingCount
        self.status = status
        self.checksum = checksum
        self.indexedAt = indexedAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 字幕片段、结构段落与向量

/// 时间轴字幕 / 转录片段。
public struct TranscriptSegment: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String
    public var episodeId: String?
    public var sequence: Int
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var language: String
    public var speaker: String?

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        episodeId: String? = nil,
        sequence: Int,
        startMs: Int,
        endMs: Int,
        text: String,
        language: String = "und",
        speaker: String? = nil
    ) {
        self.id = id
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.sequence = sequence
        self.startMs = max(0, startMs)
        self.endMs = max(startMs, endMs)
        self.text = text
        self.language = language
        self.speaker = speaker
    }

    public var timeLabel: String {
        PlaybackProgress.formatClock(milliseconds: startMs)
    }
}

/// 剧情/结构片段（片头、前情提要、正片场景、高光或片尾演职员表）。
public struct ContentSegment: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String
    public var episodeId: String?
    public var kind: String
    public var startMs: Int
    public var endMs: Int
    public var confidence: Double
    public var title: String
    public var summary: String
    public var spoilerLevel: Int
    public var source: String

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        episodeId: String? = nil,
        kind: String,
        startMs: Int,
        endMs: Int,
        confidence: Double = 0.8,
        title: String,
        summary: String = "",
        spoilerLevel: Int = 0,
        source: String = "heuristic"
    ) {
        self.id = id
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.kind = kind
        self.startMs = max(0, startMs)
        self.endMs = max(startMs, endMs)
        self.confidence = min(1.0, max(0.0, confidence))
        self.title = title
        self.summary = summary
        self.spoilerLevel = spoilerLevel
        self.source = source
    }
}

/// 本地或远端生成的文本向量索引。
public struct EmbeddingItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String
    public var segmentId: String?
    public var text: String
    public var vector: [Double]
    public var model: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        segmentId: String? = nil,
        text: String,
        vector: [Double],
        model: String = "local-hashing-v1",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mediaId = mediaId
        self.segmentId = segmentId
        self.text = text
        self.vector = vector
        self.model = model
        self.createdAt = createdAt
    }

    /// 序列化浮点向量为紧凑 JSON 字符串以便存储于 SQLite。
    public func encodeVectorJson() -> String {
        guard let data = try? JSONEncoder().encode(vector),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    public static func decodeVectorJson(_ json: String) -> [Double] {
        guard let data = json.data(using: .utf8),
              let values = try? JSONDecoder().decode([Double].self, from: data) else {
            return []
        }
        return values
    }
}

// MARK: - 技术规格与观影行为记录

/// 媒体文件技术规格画像（编码、分辨率、HDR、音轨与兼容性评级）。
public struct MediaTechnicalProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: String { mediaId }
    public let mediaId: String
    public var container: String
    public var videoCodec: String
    public var audioCodec: String
    public var width: Int
    public var height: Int
    public var bitDepth: Int
    public var isHdr: Bool
    public var hdrFormat: String?
    public var audioChannels: Int
    public var fileSizeBytes: Int64
    public var durationMs: Int
    public var subtitleStreams: [String]
    public var compatibilityLevel: String
    public var notes: String?
    public var analyzedAt: Date

    public init(
        mediaId: String,
        container: String = "mp4",
        videoCodec: String = "h264",
        audioCodec: String = "aac",
        width: Int = 1920,
        height: Int = 1080,
        bitDepth: Int = 8,
        isHdr: Bool = false,
        hdrFormat: String? = nil,
        audioChannels: Int = 2,
        fileSizeBytes: Int64 = 0,
        durationMs: Int = 0,
        subtitleStreams: [String] = [],
        compatibilityLevel: String = "direct_play",
        notes: String? = nil,
        analyzedAt: Date = Date()
    ) {
        self.mediaId = mediaId
        self.container = container
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.width = width
        self.height = height
        self.bitDepth = bitDepth
        self.isHdr = isHdr
        self.hdrFormat = hdrFormat
        self.audioChannels = audioChannels
        self.fileSizeBytes = fileSizeBytes
        self.durationMs = durationMs
        self.subtitleStreams = subtitleStreams
        self.compatibilityLevel = compatibilityLevel
        self.notes = notes
        self.analyzedAt = analyzedAt
    }

    public var resolutionLabel: String {
        if width >= 3800 || height >= 2100 { return "4K UHD" }
        if width >= 1900 || height >= 1060 { return "1080p" }
        if width >= 1260 || height >= 700 { return "720p" }
        return width > 0 && height > 0 ? "\(width)×\(height)" : "未知分辨率"
    }
}

/// 用户观影与交互事件类型，用于个人观影记忆与推荐排序。
public enum WatchEventKind: String, Codable, Sendable, CaseIterable {
    case started
    case paused
    case resumed
    case seeked
    case skippedIntro = "skipped_intro"
    case skippedCredits = "skipped_credits"
    case completed
    case favorited
    case searched
    case askedAi = "asked_ai"
}

/// 单条观影 / 偏好行为日志。
public struct WatchEvent: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String
    public var episodeId: String?
    public var kind: WatchEventKind
    public var positionMs: Int
    public var durationMs: Int
    public var metadataJson: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        episodeId: String? = nil,
        kind: WatchEventKind,
        positionMs: Int = 0,
        durationMs: Int = 0,
        metadataJson: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.kind = kind
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.metadataJson = metadataJson
        self.createdAt = createdAt
    }
}

// MARK: - Media Agent 规划、执行与回滚

/// Media Agent 可执行操作类别。
public enum MediaAgentOperation: String, Codable, Sendable, CaseIterable {
    case auditLibrary = "audit_library"
    case fixNaming = "fix_naming"
    case buildSmartCollection = "build_smart_collection"
    case checkCompatibility = "check_compatibility"
    case syncMetadata = "sync_metadata"
    case cleanDuplicates = "clean_duplicates"
    case analyzeSubtitles = "analyze_subtitles"
    case indexIntelligence = "index_intelligence"
    case custom = "custom"

    public var displayName: String {
        switch self {
        case .auditLibrary: return "片库体检"
        case .fixNaming: return "规范化命名"
        case .buildSmartCollection: return "生成智能合集"
        case .checkCompatibility: return "兼容性巡检"
        case .syncMetadata: return "补全元数据"
        case .cleanDuplicates: return "清理重复项"
        case .analyzeSubtitles: return "字幕结构分析"
        case .indexIntelligence: return "构建 AI 索引"
        case .custom: return "自定义任务"
        }
    }
}

/// Agent 执行流水线状态。
public enum MediaAgentRunStatus: String, Codable, Sendable, CaseIterable {
    case draft
    case planned
    case awaitingApproval = "awaiting_approval"
    case executing
    case completed
    case failed
    case rolledBack = "rolled_back"
    case cancelled

    public var displayLabel: String {
        switch self {
        case .draft: return "草稿"
        case .planned: return "已生成方案"
        case .awaitingApproval: return "待确认执行"
        case .executing: return "执行中"
        case .completed: return "已完成"
        case .failed: return "失败"
        case .rolledBack: return "已回滚"
        case .cancelled: return "已取消"
        }
    }
}

/// 预览变更单条项（支持勾选启用与风险标识）。
public struct AgentPreviewItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String?
    public var title: String
    public var action: String
    public var beforeValue: String?
    public var afterValue: String?
    public var confidence: Double
    public var selected: Bool
    public var riskLevel: String

    public init(
        id: String = UUID().uuidString,
        mediaId: String? = nil,
        title: String,
        action: String,
        beforeValue: String? = nil,
        afterValue: String? = nil,
        confidence: Double = 0.9,
        selected: Bool = true,
        riskLevel: String = "low"
    ) {
        self.id = id
        self.mediaId = mediaId
        self.title = title
        self.action = action
        self.beforeValue = beforeValue
        self.afterValue = afterValue
        self.confidence = min(1.0, max(0.0, confidence))
        self.selected = selected
        self.riskLevel = riskLevel
    }
}

/// Agent 在执行修改前提交的结构化执行计划。
public struct MediaAgentPlan: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var operation: MediaAgentOperation
    public var title: String
    public var summary: String
    public var items: [AgentPreviewItem]
    public var estimatedChanges: Int
    public var requiresApproval: Bool
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        operation: MediaAgentOperation,
        title: String,
        summary: String,
        items: [AgentPreviewItem] = [],
        estimatedChanges: Int? = nil,
        requiresApproval: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.operation = operation
        self.title = title
        self.summary = summary
        self.items = items
        self.estimatedChanges = estimatedChanges ?? items.count
        self.requiresApproval = requiresApproval
        self.createdAt = createdAt
    }
}

/// Agent 运行实例与回滚快照引用。
public struct MediaAgentRun: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var conversationId: String?
    public var operation: MediaAgentOperation
    public var status: MediaAgentRunStatus
    public var prompt: String
    public var plan: MediaAgentPlan?
    public var backupPath: String?
    public var appliedCount: Int
    public var errorMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        conversationId: String? = nil,
        operation: MediaAgentOperation,
        status: MediaAgentRunStatus = .planned,
        prompt: String,
        plan: MediaAgentPlan? = nil,
        backupPath: String? = nil,
        appliedCount: Int = 0,
        errorMessage: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.conversationId = conversationId
        self.operation = operation
        self.status = status
        self.prompt = prompt
        self.plan = plan
        self.backupPath = backupPath
        self.appliedCount = appliedCount
        self.errorMessage = errorMessage
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 智能合集

/// 基于规则或 AI 语义聚合生成的智能影单。
public struct SmartCollection: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var description: String
    public var query: String
    public var ruleJson: String?
    public var mediaIds: [String]
    public var isPinned: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        description: String = "",
        query: String,
        ruleJson: String? = nil,
        mediaIds: [String] = [],
        isPinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.query = query
        self.ruleJson = ruleJson
        self.mediaIds = mediaIds
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - 多轮对话工作台模型

/// 会话角色。
public enum AgentConversationRole: String, Codable, Sendable {
    case user
    case assistant
    case system
    case tool
}

/// 单条消息流式生成状态。
public enum AgentConversationMessageStatus: String, Codable, Sendable {
    case streaming
    case completed
    case error
    case cancelled
}

/// 消息附带的可点击快捷动作按钮。
public struct AgentResultAction: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var label: String
    public var actionType: String
    public var targetId: String?
    public var payloadJson: String?

    public init(
        id: String = UUID().uuidString,
        label: String,
        actionType: String,
        targetId: String? = nil,
        payloadJson: String? = nil
    ) {
        self.id = id
        self.label = label
        self.actionType = actionType
        self.targetId = targetId
        self.payloadJson = payloadJson
    }
}

/// 语义检索或字幕引用证据卡片。
public struct AgentResultEvidence: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String?
    public var title: String
    public var snippet: String
    public var timestampMs: Int?
    public var score: Double

    public init(
        id: String = UUID().uuidString,
        mediaId: String? = nil,
        title: String,
        snippet: String,
        timestampMs: Int? = nil,
        score: Double = 0
    ) {
        self.id = id
        self.mediaId = mediaId
        self.title = title
        self.snippet = snippet
        self.timestampMs = timestampMs
        self.score = score
    }
}

/// 结构化诊断结果列表条目。
public struct AgentResultItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var mediaId: String?
    public var badge: String?
    public var metadata: [String: String]

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        mediaId: String? = nil,
        badge: String? = nil,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.mediaId = mediaId
        self.badge = badge
        self.metadata = metadata
    }
}

/// Agent 工具调用轨迹，用于在对话流中展示调用透明性。
public struct AgentToolTrace: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var toolName: String
    public var argumentsJson: String
    public var outputSummary: String
    public var durationMs: Int
    public var succeeded: Bool

    public init(
        id: String = UUID().uuidString,
        toolName: String,
        argumentsJson: String = "{}",
        outputSummary: String = "",
        durationMs: Int = 0,
        succeeded: Bool = true
    ) {
        self.id = id
        self.toolName = toolName
        self.argumentsJson = argumentsJson
        self.outputSummary = outputSummary
        self.durationMs = max(0, durationMs)
        self.succeeded = succeeded
    }
}

/// 对话线程元数据。
public struct AgentConversation: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var pinnedMediaId: String?
    public var lastMessagePreview: String
    public var messageCount: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        title: String = "新对话",
        pinnedMediaId: String? = nil,
        lastMessagePreview: String = "",
        messageCount: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.pinnedMediaId = pinnedMediaId
        self.lastMessagePreview = lastMessagePreview
        self.messageCount = messageCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// 对话消息实体。
public struct AgentConversationMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var conversationId: String
    public var role: AgentConversationRole
    public var content: String
    public var status: AgentConversationMessageStatus
    public var runId: String?
    public var items: [AgentResultItem]
    public var evidences: [AgentResultEvidence]
    public var actions: [AgentResultAction]
    public var toolTraces: [AgentToolTrace]
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        conversationId: String,
        role: AgentConversationRole,
        content: String,
        status: AgentConversationMessageStatus = .completed,
        runId: String? = nil,
        items: [AgentResultItem] = [],
        evidences: [AgentResultEvidence] = [],
        actions: [AgentResultAction] = [],
        toolTraces: [AgentToolTrace] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.content = content
        self.status = status
        self.runId = runId
        self.items = items
        self.evidences = evidences
        self.actions = actions
        self.toolTraces = toolTraces
        self.createdAt = createdAt
    }
}

// MARK: - Ask Filmly 与防剧透伴看响应

/// 语义引用出处（支持点击跳转具体作品或字幕时间戳）。
public struct Citation: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var mediaId: String
    public var title: String
    public var episodeId: String?
    public var timestampMs: Int?
    public var excerpt: String
    public var score: Double

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        title: String,
        episodeId: String? = nil,
        timestampMs: Int? = nil,
        excerpt: String,
        score: Double = 0
    ) {
        self.id = id
        self.mediaId = mediaId
        self.title = title
        self.episodeId = episodeId
        self.timestampMs = timestampMs
        self.excerpt = excerpt
        self.score = score
    }
}

/// Ask Filmly 语义问答结果。
public struct AskFilmlyResult: Codable, Hashable, Sendable {
    public var query: String
    public var answer: String
    public var citations: [Citation]
    public var matchedMediaIds: [String]
    public var usedRemoteLlm: Bool

    public init(
        query: String,
        answer: String,
        citations: [Citation] = [],
        matchedMediaIds: [String] = [],
        usedRemoteLlm: Bool = false
    ) {
        self.query = query
        self.answer = answer
        self.citations = citations
        self.matchedMediaIds = matchedMediaIds
        self.usedRemoteLlm = usedRemoteLlm
    }
}

/// 播放器内防剧透伴看响应。
public struct CompanionResponse: Codable, Hashable, Sendable {
    public var mediaId: String
    public var question: String
    public var answer: String
    public var spoilerSafe: Bool
    public var maxSafeProgressFraction: Double
    public var citations: [Citation]
    public var filteredSegmentCount: Int

    public init(
        mediaId: String,
        question: String,
        answer: String,
        spoilerSafe: Bool = true,
        maxSafeProgressFraction: Double = 1.0,
        citations: [Citation] = [],
        filteredSegmentCount: Int = 0
    ) {
        self.mediaId = mediaId
        self.question = question
        self.answer = answer
        self.spoilerSafe = spoilerSafe
        self.maxSafeProgressFraction = min(1.0, max(0.0, maxSafeProgressFraction))
        self.citations = citations
        self.filteredSegmentCount = filteredSegmentCount
    }
}
