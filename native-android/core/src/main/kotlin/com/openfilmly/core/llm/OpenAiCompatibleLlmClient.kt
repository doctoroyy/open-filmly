package com.openfilmly.core.llm

import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.floatOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/**
 * OpenAI Chat Completions 兼容协议客户端。
 * 统一覆盖 OpenAI、DeepSeek、OpenRouter、通义千问 Qwen、Moonshot Kimi、智谱 GLM、硅基流动、Ollama 及自定义端点。
 */
class OpenAiCompatibleLlmClient(
    override val providerId: String,
    private val apiKey: String,
    private val baseUrl: String,
    private val defaultModel: String,
    private val requiresApiKey: Boolean = true,
    private val http: HttpTransport
) : LlmClient {
    private val json = Json { ignoreUnknownKeys = true }

    override suspend fun chat(request: LlmChatRequest): LlmChatResponse {
        val model = request.model?.takeIf { it.isNotBlank() } ?: defaultModel
        val endpoint = "${baseUrl.trimEnd('/')}/chat/completions"
        val startMs = System.currentTimeMillis()

        val messagesJson = buildJsonArray {
            request.systemPrompt?.takeIf { it.isNotBlank() }?.let { sys ->
                add(buildJsonObject {
                    put("role", "system")
                    put("content", sys)
                })
            }
            request.messages.forEach { msg ->
                add(buildJsonObject {
                    put("role", msg.role)
                    put("content", msg.content)
                })
            }
        }

        val bodyJson = buildJsonObject {
            put("model", model)
            put("messages", messagesJson)
            put("temperature", request.temperature)
            put("max_tokens", request.maxTokens)
        }.toString()

        val headers = linkedMapOf("Content-Type" to "application/json")
        if (apiKey.isNotBlank()) {
            headers["Authorization"] = "Bearer $apiKey"
        } else if (requiresApiKey) {
            throw LlmException(LlmException.Kind.UNCONFIGURED, "缺少 API Key")
        }

        val resp = http.execute(
            HttpRequest(
                url = endpoint,
                method = "POST",
                headers = headers,
                body = bodyJson.encodeToByteArray()
            )
        )

        val elapsed = System.currentTimeMillis() - startMs
        when (resp.statusCode) {
            in 200..299 -> {
                val root = json.parseToJsonElement(resp.bodyText()).jsonObject
                val content = root["choices"]?.jsonArray?.firstOrNull()?.jsonObject
                    ?.get("message")?.jsonObject?.get("content")?.jsonPrimitive?.contentOrNull
                    ?: throw LlmException(LlmException.Kind.INVALID_RESPONSE, "OpenAI 响应缺少 choices[0].message.content")
                return LlmChatResponse(
                    text = content.trim(),
                    modelUsed = root["model"]?.jsonPrimitive?.contentOrNull ?: model,
                    providerId = providerId,
                    latencyMs = elapsed
                )
            }
            401, 403 -> throw LlmException(LlmException.Kind.UNAUTHORIZED, "API Key 无效或无权限", resp.statusCode)
            429 -> throw LlmException(LlmException.Kind.RATE_LIMITED, "触发频率限制 (429)", resp.statusCode)
            else -> throw LlmException(
                LlmException.Kind.NETWORK_ERROR,
                "请求失败 HTTP ${resp.statusCode}: ${resp.bodyText().take(200)}",
                resp.statusCode
            )
        }
    }

    override suspend fun embed(text: String): List<Float> {
        val endpoint = "${baseUrl.trimEnd('/')}/embeddings"
        val headers = linkedMapOf("Content-Type" to "application/json")
        if (apiKey.isNotBlank()) {
            headers["Authorization"] = "Bearer $apiKey"
        }
        val bodyJson = buildJsonObject {
            put("model", if (providerId == "ollama") defaultModel else "text-embedding-3-small")
            put("input", text)
        }.toString()

        val resp = runCatching {
            http.execute(
                HttpRequest(
                    url = endpoint,
                    method = "POST",
                    headers = headers,
                    body = bodyJson.encodeToByteArray()
                )
            )
        }.getOrNull()

        if (resp != null && resp.isSuccessful) {
            val parsed = runCatching {
                val root = json.parseToJsonElement(resp.bodyText()).jsonObject
                root["data"]?.jsonArray?.firstOrNull()?.jsonObject
                    ?.get("embedding")?.jsonArray?.mapNotNull { it.jsonPrimitive.floatOrNull }
            }.getOrNull()
            if (!parsed.isNullOrEmpty()) return parsed
        }
        return LlmClientFactory.fallbackDeterministicEmbedding(text)
    }

    override suspend fun testConnection(): LlmChatResponse =
        chat(
            LlmChatRequest(
                messages = listOf(LlmMessage("user", "请回复 OK 表示连接成功")),
                maxTokens = 16,
                temperature = 0.0
            )
        )
}
