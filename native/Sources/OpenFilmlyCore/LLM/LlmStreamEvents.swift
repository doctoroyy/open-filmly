import Foundation

// MARK: - 流式事件协议（文本增量 + 工具调用 + 汇总完成）

/// 模型流式输出事件，对应 Flutter `LlmStreamEvent`（`LlmTextDelta` / `LlmToolCallEvent` / `LlmDone`）。
public enum LlmStreamEvent: Sendable {
    /// 流式思考 / 推理过程增量（OpenAI `reasoning_content` / Anthropic `thinking_delta` / Gemini `thought`）。
    case reasoningDelta(String)
    /// 流式文本增量片段。
    case textDelta(String)
    /// 流式解析完成的一次完整工具调用。
    case toolCall(LlmToolCall)
    /// 整个流式响应完成，携带汇总后的完整响应。
    case done(LlmResponse)
}

/// 按行拆分 SSE 字节分片流，供各服务商适配器自行解析事件载荷。
public enum LlmSseLineReader {
    public static func lines(chunks: AsyncThrowingStream<Data, Error>) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var pending = Data()
                do {
                    for try await chunk in chunks {
                        pending.append(chunk)
                        while let newline = pending.firstIndex(of: 0x0A) {
                            let lineData = pending[pending.startIndex..<newline]
                            pending = Data(pending[pending.index(after: newline)...])
                            let line = String(decoding: lineData, as: UTF8.self)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !line.isEmpty {
                                continuation.yield(line)
                            }
                        }
                    }
                    let tail = String(decoding: pending, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !tail.isEmpty {
                        continuation.yield(tail)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 取出 `data:` 行的载荷；非数据行返回 `nil`。
    public static func dataPayload(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        return String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - 工具调用参数序列化辅助

enum LlmToolJson {
    /// 将工具调用的 JSON 参数字符串解析为可序列化字典（解析失败返回空字典）。
    static func object(from json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return dict
    }

    /// 将任意 JSON 对象序列化为紧凑字符串（失败返回 `{}`）。
    static func string(from object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
