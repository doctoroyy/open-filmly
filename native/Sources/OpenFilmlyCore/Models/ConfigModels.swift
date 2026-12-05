import Foundation

/// 媒体来源类型。
public enum ResourceSourceType: String, Codable, CaseIterable, Sendable {
    case local
    case webdav
    case smb
    case emby
    case jellyfin
    case openlist
    case cloud

    public var label: String {
        switch self {
        case .local: return "本地下载"
        case .webdav: return "WebDAV"
        case .smb: return "SMB"
        case .emby: return "Emby"
        case .jellyfin: return "Jellyfin"
        case .openlist: return "OpenList"
        case .cloud: return "云盘"
        }
    }

    public static func fromRaw(_ raw: String?) -> ResourceSourceType {
        let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalized == "alist" { return .openlist }
        return ResourceSourceType(rawValue: normalized) ?? .webdav
    }
}

/// 已保存的文件与媒体来源配置项。
public struct ResourceSource: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var type: ResourceSourceType
    public var endpoint: String
    public var protocolScheme: String
    public var port: String
    public var username: String
    public var password: String
    public var domain: String
    public var path: String
    public var importedPaths: [String]
    public var enabled: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case endpoint
        case protocolScheme = "protocol"
        case port
        case username
        case password
        case domain
        case path
        case importedPaths
        case enabled
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        type: ResourceSourceType,
        endpoint: String = "",
        protocolScheme: String = "https",
        port: String = "",
        username: String = "",
        password: String = "",
        domain: String = "",
        path: String = "/",
        importedPaths: [String] = [],
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.endpoint = endpoint
        self.protocolScheme = protocolScheme
        self.port = port
        self.username = username
        self.password = password
        self.domain = domain
        self.path = path
        self.importedPaths = importedPaths
        self.enabled = enabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let rawType = try c.decodeIfPresent(String.self, forKey: .type)
        type = ResourceSourceType.fromRaw(rawType)
        endpoint = try c.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        protocolScheme = try c.decodeIfPresent(String.self, forKey: .protocolScheme) ?? "https"
        port = try c.decodeIfPresent(String.self, forKey: .port) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? "/"
        importedPaths = try c.decodeIfPresent([String].self, forKey: .importedPaths) ?? []
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    public var displayEndpoint: String {
        if type == .local {
            return endpoint.isEmpty ? "设备存储" : endpoint
        }
        let host = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.isEmpty { return type.label }
        if (type == .webdav || type == .openlist) && !host.contains("://") {
            return "\(protocolScheme)://\(host)"
        }
        return host
    }

    public var isConfigured: Bool {
        switch type {
        case .local:
            return !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .cloud:
            return false
        default:
            return !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// 大模型协议适配器类别。
public enum LlmProviderKind: String, Codable, CaseIterable, Sendable {
    case gemini
    case openaiCompatible
    case anthropic
}

/// 内置模型服务商预设目录中的单个厂商定义。
public struct LlmProviderPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let kind: LlmProviderKind
    public let defaultBaseUrl: String
    public let defaultModel: String
    public let suggestedModels: [String]
    public let requiresApiKey: Bool

    public init(
        id: String,
        displayName: String,
        kind: LlmProviderKind,
        defaultBaseUrl: String,
        defaultModel: String,
        suggestedModels: [String],
        requiresApiKey: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.kind = kind
        self.defaultBaseUrl = defaultBaseUrl
        self.defaultModel = defaultModel
        self.suggestedModels = suggestedModels
        self.requiresApiKey = requiresApiKey
    }
}

/// 全部 11 个内置模型服务商预设目录，按产品推荐顺序排列。
public enum LlmProviderPresets {
    public static let gemini = LlmProviderPreset(
        id: "gemini",
        displayName: "Gemini",
        kind: .gemini,
        defaultBaseUrl: "https://generativelanguage.googleapis.com/v1beta",
        defaultModel: "gemini-2.5-flash",
        suggestedModels: ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.0-flash"],
        requiresApiKey: true
    )

    public static let openai = LlmProviderPreset(
        id: "openai",
        displayName: "OpenAI",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://api.openai.com/v1",
        defaultModel: "gpt-4o-mini",
        suggestedModels: ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "o4-mini"],
        requiresApiKey: true
    )

    public static let anthropic = LlmProviderPreset(
        id: "anthropic",
        displayName: "Anthropic",
        kind: .anthropic,
        defaultBaseUrl: "https://api.anthropic.com",
        defaultModel: "claude-3-5-haiku-latest",
        suggestedModels: ["claude-3-5-haiku-latest", "claude-sonnet-4-20250514", "claude-3-7-sonnet-latest"],
        requiresApiKey: true
    )

    public static let deepseek = LlmProviderPreset(
        id: "deepseek",
        displayName: "DeepSeek",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://api.deepseek.com/v1",
        defaultModel: "deepseek-chat",
        suggestedModels: ["deepseek-chat", "deepseek-reasoner"],
        requiresApiKey: true
    )

    public static let openrouter = LlmProviderPreset(
        id: "openrouter",
        displayName: "OpenRouter",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://openrouter.ai/api/v1",
        defaultModel: "openai/gpt-4o-mini",
        suggestedModels: ["openai/gpt-4o-mini", "anthropic/claude-3.5-sonnet", "google/gemini-2.5-flash"],
        requiresApiKey: true
    )

    public static let qwen = LlmProviderPreset(
        id: "qwen",
        displayName: "通义千问",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://dashscope.aliyuncs.com/compatible-mode/v1",
        defaultModel: "qwen-plus",
        suggestedModels: ["qwen-plus", "qwen-turbo", "qwen-max"],
        requiresApiKey: true
    )

    public static let moonshot = LlmProviderPreset(
        id: "moonshot",
        displayName: "Moonshot",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://api.moonshot.cn/v1",
        defaultModel: "moonshot-v1-8k",
        suggestedModels: ["moonshot-v1-8k", "moonshot-v1-32k", "kimi-latest"],
        requiresApiKey: true
    )

    public static let zhipu = LlmProviderPreset(
        id: "zhipu",
        displayName: "智谱",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://open.bigmodel.cn/api/paas/v4",
        defaultModel: "glm-4-flash",
        suggestedModels: ["glm-4-flash", "glm-4-plus", "glm-4-air"],
        requiresApiKey: true
    )

    public static let siliconflow = LlmProviderPreset(
        id: "siliconflow",
        displayName: "硅基流动",
        kind: .openaiCompatible,
        defaultBaseUrl: "https://api.siliconflow.cn/v1",
        defaultModel: "Qwen/Qwen2.5-72B-Instruct",
        suggestedModels: ["Qwen/Qwen2.5-72B-Instruct", "deepseek-ai/DeepSeek-V3"],
        requiresApiKey: true
    )

    public static let ollama = LlmProviderPreset(
        id: "ollama",
        displayName: "Ollama 本地",
        kind: .openaiCompatible,
        defaultBaseUrl: "http://localhost:11434/v1",
        defaultModel: "llama3.2",
        suggestedModels: ["llama3.2", "qwen2.5:7b", "deepseek-r1:8b"],
        requiresApiKey: false
    )

    public static let llamacpp = LlmProviderPreset(
        id: "llamacpp",
        displayName: "llama.cpp 本地",
        kind: .openaiCompatible,
        defaultBaseUrl: "http://localhost:8080/v1",
        defaultModel: "qwen3.5-0.8b-instruct",
        suggestedModels: ["qwen3.5-0.8b-instruct", "qwen2.5-1.5b-instruct", "gemma-3-1b-it", "qwen2.5-3b-instruct"],
        requiresApiKey: false
    )

    public static let custom = LlmProviderPreset(
        id: "custom",
        displayName: "自定义 OpenAI 兼容",
        kind: .openaiCompatible,
        defaultBaseUrl: "",
        defaultModel: "",
        suggestedModels: [],
        requiresApiKey: true
    )

    public static let all: [LlmProviderPreset] = [
        gemini, openai, anthropic, deepseek, openrouter,
        qwen, moonshot, zhipu, siliconflow, ollama, llamacpp, custom,
    ]

    public static func findById(_ id: String) -> LlmProviderPreset? {
        all.first { $0.id == id }
    }

    public static func byIdOrCustom(_ id: String) -> LlmProviderPreset {
        findById(id) ?? custom
    }

    /// 判断服务商是否为纯本地推理引擎（无需上传云端、免隐私同意弹窗）。
    public static func isLocalProvider(_ id: String) -> Bool {
        id == ollama.id || id == llamacpp.id
    }

    /// 判断当前是否为 0.5B–3B 级别轻量本地模型，用于自动启用精简高信噪比 System Prompt。
    public static func isCompactLocalModel(providerId: String, model: String) -> Bool {
        guard isLocalProvider(providerId) else { return false }
        let m = model.lowercased()
        let tokens = ["0.5b", "0.6b", "0.8b", "1b", "1.5b", "1.7b", "2b", "3b", "mini", "tiny", "nano"]
        return providerId == llamacpp.id || tokens.contains { m.contains($0) }
    }
}

/// 单个模型服务商的接入凭证与端点配置。
public struct LlmProviderConfig: Codable, Hashable, Sendable {
    public var apiKey: String
    public var baseUrl: String
    public var model: String

    public init(apiKey: String = "", baseUrl: String = "", model: String = "") {
        self.apiKey = apiKey
        self.baseUrl = baseUrl
        self.model = model
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
    }
}

/// 多模型全局持久化配置。
public struct LlmSettings: Codable, Hashable, Sendable {
    public var activeProviderId: String
    public var providers: [String: LlmProviderConfig]

    public init(
        activeProviderId: String = "gemini",
        providers: [String: LlmProviderConfig] = [:]
    ) {
        self.activeProviderId = activeProviderId
        self.providers = providers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let active = try c.decodeIfPresent(String.self, forKey: .activeProviderId)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        activeProviderId = active.isEmpty ? "gemini" : active
        providers = try c.decodeIfPresent([String: LlmProviderConfig].self, forKey: .providers) ?? [:]
    }

    public var activeCredential: LlmProviderConfig? {
        let id = activeProviderId.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : providers[id]
    }

    public var hasActiveProviderConfigured: Bool {
        isProviderConfigured(activeProviderId)
    }

    public var hasAnyConfiguredProvider: Bool {
        providers.keys.contains { isProviderConfigured($0) }
    }

    public var configuredProviderIds: [String] {
        var result: [String] = []
        for preset in LlmProviderPresets.all where isProviderConfigured(preset.id) {
            result.append(preset.id)
        }
        for id in providers.keys.sorted() where !result.contains(id) && isProviderConfigured(id) {
            result.append(id)
        }
        return result
    }

    public func resolveCredential(_ providerId: String) -> LlmProviderConfig? {
        guard let cred = providers[providerId] else { return nil }
        let preset = LlmProviderPresets.findById(providerId)
        let trimmedBase = cred.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = cred.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return LlmProviderConfig(
            apiKey: cred.apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            baseUrl: trimmedBase.isEmpty ? (preset?.defaultBaseUrl ?? "") : trimmedBase,
            model: trimmedModel.isEmpty ? (preset?.defaultModel ?? "") : trimmedModel
        )
    }

    public func isProviderConfigured(_ providerId: String) -> Bool {
        guard let cred = providers[providerId] else { return false }
        let preset = LlmProviderPresets.findById(providerId)
        let requiresKey = preset?.requiresApiKey ?? true
        if !requiresKey {
            let resolved = resolveCredential(providerId)
            return !(resolved?.baseUrl.isEmpty ?? true) && !(resolved?.model.isEmpty ?? true)
        }
        if cred.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        guard let effective = resolveCredential(providerId) else { return false }
        return !effective.baseUrl.isEmpty && !effective.model.isEmpty
    }
}

/// 应用核心设置，与 Flutter `app_config` JSON 键名保持 100% 兼容。
public struct AppConfig: Codable, Hashable, Sendable {
    public var smbHost: String
    public var smbUsername: String
    public var smbPassword: String
    public var smbDomain: String
    public var smbShare: String
    public var selectedFolders: [String]
    public var tmdbApiKey: String
    public var tmdbApiBaseUrl: String
    public var tmdbImageBaseUrl: String
    public var geminiApiKey: String
    public var llm: LlmSettings
    public var aiExecutionMode: String
    public var aiWorkerPath: String
    public var aiModelDirectory: String
    public var aiModel: String
    public var aiTargetLanguage: String
    public var aiAllowRemoteText: Bool
    public var aiIndexDirectory: String
    public var aiRemoteProvider: String
    public var aiRemoteEndpoint: String
    public var aiMemoryEnabled: Bool
    public var autoScanOnStartup: Bool
    public var webdavUrl: String
    public var webdavUsername: String
    public var webdavPassword: String
    public var embyUrl: String
    public var embyUsername: String
    public var embyPassword: String
    public var openlistUrl: String
    public var openlistUsername: String
    public var openlistPassword: String
    public var resourceSources: [ResourceSource]
    /// 是否自动上报崩溃与卡顿诊断日志（Sentry）。
    public var crashReportingEnabled: Bool
    /// Sentry DSN 地址（留空时仅回退构建环境变量/Info.plist 默认值）。
    public var sentryDsn: String
    /// 本地 llama-server 可执行文件路径（留空自动探测）。
    public var llamaServerPath: String
    /// 本地 GGUF 小模型文件路径（供桌面端一键拉起 llama-server）。
    public var llamaModelPath: String
    /// 可选 LoRA 特异化微调适配器（.gguf）路径。
    public var llamaLoraPath: String
    /// 可选离线 SQLite 元数据库路径（offline_catalog.db，留空使用默认应用目录）。
    public var offlineCatalogPath: String
    /// 外观主题偏好：`"dark"`（默认暗夜影院）、`"light"`（暖纸浅色）或 `"system"`（跟随系统）。
    public var themeMode: String

    public init(
        smbHost: String = "",
        smbUsername: String = "guest",
        smbPassword: String = "",
        smbDomain: String = "",
        smbShare: String = "",
        selectedFolders: [String] = [],
        tmdbApiKey: String = "",
        tmdbApiBaseUrl: String = "",
        tmdbImageBaseUrl: String = "",
        geminiApiKey: String = "",
        llm: LlmSettings = LlmSettings(),
        aiExecutionMode: String = "local",
        aiWorkerPath: String = "",
        aiModelDirectory: String = "",
        aiModel: String = "tiny",
        aiTargetLanguage: String = "zh-CN",
        aiAllowRemoteText: Bool = false,
        aiIndexDirectory: String = "",
        aiRemoteProvider: String = "",
        aiRemoteEndpoint: String = "",
        aiMemoryEnabled: Bool = true,
        autoScanOnStartup: Bool = true,
        webdavUrl: String = "",
        webdavUsername: String = "",
        webdavPassword: String = "",
        embyUrl: String = "",
        embyUsername: String = "",
        embyPassword: String = "",
        openlistUrl: String = "",
        openlistUsername: String = "",
        openlistPassword: String = "",
        resourceSources: [ResourceSource] = [],
        crashReportingEnabled: Bool = true,
        sentryDsn: String = "",
        llamaServerPath: String = "",
        llamaModelPath: String = "",
        llamaLoraPath: String = "",
        offlineCatalogPath: String = "",
        themeMode: String = "dark"
    ) {
        self.smbHost = smbHost
        self.smbUsername = smbUsername
        self.smbPassword = smbPassword
        self.smbDomain = smbDomain
        self.smbShare = smbShare
        self.selectedFolders = selectedFolders
        self.tmdbApiKey = tmdbApiKey
        self.tmdbApiBaseUrl = tmdbApiBaseUrl
        self.tmdbImageBaseUrl = tmdbImageBaseUrl
        self.geminiApiKey = geminiApiKey
        self.llm = llm
        self.aiExecutionMode = aiExecutionMode
        self.aiWorkerPath = aiWorkerPath
        self.aiModelDirectory = aiModelDirectory
        self.aiModel = aiModel
        self.aiTargetLanguage = aiTargetLanguage
        self.aiAllowRemoteText = aiAllowRemoteText
        self.aiIndexDirectory = aiIndexDirectory
        self.aiRemoteProvider = aiRemoteProvider
        self.aiRemoteEndpoint = aiRemoteEndpoint
        self.aiMemoryEnabled = aiMemoryEnabled
        self.autoScanOnStartup = autoScanOnStartup
        self.webdavUrl = webdavUrl
        self.webdavUsername = webdavUsername
        self.webdavPassword = webdavPassword
        self.embyUrl = embyUrl
        self.embyUsername = embyUsername
        self.embyPassword = embyPassword
        self.openlistUrl = openlistUrl
        self.openlistUsername = openlistUsername
        self.openlistPassword = openlistPassword
        self.resourceSources = resourceSources
        self.crashReportingEnabled = crashReportingEnabled
        self.sentryDsn = sentryDsn
        self.llamaServerPath = llamaServerPath
        self.llamaModelPath = llamaModelPath
        self.llamaLoraPath = llamaLoraPath
        self.offlineCatalogPath = offlineCatalogPath
        self.themeMode = themeMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        smbHost = try c.decodeIfPresent(String.self, forKey: .smbHost) ?? ""
        smbUsername = try c.decodeIfPresent(String.self, forKey: .smbUsername) ?? "guest"
        smbPassword = try c.decodeIfPresent(String.self, forKey: .smbPassword) ?? ""
        smbDomain = try c.decodeIfPresent(String.self, forKey: .smbDomain) ?? ""
        smbShare = try c.decodeIfPresent(String.self, forKey: .smbShare) ?? ""
        selectedFolders = try c.decodeIfPresent([String].self, forKey: .selectedFolders) ?? []
        tmdbApiKey = try c.decodeIfPresent(String.self, forKey: .tmdbApiKey) ?? ""
        tmdbApiBaseUrl = try c.decodeIfPresent(String.self, forKey: .tmdbApiBaseUrl) ?? ""
        tmdbImageBaseUrl = try c.decodeIfPresent(String.self, forKey: .tmdbImageBaseUrl) ?? ""
        geminiApiKey = try c.decodeIfPresent(String.self, forKey: .geminiApiKey) ?? ""
        llm = try c.decodeIfPresent(LlmSettings.self, forKey: .llm) ?? LlmSettings()
        aiExecutionMode = try c.decodeIfPresent(String.self, forKey: .aiExecutionMode) ?? "local"
        aiWorkerPath = try c.decodeIfPresent(String.self, forKey: .aiWorkerPath) ?? ""
        aiModelDirectory = try c.decodeIfPresent(String.self, forKey: .aiModelDirectory) ?? ""
        aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel) ?? "tiny"
        aiTargetLanguage = try c.decodeIfPresent(String.self, forKey: .aiTargetLanguage) ?? "zh-CN"
        aiAllowRemoteText = try c.decodeIfPresent(Bool.self, forKey: .aiAllowRemoteText) ?? false
        aiIndexDirectory = try c.decodeIfPresent(String.self, forKey: .aiIndexDirectory) ?? ""
        aiRemoteProvider = try c.decodeIfPresent(String.self, forKey: .aiRemoteProvider) ?? ""
        aiRemoteEndpoint = try c.decodeIfPresent(String.self, forKey: .aiRemoteEndpoint) ?? ""
        aiMemoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .aiMemoryEnabled) ?? true
        autoScanOnStartup = try c.decodeIfPresent(Bool.self, forKey: .autoScanOnStartup) ?? true
        webdavUrl = try c.decodeIfPresent(String.self, forKey: .webdavUrl) ?? ""
        webdavUsername = try c.decodeIfPresent(String.self, forKey: .webdavUsername) ?? ""
        webdavPassword = try c.decodeIfPresent(String.self, forKey: .webdavPassword) ?? ""
        embyUrl = try c.decodeIfPresent(String.self, forKey: .embyUrl) ?? ""
        embyUsername = try c.decodeIfPresent(String.self, forKey: .embyUsername) ?? ""
        embyPassword = try c.decodeIfPresent(String.self, forKey: .embyPassword) ?? ""
        openlistUrl = try c.decodeIfPresent(String.self, forKey: .openlistUrl) ?? ""
        openlistUsername = try c.decodeIfPresent(String.self, forKey: .openlistUsername) ?? ""
        openlistPassword = try c.decodeIfPresent(String.self, forKey: .openlistPassword) ?? ""
        resourceSources = try c.decodeIfPresent([ResourceSource].self, forKey: .resourceSources) ?? []
        crashReportingEnabled = try c.decodeIfPresent(Bool.self, forKey: .crashReportingEnabled) ?? true
        sentryDsn = try c.decodeIfPresent(String.self, forKey: .sentryDsn) ?? ""
        llamaServerPath = try c.decodeIfPresent(String.self, forKey: .llamaServerPath) ?? ""
        llamaModelPath = try c.decodeIfPresent(String.self, forKey: .llamaModelPath) ?? ""
        llamaLoraPath = try c.decodeIfPresent(String.self, forKey: .llamaLoraPath) ?? ""
        offlineCatalogPath = try c.decodeIfPresent(String.self, forKey: .offlineCatalogPath) ?? ""
        let rawTheme = try c.decodeIfPresent(String.self, forKey: .themeMode)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        themeMode = rawTheme.isEmpty ? "dark" : rawTheme
    }

    /// 自动兼容从旧版单个 `geminiApiKey` 迁移到 `LlmSettings`。
    public var effectiveLlmSettings: LlmSettings {
        if !llm.providers.isEmpty || llm.hasAnyConfiguredProvider {
            return llm
        }
        let legacyKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if legacyKey.isEmpty { return llm }
        return LlmSettings(
            activeProviderId: LlmProviderPresets.gemini.id,
            providers: [
                LlmProviderPresets.gemini.id: LlmProviderConfig(
                    apiKey: legacyKey,
                    baseUrl: LlmProviderPresets.gemini.defaultBaseUrl,
                    model: LlmProviderPresets.gemini.defaultModel
                ),
            ]
        )
    }
}
