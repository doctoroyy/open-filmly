import Foundation

enum AgentFilterReview {
    static let discovery: Set<String> = ["search_library", "recommend_media"]
    private static let fields: Set<String> = ["genre", "excludeGenre", "mediaType", "minYear", "maxYear", "minRating", "unwatchedOnly"]
    private static let instruction = "把用户最后一条请求转换为完整的检索条件。先还原省略的历史要求，然后逐个维度检查。只提取明确条件，不猜测。忽略排序和数量。只输出 JSON 对象，不要解释。支持字段：genre(类型名)、excludeGenre、mediaType(movie或tv)、minYear、maxYear、minRating、unwatchedOnly。"

    static func review(
        client: LlmClient, call: LlmToolCall, prompt: String, history: [AgentModelContextMessage]
    ) async throws -> [String: AnyCodableValue] {
        guard discovery.contains(call.name), prompt.count <= 512, !AgentContextPolicy.hasLocation(prompt) else { return [:] }
        let args = AgentToolPreflight.repair(
            toolName: call.name, rawArgumentsJson: call.argumentsJson, definitions: AgentTurnTools.definitions
        ).arguments
        guard !fields.isDisjoint(with: args.keys) else { return [:] }

        var turns: [String] = []
        if let previous = history.last(where: { !$0.isModel })?.content, !AgentContextPolicy.hasLocation(previous) {
            turns.append(String(previous.prefix(512)))
        }
        turns.append(prompt)
        var possible: [String: AnyCodableValue] = [:]
        for turn in turns {
            for (key, value) in AgentDiscovery.parse(turn, recommendation: true) where fields.contains(key) && args[key] == nil {
                possible[key] = value
            }
        }
        guard !possible.isEmpty else { return [:] }

        let request = LlmRequest(messages: [
            LlmMessage(role: .system, text: instruction),
            LlmMessage(role: .user, text: "用户请求（从旧到新）\n" + turns.joined(separator: "\n")),
        ], temperature: 0, maxOutputTokens: 180)
        let response: LlmResponse
        do {
            response = try await client.complete(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return [:]
        }
        try Task.checkCancellation()
        guard response.toolCalls.isEmpty else { return [:] }
        var json = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```json"), json.hasSuffix("```") {
            json = String(json.dropFirst(7).dropLast(3))
        }
        let extracted = AgentJson.decodeObject(json)
        return possible.filter { key, candidate in
            guard let proposed = extracted[key] else { return false }
            if proposed == candidate { return true }
            switch (candidate, proposed) {
            case (.int(let integer), .double(let number)), (.double(let number), .int(let integer)):
                return Double(integer) == number
            default:
                return false
            }
        }
    }
}
