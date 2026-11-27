import Foundation

/// Emby / Jellyfin 连接配置。
public struct EmbyConfig: Codable, Hashable, Sendable {
    public var baseUrl: String
    public var username: String
    public var password: String
    public var deviceId: String

    public init(
        baseUrl: String,
        username: String,
        password: String = "",
        deviceId: String = "open-filmly-native"
    ) {
        self.baseUrl = baseUrl
        self.username = username
        self.password = password
        self.deviceId = deviceId
    }
}

/// Emby / Jellyfin 登录会话凭证。
public struct EmbySession: Equatable, Sendable {
    public let baseUrl: String
    public let userId: String
    public let accessToken: String
    public let serverName: String

    public init(baseUrl: String, userId: String, accessToken: String, serverName: String = "Emby") {
        self.baseUrl = baseUrl
        self.userId = userId
        self.accessToken = accessToken
        self.serverName = serverName
    }
}

/// Emby 媒体库分类视图。
public struct EmbyLibraryFolder: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let collectionType: String

    public init(id: String, name: String, collectionType: String) {
        self.id = id
        self.name = name
        self.collectionType = collectionType
    }
}

/// Emby / Jellyfin 影片或剧集条目。
public struct EmbyMediaItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let type: String
    public let productionYear: Int?
    public let overview: String?
    public let communityRating: Double?
    public let genres: [String]
    public let seriesId: String?
    public let seriesName: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let path: String?
    public let container: String?
    public let hasPrimaryImage: Bool

    public init(
        id: String,
        name: String,
        type: String,
        productionYear: Int? = nil,
        overview: String? = nil,
        communityRating: Double? = nil,
        genres: [String] = [],
        seriesId: String? = nil,
        seriesName: String? = nil,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        path: String? = nil,
        container: String? = nil,
        hasPrimaryImage: Bool = true
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.productionYear = productionYear
        self.overview = overview
        self.communityRating = communityRating
        self.genres = genres
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.path = path
        self.container = container
        self.hasPrimaryImage = hasPrimaryImage
    }
}

/// 原生 Emby / Jellyfin REST 客户端。
public final class EmbyService: Sendable {
    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionHTTPTransport.shared) {
        self.transport = transport
    }

    public static func normalizeBaseUrl(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        // 与 Flutter `EmbyService._normalizeBase` 一致：用户省略协议时默认补 http://。
        let lowered = trimmed.lowercased()
        if !trimmed.isEmpty, !lowered.hasPrefix("http://"), !lowered.hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw HTTPClientError.invalidURL(raw)
        }
        return trimmed
    }

    /// 认证登录并换取 `AccessToken` 与 `UserId`。
    public func authenticate(_ config: EmbyConfig) async throws -> EmbySession {
        let base = try Self.normalizeBaseUrl(config.baseUrl)
        guard let url = URL(string: "\(base)/Users/AuthenticateByName") else {
            throw HTTPClientError.invalidURL(base)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(
            "MediaBrowser Client=\"Open Filmly\", Device=\"Apple Native\", DeviceId=\"\(config.deviceId)\", Version=\"2.0.0\"",
            forHTTPHeaderField: "X-Emby-Authorization"
        )
        let payload = ["Username": config.username, "Pw": config.password]
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let resp = try await transport.send(req)
        guard (200...299).contains(resp.statusCode) else {
            throw HTTPClientError.httpStatus(code: resp.statusCode, body: resp.utf8Text)
        }
        guard let obj = try JSONSerialization.jsonObject(with: resp.body) as? [String: Any],
              let token = obj["AccessToken"] as? String,
              let user = obj["User"] as? [String: Any],
              let userId = user["Id"] as? String else {
            throw HTTPClientError.httpStatus(code: resp.statusCode, body: "Emby 登录响应缺少 AccessToken 或 User.Id")
        }
        let serverInfo = obj["SessionInfo"] as? [String: Any]
        let serverName = (serverInfo?["ServerId"] as? String) ?? "Emby / Jellyfin"
        return EmbySession(baseUrl: base, userId: userId, accessToken: token, serverName: serverName)
    }

    public func testConnection(_ config: EmbyConfig) async throws -> EmbySession {
        try await authenticate(config)
    }

    public func fetchLibraryFolders(session: EmbySession) async throws -> [EmbyLibraryFolder] {
        let data = try await sendAuthedGet(
            session: session,
            path: "/Users/\(session.userId)/Views"
        )
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = obj?["Items"] as? [[String: Any]] ?? []
        return items.compactMap { row in
            guard let id = row["Id"] as? String, let name = row["Name"] as? String else { return nil }
            return EmbyLibraryFolder(
                id: id,
                name: name,
                collectionType: row["CollectionType"] as? String ?? "mixed"
            )
        }
    }

    public func fetchItems(
        session: EmbySession,
        parentId: String? = nil,
        includeItemTypes: String = "Movie,Series",
        limit: Int = 200,
        startIndex: Int = 0
    ) async throws -> [EmbyMediaItem] {
        var queryItems = [
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes),
            URLQueryItem(name: "Fields", value: "Overview,Genres,Path,Container,ImageTags,ProductionYear"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
        ]
        if let parentId, !parentId.isEmpty {
            queryItems.append(URLQueryItem(name: "ParentId", value: parentId))
        }
        let data = try await sendAuthedGet(
            session: session,
            path: "/Users/\(session.userId)/Items",
            queryItems: queryItems
        )
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = obj?["Items"] as? [[String: Any]] ?? []
        return items.compactMap(Self.parseMediaItem)
    }

    public func fetchEpisodes(
        session: EmbySession,
        seriesId: String
    ) async throws -> [EmbyMediaItem] {
        let data = try await sendAuthedGet(
            session: session,
            path: "/Shows/\(seriesId)/Episodes",
            queryItems: [
                URLQueryItem(name: "UserId", value: session.userId),
                URLQueryItem(name: "Fields", value: "Overview,Path,Container"),
            ]
        )
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = obj?["Items"] as? [[String: Any]] ?? []
        return items.compactMap(Self.parseMediaItem)
    }

    /// 拉取用户媒体库中的全部电影与剧集（按名称排序、自动翻页），
    /// 对齐 Flutter `EmbyService.fetchLibrary`——后者不设条数上限。
    public func fetchLibrary(session: EmbySession, pageSize: Int = 500) async throws -> [EmbyMediaItem] {
        let size = max(1, pageSize)
        var all: [EmbyMediaItem] = []
        var startIndex = 0
        while true {
            let data = try await sendAuthedGet(
                session: session,
                path: "/Users/\(session.userId)/Items",
                queryItems: [
                    URLQueryItem(name: "Recursive", value: "true"),
                    URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
                    URLQueryItem(name: "Fields", value: "ProductionYear,Overview"),
                    URLQueryItem(name: "SortBy", value: "SortName"),
                    URLQueryItem(name: "SortOrder", value: "Ascending"),
                    URLQueryItem(name: "Limit", value: "\(size)"),
                    URLQueryItem(name: "StartIndex", value: "\(startIndex)"),
                ]
            )
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let rows = obj?["Items"] as? [[String: Any]] ?? []
            all.append(contentsOf: rows.compactMap(Self.parseMediaItem))
            if rows.count < size { break }
            startIndex += rows.count
        }
        return all
    }

    /// 构造直链视频流地址，确保带静态直放参数及有效令牌。
    public func streamUrl(session: EmbySession, itemId: String) -> String {
        "\(session.baseUrl)/Videos/\(itemId)/stream?static=true&MediaSourceId=\(itemId)&api_key=\(session.accessToken)"
    }

    public func primaryImageUrl(session: EmbySession, itemId: String, maxWidth: Int = 500) -> String {
        "\(session.baseUrl)/Items/\(itemId)/Images/Primary?maxWidth=\(maxWidth)&quality=90&api_key=\(session.accessToken)"
    }

    public func backdropImageUrl(session: EmbySession, itemId: String, maxWidth: Int = 1280) -> String {
        "\(session.baseUrl)/Items/\(itemId)/Images/Backdrop?maxWidth=\(maxWidth)&quality=90&api_key=\(session.accessToken)"
    }

    private func sendAuthedGet(
        session: EmbySession,
        path: String,
        queryItems: [URLQueryItem] = []
    ) async throws -> Data {
        guard var components = URLComponents(string: "\(session.baseUrl)\(path)") else {
            throw HTTPClientError.invalidURL("\(session.baseUrl)\(path)")
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw HTTPClientError.invalidURL("\(session.baseUrl)\(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(session.accessToken, forHTTPHeaderField: "X-Emby-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let resp = try await transport.send(req)
        guard (200...299).contains(resp.statusCode) else {
            throw HTTPClientError.httpStatus(code: resp.statusCode, body: resp.utf8Text)
        }
        return resp.body
    }

    private static func parseMediaItem(_ row: [String: Any]) -> EmbyMediaItem? {
        guard let id = row["Id"] as? String, let name = row["Name"] as? String else { return nil }
        let imageTags = row["ImageTags"] as? [String: Any]
        let hasPrimary = imageTags?["Primary"] != nil
        return EmbyMediaItem(
            id: id,
            name: name,
            type: row["Type"] as? String ?? "Movie",
            productionYear: row["ProductionYear"] as? Int,
            overview: row["Overview"] as? String,
            communityRating: row["CommunityRating"] as? Double,
            genres: row["Genres"] as? [String] ?? [],
            seriesId: row["SeriesId"] as? String,
            seriesName: row["SeriesName"] as? String,
            seasonNumber: row["ParentIndexNumber"] as? Int,
            episodeNumber: row["IndexNumber"] as? Int,
            path: row["Path"] as? String,
            container: row["Container"] as? String,
            hasPrimaryImage: hasPrimary
        )
    }
}
