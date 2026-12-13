package com.openfilmly.core.agent

import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// ─────────────────────────────────────────────────────────────────────────────
// Filmly Agent 会话运行时模型（移植自 Flutter `agent_models.dart` / `agent_event.dart`，
// 结构与 Swift `Agent/AgentSessionModels.swift` 对齐）。
// ─────────────────────────────────────────────────────────────────────────────

// MARK: - JSON 值辅助

/** 工具参数 / 工具输出 / 计划参数统一使用 kotlinx 的 [JsonObject] 承载（对应 Swift `[String: AnyCodableValue]`）。 */
object AgentJson {
    private val parser = Json { ignoreUnknownKeys = true; isLenient = true }

    val emptyObject: JsonObject = JsonObject(emptyMap())

    /** 把 Kotlin 原生值（String / Number / Boolean / List / Map / null）包装成 JSON 值。 */
    fun wrap(value: Any?): JsonElement = when (value) {
        null -> JsonNull
        is JsonElement -> value
        is String -> JsonPrimitive(value)
        is Boolean -> JsonPrimitive(value)
        is Int -> JsonPrimitive(value)
        is Long -> JsonPrimitive(value)
        is Float -> JsonPrimitive(value.toDouble())
        is Double -> JsonPrimitive(value)
        is Number -> JsonPrimitive(value.toDouble())
        is Map<*, *> -> JsonObject(
            LinkedHashMap<String, JsonElement>().also { out ->
                for ((key, item) in value) out[key.toString()] = wrap(item)
            }
        )
        is Iterable<*> -> JsonArray(value.map { wrap(it) })
        is Array<*> -> JsonArray(value.map { wrap(it) })
        else -> JsonPrimitive(value.toString())
    }

    /** 便捷构造：`AgentJson.obj("count" to 3, "items" to listOf(...))`。 */
    fun obj(vararg pairs: Pair<String, Any?>): JsonObject {
        val out = LinkedHashMap<String, JsonElement>(pairs.size)
        for ((key, value) in pairs) out[key] = wrap(value)
        return JsonObject(out)
    }

    /** 稳定输出（键按字典序），便于落库比对与测试断言。 */
    fun encode(value: JsonObject): String = sorted(value).toString()

    fun encodeElement(value: JsonElement): String = sorted(value).toString()

    fun decodeObject(raw: String?): JsonObject {
        if (raw.isNullOrBlank()) return emptyObject
        return runCatching { parser.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: emptyObject
    }

    fun decodeElement(raw: String?): JsonElement? {
        if (raw.isNullOrBlank()) return null
        return runCatching { parser.parseToJsonElement(raw) }.getOrNull()
    }

    private fun sorted(value: JsonElement): JsonElement = when (value) {
        is JsonObject -> JsonObject(
            LinkedHashMap<String, JsonElement>().also { out ->
                for (key in value.keys.sorted()) out[key] = sorted(value.getValue(key))
            }
        )
        is JsonArray -> JsonArray(value.map { sorted(it) })
        else -> value
    }
}

/** 字符串化读取：字符串原样，数字 / 布尔转文本，其余为 null。 */
val JsonElement?.agentString: String?
    get() = when (this) {
        null, is JsonNull -> null
        is JsonPrimitive -> content
        else -> null
    }

val JsonElement?.agentInt: Int?
    get() {
        val primitive = this as? JsonPrimitive ?: return null
        if (primitive is JsonNull) return null
        val content = primitive.content
        if (!primitive.isString && (content == "true" || content == "false")) return null
        return content.trim().toIntOrNull()
            ?: content.trim().toDoubleOrNull()?.takeIf { it.isFinite() }?.toInt()
    }

val JsonElement?.agentDouble: Double?
    get() {
        val primitive = this as? JsonPrimitive ?: return null
        if (primitive is JsonNull) return null
        val content = primitive.content
        if (!primitive.isString && (content == "true" || content == "false")) return null
        return content.trim().toDoubleOrNull()
    }

/** 只认真正的 JSON 布尔值（与 Flutter `args['x'] == true` 一致）。 */
val JsonElement?.agentBool: Boolean?
    get() {
        val primitive = this as? JsonPrimitive ?: return null
        if (primitive is JsonNull || primitive.isString) return null
        return when (primitive.content) {
            "true" -> true
            "false" -> false
            else -> null
        }
    }

val JsonElement?.agentObject: JsonObject?
    get() = this as? JsonObject

val JsonElement?.agentArray: JsonArray?
    get() = this as? JsonArray

/** 非空字符串列表（对应 Flutter `_stringList`）。 */
val JsonElement?.agentStringList: List<String>
    get() = (this as? JsonArray).orEmpty().mapNotNull { it.agentString }.filter { it.isNotEmpty() }

/** 对象列表（对应 Flutter `_mapList`）。 */
val JsonElement?.agentObjectList: List<JsonObject>
    get() = (this as? JsonArray).orEmpty().mapNotNull { it as? JsonObject }

/** 在既有对象上覆盖 / 追加若干键，返回新对象。 */
fun JsonObject.agentWith(vararg pairs: Pair<String, Any?>): JsonObject {
    val out = LinkedHashMap<String, JsonElement>(this)
    for ((key, value) in pairs) out[key] = AgentJson.wrap(value)
    return JsonObject(out)
}

// MARK: - 结果卡片语义（在既有 `AgentResultItem.metadata` 上承载 Flutter 字段）

/** 点击结果卡片后的行为（对应 Flutter `AgentResultAction`）。 */
enum class AgentResultItemAction(val rawValue: String) {
    OPEN_MEDIA("openMedia"),
    PLAY_AT("playAt");

    companion object {
        fun fromRaw(raw: String?): AgentResultItemAction = entries.firstOrNull { it.rawValue == raw } ?: OPEN_MEDIA
    }
}

/** 结果卡片的证据等级（对应 Flutter `AgentResultEvidence`）。 */
enum class AgentResultItemEvidence(val rawValue: String, val label: String) {
    INFO("info", ""),
    CONFIRMED("confirmed", "确定"),
    CANDIDATE("candidate", "候选"),
    UNAVAILABLE("unavailable", "无法检查");

    companion object {
        fun fromRaw(raw: String?): AgentResultItemEvidence = entries.firstOrNull { it.rawValue == raw } ?: INFO
    }
}

/**
 * 以 Flutter `AgentResultItem` 的字段构建；仅保存媒体 ID 与可选时间点，
 * 播放地址与凭证在点击时重新解析，会话历史不会成为第二份敏感数据。
 */
fun agentResultItem(
    action: AgentResultItemAction,
    mediaId: String,
    title: String,
    subtitle: String = "",
    category: String = "",
    evidence: AgentResultItemEvidence = AgentResultItemEvidence.INFO,
    posterPath: String? = null,
    startMs: Int? = null,
    endMs: Int? = null,
): AgentResultItem {
    val metadata = LinkedHashMap<String, String>()
    metadata["action"] = action.rawValue
    if (category.isNotEmpty()) metadata["category"] = category
    if (evidence != AgentResultItemEvidence.INFO) metadata["evidence"] = evidence.rawValue
    if (!posterPath.isNullOrEmpty()) metadata["posterPath"] = posterPath
    if (startMs != null) metadata["startMs"] = startMs.toString()
    if (endMs != null) metadata["endMs"] = endMs.toString()
    return AgentResultItem(
        title = title,
        subtitle = subtitle,
        mediaId = mediaId,
        badge = category.ifEmpty { null },
        metadata = metadata,
    )
}

val AgentResultItem.itemAction: AgentResultItemAction
    get() = AgentResultItemAction.fromRaw(metadata["action"])

val AgentResultItem.itemCategory: String
    get() = metadata["category"] ?: badge.orEmpty()

val AgentResultItem.evidenceLevel: AgentResultItemEvidence
    get() = AgentResultItemEvidence.fromRaw(metadata["evidence"])

val AgentResultItem.posterPath: String?
    get() = metadata["posterPath"]?.trim()?.takeIf { it.isNotEmpty() }

val AgentResultItem.startMs: Int?
    get() = metadata["startMs"]?.toIntOrNull()

val AgentResultItem.endMs: Int?
    get() = metadata["endMs"]?.toIntOrNull()

val AgentResultItem.isPlayable: Boolean
    get() = itemAction == AgentResultItemAction.PLAY_AT && startMs != null

/** 结果去重键（对应 Flutter `'${mediaId}|${action.name}|${startMs ?? ''}'`）。 */
val AgentResultItem.dedupeKey: String
    get() = "${mediaId.orEmpty()}|${itemAction.rawValue}|${startMs?.toString().orEmpty()}"

// MARK: - 审批计划模型（移植自 Flutter `agent_models.dart` 的 MediaAgentPlan / MediaAgentRun）

/** 可审批的媒体库操作类别。 */
enum class AgentPlanOperation(val rawValue: String, val label: String) {
    BATCH_SUBTITLES("batchSubtitles", "批量生成字幕"),
    FIND_DUPLICATES("findDuplicates", "查找重复媒体"),
    INSPECT_LOW_QUALITY("inspectLowQuality", "检查低画质文件"),
    SMART_COLLECTION("smartCollection", "建立智能合集"),
    REMATCH_METADATA("rematchMetadata", "修正元数据匹配"),
    REBUILD_INTELLIGENCE_INDEX("rebuildIntelligenceIndex", "修复 AI 索引"),
    LIST_UNWATCHED("listUnwatched", "列出长期未观看内容"),
    CUSTOM_FILTER("customFilter", "条件组合筛选报告"),
    LIBRARY_REPORT("libraryReport", "影视库全盘统计与健康度分析"),

    /** 只生成命名建议与分步日志的 dry-run；写入 / 改名保持禁用。 */
    NAMING_DRY_RUN("namingDryRun", "命名规范 dry-run");

    val isReadOnly: Boolean
        get() = when (this) {
            FIND_DUPLICATES, INSPECT_LOW_QUALITY, LIST_UNWATCHED, CUSTOM_FILTER, LIBRARY_REPORT, NAMING_DRY_RUN -> true
            BATCH_SUBTITLES, SMART_COLLECTION, REMATCH_METADATA, REBUILD_INTELLIGENCE_INDEX -> false
        }

    val canUndo: Boolean get() = this == SMART_COLLECTION

    /** 确认前允许逐条排除预览行的计划类型。 */
    val supportsPreviewExclusion: Boolean
        get() = this == NAMING_DRY_RUN || this == SMART_COLLECTION || this == BATCH_SUBTITLES

    companion object {
        fun fromRaw(raw: String?): AgentPlanOperation? = entries.firstOrNull { it.rawValue == raw }
    }
}

enum class AgentPlanRunStatus(val rawValue: String) {
    PLANNED("planned"),
    CONFIRMED("confirmed"),
    RUNNING("running"),
    SUCCEEDED("succeeded"),
    PARTIAL("partial"),
    FAILED("failed"),
    CANCELLED("cancelled"),
    UNDONE("undone");

    companion object {
        fun fromRaw(raw: String?): AgentPlanRunStatus = entries.firstOrNull { it.rawValue == raw } ?: PLANNED
    }
}

data class AgentPlanPreviewItem(
    val title: String,
    val detail: String,
    val mediaId: String? = null,
    val path: String? = null,
) {
    fun toJson(): JsonObject = AgentJson.obj(
        "title" to title,
        "detail" to detail,
        "mediaId" to mediaId,
        "path" to path,
    )

    companion object {
        fun fromJson(json: JsonObject): AgentPlanPreviewItem = AgentPlanPreviewItem(
            title = json["title"].agentString.orEmpty(),
            detail = json["detail"].agentString.orEmpty(),
            mediaId = json["mediaId"].agentString,
            path = json["path"].agentString,
        )
    }
}

data class AgentPlan(
    val id: String,
    val operation: AgentPlanOperation,
    val title: String,
    val description: String,
    val preview: List<AgentPlanPreviewItem>,
    val parameters: JsonObject = AgentJson.emptyObject,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
) {
    fun toJson(): JsonObject = AgentJson.obj(
        "id" to id,
        "operation" to operation.rawValue,
        "title" to title,
        "description" to description,
        "preview" to preview.map { it.toJson() },
        "parameters" to parameters,
        "createdAt" to createdAtEpochMs,
    )

    companion object {
        fun fromJson(json: JsonObject): AgentPlan? {
            val operation = AgentPlanOperation.fromRaw(json["operation"].agentString) ?: return null
            val id = json["id"].agentString?.takeIf { it.isNotEmpty() } ?: return null
            return AgentPlan(
                id = id,
                operation = operation,
                title = json["title"].agentString.orEmpty(),
                description = json["description"].agentString.orEmpty(),
                preview = json["preview"].agentObjectList.map(AgentPlanPreviewItem::fromJson),
                parameters = json["parameters"].agentObject ?: AgentJson.emptyObject,
                createdAtEpochMs = (json["createdAt"] as? JsonPrimitive)?.content?.toLongOrNull() ?: 0L,
            )
        }
    }
}

data class AgentPlanRun(
    val id: String,
    val conversationId: String? = null,
    val operation: AgentPlanOperation,
    val status: AgentPlanRunStatus,
    val plan: AgentPlan,
    val preview: List<AgentPlanPreviewItem>,
    val result: JsonObject = AgentJson.emptyObject,
    val error: String? = null,
    val createdAtEpochMs: Long = System.currentTimeMillis(),
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
) {
    /** 执行回执摘要（`result['summary']`）。 */
    val resultSummary: String? get() = result["summary"].agentString
}

/** 计划服务抛出的可读错误（对应 Flutter 的 `StateError(message)`）。 */
class AgentPlanError(override val message: String) : Exception(message)

// MARK: - 统一流式事件协议（移植自 Flutter `agent_event.dart`）

/** 用于在 Agent Turn 执行中途取消生成的令牌。 */
class AgentCancellationToken {
    private val lock = Any()
    private var cancelled = false
    private val handlers = ArrayList<() -> Unit>()

    val isCancelled: Boolean
        get() = synchronized(lock) { cancelled }

    fun cancel() {
        val pending: List<() -> Unit>
        synchronized(lock) {
            if (cancelled) return
            cancelled = true
            pending = handlers.toList()
            handlers.clear()
        }
        pending.forEach { it() }
    }

    /** 注册取消回调；若已取消则立即执行。 */
    fun onCancel(handler: () -> Unit) {
        synchronized(lock) {
            if (!cancelled) {
                handlers += handler
                return
            }
        }
        handler()
    }
}

/** Agent 运行错误细分类型，用于前端错误卡片展示针对性的修复操作。 */
enum class AgentErrorKind {
    AUTH,
    RATE_LIMIT,
    NETWORK,
    TIMEOUT,
    BAD_REQUEST,
    SERVER,
    NOT_CONFIGURED,
    NOT_ENTITLED,
    UNKNOWN,
}

/** Filmly Agent 统一流式事件：无论底层是在线 ReAct 多轮循环还是本地离线执行器，均严格产出同一套事件流。 */
sealed interface AgentEvent {
    /** 思考 / 规划阶段状态提示（轻量文案，不暴露内部隐藏提示词）。 */
    data class Thinking(val text: String?) : AgentEvent

    /** 推理型模型流式思考过程增量（不混入最终正文）。 */
    data class ReasoningDelta(val delta: String) : AgentEvent

    /** 工具开始调用。 */
    data class ToolCallStart(
        val callId: String,
        val toolName: String,
        val displayName: String,
        val argumentsJson: String,
    ) : AgentEvent

    /** 工具调用完成。 */
    data class ToolCallResult(
        val callId: String,
        val toolName: String,
        val displayName: String,
        val success: Boolean,
        val summary: String,
        val durationMs: Int,
        val resultItems: List<AgentResultItem>,
    ) : AgentEvent

    /** 写操作工具生成的审批提案（禁止静默写盘，必须经用户确认）。 */
    data class PlanProposal(val plan: AgentPlan) : AgentEvent

    /** 最终回答文本增量。 */
    data class TextDelta(val delta: String) : AgentEvent

    /** 单轮 Agent Turn 正常完成。 */
    data class TurnComplete(
        val finalText: String,
        val toolTraces: List<AgentToolTrace>,
        val resultItems: List<AgentResultItem>,
        val plan: AgentPlan?,
    ) : AgentEvent

    /** 错误或能力受限。 */
    data class Error(
        val message: String,
        val isMissingKey: Boolean,
        val kind: AgentErrorKind,
    ) : AgentEvent
}

/** 回传给模型的唯一历史上下文：只包含用户与助手的可见文本，不含工具负载。 */
data class AgentModelContextMessage(
    val isModel: Boolean,
    val content: String,
)
