package com.openfilmly.core

import com.openfilmly.core.llm.AnthropicLlmClient
import com.openfilmly.core.llm.GeminiLlmClient
import com.openfilmly.core.llm.LlmChatRequest
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.LlmConnectionTester
import com.openfilmly.core.llm.LlmErrorKind
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.llm.LlmHttpSupport
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmRole
import com.openfilmly.core.llm.LlmStreamEvent
import com.openfilmly.core.llm.LlmToolCall
import com.openfilmly.core.llm.LlmToolDeclaration
import com.openfilmly.core.llm.OpenAiCompatibleLlmClient
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.JdkHttpTransport
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetSocketAddress

class LlmProvidersTests {

    @Test
    fun `all 12 presets route to correct protocol endpoints and auth headers`() = runTest {
        assertEquals(12, LlmProviderPresets.all.size)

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

        // 测试 Gemini 协议：使用 x-goog-api-key 请求头，严禁拼入 URL 查询参数
        val gemini = LlmClientFactory.create("gemini", LlmProviderConfig(apiKey = "gem-key"), http)
        assertTrue(gemini is GeminiLlmClient)
        assertEquals("Gemini Ready", gemini.testConnection().text)
        assertEquals("gem-key", requests.last().headers["x-goog-api-key"])
        assertFalse(requests.last().url.contains("gem-key"))

        // 测试 Anthropic Claude 协议
        val claude = LlmClientFactory.create("anthropic", LlmProviderConfig(apiKey = "ant-key"), http)
        assertTrue(claude is AnthropicLlmClient)
        assertEquals("Claude Ready", claude.testConnection().text)
        assertEquals("ant-key", requests.last().headers["x-api-key"])
        assertEquals(AnthropicLlmClient.API_VERSION, requests.last().headers["anthropic-version"])

        // 测试 OpenAI 兼容协议全家族（含免 Key 的 Ollama 与国产大模型）；llamacpp 走进程内端侧推理
        val openAiIds = listOf(
            "openai", "deepseek", "openrouter", "qwen",
            "moonshot", "zhipu", "siliconflow", "ollama", "custom"
        )
        for (id in openAiIds) {
            val isLocalNoKey = id == "ollama"
            val cfg = if (isLocalNoKey) LlmProviderConfig() else LlmProviderConfig(
                apiKey = "sk-$id",
                baseUrl = if (id == "custom") "http://localhost:1234/v1" else "",
                model = if (id == "custom") "custom-model" else ""
            )
            val client = LlmClientFactory.create(id, cfg, http)
            assertTrue(client is OpenAiCompatibleLlmClient)
            val resp = client.chat(LlmChatRequest(listOf(LlmMessage("user", "ping"))))
            assertEquals("OpenAI Ready", resp.text)
            assertEquals(id, resp.providerId)
            if (isLocalNoKey) {
                assertNull(requests.last().headers["Authorization"])
            } else {
                assertEquals("Bearer sk-$id", requests.last().headers["Authorization"])
            }
        }

        // 验证 llamacpp 默认路由到进程内端侧 EmbeddedLlamaLlmClient
        val embeddedClient = LlmClientFactory.create("llamacpp", LlmProviderConfig(), http)
        assertTrue(embeddedClient is com.openfilmly.core.llm.EmbeddedLlamaLlmClient)
    }

    @Test
    fun `unconfigured key, 401 and 429 are classified with explicit LlmErrorKind`() = runTest {
        val http401 = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse =
                HttpResponse(401, body = "Unauthorized".encodeToByteArray())
        }
        assertNull(LlmClientFactory.createActive(LlmSettings(activeProviderId = "openai"), http401))

        val missingKeyErr = runCatching {
            LlmClientFactory.create("openai", LlmProviderConfig(), http401)
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmErrorKind.NOT_CONFIGURED, missingKeyErr?.kind)

        val authErr = runCatching {
            LlmClientFactory.create("deepseek", LlmProviderConfig(apiKey = "bad"), http401).testConnection()
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmErrorKind.AUTH, authErr?.kind)

        val http429 = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse =
                HttpResponse(429, body = "Too Many Requests".encodeToByteArray())
        }
        val rateErr = runCatching {
            LlmClientFactory.create("gemini", LlmProviderConfig(apiKey = "k"), http429).testConnection()
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmErrorKind.RATE_LIMIT, rateErr?.kind)
    }

    @Test
    fun `openai complete, reasoning params, full endpoint url, http 200 error, streaming and redaction`() = runTest {
        val capturedBodies = mutableListOf<String>()
        val capturedUrls = mutableListOf<String>()
        val ssePayload = buildString {
            append("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n\n")
            append("data: {\"choices\":[{\"delta\":{\"content\":\"影库\",\"tool_calls\":[{\"index\":0,\"id\":\"call_s1\",\"function\":{\"name\":\"audit_library\",\"arguments\":\"{\\\"scope\\\":\\\"all\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\n")
            append("data: [DONE]\n\n")
        }

        val transport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                capturedUrls += request.url
                capturedBodies += request.body?.decodeToString().orEmpty()
                val bodyStr = request.body?.decodeToString().orEmpty()
                return if (bodyStr.contains("\"stream\":true")) {
                    HttpResponse(200, headers = mapOf("content-type" to "text/event-stream"), body = ssePayload.encodeToByteArray())
                } else {
                    HttpResponse(
                        200,
                        headers = mapOf("content-type" to "application/json"),
                        body = """{"model":"o4-mini","choices":[{"message":{"role":"assistant","content":"将为您体检。","tool_calls":[{"id":"call_1","type":"function","function":{"name":"audit_library","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}""".encodeToByteArray()
                    )
                }
            }
        }

        // 完整 /chat/completions 端点直填 + o4-mini 推理模型参数校验
        val client = OpenAiCompatibleLlmClient(
            providerId = "openai",
            apiKey = "sk-secret-1234567890",
            baseUrl = "https://proxy.example.com/v1/chat/completions",
            model = "o4-mini",
            http = transport
        )
        assertEquals("https://proxy.example.com/v1/chat/completions", client.endpointUrl)

        val resp = client.complete(
            LlmRequest(
                messages = listOf(LlmMessage(LlmRole.USER, "检查片库")),
                temperature = 0.7,
                maxOutputTokens = 512
            )
        )
        assertEquals("将为您体检。", resp.text)
        assertEquals("audit_library", resp.toolCalls.firstOrNull()?.name)
        val reqBody = capturedBodies.last()
        assertTrue(reqBody.contains("\"max_completion_tokens\":512"))
        assertFalse(reqBody.contains("\"temperature\""))

        // 流式事件聚合
        val events = client.streamEvents(LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "hi")))).toList()
        val deltas = events.filterIsInstance<LlmStreamEvent.TextDelta>().joinToString("") { it.delta }
        assertEquals("你好影库", deltas)
        val toolEv = events.filterIsInstance<LlmStreamEvent.ToolCall>().single()
        assertEquals("audit_library", toolEv.call.name)
        assertEquals("{\"scope\":\"all\"}", toolEv.call.argumentsJson)
        val done = events.filterIsInstance<LlmStreamEvent.Done>().single()
        assertEquals("你好影库", done.response.text)

        // HTTP 200 但响应体带 error 对象
        val http200ErrTransport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(
                200,
                body = """{"error":{"type":"invalid_request_error","code":"invalid_api_key","message":"Incorrect API key sk-secret-1234567890"}}""".encodeToByteArray()
            )
        }
        val err200 = runCatching {
            OpenAiCompatibleLlmClient(
                providerId = "openai",
                apiKey = "sk-secret-1234567890",
                baseUrl = "https://api.openai.com/v1",
                model = "gpt-4o-mini",
                http = http200ErrTransport
            ).complete(LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "hi"))))
        }.exceptionOrNull() as? LlmException
        assertEquals(LlmErrorKind.AUTH, err200?.kind)
        assertFalse(err200?.message?.contains("sk-secret-1234567890") == true)

        // 脱敏工具校验
        val redacted = LlmHttpSupport.sanitizeErrorText(
            "Failed Bearer sk-secret-1234567890 and AIzaSyDummySecretKey999?key=abc",
            apiKey = "sk-secret-1234567890"
        )
        assertFalse(redacted.contains("sk-secret-1234567890"))
        assertFalse(redacted.contains("AIzaSyDummySecretKey999"))
    }

    @Test
    fun `gemini and anthropic multi-turn tool serialization, missing candidates and streaming`() = runTest {
        // 1. Gemini 多轮 functionCall(含 thoughtSignature) + functionResponse 序列化 & 缺失 candidates 处理
        val geminiPayloads = mutableListOf<JsonObject>()
        val geminiTransport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                val body = kotlinx.serialization.json.Json.parseToJsonElement(request.body!!.decodeToString()).jsonObject
                geminiPayloads += body
                return if (request.url.contains("streamGenerateContent")) {
                    val sse = """
                        data: {"usageMetadata":{"promptTokenCount":10}}
                        
                        data: {"candidates":[{"content":{"parts":[{"text":"流式"},{"functionCall":{"name":"search_library","args":{"query":"星际穿越"}}}]},"finishReason":"STOP"}]}
                        
                    """.trimIndent()
                    HttpResponse(200, headers = mapOf("content-type" to "text/event-stream"), body = sse.encodeToByteArray())
                } else {
                    // 第一块只有 usageMetadata 缺少 candidates 也不崩溃
                    HttpResponse(200, body = """{"usageMetadata":{"promptTokenCount":5}}""".encodeToByteArray())
                }
            }
        }
        val gemini = GeminiLlmClient(apiKey = "AIzaTestKey12345", model = "gemini-2.5-flash", http = geminiTransport)
        val emptyCandidateResp = gemini.complete(
            LlmRequest(
                messages = listOf(
                    LlmMessage(LlmRole.USER, "找片"),
                    LlmMessage(
                        role = LlmRole.ASSISTANT,
                        toolCalls = listOf(
                            LlmToolCall(
                                id = "c1",
                                name = "search_library",
                                argumentsJson = """{"query":"星际"}""",
                                thoughtSignature = "sig_abc"
                            )
                        )
                    ),
                    LlmMessage(role = LlmRole.TOOL, text = """[{"title":"星际穿越"}]""", toolCallId = "c1", toolName = "search_library")
                ),
                tools = listOf(
                    LlmToolDeclaration(
                        name = "search_library",
                        description = "搜索媒体库",
                        parametersJsonSchema = buildJsonObject { put("type", "object") }
                    )
                )
            )
        )
        assertEquals("", emptyCandidateResp.text)
        val contents = geminiPayloads.last()["contents"]!!.jsonArray
        val modelParts = contents[1].jsonObject["parts"]!!.jsonArray
        assertEquals("sig_abc", modelParts[0].jsonObject["thoughtSignature"]!!.jsonPrimitive.content)
        val toolTurn = contents[2].jsonObject
        assertEquals("user", toolTurn["role"]!!.jsonPrimitive.content)
        assertTrue(toolTurn["parts"]!!.jsonArray[0].jsonObject.containsKey("functionResponse"))

        val gEvents = gemini.streamEvents(LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "hi")))).toList()
        assertEquals("流式", gEvents.filterIsInstance<LlmStreamEvent.TextDelta>().joinToString("") { it.delta })
        assertEquals("search_library", gEvents.filterIsInstance<LlmStreamEvent.ToolCall>().single().call.name)

        // 2. Anthropic /v1/messages 端点归一化、tool_use/tool_result 多轮与流式解析
        val anthropicPayloads = mutableListOf<JsonObject>()
        val anthropicTransport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                anthropicPayloads += kotlinx.serialization.json.Json.parseToJsonElement(request.body!!.decodeToString()).jsonObject
                return if (request.body!!.decodeToString().contains("\"stream\":true")) {
                    val sse = """
                        event: message_start
                        data: {"type":"message_start","message":{"model":"claude-3-5-haiku-latest","usage":{"input_tokens":8}}}

                        event: content_block_start
                        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

                        event: content_block_delta
                        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"克劳德"}}

                        event: content_block_start
                        data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_9","name":"audit_library","input":{}}}

                        event: content_block_delta
                        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"mode\":\"quick\"}"}}

                        event: content_block_stop
                        data: {"type":"content_block_stop","index":1}

                        event: message_stop
                        data: {"type":"message_stop"}
                    """.trimIndent()
                    HttpResponse(200, headers = mapOf("content-type" to "text/event-stream"), body = sse.encodeToByteArray())
                } else {
                    HttpResponse(
                        200,
                        body = """{"model":"claude-3-5-haiku-latest","content":[{"type":"text","text":"完成"},{"type":"tool_use","id":"toolu_1","name":"build_smart_collection","input":{"name":"高分"}}],"stop_reason":"tool_use"}""".encodeToByteArray()
                    )
                }
            }
        }
        val claude = AnthropicLlmClient(
            apiKey = "sk-ant-key",
            baseUrl = "https://proxy.anthropic.local/v1/messages",
            model = "claude-3-5-haiku-latest",
            http = anthropicTransport
        )
        assertEquals("https://proxy.anthropic.local/v1/messages", claude.endpointUrl)

        val cResp = claude.complete(
            LlmRequest(
                messages = listOf(
                    LlmMessage(LlmRole.SYSTEM, "你是影库管家"),
                    LlmMessage(LlmRole.USER, "创建高分合集"),
                    LlmMessage(
                        role = LlmRole.ASSISTANT,
                        toolCalls = listOf(LlmToolCall(id = "toolu_0", name = "audit_library", argumentsJson = "{}"))
                    ),
                    LlmMessage(role = LlmRole.TOOL, text = """{"ok":true}""", toolCallId = "toolu_0", toolName = "audit_library")
                )
            )
        )
        assertEquals("build_smart_collection", cResp.toolCalls.firstOrNull()?.name)
        val cMsgs = anthropicPayloads.last()["messages"]!!.jsonArray
        assertEquals("tool_use", cMsgs[1].jsonObject["content"]!!.jsonArray[0].jsonObject["type"]!!.jsonPrimitive.content)
        assertEquals("tool_result", cMsgs[2].jsonObject["content"]!!.jsonArray[0].jsonObject["type"]!!.jsonPrimitive.content)

        val cEvents = claude.streamEvents(LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "hi")))).toList()
        assertEquals("克劳德", cEvents.filterIsInstance<LlmStreamEvent.TextDelta>().joinToString("") { it.delta })
        val cTool = cEvents.filterIsInstance<LlmStreamEvent.ToolCall>().single()
        assertEquals("audit_library", cTool.call.name)
        assertEquals("{\"mode\":\"quick\"}", cTool.call.argumentsJson)
    }

    @Test
    fun `local http server error paths and connection tester work end to end`() = runTest {
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        var statusToReturn = 200
        var bodyToReturn = """{"model":"local-qwen","choices":[{"message":{"content":"OK"}}]}"""
        server.createContext("/v1/chat/completions") { exchange ->
            exchange.requestBody.readBytes()
            val bytes = bodyToReturn.encodeToByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(statusToReturn, bytes.size.toLong())
            exchange.responseBody.use { it.write(bytes) }
        }
        server.start()
        try {
            val baseUrl = "http://127.0.0.1:${server.address.port}/v1"
            val http = JdkHttpTransport()

            // 1. 正常连接测试
            val latency = LlmConnectionTester.test(
                providerId = "custom",
                credential = LlmProviderConfig(apiKey = "sk-local-secret", baseUrl = baseUrl, model = "local-qwen"),
                http = http
            )
            assertTrue(latency >= 0L)

            // 2. 400 API_KEY_INVALID 归类为 AUTH 并脱敏
            statusToReturn = 400
            bodyToReturn = """{"error":{"message":"API_KEY_INVALID sk-local-secret"}}"""
            val err400 = runCatching {
                LlmConnectionTester.test(
                    providerId = "custom",
                    credential = LlmProviderConfig(apiKey = "sk-local-secret", baseUrl = baseUrl, model = "local-qwen"),
                    http = http
                )
            }.exceptionOrNull() as? LlmException
            assertEquals(LlmErrorKind.AUTH, err400?.kind)
            assertFalse(err400?.message?.contains("sk-local-secret") == true)

            // 3. 500 归类为 SERVER
            statusToReturn = 502
            bodyToReturn = """{"error":{"message":"upstream down"}}"""
            val err502 = runCatching {
                LlmConnectionTester.test(
                    providerId = "custom",
                    credential = LlmProviderConfig(apiKey = "sk-local-secret", baseUrl = baseUrl, model = "local-qwen"),
                    http = http
                )
            }.exceptionOrNull() as? LlmException
            assertEquals(LlmErrorKind.SERVER, err502?.kind)
        } finally {
            server.stop(0)
        }
    }
}
