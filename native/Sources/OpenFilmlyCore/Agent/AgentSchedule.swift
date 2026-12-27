import Foundation

/// 用户决定日期、顺序和片单名。模型只能补全未明确的电影类型。
struct AgentSchedule {
    let slots: [String]
    let name: String?
    private let explicit: [String?]

    private static let day = AgentRegex.make("(?:星期|周)[一二三四五六日天]")
    private static let genre = AgentRegex.make(AgentDiscovery.genres)
    private static let allowedGenres = Set(AgentDiscovery.genres.components(separatedBy: "|"))
    private static let exclusion = AgentRegex.make("(?:不要|不看|不想看|不想要|排除)\\s*(?:\(AgentDiscovery.genres))")

    static func parse(_ prompt: String) -> AgentSchedule? {
        func has(_ pattern: String) -> Bool { prompt.range(of: pattern, options: .regularExpression) != nil }
        guard has("安排|选|挑|推荐") else { return nil }

        var body = prompt
        var name: String?
        if has("片单|合集"), has("建|生成|做|整理"), !has("(?:不要|别|不).{0,2}(?:建|生成|做|整理)") {
            let quote = AgentRegex.make(#"[「“《"]([^」”》"]{1,64})[」”》"]"#)
            if let match = quote.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)).last,
               let title = Range(match.range(at: 1), in: prompt), let phrase = Range(match.range, in: prompt) {
                let label = prompt[title].trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty { name = label }
                body.removeSubrange(phrase)
            }
        }

        let days = day.matches(in: body, range: NSRange(body.startIndex..., in: body))
        guard (2...4).contains(days.count) else { return nil }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。；;"))
        let collection = #"[，,；;。]?\s*(?:再|并|然后)?(?:创建|建个|建一|建成|生成|整理成|做成)"#
        var slots: [String] = []
        for (index, match) in days.enumerated() {
            guard let range = Range(match.range, in: body) else { return nil }
            let end = days.indices.contains(index + 1) ? Range(days[index + 1].range, in: body)?.lowerBound : body.endIndex
            guard let end else { return nil }
            let segment = body[range.lowerBound..<end]
            let cutoff = segment.range(of: collection, options: .regularExpression)?.lowerBound ?? end
            let slot = segment[..<cutoff].trimmingCharacters(in: trim)
            guard slot.count > body[range].count, !AgentContextPolicy.hasLocation(slot) else { return nil }
            slots.append(slot)
        }
        let explicit = slots.map { slot in
            let included = AgentRegex.replacing(exclusion, in: slot)
            return AgentRegex.allMatches(genre, included).first
        }
        return AgentSchedule(slots: slots, name: name, explicit: explicit)
    }

    var requiresModel: Bool { explicit.contains(nil) }

    var request: LlmRequest {
        LlmRequest(messages: [
            LlmMessage(role: .system, text: "你是排片助手。按顺序为每个时段选择一个最符合要求的电影类型。" +
                "只输出JSON对象，genres是与时段一一对应的字符串数组。只能使用这些类型：\(AgentDiscovery.genres)。"),
            LlmMessage(role: .user, text: slots.map { String($0.prefix(160)) }.joined(separator: "\n")),
        ], temperature: 0, maxOutputTokens: 96)
    }

    func resolve(_ text: String?) -> [String]? {
        guard requiresModel else { return explicit.compactMap { $0 } }
        guard var raw = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if raw.hasPrefix("```") {
            raw.removeFirst(raw.hasPrefix("```json") ? 7 : 3)
            guard raw.hasSuffix("```") else { return nil }
            raw.removeLast(3)
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { return nil }
        let fields = parsed as? [String: Any]
        let list: [Any]
        if let ordered = parsed as? [Any] ?? (fields?["genres"] as? [Any]) {
            list = ordered
        } else if let fields {
            let days = slots.map { String($0.prefix($0.hasPrefix("星期") ? 3 : 2)) }
            guard Set(days).count == slots.count, Set(fields.keys) == Set(days) else { return nil }
            list = days.compactMap { fields[$0] }
        } else { return nil }
        guard list.count == slots.count else { return nil }
        var genres: [String] = []
        for (index, field) in list.enumerated() {
            // 一些模型会给每个时段返回单元素数组。多个候选无法唯一确定时段类型。
            let value: String
            if let single = field as? String { value = single }
            else if let array = field as? [String], array.count == 1 { value = array[0] }
            else { return nil }
            guard Self.allowedGenres.contains(value) else { return nil }
            genres.append(explicit[index] ?? value)
        }
        return genres
    }
}
