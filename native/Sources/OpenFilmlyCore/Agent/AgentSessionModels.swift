import Foundation

// MARK: - JSON 值辅助

public extension AnyCodableValue {
    /// 把 `JSONSerialization` 兼容的 Foundation 值包装为强类型 JSON 值。
    static func wrapping(_ value: Any?) -> AnyCodableValue {
        switch value {
        case nil, is NSNull:
            return .null
        case let value as AnyCodableValue:
            return value
        case let value as String:
            return .string(value)
        case let value as NSNumber:
            // 统一走 NSNumber：Swift 的 `as? Bool` 会把数值 0/1 误判为布尔。
            if CFGetTypeID(value) == CFBooleanGetTypeID() { return .bool(value.boolValue) }
            if CFNumberIsFloatType(value) { return .double(value.doubleValue) }
            return .int(value.intValue)
        case let value as [Any]:
            return .array(value.map { wrapping($0) })
        case let value as [String: Any]:
            return .object(value.mapValues { wrapping($0) })
        default:
            return .string(value.map { String(describing: $0) } ?? "")
        }
    }

    static func wrappingObject(_ value: [String: Any]) -> [String: AnyCodableValue] {
        value.mapValues { wrapping($0) }
    }

    var stringValue: String? {
        switch self {
        case .string(let value): return value
        case .int(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(value)
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var arrayValue: [AnyCodableValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: AnyCodableValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// 非空字符串列表（对应 Flutter `_stringList`）。
    var stringListValue: [String] {
        (arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
    }

    /// 对象列表（对应 Flutter `_mapList`）。
    var objectListValue: [[String: AnyCodableValue]] {
        (arrayValue ?? []).compactMap(\.objectValue)
    }
}

enum AgentJson {
    static func encode(_ object: [String: AnyCodableValue]) -> String {
        let raw = object.mapValues(\.rawFoundationValue)
        guard JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    static func decodeObject(_ raw: String?) -> [String: AnyCodableValue] {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return AnyCodableValue.wrappingObject(object)
    }
}

// MARK: - 结果卡片语义（在既有 `AgentResultItem.metadata` 上承载 Flutter 字段）

/// 点击结果卡片后的行为（对应 Flutter `AgentResultAction`）。
public enum AgentResultItemAction: String, Sendable {
    case openMedia
    case playAt
}

/// 结果卡片的证据等级（对应 Flutter `AgentResultEvidence`）。
public enum AgentResultItemEvidence: String, Sendable {
    case info
    case confirmed
    case candidate
    case unavailable

    public var label: String {
        switch self {
        case .info: return ""
        case .confirmed: return "确定"
        case .candidate: return "候选"
        case .unavailable: return "无法检查"
        }
    }
}

public extension AgentResultItem {
    /// 以 Flutter `AgentResultItem` 的字段构建；仅保存媒体 ID 与可选时间点，
    /// 播放地址与凭证在点击时重新解析，会话历史不会成为第二份敏感数据。
    init(
        action: AgentResultItemAction,
        mediaId: String,
        title: String,
        subtitle: String = "",
        category: String = "",
        evidence: AgentResultItemEvidence = .info,
        posterPath: String? = nil,
        startMs: Int? = nil,
        endMs: Int? = nil
    ) {
        var metadata: [String: String] = ["action": action.rawValue]
        if !category.isEmpty { metadata["category"] = category }
        if evidence != .info { metadata["evidence"] = evidence.rawValue }
        if let posterPath, !posterPath.isEmpty { metadata["posterPath"] = posterPath }
        if let startMs { metadata["startMs"] = String(startMs) }
        if let endMs { metadata["endMs"] = String(endMs) }
        self.init(
            title: title,
            subtitle: subtitle,
            mediaId: mediaId,
            badge: category.isEmpty ? nil : category,
            metadata: metadata
        )
    }

    var action: AgentResultItemAction {
        AgentResultItemAction(rawValue: metadata["action"] ?? "") ?? .openMedia
    }

    var category: String { metadata["category"] ?? badge ?? "" }

    var evidenceLevel: AgentResultItemEvidence {
        AgentResultItemEvidence(rawValue: metadata["evidence"] ?? "") ?? .info
    }

    var posterPath: String? {
        let value = metadata["posterPath"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : value
    }

    var startMs: Int? { metadata["startMs"].flatMap(Int.init) }
    var endMs: Int? { metadata["endMs"].flatMap(Int.init) }

    var isPlayable: Bool { action == .playAt && startMs != nil }

    /// 结果去重键（对应 Flutter `'${mediaId}|${action.name}|${startMs ?? ''}'`）。
    var dedupeKey: String {
        "\(mediaId ?? "")|\(action.rawValue)|\(startMs.map(String.init) ?? "")"
    }
}

// MARK: - 审批计划模型（移植自 Flutter `agent_models.dart` 的 MediaAgentPlan / MediaAgentRun）

/// 可审批的媒体库操作类别。
public enum AgentPlanOperation: String, Codable, Sendable, CaseIterable {
    case batchSubtitles
    case findDuplicates
    case inspectLowQuality
    case smartCollection
    case rematchMetadata
    case rebuildIntelligenceIndex
    case listUnwatched
    case customFilter
    case libraryReport
    /// 只生成命名建议与分步日志的 dry-run；写入 / 改名保持禁用。
    case namingDryRun

    public var label: String {
        switch self {
        case .batchSubtitles: return "批量生成字幕"
        case .findDuplicates: return "查找重复媒体"
        case .inspectLowQuality: return "检查低画质文件"
        case .smartCollection: return "建立智能合集"
        case .rematchMetadata: return "修正元数据匹配"
        case .rebuildIntelligenceIndex: return "修复 AI 索引"
        case .listUnwatched: return "列出长期未观看内容"
        case .customFilter: return "条件组合筛选报告"
        case .libraryReport: return "影视库全盘统计与健康度分析"
        case .namingDryRun: return "命名规范 dry-run"
        }
    }

    public var isReadOnly: Bool {
        switch self {
        case .findDuplicates, .inspectLowQuality, .listUnwatched, .customFilter, .libraryReport, .namingDryRun:
            return true
        case .batchSubtitles, .smartCollection, .rematchMetadata, .rebuildIntelligenceIndex:
            return false
        }
    }

    public var canUndo: Bool { self == .smartCollection }

    /// 确认前允许逐条排除预览行的计划类型。
    public var supportsPreviewExclusion: Bool {
        self == .namingDryRun || self == .smartCollection || self == .batchSubtitles
    }
}

public enum AgentPlanRunStatus: String, Codable, Sendable, CaseIterable {
    case planned
    case confirmed
    case running
    case succeeded
    case partial
    case failed
    case cancelled
    case undone
}

public struct AgentPlanPreviewItem: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String
    public var mediaId: String?
    public var path: String?

    public init(title: String, detail: String, mediaId: String? = nil, path: String? = nil) {
        self.title = title
        self.detail = detail
        self.mediaId = mediaId
        self.path = path
    }
}

public struct AgentPlan: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var operation: AgentPlanOperation
    public var title: String
    public var description: String
    public var preview: [AgentPlanPreviewItem]
    public var parameters: [String: AnyCodableValue]
    public var createdAt: Date

    public init(
        id: String,
        operation: AgentPlanOperation,
        title: String,
        description: String,
        preview: [AgentPlanPreviewItem],
        parameters: [String: AnyCodableValue] = [:],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.operation = operation
        self.title = title
        self.description = description
        self.preview = preview
        self.parameters = parameters
        self.createdAt = createdAt
    }
}

public struct AgentPlanRun: Identifiable, Hashable, Sendable {
    public let id: String
    public var conversationId: String?
    public var operation: AgentPlanOperation
    public var status: AgentPlanRunStatus
    public var plan: AgentPlan
    public var preview: [AgentPlanPreviewItem]
    public var result: [String: AnyCodableValue]
    public var error: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        conversationId: String? = nil,
        operation: AgentPlanOperation,
        status: AgentPlanRunStatus,
        plan: AgentPlan,
        preview: [AgentPlanPreviewItem],
        result: [String: AnyCodableValue] = [:],
        error: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.conversationId = conversationId
        self.operation = operation
        self.status = status
        self.plan = plan
        self.preview = preview
        self.result = result
        self.error = error
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 执行回执摘要（`result['summary']`）。
    public var resultSummary: String? { result["summary"]?.stringValue }
}

/// 计划服务抛出的可读错误（对应 Flutter 的 `StateError(message)`）。
public struct AgentPlanError: Error, LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

// MARK: - 统一流式事件协议（移植自 Flutter `agent_event.dart`）

/// 用于在 Agent Turn 执行中途取消生成的令牌。
public final class AgentCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [@Sendable () -> Void] = []

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        cancelled = true
        let pending = handlers
        handlers.removeAll()
        lock.unlock()
        pending.forEach { $0() }
    }

    /// 注册取消回调；若已取消则立即执行。
    public func onCancel(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            handler()
            return
        }
        handlers.append(handler)
        lock.unlock()
    }
}

/// Agent 运行错误细分类型，用于前端错误卡片展示针对性的修复操作。
public enum AgentErrorKind: String, Sendable {
    case auth
    case rateLimit
    case network
    case timeout
    case badRequest
    case server
    case notConfigured
    case notEntitled
    case unknown

    public init(_ kind: LlmErrorKind) {
        switch kind {
        case .auth: self = .auth
        case .rateLimit: self = .rateLimit
        case .network: self = .network
        case .timeout: self = .timeout
        case .badRequest: self = .badRequest
        case .server: self = .server
        case .notConfigured: self = .notConfigured
        case .notEntitled: self = .notEntitled
        case .unknown: self = .unknown
        }
    }
}

/// Filmly Agent 统一流式事件：无论底层是在线 ReAct 多轮循环还是本地离线执行器，均严格产出同一套事件流。
public enum AgentEvent: Sendable {
    /// 思考 / 规划阶段状态提示（轻量文案，不暴露内部隐藏提示词）。
    case thinking(String?)
    /// 模型原生思考 / 推理文本增量（用于可折叠思考块流式展示）。
    case reasoningDelta(String)
    /// 工具开始调用。
    case toolCallStart(callId: String, toolName: String, displayName: String, argumentsJson: String)
    /// 工具调用完成。
    case toolCallResult(
        callId: String,
        toolName: String,
        displayName: String,
        success: Bool,
        summary: String,
        durationMs: Int,
        resultItems: [AgentResultItem]
    )
    /// 写操作工具生成的审批提案（禁止静默写盘，必须经用户确认）。
    case planProposal(AgentPlan)
    /// 最终回答文本增量。
    case textDelta(String)
    /// 单轮 Agent Turn 正常完成。
    case turnComplete(finalText: String, toolTraces: [AgentToolTrace], resultItems: [AgentResultItem], plan: AgentPlan?)
    /// 错误或能力受限。
    case error(message: String, isMissingKey: Bool, kind: AgentErrorKind)
}

/// 回传给模型的唯一历史上下文：只包含用户与助手的可见文本，不含工具负载。
public struct AgentModelContextMessage: Hashable, Sendable {
    public let isModel: Bool
    public let content: String

    public init(isModel: Bool, content: String) {
        self.isModel = isModel
        self.content = content
    }
}
