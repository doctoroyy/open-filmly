import Foundation
import Observation
import OpenFilmlyCore
import SwiftUI

#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 移动端垂直手势类型：左侧调节亮度，右侧调节音量。
enum PlayerVerticalGestureMode {
    case none, brightness, volume
}

/// 移动端左右双击快进 / 快退方向提示。
enum PlayerDoubleTapHint {
    case none, backward, forward
}

/// 右侧抽屉（同一时间只开一个）。
enum PlayerSidePanel: Equatable {
    case episodes, audio, subtitle, speed
}

/// 伴看面板的入参。
struct PlayerCompanionRequest: Identifiable, Equatable {
    let id = UUID()
    let assetId: String
    let positionMs: Int
    let title: String
}

/// 播放器页的状态与行为（1:1 对齐 Flutter `_PlayerPageState`）。
@MainActor
@Observable
final class PlayerSessionModel {
    static let persistIntervalMs = 5000
    static let controlsHideDelay: TimeInterval = 3
    static let skipStepMs = 10_000
    static let autoNextDelaySeconds = 5

    // MARK: 依赖

    @ObservationIgnored let appState: AppState
    @ObservationIgnored let context: ActivePlaybackContext
    /// 默认 VLCKit 内核；`defaults write … player.engine avplayer`（或启动参数 `-player.engine avplayer`）可切到系统内核。
    @ObservationIgnored let usesVlcEngine: Bool
    @ObservationIgnored let vlcEngine: VLCKitPlaybackEngine?
    @ObservationIgnored let avEngine: AVPlayerPlaybackEngine?
    @ObservationIgnored private var engine: any PlaybackEngineProtocol
    @ObservationIgnored private var avWasPlayingBeforeBackground = false

    // MARK: 当前播放条目

    /// 电影本身，或剧集所属的剧。
    @ObservationIgnored private let baseMedia: Media
    private(set) var currentEpisode: Episode?
    private(set) var title: String
    @ObservationIgnored private var currentSource: PlaybackSource?
    @ObservationIgnored private var assetKey: String

    // MARK: 播放状态

    var positionMs: Int
    private(set) var durationMs = 0
    private(set) var bufferMs = 0
    private(set) var playing = false
    private(set) var buffering = true
    /// 首帧出来之前保持为真（加载浮层用更深的遮罩）。
    private(set) var opening = true
    private(set) var error: String?
    private(set) var completed = false
    var volume: Double = 100
    private(set) var muted = false
    private(set) var rate: Double = 1.0
    private(set) var alwaysOnTop = false
    private(set) var transferBytesPerSecond: Double = 0

    private(set) var audioTracks: [PlaybackTrack] = []
    private(set) var subtitleTracks: [PlaybackTrack] = []
    private(set) var selectedAudioId: String?
    private(set) var selectedSubtitleId: String?
    private(set) var selectedExternalSubtitleUri: String?
    private(set) var externalSubs: [PlaybackSubtitleSource] = []
    private(set) var externalSubsLoaded = false

    // MARK: 控制层状态

    private(set) var controlsVisible = true
    var sidePanel: PlayerSidePanel?
    /// 桌面端倍速浮层是否打开（打开期间控制层不自动隐藏）。
    var speedPopoverVisible = false
    private(set) var screenLocked = false
    private(set) var toast: String?
    private(set) var autoNextSeconds = 0
    private(set) var activeSkipMarker: PlayerSmartSkipMarker?

    // 移动端手势
    private(set) var dragSeekOriginMs: Int?
    private(set) var dragSeekTargetMs: Int?
    private(set) var screenBrightness: Double = 1.0
    private(set) var verticalGestureMode = PlayerVerticalGestureMode.none
    private(set) var verticalHudVisible = false
    private(set) var doubleTapHint = PlayerDoubleTapHint.none
    private(set) var doubleTapAccumSeconds = 0
    /// 长按画面触发的临时 2.0x 倍速状态（松手立即恢复原倍速）。
    private(set) var longPressSpeedActive = false
    /// 双指捏合切换的画面填充模式（false=原始比例，true=铺满屏幕）。
    private(set) var aspectFill = false

    // 剧集
    private(set) var episodes: [Episode] = []
    private(set) var episodeIndex = -1
    var panelSeason = 1
    var episodePageIndex = 0
    private(set) var tmdbEpisodeMeta: [String: TmdbEpisodeDetails] = [:]
    private(set) var loadingSeasonMeta = false

    // 弹层
    var companionRequest: PlayerCompanionRequest?
    var subtitleImporterPresented = false

    // MARK: 内部

    @ObservationIgnored private var started = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var isSwitching = false
    @ObservationIgnored private var openGeneration = 0
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var dragging = false
    @ObservationIgnored private var dragSeekAccumDx: CGFloat = 0
    @ObservationIgnored private var volumeBeforeMute: Double = 100
    @ObservationIgnored private var lastPersistedMs = 0
    @ObservationIgnored private var lastMemoryPlaying: Bool?
    @ObservationIgnored private var completedHandled = false
    @ObservationIgnored private var autoSubtitleKey: String?
    @ObservationIgnored private var applyingSubtitlePreference = false
    @ObservationIgnored private var subtitlePreferencePending = false
    @ObservationIgnored private var smartSkipMarkers: [PlayerSmartSkipMarker] = []
    @ObservationIgnored private var rateEstimator = TransferRateEstimator()
    @ObservationIgnored private var lastRateSampleAt = Date.distantPast
    @ObservationIgnored private var lastProxyBufferPollAt = Date.distantPast
    @ObservationIgnored private var proxyBufferAheadMs = 0
    @ObservationIgnored private var hideDeadline: Date?
    @ObservationIgnored private var toastDeadline: Date?
    @ObservationIgnored private var verticalHudDeadline: Date?
    @ObservationIgnored private var doubleTapHintDeadline: Date?
    @ObservationIgnored private var autoNextTickAt: Date?
    @ObservationIgnored private var requestedSeasonMeta = Set<Int>()
    @ObservationIgnored private var platformRestored = false
    @ObservationIgnored private var rateBeforeLongPress: Double = 1.0
    /// 下一集静默预加载缓存（提前解析播放地址并预热前 4 MB，实现切集秒开）。
    @ObservationIgnored private var preloadedNextEpisodeId: String?
    @ObservationIgnored private var preloadedNextSource: PlaybackSource?
    @ObservationIgnored private var preloadNextTask: Task<Void, Never>?
    #if os(macOS)
    @ObservationIgnored private var sleepActivity: NSObjectProtocol?
    #endif

    init(context: ActivePlaybackContext, appState: AppState) {
        self.context = context
        self.appState = appState
        baseMedia = context.media
        currentEpisode = context.episode
        title = Self.makeTitle(media: context.media, episode: context.episode)
        assetKey = context.episode?.id ?? context.media.id
        let initialPosition = max(0, context.startOffsetMs ?? 0)
        positionMs = initialPosition
        lastPersistedMs = initialPosition

        let preferAv = UserDefaults.standard.string(forKey: "player.engine")?.lowercased() == "avplayer"
        usesVlcEngine = !preferAv
        if preferAv {
            let av = AVPlayerPlaybackEngine()
            avEngine = av
            vlcEngine = nil
            engine = av
        } else {
            let vlc = VLCKitPlaybackEngine()
            vlcEngine = vlc
            avEngine = nil
            engine = vlc
        }
    }

    // MARK: - 派生状态

    var media: Media { baseMedia }
    var isShowPlayback: Bool { currentEpisode != nil || baseMedia.type == .tv }
    var anySidePanelOpen: Bool { sidePanel != nil }
    var hasNextEpisode: Bool { episodeIndex >= 0 && episodeIndex < episodes.count - 1 }
    var hasPrevEpisode: Bool { episodeIndex > 0 }
    var nextEpisode: Episode? { hasNextEpisode ? episodes[episodeIndex + 1] : nil }
    var showsBufferingOverlay: Bool { (buffering || opening) && error == nil }

    var isNetworkSource: Bool {
        guard let uri = currentSource?.uri else {
            return PlaybackUriClassifier.isNetworkUri(baseMedia.path)
        }
        return PlaybackUriClassifier.isNetworkUri(uri)
    }

    /// 顶栏 / 加载浮层的传输速率文案。
    var transferRateLabel: String {
        PlayerFormatting.formatTransferRate(
            bytesPerSecond: transferBytesPerSecond,
            showZero: buffering || opening || isNetworkSource || controlsVisible
        )
    }

    var mediaIdForProgress: String { currentEpisode?.id ?? baseMedia.id }

    /// 当前界面是否为横向（由播放器根视图上报，仅供探针使用）。
    var debugIsLandscape = false

    /// UI 测试探针用的状态快照（`key=value;` 形式）。
    var debugStateDescription: String {
        let panel: String
        switch sidePanel {
        case .episodes: panel = "episodes"
        case .audio: panel = "audio"
        case .subtitle: panel = "subtitle"
        case .speed: panel = "speed"
        case nil: panel = "none"
        }
        let fields: [(String, String)] = [
            ("pos", "\(positionMs)"), ("dur", "\(durationMs)"),
            ("playing", playing ? "1" : "0"), ("buffering", buffering ? "1" : "0"), ("opening", opening ? "1" : "0"),
            ("completed", completed ? "1" : "0"), ("controls", controlsVisible ? "1" : "0"),
            ("panel", panel), ("locked", screenLocked ? "1" : "0"),
            ("rate", String(format: "%.2f", rate)), ("vol", "\(Int(volume.rounded()))"),
            ("bright", String(format: "%.2f", screenBrightness)),
            ("autonext", "\(autoNextSeconds)"), ("epindex", "\(episodeIndex)"), ("epcount", "\(episodes.count)"),
            ("audio", "\(audioTracks.count)"), ("subs", "\(embeddedSubtitleTracks.count)"), ("extsubs", "\(uniqueExternalSubs.count)"),
            ("sub", selectedSubtitleId ?? "-"), ("ext", selectedExternalSubtitleUri == nil ? "0" : "1"),
            ("net", isNetworkSource ? "1" : "0"), ("land", debugIsLandscape ? "1" : "0"),
            ("toast", toast ?? ""), ("err", error ?? ""), ("title", title),
        ]
        return fields.map { "\($0.0)=\($0.1)" }.joined(separator: ";")
    }

    private static func makeTitle(media: Media, episode: Episode?) -> String {
        guard let episode else { return media.title }
        return "\(media.title) - \(PlayerFormatting.episodeLabel(episode))"
    }

    // MARK: - 生命周期

    func start() async {
        guard !started else { return }
        started = true
        configurePlatformPlayback()
        startTicker()
        scheduleHideControls()

        if baseMedia.type == .tv, currentEpisode == nil {
            // 剧集条目指向的是目录而不是文件：解析成「最近看过的那一集，否则第一集」。
            let list = await appState.playerEpisodes(showId: baseMedia.id, keeping: nil)
            let progress = (try? await appState.progressRepo?.getAllProgress()) ?? [:]
            if let pick = PlayerEpisodeSelection.episodeToOpen(episodes: list, progressByMediaId: progress) {
                currentEpisode = pick.episode
                title = Self.makeTitle(media: baseMedia, episode: pick.episode)
                assetKey = pick.episode.id
                if context.startOffsetMs == nil, let resume = pick.resumeMs {
                    positionMs = resume
                    lastPersistedMs = resume
                }
            }
        }

        var startAt = context.startOffsetMs
        if startAt == nil, positionMs > 0 {
            startAt = positionMs
        } else if startAt == nil,
                  let saved = try? await appState.progressRepo?.getProgress(mediaId: mediaIdForProgress),
                  saved.hasResumePoint {
            startAt = saved.positionMs
            positionMs = saved.positionMs
            lastPersistedMs = saved.positionMs
        }

        updateWindowTitle()
        Task { await loadEpisodePlaylist() }
        await openCurrent(startAt: startAt)
    }

    /// 关闭播放器（返回键 / Esc / 错误浮层「返回」）。
    func handleBack() async {
        guard !closed else { return }
        let backStart = ProcessInfo.processInfo.systemUptime
        FilmlyLog.info(.playback, "handleBack 开始", [
            "mediaId": baseMedia.id,
            "episodeId": currentEpisode?.id ?? "-",
        ])
        // 先标记关闭并先把手机转回竖屏，避免全屏 dismiss 动画与屏幕旋转并发卡死。
        markClosing()
        FilmlyLog.info(.playback, "handleBack 已标记关闭", ["mediaId": baseMedia.id])
        #if os(iOS)
        await ShellOrientationLock.rotateToPortraitBeforeDismiss()
        #endif
        restorePlatformAfterPlayback()
        FilmlyLog.info(.playback, "handleBack 已恢复平台状态", ["mediaId": baseMedia.id])
        appState.activePlayback = nil
        FilmlyLog.info(.playback, "handleBack 已置空 activePlayback", ["mediaId": baseMedia.id])
        #if os(iOS)
        Task { @MainActor in
            await Task.yield()
            ShellOrientationLock.isClosingPlayer = false
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            ShellOrientationLock.logPostDismissSnapshot()
        }
        #endif
        await finalizeShutdown()
        let shutdownMs = Int(((ProcessInfo.processInfo.systemUptime - backStart) * 1000).rounded())
        FilmlyLog.info(.playback, "handleBack finalizeShutdown 完成", [
            "mediaId": baseMedia.id,
            "elapsedMs": "\(shutdownMs)",
        ])
        let state = appState
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            try? await state.reloadAllData()
        }
    }

    /// 视图被直接移除（例如通过系统红叉或 ⌘W 关闭独立播放窗口）时的兜底清理。
    func viewDidDisappear() {
        guard !closed else {
            FilmlyLog.debug(.playback, "PlayerView viewDidDisappear（已关闭）", ["mediaId": baseMedia.id])
            return
        }
        FilmlyLog.notice(.playback, "PlayerView viewDidDisappear 触发兜底清理", ["mediaId": baseMedia.id])
        markClosing()
        restorePlatformAfterPlayback()
        let state = appState
        Task {
            await finalizeShutdown()
            try? await Task.sleep(nanoseconds: 300_000_000)
            try? await state.reloadAllData()
        }
    }

    /// App 即将离开焦点（如手势上滑悬停）：趁渲染管线尚活跃提前截取静态冻结帧。
    func appWillResignActive() {
        guard !closed else { return }
        vlcEngine?.captureBackgroundSnapshot()
    }

    /// App 进入后台：暂停解码防止花屏并把进度落盘。
    func appDidEnterBackground() {
        guard !closed else { return }
        FilmlyLog.info(.playback, "播放器进入后台暂停并挂起画面", [
            "mediaId": baseMedia.id,
            "posMs": "\(positionMs)",
        ])
        if let vlcEngine {
            vlcEngine.prepareForBackground()
        } else if let avEngine {
            avWasPlayingBeforeBackground = playing
            if playing {
                Task { await avEngine.pause() }
            }
        }
        Task { await persistProgress(force: true) }
    }

    /// App 回到前台：保缓冲平滑恢复播放，并在首帧渲染后揭开冻结帧。
    func appDidBecomeActive() {
        guard !closed else { return }
        if let vlcEngine {
            FilmlyLog.info(.playback, "播放器回到前台平滑续播", [
                "mediaId": baseMedia.id,
            ])
            vlcEngine.resumeFromBackground()
        } else if let avEngine, avWasPlayingBeforeBackground {
            avWasPlayingBeforeBackground = false
            Task { await avEngine.play() }
        }
    }

    private func markClosing() {
        closed = true
        cancelAutoNext()
        ticker?.invalidate()
        ticker = nil
        openGeneration += 1
    }

    private func finalizeShutdown() async {
        await persistProgress(force: true)
        await engine.teardown()
        #if os(iOS)
        Task.detached(priority: .utility) {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                FilmlyLog.info(.playback, "AVAudioSession 已后台停用")
            } catch {
                FilmlyLog.warning(.playback, "AVAudioSession 后台停用失败", ["error": error.localizedDescription])
            }
        }
        #endif
    }

    // MARK: - 打开媒体

    func retry() {
        Task { await openCurrent(startAt: positionMs) }
    }

    private func openCurrent(startAt: Int?) async {
        guard !closed else { return }
        openGeneration += 1
        let generation = openGeneration
        opening = true
        buffering = true
        playing = false
        error = nil
        completed = false
        completedHandled = false
        externalSubs = []
        externalSubsLoaded = false
        autoSubtitleKey = nil
        audioTracks = []
        subtitleTracks = []
        selectedAudioId = nil
        selectedSubtitleId = nil
        selectedExternalSubtitleUri = nil
        smartSkipMarkers = []
        activeSkipMarker = nil
        rateEstimator.reset()
        transferBytesPerSecond = 0
        proxyBufferAheadMs = 0
        lastProxyBufferPollAt = .distantPast
        cancelAutoNext()
        isSwitching = true
        defer {
            if generation == openGeneration { isSwitching = false }
        }

        let openStart = ProcessInfo.processInfo.systemUptime
        FilmlyLog.info(.playback, "开始打开媒体", [
            "mediaId": baseMedia.id,
            "episodeId": currentEpisode?.id ?? "-",
            "startAtMs": "\(startAt ?? 0)",
        ])

        do {
            if baseMedia.type == .tv, currentEpisode == nil {
                throw PlaybackResolverError.noEpisodes
            }
            let source: PlaybackSource
            if let ep = currentEpisode, preloadedNextEpisodeId == ep.id, let cached = preloadedNextSource {
                source = cached
                preloadedNextEpisodeId = nil
                preloadedNextSource = nil
                FilmlyLog.info(.playback, "命中下一集预加载缓存，跳过远端解析", ["episodeId": ep.id])
            } else {
                source = try await appState.playerMakeResolver().resolve(media: baseMedia, episode: currentEpisode)
            }
            guard generation == openGeneration, !closed else { return }
            currentSource = source
            Task { await loadSmartSkipMarkers(generation: generation) }

            try await engine.open(source: source, startPositionMs: max(0, startAt ?? 0))
            guard generation == openGeneration, !closed else { return }
            await engine.setVolume(Int(volume.rounded()))
            await engine.setRate(rate)
            await engine.play()
            isSwitching = false
            let elapsedMs = Int(((ProcessInfo.processInfo.systemUptime - openStart) * 1000).rounded())
            FilmlyLog.info(.playback, "媒体打开并起播成功", [
                "mediaId": baseMedia.id,
                "episodeId": currentEpisode?.id ?? "-",
                "elapsedMs": "\(elapsedMs)",
            ])
            // 首帧出来（或缓冲稳定且已知时长）之前保持 opening，避免黑屏时加载圈提前消失。
            await loadExternalSubtitles(source: source, generation: generation)
        } catch {
            guard generation == openGeneration, !closed else { return }
            opening = false
            buffering = false
            let elapsedMs = Int(((ProcessInfo.processInfo.systemUptime - openStart) * 1000).rounded())
            let desc = Self.describe(error)
            FilmlyLog.warning(.playback, "打开媒体失败", [
                "mediaId": baseMedia.id,
                "episodeId": currentEpisode?.id ?? "-",
                "elapsedMs": "\(elapsedMs)",
                "error": desc,
            ])
            self.error = "无法打开媒体：\(desc)"
        }
    }

    private static func describe(_ error: Error) -> String {
        if let localized = (error as? LocalizedError)?.errorDescription, !localized.isEmpty {
            return localized
        }
        return error.localizedDescription
    }

    private func markMediaReady() {
        if opening { opening = false }
    }

    private func loadExternalSubtitles(source: PlaybackSource, generation: Int) async {
        var found = source.subtitles
        if let generated = await findGeneratedSubtitle(source: source) {
            found.append(generated)
        }
        guard generation == openGeneration, !closed else { return }
        externalSubs = found
        externalSubsLoaded = true
        await applyPreferredSubtitle()
    }

    /// 已索引但没有同目录字幕文件的媒体：把索引里的字幕导出成 SRT，作为「AI 转录」条目提供。
    private func findGeneratedSubtitle(source: PlaybackSource) async -> PlaybackSubtitleSource? {
        guard PlaybackUriClassifier.localFilePath(source.uri) != nil, source.subtitles.isEmpty else { return nil }
        let segments = await appState.playerTranscripts(assetId: assetKey)
        guard !segments.isEmpty else { return nil }
        let language = segments.map { $0.language.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && $0 != "und" } ?? "source"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("open-filmly-ai-subtitles", isDirectory: true)
        guard let file = try? PlayerTranscriptSubtitleExporter.writeSrt(segments: segments, assetId: assetKey, directory: directory) else {
            return nil
        }
        return PlaybackSubtitleSource(uri: file.absoluteString, title: "AI 转录 · \(language)", language: language)
    }

    private func loadSmartSkipMarkers(generation: Int) async {
        let markers = await appState.playerSmartSkipMarkers(assetId: assetKey)
        guard generation == openGeneration, !closed else { return }
        smartSkipMarkers = markers
        activeSkipMarker = PlayerSmartSkipMarker.active(in: markers, positionMs: positionMs)
    }

    // MARK: - 轮询同步（对应 Flutter 的各条 stream 订阅）

    private func startTicker() {
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func tick() {
        guard !closed else { return }
        let now = Date()
        if !isSwitching {
            syncEngineState()
        }
        advanceTimers(now: now)
        if now.timeIntervalSince(lastRateSampleAt) >= 0.8 {
            lastRateSampleAt = now
            rateEstimator.sample(
                now: now,
                bufferMs: bufferMs,
                positionMs: positionMs,
                isPlaying: playing,
                isBuffering: buffering,
                isOpening: opening
            )
            if rateEstimator.bytesPerSecond != transferBytesPerSecond {
                transferBytesPerSecond = rateEstimator.bytesPerSecond
            }
        }
        if (playing || buffering), isNetworkSource, durationMs > 0,
           let uri = currentSource?.uri, uri.hasPrefix("http://127.0.0.1:"),
           now.timeIntervalSince(lastProxyBufferPollAt) >= 0.5 {
            lastProxyBufferPollAt = now
            pollProxyBufferTelemetry(uri: uri)
        }
    }

    private func pollProxyBufferTelemetry(uri: String) {
        let generation = openGeneration
        let expectedDuration = durationMs
        let proxy = appState.proxyServer
        Task { [weak self] in
            guard let telemetry = await proxy?.bufferTelemetry(forStreamUrl: uri), telemetry.totalBytes > 0 else {
                return
            }
            let aheadBytes = max(0, telemetry.contiguousCachedEndOffset - telemetry.currentReadOffset)
            let aheadMs = Int((Double(aheadBytes) / Double(telemetry.totalBytes)) * Double(expectedDuration))
            await MainActor.run {
                guard let self, !self.closed, self.openGeneration == generation else { return }
                self.proxyBufferAheadMs = max(0, aheadMs)
            }
        }
    }

    private func syncEngineState() {
        let state = engine.state

        if !dragging, dragSeekTargetMs == nil, state.positionMs != positionMs {
            positionMs = state.positionMs
            let active = PlayerSmartSkipMarker.active(in: smartSkipMarkers, positionMs: positionMs)
            if active != activeSkipMarker { activeSkipMarker = active }
            if abs(positionMs - lastPersistedMs) >= Self.persistIntervalMs {
                Task { await persistProgress(force: false) }
            }
            preloadNextEpisodeIfNeeded()
        }
        if state.durationMs != durationMs {
            durationMs = state.durationMs
        }
        let mergedBufferMs: Int
        if durationMs > 0 {
            mergedBufferMs = min(durationMs, max(state.bufferMs, positionMs + proxyBufferAheadMs))
        } else {
            mergedBufferMs = max(state.bufferMs, positionMs + proxyBufferAheadMs)
        }
        if mergedBufferMs != bufferMs {
            bufferMs = mergedBufferMs
        }
        if state.isPlaying != playing {
            let previous = lastMemoryPlaying
            lastMemoryPlaying = state.isPlaying
            if previous == nil, state.isPlaying {
                recordMemoryEvent(positionMs > 1000 ? .resumed : .started)
            } else if let previous, previous != state.isPlaying, !state.isCompleted {
                recordMemoryEvent(state.isPlaying ? .resumed : .paused)
            }
            playing = state.isPlaying
            if playing {
                markMediaReady()
                scheduleHideControls()
            }
        }
        if state.isBuffering != buffering {
            buffering = state.isBuffering
        }
        if !buffering, playing || durationMs > 0 {
            markMediaReady()
        }
        if let message = state.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
            if error != message {
                error = message
                opening = false
                buffering = false
            }
        }

        if state.audioTracks != audioTracks { audioTracks = state.audioTracks }
        if state.selectedAudioId != selectedAudioId { selectedAudioId = state.selectedAudioId }
        if state.selectedSubtitleId != selectedSubtitleId { selectedSubtitleId = state.selectedSubtitleId }
        if state.selectedExternalSubtitleUri != selectedExternalSubtitleUri {
            selectedExternalSubtitleUri = state.selectedExternalSubtitleUri
        }
        if state.subtitleTracks != subtitleTracks {
            subtitleTracks = state.subtitleTracks
            Task { await applyPreferredSubtitle() }
        }

        if state.isCompleted {
            if !completedHandled {
                completedHandled = true
                completed = true
                recordMemoryEvent(.completed)
                Task { await persistProgress(force: true) }
                if hasNextEpisode {
                    startAutoNextCountdown()
                } else {
                    showToast("播放完毕")
                    showControls()
                }
            }
        } else if completedHandled {
            completedHandled = false
            completed = false
        }
    }

    private func advanceTimers(now: Date) {
        if let deadline = hideDeadline, now >= deadline {
            hideDeadline = nil
            // 不要求正在播放：移动端 VLC 可能在仍然观看时报告为暂停，控制层照样要自动收起。
            if !dragging, error == nil, !anySidePanelOpen, !speedPopoverVisible, !opening,
               companionRequest == nil, controlsVisible {
                controlsVisible = false
                PlayerPlatform.hideCursorUntilMouseMoves()
            }
        }
        if let deadline = toastDeadline, now >= deadline {
            toastDeadline = nil
            toast = nil
        }
        if let deadline = verticalHudDeadline, now >= deadline {
            verticalHudDeadline = nil
            verticalHudVisible = false
            verticalGestureMode = .none
        }
        if let deadline = doubleTapHintDeadline, now >= deadline {
            doubleTapHintDeadline = nil
            doubleTapHint = .none
            doubleTapAccumSeconds = 0
        }
        if let next = autoNextTickAt, now >= next {
            if autoNextSeconds <= 1 {
                autoNextTickAt = nil
                autoNextSeconds = 0
                Task { await playAdjacentEpisode(1) }
            } else {
                autoNextSeconds -= 1
                autoNextTickAt = next.addingTimeInterval(1)
            }
        }
    }

    // MARK: - 字幕自动选择

    private func applyPreferredSubtitle() async {
        guard !closed else { return }
        if applyingSubtitlePreference {
            subtitlePreferencePending = true
            return
        }
        applyingSubtitlePreference = true
        defer { applyingSubtitlePreference = false }
        repeat {
            subtitlePreferencePending = false
            guard let selected = SubtitlePreference.choose(embedded: subtitleTracks, external: externalSubs),
                  selected.key != autoSubtitleKey else { continue }
            switch selected {
            case .external(let file):
                await engine.addExternalSubtitle(uri: file.uri, title: file.title)
            case .embedded(let track):
                await engine.selectSubtitle(id: track.id)
            }
            autoSubtitleKey = selected.key
        } while subtitlePreferencePending && !closed
    }

    // MARK: - 进度保存

    private func persistProgress(force: Bool) async {
        guard let repository = appState.progressRepo else { return }
        // 时长未知说明这次根本没播起来：不要用残缺数据覆盖已有进度。
        guard durationMs > 0 else { return }
        let mediaId = mediaIdForProgress
        guard let snapshot = PlaybackProgress.capture(
            mediaId: mediaId,
            positionMs: positionMs,
            durationMs: durationMs,
            completed: completed
        ) else {
            if force {
                try? await repository.removeProgress(mediaId: mediaId)
            }
            return
        }
        lastPersistedMs = snapshot.positionMs
        try? await repository.upsertProgress(snapshot)
    }

    private func recordMemoryEvent(_ kind: WatchEventKind) {
        appState.playerRecordWatchEvent(
            mediaId: baseMedia.id,
            episodeId: currentEpisode?.id,
            kind: kind,
            positionMs: positionMs,
            durationMs: durationMs
        )
    }

    // MARK: - 控制层显隐

    func scheduleHideControls() {
        if anySidePanelOpen || speedPopoverVisible {
            // 抽屉 / 浮层打开时保持控制层。
            hideDeadline = nil
            return
        }
        hideDeadline = Date().addingTimeInterval(Self.controlsHideDelay)
    }

    func showControls() {
        if !controlsVisible { controlsVisible = true }
        scheduleHideControls()
    }

    func toggleControls() {
        if controlsVisible {
            hideDeadline = nil
            controlsVisible = false
        } else {
            showControls()
        }
    }

    /// 桌面端：鼠标在画面上移动。
    func pointerMoved() {
        showControls()
    }

    /// 画面单击（桌面与移动端通用）。
    func surfaceTapped() {
        if anySidePanelOpen {
            closeAllSidePanels()
        } else {
            toggleControls()
        }
    }

    func showToast(_ message: String) {
        toast = message
        toastDeadline = Date().addingTimeInterval(1)
    }

    // MARK: - 播放控制

    func togglePlay() {
        cancelAutoNext()
        let wasPlaying = playing
        Task {
            if wasPlaying {
                await engine.pause()
            } else {
                await engine.play()
            }
        }
        showControls()
    }

    func skip(deltaMs: Int, showsToast: Bool = true) {
        cancelAutoNext()
        let target = positionMs + deltaMs
        let clamped = target < 0 ? 0 : (durationMs > 0 && target > durationMs ? durationMs : target)
        positionMs = clamped
        Task { await engine.seek(toMs: clamped) }
        recordMemoryEvent(.seeked)
        if showsToast {
            let seconds = abs(deltaMs) / 1000
            showToast(deltaMs < 0 ? "−\(seconds)s" : "+\(seconds)s")
        }
        showControls()
    }

    func seek(toMs target: Int) {
        let clamped = max(0, durationMs > 0 ? min(target, durationMs) : target)
        positionMs = clamped
        Task { await engine.seek(toMs: clamped) }
    }

    func setRate(_ value: Double) {
        let clamped = PlayerFormatting.clampRate(value)
        rate = clamped
        Task { await engine.setRate(clamped) }
        showToast(PlayerFormatting.formatRate(clamped))
    }

    func nudgeRate(_ delta: Double) {
        setRate(rate + delta)
        showControls()
    }

    func setVolume(_ value: Double) {
        let clamped = min(100, max(0, value))
        volume = clamped
        muted = clamped <= 0
        if clamped > 0 { volumeBeforeMute = clamped }
        Task { await engine.setVolume(Int(clamped.rounded())) }
    }

    func toggleMute() {
        if muted || volume <= 0 {
            setVolume(volumeBeforeMute > 0 ? volumeBeforeMute : 100)
            showToast("取消静音")
        } else {
            volumeBeforeMute = volume
            setVolume(0)
            showToast("静音")
        }
        showControls()
    }

    func toggleFullScreen() {
        PlayerWindowActions.toggleFullScreen()
    }

    func toggleAlwaysOnTop() {
        alwaysOnTop.toggle()
        PlayerWindowActions.setAlwaysOnTop(alwaysOnTop)
        showToast(alwaysOnTop ? "窗口置顶" : "取消置顶")
    }

    func showOriginalQualityToast() {
        showToast("当前为原画")
    }

    func skipActiveMarker() {
        guard let marker = activeSkipMarker else { return }
        activeSkipMarker = nil
        positionMs = marker.endMs
        Task { await engine.seek(toMs: marker.endMs) }
        recordMemoryEvent(marker.kind == "outro" ? .skippedCredits : .skippedIntro)
        showToast(marker.label)
    }

    // MARK: - 进度条拖动

    func sliderDragBegan() {
        dragging = true
        cancelAutoNext()
        hideDeadline = nil
    }

    func sliderDragChanged(_ valueMs: Double) {
        positionMs = Int(valueMs.rounded())
    }

    func sliderDragEnded(_ valueMs: Double) {
        let target = Int(valueMs.rounded())
        positionMs = target
        Task {
            await engine.seek(toMs: target)
            // 等内核位置跟上再恢复同步，避免滑块回弹到旧位置。
            try? await Task.sleep(nanoseconds: 350_000_000)
            dragging = false
        }
        scheduleHideControls()
    }

    // MARK: - 音轨 / 字幕

    func selectAudioTrack(_ track: PlaybackTrack) {
        selectedAudioId = track.id
        Task { await engine.selectAudioTrack(id: track.id) }
    }

    func selectEmbeddedSubtitle(_ track: PlaybackTrack) {
        selectedSubtitleId = track.id
        selectedExternalSubtitleUri = nil
        Task { await engine.selectSubtitle(id: track.id) }
    }

    func disableSubtitles() {
        selectedSubtitleId = nil
        selectedExternalSubtitleUri = nil
        Task { await engine.selectSubtitle(id: nil) }
    }

    func selectExternalSubtitle(_ subtitle: PlaybackSubtitleSource) {
        selectedExternalSubtitleUri = subtitle.uri
        Task { await engine.addExternalSubtitle(uri: subtitle.uri, title: subtitle.title) }
    }

    var subtitlesOff: Bool { selectedSubtitleId == nil && selectedExternalSubtitleUri == nil }

    /// 面板里展示的内嵌字幕轨（外挂字幕挂载后在内核里也会占一条轨道，这里不重复列出）。
    var embeddedSubtitleTracks: [PlaybackTrack] {
        subtitleTracks.filter { !$0.isExternal && $0.id != "-1" && !$0.id.isEmpty }
    }

    func isEmbeddedSubtitleSelected(_ track: PlaybackTrack) -> Bool {
        selectedExternalSubtitleUri == nil && selectedSubtitleId == track.id
    }

    /// 去重后的外挂字幕。
    var uniqueExternalSubs: [PlaybackSubtitleSource] {
        var seen = Set<String>()
        return externalSubs.filter { seen.insert($0.uri).inserted }
    }

    func requestSubtitleImport() {
        hideDeadline = nil
        subtitleImporterPresented = true
    }

    /// 用户手动挑选的字幕文件（文件拷贝放到后台线程执行，避免阻塞主线程）。
    func importSubtitle(from picked: URL) {
        let label = picked.lastPathComponent
        Task {
            let usable = await Task.detached(priority: .userInitiated) {
                let scoped = picked.startAccessingSecurityScopedResource()
                defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("open-filmly-picked-subtitles", isDirectory: true)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let local = directory.appendingPathComponent("\(UUID().uuidString.prefix(8))-\(label)")
                if (try? FileManager.default.copyItem(at: picked, to: local)) != nil {
                    return local
                }
                return picked
            }.value
            guard !closed else { return }
            let subtitle = PlaybackSubtitleSource(uri: usable.absoluteString, title: label)
            if !externalSubs.contains(where: { $0.title == label }) {
                externalSubs.append(subtitle)
            }
            selectedExternalSubtitleUri = subtitle.uri
            // 手动选择优先于自动选择。
            autoSubtitleKey = PreferredSubtitleSelection.external(subtitle).key
            await engine.addExternalSubtitle(uri: subtitle.uri, title: label)
            showToast("已加载字幕：\(label)")
            scheduleHideControls()
        }
    }

    // MARK: - 右侧抽屉

    func closeAllSidePanels() {
        guard anySidePanelOpen else { return }
        sidePanel = nil
        scheduleHideControls()
    }

    private func open(panel: PlayerSidePanel) {
        sidePanel = panel
        controlsVisible = true
        hideDeadline = nil
    }

    func openEpisodePanel() {
        guard !episodes.isEmpty else { return }
        syncPanelToPlayingEpisode()
        open(panel: .episodes)
        ensureSeasonMeta(panelSeason)
    }

    func toggleEpisodePanel() {
        if sidePanel == .episodes {
            closeAllSidePanels()
        } else {
            openEpisodePanel()
        }
    }

    func openAudioPanel() { open(panel: .audio) }
    func openSubtitlePanel() { open(panel: .subtitle) }
    func openMobileSpeedPanel() { open(panel: .speed) }

    func presentSpeedPopover() {
        hideDeadline = nil
        controlsVisible = true
        speedPopoverVisible = true
    }

    func dismissSpeedPopover() {
        speedPopoverVisible = false
        scheduleHideControls()
    }

    func selectPanelSeason(_ season: Int, keepPlayingPage: Bool) {
        panelSeason = season
        if keepPlayingPage, episodeIndex >= 0, episodes[episodeIndex].seasonNumber == season {
            // 仍在看这一季时，停留在包含正在播放那一集的分页。
            syncPanelToPlayingEpisode()
        } else {
            episodePageIndex = 0
        }
        ensureSeasonMeta(season)
    }

    // MARK: - 剧集

    private func loadEpisodePlaylist() async {
        guard isShowPlayback else { return }
        let list = await appState.playerEpisodes(showId: baseMedia.id, keeping: currentEpisode)
        guard !closed else { return }
        episodes = list
        episodeIndex = currentEpisode.flatMap { current in list.firstIndex { $0.id == current.id } } ?? -1
        if episodeIndex >= 0 {
            syncPanelToPlayingEpisode()
        } else {
            panelSeason = list.first?.seasonNumber ?? 1
        }
        // 预取当前季的 TMDB 中文标题。
        ensureSeasonMeta(panelSeason)
    }

    private func ensureSeasonMeta(_ seasonNumber: Int) {
        guard isShowPlayback, requestedSeasonMeta.insert(seasonNumber).inserted else { return }
        loadingSeasonMeta = true
        Task {
            let meta = await appState.playerSeasonMeta(show: baseMedia, seasonNumber: seasonNumber)
            for (episodeNumber, details) in meta {
                tmdbEpisodeMeta["\(seasonNumber):\(episodeNumber)"] = details
            }
            if meta.isEmpty {
                // 失败时允许下次打开面板重试。
                requestedSeasonMeta.remove(seasonNumber)
            }
            loadingSeasonMeta = false
        }
    }

    func meta(for episode: Episode) -> TmdbEpisodeDetails? {
        tmdbEpisodeMeta["\(episode.seasonNumber):\(episode.episodeNumber)"]
    }

    func displayEpisodeTitle(_ episode: Episode) -> String {
        PlayerFormatting.displayEpisodeTitle(episode, tmdbName: meta(for: episode)?.name)
    }

    func displayEpisodeOverview(_ episode: Episode) -> String {
        meta(for: episode)?.overview ?? ""
    }

    /// 让季标签与分页对齐到正在播放的那一集（按集号分页，而不是按列表下标）。
    private func syncPanelToPlayingEpisode() {
        guard episodeIndex >= 0, episodeIndex < episodes.count else { return }
        let current = episodes[episodeIndex]
        panelSeason = current.seasonNumber
        episodePageIndex = PlayerEpisodePanelLayout.pageIndex(forEpisodeNumber: current.episodeNumber)
    }

    var episodePanelLayout: PlayerEpisodePanelLayout {
        PlayerEpisodePanelLayout(episodes: episodes, requestedSeason: panelSeason, requestedPage: episodePageIndex)
    }

    func globalIndex(of episode: Episode) -> Int {
        episodes.firstIndex { $0.id == episode.id } ?? -1
    }

    func playAdjacentEpisode(_ delta: Int) async {
        let target = episodeIndex + delta
        guard target >= 0, target < episodes.count else { return }
        await playEpisode(at: target, toast: delta > 0 ? "下一集" : "上一集")
    }

    func playEpisode(at targetIndex: Int, toast: String? = nil) async {
        cancelAutoNext()
        guard targetIndex >= 0, targetIndex < episodes.count, !closed else { return }
        await persistProgress(force: true)

        let episode = episodes[targetIndex]
        isSwitching = true
        await engine.stop()
        currentEpisode = episode
        assetKey = episode.id
        lastMemoryPlaying = nil
        title = Self.makeTitle(media: baseMedia, episode: episode)
        episodeIndex = targetIndex
        // 分页按「每季的集号区间」（1-10 / 11-20…）计算，而不是全局播放列表下标。
        syncPanelToPlayingEpisode()
        positionMs = 0
        durationMs = 0
        bufferMs = 0
        lastPersistedMs = 0
        updateWindowTitle()
        await openCurrent(startAt: nil)
        if let toast { showToast(toast) }
    }

    private func startAutoNextCountdown() {
        cancelAutoNext()
        autoNextSeconds = Self.autoNextDelaySeconds
        autoNextTickAt = Date().addingTimeInterval(1)
        showControls()
    }

    func cancelAutoNext() {
        autoNextTickAt = nil
        if autoNextSeconds != 0 { autoNextSeconds = 0 }
    }

    // MARK: - AI 伴看

    func openCompanion() {
        hideDeadline = nil
        // AI 字幕伴看为 Filmly AI Pro 能力，进入前校验一次性买断权益。
        appState.requireAiPro { [weak self] in
            guard let self else { return }
            Task { await self.presentCompanion() }
        }
    }

    private func presentCompanion() async {
        guard let uri = currentSource?.uri, let localPath = PlaybackUriClassifier.localFilePath(uri) else {
            showToast("AI Companion 当前只支持本地媒体")
            return
        }
        var segments = await appState.playerTranscripts(assetId: assetKey)
        if segments.isEmpty {
            // 优先用现成的同目录字幕建立索引，这样不做语音识别也能伴看。
            await appState.playerIndexLocalMedia(assetId: assetKey, title: title, localPath: localPath)
            segments = await appState.playerTranscripts(assetId: assetKey)
        }
        guard !segments.isEmpty else {
            showToast("这部媒体还没有可用字幕。可先放同目录 .srt，或在 Media Intelligence 里建立索引")
            return
        }
        guard !closed else { return }
        controlsVisible = true
        companionRequest = PlayerCompanionRequest(assetId: assetKey, positionMs: positionMs, title: title)
    }

    func dismissCompanion() {
        companionRequest = nil
        scheduleHideControls()
    }

    func jumpFromCompanion(toMs target: Int) {
        seek(toMs: target)
        dismissCompanion()
    }

    func openAiSettingsFromCompanion() {
        companionRequest = nil
        let state = appState
        Task {
            await handleBack()
            state.pushDestination(.aiSettings)
        }
    }

    // MARK: - 移动端手势

    func toggleScreenLock() {
        PlayerPlatform.selectionHaptic()
        screenLocked.toggle()
        if screenLocked { sidePanel = nil }
        #if os(iOS)
        if screenLocked {
            let orientation = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.interfaceOrientation
            ShellOrientationLock.lockedOrientationMask = (orientation?.isLandscape == true) ? .landscape : .portrait
        } else {
            ShellOrientationLock.lockedOrientationMask = nil
        }
        ShellOrientationLock.refreshSupportedOrientationsChain()
        #endif
        showToast(screenLocked ? "屏幕已锁定" : "屏幕已解锁")
        scheduleHideControls()
    }

    /// 切换手机端竖屏半屏 / 横屏全屏，不断流、不重建引擎。
    func toggleFullscreen(currentlyLandscape: Bool) {
        #if os(iOS)
        PlayerPlatform.selectionHaptic()
        if screenLocked {
            screenLocked = false
        }
        ShellOrientationLock.requestPhoneOrientation(landscape: !currentlyLandscape)
        scheduleHideControls()
        #endif
    }

    var gesturesBlocked: Bool { screenLocked || anySidePanelOpen }

    /// 三区双击：左 1/3 快退 10s、中 1/3 暂停 / 播放、右 1/3 快进 10s。
    func handleMobileDoubleTap(x: CGFloat, width rawWidth: CGFloat) {
        guard !gesturesBlocked else { return }
        let width = min(1600, max(320, rawWidth))
        if x < width / 3 {
            PlayerPlatform.lightImpactHaptic()
            triggerDoubleTapHint(.backward)
            skip(deltaMs: -Self.skipStepMs, showsToast: false)
        } else if x > width * 2 / 3 {
            PlayerPlatform.lightImpactHaptic()
            triggerDoubleTapHint(.forward)
            skip(deltaMs: Self.skipStepMs, showsToast: false)
        } else {
            PlayerPlatform.selectionHaptic()
            togglePlay()
        }
    }

    /// 连续同方向双击会累加秒数。
    private func triggerDoubleTapHint(_ hint: PlayerDoubleTapHint) {
        if doubleTapHint == hint {
            doubleTapAccumSeconds += Self.skipStepMs / 1000
        } else {
            doubleTapHint = hint
            doubleTapAccumSeconds = Self.skipStepMs / 1000
        }
        doubleTapHintDeadline = Date().addingTimeInterval(0.68)
    }

    func horizontalDragBegan() {
        guard !gesturesBlocked, durationMs > 0 else { return }
        hideDeadline = nil
        verticalHudDeadline = nil
        verticalHudVisible = false
        verticalGestureMode = .none
        dragSeekOriginMs = positionMs
        dragSeekTargetMs = positionMs
        dragSeekAccumDx = 0
    }

    func horizontalDragChanged(totalDx: CGFloat, screenWidth: CGFloat) {
        guard let origin = dragSeekOriginMs, durationMs > 0 else { return }
        dragSeekAccumDx = totalDx
        let width = min(1200, max(320, screenWidth))
        // 划过整屏宽约对应 90 秒，手感细腻可控。
        let deltaSeconds = Int((dragSeekAccumDx / width * 90).rounded())
        dragSeekTargetMs = min(durationMs, max(0, origin + deltaSeconds * 1000))
    }

    func horizontalDragEnded() {
        guard let target = dragSeekTargetMs else { return }
        positionMs = target
        dragSeekAccumDx = 0
        dragging = true
        Task {
            await engine.seek(toMs: target)
            dragSeekOriginMs = nil
            dragSeekTargetMs = nil
            try? await Task.sleep(nanoseconds: 350_000_000)
            dragging = false
        }
        scheduleHideControls()
    }

    func horizontalDragCancelled() {
        guard dragSeekTargetMs != nil else { return }
        dragSeekOriginMs = nil
        dragSeekTargetMs = nil
        dragSeekAccumDx = 0
        scheduleHideControls()
    }

    func verticalDragBegan(isLeftHalf: Bool) {
        guard !gesturesBlocked else { return }
        hideDeadline = nil
        verticalHudDeadline = nil
        verticalGestureMode = isLeftHalf ? .brightness : .volume
        verticalHudVisible = true
    }

    func verticalDragChanged(deltaY: CGFloat, screenHeight: CGFloat) {
        guard verticalGestureMode != .none else { return }
        let height = min(900, max(240, screenHeight))
        let deltaRatio = Double(-deltaY / (height * 0.65))
        switch verticalGestureMode {
        case .brightness:
            let next = min(1.0, max(0.05, screenBrightness + deltaRatio))
            screenBrightness = next
            #if os(iOS)
            if let screen = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first?.screen {
                screen.brightness = CGFloat(next)
            }
            #endif
            verticalHudVisible = true
        case .volume:
            let next = min(100, max(0, volume + deltaRatio * 100))
            volume = next
            muted = next <= 0.5
            if next > 0.5 { volumeBeforeMute = next }
            verticalHudVisible = true
            Task { await engine.setVolume(Int(next.rounded())) }
        case .none:
            break
        }
    }

    func verticalDragEnded() {
        guard verticalHudVisible else { return }
        // 延迟隐藏亮度 / 音量磨砂 HUD。
        verticalHudDeadline = Date().addingTimeInterval(0.48)
        scheduleHideControls()
    }

    /// 长按画面：临时开启 2.0x 倍速播放，松手后立即恢复原倍速。
    func longPressSpeedBegan() {
        guard !gesturesBlocked, !longPressSpeedActive else { return }
        PlayerPlatform.lightImpactHaptic()
        rateBeforeLongPress = rate
        longPressSpeedActive = true
        let boostRate = max(2.0, rate)
        rate = boostRate
        Task { await engine.setRate(boostRate) }
    }

    func longPressSpeedEnded() {
        guard longPressSpeedActive else { return }
        longPressSpeedActive = false
        let restored = rateBeforeLongPress
        rate = restored
        Task { await engine.setRate(restored) }
    }

    /// 双指捏合切换画面比例（原始比例 / 铺满屏幕）。
    func setAspectFill(_ fill: Bool) {
        guard aspectFill != fill else { return }
        PlayerPlatform.selectionHaptic()
        aspectFill = fill
        showToast(fill ? "铺满屏幕" : "原始比例")
    }

    /// 剧集播放至 70% 或距片尾 ≤ 90 秒时，后台静默解析下一集并预热首段缓存（4 MB）。
    private func preloadNextEpisodeIfNeeded() {
        guard !closed, hasNextEpisode, let next = nextEpisode, durationMs > 0 else { return }
        let remainingMs = durationMs - positionMs
        guard positionMs * 10 >= durationMs * 7 || remainingMs <= 90_000 else { return }
        if preloadedNextEpisodeId == next.id || preloadNextTask != nil { return }
        let media = baseMedia
        let resolver = appState.playerMakeResolver()
        preloadNextTask = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in self?.preloadNextTask = nil }
            }
            guard let resolved = try? await resolver.resolve(media: media, episode: next) else { return }
            // 对 HTTP / 本地代理直链静默预取前 4 MB 首帧缓冲，实现切集秒开。
            if let url = URL(string: resolved.uri), url.scheme?.lowercased().hasPrefix("http") == true {
                var req = URLRequest(url: url)
                req.setValue("bytes=0-4194303", forHTTPHeaderField: "Range")
                for (k, v) in resolved.httpHeaders { req.setValue(v, forHTTPHeaderField: k) }
                req.timeoutInterval = 15
                _ = try? await URLSession.shared.data(for: req)
            }
            await MainActor.run { [weak self] in
                guard let self, !self.closed else { return }
                self.preloadedNextEpisodeId = next.id
                self.preloadedNextSource = resolved
                FilmlyLog.info(.playback, "下一集后台预加载与首段缓存完成", ["episodeId": next.id])
            }
        }
    }

    // MARK: - 平台配置

    private func updateWindowTitle() {
        PlayerWindowActions.setTitle(title)
    }

    private func configurePlatformPlayback() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        UIApplication.shared.isIdleTimerDisabled = true
        if let currentBrightness = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first?.screen.brightness {
            screenBrightness = Double(currentBrightness)
        }
        // 点开视频默认保持竖屏，由用户点击全屏按钮或旋转手机自然进入横屏全屏
        ShellOrientationLock.lockedOrientationMask = nil
        ShellOrientationLock.refreshSupportedOrientationsChain()
        #elseif os(macOS)
        sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .userInitiated],
            reason: "Open Filmly 正在播放视频"
        )
        #endif
    }

    private func restorePlatformAfterPlayback() {
        guard !platformRestored else { return }
        platformRestored = true
        #if os(iOS)
        ShellOrientationLock.lockedOrientationMask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        #elseif os(macOS)
        if let sleepActivity {
            ProcessInfo.processInfo.endActivity(sleepActivity)
            self.sleepActivity = nil
        }
        PlayerWindowActions.setAlwaysOnTop(false)
        PlayerWindowActions.setTitle("播放器")
        NSCursor.setHiddenUntilMouseMoves(false)
        #endif
    }
}
