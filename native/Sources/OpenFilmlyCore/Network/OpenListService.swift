import Foundation

/// OpenList（兼容 AList v3）连接配置。
public struct OpenListConfig: Equatable, Hashable, Sendable {
    public let baseUrl: String
    public let username: String
    public let password: String
    public let directoryPassword: String

    public init(
        baseUrl: String,
        username: String = "",
        password: String = "",
        directoryPassword: String = ""
    ) {
        self.baseUrl = baseUrl
        self.username = username
        self.password = password
        self.directoryPassword = directoryPassword
    }

    /// 规整根地址：去空白与尾部斜杠，省略协议时默认补 `http://`（适配内网 `192.168.x.x:5244`）。
    public var normalizedBaseUrl: String {
        Self.normalizeBaseUrl(baseUrl)
    }

    public static func normalizeBaseUrl(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.contains("://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }
}

/// OpenList 目录条目（与 `WebDavEntry` 保持一致的相对路径口径，目录以 `/` 结尾）。
public struct OpenListEntry: Equatable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public let sign: String
    public let thumb: String

    public init(
        name: String,
        path: String,
        isDirectory: Bool,
        sizeBytes: Int64 = 0,
        sign: String = "",
        thumb: String = ""
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.sign = sign
        self.thumb = thumb
    }
}

/// OpenList 单文件详情与播放直链（含自定义网盘请求头）。
public struct OpenListFileInfo: Equatable, Sendable {
    public let name: String
    public let path: String
    public let rawUrl: String
    public let sign: String
    public let sizeBytes: Int64
    public let headers: [String: String]

    public init(
        name: String,
        path: String,
        rawUrl: String,
        sign: String = "",
        sizeBytes: Int64 = 0,
        headers: [String: String] = [:]
    ) {
        self.name = name
        self.path = path
        self.rawUrl = rawUrl
        self.sign = sign
        self.sizeBytes = sizeBytes
        self.headers = headers
    }
}

public enum OpenListError: Error, LocalizedError, Sendable {
    case invalidBaseUrl(String)
    case httpStatus(Int, String)
    case apiError(code: Int, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseUrl(let raw): return "无效的 OpenList 地址：\(raw)"
        case .httpStatus(let code, let body): return "OpenList 请求失败（HTTP \(code)）：\(body.prefix(200))"
        case .apiError(let code, let message): return "OpenList 接口返回错误（\(code)）：\(message)"
        case .invalidResponse(let detail): return "OpenList 响应格式异常：\(detail)"
        }
    }
}

/// 内存态 JWT Token 缓存，按 `(normalizedBaseUrl, username, password)` 隔离。
private actor OpenListTokenCache {
    static let shared = OpenListTokenCache()
    private var tokens: [String: String] = [:]

    func get(key: String) -> String? { tokens[key] }
    func set(key: String, token: String) { tokens[key] = token }
    func clear(key: String) { tokens.removeValue(forKey: key) }
}

/// OpenList / AList v3 REST API 客户端。
///
/// 支持三种鉴权自动适配：
/// 1. `username` 与 `password` 均为空 → 匿名访问；
/// 2. `username` 为空且 `password` 非空 → 个人静态 API Token（直接放进 `Authorization`）；
/// 3. `username` 非空 → 调用 `/api/auth/login` 换取 JWT Token 并缓存，遇到 `code == 401` 自动重登一次。
public final class OpenListService: Sendable {
    public let config: OpenListConfig
    private let transport: any HTTPTransport

    public init(config: OpenListConfig, transport: any HTTPTransport = URLSessionHTTPTransport.shared) {
        self.config = config
        self.transport = transport
    }

    public func testConnection() async throws {
        _ = try await listDir("/")
    }

    /// 列出目录内容（目录 `path` 以 `/` 结尾，与 `WebDavService.listDir` 口径一致）。
    public func listDir(_ dirPath: String = "/") async throws -> [OpenListEntry] {
        let normalizedDir = Self.normalizeDirPath(dirPath)
        let body: [String: Any] = [
            "path": normalizedDir,
            "password": config.directoryPassword,
            "page": 1,
            "per_page": 0,
            "refresh": false,
        ]
        let dataObj = try await sendAuthedJson(endpointPath: "/api/fs/list", body: body)
        guard let content = dataObj["content"] as? [[String: Any]] else {
            return []
        }

        let dirPrefix = normalizedDir == "/" ? "/" : normalizedDir + "/"
        return content.compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let isDir = (item["is_dir"] as? Bool) ?? ((item["is_dir"] as? NSNumber)?.boolValue ?? false)
            let size = (item["size"] as? NSNumber)?.int64Value ?? 0
            let sign = (item["sign"] as? String) ?? ""
            let thumb = (item["thumb"] as? String) ?? ""
            let rawPath = dirPrefix + name
            let entryPath = isDir ? (rawPath.hasSuffix("/") ? rawPath : rawPath + "/") : rawPath
            return OpenListEntry(
                name: name,
                path: entryPath,
                isDirectory: isDir,
                sizeBytes: size,
                sign: sign,
                thumb: thumb
            )
        }
    }

    /// 获取单个文件的实时播放直链、签名与自定义网盘请求头。
    public func getFileInfo(_ filePath: String) async throws -> OpenListFileInfo {
        let normalizedFile = Self.normalizeFilePath(filePath)
        let body: [String: Any] = [
            "path": normalizedFile,
            "password": config.directoryPassword,
        ]
        let dataObj = try await sendAuthedJson(endpointPath: "/api/fs/get", body: body)
        let name = (dataObj["name"] as? String) ?? PathUtil.basename(normalizedFile)
        let sign = (dataObj["sign"] as? String) ?? ""
        let size = (dataObj["size"] as? NSNumber)?.int64Value ?? 0
        let rawUrlField = ((dataObj["raw_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let headers = Self.parseHeaders(dataObj["header"])

        let base = config.normalizedBaseUrl
        let resolvedUrl: String
        if !rawUrlField.isEmpty {
            if rawUrlField.hasPrefix("http://") || rawUrlField.hasPrefix("https://") {
                resolvedUrl = rawUrlField
            } else if rawUrlField.hasPrefix("/") {
                resolvedUrl = base + rawUrlField
            } else {
                resolvedUrl = base + "/" + rawUrlField
            }
        } else {
            resolvedUrl = Self.buildFallbackDirectUrl(baseUrl: base, filePath: normalizedFile, sign: sign)
        }

        return OpenListFileInfo(
            name: name,
            path: normalizedFile,
            rawUrl: resolvedUrl,
            sign: sign,
            sizeBytes: size,
            headers: headers
        )
    }

    // MARK: - 鉴权与请求封装

    private func sendAuthedJson(endpointPath: String, body: [String: Any], allowReauth: Bool = true) async throws -> [String: Any] {
        let base = config.normalizedBaseUrl
        guard !base.isEmpty, let url = URL(string: base + endpointPath) else {
            throw OpenListError.invalidBaseUrl(config.baseUrl)
        }

        let authHeader = try await resolveAuthorizationHeader(forceRefresh: false)
        let responseObj = try await postJson(url: url, body: body, authHeader: authHeader)
        let code = (responseObj["code"] as? NSNumber)?.intValue ?? 0
        if code == 200 {
            return (responseObj["data"] as? [String: Any]) ?? [:]
        }

        // 账号密码模式遇到业务 401 时清缓存重登一次
        if code == 401, allowReauth, !config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await OpenListTokenCache.shared.clear(key: cacheKey)
            let freshToken = try await resolveAuthorizationHeader(forceRefresh: true)
            let retryObj = try await postJson(url: url, body: body, authHeader: freshToken)
            let retryCode = (retryObj["code"] as? NSNumber)?.intValue ?? 0
            if retryCode == 200 {
                return (retryObj["data"] as? [String: Any]) ?? [:]
            }
            let retryMsg = (retryObj["message"] as? String) ?? "鉴权失败"
            throw OpenListError.apiError(code: retryCode, message: retryMsg)
        }

        let message = (responseObj["message"] as? String) ?? "未知错误"
        throw OpenListError.apiError(code: code, message: message)
    }

    private var cacheKey: String {
        "\(config.normalizedBaseUrl)|\(config.username)|\(config.password)"
    }

    private func resolveAuthorizationHeader(forceRefresh: Bool) async throws -> String? {
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = config.password.trimmingCharacters(in: .whitespacesAndNewlines)
        if user.isEmpty && pass.isEmpty {
            return nil
        }
        if user.isEmpty {
            return pass
        }
        if !forceRefresh, let cached = await OpenListTokenCache.shared.get(key: cacheKey), !cached.isEmpty {
            return cached
        }

        let base = config.normalizedBaseUrl
        guard !base.isEmpty, let loginUrl = URL(string: base + "/api/auth/login") else {
            throw OpenListError.invalidBaseUrl(config.baseUrl)
        }
        let respObj = try await postJson(
            url: loginUrl,
            body: ["username": user, "password": config.password],
            authHeader: nil
        )
        let code = (respObj["code"] as? NSNumber)?.intValue ?? 0
        guard code == 200,
              let data = respObj["data"] as? [String: Any],
              let token = data["token"] as? String,
              !token.isEmpty else {
            let msg = (respObj["message"] as? String) ?? "登录失败"
            throw OpenListError.apiError(code: code, message: msg)
        }
        await OpenListTokenCache.shared.set(key: cacheKey, token: token)
        return token
    }

    private func postJson(url: URL, body: [String: Any], authHeader: String?) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if let authHeader, !authHeader.isEmpty {
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw OpenListError.httpStatus(response.statusCode, response.utf8Text)
        }
        guard let obj = try JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw OpenListError.invalidResponse(response.utf8Text)
        }
        return obj
    }

    // MARK: - 路径与 Header 辅助

    public static func normalizeDirPath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty || path == "/" { return "/" }
        if !path.hasPrefix("/") { path = "/" + path }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    public static func normalizeFilePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.hasPrefix("/") { path = "/" + path }
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    static func parseHeaders(_ raw: Any?) -> [String: String] {
        guard let dict = raw as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict {
            if let s = v as? String, !s.isEmpty {
                out[k] = s
            } else if let arr = v as? [String] {
                let joined = arr.filter { !$0.isEmpty }.joined(separator: ", ")
                if !joined.isEmpty { out[k] = joined }
            } else if let arr = v as? [Any] {
                let joined = arr.compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: ", ")
                if !joined.isEmpty { out[k] = joined }
            }
        }
        return out
    }

    static func buildFallbackDirectUrl(baseUrl: String, filePath: String, sign: String) -> String {
        let encodedSegments = filePath
            .split(separator: "/")
            .map { seg -> String in
                let raw = String(seg)
                return raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
            }
            .joined(separator: "/")
        var url = "\(baseUrl)/d/\(encodedSegments)"
        if !sign.isEmpty {
            let encodedSign = sign.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sign
            url += "?sign=\(encodedSign)"
        }
        return url
    }
}
