import Foundation

// MARK: - 播放器源与字幕模型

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
    public var positionMs: Int
    public var durationMs: Int
    public var rate: Double
    public var selectedSubtitleId: String?
    public var selectedAudioId: String?
    public var errorMessage: String?

    public init(
        isPlaying: Bool = false,
        isBuffering: Bool = false,
        positionMs: Int = 0,
        durationMs: Int = 0,
        rate: Double = 1.0,
        selectedSubtitleId: String? = nil,
        selectedAudioId: String? = nil,
        errorMessage: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.positionMs = max(0, positionMs)
        self.durationMs = max(0, durationMs)
        self.rate = rate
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

/// 播放内核抽象协议，由 App 层的 `AVPlayerEngine` 与 `VLCKitEngine` 实现，并在核心层支持 Mock 测试。
@MainActor
public protocol PlaybackEngineProtocol: AnyObject {
    var state: PlaybackState { get }
    func open(source: PlaybackSource, startPositionMs: Int) async throws
    func play() async
    func pause() async
    func seek(toMs positionMs: Int) async
    func setRate(_ rate: Double) async
    func selectSubtitle(id: String?) async
    func stop() async
}

// MARK: - 播放源解析器（Local / Mounted SMB / Proxy SMB / WebDAV / Emby）

/// 根据 [Media] 及其路径前缀与来源配置，解析出播放器就绪的 [PlaybackSource]。
public final class PlaybackSourceResolver: Sendable {
    private let smbService: SmbService?
    private let proxyServer: LocalHttpRangeProxyServer?
    private let webDavConfigProvider: (@Sendable () -> WebDavConfig?)?
    private let embyService: EmbyService?
    private let embySessionProvider: (@Sendable () async throws -> EmbySession?)?

    public init(
        smbService: SmbService? = nil,
        proxyServer: LocalHttpRangeProxyServer? = nil,
        webDavConfigProvider: (@Sendable () -> WebDavConfig?)? = nil,
        embyService: EmbyService? = nil,
        embySessionProvider: (@Sendable () async throws -> EmbySession?)? = nil
    ) {
        self.smbService = smbService
        self.proxyServer = proxyServer
        self.webDavConfigProvider = webDavConfigProvider
        self.embyService = embyService
        self.embySessionProvider = embySessionProvider
    }

    /// 根据媒体记录及可选分集覆盖路径解析最终播放流地址与外挂字幕。
    public func resolve(media: Media, episode: Episode? = nil) async throws -> PlaybackSource {
        let targetPath = episode?.fullPath ?? episode?.path ?? media.fullPath ?? media.path
        let ext = URL(fileURLWithPath: targetPath).pathExtension.lowercased()
        let vlcPreferredFormats: Set<String> = ["mkv", "avi", "wmv", "flv", "rmvb", "rm", "vob", "iso", "ts", "m2ts"]

        // 1. Emby / Jellyfin 资源（path 以 emby:// 开头或 detailsJson 含 embyItemId）
        if targetPath.hasPrefix("emby://") {
            let itemId = String(targetPath.dropFirst("emby://".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let embyService, let session = try await embySessionProvider?() {
                let url = embyService.streamUrl(session: session, itemId: itemId)
                return PlaybackSource(uri: url, sourceKind: .emby, prefersVlcEngine: vlcPreferredFormats.contains(ext))
            }
            return PlaybackSource(uri: targetPath, sourceKind: .emby, prefersVlcEngine: true)
        }

        // 2. SMB 共享资源（先检查 macOS 本地挂载，其次启用本地 HTTP Range Proxy）
        if targetPath.hasPrefix("smb://") {
            let parsed = URL(string: targetPath)
            let rawShare = parsed?.path.split(separator: "/").first.map(String.init) ?? ""
            if let localMount = SmbService.localMountPathIfExists(share: rawShare, path: targetPath) {
                let localSubs = ExternalSubtitleFinder.findForLocalVideo(localMount).map {
                    PlaybackSubtitleSource(uri: $0.uriString, title: $0.label, language: $0.languageHint)
                }
                return PlaybackSource(
                    uri: URL(fileURLWithPath: localMount).absoluteString,
                    subtitles: localSubs,
                    sourceKind: .local,
                    prefersVlcEngine: vlcPreferredFormats.contains(ext)
                )
            }
            if let smbService {
                _ = await smbService.isConnected
            }
            if let proxyServer {
                try await proxyServer.start()
                let playUrl = await proxyServer.urlFor(
                    sourceId: targetPath,
                    displayName: URL(fileURLWithPath: targetPath).lastPathComponent
                ) ?? targetPath
                return PlaybackSource(uri: playUrl, sourceKind: .smb, prefersVlcEngine: true)
            }
            return PlaybackSource(uri: targetPath, sourceKind: .smb, prefersVlcEngine: true)
        }

        // 3. WebDAV HTTP(S) 资源（附带 Basic Auth 请求头）
        if targetPath.hasPrefix("webdav://") || targetPath.hasPrefix("http://") || targetPath.hasPrefix("https://") {
            let resolvedUri: String
            var headers: [String: String] = [:]
            if let cfg = webDavConfigProvider?() {
                if let auth = cfg.authorizationHeader {
                    headers["Authorization"] = auth
                }
                if targetPath.hasPrefix("webdav://") {
                    let subPath = String(targetPath.dropFirst("webdav://".count))
                    let base = cfg.baseUrl.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
                    resolvedUri = subPath.hasPrefix("/") ? "\(base)\(subPath)" : "\(base)/\(subPath)"
                } else {
                    resolvedUri = targetPath
                }
            } else {
                resolvedUri = targetPath.replacingOccurrences(of: "webdav://", with: "http://")
            }
            return PlaybackSource(
                uri: resolvedUri,
                httpHeaders: headers,
                sourceKind: .webdav,
                prefersVlcEngine: vlcPreferredFormats.contains(ext)
            )
        }

        // 4. 本地磁盘文件 + 自动搜索同目录外挂字幕，并在代理可用时自动标准化 GBK -> UTF-8
        let sidecars = ExternalSubtitleFinder.findForLocalVideo(targetPath)
        var subtitleSources: [PlaybackSubtitleSource] = []
        for sub in sidecars {
            if let proxyServer,
               let rawData = try? Data(contentsOf: URL(fileURLWithPath: sub.path)),
               !rawData.isEmpty {
                let utf8Data = SubtitleTextNormalizer.toUtf8Data(rawData)
                try await proxyServer.start()
                if let normalizedUrl = await proxyServer.urlForBytes(
                    utf8Data,
                    displayName: URL(fileURLWithPath: sub.path).lastPathComponent
                ) {
                    subtitleSources.append(
                        PlaybackSubtitleSource(uri: normalizedUrl, title: sub.label, language: sub.languageHint)
                    )
                    continue
                }
            }
            subtitleSources.append(
                PlaybackSubtitleSource(uri: sub.uriString, title: sub.label, language: sub.languageHint)
            )
        }

        let fileUrl = URL(fileURLWithPath: targetPath).absoluteString
        return PlaybackSource(
            uri: fileUrl,
            subtitles: subtitleSources,
            sourceKind: .local,
            prefersVlcEngine: vlcPreferredFormats.contains(ext)
        )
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
        using engine: PlaybackEngineProtocol
    ) async throws -> (source: PlaybackSource, resumeMs: Int) {
        let progressKey = episode?.id ?? media.id
        let existing = try await progressRepository.getProgress(mediaId: progressKey)
        let resumeMs = (existing?.hasResumePoint == true) ? (existing?.positionMs ?? 0) : 0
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
