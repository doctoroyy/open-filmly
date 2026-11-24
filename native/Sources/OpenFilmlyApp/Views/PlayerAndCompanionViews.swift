import Combine
import OpenFilmlyCore
import SwiftUI

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - 原版纯黑影院播放器（VLCKit 默认全能解码 + AVPlayer 可选切换 + 防黑屏竞态）

public struct PlayerView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public let context: ActivePlaybackContext

    @State private var currentMedia: Media
    @State private var currentEpisode: Episode?
    @State private var pendingOffsetMs: Int?
    @State private var showEpisodes: [Episode] = []

    @State private var useVlcEngine = true
    @State private var vlcEngine = VLCKitPlaybackEngine()
    @State private var avEngine = AVPlayerPlaybackEngine()
    @State private var coordinator: PlaybackCoordinator?
    @State private var externalSubtitles: [PlaybackSubtitleSource] = []

    @State private var showControls = true
    @State private var controlsHideToken = UUID()
    @State private var isDraggingSlider = false
    @State private var dragPositionMs: Double = 0

    @State private var activeSideSheet: PlayerSideSheet?
    @State private var showCompanion = false
    @State private var isClosing = false
    @State private var isLoadingSource = true
    @State private var playbackError: String?

    @State private var feedbackLabel: String?
    @State private var feedbackToken = UUID()
    @State private var verticalDragStartVolume: Int = 100
    @State private var horizontalDragStartMs: Int = 0
    @State private var isHorizontalScrubbing = false

    @FocusState private var isFocused: Bool

    private let progressHeartbeat = Timer.publish(every: 4.5, on: .main, in: .common).autoconnect()

    private enum PlayerSideSheet: String, Identifiable {
        case speed
        case audio
        case subtitle
        case episodes

        var id: String { rawValue }
    }

    public init(context: ActivePlaybackContext) {
        self.context = context
        _currentMedia = State(initialValue: context.media)
        _currentEpisode = State(initialValue: context.episode)
        _pendingOffsetMs = State(initialValue: context.startOffsetMs)
    }

    private var activeState: PlaybackState {
        useVlcEngine ? vlcEngine.state : avEngine.state
    }

    private var activeEngine: PlaybackEngineProtocol {
        useVlcEngine ? vlcEngine : avEngine
    }

    private var displayTitle: String {
        if let ep = currentEpisode {
            let tag = String(format: "S%02dE%02d", ep.seasonNumber, ep.episodeNumber)
            let name = ep.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "\(currentMedia.title) · \(tag)" : "\(currentMedia.title) · \(tag) \(name)"
        }
        return currentMedia.title
    }

    private var sliderUpperBoundMs: Double {
        Double(max(activeState.durationMs, 1000))
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // 1. 视频画面渲染层
            GeometryReader { geo in
                ZStack {
                    if useVlcEngine {
                        NativeVLCVideoSurface(engine: vlcEngine)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        NativeAVPlayerSurface(player: avEngine.player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    gestureCaptureOverlay(size: geo.size)
                }
            }
            .ignoresSafeArea()

            // 2. 加载与错误浮层
            centerStatusOverlay

            // 3. 渐隐顶部/底部影院控制栏
            if showControls {
                controlsOverlay
                    .transition(.opacity.animation(.easeInOut(duration: 0.2)))
            }

            // 4. 侧边选项面板（选集 / 倍速 / 音轨 / 字幕）
            if let sheet = activeSideSheet {
                sidePanelOverlay(sheet)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .preferredColorScheme(.dark)
        .focusable()
        .focused($isFocused)
        .onKeyPress(.space) {
            togglePlayPause()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            seekRelative(deltaMs: -10_000)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            seekRelative(deltaMs: 10_000)
            return .handled
        }
        .onKeyPress(.upArrow) {
            adjustVolume(delta: 8)
            return .handled
        }
        .onKeyPress(.downArrow) {
            adjustVolume(delta: -8)
            return .handled
        }
        .onKeyPress(.escape) {
            if activeSideSheet != nil {
                activeSideSheet = nil
                return .handled
            }
            #if os(macOS)
            if let win = NSApp.keyWindow, win.styleMask.contains(.fullScreen) {
                win.toggleFullScreen(nil)
                return .handled
            }
            #endif
            Task { await closePlayer() }
            return .handled
        }
        .sheet(isPresented: $showCompanion) {
            CompanionSheetView(
                media: currentMedia,
                episode: currentEpisode,
                positionMs: activeState.positionMs,
                durationMs: max(1, activeState.durationMs)
            )
            .environment(appState)
            .environment(\.filmlyTokens, t)
        }
        .onReceive(progressHeartbeat) { _ in
            guard !isClosing else { return }
            let st = activeState
            guard st.durationMs > 0, st.positionMs > 0 else { return }
            Task {
                try? await coordinator?.persistProgress(
                    media: currentMedia,
                    episode: currentEpisode,
                    positionMs: st.positionMs,
                    durationMs: st.durationMs,
                    force: false
                )
            }
        }
        .onChange(of: activeState.errorMessage) { _, newError in
            if let newError, !newError.isEmpty {
                playbackError = newError
            }
        }
        .task {
            isFocused = true
            coordinator = appState.makePlaybackCoordinator()
            if currentMedia.type == .tv || currentEpisode != nil {
                showEpisodes = await appState.fetchEpisodes(showId: currentMedia.id)
                if currentEpisode == nil {
                    currentEpisode = showEpisodes.first
                }
            }
            await openCurrentMedia()
            scheduleHideControls()
        }
    }

    // MARK: - 手势层

    private func gestureCaptureOverlay(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            #if os(macOS)
            .onTapGesture(count: 2) {
                NSApp.keyWindow?.toggleFullScreen(nil)
            }
            .onTapGesture(count: 1) {
                toggleControls()
            }
            #else
            .gesture(
                SpatialTapGesture(count: 2).onEnded { value in
                    let ratio = value.location.x / max(1, size.width)
                    if ratio < 0.33 {
                        seekRelative(deltaMs: -10_000)
                    } else if ratio > 0.67 {
                        seekRelative(deltaMs: 10_000)
                    } else {
                        togglePlayPause()
                    }
                }
            )
            .simultaneousGesture(
                TapGesture(count: 1).onEnded {
                    toggleControls()
                }
            )
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if !isHorizontalScrubbing && abs(dx) > abs(dy) && abs(dx) > 26 {
                            isHorizontalScrubbing = true
                            horizontalDragStartMs = activeState.positionMs
                        }
                        if isHorizontalScrubbing {
                            let deltaMs = Int((dx / max(1, size.width)) * 90_000)
                            let target = max(0, min(activeState.durationMs, horizontalDragStartMs + deltaMs))
                            isDraggingSlider = true
                            dragPositionMs = Double(target)
                            showFeedback(PlaybackProgress.formatClock(milliseconds: target))
                        } else if abs(dy) > abs(dx) && abs(dy) > 24 {
                            if value.startLocation.x > size.width * 0.5 {
                                let step = Int(-dy / max(120, size.height * 0.45) * 100)
                                let nextVol = min(100, max(0, verticalDragStartVolume + step))
                                Task { await activeEngine.setVolume(nextVol) }
                                showFeedback("音量 \(nextVol)%")
                            } else {
                                adjustScreenBrightness(delta: -dy / max(180, size.height))
                            }
                        }
                    }
                    .onEnded { _ in
                        if isHorizontalScrubbing {
                            let target = Int(dragPositionMs)
                            isHorizontalScrubbing = false
                            isDraggingSlider = false
                            Task {
                                await activeEngine.seek(toMs: target)
                                await persistNow(force: true)
                            }
                        }
                        verticalDragStartVolume = activeState.volume
                    }
            )
            #endif
    }

    // MARK: - 中心缓冲/错误/手势提示

    @ViewBuilder
    private var centerStatusOverlay: some View {
        if let err = playbackError ?? activeState.errorMessage {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(t.accent)
                Text("播放遇到问题")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                Text(err)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                HStack(spacing: 12) {
                    FilmlyButton("切换为 \(useVlcEngine ? "AVPlayer" : "VLC") 重试", variant: .accent) {
                        useVlcEngine.toggle()
                        playbackError = nil
                        Task { await openCurrentMedia() }
                    }
                    FilmlyButton("关闭", variant: .secondary) {
                        Task { await closePlayer() }
                    }
                }
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.84)))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
        } else if isLoadingSource || activeState.isBuffering {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
                Text(isLoadingSource ? "正在建立媒体流..." : "正在缓冲...")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(Capsule().fill(Color.black.opacity(0.66)))
        } else if let feedbackLabel {
            Text(feedbackLabel)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.black.opacity(0.72)))
        }
    }

    // MARK: - 顶部 & 底部控制 HUD

    private var controlsOverlay: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                Button {
                    Task { await closePlayer() }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player_close_button")

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(useVlcEngine ? "VLCKit 硬件解码" : "AVPlayer 系统原生")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                }

                Spacer()

                Button {
                    let currentPos = activeState.positionMs
                    pendingOffsetMs = currentPos > 0 ? currentPos : pendingOffsetMs
                    useVlcEngine.toggle()
                    Task { await openCurrentMedia() }
                } label: {
                    Text(useVlcEngine ? "VLC 内核" : "AV 内核")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player_engine_switch")

                Button {
                    showCompanion = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12))
                        Text("AI 伴看")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(t.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("player_companion_button")

                #if os(macOS)
                Button {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                #endif
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 26)
            .background(
                LinearGradient(
                    colors: [Color.black.opacity(0.78), Color.black.opacity(0)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Spacer()

            // Bottom bar
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    Text(PlaybackProgress.formatClock(milliseconds: isDraggingSlider ? Int(dragPositionMs) : activeState.positionMs))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))

                    Slider(
                        value: Binding(
                            get: {
                                isDraggingSlider
                                    ? min(dragPositionMs, sliderUpperBoundMs)
                                    : Double(min(activeState.positionMs, Int(sliderUpperBoundMs)))
                            },
                            set: { newValue in
                                isDraggingSlider = true
                                dragPositionMs = newValue
                                scheduleHideControls()
                            }
                        ),
                        in: 0...sliderUpperBoundMs,
                        onEditingChanged: { editing in
                            if !editing {
                                let target = Int(dragPositionMs)
                                isDraggingSlider = false
                                Task {
                                    await activeEngine.seek(toMs: target)
                                    await persistNow(force: true)
                                }
                            }
                        }
                    )
                    .tint(t.accent)

                    Text(PlaybackProgress.formatClock(milliseconds: activeState.durationMs))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                }

                HStack(spacing: 16) {
                    Button {
                        seekRelative(deltaMs: -10_000)
                    } label: {
                        Image(systemName: "gobackward.10")
                            .font(.system(size: 19))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .buttonStyle(.plain)

                    Button {
                        togglePlayPause()
                    } label: {
                        Image(systemName: activeState.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(t.accent))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player_play_pause_button")

                    Button {
                        seekRelative(deltaMs: 10_000)
                    } label: {
                        Image(systemName: "goforward.10")
                            .font(.system(size: 19))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .buttonStyle(.plain)

                    #if os(macOS)
                    HStack(spacing: 6) {
                        Image(systemName: activeState.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.8))
                        Slider(
                            value: Binding(
                                get: { Double(activeState.volume) },
                                set: { v in
                                    Task { await activeEngine.setVolume(Int(v)) }
                                    scheduleHideControls()
                                }
                            ),
                            in: 0...100
                        )
                        .frame(width: 84)
                        .tint(.white.opacity(0.85))
                    }
                    .padding(.leading, 8)
                    #endif

                    Spacer()

                    if !showEpisodes.isEmpty {
                        hudPillButton("选集(\(showEpisodes.count))") {
                            toggleSideSheet(.episodes)
                        }
                    }

                    hudPillButton(String(format: "%.2gx", activeState.rate)) {
                        toggleSideSheet(.speed)
                    }

                    hudPillButton("音轨") {
                        toggleSideSheet(.audio)
                    }

                    hudPillButton("字幕") {
                        toggleSideSheet(.subtitle)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 22)
            .background(
                LinearGradient(
                    colors: [Color.black.opacity(0), Color.black.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    private func hudPillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleHideControls()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 右侧面板（倍速 / 音轨 / 字幕 / 选集）

    private func sidePanelOverlay(_ sheet: PlayerSideSheet) -> some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.25)
                .contentShape(Rectangle())
                .onTapGesture { activeSideSheet = nil }

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(sideSheetTitle(sheet))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button {
                        activeSideSheet = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }

                Divider().overlay(Color.white.opacity(0.12))

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        switch sheet {
                        case .speed:
                            let presets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0]
                            ForEach(presets, id: \.self) { rate in
                                let active = abs(activeState.rate - rate) < 0.01
                                sideRowButton(
                                    title: String(format: "%.2gx", rate),
                                    active: active
                                ) {
                                    Task { await activeEngine.setRate(rate) }
                                }
                            }

                        case .audio:
                            if activeState.audioTracks.isEmpty {
                                Text("暂未检测到多音轨，播放稳定后自动刷新。")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.white.opacity(0.6))
                            } else {
                                ForEach(activeState.audioTracks) { track in
                                    sideRowButton(
                                        title: track.language.map { "\(track.title) (\($0))" } ?? track.title,
                                        active: activeState.selectedAudioId == track.id
                                    ) {
                                        Task { await activeEngine.selectAudioTrack(id: track.id) }
                                    }
                                }
                            }

                        case .subtitle:
                            sideRowButton(
                                title: "关闭字幕",
                                active: activeState.selectedSubtitleId == nil
                            ) {
                                Task { await activeEngine.selectSubtitle(id: nil) }
                            }

                            if !activeState.subtitleTracks.isEmpty {
                                Text("内封轨道")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .padding(.top, 4)
                                ForEach(activeState.subtitleTracks) { track in
                                    sideRowButton(
                                        title: track.title,
                                        active: activeState.selectedSubtitleId == track.id
                                    ) {
                                        Task { await activeEngine.selectSubtitle(id: track.id) }
                                    }
                                }
                            }

                            if !externalSubtitles.isEmpty {
                                Text("同目录外挂字幕（UTF-8）")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .padding(.top, 6)
                                ForEach(externalSubtitles) { sub in
                                    sideRowButton(
                                        title: sub.title,
                                        active: activeState.selectedSubtitleId == sub.id
                                    ) {
                                        Task { await activeEngine.selectSubtitle(id: sub.id) }
                                    }
                                }
                            }

                        case .episodes:
                            ForEach(showEpisodes) { ep in
                                let active = ep.id == currentEpisode?.id
                                sideRowButton(
                                    title: String(format: "S%02dE%02d  %@", ep.seasonNumber, ep.episodeNumber, ep.title),
                                    active: active
                                ) {
                                    guard !active else { return }
                                    Task {
                                        await persistNow(force: true)
                                        pendingOffsetMs = nil
                                        currentEpisode = ep
                                        activeSideSheet = nil
                                        await openCurrentMedia()
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: 280)
            .frame(maxHeight: .infinity)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.95))
            .overlay(
                Rectangle()
                    .frame(width: 0.6)
                    .foregroundStyle(Color.white.opacity(0.14)),
                alignment: .leading
            )
        }
    }

    private func sideSheetTitle(_ sheet: PlayerSideSheet) -> String {
        switch sheet {
        case .speed: return "倍速调节"
        case .audio: return "音轨选择"
        case .subtitle: return "字幕轨道"
        case .episodes: return "剧集选集"
        }
    }

    private func sideRowButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? t.accent : .white.opacity(0.9))
                    .lineLimit(2)
                Spacer()
                if active {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(t.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(active ? t.accent.opacity(0.18) : Color.white.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 播放控制动作

    private func openCurrentMedia() async {
        isLoadingSource = true
        playbackError = nil
        defer { isLoadingSource = false }

        do {
            if coordinator == nil {
                coordinator = appState.makePlaybackCoordinator()
            }
            if let coordinator {
                let opened = try await coordinator.prepareAndOpen(
                    media: currentMedia,
                    episode: currentEpisode,
                    startOffsetOverrideMs: pendingOffsetMs,
                    using: activeEngine
                )
                externalSubtitles = opened.source.subtitles
                pendingOffsetMs = nil
            } else {
                let resolver = PlaybackSourceResolver(smbService: appState.smbService, proxyServer: appState.proxyServer)
                let src = try await resolver.resolve(media: currentMedia, episode: currentEpisode)
                externalSubtitles = src.subtitles
                try await activeEngine.open(source: src, startPositionMs: pendingOffsetMs ?? 0)
                await activeEngine.play()
                pendingOffsetMs = nil
            }
        } catch {
            playbackError = error.localizedDescription
        }
    }

    private func togglePlayPause() {
        scheduleHideControls()
        Task {
            if activeState.isPlaying {
                await activeEngine.pause()
                await persistNow(force: true)
                showFeedback("已暂停")
            } else {
                await activeEngine.play()
                showFeedback("播放")
            }
        }
    }

    private func seekRelative(deltaMs: Int) {
        scheduleHideControls()
        let dur = activeState.durationMs
        let target = dur > 0
            ? max(0, min(dur, activeState.positionMs + deltaMs))
            : max(0, activeState.positionMs + deltaMs)
        Task {
            await activeEngine.seek(toMs: target)
            await persistNow(force: true)
        }
        showFeedback(deltaMs > 0 ? "+\(deltaMs / 1000)s" : "\(deltaMs / 1000)s")
    }

    private func adjustVolume(delta: Int) {
        scheduleHideControls()
        let next = min(100, max(0, activeState.volume + delta))
        Task { await activeEngine.setVolume(next) }
        showFeedback("音量 \(next)%")
    }

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showControls.toggle()
        }
        if showControls {
            scheduleHideControls()
        }
    }

    private func toggleSideSheet(_ sheet: PlayerSideSheet) {
        withAnimation(.easeInOut(duration: 0.2)) {
            activeSideSheet = (activeSideSheet == sheet) ? nil : sheet
        }
    }

    private func scheduleHideControls() {
        let token = UUID()
        controlsHideToken = token
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard controlsHideToken == token, activeSideSheet == nil, !isDraggingSlider else { return }
            if activeState.isPlaying {
                withAnimation(.easeInOut(duration: 0.25)) {
                    showControls = false
                }
            }
        }
    }

    private func showFeedback(_ text: String) {
        let token = UUID()
        feedbackToken = token
        feedbackLabel = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            if feedbackToken == token {
                feedbackLabel = nil
            }
        }
    }

    private func persistNow(force: Bool) async {
        let st = activeState
        guard st.durationMs > 0 else { return }
        try? await coordinator?.persistProgress(
            media: currentMedia,
            episode: currentEpisode,
            positionMs: st.positionMs,
            durationMs: st.durationMs,
            force: force
        )
    }

    private func closePlayer() async {
        guard !isClosing else { return }
        isClosing = true
        await persistNow(force: true)
        await vlcEngine.teardown()
        await avEngine.stop()
        appState.activePlayback = nil
        try? await appState.reloadAllData()
        dismiss()
    }

    #if os(iOS)
    private func adjustScreenBrightness(delta: CGFloat) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        let next = min(1.0, max(0.05, scene.screen.brightness + delta * 0.25))
        scene.screen.brightness = next
        showFeedback("亮度 \(Int(next * 100))%")
    }
    #endif
}

// MARK: - 防剧透 AI 伴看助手（支持未解锁拦截引导至 Pro 付费墙）

public struct CompanionSheetView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public let media: Media
    public let episode: Episode?
    public let positionMs: Int
    public let durationMs: Int

    @State private var question: String = ""
    @State private var spoilerFree: Bool = true
    @State private var response: CompanionResponse?
    @State private var isLoading = false

    public init(media: Media, episode: Episode?, positionMs: Int, durationMs: Int) {
        self.media = media
        self.episode = episode
        self.positionMs = positionMs
        self.durationMs = durationMs
    }

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                FilmlyCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("防剧透守卫已锁定至当前进度")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(t.textPrimary)
                            Text("仅基于前 \(PlaybackProgress.formatClock(milliseconds: positionMs)) 的剧情回答问题")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        Spacer()
                        FilmlySwitch(isOn: $spoilerFree)
                    }
                }

                HStack(spacing: 8) {
                    TextField("询问人物关系、伏笔或刚刚错过的台词…", text: $question)
                        .textFieldStyle(.plain)
                        .padding(11)
                        .background(RoundedRectangle(cornerRadius: 12).fill(t.surface1))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                        .foregroundStyle(t.textPrimary)
                        .accessibilityIdentifier("companion_question_field")

                    FilmlyButton(isLoading ? "生成中" : "提问", variant: .accent) {
                        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty else { return }
                        Task {
                            isLoading = true
                            defer { isLoading = false }
                            response = await appState.askCompanion(
                                media: media,
                                question: q,
                                positionMs: positionMs,
                                durationMs: durationMs,
                                spoilerFree: spoilerFree
                            )
                        }
                    }
                    .accessibilityIdentifier("companion_ask_button")
                }

                if !appState.entitlementStore.isEntitled {
                    FilmlyCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("需要 Open Filmly AI Pro 解锁防剧透伴看")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("一次买断永久解锁全能 AI 伴看、Agent 与语义搜索")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                            FilmlyButton("去解锁", variant: .accent) {
                                dismiss()
                                appState.pushDestination(.paywall)
                            }
                        }
                    }
                }

                if let response {
                    FilmlyCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                FilmlyBadge(response.spoilerSafe ? "防剧透安全模式" : "全片洞察模式", tone: .gold)
                                Spacer()
                            }
                            Text(response.answer)
                                .font(.system(size: 14))
                                .foregroundStyle(t.textPrimary)
                            ForEach(response.citations) { cit in
                                Text("\(PlaybackProgress.formatClock(milliseconds: cit.timestampMs ?? 0)) · \(cit.excerpt)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(t.textMuted)
                            }
                        }
                    }
                }

                Spacer()
            }
            .padding(18)
            .background(t.canvas.ignoresSafeArea())
            .navigationTitle("AI 伴看助手")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
