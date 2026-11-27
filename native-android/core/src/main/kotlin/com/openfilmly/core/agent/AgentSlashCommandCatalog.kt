package com.openfilmly.core.agent

// ─────────────────────────────────────────────────────────────────────────────
// Filmly Agent 斜杠命令（移植自 Flutter `agent_slash_command.dart`）。
// Agent 对话页与 [AgentTurnLoop] 统一使用这里与 Flutter 完全一致的 6 条命令。
// ─────────────────────────────────────────────────────────────────────────────

/** Filmly Agent 支持的斜杠命令类型。 */
enum class AgentSlashCommandType(val rawValue: String) {
    FIND("find"),
    AUDIT("audit"),
    RECOMMEND("recommend"),
    RENAME("rename"),
    MEMORY("memory"),
    CLEAR("clear");

    val command: String get() = "/$rawValue"
}

/** 斜杠命令元信息，用于命令面板提示与核心解析。 */
data class AgentSlashCommandSpec(
    val type: AgentSlashCommandType,
    val command: String,
    val title: String,
    val description: String,
    val usage: String,
    val argumentHint: String = "",
)

/** 解析后的斜杠命令调用。 */
data class ParsedSlashCommand(
    val spec: AgentSlashCommandSpec,
    val argument: String,
    val rawInput: String,
) {
    val type: AgentSlashCommandType get() = spec.type
}

/** 斜杠命令注册表与解析器。 */
object AgentSlashCommands {
    val all: List<AgentSlashCommandSpec> = listOf(
        AgentSlashCommandSpec(
            type = AgentSlashCommandType.FIND,
            command = "/find",
            title = "找片与场景",
            description = "按关键词、类型或对白检索本地媒体库",
            usage = "/find <关键词>",
            argumentHint = "例如：科幻、诺兰、2024",
        ),
        AgentSlashCommandSpec(
            type = AgentSlashCommandType.AUDIT,
            command = "/audit",
            title = "媒体库体检",
            description = "只读检查元数据、重复文件、字幕与低画质问题",
            usage = "/audit",
        ),
        AgentSlashCommandSpec(
            type = AgentSlashCommandType.RECOMMEND,
            command = "/recommend",
            title = "观影推荐",
            description = "结合观看记录与评分推荐值得看的影片",
            usage = "/recommend [偏好]",
            argumentHint = "可选：科幻、轻松、未观看",
        ),
        AgentSlashCommandSpec(
            type = AgentSlashCommandType.RENAME,
            command = "/rename",
            title = "命名规范整理",
            description = "生成文件名规范化审批计划（dry-run，不直接改盘）",
            usage = "/rename [影片名]",
            argumentHint = "可选：指定影片或剧集标题",
        ),
        AgentSlashCommandSpec(
            type = AgentSlashCommandType.MEMORY,
            command = "/memory",
            title = "观看记忆",
            description = "回顾最近观看记录、常看类型与继续播放列表",
            usage = "/memory",
        ),
        AgentSlashCommandSpec(
            type = AgentSlashCommandType.CLEAR,
            command = "/clear",
            title = "新对话",
            description = "清空当前上下文并开启一段新会话",
            usage = "/clear",
        ),
    )

    private val commandRegex = Regex("""^/([a-zA-Z0-9_-]+)(?:\s+([\s\S]*))?$""")

    /** 解析用户输入是否为斜杠命令；若不匹配已注册命令则返回 null。 */
    fun parse(input: String): ParsedSlashCommand? {
        val trimmed = input.trim()
        if (!trimmed.startsWith("/")) return null
        val match = commandRegex.matchEntire(trimmed) ?: return null
        val name = match.groupValues[1].lowercase()
        val argument = match.groups[2]?.value?.trim().orEmpty()
        val spec = all.firstOrNull { it.type.rawValue == name } ?: return null
        return ParsedSlashCommand(spec = spec, argument = argument, rawInput = trimmed)
    }

    /**
     * 根据当前输入框文本过滤匹配的斜杠命令，供 UI 弹出补全浮层。
     * 当输入不是以 `/` 开头或已经包含空格（进入参数输入阶段）时返回空列表。
     */
    fun matchSuggestions(input: String): List<AgentSlashCommandSpec> {
        val trimmedLeft = input.trimStart()
        if (!trimmedLeft.startsWith("/")) return emptyList()
        if (trimmedLeft.contains(' ') || trimmedLeft.contains('\n')) return emptyList()
        val prefix = trimmedLeft.lowercase()
        return all.filter { it.command.startsWith(prefix) }
    }

    /** 点击命令面板条目后是否应直接发送（对应 Flutter `shouldSendSlashImmediately`）。 */
    fun shouldSendImmediately(type: AgentSlashCommandType): Boolean = when (type) {
        AgentSlashCommandType.AUDIT,
        AgentSlashCommandType.RENAME,
        AgentSlashCommandType.MEMORY,
        AgentSlashCommandType.CLEAR -> true

        AgentSlashCommandType.FIND,
        AgentSlashCommandType.RECOMMEND -> false
    }
}
