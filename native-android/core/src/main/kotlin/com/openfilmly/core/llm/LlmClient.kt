package com.openfilmly.core.llm

import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderKind
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.network.HttpTransport

/**
 * 统一大语言模型对话消息与请求/响应抽象。
 */
data class LlmMessage(
    val role: String,
    val content: String
)

data class LlmChatRequest(
    val messages: List<LlmMessage>,
    val model: String? = null,
    val temperature: Double = 0.3,
    val maxTokens: Int = 2048,
    val systemPrompt: String? = null
)

data class LlmChatResponse(
    val text: String,
    val modelUsed: String,
    val providerId: String,
    val latencyMs: Long = 0L
)

class LlmException(
    val kind: Kind,
    message: String,
    val statusCode: Int? = null
) : RuntimeException(message) {
    enum class Kind {
        UNCONFIGURED,
        UNAUTHORIZED,
        RATE_LIMITED,
        NETWORK_ERROR,
        INVALID_RESPONSE
    }
}

interface LlmClient {
    val providerId: String
    suspend fun chat(request: LlmChatRequest): LlmChatResponse
    suspend fun embed(text: String): List<Float>
    suspend fun testConnection(): LlmChatResponse
}

/**
 * 根据全局配置动态实例化 11 家 LLM Provider 的统一工厂与路由器。
 */
object LlmClientFactory {
    fun create(
        providerId: String,
        config: LlmProviderConfig,
        http: HttpTransport
    ): LlmClient {
        val preset = LlmProviderPresets.byIdOrCustom(providerId)
        val effectiveBaseUrl = config.baseUrl.ifBlank { preset.defaultBaseUrl }
        val effectiveModel = config.model.ifBlank { preset.defaultModel }
        val effectiveKey = config.apiKey.trim()

        if (preset.requiresApiKey && effectiveKey.isBlank()) {
            throw LlmException(
                LlmException.Kind.UNCONFIGURED,
                "服务商「${preset.displayName}」尚未配置 API Key"
            )
        }

        return when (preset.kind) {
            LlmProviderKind.GEMINI -> GeminiLlmClient(
                providerId = preset.id,
                apiKey = effectiveKey,
                baseUrl = effectiveBaseUrl,
                defaultModel = effectiveModel,
                http = http
            )
            LlmProviderKind.ANTHROPIC -> AnthropicLlmClient(
                providerId = preset.id,
                apiKey = effectiveKey,
                baseUrl = effectiveBaseUrl,
                defaultModel = effectiveModel,
                http = http
            )
            LlmProviderKind.OPENAI_COMPATIBLE -> OpenAiCompatibleLlmClient(
                providerId = preset.id,
                apiKey = effectiveKey,
                baseUrl = effectiveBaseUrl,
                defaultModel = effectiveModel,
                requiresApiKey = preset.requiresApiKey,
                http = http
            )
        }
    }

    fun createActive(settings: LlmSettings, http: HttpTransport): LlmClient {
        val id = settings.activeProviderId
        val cfg = settings.providers[id] ?: LlmProviderConfig()
        return create(id, cfg, http)
    }

    /**
     * 确定性本地词袋/语义哈希向量回退（当离线或供应商未提供 Embeddings 接口时保证本地向量检索可用）。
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
