package com.openfilmly.core.agent

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.intelligence.PlaybackMemoryService
import com.openfilmly.core.intelligence.SmartCollectionGenerator
import com.openfilmly.core.intelligence.TechnicalAuditService
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.AgentPreviewItem
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaAgentOperation
import com.openfilmly.core.models.MediaAgentPlan
import com.openfilmly.core.models.MediaAgentRun
import com.openfilmly.core.models.MediaAgentRunStatus
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private val agentSnapshotJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
}

/**
 * 媒体 Agent 工具执行引擎与变更快照管理：
 * 支持生成改动预览计划（Dry Run）、在应用前捕获 SQLite 快照，并支持一键原子回滚。
 */
class AgentToolRegistry(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore
) {
    private val auditService = TechnicalAuditService(mediaRepository, intelligenceStore)
    private val collectionGenerator = SmartCollectionGenerator(mediaRepository, intelligenceStore)
    private val memoryService = PlaybackMemoryService(intelligenceStore)

    suspend fun runLibraryAudit(): Pair<MediaAgentPlan, List<String>> {
        val report = auditService.auditLibrary()
        val plan = MediaAgentPlan(
            id = "plan-audit-${System.currentTimeMillis()}",
            operation = MediaAgentOperation.AUDIT_LIBRARY,
            title = "媒体库全面体检报告",
            summary = report.headline,
            items = report.details.mapIndexed { idx, line ->
                AgentPreviewItem(
                    id = "audit-$idx",
                    title = "检查项 ${idx + 1}",
                    action = "只读巡检",
                    beforeValue = "诊断指标",
                    afterValue = line
                )
            },
            requiresApproval = false
        )
        return plan to report.details
    }

    suspend fun generateSmartCollectionsPlan(): Pair<MediaAgentPlan, Int> {
        val generated = collectionGenerator.generateAndSave()
        val plan = MediaAgentPlan(
            id = "plan-col-${System.currentTimeMillis()}",
            operation = MediaAgentOperation.BUILD_SMART_COLLECTION,
            title = "智能策展专题片单",
            summary = "已自动生成并更新 ${generated.size} 个专题片单",
            items = generated.map { col ->
                AgentPreviewItem(
                    id = col.id,
                    title = col.name,
                    action = "智能片单",
                    beforeValue = "${col.mediaIds.size} 部作品",
                    afterValue = col.description
                )
            },
            requiresApproval = false
        )
        return plan to generated.size
    }

    suspend fun summarizeMemory(): Pair<MediaAgentPlan, String> {
        val summary = memoryService.summarizeRecentMemory()
        val plan = MediaAgentPlan(
            id = "plan-mem-${System.currentTimeMillis()}",
            operation = MediaAgentOperation.CUSTOM,
            title = "个人观影记忆快照",
            summary = summary,
            requiresApproval = false
        )
        return plan to summary
    }

    /**
     * 扫描片库标题并生成可读性清洗方案（仅生成预览，不直接修改数据库）。
     */
    suspend fun proposeTitleCleanupPlan(conversationId: String? = null): MediaAgentRun {
        val allMedia = mediaRepository.all()
        val previewItems = mutableListOf<AgentPreviewItem>()

        for (media in allMedia) {
            val cleaned = TitleCleanup.cleanShowFolderTitle(media.title)
            if (cleaned.isNotBlank() && cleaned != media.title) {
                previewItems += AgentPreviewItem(
                    mediaId = media.id,
                    title = media.title,
                    action = "规范化标题",
                    beforeValue = media.title,
                    afterValue = cleaned
                )
            }
        }

        val runId = "run-${System.currentTimeMillis()}"
        val plan = MediaAgentPlan(
            id = "plan-$runId",
            operation = MediaAgentOperation.FIX_NAMING,
            title = "标题规范化整理计划",
            summary = if (previewItems.isEmpty()) {
                "当前媒体库标题已十分规范，无需批处理重命名。"
            } else {
                "发现 ${previewItems.size} 部作品标题含冗余后缀，可一键规范化并支持快照回滚。"
            },
            items = previewItems,
            estimatedChanges = previewItems.size,
            requiresApproval = previewItems.isNotEmpty()
        )
        val run = MediaAgentRun(
            id = runId,
            conversationId = conversationId,
            operation = MediaAgentOperation.FIX_NAMING,
            status = if (previewItems.isEmpty()) MediaAgentRunStatus.COMPLETED else MediaAgentRunStatus.AWAITING_APPROVAL,
            prompt = "/clean",
            plan = plan
        )
        intelligenceStore.upsertAgentRun(run)
        return run
    }

    /**
     * 应用执行计划前将所有涉及记录的完整原始对象保存至快照表，随后写入新标题。
     */
    suspend fun applyPlan(runId: String): MediaAgentRun {
        val run = intelligenceStore.getAgentRun(runId)
            ?: throw IllegalArgumentException("未找到执行计划: $runId")
        if (run.status == MediaAgentRunStatus.COMPLETED) return run

        val beforeMedia = mutableListOf<Media>()
        val afterMedia = mutableListOf<Media>()

        for (item in run.plan?.items.orEmpty()) {
            val mediaId = item.mediaId ?: continue
            val newTitle = item.afterValue ?: continue
            val original = mediaRepository.findById(mediaId) ?: continue
            beforeMedia += original
            afterMedia += original.copy(title = newTitle)
        }

        intelligenceStore.saveAgentSnapshot(
            runId = run.id,
            beforeJson = agentSnapshotJson.encodeToString(beforeMedia),
            afterJson = agentSnapshotJson.encodeToString(afterMedia)
        )
        mediaRepository.upsertAll(afterMedia)

        val appliedRun = run.copy(
            status = MediaAgentRunStatus.COMPLETED,
            appliedCount = afterMedia.size,
            updatedAtEpochMs = System.currentTimeMillis()
        )
        intelligenceStore.upsertAgentRun(appliedRun)
        return appliedRun
    }

    /**
     * 从快照表精准恢复执行前数据并更新状态为 ROLLED_BACK。
     */
    suspend fun rollbackPlan(runId: String): MediaAgentRun {
        val run = intelligenceStore.getAgentRun(runId)
            ?: throw IllegalArgumentException("未找到执行计划: $runId")
        val beforeJson = intelligenceStore.getAgentSnapshotBeforeJson(runId)
            ?: throw IllegalStateException("该计划没有可恢复的变更快照")

        val restoredMedia = agentSnapshotJson.decodeFromString<List<Media>>(beforeJson)
        mediaRepository.upsertAll(restoredMedia)

        val rolledBack = run.copy(
            status = MediaAgentRunStatus.ROLLED_BACK,
            appliedCount = 0,
            updatedAtEpochMs = System.currentTimeMillis()
        )
        intelligenceStore.upsertAgentRun(rolledBack)
        return rolledBack
    }
}
