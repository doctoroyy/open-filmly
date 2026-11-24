import Foundation

/// Google Gemini 原生 REST & SSE 客户端。
public final class GeminiLlmClient: LlmClient, Sendable {
    public let providerId: String
    public let apiKey: String
    public let baseUrl: String
    public let modelName: String
    private let transport: HTTPTransport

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
        let contents: [[String: Any]] = request.messages.filter { $0.role != .system }.map { msg in
            let role = msg.role == .assistant ? "model" : "user"
            return [
                "role": role,
                "parts": [["text": msg.text]],
            ]
        }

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

    public func complete(_ request: LlmRequest) async throws -> LlmResponse {
        let urlRequest = try buildURLRequest(for: request, stream: false)
        let response = try await transport.send(urlRequest)
        guard (200...299).contains(response.statusCode) else {
            let clean = LlmSecretRedactor.sanitize(response.utf8Text, knownSecrets: [apiKey])
            throw LlmClientError.apiError(statusCode: response.statusCode, message: clean)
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

    private func parseGeminiResponse(_ data: Data) throws -> LlmResponse {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = obj["candidates"] as? [[String: Any]],
              let first = candidates.first else {
            throw LlmClientError.invalidResponse("Gemini 响应缺少 candidates 字段")
        }
        let content = first["content"] as? [String: Any]
        let parts = content?["parts"] as? [[String: Any]] ?? []
        var textParts: [String] = []
        var toolCalls: [LlmToolCall] = []

        for part in parts {
            if let text = part["text"] as? String {
                textParts.append(text)
            }
            if let fnCall = part["functionCall"] as? [String: Any],
               let name = fnCall["name"] as? String {
                let argsObj = fnCall["args"] as? [String: Any] ?? [:]
                let argsData = (try? JSONSerialization.data(withJSONObject: argsObj)) ?? Data("{}".utf8)
                let argsJson = String(data: argsData, encoding: .utf8) ?? "{}"
                toolCalls.append(LlmToolCall(name: name, argumentsJson: argsJson))
            }
        }
        return LlmResponse(
            text: textParts.joined(),
            toolCalls: toolCalls,
            model: modelName,
            finishReason: first["finishReason"] as? String
        )
    }
}
