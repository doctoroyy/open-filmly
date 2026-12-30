package com.openfilmly.core.agent

import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem

/** 只允许引用紧邻当前输入的完整回复，空结果、错误或取消都使旧序号失效。 */
fun List<AgentConversationMessage>.previousAgentResults(): List<AgentResultItem> =
    lastOrNull()?.takeIf {
        it.role == AgentConversationRole.ASSISTANT && it.status == AgentConversationMessageStatus.COMPLETED
    }?.items.orEmpty()

/** 入口文案与实际指令分开，避免把说明文字当作命令参数。 */
data class AgentStarterSuggestion(val label: String, val prompt: String = label)

fun agentStarterSuggestions(resumeTitle: String?): List<AgentStarterSuggestion> = listOf(
    AgentStarterSuggestion("体检我的影视库健康度"),
    AgentStarterSuggestion(if (!resumeTitle.isNullOrBlank()) "继续播放《$resumeTitle》" else "推荐几部高分未看的科幻片"),
    AgentStarterSuggestion("查看已接入片源"),
    AgentStarterSuggestion("预览文件名整理方案", "/rename"),
)

/** 使用序号绑定卡片，避免按片名播放同名的另一部影片。 */
fun AgentConversationMessage.agentFollowUps(
    hasPlan: Boolean,
    hasModel: Boolean,
    isFavorite: (String) -> Boolean?,
): List<String> {
    if (role != AgentConversationRole.ASSISTANT || status != AgentConversationMessageStatus.COMPLETED) return emptyList()
    if (hasPlan) return if (hasModel) listOf("说明这批修改的影响") else emptyList()
    val first = items.firstOrNull()
    val id = first?.mediaId
    if (id.isNullOrBlank()) return listOf("查看已接入片源", "查看我的观看记忆与口味")
    val saved = isFavorite(id) ?: (first.metadata["isFavorite"] == "true")
    return buildList {
        add("播放第一部")
        add(if (saved) "取消收藏第一部" else "收藏第一部")
        if (!items.getOrNull(1)?.mediaId.isNullOrBlank()) add("播放第二部")
    }
}
