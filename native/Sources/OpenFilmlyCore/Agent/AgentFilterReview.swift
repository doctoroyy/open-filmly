import Foundation

enum AgentFilterReview {
    static let discovery: Set<String> = ["search_library", "recommend_media"]
    private static let fields: Set<String> = ["genre", "excludeGenre", "mediaType", "minYear", "maxYear", "minRating", "unwatchedOnly"]
    private static let numberPattern = AgentRegex.make(#"\d+(?:\.\d+)?"#)
    private static let instruction = "把用户最后一条请求转换为完整的检索条件。先还原省略的历史要求，然后逐个维度检查。只提取明确条件，不猜测。忽略排序和数量。只输出 JSON 对象，不要解释。支持字段：genre(类型名)、excludeGenre、mediaType(movie或tv)、minYear、maxYear、minRating、unwatchedOnly。"

    private static func matchesValue(_ left: AnyCodableValue?, _ right: AnyCodableValue?) -> Bool {
        guard let left, let right else { return false }
        if left == right { return true }
        switch (left, right) {
        case (.int(let integer), .double(let number)), (.double(let number), .int(let integer)):
            return Double(integer) == number
        default:
            return false
        }
    }

    static func argumentsForActiveStep(
        _ step: String, call: LlmToolCall, prompt: String, previousPrompt: String?
    ) -> [String: AnyCodableValue]? {
        guard discovery.contains(call.name) else { return nil }
        let activeFilters = AgentDiscovery.parse(step, recommendation: true)
        let requested = AgentDiscovery.parse(prompt, recommendation: true)
        let genres = activeFilters.filter { key, value in
            guard let genre = value.stringValue else { return false }
            switch key {
            case "genre":
                return prompt.contains(genre) && requested["excludeGenre"] != value
            case "excludeGenre":
                return requested[key] == value
            default:
                return false
            }
        }
        guard !genres.isEmpty else { return nil }

        var args = AgentToolPreflight.repair(
            toolName: call.name, rawArgumentsJson: call.argumentsJson, definitions: AgentTurnTools.definitions
        ).arguments
        args.merge(genres) { existing, _ in existing }

        let previousFilters = previousPrompt.map { AgentDiscovery.parse($0, recommendation: true) } ?? [:]
        let texts = [prompt, previousPrompt ?? "", step]
        let mentionedNumbers = Set(texts.flatMap { AgentRegex.allMatches(numberPattern, $0) }.compactMap(Double.init))
        for key in ["minYear", "maxYear", "minRating"] {
            guard let value = args[key], requested[key] == nil, previousFilters[key] == nil, activeFilters[key] == nil else { continue }
            if let number = value.stringValue.flatMap(Double.init), mentionedNumbers.contains(number) { continue }
            args.removeValue(forKey: key)
        }
        return args
    }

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
        if json.hasPrefix("```") && json.hasSuffix("```") {
            if json.hasPrefix("```json") {
                json = String(json.dropFirst(7).dropLast(3))
            } else {
                json = String(json.dropFirst(3).dropLast(3))
            }
            json = json.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let extracted = AgentJson.decodeObject(json)
        let prior = turns.dropLast().last.map { AgentDiscovery.parse($0, recommendation: true) }
        let latest = AgentDiscovery.parse(prompt, recommendation: true)
        return possible.filter { key, candidate in
            guard let proposed = extracted[key] else { return false }
            if matchesValue(proposed, candidate) { return true }
            return matchesValue(prior?[key], proposed) && matchesValue(latest[key], candidate)
        }
    }
}
