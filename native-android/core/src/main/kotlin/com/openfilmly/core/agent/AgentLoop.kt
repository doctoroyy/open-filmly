package com.openfilmly.core.agent

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.intelligence.AskFilmlyService
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.models.AgentConversation
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultAction
import com.openfilmly.core.models.AgentResultEvidence
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.core.models.MediaAgentRun
import com.openfilmly.core.models.PlaybackProgress

/**
 * 媒体助手 Agent 对话运行时循环：
 * 路由斜杠指令（/audit /collections /memory /clean /clear）与自然语言问答，持久化对话流与工具调用追踪。
 */
data class AgentTurnOutput(
    val userMessage: AgentConversationMessage,
    val assistantMessage: AgentConversationMessage,
    val proposedOrAppliedRun: MediaAgentRun? = null
)

class AgentLoop(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore,
    private val llmProvider: (() -> LlmClient?)? = null
) {
    val tools = AgentToolRegistry(mediaRepository, intelligenceStore)
    private val askService = AskFilmlyService(mediaRepository, intelligenceStore, llmProvider)

    suspend fun ensureConversation(conversationId: String, title: String = "媒体库智能管家"): AgentConversation {
        val existing = intelligenceStore.listConversations().firstOrNull { it.id == conversationId }
        if (existing != null) return existing
        val created = AgentConversation(id = conversationId, title = title)
        intelligenceStore.upsertConversation(created)
        return created
    }

    suspend fun sendMessage(
        conversationId: String,
        input: String
    ): AgentTurnOutput {
        val conv = ensureConversation(conversationId)
        val trimmed = input.trim()
        val now = System.currentTimeMillis()

        val userMsg = AgentConversationMessage(
            id = "msg-u-$now",
            conversationId = conv.id,
            role = AgentConversationRole.USER,
            content = trimmed,
            createdAtEpochMs = now
        )
        intelligenceStore.upsertConversationMessage(userMsg)

        val parsedSlash = AgentSlashCommand.parse(trimmed)
        var attachedRun: MediaAgentRun? = null
        val traces = mutableListOf<AgentToolTrace>()
        val resultItems = mutableListOf<AgentResultItem>()
        val evidences = mutableListOf<AgentResultEvidence>()
        val actions = mutableListOf<AgentResultAction>()

        val replyText: String = if (parsedSlash != null) {
            when (parsedSlash.first) {
                AgentSlashCommand.AUDIT -> {
                    val (plan, details) = tools.runLibraryAudit()
                    traces += AgentToolTrace(toolName = "library_audit", outputSummary = plan.summary)
                    resultItems += AgentResultItem(
                        title = plan.title,
                        subtitle = plan.summary,
                        badge = "体检"
                    )
                    details.forEachIndexed { i, d ->
                        evidences += AgentResultEvidence(title = "检查 #${i + 1}", snippet = d)
                    }
                    details.joinToString("\n") { "• $it" }
                }

                AgentSlashCommand.COLLECTIONS -> {
                    val (plan, count) = tools.generateSmartCollectionsPlan()
                    traces += AgentToolTrace(toolName = "smart_collections", outputSummary = "生成 $count 个片单")
                    plan.items.forEach { item ->
                        resultItems += AgentResultItem(
                            title = item.title,
                            subtitle = item.afterValue ?: "",
                            badge = item.beforeValue
                        )
                    }
                    if (count == 0) "当前媒体库片源不足，暂时未能生成专题片单。"
                    else "已为您自动更新 $count 组智能专题片单，可在首页或片库中直接查看。"
                }

                AgentSlashCommand.MEMORY -> {
                    val (plan, summary) = tools.summarizeMemory()
                    traces += AgentToolTrace(toolName = "memory_recall", outputSummary = plan.summary)
                    summary
                }

                AgentSlashCommand.CLEAN -> {
                    val run = tools.proposeTitleCleanupPlan(conv.id)
                    attachedRun = run
                    val plan = run.plan!!
                    traces += AgentToolTrace(toolName = "metadata_cleanup_preview", outputSummary = plan.summary)
                    plan.items.forEach { item ->
                        resultItems += AgentResultItem(
                            title = item.afterValue ?: item.title,
                            subtitle = "原标题：${item.beforeValue ?: item.title}",
                            mediaId = item.mediaId,
                            badge = "待应用"
                        )
                    }
                    if (plan.requiresApproval) {
                        actions += AgentResultAction(
                            id = "apply-${run.id}",
                            label = "确认应用并生成快照",
                            actionType = "apply_run",
                            targetId = run.id
                        )
                    }
                    plan.summary
                }

                AgentSlashCommand.CLEAR -> {
                    traces += AgentToolTrace(toolName = "session_reset", outputSummary = "已重置对话语境")
                    "会话上下文已清理，随时告诉我新的整理或检索需求。"
                }
            }
        } else {
            val askResult = askService.ask(trimmed)
            traces += AgentToolTrace(
                toolName = "ask_filmly",
                outputSummary = "召回 ${askResult.citations.size} 条媒体证据"
            )
            askResult.citations.forEach { citation ->
                val ts = citation.timestampMs?.let { PlaybackProgress.formatClock(it) }
                resultItems += AgentResultItem(
                    title = citation.title,
                    subtitle = ts ?: "媒体库作品",
                    mediaId = citation.mediaId
                )
                evidences += AgentResultEvidence(
                    mediaId = citation.mediaId,
                    title = citation.title,
                    snippet = citation.excerpt,
                    timestampMs = citation.timestampMs,
                    score = citation.score
                )
                actions += AgentResultAction(
                    id = "open-${citation.mediaId}",
                    label = "查看《${citation.title}》",
                    actionType = "open_media",
                    targetId = citation.mediaId
                )
            }
            askResult.answer
        }

        val assistantMsg = AgentConversationMessage(
            id = "msg-a-${System.currentTimeMillis() + 1}",
            conversationId = conv.id,
            role = AgentConversationRole.ASSISTANT,
            content = replyText,
            status = AgentConversationMessageStatus.COMPLETED,
            runId = attachedRun?.id,
            items = resultItems,
            evidences = evidences,
            actions = actions,
            toolTraces = traces,
            createdAtEpochMs = System.currentTimeMillis() + 1
        )
        intelligenceStore.upsertConversationMessage(assistantMsg)
        intelligenceStore.upsertConversation(
            conv.copy(
                lastMessagePreview = replyText.take(60),
                messageCount = conv.messageCount + 2,
                updatedAtEpochMs = System.currentTimeMillis()
            )
        )

        return AgentTurnOutput(
            userMessage = userMsg,
            assistantMessage = assistantMsg,
            proposedOrAppliedRun = attachedRun
        )
    }

    suspend fun confirmAndApplyRun(conversationId: String, runId: String): MediaAgentRun {
        val applied = tools.applyPlan(runId)
        val msg = AgentConversationMessage(
            id = "msg-sys-${System.currentTimeMillis()}",
            conversationId = conversationId,
            role = AgentConversationRole.ASSISTANT,
            content = "已成功应用 ${applied.appliedCount} 项元信息变更（已保存回滚快照）。",
            runId = applied.id,
            toolTraces = listOf(AgentToolTrace(toolName = "apply_plan", outputSummary = "applied=${applied.appliedCount}")),
            actions = listOf(
                AgentResultAction(
                    id = "rollback-${applied.id}",
                    label = "撤销回滚",
                    actionType = "rollback_run",
                    targetId = applied.id
                )
            )
        )
        intelligenceStore.upsertConversationMessage(msg)
        return applied
    }

    suspend fun rollbackRun(conversationId: String, runId: String): MediaAgentRun {
        val rolledBack = tools.rollbackPlan(runId)
        val msg = AgentConversationMessage(
            id = "msg-rb-${System.currentTimeMillis()}",
            conversationId = conversationId,
            role = AgentConversationRole.ASSISTANT,
            content = "已撤销变更并从快照精准还原作品原始标题。",
            runId = rolledBack.id,
            toolTraces = listOf(AgentToolTrace(toolName = "rollback_plan", outputSummary = "rolled_back"))
        )
        intelligenceStore.upsertConversationMessage(msg)
        return rolledBack
    }
}
