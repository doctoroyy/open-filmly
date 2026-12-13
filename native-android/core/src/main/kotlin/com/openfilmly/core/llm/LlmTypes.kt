package com.openfilmly.core.llm

import kotlinx.serialization.json.JsonObject

// ─────────────────────────────────────────────────────────────────────────────
// 多模型统一类型（移植自 Flutter `lib/services/llm/llm_types.dart`，字段命名与 Swift Core 对齐）。
// ─────────────────────────────────────────────────────────────────────────────

/** 多模型统一对话角色。 */
enum class LlmRole(val rawValue: String) {
    SYSTEM("system"),
    USER("user"),
    ASSISTANT("assistant"),
    TOOL("tool");

    companion object {
        /** 兼容旧版字符串角色；无法识别时按 user 处理。 */
        fun fromRaw(raw: String?): LlmRole =
            entries.firstOrNull { it.rawValue.equals(raw?.trim(), ignoreCase = true) } ?: USER
    }
}

/** 声明给大模型的函数工具（Function Calling Schema）。 */
data class LlmToolDeclaration(
    /** 工具名称（需符合各模型函数命名规范）。 */
    val name: String,
    /** 工具功能描述，用于指导模型选择。 */
    val description: String,
    /** JSON Schema 格式的参数定义。 */
    val parametersJsonSchema: JsonObject,
)

/** 模型在响应中请求执行的一次工具调用。 */
data class LlmToolCall(
    /** 工具调用唯一标识（由服务商返回或在缺省时本地生成）。 */
    val id: String,
    /** 目标工具名称。 */
    val name: String,
    /** 结构化调用参数的 JSON 对象文本（始终是合法的 JSON 对象，缺省为 `{}`）。 */
    val argumentsJson: String = "{}",
    /** Gemini 思考模型随 functionCall 返回的签名；回传历史时必须原样带回，其余服务商恒为 null。 */
    val thoughtSignature: String? = null,
) {
    /** 解析后的结构化调用参数；解析失败返回空对象。 */
    fun decodedArguments(): JsonObject = LlmJson.parseObject(argumentsJson) ?: LlmJson.emptyObject
}

/**
 * 统一对话消息结构，支持文本、模型发起的工具调用以及工具执行结果回传。
 *
 * - [role] 为 [LlmRole.ASSISTANT] 且触发函数调用时，[toolCalls] 携带工具调用列表；
 * - [role] 为 [LlmRole.TOOL] 时，[text] 存放工具返回内容（通常为 JSON 字符串），
 *   [toolCallId] / [toolName] 指向对应的调用。
 */
data class LlmMessage(
    val role: LlmRole,
    val text: String = "",
    val toolCallId: String? = null,
    val toolCalls: List<LlmToolCall> = emptyList(),
    val toolName: String? = null,
) {
    /** 兼容旧调用：`LlmMessage("user", "…")`。 */
    constructor(role: String, content: String) : this(role = LlmRole.fromRaw(role), text = content)

    /** 兼容旧字段名。 */
    val content: String get() = text
}

/** 统一模型推理请求参数。 */
data class LlmRequest(
    /** 按时间顺序排列的对话消息。 */
    val messages: List<LlmMessage>,
    /** 采样温度；为空时由服务商采用默认值。 */
    val temperature: Double? = null,
    /** 最大输出 Token 数，默认 2048。 */
    val maxOutputTokens: Int = 2048,
    /** 是否强制要求输出 JSON 格式。 */
    val jsonMode: Boolean = false,
    /** 可用工具列表；为空时不附带工具声明。 */
    val tools: List<LlmToolDeclaration> = emptyList(),
    /** 可选的结构化输出 JSON Schema（Gemini 等支持的模型会透传）。 */
    val responseSchema: JsonObject? = null,
)

/** Token 用量统计（若服务商未返回则字段可为空）。 */
data class LlmUsage(
    val inputTokens: Int? = null,
    val outputTokens: Int? = null,
    val totalTokens: Int? = null,
)

/** 统一非流式 / 流式汇总响应。 */
data class LlmResponse(
    /** 模型生成的文本内容。 */
    val text: String = "",
    /** 模型请求调用的工具列表。 */
    val toolCalls: List<LlmToolCall> = emptyList(),
    /** 实际应答的模型标识（服务商未返回时为请求使用的模型）。 */
    val model: String = "",
    /** 结束原因（如 stop / tool_calls / max_tokens）。 */
    val finishReason: String? = null,
    /** 本次请求的 Token 用量统计。 */
    val usage: LlmUsage? = null,
)

/** 模型流式输出事件协议（对应 Flutter `LlmStreamEvent` / Swift `LlmStreamEvent`）。 */
sealed interface LlmStreamEvent {
    /** 流式思考 / 推理过程增量（OpenAI `reasoning_content` / Anthropic `thinking_delta` / Gemini `thought`）。 */
    data class ReasoningDelta(val delta: String) : LlmStreamEvent

    /** 流式文本增量片段。 */
    data class TextDelta(val delta: String) : LlmStreamEvent

    /** 流式解析完成的一次完整工具调用。 */
    data class ToolCall(val call: LlmToolCall) : LlmStreamEvent

    /** 整个流式响应完成，携带汇总后的完整响应。总是最后一个事件。 */
    data class Done(val response: LlmResponse) : LlmStreamEvent
}

/** 统一模型错误分类，用于驱动 UI 展示精准的操作引导。 */
enum class LlmErrorKind {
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

/** 统一模型调用异常：[message] 为面向用户的简体中文说明，已脱敏，严禁包含任何 API Key。 */
class LlmException(
    /** 错误分类。 */
    val kind: LlmErrorKind,
    /** 面向用户的简体中文错误说明（已脱敏）。 */
    override val message: String,
    /** 关联的 HTTP 状态码（若有）。 */
    val statusCode: Int? = null,
) : RuntimeException(message) {
    override fun toString(): String =
        "LlmException(${kind.name}${if (statusCode != null) ", HTTP $statusCode" else ""}): $message"
}
