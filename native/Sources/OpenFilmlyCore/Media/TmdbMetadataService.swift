import Foundation

/// TMDB 媒体完整元数据载体。
public struct TmdbMetadataPayload: Equatable, Sendable {
    public let title: String
    public let year: String
    public let type: MediaType
    public let posterPath: String?
    public let rating: String?
    public let detailsJson: String

    public init(
        title: String,
        year: String,
        type: MediaType,
        posterPath: String?,
        rating: String?,
        detailsJson: String
    ) {
        self.title = title
        self.year = year
        self.type = type
        self.posterPath = posterPath
        self.rating = rating
        self.detailsJson = detailsJson
    }
}

/// TMDB 手动搜素匹配结果。
public struct TmdbSearchResult: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let overview: String
    public let posterPath: String?
    public let releaseDate: String
    public let type: MediaType

    public init(
        id: Int,
        title: String,
        overview: String,
        posterPath: String?,
        releaseDate: String,
        type: MediaType
    ) {
        self.id = id
        self.title = title
        self.overview = overview
        self.posterPath = posterPath
        self.releaseDate = releaseDate
        self.type = type
    }
}

/// TMDB 单集详情与剧照。
public struct TmdbEpisodeDetails: Codable, Equatable, Sendable {
    public let name: String
    public let overview: String
    public let stillUrl: String?
    public let airDate: String
    public let rating: String?

    public init(
        name: String,
        overview: String,
        stillUrl: String?,
        airDate: String,
        rating: String?
    ) {
        self.name = name
        self.overview = overview
        self.stillUrl = stillUrl
        self.airDate = airDate
        self.rating = rating
    }
}

/// TMDB 演职员条目。
public struct TmdbCastMember: Codable, Equatable, Sendable, Identifiable {
    public var id: String { "\(name)|\(character)" }
    public let name: String
    public let character: String
    public let profileUrl: String?

    public init(name: String, character: String, profileUrl: String?) {
        self.name = name
        self.character = character
        self.profileUrl = profileUrl
    }
}

/// TMDB 请求失败原因分类。
public enum TmdbCreditsErrorKind: String, Sendable {
    case missingApiKey
    case invalidApiKey
    case timeout
    case network
    case httpError
}

/// TMDB 结构化异常。
public struct TmdbCreditsFetchException: Error, LocalizedError, Sendable {
    public let message: String
    public let statusCode: Int?
    public let kind: TmdbCreditsErrorKind

    public init(_ message: String, statusCode: Int? = nil, kind: TmdbCreditsErrorKind = .network) {
        self.message = message
        self.statusCode = statusCode
        self.kind = kind
    }

    public var errorDescription: String? {
        if let statusCode {
            return "TMDB(\(statusCode)/\(kind.rawValue)): \(message)"
        }
        return "TMDB(\(kind.rawValue)): \(message)"
    }
}

/// 统一解析当前生效的 TMDB 访问端点与密钥：
/// - 用户填写个人 `apiKey` 时，直连用户配置的镜像地址或 TMDB 官方 API；
/// - 用户留空 `apiKey` 时，自动走 Open Filmly 共享缓存代理（客户端不内置真实密钥）。
public struct TmdbEndpointConfig: Equatable, Sendable {
    public static let defaultProxyBaseUrl = "https://api.filmly.doctoroyy.net/tmdb/3"
    public static let proxySentinelApiKey = "proxy"

    public let baseUri: URL
    public let apiKey: String
    public let usingProxy: Bool

    public init(baseUri: URL, apiKey: String, usingProxy: Bool) {
        self.baseUri = baseUri
        self.apiKey = apiKey
        self.usingProxy = usingProxy
    }

    public static func resolve(apiKey: String?, apiBaseUrl: String?) -> TmdbEndpointConfig {
        let trimmedKey = (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBase = (apiBaseUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmedKey.isEmpty {
            return TmdbEndpointConfig(
                baseUri: TmdbMetadataService.normalizeApiBaseUri(trimmedBase),
                apiKey: trimmedKey,
                usingProxy: false
            )
        }

        let proxyRaw = trimmedBase.isEmpty ? defaultProxyBaseUrl : trimmedBase
        return TmdbEndpointConfig(
            baseUri: TmdbMetadataService.normalizeApiBaseUri(proxyRaw),
            apiKey: proxySentinelApiKey,
            usingProxy: true
        )
    }
}

/// TMDB 客户端：支持自定义反代基址、重试、搜索、详情、剧集与演职员表。
public final class TmdbMetadataService: Sendable {
    public static let defaultApiBaseUrl = "https://api.themoviedb.org/3"
    public static let defaultImageBaseUrl = "https://image.tmdb.org/t/p"

    /// 模块内可见：供 `TmdbMetadataService+Detail.swift` 的详情页扩展接口复用同一传输层。
    let transport: HTTPTransport
    public let baseUri: URL
    public let imageBaseUrl: String

    public init(
        transport: HTTPTransport = URLSessionHTTPTransport.shared,
        baseUri: URL? = nil,
        imageBaseUrl: String = TmdbMetadataService.defaultImageBaseUrl
    ) {
        self.transport = transport
        self.baseUri = baseUri ?? URL(string: Self.defaultApiBaseUrl)!
        self.imageBaseUrl = Self.normalizeImageBaseUrl(imageBaseUrl)
    }

    public static func normalizeApiBaseUri(_ raw: String?) -> URL {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        if !trimmed.isEmpty,
           let parsed = URL(string: trimmed),
           let scheme = parsed.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           parsed.host != nil {
            return parsed
        }
        return URL(string: defaultApiBaseUrl)!
    }

    public static func normalizeImageBaseUrl(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        if !trimmed.isEmpty,
           let parsed = URL(string: trimmed),
           let scheme = parsed.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           parsed.host != nil {
            return trimmed
        }
        return defaultImageBaseUrl
    }

    /// 搜索影片/剧集元数据列表。
    public func search(
        query: String,
        type: MediaType = .unknown,
        year: String? = nil,
        language: String = "zh-CN",
        apiKey: String
    ) async throws -> [TmdbSearchResult] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TmdbCreditsFetchException("尚未配置 TMDB API Key", kind: .missingApiKey)
        }
        let cleanedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedQuery.isEmpty else { return [] }

        let endpointPath: String
        switch type {
        case .movie: endpointPath = "search/movie"
        case .tv: endpointPath = "search/tv"
        case .unknown: endpointPath = "search/multi"
        }

        var queryItems = [
            URLQueryItem(name: "api_key", value: trimmedKey),
            URLQueryItem(name: "query", value: cleanedQuery),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "include_adult", value: "false"),
        ]
        if let year, !year.isEmpty {
            queryItems.append(URLQueryItem(name: type == .tv ? "first_air_date_year" : "year", value: year))
        }

        let response = try await getWithRetry(path: endpointPath, queryItems: queryItems)
        let json = try parseJsonObject(response.body)
        let rawResults = json["results"] as? [[String: Any]] ?? []

        return rawResults.compactMap { row -> TmdbSearchResult? in
            guard let id = row["id"] as? Int else { return nil }
            let rawMediaType = row["media_type"] as? String
            let resolvedType: MediaType
            if type != .unknown {
                resolvedType = type
            } else if rawMediaType == "tv" || row["first_air_date"] != nil {
                resolvedType = .tv
            } else {
                resolvedType = .movie
            }
            if rawMediaType == "person" { return nil }

            let title = (row["title"] as? String)
                ?? (row["name"] as? String)
                ?? (row["original_title"] as? String)
                ?? ""
            guard !title.isEmpty else { return nil }

            let poster = (row["poster_path"] as? String).map { "\(imageBaseUrl)/w500\($0)" }
            let release = (row["release_date"] as? String) ?? (row["first_air_date"] as? String) ?? ""
            return TmdbSearchResult(
                id: id,
                title: title,
                overview: row["overview"] as? String ?? "",
                posterPath: poster,
                releaseDate: release,
                type: resolvedType
            )
        }
    }

    /// 拉取指定 TMDB ID 的完整元数据。
    public func fetchDetails(
        tmdbId: Int,
        type: MediaType,
        language: String = "zh-CN",
        apiKey: String
    ) async throws -> TmdbMetadataPayload {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TmdbCreditsFetchException("尚未配置 TMDB API Key", kind: .missingApiKey)
        }

        let path = type == .tv ? "tv/\(tmdbId)" : "movie/\(tmdbId)"
        let response = try await getWithRetry(
            path: path,
            queryItems: [
                URLQueryItem(name: "api_key", value: trimmedKey),
                URLQueryItem(name: "language", value: language),
            ]
        )
        let obj = try parseJsonObject(response.body)
        let title = (obj["title"] as? String)
            ?? (obj["name"] as? String)
            ?? (obj["original_title"] as? String)
            ?? "未知作品"
        let releaseDate = (obj["release_date"] as? String) ?? (obj["first_air_date"] as? String) ?? ""
        let year = releaseDate.count >= 4 ? String(releaseDate.prefix(4)) : ""
        let posterUrl = (obj["poster_path"] as? String).map { "\(imageBaseUrl)/w500\($0)" }
        let backdropUrl = (obj["backdrop_path"] as? String).map { "\(imageBaseUrl)/w780\($0)" }

        let ratingStr: String?
        if let vote = obj["vote_average"] as? Double, vote > 0 {
            ratingStr = String(format: "%.1f", vote)
        } else {
            ratingStr = nil
        }

        let genreNames: [String] = (obj["genres"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
            .filter { !$0.isEmpty }

        let detailsDict: [String: Any] = [
            "tmdbId": tmdbId,
            "overview": obj["overview"] as? String ?? "",
            "backdropPath": backdropUrl ?? "",
            "releaseDate": releaseDate,
            "genres": genreNames,
        ]
        let detailsData = try JSONSerialization.data(withJSONObject: detailsDict, options: [.sortedKeys])
        let detailsJson = String(data: detailsData, encoding: .utf8) ?? "{}"

        return TmdbMetadataPayload(
            title: title,
            year: year,
            type: type == .unknown ? .movie : type,
            posterPath: posterUrl,
            rating: ratingStr,
            detailsJson: detailsJson
        )
    }

    /// 获取剧集单集详情。
    public func fetchEpisodeDetails(
        tvId: Int,
        season: Int,
        episode: Int,
        language: String = "zh-CN",
        apiKey: String
    ) async throws -> TmdbEpisodeDetails {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TmdbCreditsFetchException("尚未配置 TMDB API Key", kind: .missingApiKey)
        }
        let response = try await getWithRetry(
            path: "tv/\(tvId)/season/\(season)/episode/\(episode)",
            queryItems: [
                URLQueryItem(name: "api_key", value: trimmedKey),
                URLQueryItem(name: "language", value: language),
            ]
        )
        let obj = try parseJsonObject(response.body)
        let still = (obj["still_path"] as? String).map { "\(imageBaseUrl)/w500\($0)" }
        let rating: String? = (obj["vote_average"] as? Double).flatMap { $0 > 0 ? String(format: "%.1f", $0) : nil }
        return TmdbEpisodeDetails(
            name: obj["name"] as? String ?? "",
            overview: obj["overview"] as? String ?? "",
            stillUrl: still,
            airDate: obj["air_date"] as? String ?? "",
            rating: rating
        )
    }

    /// 获取主要演职员列表。
    public func fetchCredits(
        tmdbId: Int,
        type: MediaType,
        language: String = "zh-CN",
        apiKey: String,
        limit: Int = 16
    ) async throws -> [TmdbCastMember] {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw TmdbCreditsFetchException("尚未配置 TMDB API Key", kind: .missingApiKey)
        }
        let path = type == .tv ? "tv/\(tmdbId)/credits" : "movie/\(tmdbId)/credits"
        let response = try await getWithRetry(
            path: path,
            queryItems: [
                URLQueryItem(name: "api_key", value: trimmedKey),
                URLQueryItem(name: "language", value: language),
            ]
        )
        let obj = try parseJsonObject(response.body)
        let cast = obj["cast"] as? [[String: Any]] ?? []
        return Array(cast.prefix(limit)).compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let profile = (item["profile_path"] as? String).map { "\(imageBaseUrl)/w185\($0)" }
            return TmdbCastMember(
                name: name,
                character: item["character"] as? String ?? "",
                profileUrl: profile
            )
        }
    }

    /// 为库中待完善媒体匹配并回填 TMDB 元数据。
    public func enrichMedia(_ media: Media, apiKey: String) async throws -> Media {
        let results = try await search(
            query: media.title,
            type: media.type,
            year: media.year.isEmpty ? nil : media.year,
            apiKey: apiKey
        )
        guard let first = results.first else {
            return media
        }
        let payload = try await fetchDetails(tmdbId: first.id, type: first.type, apiKey: apiKey)
        return Media.fromStored(
            id: media.id,
            title: payload.title,
            year: payload.year.isEmpty ? media.year : payload.year,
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
    }

    // MARK: 请求与重试

    private func getWithRetry(
        path: String,
        queryItems: [URLQueryItem],
        maxAttempts: Int = 3
    ) async throws -> HTTPResponseData {
        let url = baseUri.appendingPathComponent(path)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw TmdbCreditsFetchException("无效请求 URL", kind: .httpError)
        }
        components.queryItems = queryItems
        guard let finalUrl = components.url else {
            throw TmdbCreditsFetchException("无法拼装 TMDB URL", kind: .httpError)
        }

        var lastError: Error?
        for attempt in 1...max(1, maxAttempts) {
            do {
                var req = URLRequest(url: finalUrl)
                req.timeoutInterval = 15
                let resp = try await transport.send(req)
                if (200...299).contains(resp.statusCode) {
                    return resp
                }
                if resp.statusCode == 401 || resp.statusCode == 403 {
                    throw TmdbCreditsFetchException("TMDB API Key 无效或无访问权限", statusCode: resp.statusCode, kind: .invalidApiKey)
                }
                throw TmdbCreditsFetchException("TMDB 返回异常状态码 \(resp.statusCode)", statusCode: resp.statusCode, kind: .httpError)
            } catch let tmdbError as TmdbCreditsFetchException {
                if tmdbError.kind == .invalidApiKey || attempt == maxAttempts {
                    throw tmdbError
                }
                lastError = tmdbError
            } catch {
                lastError = error
                if attempt == maxAttempts {
                    if (error as NSError).code == NSURLErrorTimedOut {
                        throw TmdbCreditsFetchException("连接 TMDB 超时", kind: .timeout)
                    }
                    throw TmdbCreditsFetchException(error.localizedDescription, kind: .network)
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(attempt) * 200_000_000)
        }
        throw lastError ?? TmdbCreditsFetchException("未知网络错误", kind: .network)
    }

    private func parseJsonObject(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TmdbCreditsFetchException("TMDB 响应不是有效 JSON 对象", kind: .httpError)
        }
        return obj
    }
}
