import Foundation

// MARK: - 通用多模型类型定义

public enum LlmRole: String, Codable, Sendable {
    case system
    case user
    case assistant
    case tool
}

/// 声明给大模型的函数工具结构。
public struct LlmToolDeclaration: Codable, Hashable, Sendable {
    public let name: String
    public let description: String
    public let parametersJsonSchema: [String: AnyCodableValue]

    public init(
        name: String,
        description: String,
        parametersJsonSchema: [String: AnyCodableValue]
    ) {
        self.name = name
        self.description = description
        self.parametersJsonSchema = parametersJsonSchema
    }
}

/// 模型触发的工具调用请求。
public struct LlmToolCall: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJson: String
    /// Gemini 思考模型随 functionCall 返回的签名；回传历史时必须原样带回，其余服务商恒为 nil。
    public let thoughtSignature: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        argumentsJson: String,
        thoughtSignature: String? = nil
    ) {
        self.id = id
        self.name = name
        self.argumentsJson = argumentsJson
        self.thoughtSignature = thoughtSignature
    }

    public func decodedArguments() -> [String: Any] {
        guard let data = argumentsJson.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }
}

/// 轻量强类型 JSON 值容器，满足 Swift 6 Sendable。
public enum AnyCodableValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([AnyCodableValue])
    case object([String: AnyCodableValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([AnyCodableValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: AnyCodableValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "不支持的 JSON 值")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    public var rawFoundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .array(let a): return a.map(\.rawFoundationValue)
        case .object(let o): return o.mapValues(\.rawFoundationValue)
        }
    }
}

public struct LlmMessage: Codable, Hashable, Sendable {
    public let role: LlmRole
    public let text: String
    public let toolCallId: String?
    public let toolCalls: [LlmToolCall]
    /// 当 `role == .tool` 时对应的工具名称（Gemini functionResponse 需要）。
    public let toolName: String?

    public init(
        role: LlmRole,
        text: String,
        toolCallId: String? = nil,
        toolCalls: [LlmToolCall] = [],
        toolName: String? = nil
    ) {
        self.role = role
        self.text = text
        self.toolCallId = toolCallId
        self.toolCalls = toolCalls
        self.toolName = toolName
    }
}

public struct LlmRequest: Sendable {
    public let messages: [LlmMessage]
    public let temperature: Double
    public let maxOutputTokens: Int
    public let jsonMode: Bool
    public let tools: [LlmToolDeclaration]

    public init(
        messages: [LlmMessage],
        temperature: Double = 0.2,
        maxOutputTokens: Int = 2048,
        jsonMode: Bool = false,
        tools: [LlmToolDeclaration] = []
    ) {
        self.messages = messages
        self.temperature = temperature
        self.maxOutputTokens = maxOutputTokens
        self.jsonMode = jsonMode
        self.tools = tools
    }
}

public struct LlmResponse: Equatable, Sendable {
    public let text: String
    public let toolCalls: [LlmToolCall]
    public let model: String
    public let finishReason: String?

    public init(text: String, toolCalls: [LlmToolCall] = [], model: String = "", finishReason: String? = nil) {
        self.text = text
        self.toolCalls = toolCalls
        self.model = model
        self.finishReason = finishReason
    }
}

public struct LlmStreamDelta: Equatable, Sendable {
    public let textDelta: String
    public let finished: Bool

    public init(textDelta: String, finished: Bool = false) {
        self.textDelta = textDelta
        self.finished = finished
    }
}

public enum LlmClientError: Error, LocalizedError, Sendable {
    case missingCredential(String)
    case invalidEndpoint(String)
    case apiError(statusCode: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredential(let provider):
            return "模型服务商「\(provider)」尚未配置 API Key"
        case .invalidEndpoint(let url):
            return "无效的模型接口地址：\(url)"
        case .apiError(let statusCode, let message):
            return "模型接口错误（HTTP \(statusCode)）：\(message)"
        case .invalidResponse(let detail):
            return "模型响应解析失败：\(detail)"
        }
    }
}

// MARK: - 统一大模型客户端协议与工厂

public protocol LlmClient: Sendable {
    var providerId: String { get }
    var modelName: String { get }

    func complete(_ request: LlmRequest) async throws -> LlmResponse
    func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error>
    /// 流式请求：实时产出文本增量、工具调用与完成事件（Agent ReAct 循环使用）。
    func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error>
    func testConnection() async throws -> LlmResponse
}

public extension LlmClient {
    /// 默认实现：退化为一次非流式补全，再按统一事件协议回放。
    func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let resp = try await complete(request)
        return AsyncThrowingStream { continuation in
            if !resp.text.isEmpty {
                continuation.yield(.textDelta(resp.text))
            }
            for call in resp.toolCalls {
                continuation.yield(.toolCall(call))
            }
            continuation.yield(.done(resp))
            continuation.finish()
        }
    }

    func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error> {
        let resp = try await complete(request)
        return AsyncThrowingStream { continuation in
            if !resp.text.isEmpty {
                continuation.yield(LlmStreamDelta(textDelta: resp.text, finished: false))
            }
            continuation.yield(LlmStreamDelta(textDelta: "", finished: true))
            continuation.finish()
        }
    }

    func testConnection() async throws -> LlmResponse {
        try await complete(
            LlmRequest(
                messages: [LlmMessage(role: .user, text: "OK")],
                maxOutputTokens: 16
            )
        )
    }
}

/// 从 SSE 字节分片流中按行解析并产出增量文本，消除多客户端重复缓冲代码。
public enum LlmSseStreamReader {
    public static func read(
        chunks: AsyncThrowingStream<Data, Error>,
        parseLine: @escaping @Sendable (String) -> LlmStreamDelta?
    ) -> AsyncThrowingStream<LlmStreamDelta, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var pending = ""
                do {
                    for try await chunk in chunks {
                        guard let piece = String(data: chunk, encoding: .utf8) else { continue }
                        pending += piece
                        while let newline = pending.firstIndex(of: "\n") {
                            let line = String(pending[..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)
                            pending = String(pending[pending.index(after: newline)...])
                            if let delta = parseLine(line) {
                                continuation.yield(delta)
                                if delta.finished {
                                    continuation.finish()
                                    return
                                }
                            }
                        }
                    }
                    let tail = pending.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tail.isEmpty, let delta = parseLine(tail) {
                        continuation.yield(delta)
                    }
                    continuation.yield(LlmStreamDelta(textDelta: "", finished: true))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// 从错误文本和日志中自动抹除 API Key 等敏感信息，防止密钥泄露。
public enum LlmSecretRedactor {
    public static func sanitize(_ text: String, knownSecrets: [String] = []) -> String {
        var cleaned = text
        for secret in knownSecrets where secret.count >= 6 {
            cleaned = cleaned.replacingOccurrences(of: secret, with: "[REDACTED]")
        }
        let patterns = [
            #"sk-[A-Za-z0-9_\-]{10,}"#,
            #"AIza[A-Za-z0-9_\-]{10,}"#,
            #"key=[A-Za-z0-9_\-]{8,}"#,
            #"Bearer\s+[A-Za-z0-9._\-]{10,}"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                cleaned = regex.stringByReplacingMatches(
                    in: cleaned,
                    range: NSRange(cleaned.startIndex..., in: cleaned),
                    withTemplate: "[REDACTED]"
                )
            }
        }
        return cleaned
    }
}

/// 根据 `LlmSettings` 及 11 种预设服务商路由构建对应的具体原生客户端。
public enum LlmClientFactory {
    public static func buildActiveClient(
        settings: LlmSettings,
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) throws -> LlmClient {
        try buildClient(providerId: settings.activeProviderId, settings: settings, transport: transport)
    }

    public static func buildClient(
        providerId: String,
        settings: LlmSettings,
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) throws -> LlmClient {
        let preset = LlmProviderPresets.byIdOrCustom(providerId)
        let config = settings.providers[preset.id] ?? LlmProviderConfig()
        let apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseUrlRaw = config.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseUrl = baseUrlRaw.isEmpty ? preset.defaultBaseUrl : baseUrlRaw
        let modelRaw = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = modelRaw.isEmpty ? preset.defaultModel : modelRaw

        if preset.requiresApiKey && apiKey.isEmpty {
            throw LlmClientError.missingCredential(preset.displayName)
        }
        if baseUrl.isEmpty {
            throw LlmClientError.invalidEndpoint(preset.displayName)
        }

        if preset.id == LlmProviderPresets.llamacpp.id,
           baseUrlRaw.isEmpty || baseUrl == preset.defaultBaseUrl || baseUrl.hasPrefix("embedded://") {
            return EmbeddedLlamaLlmClient(providerId: preset.id, modelName: model)
        }

        switch preset.kind {
        case .gemini:
            return GeminiLlmClient(
                providerId: preset.id,
                apiKey: apiKey,
                baseUrl: baseUrl,
                model: model,
                transport: transport
            )
        case .anthropic:
            return AnthropicLlmClient(
                providerId: preset.id,
                apiKey: apiKey,
                baseUrl: baseUrl,
                model: model,
                transport: transport
            )
        case .openaiCompatible:
            return OpenAICompatibleLlmClient(
                providerId: preset.id,
                apiKey: apiKey,
                baseUrl: baseUrl,
                model: model,
                transport: transport
            )
        }
    }
}
