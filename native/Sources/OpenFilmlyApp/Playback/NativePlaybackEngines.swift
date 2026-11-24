import AVFoundation
import Foundation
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
public final class AVPlayerPlaybackEngine: PlaybackEngineProtocol {
    public private(set) var state = PlaybackState()
    public let player = AVPlayer()

    private var timeObserverToken: Any?
    private var statusObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private var externalSubtitles: [PlaybackSubtitleSource] = []

    public init() {}

    public func open(source: PlaybackSource, startPositionMs: Int) async throws {
        await stop()
        externalSubtitles = source.subtitles
        state = PlaybackState(isPlaying: false, isBuffering: true, positionMs: startPositionMs, durationMs: 0)

        guard let url = URL(string: source.uri) ?? Optional(URL(fileURLWithPath: source.uri)) else {
            state.errorMessage = "无法解析视频地址：\(source.uri)"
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

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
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
                case .failed:
                    self.state.isBuffering = false
                    self.state.errorMessage = errText ?? "AVPlayer 无法解码当前格式，可切换 VLCKit 内核尝试。"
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

        if startPositionMs > 0 {
            await seek(toMs: startPositionMs)
        }
    }

    public func play() async {
        player.play()
        player.rate = Float(state.rate)
        state.isPlaying = true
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
        state.rate = rate
        if state.isPlaying {
            player.rate = Float(rate)
        }
    }

    public func selectSubtitle(id: String?) async {
        state.selectedSubtitleId = id
        // 若为内嵌轨道则切换 AVPlayerMediaSelectionOption
        guard let item = player.currentItem,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else {
            return
        }
        guard let id, let target = externalSubtitles.first(where: { $0.id == id }) else {
            item.select(nil, in: group)
            return
        }
        if let option = group.options.first(where: { opt in
            target.language.map { opt.displayName.localizedCaseInsensitiveContains($0) } ?? false
        }) {
            item.select(option, in: group)
        }
    }

    public func stop() async {
        player.pause()
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
        rateObservation?.invalidate()
        rateObservation = nil
        player.replaceCurrentItem(with: nil)
        state.isPlaying = false
    }
}

// MARK: - VLCKit 硬件全能播放内核（MKV / ASS / DTS / TrueHD / SMB）

@MainActor
public final class VLCKitPlaybackEngine: NSObject, PlaybackEngineProtocol {
    public private(set) var state = PlaybackState()

    #if canImport(MobileVLCKit) || canImport(VLCKit)
    public let vlcPlayer = VLCMediaPlayer()
    #else
    private let fallbackEngine = AVPlayerPlaybackEngine()
    #endif

    private var timer: Timer?
    private var pendingStartMs: Int = 0

    public override init() {
        super.init()
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.delegate = self
        #endif
    }

    public func open(source: PlaybackSource, startPositionMs: Int) async throws {
        await stop()
        pendingStartMs = startPositionMs
        state = PlaybackState(isPlaying: false, isBuffering: true, positionMs: startPositionMs, durationMs: 0)

        #if canImport(MobileVLCKit) || canImport(VLCKit)
        guard let url = URL(string: source.uri) ?? Optional(URL(fileURLWithPath: source.uri)) else {
            state.errorMessage = "无法解析视频地址"
            state.isBuffering = false
            return
        }
        let media = VLCMedia(url: url)
        var options: [String: Any] = [
            "avcodec-hw": "any",
            "network-caching": 1500,
        ]
        if let auth = source.httpHeaders["Authorization"] {
            options["http-user-agent"] = "OpenFilmly/2.0"
            options["http-forward-cookies"] = true
            options["http-referrer"] = auth
        }
        media.addOptions(options)
        vlcPlayer.media = media

        for sub in source.subtitles {
            if let subUrl = URL(string: sub.uri) {
                vlcPlayer.addPlaybackSlave(subUrl, type: .subtitle, enforce: sub.id == source.subtitles.first?.id)
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let pos = Int(self.vlcPlayer.time.intValue)
                let len = Int(self.vlcPlayer.media?.length.intValue ?? 0)
                if pos >= 0 { self.state.positionMs = pos }
                if len > 0 { self.state.durationMs = len }
                self.state.isPlaying = self.vlcPlayer.isPlaying
                if self.vlcPlayer.isPlaying {
                    self.state.isBuffering = false
                }
            }
        }
        #else
        try await fallbackEngine.open(source: source, startPositionMs: startPositionMs)
        #endif
    }

    public func play() async {
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.play()
        state.isPlaying = true
        if pendingStartMs > 0 {
            let target = pendingStartMs
            pendingStartMs = 0
            await seek(toMs: target)
        }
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
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.time = VLCTime(int: Int32(clamping: max(0, positionMs)))
        state.positionMs = max(0, positionMs)
        #else
        await fallbackEngine.seek(toMs: positionMs)
        state = fallbackEngine.state
        #endif
    }

    public func setRate(_ rate: Double) async {
        state.rate = rate
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.rate = Float(rate)
        #else
        await fallbackEngine.setRate(rate)
        #endif
    }

    public func selectSubtitle(id: String?) async {
        state.selectedSubtitleId = id
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        if id == nil {
            vlcPlayer.currentVideoSubTitleIndex = -1
        }
        #else
        await fallbackEngine.selectSubtitle(id: id)
        #endif
    }

    public func stop() async {
        timer?.invalidate()
        timer = nil
        #if canImport(MobileVLCKit) || canImport(VLCKit)
        vlcPlayer.stop()
        #else
        await fallbackEngine.stop()
        #endif
        state.isPlaying = false
    }
}

#if canImport(MobileVLCKit) || canImport(VLCKit)
extension VLCKitPlaybackEngine: VLCMediaPlayerDelegate {
    nonisolated public func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch self.vlcPlayer.state {
            case .playing:
                self.state.isBuffering = false
                self.state.isPlaying = true
            case .buffering:
                self.state.isBuffering = true
            case .paused, .stopped, .ended:
                self.state.isPlaying = false
                self.state.isBuffering = false
            case .error:
                self.state.isPlaying = false
                self.state.isBuffering = false
                self.state.errorMessage = "VLCKit 播放出错，请检查网络源或文件完整性"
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
        #if canImport(MobileVLCKit)
        engine.vlcPlayer.drawable = view
        #endif
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        #if canImport(MobileVLCKit)
        if (engine.vlcPlayer.drawable as AnyObject?) !== uiView {
            engine.vlcPlayer.drawable = uiView
        }
        #endif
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
        #if canImport(VLCKit)
        engine.vlcPlayer.drawable = view
        #endif
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        #if canImport(VLCKit)
        if (engine.vlcPlayer.drawable as AnyObject?) !== nsView {
            engine.vlcPlayer.drawable = nsView
        }
        #endif
    }
}
#endif
