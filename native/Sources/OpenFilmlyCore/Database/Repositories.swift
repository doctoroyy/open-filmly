import Foundation
import Security

// MARK: - 日期格式化辅助

/// 全局线程安全的 ISO-8601 日期格式化工具。
public enum FilmlyDateCoding {
    public static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func date(from string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = withFrac.date(from: string) {
            return parsed
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let parsed = standard.date(from: string) {
            return parsed
        }
        // 媒体库里与 Flutter 共用的格式：本地时间、不带时区（见 `LibraryTimestamps.swift`）。
        let millis = MediaLibraryBrowser.parseDateMillis(string)
        return millis == 0 ? nil : Date(timeIntervalSince1970: Double(millis) / 1000)
    }
}

// MARK: - 媒体条目仓储

/// 货架分类闭包类型（由上层注入 `LibraryShelfClassifier.classify`）。
public typealias ShelfClassifier = @Sendable (Media) -> LibraryShelf

/// `media` 表与 `media_fts` 全文索引的持久化仓储。
public final class MediaRepository: Sendable {
    private let db: SQLiteDatabase

    public init(appDatabase: AppDatabase) {
        self.db = appDatabase.db
    }

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    /// 新增或更新单条媒体记录，并同步刷新 `media_fts` 索引。
    public func upsertMedia(_ media: Media) async throws {
        try await upsertAllMedia([media])
    }

    /// 批量写入媒体记录并同步刷新 `media_fts` 索引。
    public func upsertAllMedia(_ items: [Media]) async throws {
        guard !items.isEmpty else { return }
        // 时间戳与 Flutter 版同一种格式（本地时间、无时区）；调用方传进来的旧式 UTC `Z` 值在落库前统一转换。
        let now = FilmlyDateCoding.libraryString(from: Date())

        try await db.inTransaction { tx in
            for item in items {
                let dateAdded = item.dateAdded.isEmpty
                    ? now : FilmlyDateCoding.normalizedLibraryTimestamp(item.dateAdded)
                let lastUpdated = item.lastUpdated.isEmpty
                    ? now : FilmlyDateCoding.normalizedLibraryTimestamp(item.lastUpdated)
                let details = Self.resolvedDetailsJson(for: item)

                try tx.execute(
                    """
                    INSERT INTO media (
                        id, title, year, type, path, full_path, poster_path,
                        rating, details, file_hash, date_added, last_updated, is_favorite
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        title = excluded.title,
                        year = excluded.year,
                        type = excluded.type,
                        path = excluded.path,
                        full_path = excluded.full_path,
                        poster_path = excluded.poster_path,
                        rating = excluded.rating,
                        details = excluded.details,
                        file_hash = excluded.file_hash,
                        last_updated = excluded.last_updated,
                        is_favorite = excluded.is_favorite;
                    """,
                    arguments: [
                        .text(item.id),
                        .text(item.title),
                        .text(item.year),
                        .text(item.type.rawValue),
                        .text(item.path),
                        item.fullPath.map(SQLiteValue.text) ?? .null,
                        item.posterPath.map(SQLiteValue.text) ?? .null,
                        item.rating.map(SQLiteValue.text) ?? .null,
                        details.map(SQLiteValue.text) ?? .null,
                        item.fileHash.map(SQLiteValue.text) ?? .null,
                        .text(dateAdded),
                        .text(lastUpdated),
                        .integer(item.isFavorite ? 1 : 0),
                    ]
                )

                try tx.execute("DELETE FROM media_fts WHERE id = ?;", arguments: [.text(item.id)])
                try tx.execute(
                    "INSERT INTO media_fts (id, title, year, details) VALUES (?, ?, ?, ?);",
                    arguments: [
                        .text(item.id),
                        .text(item.title),
                        .text(item.year),
                        .text(Self.buildFtsDetailsText(item: item, rawDetails: details)),
                    ]
                )
            }
        }
    }

    public func findById(_ id: String) async throws -> Media? {
        let rows = try await db.query(
            "SELECT * FROM media WHERE id = ? LIMIT 1;",
            arguments: [.text(id)]
        )
        return rows.first.map(Self.mapRow)
    }

    public func findByPath(_ path: String) async throws -> Media? {
        let rows = try await db.query(
            "SELECT * FROM media WHERE path = ? OR full_path = ? LIMIT 1;",
            arguments: [.text(path), .text(path)]
        )
        return rows.first.map(Self.mapRow)
    }

    public func fetchAllMedia() async throws -> [Media] {
        let rows = try await db.query(
            "SELECT * FROM media ORDER BY last_updated DESC, date_added DESC;"
        )
        return rows.map(Self.mapRow)
    }

    public func fetchFavorites() async throws -> [Media] {
        let rows = try await db.query(
            "SELECT * FROM media WHERE is_favorite = 1 ORDER BY last_updated DESC;"
        )
        return rows.map(Self.mapRow)
    }

    /// FTS5 全文搜索并辅以 LIKE 子串兜底，确保中文与部分年份匹配稳定命中。
    public func searchMedia(query: String, limit: Int = 50) async throws -> [Media] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var matchedById: [String: Media] = [:]
        var orderedIds: [String] = []

        if let ftsQuery = Self.buildFtsQuery(trimmed) {
            let ftsRows = try await db.query(
                """
                SELECT m.* FROM media m
                JOIN media_fts f ON m.id = f.id
                WHERE media_fts MATCH ?
                ORDER BY bm25(media_fts), m.last_updated DESC
                LIMIT ?;
                """,
                arguments: [.text(ftsQuery), .integer(Int64(max(1, limit)))]
            )
            for row in ftsRows {
                let media = Self.mapRow(row)
                if matchedById[media.id] == nil {
                    matchedById[media.id] = media
                    orderedIds.append(media.id)
                }
            }
        }

        if orderedIds.count < limit {
            let pattern = "%\(trimmed)%"
            let likeRows = try await db.query(
                """
                SELECT * FROM media
                WHERE title LIKE ? COLLATE NOCASE
                   OR year LIKE ? COLLATE NOCASE
                   OR details LIKE ? COLLATE NOCASE
                   OR path LIKE ? COLLATE NOCASE
                ORDER BY last_updated DESC
                LIMIT ?;
                """,
                arguments: [
                    .text(pattern),
                    .text(pattern),
                    .text(pattern),
                    .text(pattern),
                    .integer(Int64(max(1, limit))),
                ]
            )
            for row in likeRows {
                let media = Self.mapRow(row)
                if matchedById[media.id] == nil {
                    matchedById[media.id] = media
                    orderedIds.append(media.id)
                }
                if orderedIds.count >= limit { break }
            }
        }

        return orderedIds.compactMap { matchedById[$0] }
    }

    /// 综合条件过滤查询（支持类型、货架分类、收藏筛选、关键词检索与分页）。
    public func queryMedia(
        _ query: MediaLibraryQuery,
        shelfClassifier: ShelfClassifier? = nil
    ) async throws -> [Media] {
        let baseItems: [Media]
        let trimmedSearch = query.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            baseItems = try await searchMedia(query: trimmedSearch, limit: max(200, query.limit + query.offset))
        } else {
            baseItems = try await fetchAllMedia()
        }

        let filtered = baseItems.filter { media in
            if let filterType = query.type, media.type != filterType {
                return false
            }
            if query.favoritesOnly && !media.isFavorite {
                return false
            }
            if let targetShelf = query.shelf {
                let resolvedShelf: LibraryShelf
                if let classifier = shelfClassifier {
                    resolvedShelf = classifier(media)
                } else {
                    resolvedShelf = Self.fallbackShelf(for: media)
                }
                if resolvedShelf != targetShelf {
                    return false
                }
            }
            return true
        }

        let safeOffset = max(0, query.offset)
        guard safeOffset < filtered.count else { return [] }
        let safeEnd = min(filtered.count, safeOffset + max(0, query.limit))
        return Array(filtered[safeOffset..<safeEnd])
    }

    public func setFavorite(id: String, isFavorite: Bool) async throws {
        let now = FilmlyDateCoding.libraryString(from: Date())
        try await db.execute(
            "UPDATE media SET is_favorite = ?, last_updated = ? WHERE id = ?;",
            arguments: [.integer(isFavorite ? 1 : 0), .text(now), .text(id)]
        )
    }

    public func deleteMedia(id: String) async throws {
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM media_fts WHERE id = ?;", arguments: [.text(id)])
            try tx.execute("DELETE FROM media WHERE id = ?;", arguments: [.text(id)])
        }
    }

    public func deleteAllMedia() async throws {
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM episodes;")
            try tx.execute("DELETE FROM media_fts;")
            try tx.execute("DELETE FROM media;")
        }
    }

    public func countMedia() async throws -> Int {
        Int(try await db.scalarInt("SELECT COUNT(*) FROM media;"))
    }

    /// 全量重建 `media_fts` 全文检索索引。
    public func rebuildFtsIndex() async throws {
        let all = try await fetchAllMedia()
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM media_fts;")
            for item in all {
                let details = Self.resolvedDetailsJson(for: item)
                try tx.execute(
                    "INSERT INTO media_fts (id, title, year, details) VALUES (?, ?, ?, ?);",
                    arguments: [
                        .text(item.id),
                        .text(item.title),
                        .text(item.year),
                        .text(Self.buildFtsDetailsText(item: item, rawDetails: details)),
                    ]
                )
            }
        }
    }

    // MARK: 内部映射

    private static func mapRow(_ row: SQLiteRow) -> Media {
        Media.fromStored(
            id: row.string("id"),
            title: row.string("title"),
            year: row.string("year"),
            type: row.string("type"),
            path: row.string("path"),
            fullPath: row.optionalString("full_path"),
            posterPath: row.optionalString("poster_path"),
            rating: row.optionalString("rating"),
            details: row.optionalString("details"),
            fileHash: row.optionalString("file_hash"),
            dateAdded: row.string("date_added"),
            lastUpdated: row.string("last_updated"),
            isFavorite: row.bool("is_favorite")
        )
    }

    private static func resolvedDetailsJson(for media: Media) -> String? {
        if let raw = media.detailsJson, !raw.isEmpty {
            return raw
        }
        var dict: [String: Any] = [:]
        if let overview = media.overview, !overview.isEmpty { dict["overview"] = overview }
        if let backdrop = media.backdropPath, !backdrop.isEmpty { dict["backdropPath"] = backdrop }
        if let releaseDate = media.releaseDate, !releaseDate.isEmpty { dict["releaseDate"] = releaseDate }
        if !media.genres.isEmpty { dict["genres"] = media.genres }
        if let tmdbId = media.tmdbId { dict["tmdbId"] = tmdbId }
        guard !dict.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private static func buildFtsDetailsText(item: Media, rawDetails: String?) -> String {
        var parts: [String] = []
        if let overview = item.overview, !overview.isEmpty { parts.append(overview) }
        if !item.genres.isEmpty { parts.append(item.genres.joined(separator: " ")) }
        if let rawDetails, !rawDetails.isEmpty { parts.append(rawDetails) }
        return parts.joined(separator: " ")
    }

    private static func buildFtsQuery(_ raw: String) -> String? {
        let tokens = raw
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    private static func fallbackShelf(for media: Media) -> LibraryShelf {
        switch media.type {
        case .movie: return .movie
        case .tv: return .tv
        case .unknown: return .other
        }
    }
}

// MARK: - 剧集单集仓储

/// `episodes` 表持久化仓储。
public final class EpisodeRepository: Sendable {
    private let db: SQLiteDatabase

    public init(appDatabase: AppDatabase) {
        self.db = appDatabase.db
    }

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    public func upsertEpisode(_ episode: Episode) async throws {
        try await upsertEpisodes([episode])
    }

    public func upsertEpisodes(_ episodes: [Episode]) async throws {
        guard !episodes.isEmpty else { return }
        let now = FilmlyDateCoding.libraryString(from: Date())

        try await db.inTransaction { tx in
            for ep in episodes {
                let dateAdded = ep.dateAdded.isEmpty
                    ? now : FilmlyDateCoding.normalizedLibraryTimestamp(ep.dateAdded)
                try tx.execute(
                    """
                    INSERT INTO episodes (
                        id, show_id, season_number, episode_number, title, path, full_path, date_added
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        show_id = excluded.show_id,
                        season_number = excluded.season_number,
                        episode_number = excluded.episode_number,
                        title = excluded.title,
                        path = excluded.path,
                        full_path = excluded.full_path;
                    """,
                    arguments: [
                        .text(ep.id),
                        .text(ep.showId),
                        .integer(Int64(ep.seasonNumber)),
                        .integer(Int64(ep.episodeNumber)),
                        .text(ep.title),
                        .text(ep.path),
                        ep.fullPath.map(SQLiteValue.text) ?? .null,
                        .text(dateAdded),
                    ]
                )
            }
        }
    }

    public func fetchEpisodes(showId: String) async throws -> [Episode] {
        let rows = try await db.query(
            """
            SELECT * FROM episodes
            WHERE show_id = ?
            ORDER BY season_number ASC, episode_number ASC, title ASC;
            """,
            arguments: [.text(showId)]
        )
        return rows.map(Self.mapRow)
    }

    public func findById(_ id: String) async throws -> Episode? {
        let rows = try await db.query(
            "SELECT * FROM episodes WHERE id = ? LIMIT 1;",
            arguments: [.text(id)]
        )
        return rows.first.map(Self.mapRow)
    }

    public func findByPath(_ path: String) async throws -> Episode? {
        let rows = try await db.query(
            "SELECT * FROM episodes WHERE path = ? OR full_path = ? LIMIT 1;",
            arguments: [.text(path), .text(path)]
        )
        return rows.first.map(Self.mapRow)
    }

    public func deleteEpisodes(showId: String) async throws {
        try await db.execute("DELETE FROM episodes WHERE show_id = ?;", arguments: [.text(showId)])
    }

    public func deleteEpisode(id: String) async throws {
        try await db.execute("DELETE FROM episodes WHERE id = ?;", arguments: [.text(id)])
    }

    private static func mapRow(_ row: SQLiteRow) -> Episode {
        Episode(
            id: row.string("id"),
            showId: row.string("show_id"),
            seasonNumber: row.int("season_number"),
            episodeNumber: row.int("episode_number"),
            title: row.string("title"),
            path: row.string("path"),
            fullPath: row.optionalString("full_path"),
            dateAdded: row.string("date_added")
        )
    }
}

// MARK: - 配置仓储

/// `config` 键值配置仓储，兼容既有 Flutter 版 `app_config` JSON 协议。
public actor ConfigRepository {
    public static let appConfigKey = "app_config"

    private let db: SQLiteDatabase
    private var cachedAppConfig: AppConfig?

    public init(appDatabase: AppDatabase) {
        self.db = appDatabase.db
    }

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    public func getString(key: String) async throws -> String? {
        let rows = try await db.query(
            "SELECT value FROM config WHERE key = ? LIMIT 1;",
            arguments: [.text(key)]
        )
        return rows.first?.optionalString("value")
    }

    public func setString(key: String, value: String) async throws {
        try await db.execute(
            """
            INSERT INTO config (key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """,
            arguments: [.text(key), .text(value)]
        )
        if key == Self.appConfigKey {
            cachedAppConfig = nil
        }
    }

    public func remove(key: String) async throws {
        try await db.execute("DELETE FROM config WHERE key = ?;", arguments: [.text(key)])
        if key == Self.appConfigKey {
            cachedAppConfig = nil
        }
    }

    public func entriesWithPrefix(_ prefix: String) async throws -> [String: String] {
        let escaped = prefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let rows = try await db.query(
            "SELECT key, value FROM config WHERE key LIKE ? ESCAPE '\\';",
            arguments: [.text("\(escaped)%")]
        )
        var result: [String: String] = [:]
        for row in rows {
            result[row.string("key")] = row.string("value")
        }
        return result
    }

    public func removeWithPrefix(_ prefix: String) async throws {
        let escaped = prefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        try await db.execute(
            "DELETE FROM config WHERE key LIKE ? ESCAPE '\\';",
            arguments: [.text("\(escaped)%")]
        )
    }

    /// 读取并解析 `AppConfig`；当记录缺失或损坏时安全回退为默认配置。
    public func loadAppConfig() async throws -> AppConfig {
        if let cached = cachedAppConfig {
            return cached
        }
        guard let raw = try await getString(key: Self.appConfigKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            let defaults = AppConfig()
            cachedAppConfig = defaults
            return defaults
        }
        cachedAppConfig = decoded
        return decoded
    }

    /// 序列化并持久化 `AppConfig`。
    public func saveAppConfig(_ config: AppConfig) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(config)
        guard let json = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "ConfigRepository", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "AppConfig 编码为 UTF-8 字符串失败",
            ])
        }
        try await setString(key: Self.appConfigKey, value: json)
        cachedAppConfig = config
    }

    /// 以原子闭包形式更新配置并写回存储。
    @discardableResult
    public func updateAppConfig(_ transform: @Sendable (inout AppConfig) -> Void) async throws -> AppConfig {
        var current = try await loadAppConfig()
        transform(&current)
        try await saveAppConfig(current)
        return current
    }

    public func loadLlmSettings() async throws -> LlmSettings {
        try await loadAppConfig().effectiveLlmSettings
    }

    @discardableResult
    public func saveLlmSettings(_ settings: LlmSettings) async throws -> AppConfig {
        try await updateAppConfig { config in
            config.llm = settings
        }
    }
}

// MARK: - 播放进度仓储

/// 基于 `config` 表 `playback_progress:<mediaId>` 键的播放进度仓储，带内存缓存。
public actor PlaybackProgressRepository {
    public static let keyPrefix = "playback_progress:"

    private let db: SQLiteDatabase
    private var cache: [String: PlaybackProgress] = [:]
    private var hasLoaded = false

    public init(appDatabase: AppDatabase) {
        self.db = appDatabase.db
    }

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    private func ensureLoaded() async throws {
        guard !hasLoaded else { return }
        let rows = try await db.query(
            "SELECT key, value FROM config WHERE key LIKE ?;",
            arguments: [.text("\(Self.keyPrefix)%")]
        )
        let decoder = Self.makeDecoder()
        for row in rows {
            let key = row.string("key")
            let raw = row.string("value")
            guard key.hasPrefix(Self.keyPrefix),
                  let data = raw.data(using: .utf8) else {
                continue
            }
            let keyMediaId = String(key.dropFirst(Self.keyPrefix.count))
            let decoded = (try? decoder.decode(PlaybackProgress.self, from: data))
                ?? PlaybackProgress.decodeCompatible(mediaIdFromKey: keyMediaId, data: data)
            guard let progress = decoded else {
                continue
            }
            cache[progress.mediaId] = progress
        }
        hasLoaded = true
    }

    /// 根据实时播放位置记录进度；若不足最小保留阈值且未完播，则跳过写入。
    @discardableResult
    public func saveProgress(
        mediaId: String,
        positionMs: Int,
        durationMs: Int,
        completed: Bool = false,
        now: Date = Date()
    ) async throws -> PlaybackProgress? {
        try await ensureLoaded()
        guard let captured = PlaybackProgress.capture(
            mediaId: mediaId,
            positionMs: positionMs,
            durationMs: durationMs,
            completed: completed,
            now: now
        ) else {
            return nil
        }
        try await upsertProgress(captured)
        return captured
    }

    public func upsertProgress(_ progress: PlaybackProgress) async throws {
        try await ensureLoaded()
        // 与 Flutter `PlaybackProgress.toJson()` 同一种 JSON：本地时间的 `updatedAt`，`mediaId` 由键承载。
        let json = progress.flutterCompatibleJson()

        let key = "\(Self.keyPrefix)\(progress.mediaId)"
        try await db.execute(
            """
            INSERT INTO config (key, value) VALUES (?, ?)
            ON CONFLICT(key) DO UPDATE SET value = excluded.value;
            """,
            arguments: [.text(key), .text(json)]
        )
        cache[progress.mediaId] = progress
    }

    public func getProgress(mediaId: String) async throws -> PlaybackProgress? {
        try await ensureLoaded()
        return cache[mediaId]
    }

    public func getAllProgress() async throws -> [String: PlaybackProgress] {
        try await ensureLoaded()
        return cache
    }

    /// 单集的播放记录按 episode.id 存储。一次联表找出所属剧集，避免按剧逐次读库。
    func startedMediaIDs(_ progress: [String: PlaybackProgress]) async throws -> Set<String> {
        var ids = Set(progress.compactMap { key, point in point.completed || point.positionMs > 0 ? key : nil })
        guard !ids.isEmpty else { return ids }
        for (episodeID, showID) in try await progressEpisodeParents() where ids.contains(episodeID) {
            ids.insert(showID)
        }
        return ids
    }

    func progressEpisodeParents() async throws -> [String: String] {
        let rows = try await db.query(
            "SELECT e.id, e.show_id FROM episodes e JOIN config c ON c.key = ? || e.id",
            arguments: [.text(Self.keyPrefix)]
        )
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.string("id"), $0.string("show_id")) })
    }

    public func removeProgress(mediaId: String) async throws {
        try await ensureLoaded()
        try await db.execute(
            "DELETE FROM config WHERE key = ?;",
            arguments: [.text("\(Self.keyPrefix)\(mediaId)")]
        )
        cache.removeValue(forKey: mediaId)
    }

    public func clearAllProgress() async throws {
        try await db.execute(
            "DELETE FROM config WHERE key LIKE ?;",
            arguments: [.text("\(Self.keyPrefix)%")]
        )
        cache.removeAll()
        hasLoaded = true
    }

    /// 获取首页「继续观看」列表（过滤已完播与进度过短的条目，按最近观看时间倒序）。
    public func fetchContinueWatching(
        mediaRepository: MediaRepository,
        limit: Int = 20
    ) async throws -> [ContinueWatchingItem] {
        try await ensureLoaded()
        let sorted = cache.values
            .filter(\.shouldSurface)
            .sorted { $0.updatedAt > $1.updatedAt }

        var items: [ContinueWatchingItem] = []
        items.reserveCapacity(min(limit, sorted.count))
        for entry in sorted {
            if items.count >= limit { break }
            if let media = try await mediaRepository.findById(entry.mediaId) {
                items.append(ContinueWatchingItem(media: media, progress: entry))
            }
        }
        return items
    }

    /// 获取最近播放历史（包含已完播记录）。
    public func fetchRecentPlayed(
        mediaRepository: MediaRepository,
        limit: Int = 50
    ) async throws -> [ContinueWatchingItem] {
        try await ensureLoaded()
        let sorted = cache.values.sorted { $0.updatedAt > $1.updatedAt }
        var items: [ContinueWatchingItem] = []
        items.reserveCapacity(min(limit, sorted.count))
        for entry in sorted {
            if items.count >= limit { break }
            if let media = try await mediaRepository.findById(entry.mediaId) {
                items.append(ContinueWatchingItem(media: media, progress: entry))
            }
        }
        return items
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - 数据库备份、还原与 JSON 导出

/// 媒体库 JSON 可移植快照结构。
public struct LibraryExportBundle: Codable, Sendable {
    public var schemaVersion: Int
    public var exportedAt: Date
    public var media: [Media]
    public var episodes: [Episode]
    public var configEntries: [String: String]

    public init(
        schemaVersion: Int = AppDatabase.currentSchemaVersion,
        exportedAt: Date = Date(),
        media: [Media],
        episodes: [Episode],
        configEntries: [String: String]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.media = media
        self.episodes = episodes
        self.configEntries = configEntries
    }
}

/// 负责 SQLite 二进制备份还原与 JSON 快照导出/导入。
public struct DatabaseTransferService: Sendable {
    public let appDatabase: AppDatabase

    public init(appDatabase: AppDatabase) {
        self.appDatabase = appDatabase
    }

    /// 执行在线一致性快照备份到目标 SQLite 文件路径。
    public func exportSQLiteBackup(to path: String) async throws {
        try await appDatabase.db.backup(to: path)
    }

    /// 从指定 SQLite 备份文件还原当前数据库，并重新校验迁移；失败时自动回滚至安全快照。
    public func restoreSQLiteBackup(from path: String) async throws {
        let rollbackPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_rollback_\(UUID().uuidString).db")
            .path
        try await appDatabase.db.backup(to: rollbackPath)
        defer { try? FileManager.default.removeItem(atPath: rollbackPath) }

        do {
            try await appDatabase.db.restore(from: path)
            try await appDatabase.migrate()
        } catch {
            try? await appDatabase.db.restore(from: rollbackPath)
            throw error
        }
    }

    /// 导出完整 JSON 快照包（包含 `media`、`episodes` 与 `config`）。
    public func exportJsonBundle() async throws -> LibraryExportBundle {
        let mediaRepo = MediaRepository(appDatabase: appDatabase)
        let episodeRepo = EpisodeRepository(appDatabase: appDatabase)

        let media = try await mediaRepo.fetchAllMedia()
        var allEpisodes: [Episode] = []
        for item in media where item.type == .tv {
            let eps = try await episodeRepo.fetchEpisodes(showId: item.id)
            allEpisodes.append(contentsOf: eps)
        }

        let configRows = try await appDatabase.db.query("SELECT key, value FROM config;")
        var configMap: [String: String] = [:]
        for row in configRows {
            configMap[row.string("key")] = row.string("value")
        }

        return LibraryExportBundle(
            media: media,
            episodes: allEpisodes,
            configEntries: configMap
        )
    }

    /// 导入 JSON 快照包；可选是否在写入前清空现有媒体数据。
    public func importJsonBundle(_ bundle: LibraryExportBundle, replaceExisting: Bool = false) async throws {
        let mediaRepo = MediaRepository(appDatabase: appDatabase)
        let episodeRepo = EpisodeRepository(appDatabase: appDatabase)
        let configRepo = ConfigRepository(appDatabase: appDatabase)

        if replaceExisting {
            try await mediaRepo.deleteAllMedia()
        }
        try await mediaRepo.upsertAllMedia(bundle.media)
        try await episodeRepo.upsertEpisodes(bundle.episodes)
        for (key, value) in bundle.configEntries {
            try await configRepo.setString(key: key, value: value)
        }
    }
}

// MARK: - 凭证安全存储（Keychain + 可测抽象）

/// 安全凭证存储协议，便于在生产环境使用系统 Keychain，在测试中使用内存替换实现。
public protocol SecretStore: Sendable {
    func setSecret(_ value: String, forAccount account: String) async throws
    func getSecret(forAccount account: String) async throws -> String?
    func deleteSecret(forAccount account: String) async throws
}

/// 内存密钥存储，专用于单元测试与离线沙箱。
public actor InMemorySecretStore: SecretStore {
    private var storage: [String: String] = [:]

    public init() {}

    public func setSecret(_ value: String, forAccount account: String) async throws {
        storage[account] = value
    }

    public func getSecret(forAccount account: String) async throws -> String? {
        storage[account]
    }

    public func deleteSecret(forAccount account: String) async throws {
        storage.removeValue(forKey: account)
    }
}

/// Keychain 访问异常。
public enum KeychainStoreError: Error, LocalizedError, Sendable {
    case unhandledStatus(OSStatus)
    case invalidUtf8Data

    public var errorDescription: String? {
        switch self {
        case .unhandledStatus(let status):
            return "系统 Keychain 操作失败（OSStatus: \(status)）"
        case .invalidUtf8Data:
            return "Keychain 中的数据无法解码为 UTF-8 字符串"
        }
    }
}

/// Apple 系统 Keychain 安全存储封装。
public final class KeychainStore: SecretStore, Sendable {
    public let service: String

    public init(service: String = "com.openfilmly.openFilmly.secrets") {
        self.service = service
    }

    public func setSecret(_ value: String, forAccount account: String) async throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainStoreError.invalidUtf8Data
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainStoreError.unhandledStatus(addStatus)
            }
        } else if status != errSecSuccess {
            throw KeychainStoreError.unhandledStatus(status)
        }
    }

    public func getSecret(forAccount account: String) async throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainStoreError.unhandledStatus(status)
        }
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
            throw KeychainStoreError.invalidUtf8Data
        }
        return text
    }

    public func deleteSecret(forAccount account: String) async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainStoreError.unhandledStatus(status)
        }
    }

    /// 脱敏显示 API Key 等敏感字符串，仅保留前后极少字符。
    public static func maskSecret(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8 else {
            return trimmed.isEmpty ? "" : String(repeating: "*", count: trimmed.count)
        }
        let prefix = trimmed.prefix(4)
        let suffix = trimmed.suffix(4)
        return "\(prefix)••••\(suffix)"
    }
}
