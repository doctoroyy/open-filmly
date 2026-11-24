import Foundation

/// Anthropic Claude Messages API 客户端（支持流式与 Tool Use）。
public final class AnthropicLlmClient: LlmClient, Sendable {
    public static let apiVersion = "2023-06-01"

    public let providerId: String
    public let apiKey: String
    public let baseUrl: String
    public let modelName: String
    private let transport: HTTPTransport

    public init(
        providerId: String = "anthropic",
        apiKey: String,
        baseUrl: String = "https://api.anthropic.com",
        model: String = "claude-3-5-sonnet-latest",
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) {
        self.providerId = providerId
        self.apiKey = apiKey
        self.baseUrl = baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        self.modelName = model
        self.transport = transport
    }

    public func buildURLRequest(for request: LlmRequest, stream: Bool) throws -> URLRequest {
        let endpoint = baseUrl.hasSuffix("/v1") ? "\(baseUrl)/messages" : "\(baseUrl)/v1/messages"
        guard let url = URL(string: endpoint) else {
            throw LlmClientError.invalidEndpoint(baseUrl)
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")

        let systemText = request.messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        let messages: [[String: Any]] = request.messages
            .filter { $0.role != .system }
            .map { msg in
                [
                    "role": msg.role == .assistant ? "assistant" : "user",
                    "content": msg.text,
                ]
            }

        var body: [String: Any] = [
            "model": modelName,
            "max_tokens": request.maxOutputTokens,
            "temperature": request.temperature,
            "messages": messages,
            "stream": stream,
        ]
        if !systemText.isEmpty {
            body["system"] = systemText
        }
        if !request.tools.isEmpty {
            body["tools"] = request.tools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "input_schema": tool.parametersJsonSchema.mapValues(\.rawFoundationValue),
                ] as [String: Any]
            }
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    public func complete(_ request: LlmRequest) async throws -> LlmResponse {
        let urlRequest = try buildURLRequest(for: request, stream: false)
        let response = try await transport.send(urlRequest)
        guard (200...299).contains(response.statusCode) else {
            let clean = LlmSecretRedactor.sanitize(response.utf8Text, knownSecrets: [apiKey])
            throw LlmClientError.apiError(statusCode: response.statusCode, message: clean)
        }
        return try parseAnthropicResponse(response.body)
    }

    public func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error> {
        let urlRequest = try buildURLRequest(for: request, stream: true)
        let (status, _, chunks) = try await transport.stream(urlRequest)
        guard (200...299).contains(status) else {
            var errorBody = Data()
            for try await chunk in chunks { errorBody.append(chunk) }
            let clean = LlmSecretRedactor.sanitize(String(data: errorBody, encoding: .utf8) ?? "", knownSecrets: [apiKey])
            throw LlmClientError.apiError(statusCode: status, message: clean)
        }

        return LlmSseStreamReader.read(chunks: chunks) { line in
            Self.parseSseLine(line)
        }
    }

    private func parseAnthropicResponse(_ data: Data) throws -> LlmResponse {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? [[String: Any]] else {
            throw LlmClientError.invalidResponse("Anthropic 响应缺少 content 字段")
        }
        var textParts: [String] = []
        var toolCalls: [LlmToolCall] = []

        for block in content {
            let blockType = block["type"] as? String
            if blockType == "text", let text = block["text"] as? String {
                textParts.append(text)
            } else if blockType == "tool_use", let name = block["name"] as? String {
                let id = (block["id"] as? String) ?? UUID().uuidString
                let inputObj = block["input"] as? [String: Any] ?? [:]
                let argsData = (try? JSONSerialization.data(withJSONObject: inputObj)) ?? Data("{}".utf8)
                let argsJson = String(data: argsData, encoding: .utf8) ?? "{}"
                toolCalls.append(LlmToolCall(id: id, name: name, argumentsJson: argsJson))
            }
        }
        return LlmResponse(
            text: textParts.joined(),
            toolCalls: toolCalls,
            model: (obj["model"] as? String) ?? modelName,
            finishReason: obj["stop_reason"] as? String
        )
    }

    public static func parseSseLine(_ line: String) -> LlmStreamDelta? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return nil
        }
        if type == "content_block_delta",
           let delta = obj["delta"] as? [String: Any],
           let text = delta["text"] as? String {
            return LlmStreamDelta(textDelta: text, finished: false)
        }
        if type == "message_stop" {
            return LlmStreamDelta(textDelta: "", finished: true)
        }
        return nil
    }
}
