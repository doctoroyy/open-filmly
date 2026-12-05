import Foundation

// MARK: - 统一模型错误分类与中文错误映射（移植自 Flutter `llm_types.dart` / `llm_client.dart`）

/// 统一模型错误分类，用于驱动 UI 展示精准的操作引导。
public enum LlmErrorKind: String, Sendable {
    case auth
    case rateLimit
    case network
    case timeout
    case badRequest
    case server
    case notConfigured
    case notEntitled
    case unknown
}

/// 统一模型调用异常，错误信息使用简体中文且严禁包含任何 API Key。
public struct LlmException: Error, LocalizedError, Equatable, Sendable {
    /// 错误分类。
    public let kind: LlmErrorKind
    /// 面向用户的简体中文错误说明（已脱敏）。
    public let message: String
    /// 关联的 HTTP 状态码（若有）。
    public let statusCode: Int?

    public init(kind: LlmErrorKind, message: String, statusCode: Int? = nil) {
        self.kind = kind
        self.message = message
        self.statusCode = statusCode
    }

    public var errorDescription: String? { message }
}

/// 供设置页与各调用方复用的错误脱敏与映射工具（对应 Flutter `LlmHttpSupport` 的错误处理部分）。
public enum LlmHttpSupport {
    /// 对错误文本进行严格脱敏，确保绝不在异常信息或日志中泄露 API Key。
    public static func sanitizeErrorText(_ raw: String, apiKey: String? = nil) -> String {
        var sanitized = raw
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedKey.isEmpty {
            sanitized = sanitized.replacingOccurrences(of: trimmedKey, with: "***")
        }
        // 兜底清除常见服务商 Key 前缀、Bearer 令牌与 URL 查询串中的 key
        let rules: [(pattern: String, template: String, caseInsensitive: Bool)] = [
            (#"Bearer\s+[^\s"']+"#, "Bearer ***", false),
            (#"AIza[0-9A-Za-z_\-]{10,}"#, "***", false),
            (#"sk-[0-9A-Za-z_\-]{10,}"#, "***", false),
            (#"(?:api[_-]?key|x-api-key|x-goog-api-key)\s*[:=]\s*[^\s,;]+"#, "api_key=***", true),
            (#"([?&]key=)[^\s&"']+"#, "$1***", false),
        ]
        for rule in rules {
            guard let regex = try? NSRegularExpression(
                pattern: rule.pattern,
                options: rule.caseInsensitive ? [.caseInsensitive] : []
            ) else { continue }
            sanitized = regex.stringByReplacingMatches(
                in: sanitized,
                range: NSRange(sanitized.startIndex..., in: sanitized),
                withTemplate: rule.template
            )
        }
        return sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从上游错误响应体中提取可读摘要，已做脱敏与长度截断。
    public static func extractUpstreamDetail(_ body: String, apiKey: String? = nil) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) else {
            return ""
        }
        // 部分网关（如 Gemini 批量接口）会把错误对象包在数组里
        let root: [String: Any]?
        if let dict = decoded as? [String: Any] {
            root = dict
        } else if let list = decoded as? [Any], let first = list.first as? [String: Any] {
            root = first
        } else {
            root = nil
        }
        guard let root else { return "" }

        var rawMessage: String?
        if let error = root["error"] as? [String: Any] {
            rawMessage = stringify(error["message"])
        } else if let error = root["error"] as? String {
            rawMessage = error
        }
        if rawMessage == nil {
            rawMessage = stringify(root["message"]) ?? stringify(root["detail"])
        }
        guard let message = rawMessage,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        let clean = sanitizeErrorText(message, apiKey: apiKey)
        return clean.count > 160 ? "\(clean.prefix(160))…" : clean
    }

    /// 将 HTTP 状态码统一映射为 `LlmException`。
    public static func mapStatusError(statusCode: Int, body: String, apiKey: String? = nil) -> LlmException {
        let detail = extractUpstreamDetail(body, apiKey: apiKey)
        let detailSuffix = detail.isEmpty ? "" : "（\(detail)）"

        if statusCode == 401 || statusCode == 403 {
            return LlmException(
                kind: .auth,
                message: "API Key 无效或无访问权限（HTTP \(statusCode)），请检查 AI 设置。",
                statusCode: statusCode
            )
        }
        if statusCode == 429 {
            return LlmException(
                kind: .rateLimit,
                message: "请求过于频繁或配额已耗尽（HTTP 429），请稍后重试或切换模型。",
                statusCode: statusCode
            )
        }
        if statusCode == 400 || statusCode == 422 {
            if looksLikeAuthError(body) {
                return LlmException(
                    kind: .auth,
                    message: "API Key 无效或无访问权限（HTTP \(statusCode)），请检查 AI 设置。",
                    statusCode: statusCode
                )
            }
            return LlmException(
                kind: .badRequest,
                message: "模型请求参数有误（HTTP \(statusCode)）\(detailSuffix)",
                statusCode: statusCode
            )
        }
        if (500...599).contains(statusCode) {
            return LlmException(
                kind: .server,
                message: "模型服务端暂时异常（HTTP \(statusCode)），请稍后重试。",
                statusCode: statusCode
            )
        }
        return LlmException(
            kind: .unknown,
            message: "模型请求失败（HTTP \(statusCode)）\(detailSuffix)",
            statusCode: statusCode
        )
    }

    /// 将传输层、客户端或解析层异常统一映射为 `LlmException`。
    public static func mapTransportError(_ error: Error, apiKey: String? = nil) -> LlmException {
        if let known = error as? LlmException { return known }

        if let clientError = error as? LlmClientError {
            switch clientError {
            case .apiError(let statusCode, let message):
                return mapStatusError(statusCode: statusCode, body: message, apiKey: apiKey)
            case .missingCredential:
                return LlmException(kind: .notConfigured, message: "尚未配置 API Key，请先在 AI 设置中填写。")
            case .invalidEndpoint:
                return LlmException(kind: .notConfigured, message: "模型名称或服务地址未配置完整，请先检查 AI 设置。")
            case .invalidResponse:
                return LlmException(kind: .unknown, message: "模型返回格式异常，无法解析响应内容。")
            }
        }

        if let httpError = error as? HTTPClientError {
            switch httpError {
            case .httpStatus(let code, let body):
                return mapStatusError(statusCode: code, body: body, apiKey: apiKey)
            case .nonHttpResponse, .transport, .invalidURL:
                return LlmException(kind: .network, message: "无法连接到模型服务，请检查网络、本地服务或代理设置。")
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            if nsError.code == NSURLErrorTimedOut {
                return LlmException(kind: .timeout, message: "连接模型服务超时，请检查网络或代理设置后重试。")
            }
            return LlmException(kind: .network, message: "无法连接到模型服务，请检查网络、本地服务或代理设置。")
        }
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSPropertyListReadCorruptError || nsError.code == 3840 {
            return LlmException(kind: .unknown, message: "模型返回格式异常，无法解析响应内容。")
        }
        if error is DecodingError {
            return LlmException(kind: .unknown, message: "模型返回格式异常，无法解析响应内容。")
        }

        let detail = sanitizeErrorText(error.localizedDescription, apiKey: apiKey)
        return LlmException(
            kind: .unknown,
            message: detail.isEmpty ? "模型调用发生未知错误，请稍后重试。" : "模型调用异常：\(detail)"
        )
    }

    /// 检查 2xx 响应体内是否携带上游错误对象（部分兼容网关会以 HTTP 200 返回 `{"error": ...}`）。
    /// 对应 Flutter 各适配器的 `_throwIfErrorPayload` / `_throwIfUpstreamError`。
    public static func upstreamErrorPayload(in body: Data, apiKey: String? = nil) -> LlmException? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rawError = root["error"], !(rawError is NSNull) else {
            return nil
        }
        guard let error = rawError as? [String: Any] else {
            let text = sanitizeErrorText(stringify(rawError) ?? "模型服务返回异常", apiKey: apiKey)
            return LlmException(kind: .unknown, message: text.isEmpty ? "模型服务返回异常" : text)
        }

        let code = (error["status"] as? NSNumber)?.intValue ?? (error["code"] as? NSNumber)?.intValue
        if let code, code >= 400 {
            return mapStatusError(
                statusCode: code,
                body: String(data: body, encoding: .utf8) ?? "",
                apiKey: apiKey
            )
        }

        let kind: LlmErrorKind
        switch stringify(error["type"]) ?? "" {
        case "authentication_error", "invalid_api_key", "permission_error":
            kind = .auth
        case "rate_limit_error", "insufficient_quota":
            kind = .rateLimit
        case "invalid_request_error", "not_found_error":
            kind = .badRequest
        case "overloaded_error", "api_error":
            kind = .server
        default:
            kind = .unknown
        }
        let rawMessage = stringify(error["message"]) ?? "模型服务返回异常"
        let message = sanitizeErrorText(rawMessage, apiKey: apiKey)
        return LlmException(kind: kind, message: message.isEmpty ? "模型服务返回异常" : message)
    }

    private static func looksLikeAuthError(_ body: String) -> Bool {
        let lower = body.lowercased()
        return lower.contains("api_key_invalid")
            || lower.contains("api key not valid")
            || lower.contains("api key expired")
            || lower.contains("invalid api key")
            || lower.contains("incorrect api key")
    }

    private static func stringify(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case nil: return nil
        default: return nil
        }
    }
}

// MARK: - 由单组凭证直接构建客户端 / 连接测试

public extension LlmClientFactory {
    /// 直接从单组（可能尚未落盘的）凭证构建客户端；若必填字段缺失则返回 `nil`。
    /// 对应 Flutter `LlmClientFactory.createFromCredential`。
    static func createFromCredential(
        providerId: String,
        credential: LlmProviderConfig,
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) -> LlmClient? {
        let id = providerId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }

        let preset = LlmProviderPresets.byIdOrCustom(id)
        let apiKey = credential.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBaseUrl = credential.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseUrl = rawBaseUrl.isEmpty ? preset.defaultBaseUrl : rawBaseUrl
        let rawModel = credential.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = rawModel.isEmpty ? preset.defaultModel : rawModel

        if preset.requiresApiKey && apiKey.isEmpty { return nil }
        if baseUrl.isEmpty || model.isEmpty { return nil }

        if preset.id == LlmProviderPresets.llamacpp.id,
           rawBaseUrl.isEmpty || baseUrl == preset.defaultBaseUrl || baseUrl.hasPrefix("embedded://") {
            return EmbeddedLlamaLlmClient(providerId: id, modelName: model)
        }

        switch preset.kind {
        case .gemini:
            return GeminiLlmClient(providerId: id, apiKey: apiKey, baseUrl: baseUrl, model: model, transport: transport)
        case .openaiCompatible:
            return OpenAICompatibleLlmClient(providerId: id, apiKey: apiKey, baseUrl: baseUrl, model: model, transport: transport)
        case .anthropic:
            return AnthropicLlmClient(providerId: id, apiKey: apiKey, baseUrl: baseUrl, model: model, transport: transport)
        }
    }
}

/// AI 设置页「测试连接」的真实探测实现：发送一次轻量补全请求验证凭证与连通性。
public enum LlmConnectionTester {
    /// 探测成功返回往返耗时（毫秒）；失败抛出已脱敏、可直接展示的 `LlmException`。
    public static func test(
        providerId: String,
        credential: LlmProviderConfig,
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) async throws -> Int {
        guard let client = LlmClientFactory.createFromCredential(
            providerId: providerId,
            credential: credential,
            transport: transport
        ) else {
            throw LlmException(kind: .notConfigured, message: "无法构建模型客户端，请检查参数配置")
        }

        let apiKey = credential.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            _ = try await client.testConnection()
        } catch {
            throw LlmHttpSupport.mapTransportError(error, apiKey: apiKey)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds &- started
        return Int(elapsed / 1_000_000)
    }
}
