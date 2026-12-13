package com.openfilmly.core.llm

import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.flow
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.util.UUID

/**
 * OpenAI 及 OpenAI 兼容服务商统一协议适配器（移植自 Flutter `OpenAiLlmClient`）。
 * 支持 OpenAI、DeepSeek、OpenRouter、通义千问、Moonshot、智谱、硅基流动、Ollama 及自定义端点。
 */
class OpenAiCompatibleLlmClient(
    override val providerId: String,
    apiKey: String,
    baseUrl: String,
    model: String,
    /** 是否强制要求 API Key（本地 Ollama 为 false）。 */
    private val requiresApiKey: Boolean = true,
    http: HttpTransport,
    timeoutMs: Int = LlmHttpCaller.DEFAULT_TIMEOUT_MS,
) : LlmClient {
    private val apiKey = apiKey.trim()
    private val baseUrl = baseUrl.trim().trimEnd('/')
    override val modelName: String = model.trim()
    private val caller = LlmHttpCaller(http, this.apiKey, timeoutMs)

    /** 实际请求地址：兼容用户直接填写完整 `/chat/completions` 端点的写法。 */
    val endpointUrl: String
        get() = if (baseUrl.endsWith("/chat/completions")) baseUrl else "$baseUrl/chat/completions"

    override suspend fun complete(request: LlmRequest): LlmResponse {
        ensureConfigured()
        val bodyText = caller.postJson(endpointUrl, buildHeaders(), buildRequestBody(request, stream = false))
        val root = caller.decodeObjectBody(bodyText, INVALID_FORMAT)
        throwIfErrorPayload(root)
        return parseCompleteResponse(root)
    }

    override fun streamEvents(request: LlmRequest): Flow<LlmStreamEvent> = flow {
        ensureConfigured()
        val collector = this
        caller.postStream(endpointUrl, buildHeaders(), buildRequestBody(request, stream = true)) { response ->
            // 兼容部分未返回 SSE 流而是直接返回 JSON 的兼容网关
            if (response.contentType.contains("application/json")) {
                val root = caller.decodeObjectBody(response.readRemaining(), INVALID_FORMAT)
                throwIfErrorPayload(root)
                collector.replay(parseCompleteResponse(root))
            } else {
                collector.consumeSse(response)
            }
        }
    }

    /** 轻量连通性探测：与 Flutter `OpenAiLlmClient.testConnection` 一致（`OK` + 32 tokens）。 */
    override suspend fun testConnection(): LlmResponse =
        complete(LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "OK")), maxOutputTokens = 32))

    private suspend fun FlowCollector<LlmStreamEvent>.consumeSse(response: LlmStreamResponse) {
        val text = StringBuilder()
        val pendingCalls = sortedMapOf<Int, PendingToolCall>()
        var finishReason: String? = null
        var usage: LlmUsage? = null
        var model = modelName

        while (true) {
            val line = response.readLine() ?: break
            if (line.isEmpty() || line.startsWith(":")) continue
            if (!line.startsWith("data:")) {
                // 部分网关在流式端点直接返回整段 JSON 错误体
                if (line.trimStart().startsWith("{")) {
                    LlmJson.parseObject(line)?.let { throwIfErrorPayload(it) }
                }
                continue
            }
            val payload = line.substring(5).trim()
            if (payload.isEmpty()) continue
            if (payload == "[DONE]") break

            val root = caller.decodeJsonPayload(payload) as? JsonObject ?: continue
            throwIfErrorPayload(root)

            root.obj("usage")?.let { usage = parseUsage(it) }
            root.str("model")?.takeIf { it.isNotBlank() }?.let { model = it }

            val choice = root.arr("choices")?.firstOrNull() as? JsonObject ?: continue
            choice.str("finish_reason")?.takeIf { it.isNotEmpty() && it != "null" }?.let { finishReason = it }

            val delta = choice.obj("delta") ?: continue
            val reasoningDelta = (delta.str("reasoning_content") ?: delta.str("reasoning")).orEmpty()
            if (reasoningDelta.isNotEmpty()) {
                emit(LlmStreamEvent.ReasoningDelta(reasoningDelta))
            }
            val contentDelta = delta.str("content").orEmpty()
            if (contentDelta.isNotEmpty()) {
                text.append(contentDelta)
                emit(LlmStreamEvent.TextDelta(contentDelta))
            }

            for (rawCall in delta.arr("tool_calls").orEmpty()) {
                val chunk = rawCall as? JsonObject ?: continue
                val index = chunk.int("index") ?: 0
                val pending = pendingCalls.getOrPut(index) { PendingToolCall() }
                chunk.str("id")?.trim()?.takeIf { it.isNotEmpty() }?.let { pending.id = it }
                chunk.obj("function")?.let { fn ->
                    fn.str("name")?.takeIf { it.isNotEmpty() }?.let { pending.appendName(it) }
                    fn.str("arguments")?.takeIf { it.isNotEmpty() }?.let { pending.arguments.append(it) }
                }
            }
        }

        val completedCalls = mutableListOf<LlmToolCall>()
        for ((_, pending) in pendingCalls) {
            // 没有函数名的调用无法执行，回传历史时还会被服务商以 400 拒绝
            if (pending.name.isEmpty()) continue
            val call = LlmToolCall(
                id = pending.id.ifEmpty { fallbackCallId() },
                name = pending.name,
                argumentsJson = LlmJson.argumentsJson(pending.arguments.toString())
            )
            completedCalls += call
            emit(LlmStreamEvent.ToolCall(call))
        }
        emit(
            LlmStreamEvent.Done(
                LlmResponse(
                    text = text.toString(),
                    toolCalls = completedCalls,
                    model = model,
                    finishReason = finishReason,
                    usage = usage
                )
            )
        )
    }

    private fun ensureConfigured() {
        if (requiresApiKey && apiKey.isEmpty()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "尚未配置 API Key，请先在 AI 设置中填写。"
            )
        }
        if (baseUrl.isEmpty() || modelName.isEmpty()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "模型名称或服务地址未配置完整，请先检查 AI 设置。"
            )
        }
    }

    private fun buildHeaders(): Map<String, String> = buildMap {
        put("Content-Type", "application/json")
        // 本地服务（如 Ollama）无 Key 时省略 Authorization 头
        if (apiKey.isNotEmpty()) put("Authorization", "Bearer $apiKey")
    }

    /** OpenAI 官方 o1 / o3 / o4 系列推理模型：不接受 `max_tokens` 与自定义 temperature。 */
    private val isOpenAiReasoningModel: Boolean
        get() = providerId == "openai" && REASONING_MODEL.containsMatchIn(modelName)

    internal fun buildRequestBody(request: LlmRequest, stream: Boolean): JsonObject {
        val messages = buildJsonArray {
            for (msg in request.messages) {
                when (msg.role) {
                    LlmRole.SYSTEM -> add(buildJsonObject {
                        put("role", "system")
                        put("content", msg.text)
                    })
                    LlmRole.USER -> add(buildJsonObject {
                        put("role", "user")
                        put("content", msg.text)
                    })
                    LlmRole.ASSISTANT -> add(buildJsonObject {
                        put("role", "assistant")
                        if (msg.text.isEmpty() && msg.toolCalls.isNotEmpty()) {
                            put("content", JsonNull)
                        } else {
                            put("content", msg.text)
                        }
                        if (msg.toolCalls.isNotEmpty()) {
                            put("tool_calls", buildJsonArray {
                                for (call in msg.toolCalls) {
                                    add(buildJsonObject {
                                        put("id", call.id)
                                        put("type", "function")
                                        put("function", buildJsonObject {
                                            put("name", call.name)
                                            put("arguments", LlmJson.argumentsJson(call.argumentsJson))
                                        })
                                    })
                                }
                            })
                        }
                    })
                    LlmRole.TOOL -> add(buildJsonObject {
                        put("role", "tool")
                        msg.toolCallId?.takeIf { it.isNotEmpty() }?.let { put("tool_call_id", it) }
                        msg.toolName?.takeIf { it.isNotEmpty() }?.let { put("name", it) }
                        put("content", msg.text)
                    })
                }
            }
        }

        return buildJsonObject {
            put("model", modelName)
            put("messages", messages)
            if (isOpenAiReasoningModel) {
                put("max_completion_tokens", request.maxOutputTokens)
            } else {
                put("max_tokens", request.maxOutputTokens)
                request.temperature?.let { put("temperature", it) }
            }
            if (request.tools.isNotEmpty()) {
                put("tools", buildJsonArray {
                    for (tool in request.tools) {
                        add(buildJsonObject {
                            put("type", "function")
                            put("function", buildJsonObject {
                                put("name", tool.name)
                                put("description", tool.description)
                                put("parameters", tool.parametersJsonSchema)
                            })
                        })
                    }
                })
            }
            if (request.jsonMode) {
                put("response_format", buildJsonObject { put("type", "json_object") })
            }
            if (stream) put("stream", true)
        }
    }

    /** HTTP 200 但响应体带 `error` 对象（部分兼容网关的做法）。 */
    private fun throwIfErrorPayload(root: JsonObject) {
        LlmUpstreamErrors.fromPayload(root, apiKey)?.let { throw it }
    }

    private fun parseCompleteResponse(root: JsonObject): LlmResponse {
        val choice = root.arr("choices")?.firstOrNull() as? JsonObject ?: LlmJson.emptyObject
        val message = choice.obj("message") ?: LlmJson.emptyObject

        val toolCalls = mutableListOf<LlmToolCall>()
        for (rawCall in message.arr("tool_calls").orEmpty()) {
            val callMap = rawCall as? JsonObject ?: continue
            val fn = callMap.obj("function") ?: LlmJson.emptyObject
            val name = fn.str("name").orEmpty()
            if (name.isEmpty()) continue
            toolCalls += LlmToolCall(
                id = callMap.str("id")?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackCallId(),
                name = name,
                argumentsJson = LlmJson.argumentsJson(fn["arguments"])
            )
        }

        return LlmResponse(
            text = extractMessageText(message),
            toolCalls = toolCalls,
            model = root.str("model")?.takeIf { it.isNotBlank() } ?: modelName,
            finishReason = choice.str("finish_reason"),
            usage = root.obj("usage")?.let { parseUsage(it) }
        )
    }

    /** `content` 既可能是字符串，也可能是 `[{type:"text", text:"…"}]` 分段数组。 */
    private fun extractMessageText(message: JsonObject): String = when (val content = message["content"]) {
        is JsonPrimitive -> if (content.isString) content.content else ""
        is JsonArray -> buildString {
            for (part in content) {
                (part as? JsonObject)?.str("text")?.let { append(it) }
            }
        }
        else -> ""
    }

    private fun parseUsage(usage: JsonObject) = LlmUsage(
        inputTokens = usage.int("prompt_tokens"),
        outputTokens = usage.int("completion_tokens"),
        totalTokens = usage.int("total_tokens")
    )

    private fun fallbackCallId(): String = "openai_call_${UUID.randomUUID().toString().take(8)}"

    private class PendingToolCall {
        var id: String = ""
        var name: String = ""
        val arguments = StringBuilder()

        fun appendName(chunk: String) {
            name = when {
                name.isEmpty() -> chunk
                // 兼容重复下发完整函数名的网关
                chunk == name || name.endsWith(chunk) -> name
                chunk.startsWith(name) -> chunk
                else -> name + chunk
            }
        }
    }

    private companion object {
        const val INVALID_FORMAT = "模型返回格式异常，无法解析响应。"
        val REASONING_MODEL = Regex("""^o[134](-|$)""")
    }
}

/**
 * 2xx 响应体内携带的上游错误对象的统一识别
 * （对应 Flutter 各适配器的 `_throwIfErrorPayload` / `_throwIfUpstreamError`，与 Swift `upstreamErrorPayload` 一致）。
 */
internal object LlmUpstreamErrors {
    private const val FALLBACK_MESSAGE = "模型服务返回异常"

    fun fromPayload(root: JsonObject, apiKey: String?): LlmException? {
        val rawError = root["error"]
        if (rawError == null || rawError is JsonNull) return null

        val error = rawError as? JsonObject
        if (error == null) {
            val raw = (rawError as? JsonPrimitive)?.content ?: rawError.toString()
            val text = LlmHttpSupport.sanitizeErrorText(raw, apiKey)
            return LlmException(kind = LlmErrorKind.UNKNOWN, message = text.ifEmpty { FALLBACK_MESSAGE })
        }

        // Gemini：`code` 为 HTTP 状态码数字；OpenAI 兼容网关：`status` / `code` 可能是数字，也可能是字符串枚举
        val code = error.int("status") ?: error.int("code")
        if (code != null && code >= 400) {
            return LlmHttpSupport.mapStatusError(code, root.toString(), apiKey)
        }

        // OpenAI 的鉴权 / 配额错误常以 `type: invalid_request_error` + `code: invalid_api_key` 的形式出现，
        // 因此 `code` 能明确判定为鉴权或限流时优先于 `type`。
        val byType = kindOf(error.str("type").orEmpty())
        val byCode = kindOf(error.str("code").orEmpty())
        val kind = when {
            byCode == LlmErrorKind.AUTH || byCode == LlmErrorKind.RATE_LIMIT -> byCode
            byType != LlmErrorKind.UNKNOWN -> byType
            else -> byCode
        }
        val message = LlmHttpSupport.sanitizeErrorText(error.str("message") ?: FALLBACK_MESSAGE, apiKey)
        return LlmException(kind = kind, message = message.ifEmpty { FALLBACK_MESSAGE })
    }

    private fun kindOf(tag: String): LlmErrorKind = when (tag) {
        "authentication_error", "invalid_api_key", "permission_error" -> LlmErrorKind.AUTH
        "rate_limit_error", "insufficient_quota", "rate_limit_exceeded" -> LlmErrorKind.RATE_LIMIT
        "invalid_request_error", "not_found_error" -> LlmErrorKind.BAD_REQUEST
        "overloaded_error", "api_error" -> LlmErrorKind.SERVER
        else -> LlmErrorKind.UNKNOWN
    }
}

/** 把一次完整响应按统一事件协议回放（流式端点意外返回整段 JSON 时使用）。 */
internal suspend fun FlowCollector<LlmStreamEvent>.replay(response: LlmResponse) {
    if (response.text.isNotEmpty()) emit(LlmStreamEvent.TextDelta(response.text))
    for (call in response.toolCalls) emit(LlmStreamEvent.ToolCall(call))
    emit(LlmStreamEvent.Done(response))
}
