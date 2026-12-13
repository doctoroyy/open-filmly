import Foundation

/// Google Gemini 原生 REST & SSE 客户端。
public final class GeminiLlmClient: LlmClient, Sendable {
    public let providerId: String
    public let apiKey: String
    public let baseUrl: String
    public let modelName: String
    let transport: HTTPTransport

    public init(
        providerId: String = "gemini",
        apiKey: String,
        baseUrl: String = "https://generativelanguage.googleapis.com/v1beta",
        model: String = "gemini-2.0-flash",
        transport: HTTPTransport = URLSessionHTTPTransport.shared
    ) {
        self.providerId = providerId
        self.apiKey = apiKey
        self.baseUrl = baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        self.modelName = model
        self.transport = transport
    }

    public func buildURLRequest(for request: LlmRequest, stream: Bool) throws -> URLRequest {
        let action = stream ? "streamGenerateContent?alt=sse&key=\(apiKey)" : "generateContent?key=\(apiKey)"
        let cleanModel = modelName.hasPrefix("models/") ? String(modelName.dropFirst("models/".count)) : modelName
        guard let url = URL(string: "\(baseUrl)/models/\(cleanModel):\(action)") else {
            throw LlmClientError.invalidEndpoint(baseUrl)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 60
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let systemTexts = request.messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        let contents = Self.encodeContents(request.messages)

        var generationConfig: [String: Any] = [
            "temperature": request.temperature,
            "maxOutputTokens": request.maxOutputTokens,
        ]
        if request.jsonMode {
            generationConfig["responseMimeType"] = "application/json"
        }

        var body: [String: Any] = [
            "contents": contents.isEmpty ? [["role": "user", "parts": [["text": ""]]]] : contents,
            "generationConfig": generationConfig,
        ]
        if !systemTexts.isEmpty {
            body["systemInstruction"] = ["parts": [["text": systemTexts]]]
        }
        if !request.tools.isEmpty {
            body["tools"] = [[
                "functionDeclarations": request.tools.map { tool in
                    [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": tool.parametersJsonSchema.mapValues(\.rawFoundationValue),
                    ] as [String: Any]
                },
            ]]
        }

        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    /// 将统一消息序列化为 Gemini `contents`：助手工具调用 → `functionCall` part（携带思考签名），
    /// 工具结果 → user 角色下的 `functionResponse` part（连续结果自动合并为一条）。
    static func encodeContents(_ source: [LlmMessage]) -> [[String: Any]] {
        var output: [[String: Any]] = []
        var pendingResponses: [[String: Any]] = []

        func flushResponses() {
            guard !pendingResponses.isEmpty else { return }
            output.append(["role": "user", "parts": pendingResponses])
            pendingResponses.removeAll()
        }

        for msg in source where msg.role != .system {
            if msg.role == .tool {
                var payload = LlmToolJson.object(from: msg.text)
                if payload.isEmpty {
                    payload = ["result": msg.text]
                }
                pendingResponses.append([
                    "functionResponse": [
                        "name": msg.toolName ?? "",
                        "response": payload,
                    ] as [String: Any],
                ])
                continue
            }
            flushResponses()
            if msg.role == .assistant, !msg.toolCalls.isEmpty {
                var parts: [[String: Any]] = []
                if !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(["text": msg.text])
                }
                for call in msg.toolCalls {
                    var part: [String: Any] = [
                        "functionCall": [
                            "name": call.name,
                            "args": LlmToolJson.object(from: call.argumentsJson),
                        ] as [String: Any],
                    ]
                    if let signature = call.thoughtSignature, !signature.isEmpty {
                        part["thoughtSignature"] = signature
                    }
                    parts.append(part)
                }
                output.append(["role": "model", "parts": parts])
            } else {
                output.append([
                    "role": msg.role == .assistant ? "model" : "user",
                    "parts": [["text": msg.text]],
                ])
            }
        }
        flushResponses()
        return output
    }

    public func complete(_ request: LlmRequest) async throws -> LlmResponse {
        let urlRequest = try buildURLRequest(for: request, stream: false)
        let response = try await transport.send(urlRequest)
        guard (200...299).contains(response.statusCode) else {
            let clean = LlmSecretRedactor.sanitize(response.utf8Text, knownSecrets: [apiKey])
            throw LlmClientError.apiError(statusCode: response.statusCode, message: clean)
        }
        if let upstream = LlmHttpSupport.upstreamErrorPayload(in: response.body, apiKey: apiKey) {
            throw upstream
        }
        return try parseGeminiResponse(response.body)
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

        return LlmSseStreamReader.read(chunks: chunks) { [weak self] line in
            guard let self, line.hasPrefix("data:") else { return nil }
            let payload = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let parsed = try? self.parseGeminiResponse(data),
                  !parsed.text.isEmpty else {
                return nil
            }
            return LlmStreamDelta(textDelta: parsed.text, finished: false)
        }
    }

    func parseGeminiResponse(_ data: Data) throws -> LlmResponse {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LlmClientError.invalidResponse("Gemini 返回格式异常，无法解析响应。")
        }
        // 与 Flutter `_parseChunk` 一致：缺少 candidates（如仅返回 usage / promptFeedback）时按空响应处理
        let first = (obj["candidates"] as? [[String: Any]])?.first ?? [:]
        let content = first["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        var textParts: [String] = []
        var toolCalls: [LlmToolCall] = []

        for part in parts {
            // 思考摘要 part（`thought: true`）不属于最终回答文本
            if let text = part["text"] as? String, (part["thought"] as? Bool) != true {
                textParts.append(text)
            }
            if let fnCall = part["functionCall"] as? [String: Any],
               let name = fnCall["name"] as? String {
                let argsObj = fnCall["args"] as? [String: Any] ?? [:]
                let argsData = (try? JSONSerialization.data(withJSONObject: argsObj)) ?? Data("{}".utf8)
                let argsJson = String(data: argsData, encoding: .utf8) ?? "{}"
                toolCalls.append(
                    LlmToolCall(
                        name: name,
                        argumentsJson: argsJson,
                        thoughtSignature: part["thoughtSignature"] as? String
                    )
                )
            }
        }
        return LlmResponse(
            text: textParts.joined(),
            toolCalls: toolCalls,
            model: modelName,
            finishReason: first["finishReason"] as? String
        )
    }

    func extractGeminiThoughts(_ data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (obj["candidates"] as? [[String: Any]])?.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return ""
        }
        return parts.compactMap { part -> String? in
            guard (part["thought"] as? Bool) == true, let text = part["text"] as? String else { return nil }
            return text
        }.joined()
    }
}
