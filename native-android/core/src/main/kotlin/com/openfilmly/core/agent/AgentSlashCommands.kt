package com.openfilmly.core.agent

/**
 * 媒体库智能 Agent 斜杠快捷指令定义与解析器。
 */
enum class AgentSlashCommand(
    val command: String,
    val title: String,
    val description: String
) {
    AUDIT("/audit", "体检媒体库", "扫描缺失海报、简介、未索引字幕与 4K/HDR 规格"),
    COLLECTIONS("/collections", "生成智能片单", "依据评分、画质与类型标签自动策展专题合集"),
    MEMORY("/memory", "回溯观影记忆", "总结近期观影足迹、完播率与重温偏好"),
    CLEAN("/clean", "整理元信息预览", "生成规范化标题清洗计划（需确认后应用）"),
    CLEAR("/clear", "清空当前会话", "新建或清空当前对话上下文");

    companion object {
        fun parse(input: String): Pair<AgentSlashCommand, String>? {
            val trimmed = input.trim()
            if (!trimmed.startsWith("/")) return null
            val token = trimmed.substringBefore(' ').lowercase()
            val arg = trimmed.substringAfter(' ', "").trim()
            val matched = entries.firstOrNull { it.command == token } ?: return null
            return matched to arg
        }
    }
}
