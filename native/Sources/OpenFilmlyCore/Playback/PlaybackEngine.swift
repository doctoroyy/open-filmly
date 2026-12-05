import Foundation

// MARK: - 播放器源与字幕模型

/// 从 `Media.detailsJson["source"]` 解析的 SMB 来源元信息（与 Flutter `SmbMediaSource` 对齐）。
public struct SmbMediaSource: Equatable, Sendable {
    public let host: String
    public let path: String
    public let share: String
    public let domain: String
    public let username: String

    public init(host: String, path: String, share: String = "", domain: String = "", username: String = "") {
        self.host = host
        self.path = path
        self.share = share
        self.domain = domain
        self.username = username
    }
}

/// 从 `Media.detailsJson["source"]` 解析的 WebDAV 来源元信息。
public struct WebDavMediaSource: Equatable, Sendable {
    public let baseUrl: String
    public let path: String

    public init(baseUrl: String, path: String) {
        self.baseUrl = baseUrl
        self.path = path
    }
}

/// 从 `Media.detailsJson["source"]` 解析的 OpenList 来源元信息。
public struct OpenListMediaSource: Equatable, Sendable {
    public let baseUrl: String
    public let path: String

    public init(baseUrl: String, path: String) {
        self.baseUrl = baseUrl
        self.path = path
    }
}

/// 从 `Media.detailsJson["source"]` 解析的 Emby/Jellyfin 来源元信息。
public struct EmbyMediaSource: Equatable, Sendable {
    public let baseUrl: String
    public let itemId: String

    public init(baseUrl: String, itemId: String) {
        self.baseUrl = baseUrl
        self.itemId = itemId
    }
}

/// 媒体 `detailsJson["source"]` 解析与分集继承工厂（1:1 对齐 Flutter `MediaLibraryEntryFactory`）。
public enum MediaSourceMetadata {
    public static func smbSourceFor(_ media: Media) -> SmbMediaSource? {
        if let raw = media.detailsJson, !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let source = decoded["source"] as? [String: Any],
           (source["kind"] as? String)?.lowercased() == "smb" {
            let host = (source["host"] as? String) ?? ""
            let sourcePath = (source["path"] as? String) ?? ""
            let share = (source["share"] as? String) ?? ""
            if !host.isEmpty, !sourcePath.isEmpty,
               !sourcePath.hasPrefix("tv:"), !sourcePath.hasPrefix("webdav:") {
                return SmbMediaSource(
                    host: host,
                    path: sourcePath,
                    share: share,
                    domain: (source["domain"] as? String) ?? "",
                    username: (source["username"] as? String) ?? ""
                )
            }
        }

        // 兼容早期仅将 `smb://host/share/...` 保存在 `path` 的条目
        let candidates = [media.path, media.fullPath ?? ""]
        for rawUri in candidates where rawUri.lowercased().hasPrefix("smb://") {
            let withoutScheme = String(rawUri.dropFirst("smb://".count))
            guard let firstSlash = withoutScheme.firstIndex(of: "/") else { continue }
            let host = String(withoutScheme[..<firstSlash]).trimmingCharacters(in: .whitespacesAndNewlines)
            let serverPath = String(withoutScheme[firstSlash...])
            guard !host.isEmpty, !serverPath.isEmpty else { continue }
            let firstSeg = serverPath.split(separator: "/").first.map(String.init) ?? ""
            return SmbMediaSource(host: host, path: serverPath, share: firstSeg)
        }
        return nil
    }

    public static func webDavSourceFor(_ media: Media) -> WebDavMediaSource? {
        guard let raw = media.detailsJson, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = decoded["source"] as? [String: Any],
              (source["kind"] as? String)?.lowercased() == "webdav" else {
            return nil
        }
        let base = (source["base"] as? String) ?? ""
        let path = (source["path"] as? String) ?? ""
        guard !base.isEmpty, !path.isEmpty else { return nil }
        return WebDavMediaSource(baseUrl: base, path: path)
    }

    public static func openListSourceFor(_ media: Media) -> OpenListMediaSource? {
        guard let raw = media.detailsJson, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = decoded["source"] as? [String: Any],
              (source["kind"] as? String)?.lowercased() == "openlist" else {
            return nil
        }
        let base = (source["base"] as? String) ?? ""
        let path = (source["path"] as? String) ?? ""
        guard !base.isEmpty, !path.isEmpty else { return nil }
        return OpenListMediaSource(baseUrl: base, path: path)
    }

    public static func embySourceFor(_ media: Media) -> EmbyMediaSource? {
        guard let raw = media.detailsJson, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = decoded["source"] as? [String: Any] else {
            return nil
        }
        let kind = (source["kind"] as? String)?.lowercased() ?? ""
        guard kind == "emby" || kind == "jellyfin" else { return nil }
        let base = (source["base"] as? String) ?? ""
        let itemId = (source["itemId"] as? String) ?? ""
        guard !base.isEmpty, !itemId.isEmpty else { return nil }
        return EmbyMediaSource(baseUrl: base, itemId: itemId)
    }

    /// 构造可独立交付播放器解析的分集载体，自动继承父级剧集的 SMB / WebDAV / Emby 来源信息。
    public static func episodePlayableMedia(episode: Episode, show: Media) -> Media {
        let epPath = bestEpisodeFilePath(episode)

        if let smb = smbSourceFor(show) {
            let playPath = SmbService.normalizePlayPath(epPath)
            let details: [String: Any] = [
                "source": [
                    "kind": "smb",
                    "host": smb.host,
                    "path": playPath,
                    "share": smb.share,
                    "domain": smb.domain,
                    "username": smb.username,
                ],
            ]
            let json = (try? String(data: JSONSerialization.data(withJSONObject: details), encoding: .utf8)) ?? show.detailsJson
            return Media(
                id: episode.id,
                title: episode.title.isEmpty ? show.title : episode.title,
                year: show.year,
                type: .episodeFallback(show.type),
                path: epPath.lowercased().hasPrefix("smb://") ? epPath : "smb://\(smb.host)\(playPath)",
                fullPath: playPath,
                posterPath: show.posterPath,
                detailsJson: json
            )
        }

        if let dav = webDavSourceFor(show) {
            let davPath = (episode.fullPath?.isEmpty == false ? episode.fullPath! : episode.path)
            let details: [String: Any] = [
                "source": [
                    "kind": "webdav",
                    "base": dav.baseUrl,
                    "path": davPath,
                ],
            ]
            let json = (try? String(data: JSONSerialization.data(withJSONObject: details), encoding: .utf8)) ?? show.detailsJson
            return Media(
                id: episode.id,
                title: episode.title.isEmpty ? show.title : episode.title,
                year: show.year,
                type: .movie,
                path: episode.path,
                fullPath: davPath,
                posterPath: show.posterPath,
                detailsJson: json
            )
        }

        if let ol = openListSourceFor(show) {
            let olPath = (episode.fullPath?.isEmpty == false ? episode.fullPath! : episode.path)
            let details: [String: Any] = [
                "source": [
                    "kind": "openlist",
                    "base": ol.baseUrl,
                    "path": olPath,
                ],
            ]
            let json = (try? String(data: JSONSerialization.data(withJSONObject: details), encoding: .utf8)) ?? show.detailsJson
            return Media(
                id: episode.id,
                title: episode.title.isEmpty ? show.title : episode.title,
                year: show.year,
                type: .movie,
                path: episode.path,
                fullPath: olPath,
                posterPath: show.posterPath,
                detailsJson: json
            )
        }

        if let emby = embySourceFor(show) {
            let itemId = (episode.fullPath?.isEmpty == false ? episode.fullPath! : episode.path)
            let details: [String: Any] = [
                "source": [
                    "kind": "emby",
                    "base": emby.baseUrl,
                    "itemId": itemId,
                ],
            ]
            let json = (try? String(data: JSONSerialization.data(withJSONObject: details), encoding: .utf8)) ?? show.detailsJson
            return Media(
                id: episode.id,
                title: episode.title.isEmpty ? show.title : episode.title,
                year: show.year,
                type: .movie,
                path: "emby://\(itemId)",
                fullPath: itemId,
                posterPath: show.posterPath,
                detailsJson: json
            )
        }

        return Media(
            id: episode.id,
            title: episode.title.isEmpty ? show.title : episode.title,
            year: show.year,
            type: .movie,
            path: epPath,
            fullPath: epPath,
            posterPath: show.posterPath,
            detailsJson: show.detailsJson
        )
    }

    private static func bestEpisodeFilePath(_ episode: Episode) -> String {
        let candidates = [episode.path, episode.fullPath ?? ""]
        for raw in candidates {
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty, !v.hasPrefix("tv:"), !v.hasPrefix("webdav:") else { continue }
            if v.lowercased().hasPrefix("smb://") || TitleCleanup.isVideoPath(v) {
                return v
            }
        }
        for raw in candidates {
            let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty, !v.hasPrefix("tv:"), !v.hasPrefix("webdav:") else { continue }
            return v
        }
        return episode.fullPath ?? episode.path
    }
}

private extension MediaType {
    static func episodeFallback(_ original: MediaType) -> MediaType {
        original == .unknown ? .movie : original
    }
}

/// 统一播放源外挂字幕条目。
public struct PlaybackSubtitleSource: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { uri }
    public let uri: String
    public let title: String
    public let language: String?

    public init(uri: String, title: String, language: String? = nil) {
        self.uri = uri
        self.title = title
        self.language = language
    }
}

/// 解析完毕、可直接交付原生播放器（AVPlayer / VLCKit）打开的媒体源。
public struct PlaybackSource: Equatable, Sendable {
    public let uri: String
    public let httpHeaders: [String: String]
    public let subtitles: [PlaybackSubtitleSource]
    public let sourceKind: ResourceSourceType
    public let prefersVlcEngine: Bool

    public init(
        uri: String,
        httpHeaders: [String: String] = [:],
        subtitles: [PlaybackSubtitleSource] = [],
        sourceKind: ResourceSourceType = .local,
        prefersVlcEngine: Bool = false
    ) {
        self.uri = uri
        self.httpHeaders = httpHeaders
        self.subtitles = subtitles
        self.sourceKind = sourceKind
        self.prefersVlcEngine = prefersVlcEngine
    }
}

/// 音轨 / 字幕轨道抽象描述。
public struct PlaybackTrack: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let index: Int
    public let title: String
    public let language: String?
    public let isExternal: Bool

    public init(id: String, index: Int, title: String, language: String? = nil, isExternal: Bool = false) {
        self.id = id
        self.index = index
        self.title = title
        self.language = language
        self.isExternal = isExternal
    }
}

/// 统一播放器运行时状态快照。
public struct PlaybackState: Equatable, Sendable {
    public var isPlaying: Bool
    public var isBuffering: Bool
    public var isCompleted: Bool
    public var positionMs: Int
    public var durationMs: Int
    /// 已缓冲到的时间点（毫秒）。网络流为估算值，本地文件等于总时长。
    public var bufferMs: Int
    public var volume: Int
    public var rate: Double
    public var audioTracks: [PlaybackTrack]
    public var subtitleTracks: [PlaybackTrack]
    public var selectedSubtitleId: String?
    public var selectedAudioId: String?
    public var errorMessage: String?
    /// 当前选中的是外挂字幕时为其地址（与 `PlaybackSubtitleSource.uri` 对应），否则为 `nil`。
    public var selectedExternalSubtitleUri: String?

    public init(
        isPlaying: Bool = false,
        isBuffering: Bool = false,
        isCompleted: Bool = false,
        positionMs: Int = 0,
        durationMs: Int = 0,
        volume: Int = 100,
        rate: Double = 1.0,
        audioTracks: [PlaybackTrack] = [],
        subtitleTracks: [PlaybackTrack] = [],
        selectedSubtitleId: String? = nil,
        selectedAudioId: String? = nil,
        errorMessage: String? = nil,
        bufferMs: Int = 0,
        selectedExternalSubtitleUri: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.isCompleted = isCompleted
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.bufferMs = max(0, bufferMs)
        self.volume = min(100, max(0, volume))
        self.rate = rate
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.selectedSubtitleId = selectedSubtitleId
        self.selectedAudioId = selectedAudioId
        self.errorMessage = errorMessage
        self.selectedExternalSubtitleUri = selectedExternalSubtitleUri
    }
}

/// 字幕首选语言策略（默认简体中文 -> 繁体中文 -> 英文 -> 首条）。
public enum SubtitlePreference {
    public static func selectPreferredSubtitle(from tracks: [PlaybackSubtitleSource]) -> PlaybackSubtitleSource? {
        guard !tracks.isEmpty else { return nil }
        return tracks.min { lhs, rhs in
            rank(lhs.language) < rank(rhs.language)
        }
    }

    private static func rank(_ language: String?) -> Int {
        switch language?.lowercased() {
        case "chs", "sc", "zh-cn", "cn", "zh", "chi": return 0
        case "cht", "tc", "zh-tw", "zh-hk": return 1
        case "en", "eng": return 2
        case .some: return 3
        case nil: return 4
        }
    }
}

/// 播放内核抽象协议，由 App 层的 `AVPlayerPlaybackEngine` 与 `VLCKitPlaybackEngine` 实现，并在核心层支持 Mock 测试。
@MainActor
public protocol PlaybackEngineProtocol: AnyObject {
    var state: PlaybackState { get }
    func open(source: PlaybackSource, startPositionMs: Int) async throws
    func play() async
    func pause() async
    func seek(toMs positionMs: Int) async
    func setRate(_ rate: Double) async
    func setVolume(_ volume: Int) async
    func selectAudioTrack(id: String) async
    func selectSubtitle(id: String?) async
    func addExternalSubtitle(uri: String, title: String) async
    func stop() async
    /// 彻底释放播放内核（退出播放页时调用）。
    func teardown() async
}

public extension PlaybackEngineProtocol {
    /// 默认等同于 `stop()`。
    func teardown() async {
        await stop()
    }
}

// MARK: - 播放源解析器（Local / Mounted SMB / Proxy SMB / WebDAV / Emby）

public enum PlaybackResolverError: Error, LocalizedError, Sendable {
    case smbNotConfigured(String)
    case localFileNotFound(String)
    case noPlayableSource
    case smbFileNotFound(String)
    case openListNotConnected
    case embyNotConnected
    case noEpisodes

    public var errorDescription: String? {
        switch self {
        case .smbNotConfigured(let msg): return msg
        case .localFileNotFound(let path): return "找不到媒体文件，请确认外置硬盘或网络共享已连接：\(path)"
        case .noPlayableSource: return "当前媒体条目没有可用的播放路径"
        case .smbFileNotFound(let path): return "在 SMB 共享上找不到该文件，可能已被移动或删除：\(path)"
        case .openListNotConnected: return "OpenList 源未配置或连接失败，请先在资源库中配置 OpenList 服务器"
        case .embyNotConnected: return "Emby 源未连接，请先在片源设置中登录 Emby / Jellyfin"
        case .noEpisodes: return "该剧暂无剧集，请先扫描片源或手动匹配元数据"
        }
    }
}

/// 根据 [Media]（兼容 `detailsJson["source"]` 与路径前缀）与来源配置，解析出播放器就绪的 [PlaybackSource]。
///
/// 解析顺序与 Flutter `PlaybackSourceResolver.resolve` 一致：SMB（优先本机挂载）→ WebDAV → Emby → 本地路径。
public final class PlaybackSourceResolver: Sendable {
    /// 外挂字幕转码上限（与 Flutter 一致：超过 16 MiB 的字幕不做内存转码）。
    public static let maxSubtitleBytes: Int64 = 16 * 1024 * 1024

    private let smbService: SmbService?
    private let proxyServer: LocalHttpRangeProxyServer?
    private let smbConfigProvider: (@Sendable () -> SmbConfig?)?
    private let smbConfigForHost: (@Sendable (String) -> SmbConfig?)?
    private let webDavConfigProvider: (@Sendable () -> WebDavConfig?)?
    private let openListConfigForBase: (@Sendable (String) -> OpenListConfig?)?
    private let embyService: EmbyService?
    private let embySessionProvider: (@Sendable () async throws -> EmbySession?)?
    private let webDavServiceFactory: (@Sendable (WebDavConfig) -> WebDavService)?
    private let openListServiceFactory: (@Sendable (OpenListConfig) -> OpenListService)?

    /// - Parameter smbConfigForHost: 按主机查找已保存的 SMB 凭据（多台 NAS 时避免拿错账号）；
    ///   未提供或返回 `nil` 时回退到 `smbConfigProvider`。
    public init(
        smbService: SmbService? = nil,
        proxyServer: LocalHttpRangeProxyServer? = nil,
        smbConfigProvider: (@Sendable () -> SmbConfig?)? = nil,
        webDavConfigProvider: (@Sendable () -> WebDavConfig?)? = nil,
        embyService: EmbyService? = nil,
        embySessionProvider: (@Sendable () async throws -> EmbySession?)? = nil,
        smbConfigForHost: (@Sendable (String) -> SmbConfig?)? = nil,
        webDavServiceFactory: (@Sendable (WebDavConfig) -> WebDavService)? = nil,
        openListConfigForBase: (@Sendable (String) -> OpenListConfig?)? = nil,
        openListServiceFactory: (@Sendable (OpenListConfig) -> OpenListService)? = nil
    ) {
        self.smbService = smbService
        self.proxyServer = proxyServer
        self.smbConfigProvider = smbConfigProvider
        self.smbConfigForHost = smbConfigForHost
        self.webDavConfigProvider = webDavConfigProvider
        self.openListConfigForBase = openListConfigForBase
        self.embyService = embyService
        self.embySessionProvider = embySessionProvider
        self.webDavServiceFactory = webDavServiceFactory
        self.openListServiceFactory = openListServiceFactory
    }

    /// 根据媒体记录及可选分集覆盖路径解析最终播放流地址与外挂字幕。
    public func resolve(media: Media, episode: Episode? = nil) async throws -> PlaybackSource {
        let effectiveMedia = episode.map { MediaSourceMetadata.episodePlayableMedia(episode: $0, show: media) } ?? media

        // 1. SMB 来源（兼容 detailsJson["source"] 与 smb:// 前缀，支持 macOS /Volumes 本地直读及 SMB2 -> HTTP Proxy）
        if let smbSource = MediaSourceMetadata.smbSourceFor(effectiveMedia) {
            let playPath = SmbService.normalizePlayPath(smbSource.path)
            if let localMount = SmbService.localMountPathIfExists(share: smbSource.share, path: playPath) {
                return PlaybackSource(
                    uri: URL(fileURLWithPath: localMount).absoluteString,
                    subtitles: Self.localSidecarSubtitles(for: localMount),
                    sourceKind: .local,
                    prefersVlcEngine: true
                )
            }
            return try await resolveSmbStream(source: smbSource, playPath: playPath, fallbackUri: effectiveMedia.path)
        }

        // 2. WebDAV 来源
        if let davSource = MediaSourceMetadata.webDavSourceFor(effectiveMedia) {
            let cfg = webDavConfigProvider?()
            // 优先用当前配置的根地址与凭据；凭据被清空或来自缓存条目时回退到入库时记录的根地址。
            let base = (cfg.map { !$0.baseUrl.isEmpty } ?? false) ? cfg!.baseUrl : davSource.baseUrl
            let resolvedUri = WebDavService.buildFileUrl(baseUrl: base, relativePath: davSource.path)
            var headers: [String: String] = [:]
            if let auth = cfg?.authorizationHeader {
                headers["Authorization"] = auth
            }
            let subs = await findWebDavSubtitles(base: base, mediaPath: davSource.path, config: cfg)
            return PlaybackSource(
                uri: resolvedUri,
                httpHeaders: headers,
                subtitles: subs,
                sourceKind: .webdav,
                prefersVlcEngine: true
            )
        }

        // 2.5 OpenList 来源（实时换取带 sign 的直链、网盘自定义 Header 与同目录外挂字幕）
        if let olSource = MediaSourceMetadata.openListSourceFor(effectiveMedia) {
            return try await resolveOpenListStream(source: olSource)
        }

        // 3. Emby / Jellyfin 来源
        if let embySource = MediaSourceMetadata.embySourceFor(effectiveMedia) {
            return try await resolveEmbyStream(itemId: embySource.itemId)
        }

        let targetPath = effectiveMedia.fullPath?.isEmpty == false ? effectiveMedia.fullPath! : effectiveMedia.path
        guard !targetPath.isEmpty else {
            throw PlaybackResolverError.noPlayableSource
        }
        // 剧集占位 id（`tv:…`）不是可播放文件，调用方必须先选定具体分集。
        if targetPath.hasPrefix("tv:") {
            throw PlaybackResolverError.noEpisodes
        }

        if targetPath.hasPrefix("emby://") {
            let itemId = String(targetPath.dropFirst("emby://".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return try await resolveEmbyStream(itemId: itemId)
        }

        if targetPath.hasPrefix("webdav://") || targetPath.hasPrefix("webdavs://")
            || targetPath.hasPrefix("http://") || targetPath.hasPrefix("https://") {
            let cfg = webDavConfigProvider?()
            var headers: [String: String] = [:]
            let resolvedUri: String
            if targetPath.hasPrefix("webdav://") || targetPath.hasPrefix("webdavs://") {
                let secure = targetPath.hasPrefix("webdavs://")
                let subPath = String(targetPath.dropFirst(secure ? "webdavs://".count : "webdav://".count))
                if let cfg, !cfg.baseUrl.isEmpty {
                    resolvedUri = WebDavService.buildFileUrl(baseUrl: cfg.baseUrl, relativePath: subPath)
                    if let auth = cfg.authorizationHeader {
                        headers["Authorization"] = auth
                    }
                } else {
                    resolvedUri = (secure ? "https://" : "http://") + subPath
                }
            } else {
                resolvedUri = targetPath
                // 只有直链确实落在已配置的 WebDAV 根地址下才附带凭据，避免把账号发给无关主机。
                if let cfg, let auth = cfg.authorizationHeader, Self.url(targetPath, isUnder: cfg.baseUrl) {
                    headers["Authorization"] = auth
                }
            }
            return PlaybackSource(uri: resolvedUri, httpHeaders: headers, sourceKind: .webdav, prefersVlcEngine: true)
        }

        // 4. 本地文件路径（若来自跨端记录的 `/Volumes/<share>/...` 且本机不存在，则在已配 SMB 时自动回退到 SMB2 流式读取）
        let localPath: String
        if targetPath.hasPrefix("file://"), let fileUrl = URL(string: targetPath) {
            localPath = fileUrl.path
        } else {
            localPath = targetPath
        }
        if !FileManager.default.fileExists(atPath: localPath),
           localPath.hasPrefix("/Volumes/"),
           let storedSmb = smbConfigProvider?(),
           !storedSmb.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           smbService != nil, proxyServer != nil {
            let playPath = "/" + String(localPath.dropFirst("/Volumes/".count))
            let firstSeg = playPath.split(separator: "/").first.map(String.init) ?? ""
            let remapped = SmbMediaSource(
                host: storedSmb.host,
                path: playPath,
                share: firstSeg,
                domain: storedSmb.domain,
                username: storedSmb.username
            )
            return try await resolveSmbStream(source: remapped, playPath: playPath, fallbackUri: localPath)
        }

        return PlaybackSource(
            uri: URL(fileURLWithPath: localPath).absoluteString,
            subtitles: Self.localSidecarSubtitles(for: localPath),
            sourceKind: .local,
            prefersVlcEngine: true
        )
    }

    // MARK: SMB

    private func resolveSmbStream(
        source: SmbMediaSource,
        playPath: String,
        fallbackUri: String
    ) async throws -> PlaybackSource {
        if let smbService {
            try await ensureSmbConnected(service: smbService, source: source)
        }
        guard let proxyServer else {
            return PlaybackSource(uri: fallbackUri, sourceKind: .smb, prefersVlcEngine: true)
        }
        if let smbService {
            // 起播前先确认文件可打开：否则播放器只会拿到一个笼统的 HTTP 500。
            do {
                _ = try await smbService.length(of: playPath)
            } catch SmbServiceError.fileNotFound {
                throw PlaybackResolverError.smbFileNotFound(playPath)
            }
        }
        try await proxyServer.start()
        let subtitles = await findSmbSubtitles(playPath: playPath, proxy: proxyServer)
        let displayName = (playPath as NSString).lastPathComponent
        let playUrl = await proxyServer.urlFor(sourceId: playPath, displayName: displayName) ?? fallbackUri
        return PlaybackSource(
            uri: playUrl,
            subtitles: subtitles,
            sourceKind: .smb,
            prefersVlcEngine: true
        )
    }

    /// 冷启动后按需用已保存的凭据重连目标 NAS（对齐 Flutter `_ensureSmbConnected`）。
    private func ensureSmbConnected(service: SmbService, source: SmbMediaSource) async throws {
        let activeCfg = await service.config
        let isConnected = await service.isConnected
        if isConnected, let activeCfg, activeCfg.host.caseInsensitiveCompare(source.host) == .orderedSame {
            return
        }

        let wantedHost = source.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = (wantedHost.isEmpty ? nil : smbConfigForHost?(wantedHost)) ?? smbConfigProvider?()
        guard let stored, !stored.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlaybackResolverError.smbNotConfigured("SMB 源未连接，请先在设置或资源库中配置 SMB 凭据")
        }

        let targetHost = wantedHost.isEmpty ? stored.host : wantedHost
        if stored.host.caseInsensitiveCompare(targetHost) != .orderedSame {
            // 已保存的凭据属于另一台 NAS——不要悄悄拿去登录别的主机。
            throw PlaybackResolverError.smbNotConfigured(
                "该片源位于 \(targetHost)，但已保存的 SMB 凭据属于 \(stored.host)，请先添加对应的 SMB 源"
            )
        }

        // 播放路径始终以共享名开头（`/share/dir/file`），连接时不绑定默认共享，
        // 否则同一会话内切换到另一个共享上的影片会被错误地拼到旧共享下。
        let effectiveCfg = SmbConfig(
            host: targetHost,
            port: stored.port,
            username: stored.username.isEmpty ? (source.username.isEmpty ? "guest" : source.username) : stored.username,
            password: stored.password,
            domain: stored.domain.isEmpty ? source.domain : stored.domain,
            share: ""
        )
        do {
            try await service.connect(effectiveCfg)
        } catch {
            throw PlaybackResolverError.smbNotConfigured("SMB 源连接失败：\(error.localizedDescription)")
        }
    }

    private func findSmbSubtitles(playPath: String, proxy: LocalHttpRangeProxyServer) async -> [PlaybackSubtitleSource] {
        guard let smbService else { return [] }
        let parentDir = (playPath as NSString).deletingLastPathComponent
        guard !parentDir.isEmpty,
              let entries = try? await smbService.listDirectory(path: parentDir) else {
            return []
        }
        let siblingPaths = entries.filter { !$0.isDirectory }.map(\.path)
        let matched = ExternalSubtitleFinder.findAmongSiblings(mediaPath: playPath, siblingPaths: siblingPaths)
        var sources: [PlaybackSubtitleSource] = []
        for sub in matched {
            let filename = (sub.path as NSString).lastPathComponent
            let title = ExternalSubtitleFinder.playerLabel(fileName: filename, language: sub.languageHint)
            if let size = try? await smbService.length(of: sub.path),
               size > 0, size <= Self.maxSubtitleBytes,
               let rawData = try? await smbService.read(sourceId: sub.path, start: 0, end: size - 1),
               !rawData.isEmpty {
                let utf8Data = SubtitleTextNormalizer.toUtf8Data(rawData)
                if let urlStr = await proxy.urlForBytes(utf8Data, displayName: filename) {
                    sources.append(PlaybackSubtitleSource(uri: urlStr, title: title, language: sub.languageHint))
                    continue
                }
            }
            if let urlStr = await proxy.urlFor(sourceId: sub.path, displayName: filename) {
                sources.append(PlaybackSubtitleSource(uri: urlStr, title: title, language: sub.languageHint))
            }
        }
        return sources
    }

    // MARK: WebDAV

    private func findWebDavSubtitles(
        base: String,
        mediaPath: String,
        config: WebDavConfig?
    ) async -> [PlaybackSubtitleSource] {
        guard let config else { return [] }
        let service = webDavServiceFactory?(config) ?? WebDavService(config: config)
        let normalizedMediaPath = mediaPath.hasPrefix("/") ? mediaPath : "/\(mediaPath)"
        let dirPath = (normalizedMediaPath as NSString).deletingLastPathComponent
        // `listDir` 返回相对 WebDAV 根地址的路径（`listDirectory` 是服务器绝对路径，根地址带路径前缀时会被拼两遍）。
        guard let entries = try? await service.listDir(dirPath) else { return [] }
        let matched = ExternalSubtitleFinder.findAmongSiblings(
            mediaPath: normalizedMediaPath,
            siblingPaths: entries.filter { !$0.isDirectory }.map(\.path)
        )
        var results: [PlaybackSubtitleSource] = []
        for sub in matched {
            let subRel = sub.path.hasPrefix("/") ? sub.path : "/\(sub.path)"
            let name = (subRel as NSString).lastPathComponent
            let title = ExternalSubtitleFinder.playerLabel(fileName: name, language: sub.languageHint)
            if let proxyServer,
               let len = try? await service.length(of: subRel),
               len > 0, len <= Self.maxSubtitleBytes,
               let rawData = try? await service.read(sourceId: subRel, start: 0, end: len - 1),
               !rawData.isEmpty,
               (try? await proxyServer.start()) != nil {
                let utf8Data = SubtitleTextNormalizer.toUtf8Data(rawData)
                if let proxiedUrl = await proxyServer.urlForBytes(utf8Data, displayName: name) {
                    results.append(PlaybackSubtitleSource(uri: proxiedUrl, title: title, language: sub.languageHint))
                    continue
                }
            }
            results.append(
                PlaybackSubtitleSource(
                    uri: WebDavService.buildFileUrl(baseUrl: base, relativePath: subRel),
                    title: title,
                    language: sub.languageHint
                )
            )
        }
        return results
    }

    private static func url(_ candidate: String, isUnder base: String) -> Bool {
        guard let baseUrl = WebDavService.normalizeBaseUrl(base),
              let target = URL(string: candidate) ?? URL(string: candidate.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "") else {
            return false
        }
        guard baseUrl.scheme?.lowercased() == target.scheme?.lowercased(),
              baseUrl.host?.lowercased() == target.host?.lowercased(),
              (baseUrl.port ?? -1) == (target.port ?? -1) else {
            return false
        }
        let basePath = baseUrl.path.hasSuffix("/") ? baseUrl.path : baseUrl.path + "/"
        return (target.path + "/").hasPrefix(basePath) || baseUrl.path.isEmpty || baseUrl.path == "/"
    }

    // MARK: OpenList

    private func resolveOpenListStream(source: OpenListMediaSource) async throws -> PlaybackSource {
        let cfg = openListConfigForBase?(source.baseUrl) ?? OpenListConfig(baseUrl: source.baseUrl)
        guard !cfg.normalizedBaseUrl.isEmpty else {
            throw PlaybackResolverError.openListNotConnected
        }
        let service = openListServiceFactory?(cfg) ?? OpenListService(config: cfg)
        let info = try await service.getFileInfo(source.path)
        let subtitles = await findOpenListSubtitles(mediaPath: source.path, service: service)
        return PlaybackSource(
            uri: info.rawUrl,
            httpHeaders: info.headers,
            subtitles: subtitles,
            sourceKind: .openlist,
            prefersVlcEngine: true
        )
    }

    private func findOpenListSubtitles(mediaPath: String, service: OpenListService) async -> [PlaybackSubtitleSource] {
        let normalized = OpenListService.normalizeFilePath(mediaPath)
        let parentDir = (normalized as NSString).deletingLastPathComponent
        guard let entries = try? await service.listDir(parentDir.isEmpty ? "/" : parentDir) else { return [] }
        let matched = ExternalSubtitleFinder.findAmongSiblings(
            mediaPath: normalized,
            siblingPaths: entries.filter { !$0.isDirectory }.map(\.path)
        )
        var results: [PlaybackSubtitleSource] = []
        for sub in matched {
            let name = (sub.path as NSString).lastPathComponent
            let title = ExternalSubtitleFinder.playerLabel(fileName: name, language: sub.languageHint)
            if let subInfo = try? await service.getFileInfo(sub.path), !subInfo.rawUrl.isEmpty {
                results.append(PlaybackSubtitleSource(uri: subInfo.rawUrl, title: title, language: sub.languageHint))
            }
        }
        return results
    }

    // MARK: Emby

    private func resolveEmbyStream(itemId: String) async throws -> PlaybackSource {
        guard let embyService, let session = try await embySessionProvider?() else {
            throw PlaybackResolverError.embyNotConnected
        }
        let streamUrl = embyService.streamUrl(session: session, itemId: itemId)
        return PlaybackSource(uri: streamUrl, sourceKind: .emby, prefersVlcEngine: true)
    }

    // MARK: 本地

    /// 同目录外挂字幕（保持原始文件 URI；编码归一化在挂载字幕时由 `SubtitleFileNormalizer` 完成）。
    static func localSidecarSubtitles(for localPath: String) -> [PlaybackSubtitleSource] {
        ExternalSubtitleFinder.findForLocalVideo(localPath).map { sub in
            PlaybackSubtitleSource(
                uri: sub.uriString,
                title: ExternalSubtitleFinder.playerLabel(
                    fileName: (sub.path as NSString).lastPathComponent,
                    language: sub.languageHint
                ),
                language: sub.languageHint
            )
        }
    }
}

// MARK: - 播放协调器（进度持久化与观影事件联动）

/// 协调播放引擎启动、断点续播加载、进度定时保存与个人记忆事件写入。
@MainActor
public final class PlaybackCoordinator {
    private let progressRepository: PlaybackProgressRepository
    private let watchEventRepository: WatchEventRepository?
    private let resolver: PlaybackSourceResolver
    private var lastPersistedMs: Int = -1

    public init(
        progressRepository: PlaybackProgressRepository,
        watchEventRepository: WatchEventRepository? = nil,
        resolver: PlaybackSourceResolver
    ) {
        self.progressRepository = progressRepository
        self.watchEventRepository = watchEventRepository
        self.resolver = resolver
    }

    /// 准备播放源，读取上次断点（若已完播或不足阈值则从 0 开始），并记录启动观影事件。
    public func prepareAndOpen(
        media: Media,
        episode: Episode? = nil,
        startOffsetOverrideMs: Int? = nil,
        using engine: PlaybackEngineProtocol
    ) async throws -> (source: PlaybackSource, resumeMs: Int) {
        let progressKey = episode?.id ?? media.id
        let existing = try await progressRepository.getProgress(mediaId: progressKey)
        let resumeMs: Int
        if let startOffsetOverrideMs {
            resumeMs = max(0, startOffsetOverrideMs)
        } else {
            resumeMs = (existing?.hasResumePoint == true) ? (existing?.positionMs ?? 0) : 0
        }
        let source = try await resolver.resolve(media: media, episode: episode)

        try await engine.open(source: source, startPositionMs: resumeMs)
        if let preferredSub = SubtitlePreference.selectPreferredSubtitle(from: source.subtitles) {
            // 外挂字幕要走「挂载」而不是按内嵌轨 id 选择。
            await engine.addExternalSubtitle(uri: preferredSub.uri, title: preferredSub.title)
        }
        await engine.play()

        if let watchEventRepository {
            try? await watchEventRepository.record(
                WatchEvent(
                    mediaId: media.id,
                    episodeId: episode?.id,
                    kind: resumeMs > 0 ? .resumed : .started,
                    positionMs: resumeMs,
                    durationMs: existing?.durationMs ?? 0
                )
            )
        }
        lastPersistedMs = resumeMs
        return (source, resumeMs)
    }

    /// 在播放心跳或暂停/退出时记录最新播放进度（带 5 秒节流，强制保存或完播不受节流限制）。
    public func persistProgress(
        media: Media,
        episode: Episode? = nil,
        positionMs: Int,
        durationMs: Int,
        force: Bool = false
    ) async throws {
        let progressKey = episode?.id ?? media.id
        let finished = durationMs > 0 && positionMs >= Int(Double(durationMs) * 0.95)
        if !force && !finished && lastPersistedMs >= 0 && abs(positionMs - lastPersistedMs) < 5_000 {
            return
        }
        let saved = try await progressRepository.saveProgress(
            mediaId: progressKey,
            positionMs: positionMs,
            durationMs: durationMs,
            completed: finished
        )
        if saved != nil {
            lastPersistedMs = positionMs
            if finished, let watchEventRepository {
                try? await watchEventRepository.record(
                    WatchEvent(
                        mediaId: media.id,
                        episodeId: episode?.id,
                        kind: .completed,
                        positionMs: positionMs,
                        durationMs: durationMs
                    )
                )
            }
        }
    }
}
