package com.openfilmly.core.llm

import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/**
 * Anthropic Claude Messages API 原生客户端（x-api-key + anthropic-version 请求头）。
 */
class AnthropicLlmClient(
    override val providerId: String = "anthropic",
    private val apiKey: String,
    private val baseUrl: String,
    private val defaultModel: String,
    private val http: HttpTransport
) : LlmClient {
    private val json = Json { ignoreUnknownKeys = true }

    override suspend fun chat(request: LlmChatRequest): LlmChatResponse {
        val model = request.model?.takeIf { it.isNotBlank() } ?: defaultModel
        val endpoint = "${baseUrl.trimEnd('/')}/messages"
        val startMs = System.currentTimeMillis()

        val messagesJson = buildJsonArray {
            request.messages.forEach { msg ->
                val claudeRole = if (msg.role == "assistant") "assistant" else "user"
                add(buildJsonObject {
                    put("role", claudeRole)
                    put("content", msg.content)
                })
            }
        }

        val payload = buildJsonObject {
            put("model", model)
            put("max_tokens", request.maxTokens)
            put("temperature", request.temperature)
            request.systemPrompt?.takeIf { it.isNotBlank() }?.let { put("system", it) }
            put("messages", messagesJson)
        }.toString()

        val resp = http.execute(
            HttpRequest(
                url = endpoint,
                method = "POST",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "x-api-key" to apiKey,
                    "anthropic-version" to "2023-06-01"
                ),
                body = payload.encodeToByteArray()
            )
        )
        val elapsed = System.currentTimeMillis() - startMs

        when (resp.statusCode) {
            in 200..299 -> {
                val root = json.parseToJsonElement(resp.bodyText()).jsonObject
                val text = root["content"]?.jsonArray
                    ?.firstOrNull { it.jsonObject["type"]?.jsonPrimitive?.contentOrNull == "text" }
                    ?.jsonObject?.get("text")?.jsonPrimitive?.contentOrNull
                    ?: root["content"]?.jsonArray?.firstOrNull()?.jsonObject?.get("text")?.jsonPrimitive?.contentOrNull
                    ?: throw LlmException(LlmException.Kind.INVALID_RESPONSE, "Claude 响应缺少 content.text")
                return LlmChatResponse(
                    text = text.trim(),
                    modelUsed = root["model"]?.jsonPrimitive?.contentOrNull ?: model,
                    providerId = providerId,
                    latencyMs = elapsed
                )
            }
            401, 403 -> throw LlmException(LlmException.Kind.UNAUTHORIZED, "Anthropic API Key 无效", resp.statusCode)
            429 -> throw LlmException(LlmException.Kind.RATE_LIMITED, "Anthropic 触发配额限流", resp.statusCode)
            else -> throw LlmException(
                LlmException.Kind.NETWORK_ERROR,
                "Claude 请求失败 HTTP ${resp.statusCode}",
                resp.statusCode
            )
        }
    }

    override suspend fun embed(text: String): List<Float> =
        LlmClientFactory.fallbackDeterministicEmbedding(text)

    override suspend fun testConnection(): LlmChatResponse =
        chat(
            LlmChatRequest(
                messages = listOf(LlmMessage("user", "Reply OK")),
                maxTokens = 16,
                temperature = 0.0
            )
        )
}
