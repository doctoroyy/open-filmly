import Foundation

// MARK: - 带工具调用的真实 SSE 流式实现（Agent ReAct 循环使用）
//
// 对应 Flutter 三个适配器的 `stream()`：实时产出文本增量，流结束时汇总工具调用并发出 `.done`。
// 非 2xx 状态统一映射为已脱敏的 `LlmException`，便于 Agent 错误卡片精确分类。

private enum AgentStreamSupport {
    /// 读取完整错误响应体并映射为 `LlmException`。
    static func statusError(
        status: Int,
        chunks: AsyncThrowingStream<Data, Error>,
        apiKey: String
    ) async -> LlmException {
        var errorBody = Data()
        do {
            for try await chunk in chunks { errorBody.append(chunk) }
        } catch {
            // 读取错误体失败时仍按状态码映射
        }
        return LlmHttpSupport.mapStatusError(
            statusCode: status,
            body: String(decoding: errorBody, as: UTF8.self),
            apiKey: apiKey
        )
    }

    static func jsonObject(_ payload: String) -> [String: Any]? {
        guard let data = payload.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}

// MARK: OpenAI 兼容协议

public extension OpenAICompatibleLlmClient {
    func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let urlRequest = try buildURLRequest(for: request, stream: true)
        let (status, _, chunks) = try await transport.stream(urlRequest)
        guard (200...299).contains(status) else {
            throw await AgentStreamSupport.statusError(status: status, chunks: chunks, apiKey: apiKey)
        }
        let model = modelName
        let key = apiKey
        let lines = LlmSseLineReader.lines(chunks: chunks)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var text = ""
                var finishReason: String?
                // 按 index 聚合分片到达的 tool_calls
                var order: [Int] = []
                var ids: [Int: String] = [:]
                var names: [Int: String] = [:]
                var arguments: [Int: String] = [:]

                do {
                    for try await line in lines {
                        guard let payload = LlmSseLineReader.dataPayload(line) else {
                            // 部分网关在流式端点直接返回整段 JSON 错误体
                            if line.hasPrefix("{"), let data = line.data(using: .utf8),
                               let upstream = LlmHttpSupport.upstreamErrorPayload(in: data, apiKey: key) {
                                throw upstream
                            }
                            continue
                        }
                        if payload == "[DONE]" { break }
                        guard let obj = AgentStreamSupport.jsonObject(payload) else { continue }
                        if let data = payload.data(using: .utf8),
                           let upstream = LlmHttpSupport.upstreamErrorPayload(in: data, apiKey: key) {
                            throw upstream
                        }
                        guard let first = (obj["choices"] as? [[String: Any]])?.first else { continue }
                        if let reason = first["finish_reason"] as? String {
                            finishReason = reason
                        }
                        guard let delta = first["delta"] as? [String: Any] else { continue }
                        if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String),
                           !reasoning.isEmpty {
                            continuation.yield(.reasoningDelta(reasoning))
                        }
                        if let content = delta["content"] as? String, !content.isEmpty {
                            text += content
                            continuation.yield(.textDelta(content))
                        }
                        for raw in delta["tool_calls"] as? [[String: Any]] ?? [] {
                            let index = (raw["index"] as? NSNumber)?.intValue ?? order.count
                            if !order.contains(index) { order.append(index) }
                            if let id = raw["id"] as? String, !id.isEmpty {
                                ids[index] = id
                            }
                            if let fn = raw["function"] as? [String: Any] {
                                if let name = fn["name"] as? String, !name.isEmpty {
                                    names[index] = (names[index] ?? "") + name
                                }
                                if let piece = fn["arguments"] as? String {
                                    arguments[index] = (arguments[index] ?? "") + piece
                                }
                            }
                        }
                    }

                    var calls: [LlmToolCall] = []
                    for index in order.sorted() {
                        guard let name = names[index], !name.isEmpty else { continue }
                        let args = arguments[index]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let call = LlmToolCall(
                            id: ids[index] ?? "call_\(UUID().uuidString)",
                            name: name,
                            argumentsJson: args.isEmpty ? "{}" : args
                        )
                        calls.append(call)
                        continuation.yield(.toolCall(call))
                    }
                    continuation.yield(
                        .done(LlmResponse(text: text, toolCalls: calls, model: model, finishReason: finishReason))
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: Anthropic Messages

public extension AnthropicLlmClient {
    func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let urlRequest = try buildURLRequest(for: request, stream: true)
        let (status, _, chunks) = try await transport.stream(urlRequest)
        guard (200...299).contains(status) else {
            throw await AgentStreamSupport.statusError(status: status, chunks: chunks, apiKey: apiKey)
        }
        let model = modelName
        let key = apiKey
        let lines = LlmSseLineReader.lines(chunks: chunks)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var text = ""
                var stopReason: String?
                var order: [Int] = []
                var ids: [Int: String] = [:]
                var names: [Int: String] = [:]
                var inputs: [Int: String] = [:]

                do {
                    for try await line in lines {
                        guard let payload = LlmSseLineReader.dataPayload(line),
                              let obj = AgentStreamSupport.jsonObject(payload),
                              let type = obj["type"] as? String else {
                            continue
                        }
                        switch type {
                        case "content_block_start":
                            let index = (obj["index"] as? NSNumber)?.intValue ?? order.count
                            if let block = obj["content_block"] as? [String: Any],
                               (block["type"] as? String) == "tool_use" {
                                order.append(index)
                                ids[index] = (block["id"] as? String) ?? "toolu_\(UUID().uuidString)"
                                names[index] = (block["name"] as? String) ?? ""
                                inputs[index] = ""
                            }
                        case "content_block_delta":
                            let index = (obj["index"] as? NSNumber)?.intValue ?? 0
                            guard let delta = obj["delta"] as? [String: Any] else { continue }
                            switch delta["type"] as? String {
                            case "thinking_delta":
                                if let piece = delta["thinking"] as? String, !piece.isEmpty {
                                    continuation.yield(.reasoningDelta(piece))
                                }
                            case "text_delta":
                                if let piece = delta["text"] as? String, !piece.isEmpty {
                                    text += piece
                                    continuation.yield(.textDelta(piece))
                                }
                            case "input_json_delta":
                                if let piece = delta["partial_json"] as? String {
                                    inputs[index] = (inputs[index] ?? "") + piece
                                }
                            default:
                                break
                            }
                        case "message_delta":
                            if let delta = obj["delta"] as? [String: Any],
                               let reason = delta["stop_reason"] as? String {
                                stopReason = reason
                            }
                        case "error":
                            if let data = payload.data(using: .utf8),
                               let upstream = LlmHttpSupport.upstreamErrorPayload(in: data, apiKey: key) {
                                throw upstream
                            }
                            throw LlmException(kind: .server, message: "模型服务返回异常")
                        default:
                            break
                        }
                    }

                    var calls: [LlmToolCall] = []
                    for index in order {
                        guard let name = names[index], !name.isEmpty else { continue }
                        let args = inputs[index]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let call = LlmToolCall(
                            id: ids[index] ?? "toolu_\(UUID().uuidString)",
                            name: name,
                            argumentsJson: args.isEmpty ? "{}" : args
                        )
                        calls.append(call)
                        continuation.yield(.toolCall(call))
                    }
                    continuation.yield(
                        .done(LlmResponse(text: text, toolCalls: calls, model: model, finishReason: stopReason))
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: Google Gemini

public extension GeminiLlmClient {
    func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        let urlRequest = try buildURLRequest(for: request, stream: true)
        let (status, _, chunks) = try await transport.stream(urlRequest)
        guard (200...299).contains(status) else {
            throw await AgentStreamSupport.statusError(status: status, chunks: chunks, apiKey: apiKey)
        }
        let model = modelName
        let key = apiKey
        let lines = LlmSseLineReader.lines(chunks: chunks)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var text = ""
                var finishReason: String?
                var calls: [LlmToolCall] = []

                do {
                    for try await line in lines {
                        guard let payload = LlmSseLineReader.dataPayload(line),
                              let data = payload.data(using: .utf8) else {
                            continue
                        }
                        if let upstream = LlmHttpSupport.upstreamErrorPayload(in: data, apiKey: key) {
                            throw upstream
                        }
                        let thoughtPiece = self.extractGeminiThoughts(data)
                        if !thoughtPiece.isEmpty {
                            continuation.yield(.reasoningDelta(thoughtPiece))
                        }
                        guard let parsed = try? self.parseGeminiResponse(data) else { continue }
                        if !parsed.text.isEmpty {
                            text += parsed.text
                            continuation.yield(.textDelta(parsed.text))
                        }
                        for (offset, call) in parsed.toolCalls.enumerated() {
                            // Gemini 不返回调用 ID，这里生成稳定的本地 ID 供工具结果回填
                            let stamped = LlmToolCall(
                                id: "gemini-call-\(calls.count + offset)-\(UUID().uuidString.prefix(8))",
                                name: call.name,
                                argumentsJson: call.argumentsJson,
                                thoughtSignature: call.thoughtSignature
                            )
                            calls.append(stamped)
                            continuation.yield(.toolCall(stamped))
                        }
                        if let reason = parsed.finishReason {
                            finishReason = reason
                        }
                    }
                    continuation.yield(
                        .done(LlmResponse(text: text, toolCalls: calls, model: model, finishReason: finishReason))
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
