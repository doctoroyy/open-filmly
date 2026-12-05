import Foundation

/// 离线元数据库条目（与 `scripts/build_offline_catalog.py` 生成的 `offline_catalog.db` Schema 严格对齐）。
public struct OfflineCatalogEntry: Equatable, Sendable {
    public let tmdbId: Int
    public let mediaType: MediaType
    public let title: String
    public let originalTitle: String
    public let year: String
    public let overview: String
    public let posterPath: String?
    public let backdropPath: String?
    public let rating: String?
    public let genres: [String]

    public init(
        tmdbId: Int,
        mediaType: MediaType,
        title: String,
        originalTitle: String = "",
        year: String = "",
        overview: String = "",
        posterPath: String? = nil,
        backdropPath: String? = nil,
        rating: String? = nil,
        genres: [String] = []
    ) {
        self.tmdbId = tmdbId
        self.mediaType = mediaType
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.rating = rating
        self.genres = genres
    }
}

/// 可插拔本地 SQLite 离线影视元数据库（`offline_catalog.db`）。
///
/// 设计原则：
/// - 0 费用、毫秒级本地检索、断网可用；
/// - 既支持加载由 `scripts/build_offline_catalog.py` 构建的离线库，也支持在线刮削命中后自动回写缓存（越用越全）；
/// - 保持独立 SQLite 文件，绝不污染主库 `open_filmly.db`。
public actor OfflineMetadataCatalog {
    private let database: SQLiteDatabase
    private var schemaReady = false

    public init(path: String) throws {
        self.database = try SQLiteDatabase(path: path)
    }

    public func ensureInitialized() async throws {
        guard !schemaReady else { return }
        try await database.executeBatch("""
        CREATE TABLE IF NOT EXISTS catalog_entries (
            tmdb_id INTEGER NOT NULL,
            media_type TEXT NOT NULL,
            title TEXT NOT NULL,
            original_title TEXT NOT NULL DEFAULT '',
            normalized_title TEXT NOT NULL DEFAULT '',
            year TEXT NOT NULL DEFAULT '',
            overview TEXT NOT NULL DEFAULT '',
            poster_path TEXT,
            backdrop_path TEXT,
            rating TEXT,
            genres_json TEXT NOT NULL DEFAULT '[]',
            popularity REAL NOT NULL DEFAULT 0,
            updated_at TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (tmdb_id, media_type)
        );
        CREATE INDEX IF NOT EXISTS idx_catalog_norm_title ON catalog_entries(normalized_title);
        CREATE INDEX IF NOT EXISTS idx_catalog_title ON catalog_entries(title);
        CREATE INDEX IF NOT EXISTS idx_catalog_orig_title ON catalog_entries(original_title);
        """)
        schemaReady = true
    }

    public func entryCount() async throws -> Int {
        try await ensureInitialized()
        return try await database.scalarInt("SELECT COUNT(*) FROM catalog_entries;")
    }

    public func upsert(_ entry: OfflineCatalogEntry, popularity: Double = 0) async throws {
        try await ensureInitialized()
        let genresData = (try? JSONSerialization.data(withJSONObject: entry.genres, options: [])) ?? Data("[]".utf8)
        let genresJson = String(data: genresData, encoding: .utf8) ?? "[]"
        let norm = Self.normalizeTitle(entry.title.isEmpty ? entry.originalTitle : entry.title)
        let now = FilmlyDateCoding.libraryString(from: Date())

        try await database.execute(
            """
            INSERT INTO catalog_entries (
                tmdb_id, media_type, title, original_title, normalized_title,
                year, overview, poster_path, backdrop_path, rating, genres_json, popularity, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(tmdb_id, media_type) DO UPDATE SET
                title = CASE WHEN excluded.title != '' THEN excluded.title ELSE catalog_entries.title END,
                original_title = CASE WHEN excluded.original_title != '' THEN excluded.original_title ELSE catalog_entries.original_title END,
                normalized_title = CASE WHEN excluded.normalized_title != '' THEN excluded.normalized_title ELSE catalog_entries.normalized_title END,
                year = CASE WHEN excluded.year != '' THEN excluded.year ELSE catalog_entries.year END,
                overview = CASE WHEN excluded.overview != '' THEN excluded.overview ELSE catalog_entries.overview END,
                poster_path = COALESCE(NULLIF(excluded.poster_path, ''), catalog_entries.poster_path),
                backdrop_path = COALESCE(NULLIF(excluded.backdrop_path, ''), catalog_entries.backdrop_path),
                rating = COALESCE(NULLIF(excluded.rating, ''), catalog_entries.rating),
                genres_json = CASE WHEN excluded.genres_json != '[]' THEN excluded.genres_json ELSE catalog_entries.genres_json END,
                popularity = MAX(catalog_entries.popularity, excluded.popularity),
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .integer(Int64(entry.tmdbId)),
                .text(entry.mediaType.rawValue),
                .text(entry.title),
                .text(entry.originalTitle),
                .text(norm),
                .text(entry.year),
                .text(entry.overview),
                entry.posterPath.map(SQLiteValue.text) ?? .null,
                entry.backdropPath.map(SQLiteValue.text) ?? .null,
                entry.rating.map(SQLiteValue.text) ?? .null,
                .text(genresJson),
                .real(popularity),
                .text(now),
            ]
        )
    }

    /// 本地离线搜索（优先精确匹配归一化标题，其次子串模糊匹配，按年份接近度与热度排序）。
    public func search(
        query: String,
        type: MediaType = .unknown,
        year: String? = nil,
        imageBaseUrl: String = TmdbMetadataService.defaultImageBaseUrl,
        limit: Int = 10
    ) async throws -> [TmdbSearchResult] {
        try await ensureInitialized()
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        let norm = Self.normalizeTitle(cleaned)
        let likePattern = "%\(cleaned)%"
        let normLike = "%\(norm)%"

        var sql = """
        SELECT tmdb_id, media_type, title, original_title, year, overview, poster_path, rating, popularity
        FROM catalog_entries
        WHERE (normalized_title = ? OR title LIKE ? OR original_title LIKE ? OR normalized_title LIKE ?)
        """
        var args: [SQLiteValue] = [.text(norm), .text(likePattern), .text(likePattern), .text(normLike)]
        if type != .unknown {
            sql += " AND media_type = ?"
            args.append(.text(type.rawValue))
        }
        sql += " ORDER BY (CASE WHEN normalized_title = ? THEN 0 ELSE 1 END), popularity DESC LIMIT ?;"
        args.append(.text(norm))
        args.append(.integer(Int64(max(1, limit * 2))))

        let rows = try await database.query(sql, arguments: args)
        let targetYear = year.flatMap(Int.init)
        let mapped: [(result: TmdbSearchResult, yearDiff: Int)] = rows.compactMap { row in
            let id = row.int("tmdb_id")
            guard id != 0 else { return nil }
            let rawType = row.string("media_type")
            let mediaType = MediaType(rawValue: rawType) ?? .movie
            let title = row.string("title")
            let rowYear = row.string("year")
            let poster = Self.resolveArtworkUrl(row.optionalString("poster_path"), size: "w500", imageBaseUrl: imageBaseUrl)
            let diff: Int
            if let targetYear, let y = Int(rowYear.prefix(4)) {
                diff = abs(y - targetYear)
            } else {
                diff = 50
            }
            return (
                TmdbSearchResult(
                    id: id,
                    title: title,
                    overview: row.string("overview"),
                    posterPath: poster,
                    releaseDate: rowYear,
                    type: mediaType
                ),
                diff
            )
        }
        return mapped
            .sorted { lhs, rhs in
                if lhs.yearDiff != rhs.yearDiff { return lhs.yearDiff < rhs.yearDiff }
                return false
            }
            .prefix(limit)
            .map(\.result)
    }

    public func fetchDetails(
        tmdbId: Int,
        type: MediaType,
        imageBaseUrl: String = TmdbMetadataService.defaultImageBaseUrl
    ) async throws -> TmdbMetadataPayload? {
        try await ensureInitialized()
        let rows = try await database.query(
            """
            SELECT tmdb_id, media_type, title, year, overview, poster_path, backdrop_path, rating, genres_json
            FROM catalog_entries
            WHERE tmdb_id = ? AND media_type = ?
            LIMIT 1;
            """,
            arguments: [.integer(Int64(tmdbId)), .text(type.rawValue)]
        )
        guard let row = rows.first else { return nil }
        let title = row.string("title")
        let year = row.string("year")
        let overview = row.string("overview")
        let posterUrl = Self.resolveArtworkUrl(row.optionalString("poster_path"), size: "w500", imageBaseUrl: imageBaseUrl)
        let backdropUrl = Self.resolveArtworkUrl(row.optionalString("backdrop_path"), size: "w780", imageBaseUrl: imageBaseUrl)
        let rating = row.optionalString("rating")
        let genresRaw = row.string("genres_json", default: "[]")
        let genres = (try? JSONSerialization.jsonObject(with: Data(genresRaw.utf8)) as? [String]) ?? []

        let detailsDict: [String: Any] = [
            "tmdbId": tmdbId,
            "overview": overview,
            "backdropPath": backdropUrl ?? "",
            "releaseDate": year,
            "genres": genres,
            "metadataSource": "offline_catalog",
        ]
        let detailsData = (try? JSONSerialization.data(withJSONObject: detailsDict, options: [.sortedKeys])) ?? Data("{}".utf8)
        let detailsJson = String(data: detailsData, encoding: .utf8) ?? "{}"

        return TmdbMetadataPayload(
            title: title,
            year: year,
            type: type == .unknown ? .movie : type,
            posterPath: posterUrl,
            rating: rating,
            detailsJson: detailsJson
        )
    }

    public func close() async {
        await database.close()
    }

    public static func normalizeTitle(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stripped = lower.replacingOccurrences(
            of: #"[^\p{L}\p{N}]+"#,
            with: "",
            options: .regularExpression
        )
        return stripped.isEmpty ? lower : stripped
    }

    private static func resolveArtworkUrl(_ raw: String?, size: String, imageBaseUrl: String) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return raw
        }
        let base = TmdbMetadataService.normalizeImageBaseUrl(imageBaseUrl)
        let clean = raw.hasPrefix("/") ? raw : "/\(raw)"
        return "\(base)/\(size)\(clean)"
    }
}

/// 零 API Key 免费公开元数据兜底服务（电影走 Apple iTunes CN，剧集走 TVMaze）。
///
/// 当本地 `OfflineMetadataCatalog` 未命中且用户未配置 TMDB API Key 时自动启用，
/// 让用户在零配置、零费用的前提下也能刮削出中/英文片名、年份、简介、类型与高清海报。
public final class FreePublicMetadataProvider: Sendable {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionHTTPTransport.shared) {
        self.transport = transport
    }

    /// 免费刮削单部电影或剧集元数据；找不到时返回 nil（不抛阻断错误）。
    public func lookup(title: String, type: MediaType, year: String? = nil) async -> TmdbMetadataPayload? {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if type == .tv {
            if let tvHit = await lookupTvMaze(query: cleaned, year: year) {
                return tvHit
            }
            return await lookupITunes(query: cleaned, media: "tvShow", resolvedType: .tv, year: year)
        } else {
            if let movieHit = await lookupITunes(query: cleaned, media: "movie", resolvedType: .movie, year: year) {
                return movieHit
            }
            return await lookupTvMaze(query: cleaned, year: year)
        }
    }

    private func lookupTvMaze(query: String, year: String?) async -> TmdbMetadataPayload? {
        var components = URLComponents(string: "https://api.tvmaze.com/search/shows")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        guard let resp = try? await transport.send(req),
              (200..<300).contains(resp.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: resp.body) as? [[String: Any]] else {
            return nil
        }

        let targetYear = year.flatMap(Int.init)
        let shows = arr.compactMap { $0["show"] as? [String: Any] }
        let chosen = shows.first { show in
            guard let targetYear,
                  let premiered = show["premiered"] as? String,
                  let y = Int(premiered.prefix(4)) else { return false }
            return abs(y - targetYear) <= 1
        } ?? shows.first

        guard let show = chosen,
              let name = show["name"] as? String, !name.isEmpty else { return nil }
        let premiered = (show["premiered"] as? String) ?? ""
        let resolvedYear = premiered.count >= 4 ? String(premiered.prefix(4)) : ""
        let imageObj = show["image"] as? [String: Any]
        let poster = (imageObj?["original"] as? String) ?? (imageObj?["medium"] as? String)
        let ratingNum = (show["rating"] as? [String: Any])?["average"] as? Double
        let rating = ratingNum.flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil }
        let rawSummary = (show["summary"] as? String) ?? ""
        let overview = rawSummary.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let genres = (show["genres"] as? [String]) ?? []
        let showId = (show["id"] as? Int) ?? 0

        let detailsDict: [String: Any] = [
            "overview": overview,
            "releaseDate": premiered,
            "genres": genres,
            "metadataSource": "tvmaze",
            "tvmazeId": showId,
        ]
        let detailsData = (try? JSONSerialization.data(withJSONObject: detailsDict, options: [.sortedKeys])) ?? Data("{}".utf8)
        let detailsJson = String(data: detailsData, encoding: .utf8) ?? "{}"

        return TmdbMetadataPayload(
            title: name,
            year: resolvedYear,
            type: .tv,
            posterPath: poster,
            rating: rating,
            detailsJson: detailsJson
        )
    }

    private func lookupITunes(
        query: String,
        media: String,
        resolvedType: MediaType,
        year: String?
    ) async -> TmdbMetadataPayload? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: media),
            URLQueryItem(name: "country", value: "cn"),
            URLQueryItem(name: "lang", value: "zh_cn"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        guard let resp = try? await transport.send(req),
              (200..<300).contains(resp.statusCode),
              let root = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any],
              let results = root["results"] as? [[String: Any]],
              !results.isEmpty else {
            return nil
        }

        let targetYear = year.flatMap(Int.init)
        let chosen = results.first { row in
            guard let targetYear,
                  let release = row["releaseDate"] as? String,
                  let y = Int(release.prefix(4)) else { return false }
            return abs(y - targetYear) <= 1
        } ?? results.first

        guard let item = chosen else { return nil }
        let name = (item["trackName"] as? String)
            ?? (item["collectionName"] as? String)
            ?? ""
        guard !name.isEmpty else { return nil }
        let release = (item["releaseDate"] as? String) ?? ""
        let resolvedYear = release.count >= 4 ? String(release.prefix(4)) : ""
        let rawArtwork = (item["artworkUrl100"] as? String) ?? (item["artworkUrl60"] as? String)
        let highResPoster = rawArtwork?.replacingOccurrences(of: "100x100bb", with: "600x600bb")
        let overview = (item["longDescription"] as? String)
            ?? (item["shortDescription"] as? String)
            ?? ""
        let genre = (item["primaryGenreName"] as? String).map { [$0] } ?? []

        let detailsDict: [String: Any] = [
            "overview": overview,
            "releaseDate": String(release.prefix(10)),
            "genres": genre,
            "metadataSource": "itunes",
        ]
        let detailsData = (try? JSONSerialization.data(withJSONObject: detailsDict, options: [.sortedKeys])) ?? Data("{}".utf8)
        let detailsJson = String(data: detailsData, encoding: .utf8) ?? "{}"

        return TmdbMetadataPayload(
            title: name,
            year: resolvedYear,
            type: resolvedType,
            posterPath: highResPoster,
            rating: nil,
            detailsJson: detailsJson
        )
    }
}
