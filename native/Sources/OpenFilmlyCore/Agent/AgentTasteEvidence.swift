import Foundation

/// 用简介和偏好中共同出现的中文二字词解释推荐。没有命中时保持中立。
struct AgentTasteEvidence {
    private var liked = Set<String>()
    private var disliked = Set<String>()
    private static let filler = AgentRegex.make("喜欢|爱看|偏爱|推荐|电影|观影|偏好")
    private static let ignored = Set("的了和与在是有我".unicodeScalars)

    init(_ entries: [AgentMemoryEntry]) {
        for entry in entries.prefix(20) {
            guard ["preference", "rule"].contains(entry.category),
                  entry.key.contains("偏好") || entry.key.hasPrefix("排除"),
                  !AgentContextPolicy.hasLocation(entry.content) else { continue }
            let clauses = AgentRegex.replacing(AgentPreferenceIntent.clauseBreak, in: String(entry.content.prefix(160)), with: "\n")
            for clause in clauses.components(separatedBy: "\n") {
                let avoid = entry.key.hasPrefix("排除") || AgentRegex.matches(AgentPreferenceIntent.negative, clause)
                let stripped = AgentRegex.replacing(AgentPreferenceIntent.negative, in: clause, with: " ")
                let text = AgentRegex.replacing(Self.filler, in: stripped, with: " ").unicodeScalars
                for (left, right) in zip(text, text.dropFirst()) {
                    guard (0x4e00...0x9fa5).contains(left.value), (0x4e00...0x9fa5).contains(right.value),
                          !Self.ignored.contains(left), !Self.ignored.contains(right) else { continue }
                    let pair = String(left) + String(right)
                    if avoid { disliked.insert(pair) } else { liked.insert(pair) }
                }
            }
        }
        liked.subtract(disliked)
    }

    struct Match {
        var hits: [String] = []
        var misses = Set<String>()
        var score: Double { Double(min(3, max(-3, hits.count - misses.count))) }
        var supported: Bool { !hits.isEmpty && misses.isEmpty }
        var explanation: String { hits.prefix(3).joined(separator: "、") }
    }

    func match(_ overview: String?) -> Match {
        var result = Match()
        guard let overview, !liked.isEmpty || !disliked.isEmpty else { return result }
        let text = overview.prefix(200).unicodeScalars
        for (left, right) in zip(text, text.dropFirst()) {
            let pair = String(left) + String(right)
            if liked.contains(pair), !result.hits.contains(pair) { result.hits.append(pair) }
            if disliked.contains(pair) { result.misses.insert(pair) }
        }
        return result
    }
}
