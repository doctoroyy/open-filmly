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
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        guard !trimmed.isEmpty else { return nil }
        // 与 Flutter `WebDavService._normalizeBase` 一致：用户省略协议时默认补 https://。
        let lowered = trimmed.lowercased()
        if !lowered.hasPrefix("http://"), !lowered.hasPrefix("https://") {
            trimmed = "https://\(trimmed)"
        }
        guard let url = URL(string: trimmed) ?? URL(string: trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""),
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
        var url = try buildURL(forPath: path)
        // 目录请求保留结尾斜杠：不少 WebDAV 服务对不带斜杠的集合地址返回 301，PROPFIND 跟随重定向后会失败。
        if path.hasSuffix("/"), !url.absoluteString.hasSuffix("/"),
           let withSlash = URL(string: url.absoluteString + "/") {
            url = withSlash
        }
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

// MARK: - Flutter `webdav_client` 语义的浏览与取流辅助

public extension WebDavService {
    /// 列出 [dirPath] 的子项，返回**相对 WebDAV 根地址**的路径（目录以 `/` 结尾），
    /// 与 Flutter `WebDavService.listDir` 的返回值口径一致：`path = 目录 + 名称`。
    ///
    /// `listDirectory(path:)` 返回的是服务器绝对路径（含根地址自身的路径前缀），
    /// 直接拿去再次请求会把前缀拼两遍；浏览与导入请统一使用本方法。
    func listDir(_ dirPath: String = "/") async throws -> [WebDavEntry] {
        let dir = Self.fixSlashes(dirPath)
        let raw = try await listDirectory(path: dir)
        return raw.compactMap { entry in
            let name = PathUtil.basename(entry.path)
            guard !name.isEmpty, name != "/" else { return nil }
            return WebDavEntry(
                name: name,
                path: dir + name + (entry.isDirectory ? "/" : ""),
                isDirectory: entry.isDirectory,
                sizeBytes: entry.sizeBytes,
                contentType: entry.contentType
            )
        }
    }

    /// 当前会话下某个相对路径文件的完整、已编码地址。
    func fileUrl(_ relativePath: String) -> String {
        Self.buildFileUrl(baseUrl: config.baseUrl, relativePath: relativePath)
    }

    /// 把 WebDAV 根地址与相对路径拼成完整地址，逐段做百分号编码，保证空格与中文可正常取流
    /// （对齐 Flutter `WebDavService.buildFileUrl`）。
    static func buildFileUrl(baseUrl: String, relativePath: String) -> String {
        var base = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = base.lowercased()
        if !lowered.hasPrefix("http://"), !lowered.hasPrefix("https://") {
            base = "https://\(base)"
        }
        while base.hasSuffix("/") { base.removeLast() }

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.!~*'()")
        let segments = relativePath
            .components(separatedBy: "/")
            .filter { !$0.isEmpty }
            .map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
        return "\(base)/\(segments.joined(separator: "/"))"
    }

    /// 保证目录路径以 `/` 开头并以 `/` 结尾。
    internal static func fixSlashes(_ path: String) -> String {
        var result = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.hasPrefix("/") { result = "/" + result }
        if !result.hasSuffix("/") { result += "/" }
        return result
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
