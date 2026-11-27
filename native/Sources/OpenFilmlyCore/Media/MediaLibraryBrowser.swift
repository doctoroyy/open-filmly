import Foundation

/// 媒体库浏览与搜索共用的排序方式（对应 Flutter `MediaSort`）。
public enum MediaSort: String, CaseIterable, Sendable, Identifiable {
    case title
    case recentlyAdded
    case year
    case rating

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .title: return "标题 A-Z"
        case .recentlyAdded: return "最近添加"
        case .year: return "年份"
        case .rating: return "评分"
        }
    }
}

/// 媒体库内存查询引擎，逐条移植自 Flutter `MediaRepository` 的
/// `browse` / `countByType` / `countByShelf` / `getFavorites` / `_deduplicateShows`。
///
/// 全部为纯函数：调用方先取一次全量 `[Media]`（及每部剧的去重集数），
/// 之后的货架、计数、搜索、排序都在内存完成，口径与 Flutter 完全一致。
public enum MediaLibraryBrowser {
    // MARK: 同剧去重

    /// 把经由不同来源适配器入库、指向同一 TMDB 剧集的多行合并为一张卡片
    ///（例如挂载的 SMB 共享与本地扫描的同一个 NAS 目录）。
    /// 数据库行全部保留（播放凭证 / 路径不同），卡片取「可播放去重集数」最多的那一行。
    public static func deduplicateShows(
        _ items: [Media],
        distinctEpisodeCounts: [String: Int]
    ) -> [Media] {
        var groupOrder: [Int] = []
        var grouped: [Int: [Media]] = [:]
        var selected: [Media] = []
        selected.reserveCapacity(items.count)

        for media in items {
            guard media.type == .tv, let tmdbId = media.tmdbId else {
                selected.append(media)
                continue
            }
            if grouped[tmdbId] == nil { groupOrder.append(tmdbId) }
            grouped[tmdbId, default: []].append(media)
        }

        for tmdbId in groupOrder {
            guard let group = grouped[tmdbId], var best = group.first else { continue }
            var bestCount = distinctEpisodeCounts[best.id] ?? 0
            for candidate in group.dropFirst() {
                let candidateCount = distinctEpisodeCounts[candidate.id] ?? 0
                if isPreferredDuplicate(candidate, candidateCount, over: best, bestCount) {
                    best = candidate
                    bestCount = candidateCount
                }
            }
            selected.append(best)
        }
        return selected
    }

    private static func isPreferredDuplicate(
        _ candidate: Media,
        _ candidateEpisodeCount: Int,
        over current: Media,
        _ currentEpisodeCount: Int
    ) -> Bool {
        if candidateEpisodeCount != currentEpisodeCount {
            return candidateEpisodeCount > currentEpisodeCount
        }
        let candidateQuality = metadataQuality(candidate)
        let currentQuality = metadataQuality(current)
        if candidateQuality != currentQuality { return candidateQuality > currentQuality }
        if candidate.isFavorite != current.isFavorite { return candidate.isFavorite }
        return compareCodeUnits(candidate.id, current.id) < 0
    }

    private static func metadataQuality(_ media: Media) -> Int {
        var score = 0
        if media.tmdbId != nil { score += 100 }
        if media.posterPath?.isEmpty == false { score += 30 }
        if media.rating?.isEmpty == false { score += 10 }
        if media.detailsJson?.isEmpty == false { score += 5 }
        if media.isFavorite { score += 2 }
        return score
    }

    // MARK: 浏览（筛选 + 搜索 + 排序 + 截断）

    /// - Parameters:
    ///   - items: 基础集合（通常是 `deduplicateShows` 的结果）。
    ///   - shelf: 互斥货架筛选；设置后忽略 `type`（与 Flutter 一致）。
    ///   - shelfOf: 货架解析函数，默认走 `LibraryShelfClassifier.classify`；
    ///     调用方可传入预先算好的查表闭包以避免重复分类。
    public static func browse(
        _ items: [Media],
        type: MediaType? = nil,
        shelf: LibraryShelf? = nil,
        searchTerm: String = "",
        sort: MediaSort = .title,
        limit: Int? = nil,
        genreTerms: [String] = [],
        shelfOf: (Media) -> LibraryShelf = LibraryShelfClassifier.classify
    ) -> [Media] {
        var current = items
        if let shelf {
            current = current.filter { shelfOf($0) == shelf }
        } else if let type {
            current = current.filter { $0.type == type }
        }

        let normalized = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalized.isEmpty {
            let tokens = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
            current = current.filter { matchesSearch($0, tokens: tokens) }
        }

        let normalizedGenreTerms = genreTerms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        if !normalizedGenreTerms.isEmpty {
            current = current.filter { matchesGenreTerms($0, terms: normalizedGenreTerms) }
        }

        let sorted = sortMedia(current, by: sort)
        if let limit, sorted.count > limit {
            return Array(sorted.prefix(max(0, limit)))
        }
        return sorted
    }

    /// 「最近添加」：全库按入库时间倒序取前 `limit` 条。
    public static func recentlyAdded(_ items: [Media], limit: Int = 12) -> [Media] {
        browse(items, sort: .recentlyAdded, limit: limit)
    }

    /// 全部收藏条目（取自未去重的原始行），最近入库的在前。
    public static func favorites(_ rawItems: [Media]) -> [Media] {
        let favorites = rawItems.filter(\.isFavorite)
        let keyed = favorites.map { (media: $0, millis: parseDateMillis($0.dateAdded)) }
        return keyed.sorted { $0.millis > $1.millis }.map(\.media)
    }

    // MARK: 计数

    /// 按 [MediaType] 统计（数据库 type 列口径，非互斥货架）。
    public static func countByType(_ items: [Media]) -> [MediaType: Int] {
        var counts: [MediaType: Int] = [:]
        for type in MediaType.allCases { counts[type] = 0 }
        for media in items { counts[media.type, default: 0] += 1 }
        return counts
    }

    /// 按互斥 [LibraryShelf] 统计（与侧边栏 / 海报墙同口径：电影 / 电视剧必须已匹配 TMDB）。
    public static func countByShelf(
        _ items: [Media],
        shelfOf: (Media) -> LibraryShelf = LibraryShelfClassifier.classify
    ) -> [LibraryShelf: Int] {
        var counts: [LibraryShelf: Int] = [:]
        for shelf in LibraryShelf.allCases { counts[shelf] = 0 }
        for media in items { counts[shelfOf(media), default: 0] += 1 }
        return counts
    }

    // MARK: 排序

    public static func sortMedia(_ items: [Media], by sort: MediaSort) -> [Media] {
        struct Keyed {
            let media: Media
            let title: [UInt16]
            let primary: Double
        }
        let keyed: [Keyed] = items.map { media in
            let primary: Double
            switch sort {
            case .title:
                primary = 0
            case .recentlyAdded:
                // 倒序：时间越新越靠前。
                primary = -Double(parseDateMillis(media.dateAdded))
            case .year:
                primary = -Double(Int(media.year.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
            case .rating:
                let raw = (media.rating ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let value = Double(raw) ?? -1
                primary = -(value.isNaN ? -1 : value)
            }
            return Keyed(media: media, title: Array(media.title.lowercased().utf16), primary: primary)
        }
        return keyed.sorted { lhs, rhs in
            if lhs.primary != rhs.primary { return lhs.primary < rhs.primary }
            return lhs.title.lexicographicallyPrecedes(rhs.title)
        }.map(\.media)
    }

    // MARK: 搜索匹配

    private static func matchesSearch(_ media: Media, tokens: [String]) -> Bool {
        let haystack = [
            media.title,
            media.year,
            media.overview ?? "",
            media.releaseDate ?? "",
            media.genres.joined(separator: " "),
            media.path,
            media.fullPath ?? "",
        ].joined(separator: " ").lowercased()
        return tokens.allSatisfy { haystack.contains($0) }
    }

    private static func matchesGenreTerms(_ media: Media, terms: [String]) -> Bool {
        let haystack = [
            media.title,
            media.overview ?? "",
            media.genres.joined(separator: " "),
            media.path,
            media.fullPath ?? "",
        ].joined(separator: " ").lowercased()
        return terms.contains { haystack.contains($0) }
    }

    // MARK: 评分格式化

    /// 统一 TMDB 评分的展示格式（对应 Flutter `formatRating`）：
    /// 旧库里可能存着 `8.381`，界面统一显示一位小数 `8.4`，无需数据迁移。
    public static func formatRating(_ value: String?) -> String? {
        guard let value else { return nil }
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        guard let number = Double(raw), number.isFinite else { return raw }
        return String(format: "%.1f", number)
    }

    // MARK: 日期解析

    /// Dart `DateTime.parse` 接受的格式（ISO-8601 及其宽松变体）。
    private static let dartDateRegex: NSRegularExpression = {
        let pattern = #"^([+-]?[0-9]{4,6})-?([0-9]{2})-?([0-9]{2})"#
            + #"(?:[ T]([0-9]{2})(?::?([0-9]{2})(?::?([0-9]{2})(?:[.,]([0-9]+))?)?)?"#
            + #"( ?[zZ]| ?([-+])([0-9]{2})(?::?([0-9]{2}))?)?)?$"#
        // 模式为编译期常量，构造失败属于编程错误。
        return try! NSRegularExpression(pattern: pattern)
    }()

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// 等价于 Dart `DateTime.tryParse(value)?.millisecondsSinceEpoch ?? 0`：
    /// 带 `Z` / 偏移量的按对应时区解析，不带时区的按本地时区解析，解析失败返回 0。
    public static func parseDateMillis(_ value: String) -> Int64 {
        let text = value as NSString
        guard text.length > 0,
              let match = dartDateRegex.firstMatch(in: value, range: NSRange(location: 0, length: text.length))
        else { return 0 }

        func group(_ index: Int) -> String? {
            let range = match.range(at: index)
            guard range.location != NSNotFound, range.length > 0 else { return nil }
            return text.substring(with: range)
        }
        func intGroup(_ index: Int) -> Int { group(index).flatMap { Int($0) } ?? 0 }

        var components = DateComponents()
        components.year = intGroup(1)
        components.month = intGroup(2)
        components.day = intGroup(3)
        components.hour = intGroup(4)
        components.minute = intGroup(5)
        components.second = intGroup(6)

        var milliseconds = 0
        if let fraction = group(7) {
            let padded = String((fraction + "000").prefix(3))
            milliseconds = Int(padded) ?? 0
        }

        let hasZone = group(8) != nil
        var calendar = utcCalendar
        if !hasZone { calendar.timeZone = .current }
        guard let date = calendar.date(from: components) else { return 0 }

        var millis = Int64((date.timeIntervalSince1970 * 1000).rounded()) + Int64(milliseconds)
        if hasZone, let sign = group(9) {
            let offsetMinutes = intGroup(10) * 60 + intGroup(11)
            let offsetMillis = Int64(offsetMinutes) * 60_000
            millis += sign == "-" ? offsetMillis : -offsetMillis
        }
        return millis
    }

    /// Dart `String.compareTo` 语义：按 UTF-16 码元逐个比较。
    private static func compareCodeUnits(_ lhs: String, _ rhs: String) -> Int {
        if lhs == rhs { return 0 }
        return lhs.utf16.lexicographicallyPrecedes(rhs.utf16) ? -1 : 1
    }
}

// MARK: - 剧集统计查询

/// 首页 / 海报墙需要的剧集聚合查询。
public struct LibraryEpisodeStats: Sendable {
    private let db: SQLiteDatabase

    public init(appDatabase: AppDatabase) {
        self.db = appDatabase.db
    }

    /// 每部剧「去重后的集数」（同一季同一集的多个文件只算一集）。
    ///
    /// 同时对应 Flutter 的 `EpisodeRepository.countByShow`（海报角标「共 N 集」）
    /// 与 `MediaRepository._distinctEpisodeCount`（同剧去重时的择优依据）。
    public func distinctEpisodeCounts() async throws -> [String: Int] {
        let rows = try await db.query(
            """
            SELECT show_id, COUNT(*) AS episode_count FROM (
                SELECT DISTINCT show_id, season_number, episode_number FROM episodes
            ) GROUP BY show_id;
            """
        )
        var counts: [String: Int] = [:]
        counts.reserveCapacity(rows.count)
        for row in rows {
            counts[row.string("show_id")] = row.int("episode_count")
        }
        return counts
    }
}
