import OpenFilmlyCore
import SwiftUI

// MARK: - 沉浸式原生双内核播放器视图（AVFoundation + VLCKit + 伴看 + 智能跳过）

public struct PlayerView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public let context: ActivePlaybackContext

    @State private var useVlcEngine = false
    @State private var avEngine = AVPlayerPlaybackEngine()
    @State private var vlcEngine = VLCKitPlaybackEngine()
    @State private var activeSource: PlaybackSource?
    @State private var contentSegments: [ContentSegment] = []
    @State private var showCompanion = false
    @State private var coordinator: PlaybackCoordinator?
    @State private var selectedRate: Double = 1.0

    public init(context: ActivePlaybackContext) {
        self.context = context
    }

    private var currentState: PlaybackState {
        useVlcEngine ? vlcEngine.state : avEngine.state
    }

    private var activeEngine: PlaybackEngineProtocol {
        useVlcEngine ? vlcEngine : avEngine
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if useVlcEngine {
                NativeVLCVideoSurface(engine: vlcEngine)
                    .ignoresSafeArea()
            } else {
                NativeAVPlayerSurface(player: avEngine.player)
                    .ignoresSafeArea()
            }

            VStack {
                topHud
                Spacer()
                if let skip = SmartSkipService.suggestion(for: currentState.positionMs, segments: contentSegments) {
                    skipPill(skip)
                }
                bottomHud
            }
            .padding(18)
        }
        .sheet(isPresented: $showCompanion) {
            CompanionSheetView(
                media: context.media,
                positionMs: currentState.positionMs,
                durationMs: max(currentState.durationMs, 7_200_000)
            )
            .environment(\.filmlyTokens, t)
            .environment(appState)
        }
        .task {
            await preparePlayback()
        }
        .onDisappear {
            Task {
                await persistAndStop()
            }
        }
    }

    private var topHud: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await persistAndStop()
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.black.opacity(0.6)))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(context.media.title)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let ep = context.episode {
                    Text(ep.displayLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.75))
                }
            }

            Spacer()

            Button {
                useVlcEngine.toggle()
                Task { await preparePlayback(forceVlc: useVlcEngine) }
            } label: {
                Text(useVlcEngine ? "VLCKit 内核" : "AV 硬解")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(argb: 0xFFF0A84B))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
            }
            .buttonStyle(.plain)

            Button {
                showCompanion = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("伴看")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(argb: 0xFF140E06))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color(argb: 0xFFE89B3C)))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player_companion_button")
        }
    }

    private func skipPill(_ skip: SkipSuggestion) -> some View {
        HStack {
            Spacer()
            Button {
                Task { await activeEngine.seek(toMs: skip.targetMs) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "forward.end.fill")
                    Text(skip.label)
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(argb: 0xFF140E06))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color(argb: 0xFFE89B3C)))
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 8)
    }

    private var bottomHud: some View {
        VStack(spacing: 12) {
            if let errorMsg = currentState.errorMessage {
                Text(errorMsg)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(argb: 0xFFE25D52))
            }

            HStack(spacing: 10) {
                Text(PlaybackProgress.formatClock(milliseconds: currentState.positionMs))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white)
                Slider(
                    value: Binding(
                        get: { Double(currentState.positionMs) },
                        set: { newVal in
                            Task { await activeEngine.seek(toMs: Int(newVal)) }
                        }
                    ),
                    in: 0...Double(max(1, currentState.durationMs))
                )
                .tint(Color(argb: 0xFFE89B3C))
                Text(PlaybackProgress.formatClock(milliseconds: currentState.durationMs))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white)
            }

            HStack(spacing: 22) {
                Button {
                    Task { await activeEngine.seek(toMs: max(0, currentState.positionMs - 15_000)) }
                } label: {
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    Task {
                        if currentState.isPlaying {
                            await activeEngine.pause()
                        } else {
                            await activeEngine.play()
                        }
                    }
                } label: {
                    Image(systemName: currentState.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(Color(argb: 0xFFE89B3C))
                }
                .buttonStyle(.plain)

                Button {
                    Task { await activeEngine.seek(toMs: currentState.positionMs + 15_000) }
                } label: {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Spacer()

                Menu {
                    Button("关闭字幕") {
                        Task { await activeEngine.selectSubtitle(id: nil) }
                    }
                    ForEach(activeSource?.subtitles ?? []) { sub in
                        Button(sub.title) {
                            Task { await activeEngine.selectSubtitle(id: sub.id) }
                        }
                    }
                } label: {
                    Text("字幕 \((activeSource?.subtitles.count ?? 0) > 0 ? "(\(activeSource?.subtitles.count ?? 0))" : "")")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                }

                Menu {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button("\(rate, specifier: "%.2g")x") {
                            selectedRate = rate
                            Task { await activeEngine.setRate(rate) }
                        }
                    }
                } label: {
                    Text("\(selectedRate, specifier: "%.2g")x")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.black.opacity(0.68)))
    }

    private func preparePlayback(forceVlc: Bool? = nil) async {
        guard let playbackCoord = appState.makePlaybackCoordinator() else { return }
        coordinator = playbackCoord
        contentSegments = (try? await appState.intelligenceStore?.contentSegments.fetchSegments(mediaId: context.media.id)) ?? []

        let resolver = PlaybackSourceResolver(proxyServer: appState.proxyServer)
        let resolved = (try? await resolver.resolve(media: context.media, episode: context.episode))
            ?? PlaybackSource(uri: context.media.path)
        activeSource = resolved
        if let forceVlc {
            useVlcEngine = forceVlc
        } else {
            useVlcEngine = resolved.prefersVlcEngine
        }

        let engine: PlaybackEngineProtocol = useVlcEngine ? vlcEngine : avEngine
        let startMs = context.startOffsetMs ?? 0
        try? await engine.open(source: resolved, startPositionMs: startMs)
        await engine.play()
    }

    private func persistAndStop() async {
        if let coordinator {
            try? await coordinator.persistProgress(
                media: context.media,
                episode: context.episode,
                positionMs: currentState.positionMs,
                durationMs: max(currentState.durationMs, 1),
                force: true
            )
        }
        await avEngine.stop()
        await vlcEngine.stop()
        try? await appState.reloadAllData()
    }
}

// MARK: - 播放器内防剧透伴看面板

public struct CompanionSheetView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public let media: Media
    public let positionMs: Int
    public let durationMs: Int

    @State private var spoilerFree = true
    @State private var question: String = ""
    @State private var response: CompanionResponse?
    @State private var isAsking = false

    public init(media: Media, positionMs: Int, durationMs: Int) {
        self.media = media
        self.positionMs = positionMs
        self.durationMs = durationMs
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    FilmlyCard {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("防剧透守卫模式")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("锁定截至当前进度 \(PlaybackProgress.formatClock(milliseconds: positionMs))，严禁泄露后续剧情")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                            FilmlySwitch(isOn: $spoilerFree)
                        }
                    }

                    FilmlyCard {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("输入你的疑问，例如：刚刚提到的弗雷曼步法是什么？", text: $question)
                                .textFieldStyle(.plain)
                                .foregroundStyle(t.textPrimary)
                            FilmlyButton(isAsking ? "分析中…" : "安全提问", systemImage: "sparkles", variant: .accent, fullWidth: true) {
                                Task {
                                    isAsking = true
                                    defer { isAsking = false }
                                    response = await appState.askCompanion(
                                        media: media,
                                        question: question,
                                        positionMs: positionMs,
                                        durationMs: durationMs,
                                        spoilerFree: spoilerFree
                                    )
                                }
                            }
                        }
                    }

                    if let response {
                        FilmlyCard {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    FilmlyBadge(response.spoilerSafe ? "零剧透保护" : "全片视角", tone: response.spoilerSafe ? .success : .accent)
                                    if response.filteredSegmentCount > 0 {
                                        FilmlyBadge("已拦截 \(response.filteredSegmentCount) 段未看内容", tone: .gold)
                                    }
                                }
                                Text(response.answer)
                                    .font(.system(size: 14))
                                    .lineSpacing(4)
                                    .foregroundStyle(t.textPrimary)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .background(t.canvas.ignoresSafeArea())
            .navigationTitle("伴看助手 · \(media.title)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(t.accent)
                }
            }
        }
    }
}
