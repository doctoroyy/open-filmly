import Foundation

/// 媒体条目类型，与既有数据库中的 `type` 字段完全兼容。
public enum MediaType: String, Codable, Sendable, CaseIterable {
    case movie
    case tv
    case unknown

    public static func fromRaw(_ raw: String?) -> MediaType {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "movie":
            return .movie
        case "tv":
            return .tv
        default:
            return .unknown
        }
    }
}

/// 媒体库核心实体（电影 / 剧集）。
///
/// 元数据拓展字段从 `detailsJson` 中宽松解析，并完整保留原始 JSON，避免写入时丢失扩展属性。
public struct Media: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var year: String
    public var type: MediaType
    public var path: String
    public var fullPath: String?
    public var posterPath: String?
    public var rating: String?
    public var detailsJson: String?
    public var overview: String?
    public var backdropPath: String?
    public var releaseDate: String?
    public var genres: [String]
    public var tmdbId: Int?
    public var fileHash: String?
    public var dateAdded: String
    public var lastUpdated: String
    public var isFavorite: Bool

    public init(
        id: String,
        title: String,
        year: String = "",
        type: MediaType,
        path: String,
        fullPath: String? = nil,
        posterPath: String? = nil,
        rating: String? = nil,
        detailsJson: String? = nil,
        overview: String? = nil,
        backdropPath: String? = nil,
        releaseDate: String? = nil,
        genres: [String] = [],
        tmdbId: Int? = nil,
        fileHash: String? = nil,
        dateAdded: String = "",
        lastUpdated: String = "",
        isFavorite: Bool = false
    ) {
        self.id = id
        self.title = title
        self.year = year
        self.type = type
        self.path = path
        self.fullPath = fullPath
        self.posterPath = posterPath
        self.rating = rating
        self.detailsJson = detailsJson
        self.overview = overview
        self.backdropPath = backdropPath
        self.releaseDate = releaseDate
        self.genres = genres
        self.tmdbId = tmdbId
        self.fileHash = fileHash
        self.dateAdded = dateAdded
        self.lastUpdated = lastUpdated
        self.isFavorite = isFavorite
    }

    /// 从存储行构造 [Media]，容错解析 `details` JSON 中的驼峰与下划线字段。
    public static func fromStored(
        id: String,
        title: String,
        year: String,
        type: String,
        path: String,
        fullPath: String? = nil,
        posterPath: String? = nil,
        rating: String? = nil,
        details: String? = nil,
        fileHash: String? = nil,
        dateAdded: String,
        lastUpdated: String,
        isFavorite: Bool = false
    ) -> Media {
        var overview: String?
        var backdropPath: String?
        var releaseDate: String?
        var genres: [String] = []
        var tmdbId: Int?

        if let details, !details.isEmpty,
           let data = details.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let num = obj["tmdbId"] as? NSNumber {
                tmdbId = num.intValue
            } else if let str = obj["tmdbId"] as? String, let parsed = Int(str) {
                tmdbId = parsed
            }
            overview = obj["overview"] as? String
            backdropPath = (obj["backdropPath"] ?? obj["backdrop_path"]) as? String
            releaseDate = (obj["releaseDate"] ?? obj["release_date"]) as? String
            if let rawGenres = obj["genres"] as? [Any] {
                genres = rawGenres.compactMap { item in
                    if let s = item as? String {
                        return s.isEmpty ? nil : s
                    }
                    if let map = item as? [String: Any], let name = map["name"] as? String {
                        return name.isEmpty ? nil : name
                    }
                    return nil
                }
            }
        }

        return Media(
            id: id,
            title: title,
            year: year,
            type: MediaType.fromRaw(type),
            path: path,
            fullPath: fullPath,
            posterPath: posterPath,
            rating: rating,
            detailsJson: details,
            overview: overview,
            backdropPath: backdropPath,
            releaseDate: releaseDate,
            genres: genres,
            tmdbId: tmdbId,
            fileHash: fileHash,
            dateAdded: dateAdded,
            lastUpdated: lastUpdated,
            isFavorite: isFavorite
        )
    }
}

/// 剧集单集条目，关联父级剧集 [Media]（`type == .tv`）。
public struct Episode: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var showId: String
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var title: String
    public var path: String
    public var fullPath: String?
    public var dateAdded: String

    public init(
        id: String,
        showId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String = "",
        path: String,
        fullPath: String? = nil,
        dateAdded: String = ""
    ) {
        self.id = id
        self.showId = showId
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.path = path
        self.fullPath = fullPath
        self.dateAdded = dateAdded
    }

    /// 格式化的季集显示名称，例如 `S01E03 · 标题`。
    public var displayLabel: String {
        let code = String(format: "S%02dE%02d", seasonNumber, episodeNumber)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? code : "\(code) · \(trimmed)"
    }
}

/// 单部作品或剧集的持久化播放进度。
public struct PlaybackProgress: Codable, Hashable, Sendable {
    public static let minimumPersistSeconds: TimeInterval = 5
    public static let minimumResumeSeconds: TimeInterval = 30

    public let mediaId: String
    public var positionMs: Int
    public var durationMs: Int
    public var updatedAt: Date
    public var completed: Bool

    public init(
        mediaId: String,
        positionMs: Int,
        durationMs: Int,
        updatedAt: Date = Date(),
        completed: Bool = false
    ) {
        self.mediaId = mediaId
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.updatedAt = updatedAt
        self.completed = completed
    }

    /// 根据当前播放器位置构建持久化记录；不足最小记录阈值且未完播时返回 `nil`。
    public static func capture(
        mediaId: String,
        positionMs: Int,
        durationMs: Int,
        completed: Bool = false,
        now: Date = Date()
    ) -> PlaybackProgress? {
        let safePosition = max(0, positionMs)
        let safeDuration = max(0, durationMs)
        let finished = completed || isNearEnd(positionMs: safePosition, durationMs: safeDuration)
        if !finished && TimeInterval(safePosition) / 1000.0 < minimumPersistSeconds {
            return nil
        }
        return PlaybackProgress(
            mediaId: mediaId,
            positionMs: (finished && safeDuration > 0) ? safeDuration : safePosition,
            durationMs: safeDuration,
            updatedAt: now,
            completed: finished
        )
    }

    private static func isNearEnd(positionMs: Int, durationMs: Int) -> Bool {
        guard durationMs > 0 else { return false }
        return positionMs >= Int((Double(durationMs) * 0.95).rounded())
    }

    public var hasResumePoint: Bool {
        !completed && TimeInterval(positionMs) / 1000.0 >= Self.minimumResumeSeconds
    }

    public var shouldSurface: Bool { hasResumePoint }

    public var fractionWatched: Double {
        guard durationMs > 0 else { return 0 }
        return min(1.0, max(0.0, Double(positionMs) / Double(durationMs)))
    }

    public var progressLabel: String {
        durationMs > 0
            ? "\(Self.formatClock(milliseconds: positionMs)) / \(Self.formatClock(milliseconds: durationMs))"
            : Self.formatClock(milliseconds: positionMs)
    }

    public static func formatClock(milliseconds: Int) -> String {
        let totalSeconds = max(0, milliseconds / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// 兼容解码新旧版播放进度 JSON（支持缺失 `mediaId` 字段与 Dart 无时区微秒 ISO8601 时间戳）。
    public static func decodeCompatible(mediaIdFromKey: String, data: Data) -> PlaybackProgress? {
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let rawMediaId = (dict["mediaId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedMediaId = rawMediaId.isEmpty ? mediaIdFromKey : rawMediaId
        guard !resolvedMediaId.isEmpty,
              let positionMs = parseIntValue(dict["positionMs"]) else {
            return nil
        }
        let durationMs = parseIntValue(dict["durationMs"]) ?? 0
        let completed = parseBoolValue(dict["completed"]) ?? false
        let updatedAt = parseDateValue(dict["updatedAt"]) ?? Date(timeIntervalSince1970: 0)
        return PlaybackProgress(
            mediaId: resolvedMediaId,
            positionMs: positionMs,
            durationMs: durationMs,
            updatedAt: updatedAt,
            completed: completed
        )
    }

    private static func parseIntValue(_ raw: Any?) -> Int? {
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.intValue
        }
        if let str = raw as? String {
            return Int(str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func parseBoolValue(_ raw: Any?) -> Bool? {
        if let boolVal = raw as? Bool { return boolVal }
        if let num = raw as? NSNumber { return num.boolValue }
        if let str = raw as? String {
            let normalized = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "true" || normalized == "1" { return true }
            if normalized == "false" || normalized == "0" { return false }
        }
        return nil
    }

    private static func parseDateValue(_ raw: Any?) -> Date? {
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }

            // 优先匹配带时区的标准 ISO8601（含/不含小数秒）
            let fractionalIso = ISO8601DateFormatter()
            fractionalIso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = fractionalIso.date(from: trimmed) { return d }

            let standardIso = ISO8601DateFormatter()
            standardIso.formatOptions = [.withInternetDateTime]
            if let d = standardIso.date(from: trimmed) { return d }

            // 兼容 Dart DateTime.toIso8601String() 输出的无时区时间格式
            let formats = [
                "yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
                "yyyy-MM-dd'T'HH:mm:ss.SSSSS",
                "yyyy-MM-dd'T'HH:mm:ss.SSSS",
                "yyyy-MM-dd'T'HH:mm:ss.SSS",
                "yyyy-MM-dd'T'HH:mm:ss.SS",
                "yyyy-MM-dd'T'HH:mm:ss.S",
                "yyyy-MM-dd'T'HH:mm:ss",
            ]
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            for fmt in formats {
                formatter.dateFormat = fmt
                if let d = formatter.date(from: trimmed) {
                    return d
                }
            }
            return nil
        }

        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let val = num.doubleValue
            let seconds = val > 1_000_000_000_000 ? (val / 1000.0) : val
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }
}

/// 首页「最近播放 / 继续观看」卡片聚合模型。
public struct ContinueWatchingItem: Identifiable, Hashable, Sendable {
    public var id: String { media.id }
    public let media: Media
    public let progress: PlaybackProgress

    public init(media: Media, progress: PlaybackProgress) {
        self.media = media
        self.progress = progress
    }
}

/// 互斥的媒体库侧边栏货架分类（与 Flutter 版严格一致）。
public enum LibraryShelf: String, Codable, CaseIterable, Sendable {
    case movie
    case tv
    case anime
    case variety
    case concert
    case documentary
    case other

    public var label: String {
        switch self {
        case .movie: return "电影"
        case .tv: return "电视剧"
        case .anime: return "动漫"
        case .variety: return "综艺"
        case .concert: return "演唱会"
        case .documentary: return "纪录片"
        case .other: return "其他"
        }
    }
}

/// 分页查询过滤条件。
public struct MediaLibraryQuery: Equatable, Sendable {
    public var type: MediaType?
    public var shelf: LibraryShelf?
    public var favoritesOnly: Bool
    public var searchQuery: String
    public var limit: Int
    public var offset: Int

    public init(
        type: MediaType? = nil,
        shelf: LibraryShelf? = nil,
        favoritesOnly: Bool = false,
        searchQuery: String = "",
        limit: Int = 200,
        offset: Int = 0
    ) {
        self.type = type
        self.shelf = shelf
        self.favoritesOnly = favoritesOnly
        self.searchQuery = searchQuery
        self.limit = limit
        self.offset = offset
    }
}
