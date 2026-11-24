package com.openfilmly.core

import com.openfilmly.core.llm.LlmChatRequest
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LlmProvidersTests {

    @Test
    fun `all 11 presets route to correct protocol endpoints and auth headers`() = runTest {
        assertEquals(11, LlmProviderPresets.all.size)

        val requests = mutableListOf<HttpRequest>()
        val http = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                requests += request
                return when {
                    request.url.contains(":generateContent") -> HttpResponse(
                        200,
                        body = """{"candidates":[{"content":{"parts":[{"text":"Gemini Ready"}]}}]}""".encodeToByteArray()
                    )
                    request.url.endsWith("/messages") -> HttpResponse(
                        200,
                        body = """{"model":"claude-3-5-sonnet","content":[{"type":"text","text":"Claude Ready"}]}""".encodeToByteArray()
                    )
                    else -> HttpResponse(
                        200,
                        body = """{"model":"mock-model","choices":[{"message":{"content":"OpenAI Ready"}}]}""".encodeToByteArray()
                    )
                }
            }
        }

        // 测试 Gemini 协议
        val gemini = LlmClientFactory.create("gemini", LlmProviderConfig(apiKey = "gem-key"), http)
        assertEquals("Gemini Ready", gemini.testConnection().text)
        assertTrue(requests.last().url.contains("key=gem-key"))

        // 测试 Anthropic Claude 协议
        val claude = LlmClientFactory.create("anthropic", LlmProviderConfig(apiKey = "ant-key"), http)
        assertEquals("Claude Ready", claude.testConnection().text)
        assertEquals("ant-key", requests.last().headers["x-api-key"])
        assertEquals("2023-06-01", requests.last().headers["anthropic-version"])

        // 测试 OpenAI 兼容协议全家族（含免 Key 的 Ollama 与国产大模型）
        val openAiIds = listOf(
            "openai", "deepseek", "openrouter", "qwen",
            "moonshot", "zhipu", "siliconflow", "ollama", "custom"
        )
        for (id in openAiIds) {
            val cfg = if (id == "ollama") LlmProviderConfig() else LlmProviderConfig(apiKey = "sk-$id", baseUrl = if (id == "custom") "http://localhost:1234/v1" else "")
            val client = LlmClientFactory.create(id, cfg, http)
            val resp = client.chat(LlmChatRequest(listOf(LlmMessage("user", "ping"))))
            assertEquals("OpenAI Ready", resp.text)
            assertEquals(id, resp.providerId)
        }
    }

    @Test
    fun `unconfigured key, 401 and 429 are classified with explicit LlmException kind`() = runTest {
        val http401 = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(401, body = "Unauthorized".encodeToByteArray())
        }
        val missingKeyErr = runCatching {
            LlmClientFactory.createActive(LlmSettings(activeProviderId = "openai"), http401)
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmException.Kind.UNCONFIGURED, missingKeyErr?.kind)

        val authErr = runCatching {
            LlmClientFactory.create("deepseek", LlmProviderConfig(apiKey = "bad"), http401).testConnection()
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmException.Kind.UNAUTHORIZED, authErr?.kind)

        val http429 = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(429, body = "Too Many Requests".encodeToByteArray())
        }
        val rateErr = runCatching {
            LlmClientFactory.create("gemini", LlmProviderConfig(apiKey = "k"), http429).testConnection()
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmException.Kind.RATE_LIMITED, rateErr?.kind)
    }
}
