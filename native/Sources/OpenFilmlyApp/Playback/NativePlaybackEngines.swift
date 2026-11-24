import AVFoundation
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

// MARK: - 苹果原生 AVFoundation 硬解播放内核

@MainActor
@Observable
public final class AVPlayerPlaybackEngine: PlaybackEngineProtocol {
    public private(set) var state = PlaybackState()
    @ObservationIgnored public let player = AVPlayer()

    @ObservationIgnored private var timeObserverToken: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var rateObservation: NSKeyValueObservation?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var externalSubtitles: [PlaybackSubtitleSource] = []

    public init() {}

    public func open(source: PlaybackSource, startPositionMs: Int) async throws {
        await stop()
        externalSubtitles = source.subtitles
        state = PlaybackState(isPlaying: false, isBuffering: true, positionMs: startPositionMs, durationMs: 0, volume: state.volume)

        guard let url = Self.makeURL(from: source.uri) else {
            state.errorMessage = "无法解析视频地址：\(source.uri)"
            state.isBuffering = false
            return
        }

        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            state.errorMessage = "找不到媒体文件，请确认外置磁盘或网络共享已挂载"
            state.isBuffering = false
            return
        }

        var options: [String: Any] = [:]
        if !source.httpHeaders.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = source.httpHeaders
        }
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        player.volume = Float(state.volume) / 100.0

        let interval = CMTime(seconds: 0.4, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                let posSeconds = CMTimeGetSeconds(time)
                if posSeconds.isFinite && posSeconds >= 0 {
                    self.state.positionMs = Int(posSeconds * 1000)
                }
                if let dur = self.player.currentItem?.duration {
                    let durSec = CMTimeGetSeconds(dur)
                    if durSec.isFinite && durSec > 0 {
                        self.state.durationMs = Int(durSec * 1000)
                    }
                }
                self.state.isPlaying = self.player.rate > 0.01
            }
        }

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let newStatus = observed.status
            let errText = observed.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch newStatus {
                case .readyToPlay:
                    self.state.isBuffering = false
                    await self.refreshTracks()
                case .failed:
                    self.state.isBuffering = false
                    self.state.errorMessage = errText ?? "AVPlayer 无法解码当前格式，可切换 VLC 内核播放。"
                default:
                    break
                }
            }
        }

        rateObservation = player.observe(\.rate, options: [.new]) { [weak self] p, _ in
            let newRate = p.rate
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
                self?.state.isCompleted = true
                self?.state.isPlaying = false
            }
        }

        if startPositionMs > 0 {
            await seek(toMs: startPositionMs)
        }
    }

    public func play() async {
        player.play()
        player.rate = Float(state.rate)
        state.isPlaying = true
        state.isCompleted = false
    }

    public func pause() async {
        player.pause()
        state.isPlaying = false
    }

    public func seek(toMs positionMs: Int) async {
        let target = CMTime(seconds: Double(max(0, positionMs)) / 1000.0, preferredTimescale: 600)
        _ = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        state.positionMs = max(0, positionMs)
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
              let idx = Int(id), idx >= 0, idx < group.options.count else {
            return
        }
        item.select(group.options[idx], in: group)
    }

    public func selectSubtitle(id: String?) async {
        state.selectedSubtitleId = id
        guard let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else {
            return
        }
        guard let id else {
            item.select(nil, in: group)
            return
        }
        if let idx = Int(id), idx >= 0, idx < group.options.count {
            item.select(group.options[idx], in: group)
            return
        }
        if let target = externalSubtitles.first(where: { $0.id == id }),
           let option = group.options.first(where: { opt in
               target.language.map { opt.displayName.localizedCaseInsensitiveContains($0) } ?? false
           }) {
            item.select(option, in: group)
        }
    }

    public func addExternalSubtitle(uri: String, title: String) async {
        externalSubtitles.append(PlaybackSubtitleSource(uri: uri, title: title))
        await selectSubtitle(id: uri)
    }

    public func stop() async {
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
        player.replaceCurrentItem(with: nil)
        state.isPlaying = false
    }

    private func refreshTracks() async {
        guard let item = player.currentItem else { return }
        var audios: [PlaybackTrack] = []
        var subs: [PlaybackTrack] = []
        if let audioGroup = try? await item.asset.loadMediaSelectionGroup(for: .audible) {
            let selected = item.currentMediaSelection.selectedMediaOption(in: audioGroup)
            for (idx, opt) in audioGroup.options.enumerated() {
                let id = "\(idx)"
                if opt == selected { state.selectedAudioId = id }
                audios.append(PlaybackTrack(id: id, index: idx, title: opt.displayName, language: opt.locale?.language.languageCode?.identifier))
            }
        }
        if let subGroup = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
            let selected = item.currentMediaSelection.selectedMediaOption(in: subGroup)
            for (idx, opt) in subGroup.options.enumerated() {
                let id = "\(idx)"
                if opt == selected { state.selectedSubtitleId = id }
                subs.append(PlaybackTrack(id: id, index: idx, title: opt.displayName, language: opt.locale?.language.languageCode?.identifier))
            }
        }
        state.audioTracks = audios
        state.subtitleTracks = subs
    }

    private static func makeURL(from uri: String) -> URL? {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") || uri.hasPrefix("file://") {
            return URL(string: uri)
        }
        return URL(fileURLWithPath: uri)
    }
}

// MARK: - VLCKit 硬件全能播放内核（1:1 移植并修复 drawable 挂载竞态与 SMB 代理兼容）

@MainActor
@Observable
public final class VLCKitPlaybackEngine: NSObject, PlaybackEngineProtocol {
    public private(set) var state = PlaybackState()

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    @ObservationIgnored public let vlcPlayer = VLCMediaPlayer()
    #else
    @ObservationIgnored private let fallbackEngine = AVPlayerPlaybackEngine()
    #endif

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pendingOpen: (source: PlaybackSource, startPositionMs: Int, autoPlay: Bool)?
    @ObservationIgnored private var didSelectPreferredSubtitle = false
    @ObservationIgnored private var isDrawableAttached = false
    @ObservationIgnored private var externalSubtitles: [PlaybackSubtitleSource] = []

    public override init() {
        super.init()
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.delegate = self
        vlcPlayer.audio?.volume = 100
        #endif
    }

    /// 由 `NativeVLCVideoSurface` 在宿主原生视图创建后调用；若有挂起未开播的片源将立刻起播，杜绝黑屏有声竞态。
    public func attachDrawable(_ view: AnyObject) {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        if (vlcPlayer.drawable as AnyObject?) !== view {
            vlcPlayer.drawable = view
        }
        isDrawableAttached = true
        if let queued = pendingOpen {
            pendingOpen = nil
            startVlcPlayback(source: queued.source, startPositionMs: queued.startPositionMs, autoPlay: queued.autoPlay)
        }
        #endif
    }

    public func open(source: PlaybackSource, startPositionMs: Int) async throws {
        await stop()
        didSelectPreferredSubtitle = false
        externalSubtitles = source.subtitles
        state = PlaybackState(
            isPlaying: false,
            isBuffering: true,
            isCompleted: false,
            positionMs: max(0, startPositionMs),
            durationMs: 0,
            volume: state.volume,
            rate: state.rate
        )

        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let url = Self.makeURL(from: source.uri) else {
            state.errorMessage = "媒体地址无效：\(source.uri)"
            state.isBuffering = false
            return
        }
        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            state.errorMessage = "找不到媒体文件，请确认外置磁盘或网络共享已挂载"
            state.isBuffering = false
            return
        }

        if isDrawableAttached {
            startVlcPlayback(source: source, startPositionMs: startPositionMs, autoPlay: false)
        } else {
            pendingOpen = (source, startPositionMs, false)
        }
        #else
        try await fallbackEngine.open(source: source, startPositionMs: startPositionMs)
        state = fallbackEngine.state
        #endif
    }

    public func play() async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        if var queued = pendingOpen {
            queued.autoPlay = true
            pendingOpen = queued
            return
        }
        vlcPlayer.play()
        vlcPlayer.rate = Float(state.rate)
        vlcPlayer.audio?.volume = Int32(state.volume)
        state.isPlaying = true
        state.isCompleted = false
        #else
        await fallbackEngine.play()
        state = fallbackEngine.state
        #endif
    }

    public func pause() async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.pause()
        state.isPlaying = false
        #else
        await fallbackEngine.pause()
        state = fallbackEngine.state
        #endif
    }

    public func seek(toMs positionMs: Int) async {
        let target = max(0, positionMs)
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.time = VLCTime(int: Int32(clamping: target))
        state.positionMs = target
        #else
        await fallbackEngine.seek(toMs: target)
        state = fallbackEngine.state
        #endif
    }

    public func setRate(_ rate: Double) async {
        let clamped = min(4.0, max(0.25, rate))
        state.rate = clamped
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.rate = Float(clamped)
        #else
        await fallbackEngine.setRate(clamped)
        #endif
    }

    public func setVolume(_ volume: Int) async {
        let clamped = min(100, max(0, volume))
        state.volume = clamped
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.audio?.volume = Int32(clamped)
        #else
        await fallbackEngine.setVolume(clamped)
        #endif
    }

    public func selectAudioTrack(id: String) async {
        state.selectedAudioId = id
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        if let idx = Int32(id) {
            vlcPlayer.currentAudioTrackIndex = idx
        }
        refreshVlcTracks()
        #else
        await fallbackEngine.selectAudioTrack(id: id)
        state = fallbackEngine.state
        #endif
    }

    public func selectSubtitle(id: String?) async {
        didSelectPreferredSubtitle = true
        state.selectedSubtitleId = id
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let id else {
            vlcPlayer.currentVideoSubTitleIndex = -1
            refreshVlcTracks()
            return
        }
        if let idx = Int32(id) {
            vlcPlayer.currentVideoSubTitleIndex = idx
            refreshVlcTracks()
            return
        }
        if let sub = externalSubtitles.first(where: { $0.id == id }) {
            await addExternalSubtitle(uri: sub.uri, title: sub.title)
        }
        #else
        await fallbackEngine.selectSubtitle(id: id)
        state = fallbackEngine.state
        #endif
    }

    public func addExternalSubtitle(uri: String, title: String) async {
        didSelectPreferredSubtitle = true
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let url = Self.makeURL(from: uri) else { return }
        _ = vlcPlayer.addPlaybackSlave(url, type: .subtitle, enforce: true)
        if !externalSubtitles.contains(where: { $0.uri == uri }) {
            externalSubtitles.append(PlaybackSubtitleSource(uri: uri, title: title))
        }
        state.selectedSubtitleId = uri
        refreshVlcTracks()
        #else
        await fallbackEngine.addExternalSubtitle(uri: uri, title: title)
        state = fallbackEngine.state
        #endif
    }

    public func stop() async {
        timer?.invalidate()
        timer = nil
        pendingOpen = nil
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.stop()
        #else
        await fallbackEngine.stop()
        #endif
        state.isPlaying = false
    }

    /// 彻底销毁播放器宿主引用（仅在退出播放界面时调用，杜绝后台串音）。
    public func teardown() async {
        await stop()
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.delegate = nil
        vlcPlayer.drawable = nil
        #endif
        isDrawableAttached = false
    }

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    private func startVlcPlayback(source: PlaybackSource, startPositionMs: Int, autoPlay: Bool) {
        guard let url = Self.makeURL(from: source.uri) else {
            state.errorMessage = "媒体地址无效"
            state.isBuffering = false
            return
        }

        let isHttp = source.uri.hasPrefix("http://") || source.uri.hasPrefix("https://")
        let volumeValues = try? url.resourceValues(forKeys: [.volumeIsLocalKey])
        let isRemoteVolume = url.isFileURL && volumeValues?.volumeIsLocal == false
        let fileCacheMs = isRemoteVolume ? 8000 : 1500
        let networkCacheMs = isHttp ? 8000 : 3000

        let media = VLCMedia(url: url)
        media.addOptions([
            "network-caching": networkCacheMs,
            "file-caching": fileCacheMs,
            "live-caching": 3000,
            "sout-mux-caching": 1500,
            "avcodec-hw": "videotoolbox",
            // 禁止 VLC 直接读取本地未转码的 GBK 外挂字幕，统一交由我们的 UTF-8 标准化通道注入
            "sub-autodetect-file": false,
            "subsdec-encoding": "UTF-8",
            "subsdec-autodetect-utf8": true,
        ])

        for (key, value) in source.httpHeaders {
            if key.lowercased() == "user-agent" {
                media.addOption(":http-user-agent=\(value)")
            } else {
                media.addOption(":http-header=\(key): \(value)")
            }
        }
        if startPositionMs > 0 {
            media.addOption(":start-time=\(Double(startPositionMs) / 1000.0)")
        }

        vlcPlayer.media = media
        vlcPlayer.audio?.volume = Int32(state.volume)

        for (idx, sub) in source.subtitles.enumerated() {
            if let subUrl = Self.makeURL(from: sub.uri) {
                let isFirst = (idx == 0)
                _ = vlcPlayer.addPlaybackSlave(subUrl, type: .subtitle, enforce: isFirst)
                if isFirst {
                    didSelectPreferredSubtitle = true
                    state.selectedSubtitleId = sub.id
                }
            }
        }

        if autoPlay {
            vlcPlayer.play()
            vlcPlayer.rate = Float(state.rate)
            state.isPlaying = true
        }

        if startPositionMs > 0 {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let self, self.vlcPlayer.media != nil else { return }
                self.vlcPlayer.time = VLCTime(int: Int32(clamping: startPositionMs))
            }
        }

        startStatusTimer()
    }

    private func startStatusTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pos = Int(self.vlcPlayer.time.intValue)
                let len = Int(self.vlcPlayer.media?.length.intValue ?? 0)
                if pos >= 0 { self.state.positionMs = pos }
                if len > 0 { self.state.durationMs = len }
                let vlcState = self.vlcPlayer.state
                let playingNow = self.vlcPlayer.isPlaying
                self.state.isPlaying = playingNow
                self.state.isCompleted = (vlcState == .ended)
                self.state.isBuffering = (vlcState == .opening) || (vlcState == .buffering && !playingNow)
                self.refreshVlcTracks()
                if !self.didSelectPreferredSubtitle && !self.state.subtitleTracks.isEmpty {
                    self.selectPreferredEmbeddedSubtitleIfNeeded()
                }
            }
        }
    }

    private func refreshVlcTracks() {
        let aIds = Self.extractTrackIds(from: vlcPlayer.audioTrackIndexes as NSArray)
        let aNames = (vlcPlayer.audioTrackNames as NSArray).compactMap { $0 as? String }
        let curAudio = Int(vlcPlayer.currentAudioTrackIndex)
        var audios: [PlaybackTrack] = []
        for (i, id) in aIds.enumerated() where id >= 0 {
            let name = i < aNames.count ? aNames[i] : "音轨 \(id)"
            audios.append(PlaybackTrack(id: "\(id)", index: Int(id), title: name, language: nil, isExternal: false))
        }

        let sIds = Self.extractTrackIds(from: vlcPlayer.videoSubTitlesIndexes as NSArray)
        let sNames = (vlcPlayer.videoSubTitlesNames as NSArray).compactMap { $0 as? String }
        let curSub = Int(vlcPlayer.currentVideoSubTitleIndex)
        var subs: [PlaybackTrack] = []
        for (i, id) in sIds.enumerated() where id >= 0 {
            let name = i < sNames.count ? sNames[i] : "字幕 \(id)"
            subs.append(PlaybackTrack(id: "\(id)", index: Int(id), title: name, language: nil, isExternal: false))
        }

        state.audioTracks = audios
        state.subtitleTracks = subs
        if curAudio >= 0 { state.selectedAudioId = "\(curAudio)" }
        if curSub >= 0 {
            state.selectedSubtitleId = "\(curSub)"
        }
    }

    private func selectPreferredEmbeddedSubtitleIfNeeded() {
        guard !didSelectPreferredSubtitle else { return }
        let preferredKeywords = ["zh", "chi", "zho", "chs", "cht", "chinese", "简体", "繁体", "中文", "sc", "tc"]
        if let hit = state.subtitleTracks.first(where: { track in
            let low = track.title.lowercased()
            return preferredKeywords.contains { low.contains($0) }
        }), let id = Int32(hit.id) {
            vlcPlayer.currentVideoSubTitleIndex = id
            state.selectedSubtitleId = hit.id
            didSelectPreferredSubtitle = true
        }
    }

    private static func extractTrackIds(from values: NSArray) -> [Int32] {
        values.compactMap { value in
            if let num = value as? NSNumber { return num.int32Value }
            if let v = value as? Int32 { return v }
            if let v = value as? Int { return Int32(v) }
            return nil
        }
    }
    #endif

    private static func makeURL(from uri: String) -> URL? {
        if uri.hasPrefix("http://") || uri.hasPrefix("https://") || uri.hasPrefix("file://") {
            if let direct = URL(string: uri) { return direct }
            if let encoded = uri.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                return URL(string: encoded)
            }
            return nil
        }
        return URL(fileURLWithPath: uri)
    }
}

#if canImport(MobileVLCKit) || canImport(VLCKit)
extension VLCKitPlaybackEngine: VLCMediaPlayerDelegate {
    nonisolated public func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let playingNow = self.vlcPlayer.isPlaying
            switch self.vlcPlayer.state {
            case .playing:
                self.state.isBuffering = false
                self.state.isPlaying = true
                self.state.errorMessage = nil
                self.refreshVlcTracks()
            case .opening, .buffering:
                self.state.isBuffering = !playingNow
            case .paused, .stopped:
                self.state.isPlaying = false
                self.state.isBuffering = false
            case .ended:
                self.state.isPlaying = false
                self.state.isBuffering = false
                self.state.isCompleted = true
            case .error:
                self.state.isPlaying = false
                self.state.isBuffering = false
                self.state.errorMessage = "VLC 无法解码或读取当前媒体，请检查网络源连接"
            case .esAdded:
                self.refreshVlcTracks()
                if !self.didSelectPreferredSubtitle {
                    self.selectPreferredEmbeddedSubtitleIfNeeded()
                }
            default:
                break
            }
        }
    }
}
#endif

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
        let view = UIView()
        view.backgroundColor = .black
        engine.attachDrawable(view)
        return view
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
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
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
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        engine.attachDrawable(view)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        engine.attachDrawable(nsView)
    }
}
#endif
