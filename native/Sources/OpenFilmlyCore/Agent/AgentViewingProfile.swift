import Foundation

/// 近期实际观看行为对影片类型的弱排序信号。
struct AgentViewingProfile {
    private let scores: [String: Double]
    private static let labels = Set(AgentDiscovery.genres.components(separatedBy: "|"))
    private static let aliases = [
        "science fiction": "科幻", "sci-fi": "科幻", "mystery": "悬疑", "crime": "犯罪",
        "thriller": "惊悚", "horror": "恐怖", "action": "动作", "comedy": "喜剧",
        "romance": "爱情", "animation": "动画", "adventure": "冒险", "fantasy": "奇幻",
        "drama": "剧情", "war": "战争", "history": "历史", "family": "家庭",
        "music": "音乐", "western": "西部", "documentary": "纪录", "纪录片": "纪录",
    ]

    init(media: [Media] = [], progress: [String: PlaybackProgress] = [:], episodeParents: [String: String] = [:], now: Date = Date()) {
        var strongest: [String: (weight: Double, genres: Set<String>)] = [:]
        let catalog = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in progress.keys.sorted() {
            guard let item = catalog[episodeParents[id] ?? id], let record = progress[id],
                  record.updatedAt.timeIntervalSince1970 > 0 else { continue }
            let fraction = record.fractionWatched
            let strength: Double
            if record.completed {
                strength = 1
            } else if record.positionMs >= 300_000, fraction >= 0.25 {
                strength = fraction >= 0.9 ? 1 : fraction * fraction
            } else {
                continue
            }
            let genres = Self.genres(item.genres)
            guard !genres.isEmpty else { continue }
            let age = max(0, now.timeIntervalSince(record.updatedAt))
            let weight = strength * pow(2, -age / (90 * 86_400))
            let identity = item.tmdbId.flatMap { $0 > 0 ? "\(item.type.rawValue):\($0)" : nil } ?? "local:\(item.id)"
            if weight > (strongest[identity]?.weight ?? 0) { strongest[identity] = (weight, genres) }
        }

        var evidence: [String: (sum: Double, max: Double)] = [:]
        for id in strongest.keys.sorted() {
            guard let signal = strongest[id] else { continue }
            let contribution = signal.weight / sqrt(Double(signal.genres.count))
            for genre in signal.genres {
                let previous = evidence[genre] ?? (0, 0)
                evidence[genre] = (previous.sum + contribution, max(previous.max, contribution))
            }
        }
        scores = evidence.mapValues { min(4, 0.75 * $0.max + 2.5 * ($0.sum - $0.max)) }
    }

    var isEmpty: Bool { scores.isEmpty }

    func score(_ media: Media) -> Double {
        Self.genres(media.genres).compactMap { scores[$0] }.max() ?? 0
    }

    func summary() -> String {
        scores.filter { $0.value >= 0.1 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(3)
            .map { genre, score in "\(genre)（\(score >= 2.5 ? "强" : score >= 1 ? "中" : "弱")）" }
            .joined(separator: "、")
    }

    private static func genres(_ raw: [String]) -> Set<String> {
        Set(raw.compactMap { value in
            let label = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return labels.contains(label) ? label : aliases[label]
        })
    }
}
