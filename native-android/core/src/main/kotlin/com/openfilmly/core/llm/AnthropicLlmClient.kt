package com.openfilmly.core.llm

import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.flow
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.util.UUID

/**
 * Anthropic Claude Messages API（`/v1/messages`）协议适配器（移植自 Flutter `AnthropicLlmClient`）。
 */
class AnthropicLlmClient(
    override val providerId: String = "anthropic",
    apiKey: String,
    baseUrl: String = DEFAULT_BASE_URL,
    model: String,
    http: HttpTransport,
    timeoutMs: Int = LlmHttpCaller.DEFAULT_TIMEOUT_MS,
) : LlmClient {
    private val apiKey = apiKey.trim()
    private val baseUrl = baseUrl.trim().trimEnd('/').ifEmpty { DEFAULT_BASE_URL }
    override val modelName: String = model.trim()
    private val caller = LlmHttpCaller(http, this.apiKey, timeoutMs)

    /** 实际请求地址：兼容填写完整 `/v1/messages`、以 `/v1` 结尾或仅主机根地址三种写法。 */
    val endpointUrl: String
        get() = when {
            baseUrl.endsWith("/v1/messages") -> baseUrl
            baseUrl.endsWith("/v1") -> "$baseUrl/messages"
            else -> "$baseUrl/v1/messages"
        }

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
            // 兼容非流式直接返回 JSON 的代理网关
            if (response.contentType.contains("application/json")) {
                val root = caller.decodeObjectBody(response.readRemaining(), INVALID_FORMAT)
                throwIfErrorPayload(root)
                collector.replay(parseCompleteResponse(root))
            } else {
                collector.consumeSse(response)
            }
        }
    }

    private suspend fun FlowCollector<LlmStreamEvent>.consumeSse(response: LlmStreamResponse) {
        val text = StringBuilder()
        val activeToolBlocks = sortedMapOf<Int, PendingToolBlock>()
        val completedCalls = mutableListOf<LlmToolCall>()
        var finishReason: String? = null
        var inputTokens: Int? = null
        var outputTokens: Int? = null
        var model = modelName
        var currentEvent = ""

        suspend fun finishBlock(pending: PendingToolBlock) {
            // 没有函数名的调用无法执行，回传历史时还会被服务商以 400 拒绝
            if (pending.name.isEmpty()) return
            val call = pending.build()
            completedCalls += call
            emit(LlmStreamEvent.ToolCall(call))
        }

        suspend fun emitDone() {
            for (index in activeToolBlocks.keys.toList()) {
                activeToolBlocks.remove(index)?.let { finishBlock(it) }
            }
            emit(
                LlmStreamEvent.Done(
                    LlmResponse(
                        text = text.toString(),
                        toolCalls = completedCalls.toList(),
                        model = model,
                        finishReason = finishReason,
                        usage = buildUsage(inputTokens, outputTokens)
                    )
                )
            )
        }

        while (true) {
            val line = response.readLine() ?: break
            if (line.isEmpty()) {
                currentEvent = ""
                continue
            }
            if (line.startsWith(":")) continue
            if (line.startsWith("event:")) {
                currentEvent = line.substring(6).trim()
                continue
            }
            if (!line.startsWith("data:")) {
                // 部分网关在流式端点直接返回整段 JSON 错误体
                if (line.trimStart().startsWith("{")) {
                    LlmJson.parseObject(line)?.let { throwIfErrorPayload(it) }
                }
                continue
            }

            val payload = line.substring(5).trim()
            if (payload.isEmpty()) continue
            val root = caller.decodeJsonPayload(payload) as? JsonObject ?: continue
            val eventType = root.str("type")?.trim()?.takeIf { it.isNotEmpty() } ?: currentEvent

            when (eventType) {
                "message_start" -> root.obj("message")?.let { message ->
                    message.str("model")?.takeIf { it.isNotBlank() }?.let { model = it }
                    message.obj("usage")?.let { usage ->
                        inputTokens = usage.int("input_tokens") ?: inputTokens
                        outputTokens = usage.int("output_tokens") ?: outputTokens
                    }
                }

                "content_block_start" -> {
                    val index = root.int("index") ?: 0
                    val block = root.obj("content_block") ?: continue
                    when (block.str("type")) {
                        "text" -> {
                            val initialText = block.str("text").orEmpty()
                            if (initialText.isNotEmpty()) {
                                text.append(initialText)
                                emit(LlmStreamEvent.TextDelta(initialText))
                            }
                        }
                        "tool_use" -> activeToolBlocks[index] = PendingToolBlock(
                            id = block.str("id")?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackCallId(),
                            name = block.str("name").orEmpty(),
                            initialInput = block.obj("input")
                        )
                    }
                }

                "content_block_delta" -> {
                    val index = root.int("index") ?: 0
                    val delta = root.obj("delta") ?: continue
                    when (delta.str("type")) {
                        "thinking_delta" -> {
                            val piece = delta.str("thinking").orEmpty()
                            if (piece.isNotEmpty()) {
                                emit(LlmStreamEvent.ReasoningDelta(piece))
                            }
                        }
                        "text_delta" -> {
                            val piece = delta.str("text").orEmpty()
                            if (piece.isNotEmpty()) {
                                text.append(piece)
                                emit(LlmStreamEvent.TextDelta(piece))
                            }
                        }
                        "input_json_delta" -> {
                            val partial = delta.str("partial_json").orEmpty()
                            if (partial.isNotEmpty()) activeToolBlocks[index]?.json?.append(partial)
                        }
                    }
                }

                "content_block_stop" -> {
                    val index = root.int("index") ?: 0
                    activeToolBlocks.remove(index)?.let { finishBlock(it) }
                }

                "message_delta" -> {
                    root.obj("delta")?.str("stop_reason")?.takeIf { it.isNotEmpty() }?.let { finishReason = it }
                    root.obj("usage")?.let { usage ->
                        outputTokens = usage.int("output_tokens") ?: outputTokens
                    }
                }

                "message_stop" -> {
                    emitDone()
                    return
                }

                "error" -> {
                    throwIfErrorPayload(root)
                    throw LlmException(kind = LlmErrorKind.SERVER, message = "Anthropic 服务返回错误")
                }
            }
        }

        // 连接在 `message_stop` 之前就结束：仍按已收到的内容收尾
        emitDone()
    }

    private fun ensureConfigured() {
        if (apiKey.isEmpty()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "尚未配置 Anthropic API Key，请先在 AI 设置中填写。"
            )
        }
        if (baseUrl.isEmpty() || modelName.isEmpty()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "Anthropic 模型或接口地址配置不完整，请先检查 AI 设置。"
            )
        }
    }

    private fun buildHeaders(): Map<String, String> = mapOf(
        "Content-Type" to "application/json",
        "x-api-key" to apiKey,
        "anthropic-version" to API_VERSION
    )

    /**
     * 统一消息 → Anthropic Messages 结构：助手工具调用 → `tool_use` 块；
     * 工具结果 → 紧随其后的单条 user 消息内的 `tool_result` 块（同一轮的多个结果自动合并）。
     */
    internal fun buildRequestBody(request: LlmRequest, stream: Boolean): JsonObject {
        val systemParts = mutableListOf<String>()
        val messages = mutableListOf<JsonObject>()
        val pendingToolResults = mutableListOf<JsonObject>()

        fun flushToolResults() {
            if (pendingToolResults.isEmpty()) return
            val results = pendingToolResults.toList()
            pendingToolResults.clear()
            messages += buildJsonObject {
                put("role", "user")
                put("content", buildJsonArray { results.forEach { add(it) } })
            }
        }

        for (msg in request.messages) {
            when (msg.role) {
                LlmRole.SYSTEM -> msg.text.trim().takeIf { it.isNotEmpty() }?.let { systemParts += it }
                LlmRole.USER -> {
                    flushToolResults()
                    messages += buildJsonObject {
                        put("role", "user")
                        put("content", msg.text)
                    }
                }
                LlmRole.ASSISTANT -> {
                    flushToolResults()
                    val trimmed = msg.text.trim()
                    // Anthropic 拒绝空文本块：既无文本也无工具调用的助手消息直接跳过
                    if (trimmed.isEmpty() && msg.toolCalls.isEmpty()) continue
                    messages += buildJsonObject {
                        put("role", "assistant")
                        put("content", buildJsonArray {
                            if (trimmed.isNotEmpty()) {
                                add(buildJsonObject {
                                    put("type", "text")
                                    put("text", trimmed)
                                })
                            }
                            for (call in msg.toolCalls) {
                                add(buildJsonObject {
                                    put("type", "tool_use")
                                    put("id", call.id)
                                    put("name", call.name)
                                    put("input", call.decodedArguments())
                                })
                            }
                        })
                    }
                }
                LlmRole.TOOL -> pendingToolResults += buildJsonObject {
                    put("type", "tool_result")
                    put("tool_use_id", msg.toolCallId.orEmpty())
                    put("content", msg.text)
                }
            }
        }
        flushToolResults()

        if (request.jsonMode) {
            systemParts += "请仅输出合法的 JSON 对象，不要附加 Markdown 代码块或额外解释。"
        }

        return buildJsonObject {
            put("model", modelName)
            put("max_tokens", request.maxOutputTokens)
            request.temperature?.let { put("temperature", it) }
            if (systemParts.isNotEmpty()) put("system", systemParts.joinToString("\n\n"))
            put("messages", buildJsonArray { messages.forEach { add(it) } })
            if (request.tools.isNotEmpty()) {
                put("tools", buildJsonArray {
                    for (tool in request.tools) {
                        add(buildJsonObject {
                            put("name", tool.name)
                            put("description", tool.description)
                            put("input_schema", tool.parametersJsonSchema)
                        })
                    }
                })
            }
            if (stream) put("stream", true)
        }
    }

    /** HTTP 200 但响应体带 `error` 对象。 */
    private fun throwIfErrorPayload(root: JsonObject) {
        LlmUpstreamErrors.fromPayload(root, apiKey)?.let { throw it }
    }

    private fun parseCompleteResponse(root: JsonObject): LlmResponse {
        val text = StringBuilder()
        val toolCalls = mutableListOf<LlmToolCall>()

        for (rawBlock in root.arr("content").orEmpty()) {
            val block = rawBlock as? JsonObject ?: continue
            when (block.str("type")) {
                "text" -> text.append(block.str("text").orEmpty())
                "tool_use" -> {
                    val name = block.str("name").orEmpty()
                    if (name.isEmpty()) continue
                    toolCalls += LlmToolCall(
                        id = block.str("id")?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackCallId(),
                        name = name,
                        argumentsJson = LlmJson.argumentsJson(block["input"])
                    )
                }
            }
        }

        val usage = root.obj("usage")?.let { buildUsage(it.int("input_tokens"), it.int("output_tokens")) }
        return LlmResponse(
            text = text.toString(),
            toolCalls = toolCalls,
            model = root.str("model")?.takeIf { it.isNotBlank() } ?: modelName,
            finishReason = root.str("stop_reason"),
            usage = usage
        )
    }

    private fun buildUsage(inputTokens: Int?, outputTokens: Int?): LlmUsage? {
        if (inputTokens == null && outputTokens == null) return null
        return LlmUsage(
            inputTokens = inputTokens,
            outputTokens = outputTokens,
            totalTokens = (inputTokens ?: 0) + (outputTokens ?: 0)
        )
    }

    private fun fallbackCallId(): String = "anthropic_call_${UUID.randomUUID().toString().take(8)}"

    private class PendingToolBlock(
        val id: String,
        val name: String,
        val initialInput: JsonObject?,
    ) {
        val json = StringBuilder()

        fun build(): LlmToolCall {
            val raw = json.toString().trim()
            val arguments = if (raw.isNotEmpty()) {
                LlmJson.argumentsJson(raw)
            } else {
                (initialInput ?: LlmJson.emptyObject).toString()
            }
            return LlmToolCall(id = id, name = name, argumentsJson = arguments)
        }
    }

    companion object {
        const val API_VERSION = "2023-06-01"
        const val DEFAULT_BASE_URL = "https://api.anthropic.com"
        private const val INVALID_FORMAT = "Anthropic 返回格式异常，无法解析响应。"
    }
}
