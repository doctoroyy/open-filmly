package com.openfilmly.core.models

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.util.UUID
import kotlin.math.max
import kotlin.math.min

/** 后台智能任务状态。 */
@Serializable
enum class AiJobStatus(val rawValue: String, val displayLabel: String) {
    PENDING("pending", "排队中"),
    RUNNING("running", "处理中"),
    COMPLETED("completed", "已完成"),
    FAILED("failed", "失败"),
    CANCELLED("cancelled", "已取消");

    val isTerminal: Boolean get() = this == COMPLETED || this == FAILED || this == CANCELLED

    companion object {
        fun fromRaw(raw: String?): AiJobStatus = entries.firstOrNull { it.rawValue == raw } ?: PENDING
    }
}

/** 后台智能任务类型。 */
@Serializable
enum class AiTaskType(val rawValue: String) {
    TRANSCRIPT_INGEST("transcript_ingest"),
    CONTENT_SEGMENT("content_segment"),
    EMBEDDING("embedding"),
    TECHNICAL_PROFILE("technical_profile"),
    SMART_COLLECTION("smart_collection"),
    AGENT_RUN("agent_run"),
    LIBRARY_HEALTH("library_health"),
    METADATA_SUGGEST("metadata_suggest"),
    COMPANION("companion"),
    INDEX_LIBRARY("index_library");

    companion object {
        fun fromRaw(raw: String?): AiTaskType = entries.firstOrNull { it.rawValue == raw } ?: INDEX_LIBRARY
    }
}

/** AI 后台作业记录。 */
@Serializable
data class AiJob(
    val id: String = UUID.randomUUID().toString(),
    val taskType: AiTaskType,
    val mediaId: String? = null,
    val targetId: String? = null,
    val status: AiJobStatus = AiJobStatus.PENDING,
    val progress: Double = 0.0,
    val message: String? = null,
    val errorMessage: String? = null,
    val payloadJson: String? = null,
    val resultJson: String? = null,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
)

/** 媒体条目对应的 AI 索引资产摘要。 */
@Serializable
data class IntelligenceAsset(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val episodeId: String? = null,
    val sourceType: String = "subtitle",
    val language: String = "zh-CN",
    val transcriptCount: Int = 0,
    val segmentCount: Int = 0,
    val embeddingCount: Int = 0,
    val status: String = "ready",
    val checksum: String? = null,
    val indexedAtEpochMs: Long = System.currentTimeMillis(),
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
)

/** 时间轴字幕 / 转录片段。 */
@Serializable
data class TranscriptSegment(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val episodeId: String? = null,
    val sequence: Int,
    val startMs: Int,
    val endMs: Int,
    val text: String,
    val language: String = "und",
    val speaker: String? = null,
) {
    val timeLabel: String get() = PlaybackProgress.formatClock(startMs)
}

/** 剧情 / 结构片段（片头、前情提要、场景或演职员表）。 */
@Serializable
data class ContentSegment(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val episodeId: String? = null,
    val kind: String,
    val startMs: Int,
    val endMs: Int,
    val confidence: Double = 0.8,
    val title: String,
    val summary: String = "",
    val spoilerLevel: Int = 0,
    val source: String = "heuristic",
)

/** 本地特征哈希或远端生成的文本向量索引。 */
@Serializable
data class EmbeddingItem(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val segmentId: String? = null,
    val text: String,
    val vector: List<Double>,
    val model: String = "local-hashing-v1",
    val createdAtEpochMs: Long = System.currentTimeMillis(),
) {
    fun encodeVectorJson(): String = Json.encodeToString(vector)

    companion object {
        fun decodeVectorJson(raw: String): List<Double> =
            runCatching { Json.decodeFromString<List<Double>>(raw) }.getOrDefault(emptyList())
    }
}

/** 媒体文件技术规格画像（编码、分辨率、HDR、兼容性等级）。 */
@Serializable
data class MediaTechnicalProfile(
    val mediaId: String,
    val container: String = "mp4",
    val videoCodec: String = "h264",
    val audioCodec: String = "aac",
    val width: Int = 1920,
    val height: Int = 1080,
    val bitDepth: Int = 8,
    val isHdr: Boolean = false,
    val hdrFormat: String? = null,
    val audioChannels: Int = 2,
    val fileSizeBytes: Long = 0L,
    val durationMs: Int = 0,
    val subtitleStreams: List<String> = emptyList(),
    val compatibilityLevel: String = "direct_play",
    val notes: String? = null,
    val analyzedAtEpochMs: Long = System.currentTimeMillis(),
) {
    val id: String get() = mediaId

    val resolutionLabel: String
        get() = when {
            width >= 3800 || height >= 2100 -> "4K UHD"
            width >= 1900 || height >= 1060 -> "1080p"
            width >= 1260 || height >= 700 -> "720p"
            width > 0 && height > 0 -> "${width}×${height}"
            else -> "未知分辨率"
        }
}

/** 观影与交互行为类型。 */
@Serializable
enum class WatchEventKind(val rawValue: String) {
    STARTED("started"),
    PAUSED("paused"),
    RESUMED("resumed"),
    SEEKED("seeked"),
    SKIPPED_INTRO("skipped_intro"),
    SKIPPED_CREDITS("skipped_credits"),
    COMPLETED("completed"),
    FAVORITED("favorited"),
    SEARCHED("searched"),
    ASKED_AI("asked_ai");

    companion object {
        fun fromRaw(raw: String?): WatchEventKind = entries.firstOrNull { it.rawValue == raw } ?: STARTED
    }
}

/** 单条观影 / 偏好行为日志。 */
@Serializable
data class WatchEvent(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val episodeId: String? = null,
    val kind: WatchEventKind,
    val positionMs: Int = 0,
    val durationMs: Int = 0,
    val metadataJson: String? = null,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
)

/** Media Agent 可执行操作类别。 */
@Serializable
enum class MediaAgentOperation(val rawValue: String, val displayName: String) {
    AUDIT_LIBRARY("audit_library", "片库体检"),
    FIX_NAMING("fix_naming", "规范化命名"),
    BUILD_SMART_COLLECTION("build_smart_collection", "生成智能合集"),
    CHECK_COMPATIBILITY("check_compatibility", "兼容性巡检"),
    SYNC_METADATA("sync_metadata", "补全元数据"),
    CLEAN_DUPLICATES("clean_duplicates", "清理重复项"),
    ANALYZE_SUBTITLES("analyze_subtitles", "字幕结构分析"),
    INDEX_INTELLIGENCE("index_intelligence", "构建 AI 索引"),
    CUSTOM("custom", "自定义任务");

    companion object {
        fun fromRaw(raw: String?): MediaAgentOperation = entries.firstOrNull { it.rawValue == raw } ?: CUSTOM
    }
}

/** Agent 执行流水线状态。 */
@Serializable
enum class MediaAgentRunStatus(val rawValue: String, val displayLabel: String) {
    DRAFT("draft", "草稿"),
    PLANNED("planned", "已生成方案"),
    AWAITING_APPROVAL("awaiting_approval", "待确认执行"),
    EXECUTING("executing", "执行中"),
    COMPLETED("completed", "已完成"),
    FAILED("failed", "失败"),
    ROLLED_BACK("rolled_back", "已回滚"),
    CANCELLED("cancelled", "已取消");

    companion object {
        fun fromRaw(raw: String?): MediaAgentRunStatus = entries.firstOrNull { it.rawValue == raw } ?: PLANNED
    }
}

/** 预览变更条目。 */
@Serializable
data class AgentPreviewItem(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String? = null,
    val title: String,
    val action: String,
    val beforeValue: String? = null,
    val afterValue: String? = null,
    val confidence: Double = 0.9,
    val selected: Boolean = true,
    val riskLevel: String = "low",
)

/** Agent 在修改前提交的结构化执行计划。 */
@Serializable
data class MediaAgentPlan(
    val id: String = UUID.randomUUID().toString(),
    val operation: MediaAgentOperation,
    val title: String,
    val summary: String,
    val items: List<AgentPreviewItem> = emptyList(),
    val estimatedChanges: Int = items.size,
    val requiresApproval: Boolean = true,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
)

/** Agent 运行实例与回滚快照引用。 */
@Serializable
data class MediaAgentRun(
    val id: String = UUID.randomUUID().toString(),
    val conversationId: String? = null,
    val operation: MediaAgentOperation,
    val status: MediaAgentRunStatus = MediaAgentRunStatus.PLANNED,
    val prompt: String,
    val plan: MediaAgentPlan? = null,
    val backupPath: String? = null,
    val appliedCount: Int = 0,
    val errorMessage: String? = null,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
)

/** 智能合集影单。 */
@Serializable
data class SmartCollection(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val description: String = "",
    val query: String,
    val ruleJson: String? = null,
    val mediaIds: List<String> = emptyList(),
    val isPinned: Boolean = false,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
)

/** 会话角色与消息状态。 */
@Serializable
enum class AgentConversationRole(val rawValue: String) {
    USER("user"),
    ASSISTANT("assistant"),
    SYSTEM("system"),
    TOOL("tool");

    companion object {
        fun fromRaw(raw: String?): AgentConversationRole = entries.firstOrNull { it.rawValue == raw } ?: ASSISTANT
    }
}

@Serializable
enum class AgentConversationMessageStatus(val rawValue: String) {
    STREAMING("streaming"),
    COMPLETED("completed"),
    ERROR("error"),
    CANCELLED("cancelled");

    companion object {
        fun fromRaw(raw: String?): AgentConversationMessageStatus = entries.firstOrNull { it.rawValue == raw } ?: COMPLETED
    }
}

@Serializable
data class AgentResultAction(
    val id: String = UUID.randomUUID().toString(),
    val label: String,
    val actionType: String,
    val targetId: String? = null,
    val payloadJson: String? = null,
)

@Serializable
data class AgentResultEvidence(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String? = null,
    val title: String,
    val snippet: String,
    val timestampMs: Int? = null,
    val score: Double = 0.0,
)

@Serializable
data class AgentResultItem(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val subtitle: String = "",
    val mediaId: String? = null,
    val badge: String? = null,
    val metadata: Map<String, String> = emptyMap(),
)

@Serializable
data class AgentToolTrace(
    val id: String = UUID.randomUUID().toString(),
    val toolName: String,
    val argumentsJson: String = "{}",
    val outputSummary: String = "",
    val durationMs: Int = 0,
    val succeeded: Boolean = true,
)

@Serializable
data class AgentConversation(
    val id: String = UUID.randomUUID().toString(),
    val title: String = "新对话",
    val pinnedMediaId: String? = null,
    val lastMessagePreview: String = "",
    val messageCount: Int = 0,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
)

@Serializable
data class AgentConversationMessage(
    val id: String = UUID.randomUUID().toString(),
    val conversationId: String,
    val role: AgentConversationRole,
    val content: String,
    val status: AgentConversationMessageStatus = AgentConversationMessageStatus.COMPLETED,
    val runId: String? = null,
    val items: List<AgentResultItem> = emptyList(),
    val evidences: List<AgentResultEvidence> = emptyList(),
    val actions: List<AgentResultAction> = emptyList(),
    val toolTraces: List<AgentToolTrace> = emptyList(),
    val createdAtEpochMs: Long = System.currentTimeMillis(),
)

/** 语义引用出处（支持点击跳片到具体时间戳）。 */
@Serializable
data class Citation(
    val id: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val title: String,
    val episodeId: String? = null,
    val timestampMs: Int? = null,
    val excerpt: String,
    val score: Double = 0.0,
)

/** Ask Filmly 语义问答结果。 */
@Serializable
data class AskFilmlyResult(
    val query: String,
    val answer: String,
    val citations: List<Citation> = emptyList(),
    val matchedMediaIds: List<String> = emptyList(),
    val usedRemoteLlm: Boolean = false,
)

/** 播放器内防剧透伴看响应。 */
@Serializable
data class CompanionResponse(
    val mediaId: String,
    val question: String,
    val answer: String,
    val spoilerSafe: Boolean = true,
    val maxSafeProgressFraction: Double = 1.0,
    val citations: List<Citation> = emptyList(),
    val filteredSegmentCount: Int = 0,
) {
    val clampedProgress: Double get() = min(1.0, max(0.0, maxSafeProgressFraction))
}
