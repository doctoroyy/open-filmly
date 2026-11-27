import Foundation

// MARK: - 季分组

/// 详情页的季分组（对应 Flutter `Season`，仅作展示容器，不落库）。
public struct MediaDetailSeason: Identifiable, Equatable, Sendable {
    public let number: Int
    public let episodes: [Episode]

    public var id: Int { number }

    public init(number: Int, episodes: [Episode]) {
        self.number = number
        self.episodes = episodes
    }
}

// MARK: - 详情页纯函数（分组 / 推荐 / 路径 / 图片地址 / 文案）

/// 详情页用到的纯函数集合，逐条移植自 Flutter：
/// `EpisodeRepository.getByShow*`、`relatedMediaProvider`、`MediaDetailPage._displaySourcePath`、
/// `FilmlyImageCache.networkUrl`、`resolveEpisodeStillCandidates`、`formatRating`、`_localizeGenreName`。
public enum MediaDetailLibrary {
    // MARK: 剧集去重与分组

    /// 同一季同一集存在多行（旧版本生成的占位行、macOS `._` 伴生文件、同文件的多来源副本）时，
    /// 只保留「质量分」最高的一行，再按季、集升序排列。
    public static func deduplicatedEpisodes(_ rows: [Episode]) -> [Episode] {
        struct Key: Hashable {
            let season: Int
            let episode: Int
        }
        var order: [Key] = []
        var unique: [Key: Episode] = [:]
        for row in rows {
            let key = Key(season: row.seasonNumber, episode: row.episodeNumber)
            if let current = unique[key] {
                if episodeQuality(row) > episodeQuality(current) { unique[key] = row }
            } else {
                unique[key] = row
                order.append(key)
            }
        }
        return order.compactMap { unique[$0] }.sorted { lhs, rhs in
            if lhs.seasonNumber != rhs.seasonNumber { return lhs.seasonNumber < rhs.seasonNumber }
            return lhs.episodeNumber < rhs.episodeNumber
        }
    }

    /// 把去重后的剧集按季分组，季号升序。
    public static func groupedSeasons(_ rows: [Episode]) -> [MediaDetailSeason] {
        var order: [Int] = []
        var map: [Int: [Episode]] = [:]
        for episode in deduplicatedEpisodes(rows) {
            if map[episode.seasonNumber] == nil { order.append(episode.seasonNumber) }
            map[episode.seasonNumber, default: []].append(episode)
        }
        return order.sorted().map { MediaDetailSeason(number: $0, episodes: map[$0] ?? []) }
    }

    private static let playableExtensions: Set<String> = [
        "mp4", "mkv", "avi", "mov", "m4v", "wmv", "flv", "webm", "ts", "m2ts",
    ]

    /// 真实可播放文件优先于过期的占位行与 AppleDouble 伴生文件。
    public static func episodeQuality(_ episode: Episode) -> Int {
        let path = episode.path
        let full = episode.fullPath ?? ""
        let source = full.isEmpty ? path : full
        let name = posixBasename(source)
        if name.hasPrefix(".") { return -100 }
        if path.hasPrefix("tv:") || full.hasPrefix("tv:") { return -50 }

        var score = 0
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let ext = name[name.index(after: dot)...].lowercased()
            if playableExtensions.contains(ext) { score += 20 }
        }
        if path.hasPrefix("smb://") || path.hasPrefix("/") { score += 5 }
        if !full.isEmpty { score += 2 }
        return score
    }

    // MARK: 相关推荐

    /// 基于当前作品的类型与题材，从本地库挑选最多 10 部相关作品。
    ///
    /// - Parameter candidates: 与当前作品同类型、已做同剧去重并按评分倒序排好的候选列表
    ///   （等价 `MediaRepository.browse(type:, sort: .rating)`）。
    public static func relatedMedia(for current: Media, candidates: [Media]) -> [Media] {
        let currentGenres = Set(
            current.genres
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )

        struct Scored {
            let media: Media
            let overlap: Int
            let rating: Double
            let hasPoster: Bool
            let index: Int
        }
        var scored: [Scored] = []
        for item in candidates {
            if item.id == current.id { continue }
            if let currentTmdb = current.tmdbId, item.tmdbId == currentTmdb { continue }

            var overlap = 0
            if !currentGenres.isEmpty {
                for genre in item.genres
                where currentGenres.contains(genre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                    overlap += 1
                }
            }
            let hasPoster = item.posterPath?.isEmpty == false
            let hasMetadata = item.tmdbId != nil || hasPoster
            if overlap == 0 && !currentGenres.isEmpty && !hasMetadata { continue }

            let rating = Double((item.rating ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            scored.append(
                Scored(media: item, overlap: overlap, rating: rating, hasPoster: hasPoster, index: scored.count)
            )
        }

        scored.sort { lhs, rhs in
            if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
            if lhs.hasPoster != rhs.hasPoster { return lhs.hasPoster }
            if lhs.rating != rhs.rating { return lhs.rating > rhs.rating }
            return lhs.index < rhs.index
        }

        if !currentGenres.isEmpty, scored.contains(where: { $0.overlap > 0 }) {
            return scored.filter { $0.overlap > 0 }.prefix(10).map(\.media)
        }
        return scored.prefix(10).map(\.media)
    }

    // MARK: 片源路径

    /// 详情页展示的片源路径。
    ///
    /// 剧集优先展示从分集文件反推出的「整部剧目录」（如 `//wd/电视剧/异星灾变.第1季`），
    /// 而不是媒体库分类目录或单集容器目录；多目录的剧取最长公共父目录。
    public static func displaySourcePath(media: Media, seasons: [MediaDetailSeason]) -> String {
        let fallback = (media.fullPath?.isEmpty == false) ? (media.fullPath ?? media.path) : media.path
        guard media.type == .tv else { return normalizeDisplayPath(fallback) }

        var roots: [String] = []
        for season in seasons {
            for episode in season.episodes {
                let raw = (episode.fullPath?.isEmpty == false) ? (episode.fullPath ?? episode.path) : episode.path
                let root = showPackRoot(fromEpisodePath: raw)
                if !root.isEmpty, !roots.contains(root) { roots.append(root) }
            }
        }

        if roots.isEmpty {
            let fromFallback = showPackRoot(fromEpisodePath: fallback)
            return normalizeDisplayPath(fromFallback.isEmpty ? fallback : fromFallback)
        }
        if roots.count == 1 { return normalizeDisplayPath(roots[0]) }
        return normalizeDisplayPath(commonDirectoryPrefix(roots))
    }

    private static let videoFileRegex = try! NSRegularExpression(
        pattern: #"\.(mkv|mp4|avi|mov|m4v|ts|m2ts|wmv|flv|webm)$"#,
        options: [.caseInsensitive]
    )
    private static let seasonEpisodeContainerRegex = try! NSRegularExpression(
        pattern: #"^s\d{1,2}e\d{1,2}$"#,
        options: [.caseInsensitive]
    )
    private static let seasonContainerRegex = try! NSRegularExpression(
        pattern: #"^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百零〇两\d]+季)$"#,
        options: [.caseInsensitive]
    )
    private static let mixedSeasonContainerRegex = try! NSRegularExpression(
        pattern: #"^s\d{1,2}[\s._\-]+第[一二三四五六七八九十百零〇两\d]+季$"#,
        options: [.caseInsensitive]
    )

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 从分集文件 / 目录向上走，跳过纯季 / 集容器（`S01`、`S01E10`、`第一季`），
    /// 停在整部剧目录（`异星灾变.第1季` 这类带季后缀的目录本身就是剧目录）。
    static func showPackRoot(fromEpisodePath raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        if path.isEmpty { return "" }

        let base = posixBasename(path)
        if TitleCleanup.isVideoPath(base) || (base.contains(".") && matches(videoFileRegex, base)) {
            path = posixDirname(path)
        }

        for _ in 0..<6 {
            guard isPureSeasonOrEpisodeContainer(posixBasename(path)) else { break }
            let parent = posixDirname(path)
            if parent.isEmpty || parent == path || parent == "." { break }
            path = parent
        }
        return path
    }

    static func isPureSeasonOrEpisodeContainer(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        return matches(seasonEpisodeContainerRegex, trimmed)
            || matches(seasonContainerRegex, trimmed)
            || matches(mixedSeasonContainerRegex, trimmed)
    }

    static func normalizeDisplayPath(_ path: String) -> String {
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\", with: "/")
        if value.isEmpty { return value }
        if value.hasPrefix("//") {
            let rest = String(value.dropFirst(2))
                .replacingOccurrences(of: #"/+"#, with: "/", options: .regularExpression)
            return "//\(rest)"
        }
        return value.replacingOccurrences(of: #"/+"#, with: "/", options: .regularExpression)
    }

    static func commonDirectoryPrefix(_ dirs: [String]) -> String {
        guard let sample = dirs.first else { return "" }
        if dirs.count == 1 { return sample }
        let split = dirs.map { $0.split(separator: "/", omittingEmptySubsequences: true).map(String.init) }
        let first = split[0]
        var count = first.count
        for parts in split.dropFirst() {
            var index = 0
            while index < count, index < parts.count, parts[index] == first[index] { index += 1 }
            count = index
            if count == 0 { break }
        }
        if count == 0 { return sample }
        let joined = first.prefix(count).joined(separator: "/")
        if sample.hasPrefix("//") { return "//\(joined)" }
        if sample.hasPrefix("/") { return "/\(joined)" }
        return joined
    }

    /// POSIX 风格 `basename`（同时适用于绝对路径与 `wd-downloads/...` 这类 SMB / WebDAV 相对路径）。
    static func posixBasename(_ path: String) -> String {
        var end = path.endIndex
        while end > path.startIndex, path[path.index(before: end)] == "/" { end = path.index(before: end) }
        let trimmed = path[..<end]
        if let slash = trimmed.lastIndex(of: "/") {
            return String(trimmed[trimmed.index(after: slash)...])
        }
        return String(trimmed)
    }

    /// POSIX 风格 `dirname`：无父目录时返回 `"."`，根目录返回 `"/"`。
    static func posixDirname(_ path: String) -> String {
        var end = path.endIndex
        while end > path.startIndex, path[path.index(before: end)] == "/" { end = path.index(before: end) }
        let trimmed = path[..<end]
        if trimmed.isEmpty { return path.isEmpty ? "." : "/" }
        guard let slash = trimmed.lastIndex(of: "/") else { return "." }
        var parentEnd = slash
        // `//share/x` 的父目录是 `//share`，保留 UNC 风格的双斜杠前缀。
        while parentEnd > trimmed.startIndex, trimmed[trimmed.index(before: parentEnd)] == "/" {
            parentEnd = trimmed.index(before: parentEnd)
        }
        let parent = trimmed[..<parentEnd]
        if parent.isEmpty { return String(trimmed[...slash]) }
        return String(parent)
    }

    // MARK: 图片地址

    /// 把库里存的海报 / 背景路径（完整 URL、本地文件路径或 TMDB 相对路径 `/abc.jpg`）解析为网络地址；
    /// 本地路径或空串返回 `nil`。
    ///
    /// 配置了自定义 TMDB 图片镜像时，TMDB 相对路径拼到镜像基址上，
    /// 历史库里已存的 `https://image.tmdb.org/t/p/...` 也会被改写到镜像基址。
    public static func networkImageUrl(_ path: String?, size: String = "w500", imageBaseUrl: String = "") -> String? {
        let value = (path ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        let custom = normalizedCustomImageBase(imageBaseUrl)

        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            guard let custom else { return value }
            for prefix in ["https://image.tmdb.org/t/p", "http://image.tmdb.org/t/p"]
            where value.hasPrefix("\(prefix)/") {
                return custom + value.dropFirst(prefix.count)
            }
            return value
        }
        // 只有单段的 `/abc123.jpg` 才是 TMDB 相对路径；多段绝对路径是本地文件。
        if value.hasPrefix("/"), value.count > 1, !value.dropFirst().contains("/") {
            return "\(custom ?? TmdbMetadataService.defaultImageBaseUrl)/\(size)\(value)"
        }
        return nil
    }

    private static func normalizedCustomImageBase(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return trimmed.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
    }

    /// 从 `details` JSON 里取 TMDB 原始 `backdrop_path`（兼容驼峰写法）。
    public static func backdropPath(fromDetailsJson detailsJson: String?) -> String? {
        guard let detailsJson, !detailsJson.isEmpty,
              let data = detailsJson.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let raw = ((object["backdrop_path"] ?? object["backdropPath"]) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty, raw != "null" else { return nil }
        return raw
    }

    /// 分集剧照的多级网络回退链：单集剧照 → 剧集横幅 → 剧集海报，自动去重。
    public static func episodeStillCandidates(stillUrl: String?, show: Media, imageBaseUrl: String = "") -> [String] {
        var candidates: [String] = []
        func add(_ url: String?) {
            guard let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
                  !candidates.contains(trimmed) else { return }
            candidates.append(trimmed)
        }
        add(networkImageUrl(stillUrl, size: "w500", imageBaseUrl: imageBaseUrl))
        let showBackdrop = show.backdropPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawBackdrop = showBackdrop.isEmpty ? backdropPath(fromDetailsJson: show.detailsJson) : show.backdropPath
        add(networkImageUrl(rawBackdrop, size: "w780", imageBaseUrl: imageBaseUrl))
        add(networkImageUrl(show.posterPath, size: "w500", imageBaseUrl: imageBaseUrl))
        return candidates
    }

    // MARK: 文案

    /// 旧库里可能存着 `8.381`，界面统一显示一位小数 `8.4`。
    public static func formatRating(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let number = Double(raw), number.isFinite else { return raw }
        return String(format: "%.1f", number)
    }

    /// 把 TMDB 返回的英文 / 混合类型标签统一映射为简体中文。
    public static func localizeGenreName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "sci-fi & fantasy", "science fiction & fantasy": return "科幻奇幻"
        case "action & adventure": return "动作冒险"
        case "war & politics": return "战争政治"
        case "science fiction", "sci-fi": return "科幻"
        case "action": return "动作"
        case "adventure": return "冒险"
        case "animation": return "动画"
        case "comedy": return "喜剧"
        case "crime": return "犯罪"
        case "documentary": return "纪录"
        case "drama": return "剧情"
        case "family": return "家庭"
        case "fantasy": return "奇幻"
        case "history": return "历史"
        case "horror": return "恐怖"
        case "kids": return "儿童"
        case "music": return "音乐"
        case "mystery": return "悬疑"
        case "news": return "新闻"
        case "reality": return "真人秀"
        case "romance": return "爱情"
        case "soap": return "肥皂剧"
        case "talk": return "脱口秀"
        case "thriller": return "惊悚"
        case "tv movie": return "电视电影"
        case "war": return "战争"
        case "western": return "西部"
        default: return trimmed
        }
    }
}

// MARK: - TMDB 持久化缓存（config 表，TTL 30 天）

/// 与 Flutter 版共用的缓存时间戳编解码：
/// 写入沿用 Dart `DateTime.toIso8601String()` 的本地无时区格式，读取兼容带 / 不带时区两种写法。
enum TmdbCacheTimestamp {
    static func encode(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        return formatter.string(from: date) + "000"
    }

    static func decode(_ raw: String?) -> Date? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: text) { return date }

        // Dart 本地时间：`2026-07-18T20:30:48.904577`（小数位数不定，也可能没有）。
        var body = text.replacingOccurrences(of: " ", with: "T")
        if let dot = body.firstIndex(where: { $0 == "." || $0 == "," }) { body = String(body[..<dot]) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: body) { return date }
        }
        return nil
    }
}

/// TMDB 演员表的持久化缓存记录。
public struct TmdbCachedCredits: Equatable, Sendable {
    public let cast: [TmdbCastMember]
    public let updatedAt: Date

    public init(cast: [TmdbCastMember], updatedAt: Date) {
        self.cast = cast
        self.updatedAt = updatedAt
    }

    public func isExpired(now: Date = Date(), ttl: TimeInterval = TmdbCreditsCacheService.defaultTTL) -> Bool {
        now.timeIntervalSince(updatedAt) >= ttl
    }
}

/// 演员数据持久化缓存（按 `tmdbId + type` 存进 `config` 表，键形如 `tmdb_credits:movie:242`）。
///
/// - 缓存未过期：直接秒出；
/// - 缓存已过期：先返回旧缓存，由调用方决定是否后台刷新；
/// - 没有 API Key 但本地有缓存：仍可离线展示；
/// - 请求失败且无缓存：向上抛出，供详情页显示「演员信息加载失败 · 重试」。
public final class TmdbCreditsCacheService: Sendable {
    public static let defaultTTL: TimeInterval = 30 * 24 * 60 * 60
    private static let keyPrefix = "tmdb_credits:"

    private let configRepository: ConfigRepository
    private let tmdbService: TmdbMetadataService
    public let ttl: TimeInterval

    public init(
        configRepository: ConfigRepository,
        tmdbService: TmdbMetadataService,
        ttl: TimeInterval = TmdbCreditsCacheService.defaultTTL
    ) {
        self.configRepository = configRepository
        self.tmdbService = tmdbService
        self.ttl = ttl
    }

    public static func cacheKey(tmdbId: Int, type: MediaType) -> String {
        "\(keyPrefix)\(type == .tv ? "tv" : "movie"):\(tmdbId)"
    }

    /// 读取本地缓存（无论是否过期都返回）。
    public func readCache(tmdbId: Int, type: MediaType) async -> TmdbCachedCredits? {
        guard let raw = try? await configRepository.getString(key: Self.cacheKey(tmdbId: tmdbId, type: type)),
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updatedAt = TmdbCacheTimestamp.decode(object["updatedAt"] as? String),
              let castRaw = object["cast"] as? [Any] else { return nil }

        let cast = castRaw.compactMap { $0 as? [String: Any] }.map { item -> TmdbCastMember in
            let profile = (item["profileUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return TmdbCastMember(
                name: (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                character: (item["character"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                profileUrl: (profile?.isEmpty ?? true) ? nil : profile
            )
        }.filter { !$0.name.isEmpty }
        return TmdbCachedCredits(cast: cast, updatedAt: updatedAt)
    }

    public func writeCache(tmdbId: Int, type: MediaType, cast: [TmdbCastMember], updatedAt: Date = Date()) async {
        let payload: [String: Any] = [
            "updatedAt": TmdbCacheTimestamp.encode(updatedAt),
            "cast": cast.map { member -> [String: Any] in
                [
                    "name": member.name,
                    "character": member.character,
                    "profileUrl": member.profileUrl.map { $0 as Any } ?? NSNull(),
                ]
            },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        try? await configRepository.setString(key: Self.cacheKey(tmdbId: tmdbId, type: type), value: json)
    }

    /// 从 TMDB 拉取最新演员表并写入缓存（结果为空时不覆盖已有缓存）。
    /// 网络错误或 HTTP 非 200 时抛出 [TmdbCreditsFetchException]。
    public func fetchAndCache(
        tmdbId: Int,
        type: MediaType,
        apiKey: String,
        limit: Int = 12,
        profileImageSize: String = "w185"
    ) async throws -> [TmdbCastMember] {
        let fresh = try await tmdbService.fetchCreditsForDetail(
            tmdbId: tmdbId,
            type: type,
            apiKey: apiKey,
            limit: limit,
            profileImageSize: profileImageSize
        )
        if !fresh.isEmpty {
            await writeCache(tmdbId: tmdbId, type: type, cast: fresh)
        }
        return fresh
    }

    public func isExpired(_ entry: TmdbCachedCredits, now: Date = Date()) -> Bool {
        entry.isExpired(now: now, ttl: ttl)
    }
}

/// TMDB 整季分集元数据的持久化缓存记录。
public struct TmdbCachedSeason: Equatable, Sendable {
    public let episodes: [Int: TmdbEpisodeDetails]
    public let updatedAt: Date

    public init(episodes: [Int: TmdbEpisodeDetails], updatedAt: Date) {
        self.episodes = episodes
        self.updatedAt = updatedAt
    }

    public func isExpired(now: Date = Date(), ttl: TimeInterval = TmdbSeasonCacheService.defaultTTL) -> Bool {
        now.timeIntervalSince(updatedAt) >= ttl
    }
}

/// 整季分集元数据持久化缓存（按 `tmdbId + 季号` 存进 `config` 表，键形如 `tmdb_season:66732:1`）。
///
/// 每季只发一次 `GET /tv/{id}/season/{s}`，取代按集逐个并发请求。
public final class TmdbSeasonCacheService: Sendable {
    public static let defaultTTL: TimeInterval = 30 * 24 * 60 * 60
    private static let keyPrefix = "tmdb_season:"

    private let configRepository: ConfigRepository
    private let tmdbService: TmdbMetadataService
    public let ttl: TimeInterval

    public init(
        configRepository: ConfigRepository,
        tmdbService: TmdbMetadataService,
        ttl: TimeInterval = TmdbSeasonCacheService.defaultTTL
    ) {
        self.configRepository = configRepository
        self.tmdbService = tmdbService
        self.ttl = ttl
    }

    public static func cacheKey(tmdbId: Int, seasonNumber: Int) -> String {
        "\(keyPrefix)\(tmdbId):\(seasonNumber)"
    }

    /// 读取本地缓存（无论是否过期都返回）。
    public func readCache(tmdbId: Int, seasonNumber: Int) async -> TmdbCachedSeason? {
        let key = Self.cacheKey(tmdbId: tmdbId, seasonNumber: seasonNumber)
        guard let raw = try? await configRepository.getString(key: key),
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let updatedAt = TmdbCacheTimestamp.decode(object["updatedAt"] as? String),
              let episodesRaw = object["episodes"] as? [String: Any] else { return nil }

        var episodes: [Int: TmdbEpisodeDetails] = [:]
        for (rawNumber, value) in episodesRaw {
            guard let number = Int(rawNumber), let item = value as? [String: Any] else { continue }
            let still = (item["stillUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rating: String?
            if let text = item["rating"] as? String {
                rating = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let number = item["rating"] as? NSNumber {
                rating = number.stringValue
            } else {
                rating = nil
            }
            episodes[number] = TmdbEpisodeDetails(
                name: item["name"] as? String ?? "",
                overview: item["overview"] as? String ?? "",
                stillUrl: (still?.isEmpty ?? true) ? nil : still,
                airDate: item["airDate"] as? String ?? "",
                rating: (rating?.isEmpty ?? true) ? nil : rating
            )
        }
        return TmdbCachedSeason(episodes: episodes, updatedAt: updatedAt)
    }

    public func writeCache(
        tmdbId: Int,
        seasonNumber: Int,
        episodes: [Int: TmdbEpisodeDetails],
        updatedAt: Date = Date()
    ) async {
        var encoded: [String: Any] = [:]
        for (number, details) in episodes {
            encoded[String(number)] = [
                "name": details.name,
                "overview": details.overview,
                "stillUrl": details.stillUrl.map { $0 as Any } ?? NSNull(),
                "airDate": details.airDate,
                "rating": details.rating.map { $0 as Any } ?? NSNull(),
            ] as [String: Any]
        }
        let payload: [String: Any] = [
            "updatedAt": TmdbCacheTimestamp.encode(updatedAt),
            "episodes": encoded,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        try? await configRepository.setString(
            key: Self.cacheKey(tmdbId: tmdbId, seasonNumber: seasonNumber),
            value: json
        )
    }

    /// 从 TMDB 按季批量拉取分集数据并写入缓存（结果为空时不覆盖已有缓存）。
    public func fetchAndCache(tmdbId: Int, seasonNumber: Int, apiKey: String) async throws -> [Int: TmdbEpisodeDetails] {
        let fresh = try await tmdbService.fetchSeasonEpisodes(tvId: tmdbId, seasonNumber: seasonNumber, apiKey: apiKey)
        if !fresh.isEmpty {
            await writeCache(tmdbId: tmdbId, seasonNumber: seasonNumber, episodes: fresh)
        }
        return fresh
    }

    public func isExpired(_ entry: TmdbCachedSeason, now: Date = Date()) -> Bool {
        entry.isExpired(now: now, ttl: ttl)
    }
}

// MARK: - 手动修正匹配

/// 详情页「修正影片匹配」的落库逻辑，移植自 Flutter
/// `LibraryMetadataSyncService.manualMatch` 与 `MediaRepository.consolidateTvShow`。
public final class MediaDetailMetadataSync: Sendable {
    private let appDatabase: AppDatabase
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository
    private let tmdbService: TmdbMetadataService

    public init(appDatabase: AppDatabase, tmdbService: TmdbMetadataService) {
        self.appDatabase = appDatabase
        self.mediaRepository = MediaRepository(appDatabase: appDatabase)
        self.episodeRepository = EpisodeRepository(appDatabase: appDatabase)
        self.tmdbService = tmdbService
    }

    /// 用给定的 TMDB ID 与类型拉取详情并重置作品元数据，同时按需补偿或清理剧集。
    /// 作品不存在或 TMDB 无此条目时返回 `false`；网络异常向上抛出。
    public func manualMatch(mediaId: String, tmdbId: Int, type: MediaType, apiKey: String) async throws -> Bool {
        guard let media = try await mediaRepository.findById(mediaId) else { return false }
        guard let payload = try await tmdbService.fetchManualMatchPayload(
            for: media,
            tmdbId: tmdbId,
            type: type,
            apiKey: apiKey
        ) else { return false }

        let path = media.fullPath ?? media.path
        let updated = Media.fromStored(
            id: media.id,
            title: payload.title,
            year: payload.year,
            type: payload.type.rawValue,
            path: media.path,
            fullPath: media.fullPath,
            posterPath: payload.posterPath ?? media.posterPath,
            rating: payload.rating ?? media.rating,
            details: payload.detailsJson,
            fileHash: media.fileHash,
            dateAdded: media.dateAdded,
            lastUpdated: FilmlyDateCoding.libraryString(from: Date()),
            isFavorite: media.isFavorite
        )
        try await mediaRepository.upsertMedia(updated)

        // 预热海报磁盘缓存（不阻塞匹配流程）。
        if let poster = MediaDetailLibrary.networkImageUrl(
            payload.posterPath,
            imageBaseUrl: tmdbService.imageBaseUrl
        ), let url = URL(string: poster) {
            Task.detached(priority: .utility) {
                await FilmlyImageCache.shared.prefetch(urls: [url])
            }
        }

        // 手动匹配到同一个 TMDB 剧集后，把同源里被拆散的各季合并到这一条上。
        if payload.type == .tv {
            _ = try await consolidateTvShow(updated)
        }

        if payload.type == .tv {
            let entry = MediaLibraryEntryFactory.fromLocalPath(path)
            if let parsed = entry.episode {
                let episode = Episode(
                    id: "\(updated.id)_s\(parsed.seasonNumber)e\(parsed.episodeNumber)",
                    showId: updated.id,
                    seasonNumber: parsed.seasonNumber,
                    episodeNumber: parsed.episodeNumber,
                    title: parsed.title,
                    path: parsed.path,
                    fullPath: parsed.fullPath,
                    dateAdded: parsed.dateAdded
                )
                try await episodeRepository.upsertEpisode(episode)
            } else if try await episodeRepository.fetchEpisodes(showId: updated.id).isEmpty {
                // 原条目没有任何分集信息时补一个默认的 S01E01，保证用户能直接播放。
                // （Flutter 版无条件补这一集，已有真实剧集的剧会多出一条指向目录的占位行；这里只在确实没有剧集时才补。）
                try await episodeRepository.upsertEpisode(
                    Episode(
                        id: "\(updated.id)_s1e1",
                        showId: updated.id,
                        seasonNumber: 1,
                        episodeNumber: 1,
                        title: updated.title,
                        path: updated.path,
                        fullPath: updated.fullPath,
                        dateAdded: TmdbCacheTimestamp.encode(Date())
                    )
                )
            }
        } else if payload.type == .movie {
            // 改判为电影后清掉关联的全部剧集。
            try await episodeRepository.deleteEpisodes(showId: updated.id)
        }
        return true
    }

    /// 把同一来源下「片名归一化后相同」或「TMDB id 相同」的其他剧集行并入 `canonical`：
    /// 剧集保留各自的物理路径但改挂到同一部剧上，多余的剧集行被删除。返回被合并掉的行数。
    @discardableResult
    public func consolidateTvShow(_ canonical: Media) async throws -> Int {
        guard canonical.type == .tv else { return 0 }
        let allShows = try await mediaRepository.fetchAllMedia().filter { $0.type == .tv }
        let canonicalScope = Self.sourceScope(canonical)
        let canonicalTitle = Self.normalizedShowTitle(canonical.title)
        let duplicates = allShows.filter { item in
            if item.id == canonical.id { return false }
            if Self.sourceScope(item) != canonicalScope { return false }
            if !canonicalTitle.isEmpty, Self.normalizedShowTitle(item.title) == canonicalTitle { return true }
            if let tmdbId = canonical.tmdbId, item.tmdbId == tmdbId { return true }
            return false
        }
        if duplicates.isEmpty { return 0 }

        // 保留 canonical 的 id（调用方持有它），元数据取这一组里质量最高的那一行。
        let candidates = ([canonical] + duplicates).sorted { lhs, rhs in
            let lhsQuality = Self.metadataQuality(lhs)
            let rhsQuality = Self.metadataQuality(rhs)
            if lhsQuality != rhsQuality { return lhsQuality > rhsQuality }
            let lhsWeak = Self.isWeakShowTitle(lhs.title)
            let rhsWeak = Self.isWeakShowTitle(rhs.title)
            if lhsWeak != rhsWeak { return !lhsWeak }
            return lhs.id.utf16.lexicographicallyPrecedes(rhs.id.utf16)
        }
        let donor = candidates[0]
        let merged = Media.fromStored(
            id: canonical.id,
            title: Self.isWeakShowTitle(donor.title) ? canonical.title : donor.title,
            year: donor.year.isEmpty ? canonical.year : donor.year,
            type: canonical.type.rawValue,
            path: canonical.path,
            fullPath: canonical.fullPath,
            posterPath: donor.posterPath ?? canonical.posterPath,
            rating: donor.rating ?? canonical.rating,
            details: Self.mergeDetails(donor: donor.detailsJson, canonicalSource: canonical.detailsJson),
            fileHash: donor.fileHash ?? canonical.fileHash,
            dateAdded: donor.dateAdded.isEmpty ? canonical.dateAdded : donor.dateAdded,
            lastUpdated: FilmlyDateCoding.libraryString(from: Date()),
            isFavorite: canonical.isFavorite || duplicates.contains(where: \.isFavorite)
        )
        try await mediaRepository.upsertMedia(merged)

        for duplicate in duplicates {
            _ = try await appDatabase.db.execute(
                "UPDATE episodes SET show_id = ? WHERE show_id = ?;",
                arguments: [.text(canonical.id), .text(duplicate.id)]
            )
            try await mediaRepository.deleteMedia(id: duplicate.id)
        }
        return duplicates.count
    }

    // MARK: 合并判定辅助

    private static let bareSeasonTitleRegex = try! NSRegularExpression(
        pattern: #"^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$"#,
        options: [.caseInsensitive]
    )
    private static let trailingSeasonTitleRegex = try! NSRegularExpression(
        pattern: #"(?:^|[\s._\-])(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$"#,
        options: [.caseInsensitive]
    )

    static func isWeakShowTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return bareSeasonTitleRegex.firstMatch(in: trimmed, range: range) != nil
            || trailingSeasonTitleRegex.firstMatch(in: trimmed, range: range) != nil
    }

    /// 归一化剧名：去掉结尾的季标记，使 "Game Of Thrones S01" 与 "Game Of Thrones S05" 能合并。
    static func normalizedShowTitle(_ title: String) -> String {
        let lowered = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stripped = lowered.replacingOccurrences(
            of: #"[\s._\-]*(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)\s*$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return stripped.replacingOccurrences(
            of: #"[^\x{4e00}-\x{9fff}\x{3400}-\x{4dbf}a-z0-9]+"#,
            with: "",
            options: .regularExpression
        )
    }

    static func sourceScope(_ media: Media) -> String {
        guard let raw = media.detailsJson, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = object["source"] as? [String: Any] else { return "local" }
        func text(_ key: String) -> String {
            if let string = source[key] as? String { return string }
            if let number = source[key] as? NSNumber { return number.stringValue }
            return ""
        }
        let kind = source["kind"] == nil ? "local" : text("kind")
        switch kind {
        case "smb": return "smb|\(text("host").lowercased())|\(text("share").lowercased())"
        case "webdav":
            return "webdav|\(text("base").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        case "emby":
            return "emby|\(text("base").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        default: return kind
        }
    }

    static func metadataQuality(_ media: Media) -> Int {
        var score = 0
        if media.tmdbId != nil { score += 100 }
        if media.posterPath?.isEmpty == false { score += 30 }
        if media.rating?.isEmpty == false { score += 10 }
        if media.detailsJson?.isEmpty == false { score += 5 }
        if media.isFavorite { score += 2 }
        return score
    }

    static func mergeDetails(donor: String?, canonicalSource: String?) -> String? {
        func object(_ raw: String?) -> [String: Any]? {
            guard let raw, let data = raw.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        let donorMap = object(donor)
        let sourceMap = object(canonicalSource)
        if donorMap == nil && sourceMap == nil { return donor ?? canonicalSource }
        var merged = donorMap ?? [:]
        if let source = sourceMap?["source"], !(source is NSNull) { merged["source"] = source }
        guard let data = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else { return donor ?? canonicalSource }
        return json
    }
}
