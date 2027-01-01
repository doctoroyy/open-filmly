import Foundation

// MARK: - Filmly Agent 斜杠命令（移植自 Flutter `agent_slash_command.dart`）
//
// 旧的 `AgentSlashCommand` 枚举（/collection、/compat、/index、/help …）保留给既有调用方；
// Agent 对话页与 `AgentLoop` 使用以下命令。

/// Filmly Agent 支持的斜杠命令类型。
public enum AgentSlashCommandType: String, CaseIterable, Sendable {
    case find
    case audit
    case recommend
    case rename
    case memory
    case clear
    case learning

    public var command: String { "/\(rawValue)" }
}

/// 斜杠命令元信息，用于命令面板提示与核心解析。
public struct AgentSlashCommandSpec: Identifiable, Hashable, Sendable {
    public let type: AgentSlashCommandType
    public let command: String
    public let title: String
    public let description: String
    public let usage: String
    public let argumentHint: String

    public var id: String { command }

    public init(
        type: AgentSlashCommandType,
        command: String,
        title: String,
        description: String,
        usage: String,
        argumentHint: String = ""
    ) {
        self.type = type
        self.command = command
        self.title = title
        self.description = description
        self.usage = usage
        self.argumentHint = argumentHint
    }
}

/// 解析后的斜杠命令调用。
public struct ParsedSlashCommand: Hashable, Sendable {
    public let spec: AgentSlashCommandSpec
    public let argument: String
    public let rawInput: String

    public var type: AgentSlashCommandType { spec.type }
}

/// 斜杠命令注册表与解析器。
public enum AgentSlashCommands {
    public static let all: [AgentSlashCommandSpec] = [
        AgentSlashCommandSpec(
            type: .find,
            command: "/find",
            title: "找片与场景",
            description: "按关键词、类型或对白检索本地媒体库",
            usage: "/find <关键词>",
            argumentHint: "例如：科幻、诺兰、2024"
        ),
        AgentSlashCommandSpec(
            type: .audit,
            command: "/audit",
            title: "媒体库体检",
            description: "只读检查元数据、重复文件、字幕与低画质问题",
            usage: "/audit"
        ),
        AgentSlashCommandSpec(
            type: .recommend,
            command: "/recommend",
            title: "观影推荐",
            description: "结合观看记录与评分推荐值得看的影片",
            usage: "/recommend [偏好]",
            argumentHint: "可选：科幻、轻松、未观看"
        ),
        AgentSlashCommandSpec(
            type: .rename,
            command: "/rename",
            title: "命名规范整理",
            description: "生成文件名规范化审批计划（dry-run，不直接改盘）",
            usage: "/rename [影片名]",
            argumentHint: "可选：指定影片或剧集标题"
        ),
        AgentSlashCommandSpec(
            type: .memory,
            command: "/memory",
            title: "观看记忆",
            description: "回顾最近观看记录、常看类型与继续播放列表",
            usage: "/memory"
        ),
        AgentSlashCommandSpec(
            type: .learning,
            command: "/learning",
            title: "偏好学习",
            description: "查看推断偏好，或开启、暂停和清除对话推断",
            usage: "/learning [status|on|off|clear]",
            argumentHint: "status、on、off 或 clear"
        ),
        AgentSlashCommandSpec(
            type: .clear,
            command: "/clear",
            title: "新对话",
            description: "清空当前上下文并开启一段新会话",
            usage: "/clear"
        ),
    ]

    private static let commandRegex = try! NSRegularExpression(
        pattern: #"^/([a-zA-Z0-9_-]+)(?:\s+([\s\S]*))?$"#
    )

    /// 解析用户输入是否为斜杠命令；若不匹配已注册命令则返回 nil。
    public static func parse(_ input: String) -> ParsedSlashCommand? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = commandRegex.firstMatch(in: trimmed, range: range),
              let nameRange = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        let name = trimmed[nameRange].lowercased()
        var argument = ""
        if match.range(at: 2).location != NSNotFound,
           let argRange = Range(match.range(at: 2), in: trimmed) {
            argument = trimmed[argRange].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let spec = all.first(where: { $0.type.rawValue == name }) else { return nil }
        return ParsedSlashCommand(spec: spec, argument: argument, rawInput: trimmed)
    }

    /// 根据当前输入框文本过滤匹配的斜杠命令，供 UI 弹出补全浮层。
    /// 当输入不是以 `/` 开头或已经包含空格（进入参数输入阶段）时返回空列表。
    public static func matchSuggestions(_ input: String) -> [AgentSlashCommandSpec] {
        var trimmedLeft = Substring(input)
        while let first = trimmedLeft.first, first.isWhitespace {
            trimmedLeft = trimmedLeft.dropFirst()
        }
        guard trimmedLeft.hasPrefix("/") else { return [] }
        if trimmedLeft.contains(" ") || trimmedLeft.contains("\n") { return [] }
        let prefix = trimmedLeft.lowercased()
        return all.filter { $0.command.hasPrefix(prefix) }
    }

    /// 点击命令面板条目后是否应直接发送（对应 Flutter `shouldSendSlashImmediately`）。
    public static func shouldSendImmediately(_ type: AgentSlashCommandType) -> Bool {
        switch type {
        case .audit, .rename, .memory, .clear: return true
        case .find, .recommend, .learning: return false
        }
    }
}
