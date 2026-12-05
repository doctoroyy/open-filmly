package com.openfilmly.core.models

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.util.UUID

/** 媒体资源来源类型。 */
@Serializable
enum class ResourceSourceType(val rawValue: String, val label: String) {
    @SerialName("local") LOCAL("local", "本地目录"),
    @SerialName("webdav") WEBDAV("webdav", "WebDAV"),
    @SerialName("smb") SMB("smb", "SMB"),
    @SerialName("emby") EMBY("emby", "Emby"),
    @SerialName("jellyfin") JELLYFIN("jellyfin", "Jellyfin"),
    @SerialName("openlist") OPENLIST("openlist", "OpenList"),
    @SerialName("cloud") CLOUD("cloud", "云盘");

    companion object {
        fun fromRaw(raw: String?): ResourceSourceType {
            val normalized = raw?.trim()?.lowercase().orEmpty()
            if (normalized == "alist") return OPENLIST
            return entries.firstOrNull {
                it.rawValue.equals(normalized, ignoreCase = true)
            } ?: WEBDAV
        }
    }
}

/** 已保存的文件与媒体来源配置项。 */
@Serializable
data class ResourceSource(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val type: ResourceSourceType,
    val endpoint: String = "",
    @SerialName("protocol") val protocolScheme: String = "https",
    val port: String = "",
    val username: String = "",
    val password: String = "",
    val domain: String = "",
    val path: String = "/",
    val importedPaths: List<String> = emptyList(),
    val enabled: Boolean = true,
)

/** 大模型协议家族。 */
@Serializable
enum class LlmProviderKind(val rawValue: String) {
    @SerialName("gemini") GEMINI("gemini"),
    @SerialName("openaiCompatible") OPENAI_COMPATIBLE("openaiCompatible"),
    @SerialName("anthropic") ANTHROPIC("anthropic"),
}

/** 内置模型服务商预设定义。 */
data class LlmProviderPreset(
    val id: String,
    val displayName: String,
    val kind: LlmProviderKind,
    val defaultBaseUrl: String,
    val defaultModel: String,
    val suggestedModels: List<String>,
    val requiresApiKey: Boolean,
)

/** 全部 11 家内置模型服务商预设注册表（与 Flutter `llm_provider_presets.dart` 逐项一致）。 */
object LlmProviderPresets {
    val gemini = LlmProviderPreset(
        id = "gemini",
        displayName = "Gemini",
        kind = LlmProviderKind.GEMINI,
        defaultBaseUrl = "https://generativelanguage.googleapis.com/v1beta",
        defaultModel = "gemini-2.5-flash",
        suggestedModels = listOf("gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"),
        requiresApiKey = true,
    )
    val openai = LlmProviderPreset(
        id = "openai",
        displayName = "OpenAI",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://api.openai.com/v1",
        defaultModel = "gpt-4o-mini",
        suggestedModels = listOf("gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "o4-mini"),
        requiresApiKey = true,
    )
    val anthropic = LlmProviderPreset(
        id = "anthropic",
        displayName = "Anthropic",
        kind = LlmProviderKind.ANTHROPIC,
        defaultBaseUrl = "https://api.anthropic.com",
        defaultModel = "claude-3-5-haiku-latest",
        suggestedModels = listOf("claude-3-5-haiku-latest", "claude-sonnet-4-20250514", "claude-3-7-sonnet-latest"),
        requiresApiKey = true,
    )
    val deepseek = LlmProviderPreset(
        id = "deepseek",
        displayName = "DeepSeek",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://api.deepseek.com/v1",
        defaultModel = "deepseek-chat",
        suggestedModels = listOf("deepseek-chat", "deepseek-reasoner"),
        requiresApiKey = true,
    )
    val openrouter = LlmProviderPreset(
        id = "openrouter",
        displayName = "OpenRouter",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://openrouter.ai/api/v1",
        defaultModel = "openai/gpt-4o-mini",
        suggestedModels = listOf("openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet", "google/gemini-2.5-flash"),
        requiresApiKey = true,
    )
    val qwen = LlmProviderPreset(
        id = "qwen",
        displayName = "通义千问",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://dashscope.aliyuncs.com/compatible-mode/v1",
        defaultModel = "qwen-plus",
        suggestedModels = listOf("qwen-plus", "qwen-turbo", "qwen-max"),
        requiresApiKey = true,
    )
    val moonshot = LlmProviderPreset(
        id = "moonshot",
        displayName = "Moonshot",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://api.moonshot.cn/v1",
        defaultModel = "moonshot-v1-8k",
        suggestedModels = listOf("moonshot-v1-8k", "moonshot-v1-32k", "kimi-latest"),
        requiresApiKey = true,
    )
    val zhipu = LlmProviderPreset(
        id = "zhipu",
        displayName = "智谱",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://open.bigmodel.cn/api/paas/v4",
        defaultModel = "glm-4-flash",
        suggestedModels = listOf("glm-4-flash", "glm-4-plus", "glm-4-air"),
        requiresApiKey = true,
    )
    val siliconflow = LlmProviderPreset(
        id = "siliconflow",
        displayName = "硅基流动",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "https://api.siliconflow.cn/v1",
        defaultModel = "Qwen/Qwen2.5-72B-Instruct",
        suggestedModels = listOf("Qwen/Qwen2.5-72B-Instruct", "deepseek-ai/DeepSeek-V3"),
        requiresApiKey = true,
    )
    val ollama = LlmProviderPreset(
        id = "ollama",
        displayName = "Ollama 本地",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "http://localhost:11434/v1",
        defaultModel = "llama3.2",
        suggestedModels = listOf("llama3.2", "qwen2.5:7b", "deepseek-r1:8b"),
        requiresApiKey = false,
    )
    val llamacpp = LlmProviderPreset(
        id = "llamacpp",
        displayName = "llama.cpp 本地",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "http://localhost:8080/v1",
        defaultModel = "qwen3.5-0.8b-instruct",
        suggestedModels = listOf("qwen3.5-0.8b-instruct", "qwen2.5-1.5b-instruct", "gemma-3-1b-it", "qwen2.5-3b-instruct"),
        requiresApiKey = false,
    )
    val custom = LlmProviderPreset(
        id = "custom",
        displayName = "自定义 OpenAI 兼容",
        kind = LlmProviderKind.OPENAI_COMPATIBLE,
        defaultBaseUrl = "",
        defaultModel = "",
        suggestedModels = emptyList(),
        requiresApiKey = true,
    )

    val all: List<LlmProviderPreset> = listOf(
        gemini, openai, anthropic, deepseek, openrouter,
        qwen, moonshot, zhipu, siliconflow, ollama, llamacpp, custom,
    )

    fun findById(id: String): LlmProviderPreset? = all.firstOrNull { it.id == id }
    fun byIdOrCustom(id: String): LlmProviderPreset = findById(id) ?: custom

    /** 判断服务商是否为纯本地推理引擎（免云端隐私弹窗）。 */
    fun isLocalProvider(id: String): Boolean = id == ollama.id || id == llamacpp.id

    /** 判断是否为 0.5B–3B 级别轻量本地模型，用于自动启用精简 System Prompt。 */
    fun isCompactLocalModel(providerId: String, model: String): Boolean {
        if (!isLocalProvider(providerId)) return false
        val m = model.lowercase()
        val tokens = listOf("0.5b", "0.6b", "0.8b", "1b", "1.5b", "1.7b", "2b", "3b", "mini", "tiny", "nano")
        return providerId == llamacpp.id || tokens.any { m.contains(it) }
    }
}

/** 单个模型服务商接入凭证配置。 */
@Serializable
data class LlmProviderConfig(
    val apiKey: String = "",
    val baseUrl: String = "",
    val model: String = "",
)

/** 多模型全局持久化配置。 */
@Serializable
data class LlmSettings(
    val activeProviderId: String = "gemini",
    val providers: Map<String, LlmProviderConfig> = emptyMap(),
) {
    /** 当前激活服务商保存的凭证（未保存过则为 null）。 */
    val activeCredential: LlmProviderConfig?
        get() = activeProviderId.trim().takeIf { it.isNotEmpty() }?.let { providers[it] }

    /** 当前激活服务商是否已满足可用配置条件。 */
    val hasActiveProviderConfigured: Boolean
        get() = isProviderConfigured(activeProviderId)

    /** 任意服务商是否已完成可用配置。 */
    val hasAnyConfiguredProvider: Boolean
        get() = providers.keys.any { isProviderConfigured(it) }

    /** 所有已完成配置的服务商 ID（按预设顺序优先排列，其后是非预设的自定义 ID）。 */
    val configuredProviderIds: List<String>
        get() {
            val result = LlmProviderPresets.all.map { it.id }.filter { isProviderConfigured(it) }.toMutableList()
            for (id in providers.keys) {
                if (id !in result && isProviderConfigured(id)) result += id
            }
            return result
        }

    /** 更新或写入指定服务商凭证，并可选将其设为当前激活服务商。 */
    fun withProviderCredential(
        providerId: String,
        credential: LlmProviderConfig,
        activate: Boolean = false,
    ): LlmSettings = copy(
        activeProviderId = if (activate) providerId else activeProviderId,
        providers = providers + (providerId to credential),
    )

    /**
     * 移除指定服务商的已保存凭证；若它是当前激活项，则回退到下一个已配置的服务商（都没有时回退 Gemini）。
     * 对应 Flutter 设置页 `_clearProvider` 的回退规则。
     */
    fun removingProvider(providerId: String): LlmSettings {
        val nextProviders = providers - providerId
        var nextActive = activeProviderId
        if (nextActive == providerId) {
            val remaining = LlmSettings(activeProviderId = nextActive, providers = nextProviders)
            nextActive = nextProviders.keys.firstOrNull { remaining.isProviderConfigured(it) }
                ?: LlmProviderPresets.gemini.id
        }
        return LlmSettings(activeProviderId = nextActive, providers = nextProviders)
    }

    /**
     * 解析指定服务商生效的凭证：空白的 baseUrl / model 用预设默认值补全（Flutter `LlmSettings.resolveCredential`）。
     * 该服务商从未保存过时返回 `null`。
     */
    fun resolveCredential(providerId: String): LlmProviderConfig? {
        val credential = providers[providerId] ?: return null
        val preset = LlmProviderPresets.findById(providerId)
        return LlmProviderConfig(
            apiKey = credential.apiKey.trim(),
            baseUrl = credential.baseUrl.trim().ifEmpty { preset?.defaultBaseUrl.orEmpty() },
            model = credential.model.trim().ifEmpty { preset?.defaultModel.orEmpty() },
        )
    }

    /**
     * 指定服务商是否已配置可用（Flutter `LlmSettings.isProviderConfigured`）：
     * 无需 API Key 的服务商（如 Ollama）要求已保存的 baseUrl 与 model 均非空；
     * 其余要求 API Key 非空，且补全默认值后 baseUrl 与 model 均非空。
     */
    fun isProviderConfigured(providerId: String): Boolean {
        val credential = providers[providerId] ?: return false
        val requiresKey = LlmProviderPresets.findById(providerId)?.requiresApiKey ?: true
        if (!requiresKey) {
            return credential.baseUrl.trim().isNotEmpty() && credential.model.trim().isNotEmpty()
        }
        if (credential.apiKey.trim().isEmpty()) return false
        val effective = resolveCredential(providerId) ?: return false
        return effective.baseUrl.isNotEmpty() && effective.model.isNotEmpty()
    }
}

/** 应用全量持久化配置，兼容既有 `app_config` JSON 字段协议。 */
@Serializable
data class AppConfig(
    val smbHost: String = "",
    val smbUsername: String = "guest",
    val smbPassword: String = "",
    val smbDomain: String = "",
    val smbShare: String = "",
    val selectedFolders: List<String> = emptyList(),
    val tmdbApiKey: String = "",
    val tmdbApiBaseUrl: String = "",
    val tmdbImageBaseUrl: String = "",
    val geminiApiKey: String = "",
    val llm: LlmSettings = LlmSettings(),
    val aiExecutionMode: String = "local",
    val aiWorkerPath: String = "",
    val aiModelDirectory: String = "",
    val aiModel: String = "tiny",
    val aiTargetLanguage: String = "zh-CN",
    val aiAllowRemoteText: Boolean = false,
    val aiIndexDirectory: String = "",
    val aiRemoteProvider: String = "",
    val aiRemoteEndpoint: String = "",
    val aiMemoryEnabled: Boolean = true,
    val autoScanOnStartup: Boolean = true,
    val webdavUrl: String = "",
    val webdavUsername: String = "",
    val webdavPassword: String = "",
    val embyUrl: String = "",
    val embyUsername: String = "",
    val embyPassword: String = "",
    val openlistUrl: String = "",
    val openlistUsername: String = "",
    val openlistPassword: String = "",
    val resourceSources: List<ResourceSource> = emptyList(),
    val crashReportingEnabled: Boolean = true,
    val sentryDsn: String = "",
    val llamaServerPath: String = "",
    val llamaModelPath: String = "",
    val llamaLoraPath: String = "",
    val offlineCatalogPath: String = "",
    val themeMode: String = "dark",
) {
    /** 自动兼容旧版单个 `geminiApiKey` 迁移到多服务商 `LlmSettings`。 */
    val effectiveLlmSettings: LlmSettings
        get() {
            if (llm.providers.isNotEmpty() || llm.hasAnyConfiguredProvider) {
                return llm
            }
            val legacyKey = geminiApiKey.trim()
            if (legacyKey.isEmpty()) return llm
            return LlmSettings(
                activeProviderId = LlmProviderPresets.gemini.id,
                providers = mapOf(
                    LlmProviderPresets.gemini.id to LlmProviderConfig(
                        apiKey = legacyKey,
                        baseUrl = LlmProviderPresets.gemini.defaultBaseUrl,
                        model = LlmProviderPresets.gemini.defaultModel,
                    ),
                ),
            )
        }
}
