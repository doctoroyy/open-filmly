import Foundation

/// 详情页专用的 TMDB 接口，逐条对应 Flutter `TmdbMetadataService` 的
/// `searchAll` / `fetchSeasonEpisodes` / `fetchEpisodeDetails` / `fetchCredits(throwOnError:)` / `fetchDetails`。
///
/// 与文件内原有接口的区别：这里严格沿用 Flutter `_get` 的语义——
/// 只对传输层异常（超时 / 断连 / TLS）重试，任何 HTTP 状态码都原样交给调用方判断，
/// 因此 404（TMDB 上不存在这一季）不会被白白重试三次。
public extension TmdbMetadataService {
    // MARK: 手动搜索（全部 / 电影 / 电视剧）

    /// 手动搜索 TMDB，返回所有命中条目。
    ///
    /// - `type` 为 `nil` 或 `.unknown` 时电影与电视剧都搜；
    /// - 关键词含非 ASCII 字符时只查 `zh-CN`，否则先 `en-US` 再 `zh-CN`；
    /// - 单个请求失败被静默忽略；
    /// - 结果按「有海报优先，其次发行日期倒序」排序，并按 `id + type` 去重。
    func searchAll(query: String, apiKey: String, type: MediaType? = nil) async -> [TmdbSearchResult] {
        var results: [TmdbSearchResult] = []
        let typesToSearch: [MediaType]
        if let type, type != .unknown {
            typesToSearch = [type]
        } else {
            typesToSearch = [.movie, .tv]
        }

        let hasNonAscii = query.utf16.contains { $0 > 127 }
        let languages = hasNonAscii ? ["zh-CN"] : ["en-US", "zh-CN"]

        for searchType in typesToSearch {
            let endpoint = searchType == .movie ? "/search/movie" : "/search/tv"
            for language in languages {
                guard let response = try? await detailGet(
                    endpoint: endpoint,
                    query: [("api_key", apiKey), ("query", query), ("language", language)]
                ), response.statusCode == 200,
                    let decoded = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
                    let rawResults = decoded["results"] as? [Any], !rawResults.isEmpty
                else { continue }

                for raw in rawResults {
                    guard let item = raw as? [String: Any],
                          let id = (item["id"] as? NSNumber)?.intValue else { continue }
                    if results.contains(where: { $0.id == id && $0.type == searchType }) { continue }

                    let title = searchType == .movie
                        ? Self.detailString(item["title"]) ?? Self.detailString(item["original_title"]) ?? ""
                        : Self.detailString(item["name"]) ?? Self.detailString(item["original_name"]) ?? ""
                    let releaseDate = Self.detailString(
                        searchType == .movie ? item["release_date"] : item["first_air_date"]
                    ) ?? ""
                    results.append(
                        TmdbSearchResult(
                            id: id,
                            title: title,
                            overview: Self.detailString(item["overview"]) ?? "",
                            posterPath: detailImageUrl(item["poster_path"]),
                            releaseDate: releaseDate,
                            type: searchType
                        )
                    )
                }
            }
        }

        // 稳定排序：有海报的在前，其余按发行日期倒序。
        return results.enumerated().sorted { lhs, rhs in
            let lhsHasPoster = lhs.element.posterPath != nil
            let rhsHasPoster = rhs.element.posterPath != nil
            if lhsHasPoster != rhsHasPoster { return lhsHasPoster }
            if lhs.element.releaseDate != rhs.element.releaseDate {
                return lhs.element.releaseDate > rhs.element.releaseDate
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: 季 / 集元数据

    /// 一次请求拉取整季分集（中文标题 + 简介 + 剧照），以 `episode_number` 为键。
    /// HTTP 非 200 或结构异常时返回空字典；传输层失败时抛出。
    func fetchSeasonEpisodes(
        tvId: Int,
        seasonNumber: Int,
        apiKey: String
    ) async throws -> [Int: TmdbEpisodeDetails] {
        let response = try await detailGet(
            endpoint: "/tv/\(tvId)/season/\(seasonNumber)",
            query: [("api_key", apiKey), ("language", "zh-CN")]
        )
        guard response.statusCode == 200,
              let decoded = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let list = decoded["episodes"] as? [Any] else { return [:] }

        var out: [Int: TmdbEpisodeDetails] = [:]
        for raw in list {
            guard let item = raw as? [String: Any] else { continue }
            let number: Int?
            if let num = item["episode_number"] as? NSNumber {
                number = num.intValue
            } else {
                number = Self.detailString(item["episode_number"]).flatMap { Int($0) }
            }
            guard let number else { continue }
            out[number] = detailMapEpisode(item)
        }
        return out
    }

    /// 拉取单集元数据；TMDB 上不存在（HTTP 非 200）时返回 `nil`，传输层失败时抛出。
    func fetchEpisodeDetailsIfAvailable(
        tvId: Int,
        seasonNumber: Int,
        episodeNumber: Int,
        apiKey: String
    ) async throws -> TmdbEpisodeDetails? {
        let response = try await detailGet(
            endpoint: "/tv/\(tvId)/season/\(seasonNumber)/episode/\(episodeNumber)",
            query: [("api_key", apiKey), ("language", "zh-CN")]
        )
        guard response.statusCode == 200,
              let decoded = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        else { return nil }
        return detailMapEpisode(decoded)
    }

    // MARK: 演员

    /// 详情页「相关演员」栏的主演列表。
    ///
    /// 失败时抛出带分类的 [TmdbCreditsFetchException]，供界面区分
    /// 「正常无演员数据」与「超时 / 断网 / Key 无效 / 其他 HTTP 错误」。
    func fetchCreditsForDetail(
        tmdbId: Int,
        type: MediaType,
        apiKey: String,
        limit: Int = 12,
        profileImageSize: String = "w185"
    ) async throws -> [TmdbCastMember] {
        let kind = type == .tv ? "tv" : "movie"
        let response: HTTPResponseData
        do {
            response = try await detailGet(
                endpoint: "/\(kind)/\(tmdbId)/credits",
                query: [("api_key", apiKey), ("language", "zh-CN")]
            )
        } catch {
            if Self.detailIsTimeout(error) {
                throw TmdbCreditsFetchException("连接 TMDB 超时：\(error.localizedDescription)", kind: .timeout)
            }
            throw TmdbCreditsFetchException("获取演员信息失败：\(error.localizedDescription)", kind: .network)
        }

        guard response.statusCode == 200 else {
            let errorKind: TmdbCreditsErrorKind =
                (response.statusCode == 401 || response.statusCode == 403) ? .invalidApiKey : .httpError
            throw TmdbCreditsFetchException(
                "TMDB credits 接口返回 HTTP \(response.statusCode)",
                statusCode: response.statusCode,
                kind: errorKind
            )
        }

        let decoded: Any
        do {
            decoded = try JSONSerialization.jsonObject(with: response.body)
        } catch {
            throw TmdbCreditsFetchException("解析演员 JSON 失败：\(error.localizedDescription)", kind: .httpError)
        }
        guard let object = decoded as? [String: Any], let cast = object["cast"] as? [Any] else { return [] }

        return cast
            .compactMap { $0 as? [String: Any] }
            .prefix(max(0, limit))
            .map { item in
                TmdbCastMember(
                    name: Self.detailString(item["name"]) ?? "",
                    character: Self.detailString(item["character"]) ?? "",
                    profileUrl: detailImageUrl(item["profile_path"], size: profileImageSize)
                )
            }
            .filter { !$0.name.isEmpty }
    }

    // MARK: 手动修正匹配

    /// 用指定的 TMDB ID 与类型拉取详情，生成与 Flutter `fetchDetails` 同构的元数据载体：
    /// `detailsJson` 保留原条目的 `source`（SMB / WebDAV / Emby 播放凭证），
    /// 并写入 `tmdbId` / `overview` / `backdrop_path`（TMDB 原始相对路径）/ `release_date` / `genres`。
    /// TMDB 无此条目（HTTP 非 200）时返回 `nil`。
    func fetchManualMatchPayload(
        for media: Media,
        tmdbId: Int,
        type: MediaType,
        apiKey: String
    ) async throws -> TmdbMetadataPayload? {
        let endpoint = type == .tv ? "/tv/\(tmdbId)" : "/movie/\(tmdbId)"
        let response = try await detailGet(
            endpoint: endpoint,
            query: [("api_key", apiKey), ("language", "zh-CN")]
        )
        guard response.statusCode == 200,
              let details = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any]
        else { return nil }

        let title: String
        let rawDate: String
        switch type {
        case .movie:
            title = Self.detailString(details["title"]) ?? Self.detailString(details["name"]) ?? media.title
            rawDate = Self.detailString(details["release_date"])
                ?? Self.detailString(details["first_air_date"]) ?? ""
        case .tv:
            title = Self.detailString(details["name"]) ?? Self.detailString(details["title"]) ?? media.title
            rawDate = Self.detailString(details["first_air_date"])
                ?? Self.detailString(details["release_date"]) ?? ""
        case .unknown:
            title = media.title
            rawDate = ""
        }
        let extractedYear = rawDate.count >= 4 ? String(rawDate.prefix(4)) : ""
        let year = type == .unknown ? media.year : extractedYear

        var json: [String: Any] = ["tmdbId": tmdbId]
        if let existing = media.detailsJson,
           let data = existing.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let source = object["source"] {
            json["source"] = source
        }
        if let overview = Self.detailString(details["overview"]) { json["overview"] = overview }
        if let backdrop = Self.detailString(details["backdrop_path"]) { json["backdrop_path"] = backdrop }
        if type != .unknown, !rawDate.isEmpty { json["release_date"] = rawDate }
        json["genres"] = (details["genres"] as? [Any] ?? []).compactMap { genre -> String? in
            if let name = genre as? String { return name.isEmpty ? nil : name }
            if let map = genre as? [String: Any], let name = map["name"] as? String {
                return name.isEmpty ? nil : name
            }
            return nil
        }

        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        return TmdbMetadataPayload(
            title: title,
            year: year.isEmpty ? media.year : year,
            type: type,
            posterPath: detailImageUrl(details["poster_path"]),
            rating: Self.detailFormatRating(details["vote_average"]),
            detailsJson: String(data: data, encoding: .utf8) ?? "{}"
        )
    }

    // MARK: 内部辅助

    /// GET 请求：仅对传输层异常重试（最多 `maxAttempts` 次，间隔 250ms × 次数），
    /// 任意 HTTP 状态码原样返回。
    internal func detailGet(
        endpoint: String,
        query: [(String, String)],
        maxAttempts: Int = 3
    ) async throws -> HTTPResponseData {
        guard var components = URLComponents(url: baseUri, resolvingAgainstBaseURL: false) else {
            throw TmdbCreditsFetchException("无效请求 URL", kind: .httpError)
        }
        let basePath = components.path.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        components.path = basePath + (endpoint.hasPrefix("/") ? endpoint : "/\(endpoint)")
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents 不会转义 `+`，而服务端会把它当成空格。
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            throw TmdbCreditsFetchException("无法拼装 TMDB URL", kind: .httpError)
        }

        var lastError: Error?
        let attempts = max(1, maxAttempts)
        for attempt in 1...attempts {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 20
                return try await transport.send(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if (error as? URLError)?.code == .cancelled { throw error }
                lastError = error
            }
            if attempt < attempts {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 250_000_000)
            }
        }
        throw lastError ?? TmdbCreditsFetchException("TMDB 请求失败", kind: .network)
    }

    private func detailMapEpisode(_ decoded: [String: Any]) -> TmdbEpisodeDetails {
        TmdbEpisodeDetails(
            name: Self.detailString(decoded["name"]) ?? "",
            overview: Self.detailString(decoded["overview"]) ?? "",
            stillUrl: detailImageUrl(decoded["still_path"]),
            airDate: Self.detailString(decoded["air_date"]) ?? "",
            rating: Self.detailFormatRating(decoded["vote_average"])
        )
    }

    private func detailImageUrl(_ rawPath: Any?, size: String = "w500") -> String? {
        guard let value = Self.detailString(rawPath), !value.isEmpty, value != "null" else { return nil }
        return "\(imageBaseUrl)/\(size)\(value)"
    }

    /// 等价于 Dart 的 `value?.toString()`：`null` / `NSNull` 归一为 `nil`。
    private static func detailString(_ value: Any?) -> String? {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    private static func detailFormatRating(_ value: Any?) -> String? {
        if let number = value as? NSNumber {
            let double = number.doubleValue
            return double.isFinite ? String(format: "%.1f", double) : number.stringValue
        }
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        guard let number = Double(raw), number.isFinite else { return raw }
        return String(format: "%.1f", number)
    }

    private static func detailIsTimeout(_ error: Error) -> Bool {
        if let urlError = error as? URLError { return urlError.code == .timedOut }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
    }
}
