package com.openfilmly.core.llm

import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderKind
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow

/**
 * 统一大模型客户端抽象接口（对应 Flutter `LlmClient` / Swift `LlmClient`）。
 * 所有服务商适配器（Gemini、OpenAI 兼容、Anthropic）均实现此接口。
 */
interface LlmClient {
    /** 当前客户端对应的服务商 ID（如 `gemini`、`openai`、`anthropic`、`ollama`）。 */
    val providerId: String

    /** 当前使用的模型标识。 */
    val modelName: String

    /** 执行一次非流式补全请求并返回汇总响应；失败抛出已脱敏的 [LlmException]。 */
    suspend fun complete(request: LlmRequest): LlmResponse

    /**
     * 执行流式请求，实时产出文本增量、工具调用与完成事件（冷流，收集时才发请求；
     * 取消收集即中止底层连接）。失败以已脱敏的 [LlmException] 终止流。
     * 默认实现退化为一次非流式补全，再按统一事件协议回放。
     */
    fun streamEvents(request: LlmRequest): Flow<LlmStreamEvent> = flow {
        val response = complete(request)
        if (response.text.isNotEmpty()) emit(LlmStreamEvent.TextDelta(response.text))
        for (call in response.toolCalls) emit(LlmStreamEvent.ToolCall(call))
        emit(LlmStreamEvent.Done(response))
    }

    /** 发送轻量探测请求验证凭证与连通性，失败时抛出 [LlmException]。 */
    suspend fun testConnection(): LlmResponse =
        complete(LlmRequest(messages = listOf(LlmMessage(LlmRole.USER, "OK")), maxOutputTokens = 16))

    // ── 兼容旧调用方的薄封装 ──

    /** 旧版对话入口：`systemPrompt` 折叠为首条 system 消息后走 [complete]。 */
    suspend fun chat(request: LlmChatRequest): LlmChatResponse {
        val startedAt = System.nanoTime()
        val messages = buildList {
            request.systemPrompt?.takeIf { it.isNotBlank() }?.let { add(LlmMessage(LlmRole.SYSTEM, it)) }
            addAll(request.messages)
        }
        val response = complete(
            LlmRequest(
                messages = messages,
                temperature = request.temperature,
                maxOutputTokens = request.maxTokens
            )
        )
        return LlmChatResponse(
            text = response.text.trim(),
            modelUsed = response.model.ifBlank { modelName },
            providerId = providerId,
            latencyMs = (System.nanoTime() - startedAt) / 1_000_000
        )
    }

    /**
     * 文本向量。与 Flutter 一致，语义检索统一使用本地确定性向量（`LocalEmbeddingService`），
     * 不调用服务商 Embeddings 接口——否则入库向量与查询向量维度不一致，余弦相似度没有意义。
     */
    suspend fun embed(text: String): List<Float> = LlmClientFactory.fallbackDeterministicEmbedding(text)
}

/** 旧版对话请求（新代码请用 [LlmRequest]）。 */
data class LlmChatRequest(
    val messages: List<LlmMessage>,
    val model: String? = null,
    val temperature: Double = 0.3,
    val maxTokens: Int = 2048,
    val systemPrompt: String? = null
)

/** 旧版对话响应（新代码请用 [LlmResponse]）。 */
data class LlmChatResponse(
    val text: String,
    val modelUsed: String,
    val providerId: String,
    val latencyMs: Long = 0L
)

/**
 * 根据 [LlmSettings] 或指定服务商凭证构建对应的 [LlmClient]（对应 Flutter `LlmClientFactory`）。
 */
object LlmClientFactory {
    /** 根据当前激活的服务商构建可用客户端；若未配置或配置不完整则返回 null。 */
    fun createActive(settings: LlmSettings, http: HttpTransport): LlmClient? {
        val activeId = settings.activeProviderId.trim()
        if (activeId.isEmpty()) return null
        return createForProvider(settings, activeId, http)
    }

    /** 为指定 [providerId] 构建客户端（可选传入未落盘的 [overrideCredential] 用于连接测试）。 */
    fun createForProvider(
        settings: LlmSettings,
        providerId: String,
        http: HttpTransport,
        overrideCredential: LlmProviderConfig? = null
    ): LlmClient? {
        val id = providerId.trim()
        if (id.isEmpty()) return null
        if (overrideCredential != null) {
            return createFromCredential(id, overrideCredential, http)
        }
        if (!settings.isProviderConfigured(id)) return null
        val resolved = settings.resolveCredential(id) ?: return null
        return createFromCredential(id, resolved, http)
    }

    /** 直接从单组（可能尚未落盘的）凭证构建客户端；若必填字段缺失则返回 null。 */
    fun createFromCredential(
        providerId: String,
        credential: LlmProviderConfig,
        http: HttpTransport
    ): LlmClient? {
        val id = providerId.trim()
        if (id.isEmpty()) return null

        val preset = LlmProviderPresets.byIdOrCustom(id)
        val apiKey = credential.apiKey.trim()
        val baseUrl = credential.baseUrl.trim().ifEmpty { preset.defaultBaseUrl }
        val model = credential.model.trim().ifEmpty { preset.defaultModel }

        if (preset.requiresApiKey && apiKey.isEmpty()) return null
        if (baseUrl.isEmpty() || model.isEmpty()) return null

        if (preset.id == LlmProviderPresets.llamacpp.id &&
            (credential.baseUrl.trim().isEmpty() || baseUrl == preset.defaultBaseUrl || baseUrl.startsWith("embedded://"))
        ) {
            return EmbeddedLlamaLlmClient(providerId = id, modelName = model)
        }

        return when (preset.kind) {
            LlmProviderKind.GEMINI -> GeminiLlmClient(
                providerId = id,
                apiKey = apiKey,
                baseUrl = baseUrl,
                model = model,
                http = http
            )
            LlmProviderKind.OPENAI_COMPATIBLE -> OpenAiCompatibleLlmClient(
                providerId = id,
                apiKey = apiKey,
                baseUrl = baseUrl,
                model = model,
                requiresApiKey = preset.requiresApiKey,
                http = http
            )
            LlmProviderKind.ANTHROPIC -> AnthropicLlmClient(
                providerId = id,
                apiKey = apiKey,
                baseUrl = baseUrl,
                model = model,
                http = http
            )
        }
    }

    /** 旧入口：必填字段缺失时抛出 [LlmErrorKind.NOT_CONFIGURED]（新代码请用 [createFromCredential]）。 */
    fun create(providerId: String, config: LlmProviderConfig, http: HttpTransport): LlmClient {
        createFromCredential(providerId, config, http)?.let { return it }
        val preset = LlmProviderPresets.byIdOrCustom(providerId.trim())
        val message = if (preset.requiresApiKey && config.apiKey.isBlank()) {
            "尚未配置 API Key，请先在 AI 设置中填写。"
        } else {
            "模型名称或服务地址未配置完整，请先检查 AI 设置。"
        }
        throw LlmException(kind = LlmErrorKind.NOT_CONFIGURED, message = message)
    }

    /**
     * 确定性本地词袋/语义哈希向量（离线可用，入库与查询共用同一算法以保证可比）。
     */
    fun fallbackDeterministicEmbedding(text: String, dimensions: Int = 64): List<Float> {
        val vec = FloatArray(dimensions)
        val tokens = text.lowercase()
            .replace(Regex("""[^\p{L}\p{N}\u4e00-\u9fff]+"""), " ")
            .trim()
            .split(Regex("""\s+"""))
            .filter { it.isNotBlank() }

        for (token in tokens) {
            // 按字符 n-gram 与整词联合投射到固定维度
            addTokenToVec(token, vec, weight = 1.5f)
            if (token.length >= 2) {
                for (i in 0 until token.length - 1) {
                    addTokenToVec(token.substring(i, i + 2), vec, weight = 0.8f)
                }
            }
        }
        val norm = kotlin.math.sqrt(vec.fold(0.0) { acc, v -> acc + v * v }).toFloat()
        if (norm > 1e-6f) {
            for (i in vec.indices) vec[i] /= norm
        }
        return vec.toList()
    }

    private fun addTokenToVec(token: String, vec: FloatArray, weight: Float) {
        val h = token.hashCode()
        val idx = ((h and 0x7FFFFFFF) % vec.size)
        val sign = if ((h and 1) == 0) 1f else -1f
        vec[idx] += sign * weight
    }
}

/** AI 设置页「测试连接」的真实探测实现：用（可能尚未落盘的）表单凭证发送一次轻量补全请求。 */
object LlmConnectionTester {
    /** 探测成功返回往返耗时（毫秒）；失败抛出已脱敏、可直接展示的 [LlmException]。 */
    suspend fun test(providerId: String, credential: LlmProviderConfig, http: HttpTransport): Long {
        val client = LlmClientFactory.createFromCredential(providerId, credential, http)
            ?: throw LlmException(
                kind = LlmErrorKind.NOT_CONFIGURED,
                message = "无法构建模型客户端，请检查参数配置"
            )
        val startedAt = System.nanoTime()
        try {
            client.testConnection()
        } catch (error: Throwable) {
            if (LlmHttpSupport.isCancellation(error)) throw error
            throw LlmHttpSupport.mapTransportError(error, credential.apiKey)
        }
        return (System.nanoTime() - startedAt) / 1_000_000
    }
}
