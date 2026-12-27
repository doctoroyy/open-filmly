package com.openfilmly.core.agent

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.serialization.json.JsonObject
import java.io.IOException
import java.net.SocketTimeoutException

// ─────────────────────────────────────────────────────────────────────────────
// Agent 运行时依赖的「模型网关」窄接口。
//
// ReAct 循环只需要：带工具声明的非流式补全 + 流式事件（文本增量 / 工具调用 / 完成）。
// 具体的多服务商客户端（`core/llm`）通过 `AgentLlmClientAdapter.kt` 适配到这里，
// 因此 Agent 运行时与 LLM 客户端实现互不牵连，可以独立演进与测试。
// 语义对应 Swift `LlmClient.complete` / `streamEvents` 与 `LlmStreamEvent`。
// ─────────────────────────────────────────────────────────────────────────────

enum class AgentModelRole { SYSTEM, USER, ASSISTANT, TOOL }

/** 声明给大模型的函数工具结构。 */
data class AgentModelToolDeclaration(
    val name: String,
    val description: String,
    val parametersJsonSchema: JsonObject,
)

/** 模型触发的工具调用请求。 */
data class AgentModelToolCall(
    val id: String,
    val name: String,
    val argumentsJson: String,
    /** Gemini 思考模型随 functionCall 返回的签名；回传历史时必须原样带回，其余服务商恒为 null。 */
    val thoughtSignature: String? = null,
)

data class AgentModelMessage(
    val role: AgentModelRole,
    val text: String,
    val toolCallId: String? = null,
    val toolCalls: List<AgentModelToolCall> = emptyList(),
    /** 当 `role == TOOL` 时对应的工具名称（Gemini functionResponse 需要）。 */
    val toolName: String? = null,
)

data class AgentModelRequest(
    val messages: List<AgentModelMessage>,
    val temperature: Double = 0.2,
    val maxOutputTokens: Int = 2048,
    val tools: List<AgentModelToolDeclaration> = emptyList(),
)

data class AgentModelResponse(
    val text: String,
    val toolCalls: List<AgentModelToolCall> = emptyList(),
)

/** 流式事件：实时思考推理增量、文本增量、工具调用与完成。 */
sealed interface AgentModelStreamEvent {
    data class ReasoningDelta(val delta: String) : AgentModelStreamEvent
    data class TextDelta(val delta: String) : AgentModelStreamEvent
    data class ToolCall(val call: AgentModelToolCall) : AgentModelStreamEvent
    data class Done(val response: AgentModelResponse) : AgentModelStreamEvent
}

/** 已分类、已脱敏的模型调用异常（对应 Swift `LlmException`）。 */
class AgentModelException(
    val kind: AgentErrorKind,
    override val message: String,
    val statusCode: Int? = null,
) : Exception(message)

interface AgentModelGateway {
    val supportsToolCalling: Boolean get() = true
    val providerId: String
    val modelName: String

    suspend fun complete(request: AgentModelRequest): AgentModelResponse

    /** 流式请求。默认实现退化为一次非流式补全，再按统一事件协议回放。 */
    fun streamEvents(request: AgentModelRequest): Flow<AgentModelStreamEvent> = flow {
        val response = complete(request)
        if (response.text.isNotEmpty()) emit(AgentModelStreamEvent.TextDelta(response.text))
        for (call in response.toolCalls) emit(AgentModelStreamEvent.ToolCall(call))
        emit(AgentModelStreamEvent.Done(response))
    }
}

/** 错误脱敏与分类（对应 Flutter / Swift `LlmHttpSupport` 的错误处理部分）。 */
object AgentModelErrors {
    private val bearer = Regex("""Bearer\s+[^\s"']+""")
    private val googleKey = Regex("""AIza[0-9A-Za-z_\-]{10,}""")
    private val skKey = Regex("""sk-[0-9A-Za-z_\-]{10,}""")
    private val namedKey = Regex(
        """(?:api[_-]?key|x-api-key|x-goog-api-key)\s*[:=]\s*[^\s,;]+""",
        RegexOption.IGNORE_CASE
    )
    private val queryKey = Regex("""([?&]key=)[^\s&"']+""")

    /** 对错误文本进行严格脱敏，确保绝不在异常信息或日志中泄露 API Key。 */
    fun sanitize(raw: String, apiKey: String? = null): String {
        var sanitized = raw
        val trimmedKey = apiKey?.trim().orEmpty()
        if (trimmedKey.isNotEmpty()) sanitized = sanitized.replace(trimmedKey, "***")
        sanitized = bearer.replace(sanitized, "Bearer ***")
        sanitized = googleKey.replace(sanitized, "***")
        sanitized = skKey.replace(sanitized, "***")
        sanitized = namedKey.replace(sanitized, "api_key=***")
        sanitized = queryKey.replace(sanitized) { "${it.groupValues[1]}***" }
        return sanitized.trim()
    }

    /** 将传输层、客户端或解析层异常统一映射为 [AgentModelException]。 */
    fun classify(error: Throwable, apiKey: String? = null): AgentModelException {
        if (error is AgentModelException) return error
        var cursor: Throwable? = error
        var depth = 0
        while (cursor != null && depth < 6) {
            if (cursor is AgentModelException) return cursor
            if (cursor is SocketTimeoutException) {
                return AgentModelException(AgentErrorKind.TIMEOUT, "连接模型服务超时，请检查网络或代理设置后重试。")
            }
            if (cursor is kotlinx.coroutines.TimeoutCancellationException) {
                return AgentModelException(AgentErrorKind.TIMEOUT, "连接模型服务超时，请检查网络或代理设置后重试。")
            }
            cursor = cursor.cause
            depth += 1
        }
        if (error is IOException || error.cause is IOException) {
            return AgentModelException(AgentErrorKind.NETWORK, "无法连接到模型服务，请检查网络、本地服务或代理设置。")
        }
        if (error is kotlinx.serialization.SerializationException) {
            return AgentModelException(AgentErrorKind.UNKNOWN, "模型返回格式异常，无法解析响应内容。")
        }
        val detail = sanitize(describe(error), apiKey)
        return AgentModelException(
            AgentErrorKind.UNKNOWN,
            if (detail.isEmpty()) "模型调用发生未知错误，请稍后重试。" else "模型调用异常：$detail"
        )
    }

    fun describe(error: Throwable): String =
        error.message?.trim()?.takeIf { it.isNotEmpty() } ?: error.toString()

    /** 协程取消不是业务错误，调用方应直接向上传播。 */
    fun isCancellation(error: Throwable): Boolean =
        error is CancellationException && error !is kotlinx.coroutines.TimeoutCancellationException
}
