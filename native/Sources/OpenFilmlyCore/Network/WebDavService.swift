import Foundation

/// WebDAV 连接配置。
public struct WebDavConfig: Codable, Hashable, Sendable {
    public var baseUrl: String
    public var username: String
    public var password: String

    public init(baseUrl: String, username: String = "", password: String = "") {
        self.baseUrl = baseUrl
        self.username = username
        self.password = password
    }

    public var authorizationHeader: String? {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty || !password.isEmpty else { return nil }
        let raw = "\(username):\(password)"
        return "Basic \(Data(raw.utf8).base64EncodedString())"
    }
}

/// WebDAV 目录或文件条目。
public struct WebDavEntry: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public let contentType: String?

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        sizeBytes: Int64 = 0,
        contentType: String? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.sizeBytes = max(0, sizeBytes)
        self.contentType = contentType
    }
}

/// 原生 WebDAV 服务：基于 `PROPFIND` XML 解析浏览目录并实现 `RangeSource` 区间读取。
public final class WebDavService: RangeSource, Sendable {
    private let transport: HTTPTransport
    public let config: WebDavConfig

    public init(config: WebDavConfig, transport: HTTPTransport = URLSessionHTTPTransport.shared) {
        self.config = config
        self.transport = transport
    }

    public static func normalizeBaseUrl(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    /// 构造直连 WebDAV 时的认证请求头，供底层播放器或下载复用。
    public func streamHeaders() -> [String: String] {
        guard let auth = config.authorizationHeader else { return [:] }
        return ["Authorization": auth]
    }

    /// 验证 WebDAV 服务是否连通及凭证是否有效。
    public func testConnection() async throws {
        _ = try await listDirectory(path: "/")
    }

    /// 发送 `PROPFIND (Depth: 1)` 列出目录子项。
    public func listDirectory(path: String = "/") async throws -> [WebDavEntry] {
        let url = try buildURL(forPath: path)
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let auth = config.authorizationHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:displayname/>
            <D:resourcetype/>
            <D:getcontentlength/>
            <D:getcontenttype/>
          </D:prop>
        </D:propfind>
        """.utf8)

        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode) || response.statusCode == 207 else {
            throw HTTPClientError.httpStatus(code: response.statusCode, body: response.utf8Text)
        }

        let normalizedSelf = Self.cleanServerPath(url.path)
        let parsed = WebDavPropfindParser.parse(data: response.body)
        return parsed.filter { entry in
            let candidate = Self.cleanServerPath(entry.path)
            return candidate != normalizedSelf && candidate != "\(normalizedSelf)/"
        }
    }

    /// 递归扫描 WebDAV 目录中的视频文件。
    public func scanVideosRecursively(rootPath: String = "/", maxDepth: Int = 5) async throws -> [WebDavEntry] {
        var collected: [WebDavEntry] = []
        try await collectVideos(path: rootPath, depth: 0, maxDepth: maxDepth, into: &collected)
        return collected
    }

    private func collectVideos(
        path: String,
        depth: Int,
        maxDepth: Int,
        into output: inout [WebDavEntry]
    ) async throws {
        guard depth <= maxDepth else { return }
        let entries = try await listDirectory(path: path)
        for entry in entries {
            if entry.isDirectory {
                try await collectVideos(path: entry.path, depth: depth + 1, maxDepth: maxDepth, into: &output)
            } else if TitleCleanup.isImportableVideo(entry.name) {
                output.append(entry)
            }
        }
    }

    public func fileUrlString(forPath path: String) throws -> String {
        try buildURL(forPath: path).absoluteString
    }

    // MARK: RangeSource 协议实现

    public func length(of sourceId: String) async throws -> Int64 {
        let url = try buildURL(forPath: sourceId)
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        if let auth = config.authorizationHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw HTTPClientError.httpStatus(code: response.statusCode, body: response.utf8Text)
        }
        return Int64(response.header("Content-Length") ?? "0") ?? 0
    }

    public func read(sourceId: String, start: Int64, end: Int64) async throws -> Data {
        let url = try buildURL(forPath: sourceId)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        if let auth = config.authorizationHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let response = try await transport.send(request)
        guard response.statusCode == 206 || response.statusCode == 200 else {
            throw HTTPClientError.httpStatus(code: response.statusCode, body: response.utf8Text)
        }
        if response.statusCode == 200, start >= 0, end >= start {
            let lower = Int(start)
            let upper = min(response.body.count - 1, Int(end))
            guard lower <= upper else { return Data() }
            return Data(response.body[lower...upper])
        }
        return response.body
    }

    // MARK: 路径拼接

    private func buildURL(forPath rawPath: String) throws -> URL {
        if let direct = URL(string: rawPath), let scheme = direct.scheme, scheme == "http" || scheme == "https" {
            return direct
        }
        guard let base = Self.normalizeBaseUrl(config.baseUrl) else {
            throw HTTPClientError.invalidURL(config.baseUrl)
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" {
            return base
        }
        let cleanSegments = trimmed
            .split(separator: "/")
            .map { String($0).removingPercentEncoding ?? String($0) }
        var result = base
        for segment in cleanSegments {
            result.appendPathComponent(segment)
        }
        return result
    }

    private static func cleanServerPath(_ raw: String) -> String {
        let decoded = raw.removingPercentEncoding ?? raw
        let trimmed = decoded.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        return trimmed.isEmpty ? "/" : trimmed
    }
}

// MARK: - PROPFIND XML 解析器

private final class WebDavPropfindParser: NSObject, XMLParserDelegate {
    private var entries: [WebDavEntry] = []
    private var currentElement = ""
    private var currentHref = ""
    private var currentDisplayName = ""
    private var currentContentLength = ""
    private var currentContentType = ""
    private var inResponse = false
    private var inResourceType = false
    private var currentIsCollection = false

    static func parse(data: Data) -> [WebDavEntry] {
        let parser = WebDavPropfindParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.entries
    }

    private static func localName(of elementName: String) -> String {
        (elementName.split(separator: ":").last.map(String.init) ?? elementName).lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = Self.localName(of: elementName)
        currentElement = local
        if local == "response" {
            inResponse = true
            currentHref = ""
            currentDisplayName = ""
            currentContentLength = ""
            currentContentType = ""
            currentIsCollection = false
        } else if local == "resourcetype" {
            inResourceType = true
        } else if local == "collection" && inResourceType {
            currentIsCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inResponse else { return }
        switch currentElement {
        case "href": currentHref += string
        case "displayname": currentDisplayName += string
        case "getcontentlength": currentContentLength += string
        case "getcontenttype": currentContentType += string
        default: break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = Self.localName(of: elementName)
        if local == "resourcetype" {
            inResourceType = false
        } else if local == "response" && inResponse {
            inResponse = false
            let rawHref = currentHref.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawHref.isEmpty else { return }

            let pathOnly = URL(string: rawHref)?.path ?? rawHref
            let decodedPath = pathOnly.removingPercentEncoding ?? pathOnly
            let isDir = currentIsCollection || rawHref.hasSuffix("/")
            let display = currentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = URL(fileURLWithPath: decodedPath).lastPathComponent
            let name = display.isEmpty ? (fallbackName.isEmpty ? "/" : fallbackName) : display
            let size = Int64(currentContentLength.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            let contentType = currentContentType.trimmingCharacters(in: .whitespacesAndNewlines)

            entries.append(
                WebDavEntry(
                    name: name,
                    path: decodedPath,
                    isDirectory: isDir,
                    sizeBytes: size,
                    contentType: contentType.isEmpty ? nil : contentType
                )
            )
        }
        currentElement = ""
    }
}
