package com.openfilmly.core.llm

import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.FlowCollector
import kotlinx.coroutines.flow.flow
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.util.UUID

/**
 * Google Gemini 原生协议适配器（移植自 Flutter `GeminiLlmClient`）。
 * 使用 `x-goog-api-key` 请求头鉴权（严禁将 Key 拼入 URL 查询参数），
 * 支持 `generateContent` 与 `streamGenerateContent?alt=sse`。
 */
class GeminiLlmClient(
    override val providerId: String = "gemini",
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

    /** 实际请求地址（模型名可带或不带 `models/` 前缀）。 */
    fun endpointUrl(streaming: Boolean): String {
        val normalizedModel = if (modelName.startsWith("models/")) modelName else "models/$modelName"
        val action = if (streaming) "streamGenerateContent?alt=sse" else "generateContent"
        return "$baseUrl/$normalizedModel:$action"
    }

    override suspend fun complete(request: LlmRequest): LlmResponse {
        ensureConfigured()
        val bodyText = caller.postJson(endpointUrl(streaming = false), buildHeaders(), buildRequestBody(request))
        val root = caller.decodeObjectBody(bodyText, INVALID_FORMAT)
        throwIfUpstreamError(root)
        return parseChunk(root).toResponse()
    }

    override fun streamEvents(request: LlmRequest): Flow<LlmStreamEvent> = flow {
        ensureConfigured()
        val collector = this
        caller.postStream(endpointUrl(streaming = true), buildHeaders(), buildRequestBody(request)) { response ->
            // 兼容返回普通 application/json 的代理
            if (response.contentType.contains("application/json")) {
                val root = caller.decodeObjectBody(response.readRemaining(), INVALID_FORMAT)
                throwIfUpstreamError(root)
                collector.replay(parseChunk(root).toResponse())
            } else {
                collector.consumeSse(response)
            }
        }
    }

    private suspend fun FlowCollector<LlmStreamEvent>.consumeSse(response: LlmStreamResponse) {
        val text = StringBuilder()
        val toolCalls = mutableListOf<LlmToolCall>()
        var finishReason: String? = null
        var usage: LlmUsage? = null
        val dataBuffer = StringBuilder()

        suspend fun flushDataBuffer() {
            val raw = dataBuffer.toString().trim()
            dataBuffer.setLength(0)
            if (raw.isEmpty() || raw == "[DONE]") return
            val root = caller.decodeJsonPayload(raw) as? JsonObject ?: return
            throwIfUpstreamError(root)
            val parsed = parseChunk(root)
            if (parsed.thoughts.isNotEmpty()) {
                emit(LlmStreamEvent.ReasoningDelta(parsed.thoughts))
            }
            if (parsed.text.isNotEmpty()) {
                text.append(parsed.text)
                emit(LlmStreamEvent.TextDelta(parsed.text))
            }
            for (call in parsed.toolCalls) {
                toolCalls += call
                emit(LlmStreamEvent.ToolCall(call))
            }
            parsed.finishReason?.takeIf { it.isNotEmpty() }?.let { finishReason = it }
            parsed.usage?.let { usage = it }
        }

        while (true) {
            val line = response.readLine() ?: break
            if (line.isEmpty()) {
                flushDataBuffer()
                continue
            }
            if (line.startsWith(":")) continue
            if (line.startsWith("data:")) {
                val payload = line.substring(5).trimStart()
                if (payload == "[DONE]") {
                    flushDataBuffer()
                    break
                }
                dataBuffer.append(payload).append('\n')
                // 仅探测 JSON 是否完整：完整就立即下发，否则等待后续跨行 data 片段或空行分隔符
                if (LlmJson.isCompleteJson(dataBuffer.toString())) flushDataBuffer()
            } else if (dataBuffer.isEmpty() && line.trimStart().startsWith("{")) {
                // 部分网关在流式端点直接返回整段 JSON 错误体
                LlmJson.parseObject(line)?.let { throwIfUpstreamError(it) }
            }
        }
        if (dataBuffer.isNotEmpty()) flushDataBuffer()

        emit(
            LlmStreamEvent.Done(
                LlmResponse(
                    text = text.toString(),
                    toolCalls = toolCalls.toList(),
                    model = modelName,
                    finishReason = finishReason,
                    usage = usage
                )
            )
        )
    }

    private fun ensureConfigured() {
        if (apiKey.isEmpty()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "尚未配置 Gemini API Key，请先在 AI 设置中填写。"
            )
        }
        if (baseUrl.isEmpty() || modelName.isEmpty()) {
            throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "Gemini 模型或接口地址配置不完整，请先检查 AI 设置。"
            )
        }
    }

    private fun buildHeaders(): Map<String, String> = mapOf(
        "Content-Type" to "application/json",
        "x-goog-api-key" to apiKey
    )

    /**
     * 统一消息 → Gemini `contents`：助手工具调用 → `functionCall` part（携带思考签名）；
     * 工具结果 → user 角色下的 `functionResponse` part（同一轮的多个结果必须打包在同一个 turn 里）。
     */
    internal fun buildRequestBody(request: LlmRequest): JsonObject {
        val systemParts = mutableListOf<String>()
        val contents = mutableListOf<JsonObject>()
        val pendingToolParts = mutableListOf<JsonObject>()

        fun flushToolParts() {
            if (pendingToolParts.isEmpty()) return
            val parts = pendingToolParts.toList()
            pendingToolParts.clear()
            contents += buildJsonObject {
                put("role", "user")
                put("parts", buildJsonArray { parts.forEach { add(it) } })
            }
        }

        for (msg in request.messages) {
            when (msg.role) {
                LlmRole.SYSTEM -> msg.text.trim().takeIf { it.isNotEmpty() }?.let { systemParts += it }
                LlmRole.USER -> {
                    flushToolParts()
                    contents += buildJsonObject {
                        put("role", "user")
                        put("parts", buildJsonArray { add(textPart(msg.text)) })
                    }
                }
                LlmRole.ASSISTANT -> {
                    flushToolParts()
                    val trimmed = msg.text.trim()
                    contents += buildJsonObject {
                        put("role", "model")
                        put("parts", buildJsonArray {
                            if (trimmed.isNotEmpty()) add(textPart(trimmed))
                            for (call in msg.toolCalls) {
                                add(buildJsonObject {
                                    put("functionCall", buildJsonObject {
                                        put("name", call.name)
                                        put("args", call.decodedArguments())
                                    })
                                    // 思考模型要求把上一轮返回的签名原样带回，否则后续轮次会被 400 拒绝
                                    call.thoughtSignature?.takeIf { it.isNotEmpty() }?.let {
                                        put("thoughtSignature", it)
                                    }
                                })
                            }
                            if (trimmed.isEmpty() && msg.toolCalls.isEmpty()) add(textPart(""))
                        })
                    }
                }
                LlmRole.TOOL -> pendingToolParts += buildJsonObject {
                    put("functionResponse", buildJsonObject {
                        put("name", msg.toolName.orEmpty())
                        put("response", decodeToolResponse(msg.text))
                    })
                }
            }
        }
        flushToolParts()

        // Gemini 拒绝空的 contents：只有 system 提示时补一个空的 user turn
        if (contents.isEmpty()) {
            contents += buildJsonObject {
                put("role", "user")
                put("parts", buildJsonArray { add(textPart("")) })
            }
        }

        return buildJsonObject {
            if (systemParts.isNotEmpty()) {
                put("systemInstruction", buildJsonObject {
                    put("parts", buildJsonArray { add(textPart(systemParts.joinToString("\n\n"))) })
                })
            }
            put("contents", buildJsonArray { contents.forEach { add(it) } })
            if (request.tools.isNotEmpty()) {
                put("tools", buildJsonArray {
                    add(buildJsonObject {
                        put("functionDeclarations", buildJsonArray {
                            for (tool in request.tools) {
                                add(buildJsonObject {
                                    put("name", tool.name)
                                    put("description", tool.description)
                                    put("parameters", tool.parametersJsonSchema)
                                })
                            }
                        })
                    })
                })
            }
            put("generationConfig", buildJsonObject {
                put("maxOutputTokens", request.maxOutputTokens)
                request.temperature?.let { put("temperature", it) }
                if (request.jsonMode) put("responseMimeType", "application/json")
                request.responseSchema?.let { put("responseSchema", it) }
            })
        }
    }

    private fun textPart(text: String): JsonObject = buildJsonObject { put("text", text) }

    /** `functionResponse.response` 必须是对象：非对象的工具结果包进 `{"result": …}`。 */
    private fun decodeToolResponse(raw: String): JsonObject {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return buildJsonObject { put("ok", true) }
        val decoded = runCatching { LlmJson.parse(trimmed) }.getOrNull()
            ?: return buildJsonObject { put("result", raw) }
        return decoded as? JsonObject ?: buildJsonObject { put("result", decoded) }
    }

    /** HTTP 200 但响应体带 `error` 对象。 */
    private fun throwIfUpstreamError(root: JsonObject) {
        LlmUpstreamErrors.fromPayload(root, apiKey)?.let { throw it }
    }

    /**
     * 解析一段 `GenerateContentResponse`。缺少 `candidates`（如仅返回 usage / promptFeedback）时按空响应处理。
     */
    private fun parseChunk(root: JsonObject): ParsedChunk {
        val candidate = root.arr("candidates")?.firstOrNull() as? JsonObject ?: LlmJson.emptyObject
        val parts = candidate.obj("content")?.arr("parts").orEmpty()

        val text = StringBuilder()
        val thoughts = StringBuilder()
        val calls = mutableListOf<LlmToolCall>()
        for (rawPart in parts) {
            val part = rawPart as? JsonObject ?: continue
            // 思考摘要 part（`thought: true`）走独立 ReasoningDelta，不混入最终回答文本
            val isThought = (part["thought"] as? JsonPrimitive)?.booleanOrNull == true
            if (isThought) {
                part.str("text")?.let { thoughts.append(it) }
            } else {
                part.str("text")?.let { text.append(it) }
            }

            val functionCall = part.obj("functionCall") ?: continue
            val name = functionCall.str("name").orEmpty()
            if (name.isEmpty()) continue
            calls += LlmToolCall(
                // Gemini 通常不返回调用 ID：本地生成全局唯一 ID 供工具结果回填与界面列表去重
                id = functionCall.str("id")?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackCallId(),
                name = name,
                argumentsJson = LlmJson.argumentsJson(functionCall["args"]),
                thoughtSignature = part.str("thoughtSignature")?.takeIf { it.isNotEmpty() }
            )
        }

        val usage = root.obj("usageMetadata")?.let {
            LlmUsage(
                inputTokens = it.int("promptTokenCount"),
                outputTokens = it.int("candidatesTokenCount"),
                totalTokens = it.int("totalTokenCount")
            )
        }
        return ParsedChunk(
            text = text.toString(),
            thoughts = thoughts.toString(),
            toolCalls = calls,
            finishReason = candidate.str("finishReason"),
            usage = usage
        )
    }

    private fun ParsedChunk.toResponse() = LlmResponse(
        text = text,
        toolCalls = toolCalls,
        model = modelName,
        finishReason = finishReason,
        usage = usage
    )

    private fun fallbackCallId(): String = "gemini_call_${UUID.randomUUID().toString().take(8)}"

    private class ParsedChunk(
        val text: String,
        val thoughts: String,
        val toolCalls: List<LlmToolCall>,
        val finishReason: String?,
        val usage: LlmUsage?,
    )

    companion object {
        const val DEFAULT_BASE_URL = "https://generativelanguage.googleapis.com/v1beta"
        private const val INVALID_FORMAT = "Gemini 返回格式异常，无法解析响应。"
    }
}
