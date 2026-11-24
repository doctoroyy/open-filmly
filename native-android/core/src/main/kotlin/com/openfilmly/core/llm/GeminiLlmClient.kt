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
import java.net.URLEncoder

/**
 * Google Gemini 原生 generateContent / embedContent 客户端。
 */
class GeminiLlmClient(
    override val providerId: String = "gemini",
    private val apiKey: String,
    private val baseUrl: String,
    private val defaultModel: String,
    private val http: HttpTransport
) : LlmClient {
    private val json = Json { ignoreUnknownKeys = true }

    override suspend fun chat(request: LlmChatRequest): LlmChatResponse {
        val model = request.model?.takeIf { it.isNotBlank() } ?: defaultModel
        val encodedKey = URLEncoder.encode(apiKey, "UTF-8")
        val endpoint = "${baseUrl.trimEnd('/')}/models/$model:generateContent?key=$encodedKey"
        val startMs = System.currentTimeMillis()

        val contents = buildJsonArray {
            request.messages.forEach { msg ->
                val geminiRole = if (msg.role == "assistant") "model" else "user"
                add(buildJsonObject {
                    put("role", geminiRole)
                    put("parts", buildJsonArray {
                        add(buildJsonObject { put("text", msg.content) })
                    })
                })
            }
        }

        val payload = buildJsonObject {
            request.systemPrompt?.takeIf { it.isNotBlank() }?.let { sys ->
                put("systemInstruction", buildJsonObject {
                    put("parts", buildJsonArray {
                        add(buildJsonObject { put("text", sys) })
                    })
                })
            }
            put("contents", contents)
            put("generationConfig", buildJsonObject {
                put("temperature", request.temperature)
                put("maxOutputTokens", request.maxTokens)
            })
        }.toString()

        val resp = http.execute(
            HttpRequest(
                url = endpoint,
                method = "POST",
                headers = mapOf("Content-Type" to "application/json"),
                body = payload.encodeToByteArray()
            )
        )
        val elapsed = System.currentTimeMillis() - startMs

        when (resp.statusCode) {
            in 200..299 -> {
                val root = json.parseToJsonElement(resp.bodyText()).jsonObject
                val text = root["candidates"]?.jsonArray?.firstOrNull()?.jsonObject
                    ?.get("content")?.jsonObject?.get("parts")?.jsonArray
                    ?.firstOrNull()?.jsonObject?.get("text")?.jsonPrimitive?.contentOrNull
                    ?: throw LlmException(LlmException.Kind.INVALID_RESPONSE, "Gemini 响应缺少 candidates[0].content.parts")
                return LlmChatResponse(
                    text = text.trim(),
                    modelUsed = model,
                    providerId = providerId,
                    latencyMs = elapsed
                )
            }
            401, 403 -> throw LlmException(LlmException.Kind.UNAUTHORIZED, "Gemini API Key 无效", resp.statusCode)
            429 -> throw LlmException(LlmException.Kind.RATE_LIMITED, "Gemini 触发配额限流", resp.statusCode)
            else -> throw LlmException(
                LlmException.Kind.NETWORK_ERROR,
                "Gemini 请求失败 HTTP ${resp.statusCode}",
                resp.statusCode
            )
        }
    }

    override suspend fun embed(text: String): List<Float> {
        val encodedKey = URLEncoder.encode(apiKey, "UTF-8")
        val endpoint = "${baseUrl.trimEnd('/')}/models/text-embedding-004:embedContent?key=$encodedKey"
        val payload = buildJsonObject {
            put("content", buildJsonObject {
                put("parts", buildJsonArray {
                    add(buildJsonObject { put("text", text) })
                })
            })
        }.toString()

        val resp = runCatching {
            http.execute(
                HttpRequest(
                    url = endpoint,
                    method = "POST",
                    headers = mapOf("Content-Type" to "application/json"),
                    body = payload.encodeToByteArray()
                )
            )
        }.getOrNull()

        if (resp != null && resp.isSuccessful) {
            val vec = runCatching {
                json.parseToJsonElement(resp.bodyText()).jsonObject["embedding"]
                    ?.jsonObject?.get("values")?.jsonArray?.mapNotNull { it.jsonPrimitive.floatOrNull }
            }.getOrNull()
            if (!vec.isNullOrEmpty()) return vec
        }
        return LlmClientFactory.fallbackDeterministicEmbedding(text)
    }

    override suspend fun testConnection(): LlmChatResponse =
        chat(
            LlmChatRequest(
                messages = listOf(LlmMessage("user", "Reply OK")),
                maxTokens = 16,
                temperature = 0.0
            )
        )
}
