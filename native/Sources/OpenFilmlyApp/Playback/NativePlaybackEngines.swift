import AVFoundation
import CoreText
import Foundation
import Observation
import OpenFilmlyCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(MobileVLCKit)
import MobileVLCKit
#elseif canImport(VLCKit)
import VLCKit
#endif

// MARK: - 视频宿主视图

#if os(macOS)
/// 播放内核自持的视频宿主视图。
///
/// 不参与命中测试：单击 / 双击 / 悬停全部交给上层 SwiftUI 手势层
/// （对应 Flutter 桌面端 `platformViewHitTestable: false`）。
public final class PlayerVideoHostView: NSView {
    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func hitTest(_ point: NSPoint) -> NSView? { nil }
    override public var acceptsFirstResponder: Bool { false }
    override public var mouseDownCanMoveWindow: Bool { false }
}
#else
/// 播放内核自持的视频宿主视图（不接收触摸，手势由上层 SwiftUI 接管）。
public final class PlayerVideoHostView: UIView {
    override public init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
#endif

// MARK: - 苹果原生 AVFoundation 硬解播放内核（可选）

@MainActor
@Observable
public final class AVPlayerPlaybackEngine: PlaybackEngineProtocol {
    public private(set) var state = PlaybackState()
    @ObservationIgnored public let player = AVPlayer()

    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var bufferObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var wantsPlayback = false

    public init() {}

    public func open(source: PlaybackSource, startPositionMs: Int) async throws {
        await stop()
        state = PlaybackState(
            isPlaying: false,
            isBuffering: true,
            positionMs: startPositionMs,
            durationMs: 0,
            volume: state.volume,
            rate: state.rate
        )

        guard let url = PlaybackUrlBuilder.makeURL(from: source.uri) else {
            state.errorMessage = "媒体地址无效"
            state.isBuffering = false
            return
        }
        if url.isFileURL {
            // 将文件系统存在性探测移至后台线程，防止已断连的挂载卷卡死主线程。
            let exists = await Task.detached(priority: .userInitiated) {
                FileManager.default.fileExists(atPath: url.path)
            }.value
            guard !Task.isCancelled else { return }
            if !exists {
                state.errorMessage = "找不到媒体文件，请确认外置磁盘或网络共享已挂载"
                state.isBuffering = false
                return
            }
        }

        var options: [String: Any] = [:]
        if !source.httpHeaders.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = source.httpHeaders
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        // 提前缓存 30 秒前向流媒体，并允许暂停期间继续在后台缓冲，显著降低拖动与网络波动卡顿。
        item.preferredForwardBufferDuration = 30.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: item)
        player.volume = Float(state.volume) / 100.0

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                if seconds.isFinite, seconds >= 0 {
                    self.state.positionMs = Int(seconds * 1000)
                }
                if let duration = self.player.currentItem?.duration {
                    let durationSeconds = CMTimeGetSeconds(duration)
                    if durationSeconds.isFinite, durationSeconds > 0 {
                        self.state.durationMs = Int(durationSeconds * 1000)
                    }
                }
                self.state.isPlaying = self.player.rate > 0.01
                self.state.isBuffering = self.wantsPlayback
                    && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let newStatus = observed.status
            let errorText = observed.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch newStatus {
                case .readyToPlay:
                    self.state.isBuffering = false
                    await self.refreshTracks()
                case .failed:
                    self.state.isBuffering = false
                    self.state.errorMessage = errorText ?? "系统播放器无法解码当前格式"
                default:
                    break
                }
            }
        }

        bufferObservation = item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] observed, _ in
            let end = observed.loadedTimeRanges
                .map { CMTimeGetSeconds(CMTimeRangeGetEnd($0.timeRangeValue)) }
                .filter(\.isFinite)
                .max() ?? 0
            Task { @MainActor [weak self] in
                self?.state.bufferMs = Int(end * 1000)
            }
        }

        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] observed, _ in
            let newRate = observed.rate
            Task { @MainActor [weak self] in
                self?.state.isPlaying = newRate > 0.01
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.wantsPlayback = false
                self?.state.isCompleted = true
                self?.state.isPlaying = false
            }
        }

        if startPositionMs > 0 {
            await seek(toMs: startPositionMs)
        }
    }

    public func play() async {
        wantsPlayback = true
        if state.isCompleted {
            await seek(toMs: 0)
        }
        player.playImmediately(atRate: Float(state.rate))
        state.isPlaying = true
        state.isCompleted = false
    }

    public func pause() async {
        wantsPlayback = false
        player.pause()
        state.isPlaying = false
    }

    public func seek(toMs positionMs: Int) async {
        let target = CMTime(seconds: Double(max(0, positionMs)) / 1000.0, preferredTimescale: 600)
        _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        state.positionMs = max(0, positionMs)
        state.isCompleted = false
    }

    public func setRate(_ rate: Double) async {
        let clamped = min(4.0, max(0.25, rate))
        state.rate = clamped
        if state.isPlaying {
            player.rate = Float(clamped)
        }
    }

    public func setVolume(_ volume: Int) async {
        let clamped = min(100, max(0, volume))
        state.volume = clamped
        player.volume = Float(clamped) / 100.0
    }

    public func selectAudioTrack(id: String) async {
        state.selectedAudioId = id
        guard let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              let index = Int(id), index >= 0, index < group.options.count else {
            return
        }
        item.select(group.options[index], in: group)
    }

    public func selectSubtitle(id: String?) async {
        state.selectedSubtitleId = id
        state.selectedExternalSubtitleUri = nil
        guard let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else {
            return
        }
        guard let id, let index = Int(id), index >= 0, index < group.options.count else {
            item.select(nil, in: group)
            return
        }
        item.select(group.options[index], in: group)
    }

    /// AVPlayer 不支持运行时挂载 SRT / ASS 外挂字幕，这里保持为空操作（外挂字幕请使用 VLC 内核）。
    public func addExternalSubtitle(uri: String, title: String) async {}

    public func stop() async {
        wantsPlayback = false
        player.pause()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        rateObservation?.invalidate()
        rateObservation = nil
        bufferObservation?.invalidate()
        bufferObservation = nil
        player.replaceCurrentItem(with: nil)
        state.isPlaying = false
    }

    private func refreshTracks() async {
        guard let item = player.currentItem else { return }
        var audios: [PlaybackTrack] = []
        var subtitles: [PlaybackTrack] = []
        if let audioGroup = try? await item.asset.loadMediaSelectionGroup(for: .audible) {
            let selected = item.currentMediaSelection.selectedMediaOption(in: audioGroup)
            for (index, option) in audioGroup.options.enumerated() {
                let id = "\(index)"
                if option == selected { state.selectedAudioId = id }
                audios.append(
                    PlaybackTrack(
                        id: id,
                        index: index,
                        title: option.displayName,
                        language: option.locale?.language.languageCode?.identifier
                    )
                )
            }
        }
        if let subtitleGroup = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
            let selected = item.currentMediaSelection.selectedMediaOption(in: subtitleGroup)
            for (index, option) in subtitleGroup.options.enumerated() {
                let id = "\(index)"
                if option == selected { state.selectedSubtitleId = id }
                subtitles.append(
                    PlaybackTrack(
                        id: id,
                        index: index,
                        title: option.displayName,
                        language: option.locale?.language.languageCode?.identifier
                    )
                )
            }
        }
        state.audioTracks = audios
        state.subtitleTracks = subtitles
    }
}

// MARK: - 播放地址构造

enum PlaybackUrlBuilder {
    static func makeURL(from uri: String) -> URL? {
        let lower = uri.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("file://") {
            if let direct = URL(string: uri) { return direct }
            if let encoded = uri.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                return URL(string: encoded)
            }
            return nil
        }
        guard !uri.isEmpty else { return nil }
        return URL(fileURLWithPath: uri)
    }

    /// 把 `Authorization: Basic …` 头改写进 URL 的 userinfo（`https://user:pass@host/…`）。
    ///
    /// libVLC 的 HTTP 模块没有通用的自定义请求头选项，但会读取 URL 自带的凭据做 Basic 鉴权。
    static func embeddingBasicCredentials(in url: URL, headers: [String: String]) -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let authorization = headers.first(where: { $0.key.lowercased() == "authorization" })?.value,
              authorization.lowercased().hasPrefix("basic "),
              let decoded = Data(base64Encoded: String(authorization.dropFirst(6)).trimmingCharacters(in: .whitespaces)),
              let pair = String(data: decoded, encoding: .utf8),
              let colon = pair.firstIndex(of: ":"),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let user = String(pair[..<colon])
        let password = String(pair[pair.index(after: colon)...])
        guard !user.isEmpty else { return url }
        // 只保留 unreserved 字符，其余全部编码，避免 `@` `:` `/` 破坏 URL 结构。
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        components.percentEncodedUser = user.addingPercentEncoding(withAllowedCharacters: allowed)
        components.percentEncodedPassword = password.addingPercentEncoding(withAllowedCharacters: allowed)
        return components.url ?? url
    }
}

// MARK: - VLCKit 全能播放内核

/// VLCKit 播放内核（默认）。
///
/// 生命周期约定（对应线上崩溃 `libvlc_event_send` 空指针，以及命令行实测到的 libVLC 卡死场景）：
/// - 每次 `open` 都新建一个 `VLCMediaPlayer` 和它专属的 drawable 子视图；旧播放器先摘掉 delegate、
///   发出 stop，再交给 `PlayerRetirementPool` 等它真正停稳后才释放。旧播放器即使卡死也不会拖累新片。
/// - 视频宿主视图由内核自持，SwiftUI 只负责把它嵌进层级；视图被 SwiftUI 回收不会让 VLC 的 vout
///   拿到悬空指针。
/// - 引擎被直接丢弃（没走 `teardown`）时，播放器同样会被送进回收池，而不是在播放中硬释放。
@MainActor
@Observable
public final class VLCKitPlaybackEngine: NSObject, PlaybackEngineProtocol {
    public private(set) var state = PlaybackState()
    /// 后台回到前台刷新硬解会话期间为 true，配合静态截帧实现无黑屏平滑衔接。
    public private(set) var isRecoveringFromBackground = false
    #if canImport(UIKit)
    /// 退后台前截取的最后一帧静态画面，用于在后台切回前台解码器重建期间无缝定格。
    public private(set) var backgroundSnapshotImage: UIImage?
    #endif

    /// 内核自持的视频宿主视图（稳定不变；每个播放器实例在其中有自己的子视图）。
    @ObservationIgnored public let videoView = PlayerVideoHostView(frame: .zero)

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    /// 当前播放器及其 drawable 子视图。引擎被直接丢弃（没走 `teardown`）时，
    /// 由 `VLCPlayerSlot.deinit` 把播放器送进回收池，而不是在播放中硬释放。
    @ObservationIgnored private let slot = VLCPlayerSlot()
    private var player: VLCMediaPlayer? {
        get { slot.player }
        set { slot.player = newValue }
    }
    private var playerView: PlayerVideoHostView? {
        get { slot.view }
        set { slot.view = newValue }
    }
    #else
    @ObservationIgnored private let fallbackEngine = AVPlayerPlaybackEngine()
    #endif

    @ObservationIgnored private var statusTimer: Timer?
    @ObservationIgnored private var currentSource: PlaybackSource?
    @ObservationIgnored private var isNetworkMedia = false
    @ObservationIgnored private var pendingStartMs = 0
    @ObservationIgnored private var didApplyStartPosition = true
    @ObservationIgnored private var hasStartedPlayback = false
    @ObservationIgnored private var hasEnded = false
    @ObservationIgnored private var sawError = false
    /// 用户主动暂停（此时不显示缓冲圈，也不做卡顿判断）。
    @ObservationIgnored private var userPaused = false
    @ObservationIgnored private var lastAdvancePosition = -1
    @ObservationIgnored private var lastAdvanceAt = Date()
    /// 本片已做过几次「卡住后自动重新起播」。
    @ObservationIgnored private var stallRecoveries = 0
    @ObservationIgnored private var customError: String?
    @ObservationIgnored private var trackSignature = ""
    @ObservationIgnored private var lightweightTrackSignature = ""
    @ObservationIgnored private var lastTrackSyncAt: Date = .distantPast
    @ObservationIgnored private var tracksDirty = true
    @ObservationIgnored private var openToken = UUID()
    @ObservationIgnored private var wasPlayingBeforeBackground = false
    @ObservationIgnored private var backgroundResumeMs = 0
    @ObservationIgnored private var didSuspendForBackground = false
    @ObservationIgnored private var savedVideoTrackIndexBeforeBackground: Int32?
    @ObservationIgnored private var recoveryVeilTask: Task<Void, Never>?

    /// 外挂字幕地址 → VLC 分配的字幕轨 id。
    @ObservationIgnored private var externalTrackIdByUri: [String: Int32] = [:]
    /// 刚提交给 VLC、还在等它出现在轨道列表里的外挂字幕。
    @ObservationIgnored private var awaitingSlave: (uri: String, knownIds: Set<Int32>, deadline: Date)?
    /// 正在后台转码准备中的本地外挂字幕 URI。
    @ObservationIgnored private var preparingSlaveUri: String?
    /// 起播前就被选中的外挂字幕（等输入线程建立后再挂载，才能分辨出它对应的轨道 id）。
    @ObservationIgnored private var queuedExternalUri: String?
    /// 用户（或自动选字幕逻辑）明确选过的音轨 / 字幕；播完后重新起播时据此恢复。
    /// VLC 在片尾拆除输入线程时会先把当前选择清成 -1，所以不能靠轮询到的状态来恢复。
    @ObservationIgnored private var intendedAudioId: String?
    @ObservationIgnored private var intendedSubtitle: SubtitleIntent?
    @ObservationIgnored private var needsSelectionRestore = false

    private enum SubtitleIntent {
        case off
        case embedded(String)
        case external(String)
    }
    @ObservationIgnored private let subtitleNormalizer = SubtitleFileNormalizer()

    public override init() {
        super.init()
    }

    /// 把内核的视频视图嵌入宿主视图（铺满并跟随尺寸变化）。
    public func attachDrawable(_ host: AnyObject) {
        #if os(macOS)
        guard let hostView = host as? NSView, videoView.superview !== hostView else { return }
        videoView.removeFromSuperview()
        videoView.frame = hostView.bounds
        hostView.addSubview(videoView)
        #else
        guard let hostView = host as? UIView, videoView.superview !== hostView else { return }
        videoView.removeFromSuperview()
        videoView.frame = hostView.bounds
        hostView.addSubview(videoView)
        #endif
    }

    // MARK: PlaybackEngineProtocol

    public func open(source: PlaybackSource, startPositionMs: Int) async throws {
        await stop()
        resetForNewMedia(startPositionMs: startPositionMs)
        currentSource = source
        intendedAudioId = nil
        intendedSubtitle = nil
        needsSelectionRestore = false
        stallRecoveries = 0
        let token = openToken

        #if canImport(MobileVLCKit) || canImport(VLCKit)
        await prepare(source: source, startPositionMs: startPositionMs, expectedToken: token)
        #else
        try await fallbackEngine.open(source: source, startPositionMs: startPositionMs)
        guard openToken == token else { return }
        state = fallbackEngine.state
        #endif
    }

    public func play() async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard state.errorMessage == nil else { return }
        userPaused = false
        if hasEnded {
            // 播完后再次播放：从头重放。
            restart(atMs: 0, autoPlay: true)
            return
        }
        guard let player, player.media != nil else { return }
        player.play()
        player.rate = Float(state.rate)
        state.isCompleted = false
        noteProgress(position: state.positionMs)
        #else
        await fallbackEngine.play()
        state = fallbackEngine.state
        #endif
    }

    public func pause() async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let player, player.media != nil, !hasEnded else { return }
        userPaused = true
        if player.isPlaying || player.state == .buffering || player.state == .opening {
            player.pause()
        }
        state.isPlaying = false
        state.isBuffering = false
        #else
        await fallbackEngine.pause()
        state = fallbackEngine.state
        #endif
    }

    public func seek(toMs positionMs: Int) async {
        let target = max(0, positionMs)
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        if hasEnded {
            // 输入线程已结束：从目标位置重新起播。
            restart(atMs: target, autoPlay: true)
            return
        }
        guard let player, player.media != nil else { return }
        didApplyStartPosition = true
        player.time = VLCTime(int: Int32(clamping: target))
        state.isCompleted = false
        state.positionMs = target
        noteProgress(position: target)
        #else
        await fallbackEngine.seek(toMs: target)
        state = fallbackEngine.state
        #endif
    }

    public func setRate(_ rate: Double) async {
        let clamped = min(4.0, max(0.25, rate))
        state.rate = clamped
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        player?.rate = Float(clamped)
        #else
        await fallbackEngine.setRate(clamped)
        #endif
    }

    public func setVolume(_ volume: Int) async {
        let clamped = min(100, max(0, volume))
        state.volume = clamped
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        player?.audio?.volume = Int32(clamped)
        #else
        await fallbackEngine.setVolume(clamped)
        #endif
    }

    public func selectAudioTrack(id: String) async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let player, let index = Int32(id) else { return }
        intendedAudioId = id
        player.currentAudioTrackIndex = index
        state.selectedAudioId = id
        tracksDirty = true
        #else
        await fallbackEngine.selectAudioTrack(id: id)
        state = fallbackEngine.state
        #endif
    }

    /// 选择内嵌字幕轨；传 `nil`（或 `-1`）关闭字幕。
    public func selectSubtitle(id: String?) async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        queuedExternalUri = nil
        preparingSlaveUri = nil
        awaitingSlave = nil
        guard let player else { return }
        let index = id.flatMap(Int32.init) ?? -1
        intendedSubtitle = index < 0 ? .off : .embedded("\(index)")
        player.currentVideoSubTitleIndex = index
        if index < 0 {
            state.selectedSubtitleId = nil
            state.selectedExternalSubtitleUri = nil
        } else {
            state.selectedSubtitleId = "\(index)"
            state.selectedExternalSubtitleUri = externalTrackIdByUri.first(where: { $0.value == index })?.key
        }
        tracksDirty = true
        #else
        await fallbackEngine.selectSubtitle(id: id)
        state = fallbackEngine.state
        #endif
    }

    /// 选中一条外挂字幕（首次选中时挂载到 VLC；本地文件会先在后台转成 UTF-8 副本）。
    public func addExternalSubtitle(uri: String, title: String) async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let player, player.media != nil else { return }
        intendedSubtitle = .external(uri)
        if let known = externalTrackIdByUri[uri] {
            queuedExternalUri = nil
            preparingSlaveUri = nil
            awaitingSlave = nil
            player.currentVideoSubTitleIndex = known
            state.selectedSubtitleId = "\(known)"
            state.selectedExternalSubtitleUri = uri
            tracksDirty = true
            return
        }
        state.selectedExternalSubtitleUri = uri
        tracksDirty = true
        guard hasStartedPlayback else {
            queuedExternalUri = uri
            return
        }
        attachSlave(uri: uri, to: player)
        #else
        await fallbackEngine.addExternalSubtitle(uri: uri, title: title)
        state = fallbackEngine.state
        #endif
    }

    public func stop() async {
        openToken = UUID()
        preparingSlaveUri = nil
        recoveryVeilTask?.cancel()
        recoveryVeilTask = nil
        didSuspendForBackground = false
        savedVideoTrackIndexBeforeBackground = nil
        isRecoveringFromBackground = false
        #if canImport(UIKit)
        backgroundSnapshotImage = nil
        #endif
        statusTimer?.invalidate()
        statusTimer = nil
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        retireCurrentPlayer()
        #else
        await fallbackEngine.stop()
        #endif
        state.isPlaying = false
        state.isBuffering = false
    }

    /// 彻底释放播放内核（仅在退出播放界面时调用，杜绝后台串音）。
    public func teardown() async {
        await stop()
        currentSource = nil
        subtitleNormalizer.cleanup()
    }

    /// App 即将失去焦点（`.inactive` 阶段 GPU 上下文仍有效）：抓取当前视频画面作为冻结过渡帧。
    public func captureBackgroundSnapshot() {
        #if canImport(UIKit)
        guard hasStartedPlayback, !hasEnded, backgroundSnapshotImage == nil else { return }
        #if canImport(MobileVLCKit)
        let targetView: UIView = playerView ?? videoView
        #else
        let targetView: UIView = videoView
        #endif
        guard targetView.bounds.width > 1, targetView.bounds.height > 1 else { return }
        let renderer = UIGraphicsImageRenderer(bounds: targetView.bounds)
        backgroundSnapshotImage = renderer.image { _ in
            targetView.drawHierarchy(in: targetView.bounds, afterScreenUpdates: false)
        }
        #endif
    }

    /// 若从 `.inactive` 直接回到 `.active`（未真正进入后台，例如关闭控制中心），立即清理多余截帧。
    public func clearBackgroundSnapshotIfNotSuspended() {
        guard !didSuspendForBackground else { return }
        #if canImport(UIKit)
        backgroundSnapshotImage = nil
        #endif
    }

    /// App 退入后台：先保留当前冻结帧，再解绑视频渲染轨并暂停，保住网络预读与音频缓冲而不损坏硬件解码器。
    public func prepareForBackground() {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let player, player.media != nil, !hasEnded else { return }
        captureBackgroundSnapshot()
        recoveryVeilTask?.cancel()
        recoveryVeilTask = nil
        statusTimer?.invalidate()
        statusTimer = nil
        wasPlayingBeforeBackground = player.isPlaying || (!userPaused && hasStartedPlayback)
        backgroundResumeMs = max(0, max(Int(player.time.intValue), state.positionMs))
        didSuspendForBackground = true
        isRecoveringFromBackground = true
        let currentVideoIdx = player.currentVideoTrackIndex
        if currentVideoIdx >= 0 {
            savedVideoTrackIndexBeforeBackground = currentVideoIdx
            player.currentVideoTrackIndex = -1
        }
        if player.isPlaying || player.state == .buffering || player.state == .opening {
            player.pause()
        }
        state.isPlaying = false
        state.isBuffering = false
        #endif
    }

    /// App 回到前台：先激活音频会话与视频输出绑定，保留现有网络缓冲平滑续播，首帧推进后立即淡出冻结帧。
    public func resumeFromBackground() {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard didSuspendForBackground else {
            clearBackgroundSnapshotIfNotSuspended()
            return
        }
        didSuspendForBackground = false
        noteProgress(position: backgroundResumeMs)
        startStatusTimer()

        guard let player, player.media != nil, !hasEnded else {
            isRecoveringFromBackground = false
            #if canImport(UIKit)
            backgroundSnapshotImage = nil
            #endif
            savedVideoTrackIndexBeforeBackground = nil
            return
        }

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif

        if let pv = playerView {
            player.drawable = pv
        }
        if let savedVideoIdx = savedVideoTrackIndexBeforeBackground {
            player.currentVideoTrackIndex = savedVideoIdx
            savedVideoTrackIndexBeforeBackground = nil
        }

        let shouldPlay = wasPlayingBeforeBackground && !userPaused
        wasPlayingBeforeBackground = false
        if shouldPlay {
            player.play()
            player.rate = Float(state.rate)
            state.isCompleted = false
            noteProgress(position: backgroundResumeMs)
        } else {
            player.pause()
            state.isPlaying = false
        }

        let expectedToken = openToken
        let resumeTargetMs = backgroundResumeMs
        recoveryVeilTask?.cancel()
        recoveryVeilTask = Task { @MainActor [weak self] in
            var nudgedSync = false
            // 快速轮询最多 720ms：一旦时间推进或首帧出图立即揭开冻结帧，绝不强等固定黑屏
            for step in 0..<18 {
                try? await Task.sleep(nanoseconds: 40_000_000)
                guard !Task.isCancelled, let self, self.openToken == expectedToken else { return }
                let current = Int(self.player?.time.intValue ?? 0)
                if !shouldPlay && step >= 2 {
                    break
                }
                if self.player?.isPlaying == true && abs(current - resumeTargetMs) > 40 {
                    break
                }
                // 超过 ~440ms 仍未前进时才原位校准一次时钟，避免无意义清空网络缓冲
                if shouldPlay && !nudgedSync && step >= 11 {
                    nudgedSync = true
                    if let p = self.player, p.isSeekable {
                        p.time = VLCTime(int: Int32(clamping: resumeTargetMs))
                    }
                }
            }
            guard !Task.isCancelled, let self, self.openToken == expectedToken else { return }
            self.isRecoveringFromBackground = false
            #if canImport(UIKit)
            self.backgroundSnapshotImage = nil
            #endif
        }
        #endif
    }

    // MARK: VLC 内部实现

    private func resetForNewMedia(startPositionMs: Int) {
        recoveryVeilTask?.cancel()
        recoveryVeilTask = nil
        didSuspendForBackground = false
        wasPlayingBeforeBackground = false
        savedVideoTrackIndexBeforeBackground = nil
        isRecoveringFromBackground = false
        #if canImport(UIKit)
        backgroundSnapshotImage = nil
        #endif
        pendingStartMs = max(0, startPositionMs)
        didApplyStartPosition = startPositionMs <= 0
        hasStartedPlayback = false
        hasEnded = false
        sawError = false
        customError = nil
        userPaused = false
        lastAdvancePosition = -1
        lastAdvanceAt = Date()
        isNetworkMedia = false
        trackSignature = ""
        lightweightTrackSignature = ""
        lastTrackSyncAt = .distantPast
        tracksDirty = true
        openToken = UUID()
        externalTrackIdByUri = [:]
        awaitingSlave = nil
        preparingSlaveUri = nil
        queuedExternalUri = nil
        state = PlaybackState(
            isPlaying: false,
            isBuffering: true,
            isCompleted: false,
            positionMs: max(0, startPositionMs),
            durationMs: 0,
            volume: state.volume,
            rate: state.rate
        )
    }

    private func fail(_ message: String) {
        state.errorMessage = message
        state.isBuffering = false
        state.isPlaying = false
    }

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    /// 在后台线程探测本地文件是否存在及是否位于远程挂载卷，避免阻塞主线程。
    private static func probeFileProperties(for url: URL) async -> (exists: Bool, isRemoteVolume: Bool) {
        await Task.detached(priority: .userInitiated) {
            let exists = FileManager.default.fileExists(atPath: url.path)
            let isRemote = exists && (try? url.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
            return (exists, isRemote)
        }.value
    }

    /// 校验地址、新建播放器并装载媒体（不自动开始播放）。
    private func prepare(source: PlaybackSource, startPositionMs: Int, expectedToken: UUID) async {
        guard var url = PlaybackUrlBuilder.makeURL(from: source.uri) else {
            fail("媒体地址无效")
            return
        }
        let isHttp = url.scheme?.lowercased().hasPrefix("http") == true
        var isRemoteVolume = false
        if url.isFileURL {
            let probe = await Self.probeFileProperties(for: url)
            guard openToken == expectedToken else { return }
            if !probe.exists {
                fail("找不到媒体文件，请确认外置磁盘或网络共享已挂载")
                return
            }
            isRemoteVolume = probe.isRemoteVolume
        } else {
            guard openToken == expectedToken else { return }
        }
        url = PlaybackUrlBuilder.embeddingBasicCredentials(in: url, headers: source.httpHeaders)
        isNetworkMedia = isHttp || isRemoteVolume

        let media = VLCMedia(url: url)
        media.addOptions(Self.mediaOptions(isHttp: isHttp, isRemoteVolume: isRemoteVolume))
        // 以下两项用 VLCKit 3.7.3 实测确认（见 native 汇报）：
        // 1. `sub-autodetect-file=0` 这种写法不生效，必须用 `no-` 前缀才能真正关掉同目录字幕自动加载；
        //    否则 VLC 会把 GBK 原文件按 UTF-8 读进来并自动选中（乱码）。
        // 2. VLCKit 共享实例默认带 `--play-and-pause`（播完停在最后一帧）。在「播完 → 拖回去 → 再播到结尾」
        //    的路径上 libVLC 会卡死，之后连换片都不再响应。关掉后播完会正常进入 ended 状态。
        media.addOption(":no-sub-autodetect-file")
        media.addOption(":no-play-and-pause")
        if let userAgent = source.httpHeaders.first(where: { $0.key.lowercased() == "user-agent" })?.value {
            media.addOption(":http-user-agent=\(userAgent)")
        }
        if startPositionMs > 0 {
            media.addOption(":start-time=\(Double(startPositionMs) / 1000.0)")
        }

        let vlc = makeFreshPlayer()
        vlc.media = media
        vlc.audio?.volume = Int32(state.volume)
        startStatusTimer()
    }

    private func makeFreshPlayer() -> VLCMediaPlayer {
        retireCurrentPlayer()
        let surface = PlayerVideoHostView(frame: videoView.bounds)
        videoView.addSubview(surface)

        #if os(iOS)
        // 增强移动端网络与远程文件缓存（15s 网络缓冲 + 10s 文件缓冲 + 自动重连），降低拖动与高码率卡顿。
        var playerOptions = [
            "--network-caching=15000",
            "--file-caching=10000",
            "--live-caching=5000",
            "--clock-jitter=0",
            "--http-reconnect",
            "--no-sub-autodetect-file",
            "--subsdec-encoding=UTF-8",
            "--subsdec-autodetect-utf8",
            "--drop-late-frames",
            "--skip-frames",
            "--freetype-rel-fontsize=18",
            "--freetype-background-opacity=64",
            "--freetype-outline-opacity=255",
            "--freetype-outline-thickness=4",
            "--sub-margin=24",
            // 自定义启动参数会覆盖 VLCKit 的默认参数表，这里补回「不在画面上叠文件名 / OSD」。
            "--no-video-title-show",
            "--no-osd",
            "--no-stats",
        ]
        if let family = PlayerSubtitleFont.registerIfNeeded() {
            playerOptions.append("--freetype-font=\(family)")
        }
        let created = VLCMediaPlayer(options: playerOptions)
        #else
        let created = VLCMediaPlayer()
        #endif
        created.delegate = self
        created.drawable = surface
        created.audio?.volume = Int32(state.volume)
        player = created
        playerView = surface
        return created
    }

    /// 摘掉当前播放器并交给回收池（停稳后才释放）。
    private func retireCurrentPlayer() {
        guard let old = player else { return }
        player = nil
        let oldView = playerView
        playerView = nil
        PlayerRetirementPool.shared.retire(player: old, view: oldView)
    }

    private static func mediaOptions(isHttp: Bool, isRemoteVolume: Bool) -> [AnyHashable: Any] {
        #if os(iOS)
        // 缓存与字幕参数已在 libVLC 启动参数里统一设置。
        return [
            "avcodec-hw": "videotoolbox",
        ]
        #else
        // 增强网络流与远程挂载卷缓存（15s 网络缓冲 + 10s 远程文件缓冲），并启用 HTTP 断线自动重连。
        return [
            "network-caching": isHttp ? 15000 : 4000,
            "file-caching": isRemoteVolume ? 10000 : 2000,
            "live-caching": 5000,
            "sout-mux-caching": 2000,
            "http-reconnect": true,
            "avcodec-hw": "videotoolbox",
            // 外挂字幕统一先转成 UTF-8 再挂载（见 `SubtitleFileNormalizer`）。
            "subsdec-encoding": "UTF-8",
        ]
        #endif
    }

    /// 播完（输入线程已结束）后的重新起播：换一个全新的播放器，并恢复音轨 / 字幕选择。
    private func restart(atMs target: Int, autoPlay: Bool) {
        guard let source = currentSource else { return }
        let keepDuration = state.durationMs
        let keepAudioTracks = state.audioTracks
        let keepSubtitleTracks = state.subtitleTracks
        let keepSelectedAudio = state.selectedAudioId
        let keepSelectedSubtitle = state.selectedSubtitleId

        statusTimer?.invalidate()
        statusTimer = nil
        resetForNewMedia(startPositionMs: target)
        // 轨道列表先沿用上一轮的，等新输入线程报告后再刷新，避免面板闪成空白。
        state.durationMs = keepDuration
        state.audioTracks = keepAudioTracks
        state.subtitleTracks = keepSubtitleTracks.filter { !$0.isExternal }
        state.selectedAudioId = keepSelectedAudio
        needsSelectionRestore = true
        if case .external(let uri)? = intendedSubtitle {
            queuedExternalUri = uri
            state.selectedExternalSubtitleUri = uri
        } else {
            state.selectedSubtitleId = keepSelectedSubtitle
        }

        prepareStep(source: source, atMs: target, autoPlay: autoPlay)
    }

    private func prepareStep(source: PlaybackSource, atMs target: Int, autoPlay: Bool) {
        let token = openToken
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prepare(source: source, startPositionMs: target, expectedToken: token)
            guard self.openToken == token, autoPlay, self.state.errorMessage == nil, let player = self.player else { return }
            player.play()
            player.rate = Float(self.state.rate)
        }
    }

    private func attachSlave(uri: String, to player: VLCMediaPlayer) {
        let lower = uri.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = PlaybackUrlBuilder.makeURL(from: uri) else { return }
            mountSlaveURL(url, uri: uri, on: player)
            return
        }
        guard let path = PlaybackUriClassifier.localFilePath(uri) else { return }
        queuedExternalUri = nil
        preparingSlaveUri = uri
        let normalizer = subtitleNormalizer
        let playerBox = UncheckedSendableBox(player)
        Task.detached(priority: .userInitiated) { [weak self] in
            let original = URL(fileURLWithPath: path)
            let url = (try? normalizer.normalizedCopy(of: original)) ?? original
            await MainActor.run {
                guard let self,
                      self.preparingSlaveUri == uri,
                      self.player === playerBox.value,
                      playerBox.value.media != nil else { return }
                self.preparingSlaveUri = nil
                self.mountSlaveURL(url, uri: uri, on: playerBox.value)
            }
        }
    }

    private func mountSlaveURL(_ url: URL, uri: String, on player: VLCMediaPlayer) {
        let known = Set(Self.trackIds(player.videoSubTitlesIndexes as NSArray))
        _ = player.addPlaybackSlave(url, type: .subtitle, enforce: true)
        awaitingSlave = (uri, known, Date().addingTimeInterval(6))
        queuedExternalUri = nil
        tracksDirty = true
    }

    private func startStatusTimer() {
        statusTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshStatus()
            }
        }
        // common 模式：拖动进度条 / 滚动面板期间也持续刷新。
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    private func refreshStatus() {
        guard let player, player.media != nil else { return }
        let vlcState = player.state
        let playing = player.isPlaying
        let position = Int(player.time.intValue)
        let duration = Int(player.media?.length.intValue ?? 0)

        var next = state
        if duration > 0 { next.durationMs = duration }
        // VLC 暂停时仍会回报定位前的旧时间，保留 seek 写入的位置，直到恢复播放。
        if !userPaused, position > 0 || (playing && didApplyStartPosition) {
            next.positionMs = max(0, position)
        }
        next.isPlaying = playing

        if playing {
            if !hasStartedPlayback {
                hasStartedPlayback = true
                noteProgress(position: position)
                restoreSelections(on: player)
                if let queued = queuedExternalUri {
                    attachSlave(uri: queued, to: player)
                }
            }
            next.errorMessage = nil
            applyStartPositionIfNeeded(player: player, position: position)
        }

        switch vlcState {
        case .ended: noteEnded()
        case .error: sawError = true
        default: break
        }

        // 卡顿检测：VLC 在播放中途重新缓冲时仍然报告 playing，这里用「位置不再前进」来判断。
        var stalled = false
        if playing, !userPaused {
            if position != lastAdvancePosition {
                noteProgress(position: position)
            } else if Date().timeIntervalSince(lastAdvanceAt) > 1.5 {
                stalled = true
                let stalledFor = Date().timeIntervalSince(lastAdvanceAt)
                if next.durationMs > 0, position >= next.durationMs - 2000 {
                    // 卡在片尾不动超过 4 秒：按播完处理（之后的重播会换新播放器，不依赖这个实例）。
                    if stalledFor > 4 { hasEnded = true }
                } else if stalledFor > 20, stallRecoveries < 2 {
                    // 中途长时间没有进展（实测偶发于网络流拖动之后）：从当前位置换一个新播放器重新起播，
                    // 这条路径与「续播点起播」相同，比让用户对着加载圈干等可靠。
                    stallRecoveries += 1
                    restart(atMs: max(position, state.positionMs), autoPlay: true)
                    return
                } else if stalledFor > 50 {
                    customError = "播放长时间没有进展，请检查网络或片源后重试"
                    sawError = true
                }
            }
        }
        // VLCKit 在已经出画面后仍会持续上报 buffering，此时不应再盖一层加载圈。
        next.isBuffering = !userPaused && !hasEnded
            && (vlcState == .opening || (vlcState == .buffering && !playing) || stalled)
        if isNetworkMedia {
            // 结合 VLC 15 秒网络缓存与本地代理 32MB 预读窗口，在进度条上展示真实前向缓冲区间。
            let aheadMs = (hasStartedPlayback && !stalled) ? 15_000 : 0
            let estimated = next.positionMs + aheadMs
            next.bufferMs = next.durationMs > 0 ? min(next.durationMs, estimated) : estimated
        } else {
            next.bufferMs = next.durationMs
        }

        if hasEnded {
            next.isCompleted = true
            next.isPlaying = false
            next.isBuffering = false
            if next.durationMs > 0 { next.positionMs = next.durationMs }
        }
        if sawError, next.errorMessage == nil {
            next.errorMessage = customError ?? "VLC 无法解码或读取当前媒体"
            next.isBuffering = false
            next.isPlaying = false
        }

        let now = Date()
        // 轨道列表同步涉及 libVLC 锁与元数据字典读取：仅在标记变脏、等待外挂字幕或超过 1 秒时轮询，避免每 250ms 抢占主线程。
        if tracksDirty || awaitingSlave != nil || now.timeIntervalSince(lastTrackSyncAt) >= 1.0 {
            lastTrackSyncAt = now
            tracksDirty = false
            refreshTracks(player: player, into: &next)
        }
        if next != state {
            state = next
        }
    }

    private func noteProgress(position: Int) {
        lastAdvancePosition = position
        lastAdvanceAt = Date()
    }

    /// 重新起播后恢复之前的音轨 / 内嵌字幕选择（轨道 id 在同一文件内是稳定的）。
    private func restoreSelections(on player: VLCMediaPlayer) {
        guard needsSelectionRestore else { return }
        needsSelectionRestore = false
        if let audio = intendedAudioId, let index = Int32(audio),
           Self.trackIds(player.audioTrackIndexes as NSArray).contains(index) {
            player.currentAudioTrackIndex = index
        }
        switch intendedSubtitle {
        case .off:
            player.currentVideoSubTitleIndex = -1
        case .embedded(let id):
            if let index = Int32(id), Self.trackIds(player.videoSubTitlesIndexes as NSArray).contains(index) {
                player.currentVideoSubTitleIndex = index
            }
        case .external, nil:
            break
        }
    }

    /// 记录「播放到结尾」。一帧都没播出来就结束的属于打开失败，不能当成播完（否则会触发自动连播）。
    private func noteEnded() {
        // 有些损坏文件会被 VLC「播放」一瞬间（没有时长、没有任何进度）就结束：同样按打开失败处理。
        let length = Int(player?.media?.length.intValue ?? 0)
        if hasStartedPlayback, max(length, state.durationMs) > 0 {
            hasEnded = true
        } else {
            sawError = true
        }
    }

    /// VLCKit 在主线程同步回调状态变化；这里立即锁存瞬时状态（ended / error 之后紧跟着就是 stopped）。
    fileprivate func handleStateChange(of sender: AnyObject?) {
        guard let player, sender == nil || sender === player else { return }
        switch player.state {
        case .ended:
            tracksDirty = true
            noteEnded()
        case .error:
            tracksDirty = true
            sawError = true
        case .opening, .playing, .paused:
            tracksDirty = true
        case .buffering where hasStartedPlayback:
            // 播放中 VLC 每秒会发几十次 buffering 事件，交给定时轮询处理即可。
            return
        default: break
        }
        refreshStatus()
    }

    /// `:start-time` 对个别容器不生效时的兜底：起播后若位置明显偏离续播点，再定位一次。
    private func applyStartPositionIfNeeded(player: VLCMediaPlayer, position: Int) {
        guard !didApplyStartPosition else { return }
        didApplyStartPosition = true
        guard pendingStartMs > 0, player.isSeekable, abs(position - pendingStartMs) > 5000 else { return }
        player.time = VLCTime(int: Int32(clamping: pendingStartMs))
    }

    private func refreshTracks(player: VLCMediaPlayer, into next: inout PlaybackState) {
        let audioIds = Self.trackIds(player.audioTrackIndexes as NSArray)
        let subtitleIds = Self.trackIds(player.videoSubTitlesIndexes as NSArray)
        let currentAudio = player.currentAudioTrackIndex
        let currentSubtitle = player.currentVideoSubTitleIndex

        // 片尾拆除输入线程时轨道会先于 ended 事件被清空：保留最后一份，不让面板突然变空。
        if hasStartedPlayback, !state.audioTracks.isEmpty || !state.subtitleTracks.isEmpty,
           !audioIds.contains(where: { $0 >= 0 }), !subtitleIds.contains(where: { $0 >= 0 }) {
            return
        }

        // 刚挂载的外挂字幕：轨道列表里新出现的那个 id 就是它。
        if let waiting = awaitingSlave {
            if let fresh = subtitleIds.first(where: { $0 >= 0 && !waiting.knownIds.contains($0) }) {
                externalTrackIdByUri[waiting.uri] = fresh
                awaitingSlave = nil
                if currentSubtitle != fresh {
                    player.currentVideoSubTitleIndex = fresh
                }
            } else if Date() > waiting.deadline {
                awaitingSlave = nil
                if next.selectedExternalSubtitleUri == waiting.uri {
                    next.selectedExternalSubtitleUri = nil
                }
            }
        }

        // 先比对轻量签名（仅轨道 ID 与外挂映射数量），未变化时直接跳过昂贵的 names 与 media.tracksInformation 读取。
        let quickSignature = "\(audioIds)|\(subtitleIds)|\(externalTrackIdByUri.count)"
        if quickSignature != lightweightTrackSignature {
            lightweightTrackSignature = quickSignature
            let audioNames = (player.audioTrackNames as NSArray).compactMap { $0 as? String }
            let subtitleNames = (player.videoSubTitlesNames as NSArray).compactMap { $0 as? String }
            let signature = "\(audioIds)|\(audioNames)|\(subtitleIds)|\(subtitleNames)|\(externalTrackIdByUri.count)"
            if signature != trackSignature {
                trackSignature = signature
                let audioInfo = trackMetadata(player: player, type: VLCMediaTracksInformationTypeAudio)
                let subtitleInfo = trackMetadata(player: player, type: VLCMediaTracksInformationTypeText)
                let externalIds = Set(externalTrackIdByUri.values)
                next.audioTracks = Self.buildTracks(
                    ids: audioIds, names: audioNames, metadata: audioInfo, fallback: "Audio", externalIds: []
                )
                next.subtitleTracks = Self.buildTracks(
                    ids: subtitleIds, names: subtitleNames, metadata: subtitleInfo, fallback: "Subtitle", externalIds: externalIds
                )
            }
        }

        next.selectedAudioId = currentAudio >= 0 ? "\(currentAudio)" : nil
        if awaitingSlave == nil, queuedExternalUri == nil, preparingSlaveUri == nil {
            let effectiveSubtitle = player.currentVideoSubTitleIndex
            next.selectedSubtitleId = effectiveSubtitle >= 0 ? "\(effectiveSubtitle)" : nil
            next.selectedExternalSubtitleUri = effectiveSubtitle >= 0
                ? externalTrackIdByUri.first(where: { $0.value == effectiveSubtitle })?.key
                : nil
        }
    }

    private static func buildTracks(
        ids: [Int32],
        names: [String],
        metadata: [Int: (title: String?, language: String?)],
        fallback: String,
        externalIds: Set<Int32>
    ) -> [PlaybackTrack] {
        var tracks: [PlaybackTrack] = []
        for (index, id) in ids.enumerated() where id >= 0 {
            let info = metadata[Int(id)]
            let rawName = index < names.count ? names[index] : "\(fallback) \(id)"
            let title = (info?.title).flatMap { $0.isEmpty ? nil : $0 } ?? rawName
            let language = (info?.language).flatMap { $0.isEmpty ? nil : $0 } ?? extractLanguage(from: rawName)
            tracks.append(
                PlaybackTrack(
                    id: "\(id)",
                    index: Int(id),
                    title: title,
                    language: language,
                    isExternal: externalIds.contains(id)
                )
            )
        }
        return tracks
    }

    private func trackMetadata(player: VLCMediaPlayer, type: String) -> [Int: (title: String?, language: String?)] {
        guard let information = player.media?.tracksInformation as? [[String: Any]] else { return [:] }
        var result: [Int: (title: String?, language: String?)] = [:]
        for track in information {
            guard let trackType = track[VLCMediaTracksInformationType] as? String, trackType == type else { continue }
            let id: Int?
            if let number = track[VLCMediaTracksInformationId] as? NSNumber {
                id = number.intValue
            } else {
                id = track[VLCMediaTracksInformationId] as? Int
            }
            guard let id else { continue }
            result[id] = (
                title: track[VLCMediaTracksInformationDescription] as? String,
                language: track[VLCMediaTracksInformationLanguage] as? String
            )
        }
        return result
    }

    private static func extractLanguage(from name: String) -> String? {
        for pattern in [#"\(([A-Za-z]{2,3})\)"#, #"\[([A-Za-z]{2,3})\]"#] {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
               let range = Range(match.range(at: 1), in: name) {
                return String(name[range])
            }
        }
        return nil
    }

    private static func trackIds(_ values: NSArray) -> [Int32] {
        values.compactMap { value in
            if let number = value as? NSNumber { return number.int32Value }
            if let value = value as? Int32 { return value }
            if let value = value as? Int { return Int32(value) }
            return nil
        }
    }
    #endif
}

#if canImport(MobileVLCKit) || canImport(VLCKit)
extension VLCKitPlaybackEngine: VLCMediaPlayerDelegate {
    nonisolated public func mediaPlayerStateChanged(_ aNotification: Notification) {
        let sender = UncheckedSendableBox(aNotification.object as AnyObject?)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.handleStateChange(of: sender.value)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.handleStateChange(of: sender.value)
            }
        }
    }
}
#endif

#if canImport(MobileVLCKit) || canImport(VLCKit)
/// 持有当前播放器；自身析构时把仍在使用的播放器转交回收池。
final class VLCPlayerSlot: @unchecked Sendable {
    var player: VLCMediaPlayer?
    var view: PlayerVideoHostView?

    deinit {
        guard let orphan = player else { return }
        let box = UncheckedSendableBox((orphan, view))
        Task { @MainActor in
            PlayerRetirementPool.shared.retire(player: box.value.0, view: box.value.1)
        }
    }
}
#endif

/// 把非 Sendable 的对象原样带过隔离边界（调用方保证只在主线程使用）。
struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: - 字幕字体

/// 内置的静态 OpenType 中文字体（Noto Sans CJK SC）。
///
/// iOS 18+ 的系统 PingFang 是 hvgl 可变轮廓字体，MobileVLCKit 自带的 FreeType 解析不了，
/// 中文字幕会全部渲染成方块（实机验收时复现）。Darwin 上 libVLC 通过 CoreText 按字体族名查找字体，
/// 所以要先把字体注册进 CoreText，再把 **族名**（不是文件路径）传给 `--freetype-font`。
enum PlayerSubtitleFont {
    static let familyName = "Noto Sans CJK SC"
    @MainActor private static var registered: Bool?

    /// 注册成功（或已注册）时返回字体族名；包里没有这份字体时返回 `nil`。
    @MainActor
    static func registerIfNeeded() -> String? {
        if let registered { return registered ? familyName : nil }
        guard let url = Bundle.main.url(forResource: "NotoSansSC-Regular", withExtension: "otf") else {
            registered = false
            return nil
        }
        var error: Unmanaged<CFError>?
        let ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        // 重复注册会返回失败但字体已可用，这里再按族名确认一次。
        let available = ok || !(CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []).filter { $0 == familyName }.isEmpty
        error?.release()
        registered = available
        return available ? familyName : nil
    }
}

// MARK: - 播放器延迟释放池

/// 已退役播放器的回收池：先停播，确认真正停稳后才释放。
///
/// VLCKit 的 `stop` 是投递到它自己的后台串行队列异步执行的；如果在输入 / 解码线程还活着的时候
/// 释放 `VLCMediaPlayer`（或它的 drawable 视图），事件线程会访问到已释放的对象
/// （线上崩溃 `libvlc_event_send` 空指针）。极端情况下 libVLC 卡死、迟迟停不下来，
/// 这里宁可把那个实例一直留着，也不在主线程上硬释放它。
@MainActor
final class PlayerRetirementPool {
    static let shared = PlayerRetirementPool()

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    private struct Entry {
        let player: VLCMediaPlayer
        var view: PlayerVideoHostView?
        let retiredAt: Date
        var stopCompleted: Bool
    }

    private static let retireQueue = DispatchQueue(
        label: "com.openfilmly.vlc.retire",
        qos: .utility,
        attributes: .concurrent
    )

    private var entries: [UUID: Entry] = [:]
    private var sweepTask: Task<Void, Never>?

    func retire(player: VLCMediaPlayer, view: PlayerVideoHostView?) {
        player.delegate = nil
        player.drawable = nil
        // 旧画面立即隐藏，避免盖住新播放器的画面；视图本身等停稳后再移除。
        view?.isHidden = true

        let hasMedia = player.media != nil
        let token = UUID()
        entries[token] = Entry(
            player: player,
            view: view,
            retiredAt: Date(),
            stopCompleted: !hasMedia
        )
        if hasMedia {
            // 将同步阻塞风险较高的 player.stop() 派发到独立并发后台队列，严禁阻塞主线程。
            let box = UncheckedSendableBox(player)
            Self.retireQueue.async {
                box.value.stop()
                Task { @MainActor [token] in
                    PlayerRetirementPool.shared.markStopCompleted(token: token)
                }
            }
        }
        scheduleSweep()
    }

    private func markStopCompleted(token: UUID) {
        entries[token]?.stopCompleted = true
    }

    private func scheduleSweep() {
        guard sweepTask == nil else { return }
        sweepTask = Task { @MainActor [weak self] in
            while let self, !self.entries.isEmpty {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self.sweep()
            }
            self?.sweepTask = nil
        }
    }

    private func sweep() {
        let now = Date()
        for (token, var entry) in entries {
            let age = now.timeIntervalSince(entry.retiredAt)
            // 不在主线程读取正在后台 stop() 中的 player.state，避免与后台线程抢占 libVLC 锁导致主线程死锁。
            if entry.stopCompleted && age >= 3 {
                entry.view?.removeFromSuperview()
                entries.removeValue(forKey: token)
            } else if !entry.stopCompleted && age >= 15 {
                // 极端卡死兜底：先把已隐藏的 UIView 从视图树剥离，防止视图层级泄漏；仍保留实例本身等待结束。
                entry.view?.removeFromSuperview()
                entry.view = nil
                entries[token] = entry
            }
        }
    }
    #endif
}

// MARK: - 跨平台 SwiftUI 原生视频画面视图

#if os(iOS)
public struct NativeAVPlayerSurface: UIViewRepresentable {
    public let player: AVPlayer

    public init(player: AVPlayer) {
        self.player = player
    }

    public func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
    }

    public func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    public final class PlayerLayerView: UIView {
        override public class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

public struct NativeVLCVideoSurface: UIViewRepresentable {
    public let engine: VLCKitPlaybackEngine

    public init(engine: VLCKitPlaybackEngine) {
        self.engine = engine
    }

    public func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        container.isUserInteractionEnabled = false
        engine.attachDrawable(container)
        return container
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        engine.attachDrawable(uiView)
    }
}
#elseif os(macOS)
public struct NativeAVPlayerSurface: NSViewRepresentable {
    public let player: AVPlayer

    public init(player: AVPlayer) {
        self.player = player
    }

    public func makeNSView(context: Context) -> NSView {
        let view = PlayerVideoHostView(frame: .zero)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer = layer
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let layer = nsView.layer as? AVPlayerLayer, layer.player !== player {
            layer.player = player
        }
    }
}

public struct NativeVLCVideoSurface: NSViewRepresentable {
    public let engine: VLCKitPlaybackEngine

    public init(engine: VLCKitPlaybackEngine) {
        self.engine = engine
    }

    public func makeNSView(context: Context) -> NSView {
        let container = PlayerVideoHostView(frame: .zero)
        engine.attachDrawable(container)
        return container
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        engine.attachDrawable(nsView)
    }
}
#endif
