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
    public var volume: Int
    public var rate: Double
    public var audioTracks: [PlaybackTrack]
    public var subtitleTracks: [PlaybackTrack]
    public var selectedSubtitleId: String?
    public var selectedAudioId: String?
    public var errorMessage: String?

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
        errorMessage: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.isCompleted = isCompleted
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.volume = min(100, max(0, volume))
        self.rate = rate
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.selectedSubtitleId = selectedSubtitleId
        self.selectedAudioId = selectedAudioId
        self.errorMessage = errorMessage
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
}

// MARK: - 播放源解析器（Local / Mounted SMB / Proxy SMB / WebDAV / Emby）

public enum PlaybackResolverError: Error, LocalizedError, Sendable {
    case smbNotConfigured(String)
    case localFileNotFound(String)
    case noPlayableSource

    public var errorDescription: String? {
        switch self {
        case .smbNotConfigured(let msg): return msg
        case .localFileNotFound(let path): return "找不到媒体文件，请确认外置硬盘或网络共享已连接：\(path)"
        case .noPlayableSource: return "当前媒体条目没有可用的播放路径"
        }
    }
}

/// 根据 [Media]（兼容 `detailsJson["source"]` 与路径前缀）与来源配置，解析出播放器就绪的 [PlaybackSource]。
public final class PlaybackSourceResolver: Sendable {
    private let smbService: SmbService?
    private let proxyServer: LocalHttpRangeProxyServer?
    private let smbConfigProvider: (@Sendable () -> SmbConfig?)?
    private let webDavConfigProvider: (@Sendable () -> WebDavConfig?)?
    private let embyService: EmbyService?
    private let embySessionProvider: (@Sendable () async throws -> EmbySession?)?

    public init(
        smbService: SmbService? = nil,
        proxyServer: LocalHttpRangeProxyServer? = nil,
        smbConfigProvider: (@Sendable () -> SmbConfig?)? = nil,
        webDavConfigProvider: (@Sendable () -> WebDavConfig?)? = nil,
        embyService: EmbyService? = nil,
        embySessionProvider: (@Sendable () async throws -> EmbySession?)? = nil
    ) {
        self.smbService = smbService
        self.proxyServer = proxyServer
        self.smbConfigProvider = smbConfigProvider
        self.webDavConfigProvider = webDavConfigProvider
        self.embyService = embyService
        self.embySessionProvider = embySessionProvider
    }

    /// 根据媒体记录及可选分集覆盖路径解析最终播放流地址与外挂字幕。
    public func resolve(media: Media, episode: Episode? = nil) async throws -> PlaybackSource {
        let effectiveMedia = episode.map { MediaSourceMetadata.episodePlayableMedia(episode: $0, show: media) } ?? media

        // 1. SMB 来源（兼容 detailsJson["source"] 与 smb:// 前缀，支持 macOS /Volumes 本地直读及 SMB2 -> HTTP Proxy）
        if let smbSource = MediaSourceMetadata.smbSourceFor(effectiveMedia) {
            let playPath = SmbService.normalizePlayPath(smbSource.path)
            if let localMount = SmbService.localMountPathIfExists(share: smbSource.share, path: playPath) {
                let subs = await buildNormalizedLocalSubtitles(for: localMount)
                return PlaybackSource(
                    uri: URL(fileURLWithPath: localMount).absoluteString,
                    subtitles: subs,
                    sourceKind: .local,
                    prefersVlcEngine: true
                )
            }

            if let smbService {
                try await ensureSmbConnected(service: smbService, source: smbSource)
            }
            guard let proxyServer else {
                return PlaybackSource(uri: effectiveMedia.path, sourceKind: .smb, prefersVlcEngine: true)
            }
            try await proxyServer.start()
            let subtitles = await findSmbSubtitles(playPath: playPath, proxy: proxyServer)
            let displayName = (playPath as NSString).lastPathComponent
            let playUrl = await proxyServer.urlFor(sourceId: playPath, displayName: displayName) ?? effectiveMedia.path
            return PlaybackSource(
                uri: playUrl,
                subtitles: subtitles,
                sourceKind: .smb,
                prefersVlcEngine: true
            )
        }

        // 2. WebDAV 来源
        if let davSource = MediaSourceMetadata.webDavSourceFor(effectiveMedia) {
            let cfg = webDavConfigProvider?()
            let base = (cfg != nil && !cfg!.baseUrl.isEmpty) ? cfg!.baseUrl : davSource.baseUrl
            let cleanBase = base.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
            let sub = davSource.path.hasPrefix("/") ? davSource.path : "/\(davSource.path)"
            let resolvedUri = "\(cleanBase)\(sub)"
            var headers: [String: String] = [:]
            if let auth = cfg?.authorizationHeader {
                headers["Authorization"] = auth
            }
            let subs = await findWebDavSubtitles(base: cleanBase, mediaPath: sub, config: cfg, proxy: proxyServer)
            return PlaybackSource(
                uri: resolvedUri,
                httpHeaders: headers,
                subtitles: subs,
                sourceKind: .webdav,
                prefersVlcEngine: true
            )
        }

        // 3. Emby / Jellyfin 来源
        if let embySource = MediaSourceMetadata.embySourceFor(effectiveMedia) {
            if let embyService, let session = try await embySessionProvider?() {
                let streamUrl = embyService.streamUrl(session: session, itemId: embySource.itemId)
                return PlaybackSource(uri: streamUrl, sourceKind: .emby, prefersVlcEngine: true)
            }
        }

        let targetPath = effectiveMedia.fullPath?.isEmpty == false ? effectiveMedia.fullPath! : effectiveMedia.path
        guard !targetPath.isEmpty else {
            throw PlaybackResolverError.noPlayableSource
        }

        if targetPath.hasPrefix("emby://") {
            let itemId = String(targetPath.dropFirst("emby://".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let embyService, let session = try await embySessionProvider?() {
                let url = embyService.streamUrl(session: session, itemId: itemId)
                return PlaybackSource(uri: url, sourceKind: .emby, prefersVlcEngine: true)
            }
            return PlaybackSource(uri: targetPath, sourceKind: .emby, prefersVlcEngine: true)
        }

        if targetPath.hasPrefix("webdav://") || targetPath.hasPrefix("http://") || targetPath.hasPrefix("https://") {
            let cfg = webDavConfigProvider?()
            var headers: [String: String] = [:]
            if let auth = cfg?.authorizationHeader {
                headers["Authorization"] = auth
            }
            let resolvedUri: String
            if targetPath.hasPrefix("webdav://"), let cfg, !cfg.baseUrl.isEmpty {
                let subPath = String(targetPath.dropFirst("webdav://".count))
                let base = cfg.baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
                resolvedUri = subPath.hasPrefix("/") ? "\(base)\(subPath)" : "\(base)/\(subPath)"
            } else {
                resolvedUri = targetPath.replacingOccurrences(of: "webdav://", with: "http://")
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
           !storedSmb.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let playPath = "/" + String(localPath.dropFirst("/Volumes/".count))
            let firstSeg = playPath.split(separator: "/").first.map(String.init) ?? ""
            let remapped = SmbMediaSource(
                host: storedSmb.host,
                path: playPath,
                share: firstSeg,
                domain: storedSmb.domain,
                username: storedSmb.username
            )
            if let smbService {
                try await ensureSmbConnected(service: smbService, source: remapped)
            }
            if let proxyServer {
                try await proxyServer.start()
                let subtitles = await findSmbSubtitles(playPath: playPath, proxy: proxyServer)
                let displayName = (playPath as NSString).lastPathComponent
                let playUrl = await proxyServer.urlFor(sourceId: playPath, displayName: displayName) ?? localPath
                return PlaybackSource(
                    uri: playUrl,
                    subtitles: subtitles,
                    sourceKind: .smb,
                    prefersVlcEngine: true
                )
            }
        }

        let subtitleSources = await buildNormalizedLocalSubtitles(for: localPath)
        let fileUrl = URL(fileURLWithPath: localPath).absoluteString
        return PlaybackSource(
            uri: fileUrl,
            subtitles: subtitleSources,
            sourceKind: .local,
            prefersVlcEngine: true
        )
    }

    private func ensureSmbConnected(service: SmbService, source: SmbMediaSource) async throws {
        let activeCfg = await service.config
        let isConnected = await service.isConnected
        if isConnected, let activeCfg, activeCfg.host.caseInsensitiveCompare(source.host) == .orderedSame {
            return
        }

        guard let stored = smbConfigProvider?(), !stored.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlaybackResolverError.smbNotConfigured("SMB 源未连接，请先在设置或资源库中配置 SMB 凭据")
        }

        let targetHost = source.host.isEmpty ? stored.host : source.host
        let effectiveCfg = SmbConfig(
            host: targetHost,
            port: stored.port,
            username: stored.username.isEmpty ? (source.username.isEmpty ? "guest" : source.username) : stored.username,
            password: stored.password,
            domain: stored.domain.isEmpty ? source.domain : stored.domain,
            share: stored.share.isEmpty ? source.share : stored.share
        )
        try await service.connect(effectiveCfg)
    }

    private func buildNormalizedLocalSubtitles(for localPath: String) async -> [PlaybackSubtitleSource] {
        let sidecars = ExternalSubtitleFinder.findForLocalVideo(localPath)
        var result: [PlaybackSubtitleSource] = []
        for sub in sidecars {
            if let proxyServer,
               let rawData = try? Data(contentsOf: URL(fileURLWithPath: sub.path)),
               !rawData.isEmpty {
                let utf8Data = SubtitleTextNormalizer.toUtf8Data(rawData)
                try? await proxyServer.start()
                if let normalizedUrl = await proxyServer.urlForBytes(
                    utf8Data,
                    displayName: URL(fileURLWithPath: sub.path).lastPathComponent
                ) {
                    result.append(PlaybackSubtitleSource(uri: normalizedUrl, title: sub.label, language: sub.languageHint))
                    continue
                }
            }
            result.append(PlaybackSubtitleSource(uri: sub.uriString, title: sub.label, language: sub.languageHint))
        }
        return result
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
            if let size = try? await smbService.length(of: sub.path),
               size > 0, size <= 16 * 1024 * 1024,
               let rawData = try? await smbService.read(sourceId: sub.path, start: 0, end: size - 1),
               !rawData.isEmpty {
                let utf8Data = SubtitleTextNormalizer.toUtf8Data(rawData)
                let filename = (sub.path as NSString).lastPathComponent
                if let urlStr = await proxy.urlForBytes(utf8Data, displayName: filename) {
                    sources.append(PlaybackSubtitleSource(uri: urlStr, title: sub.label, language: sub.languageHint))
                    continue
                }
            }
            let fallbackName = (sub.path as NSString).lastPathComponent
            if let urlStr = await proxy.urlFor(sourceId: sub.path, displayName: fallbackName) {
                sources.append(PlaybackSubtitleSource(uri: urlStr, title: sub.label, language: sub.languageHint))
            }
        }
        return sources
    }

    private func findWebDavSubtitles(
        base: String,
        mediaPath: String,
        config: WebDavConfig?,
        proxy: LocalHttpRangeProxyServer?
    ) async -> [PlaybackSubtitleSource] {
        guard let config else { return [] }
        let service = WebDavService(config: config)
        let dirPath = (mediaPath as NSString).deletingLastPathComponent
        guard let entries = try? await service.listDirectory(path: dirPath) else { return [] }
        let matched = ExternalSubtitleFinder.findAmongSiblings(
            mediaPath: mediaPath,
            siblingPaths: entries.filter { !$0.isDirectory }.map(\.path)
        )
        var results: [PlaybackSubtitleSource] = []
        for sub in matched {
            let subRel = sub.path.hasPrefix("/") ? sub.path : "/\(sub.path)"
            if let proxy,
               let len = try? await service.length(of: subRel),
               len > 0, len <= 16 * 1024 * 1024,
               let rawData = try? await service.read(sourceId: subRel, start: 0, end: len - 1) {
                try? await proxy.start()
                let utf8Data = SubtitleTextNormalizer.toUtf8Data(rawData)
                let name = (subRel as NSString).lastPathComponent
                if let proxiedUrl = await proxy.urlForBytes(utf8Data, displayName: name) {
                    results.append(PlaybackSubtitleSource(uri: proxiedUrl, title: sub.label, language: sub.languageHint))
                    continue
                }
            }
            results.append(PlaybackSubtitleSource(uri: "\(base)\(subRel)", title: sub.label, language: sub.languageHint))
        }
        return results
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
            await engine.selectSubtitle(id: preferredSub.id)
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
