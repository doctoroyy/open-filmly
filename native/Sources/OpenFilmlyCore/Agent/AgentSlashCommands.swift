import Foundation

/// Filmly Agent 支持的快捷斜杠指令。
public enum AgentSlashCommand: String, CaseIterable, Codable, Sendable, Identifiable {
    case audit = "/audit"
    case rename = "/rename"
    case collection = "/collection"
    case compat = "/compat"
    case index = "/index"
    case memory = "/memory"
    case help = "/help"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .audit: return "片库体检"
        case .rename: return "规范标题"
        case .collection: return "创建智能合集"
        case .compat: return "兼容性巡检"
        case .index: return "构建 AI 索引"
        case .memory: return "观影记忆画像"
        case .help: return "指令帮助"
        }
    }

    public var usageHint: String {
        switch self {
        case .audit: return "检查重复入库、缺少海报和脏文件名"
        case .rename: return "生成可审批与一键回滚的命名清理方案"
        case .collection: return "示例：/collection 4K科幻 hdr 4k"
        case .compat: return "分析 HDR / MKV / TrueHD 硬解直放兼容性"
        case .index: return "提取外挂字幕与元数据构建语义检索索引"
        case .memory: return "根据最近观影与收藏生成个人偏好记忆"
        case .help: return "查看所有斜杠指令及功能说明"
        }
    }

    public var operation: MediaAgentOperation {
        switch self {
        case .audit: return .auditLibrary
        case .rename: return .fixNaming
        case .collection: return .buildSmartCollection
        case .compat: return .checkCompatibility
        case .index: return .indexIntelligence
        case .memory: return .custom
        case .help: return .custom
        }
    }

    /// 解析用户输入是否以斜杠指令开头，并拆分尾部参数。
    public static func parse(_ input: String) -> (command: AgentSlashCommand?, argument: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else {
            return (nil, trimmed)
        }
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let cmdToken = String(parts.first ?? "").lowercased()
        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (AgentSlashCommand(rawValue: cmdToken), arg)
    }

    /// 模糊联想补全匹配。
    public static func matching(prefix: String) -> [AgentSlashCommand] {
        let lower = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.hasPrefix("/") else { return [] }
        return allCases.filter { $0.rawValue.hasPrefix(lower) }
    }
}
