import Foundation

/// 统一支持 OpenAI 官方及全部兼容协议（DeepSeek、OpenRouter、Qwen、Moonshot、智谱、硅基流动、Ollama、自定义端点）。
public final class OpenAICompatibleLlmClient: LlmClient, Sendable {
    public let providerId: String
    public let apiKey: String
    public let baseUrl: String
    public let modelName: String
    private let transport: HTTPTransport

    public init(
        providerId: String = "openai",
        apiKey: String,
        baseUrl: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) {
        self.providerId = providerId
        self.apiKey = apiKey
        self.baseUrl = baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        self.modelName = model
        self.transport = transport
    }

    public func buildURLRequest(for request: LlmRequest, stream: Bool) throws -> URLRequest {
        guard let url = URL(string: "\(baseUrl)/chat/completions") else {
            throw LlmClientError.invalidEndpoint(baseUrl)
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        let msgs: [[String: Any]] = request.messages.map { msg in
            var dict: [String: Any] = [
                "role": msg.role.rawValue,
                "content": msg.text,
            ]
            if let toolCallId = msg.toolCallId {
                dict["tool_call_id"] = toolCallId
            }
            if !msg.toolCalls.isEmpty {
                dict["tool_calls"] = msg.toolCalls.map { tc in
                    [
                        "id": tc.id,
                        "type": "function",
                        "function": [
                            "name": tc.name,
                            "arguments": tc.argumentsJson,
                        ],
                    ]
                }
            }
            return dict
        }

        var body: [String: Any] = [
            "model": modelName,
            "messages": msgs,
            "temperature": request.temperature,
            "max_tokens": request.maxOutputTokens,
            "stream": stream,
        ]
        if request.jsonMode {
            body["response_format"] = ["type": "json_object"]
        }
        if !request.tools.isEmpty {
            body["tools"] = request.tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersJsonSchema.mapValues(\.rawFoundationValue),
                    ] as [String: Any],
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
            let cleanMsg = LlmSecretRedactor.sanitize(response.utf8Text, knownSecrets: [apiKey])
            throw LlmClientError.apiError(statusCode: response.statusCode, message: cleanMsg)
        }
        return try parseNonStreamingResponse(response.body)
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

    private func parseNonStreamingResponse(_ data: Data) throws -> LlmResponse {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else {
            throw LlmClientError.invalidResponse("缺少 choices 字段")
        }
        let msg = first["message"] as? [String: Any] ?? [:]
        let text = (msg["content"] as? String) ?? ""
        let finishReason = first["finish_reason"] as? String

        let rawCalls = msg["tool_calls"] as? [[String: Any]] ?? []
        let toolCalls: [LlmToolCall] = rawCalls.compactMap { row in
            guard let fn = row["function"] as? [String: Any],
                  let name = fn["name"] as? String else { return nil }
            let id = (row["id"] as? String) ?? UUID().uuidString
            let args = (fn["arguments"] as? String) ?? "{}"
            return LlmToolCall(id: id, name: name, argumentsJson: args)
        }
        return LlmResponse(
            text: text,
            toolCalls: toolCalls,
            model: (obj["model"] as? String) ?? modelName,
            finishReason: finishReason
        )
    }

    public static func parseSseLine(_ line: String) -> LlmStreamDelta? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return LlmStreamDelta(textDelta: "", finished: true)
        }
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first else {
            return nil
        }
        let delta = first["delta"] as? [String: Any]
        let content = (delta?["content"] as? String) ?? ""
        let finishReason = first["finish_reason"] as? String
        if content.isEmpty && finishReason == nil {
            return nil
        }
        return LlmStreamDelta(textDelta: content, finished: finishReason != nil)
    }
}
