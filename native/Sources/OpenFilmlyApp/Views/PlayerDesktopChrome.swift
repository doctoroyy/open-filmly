import OpenFilmlyCore
import SwiftUI

// MARK: - 桌面控制层（Flutter `_baomihuaChrome`：标题与红绿灯同一行，右上角网速 + 置顶）

struct PlayerDesktopChrome: View {
    @Bindable var model: PlayerSessionModel

    #if os(macOS)
    @State private var isFullScreen = false
    @State private var backHovered = false
    @State private var playHovered = false
    @State private var pinHovered = false
    #else
    @State private var isFullScreen = false
    @State private var backHovered = false
    @State private var playHovered = false
    @State private var pinHovered = false
    #endif

    private static let titlebarHeight: CGFloat = 50
    private var leadingTrafficLightInset: CGFloat { isFullScreen ? 16 : 80 }

    var body: some View {
        ZStack {
            // 整个画面：单击切换控制层（抽屉打开时为关闭抽屉），双击切换全屏。
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.toggleFullScreen() }
                .onTapGesture { model.surfaceTapped() }
                .accessibilityIdentifier("player_desktop_gesture")

            if model.showsBufferingOverlay {
                PlayerBufferingOverlay(model: model)
            }

            // 仅在控制层可见时显示的上下渐变。
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.55), location: 0),
                    .init(color: .clear, location: 0.22),
                    .init(color: .clear, location: 0.68),
                    .init(color: .black.opacity(0.72), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .opacity(model.controlsVisible ? 1 : 0)
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                titlebar
                Spacer(minLength: 0)
                bottomBar
                    .opacity(model.controlsVisible ? 1 : 0)
                    .allowsHitTesting(model.controlsVisible)
            }

            if let toast = model.toast {
                PlayerToastOverlay(text: toast)
            }

            PlayerCornerActions(model: model)

            if model.error != nil {
                PlayerErrorOverlay(model: model)
            }

            // 右侧抽屉：选集 / 音轨 / 字幕（点击抽屉外的画面即关闭）。
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ZStack(alignment: .trailing) {
                    if model.sidePanel == .episodes, !model.episodes.isEmpty {
                        PlayerDesktopEpisodePanel(model: model)
                            .transition(.move(edge: .trailing))
                    }
                    if model.sidePanel == .audio {
                        PlayerDesktopAudioPanel(model: model)
                            .transition(.move(edge: .trailing))
                    }
                    if model.sidePanel == .subtitle {
                        PlayerDesktopSubtitlePanel(model: model)
                            .transition(.move(edge: .trailing))
                    }
                }
            }
            .animation(.playerEaseOutCubic(0.14), value: model.sidePanel)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.18), value: model.controlsVisible)
        .animation(.easeOut(duration: 0.15), value: model.toast)
        #if os(macOS)
        .onAppear {
            isFullScreen = PlayerWindowActions.isFullScreen
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard let win = note.object as? NSWindow, win === PlayerWindowRegistry.shared.window else { return }
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard let win = note.object as? NSWindow, win === PlayerWindowRegistry.shared.window else { return }
            isFullScreen = false
        }
        #endif
    }

    // MARK: 标题栏

    private var titlebar: some View {
        ZStack {
            // 即使控制层隐藏时，红绿灯右侧仍保留拖拽窗口热区。
            #if os(macOS)
            HStack(spacing: 0) {
                Color.clear.frame(width: leadingTrafficLightInset).allowsHitTesting(false)
                PlayerWindowDragArea { model.surfaceTapped() }
            }
            #endif

            HStack(spacing: 10) {
                if !isFullScreen {
                    Color.clear.frame(width: 72)
                        .allowsHitTesting(false)
                }

                Button {
                    Task { await model.handleBack() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .bold))
                        Text("返回")
                            .filmlyText(size: 12.5, weight: .semibold)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(Color.white.opacity(backHovered ? 0.18 : 0.08)))
                    )
                    .overlay(Capsule().strokeBorder(Color.white.opacity(backHovered ? 0.30 : 0.18), lineWidth: 0.7))
                    .contentShape(Capsule())
                }
                .buttonStyle(PlayerPressStyle())
                .onHover { backHovered = $0 }
                .help("退出播放 (Esc)")
                .accessibilityIdentifier("player_close_button")
                .accessibilityLabel("返回")

                Text(model.title)
                    .filmlyText(size: 13.5, weight: .semibold, kerning: 0.1)
                    .foregroundStyle(PlayerPalette.chromeFg)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)

                if model.isNetworkSource, !model.transferRateLabel.isEmpty {
                    Text(model.transferRateLabel)
                        .filmlyText(size: 11.5, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(PlayerPalette.chromeFg)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                        .allowsHitTesting(false)
                }

                Button {
                    model.toggleAlwaysOnTop()
                } label: {
                    Image(systemName: model.alwaysOnTop ? "pin.fill" : "pin")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(model.alwaysOnTop ? PlayerPalette.accent : PlayerPalette.chromeFg)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    Circle().fill(
                                        model.alwaysOnTop
                                            ? PlayerPalette.accent.opacity(0.22)
                                            : Color.white.opacity(pinHovered ? 0.16 : 0.08)
                                    )
                                )
                        )
                        .overlay(
                            Circle().strokeBorder(
                                model.alwaysOnTop ? PlayerPalette.accent.opacity(0.55) : Color.white.opacity(0.16),
                                lineWidth: 0.7
                            )
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(PlayerPressStyle())
                .onHover { pinHovered = $0 }
                .help(model.alwaysOnTop ? "取消置顶" : "窗口置顶")
                .accessibilityLabel(model.alwaysOnTop ? "取消置顶" : "窗口置顶")
            }
            .padding(.horizontal, 14)
            .opacity(model.controlsVisible ? 1 : 0)
            .allowsHitTesting(model.controlsVisible)
        }
        .frame(height: Self.titlebarHeight)
    }

    // MARK: 底栏

    private var bottomBar: some View {
        let total = Double(model.durationMs)
        let current = total <= 0 ? 0 : min(Double(model.positionMs), total)
        let buffered = total <= 0 ? 0 : min(Double(model.bufferMs), total)
        return VStack(spacing: 4) {
            // 进度行：时间 — 滑块 — 时间
            HStack(spacing: 0) {
                Text(PlayerFormatting.formatDuration(milliseconds: model.positionMs))
                    .filmlyText(size: 12, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(PlayerPalette.chromeFg)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 64, alignment: .leading)
                PlayerSlider(
                    value: current,
                    secondaryValue: buffered,
                    range: 0...(total <= 0 ? 1 : total),
                    trackHeight: 3.5,
                    thumbRadius: 5.5,
                    overlayRadius: 12,
                    activeColor: PlayerPalette.accent,
                    secondaryColor: PlayerPalette.bufferTrack,
                    inactiveColor: PlayerPalette.trackBg,
                    accessibilityName: "播放进度",
                    accessibilityText: "\(PlayerFormatting.formatDuration(milliseconds: model.positionMs)) / \(PlayerFormatting.formatDuration(milliseconds: model.durationMs))",
                    onEditingBegan: { model.sliderDragBegan() },
                    onChanged: { model.sliderDragChanged($0) },
                    onEditingEnded: { model.sliderDragEnded($0) }
                )
                .accessibilityIdentifier("player_progress_slider")
                Text(PlayerFormatting.formatDuration(milliseconds: model.durationMs))
                    .filmlyText(size: 12, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(PlayerPalette.chromeDim)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 64, alignment: .trailing)
            }

            // 控制行：音量 | 1.0x |     ▶     | 全屏 音轨 伴看 字幕 选集
            HStack(spacing: 2) {
                PlayerIconButton(
                    systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    size: 20,
                    color: PlayerPalette.chromeDim,
                    help: model.muted ? "取消静音" : "静音"
                ) {
                    model.toggleMute()
                }
                PlayerSlider(
                    value: model.volume,
                    range: 0...100,
                    trackHeight: 2.5,
                    thumbRadius: 4.5,
                    overlayRadius: 8,
                    activeColor: PlayerPalette.accent,
                    inactiveColor: PlayerPalette.white24,
                    accessibilityName: "音量",
                    onChanged: { model.setVolume($0) }
                )
                .frame(width: 88)
                PlayerTextButton(
                    title: PlayerFormatting.formatRate(model.rate),
                    color: abs(model.rate - 1.0) > 0.01 ? PlayerPalette.accent : PlayerPalette.chromeFg,
                    identifier: "player_speed_button"
                ) {
                    model.presentSpeedPopover()
                }
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: PlayerRateButtonFrameKey.self,
                            value: geo.frame(in: .named("playerRoot"))
                        )
                    }
                )

                Spacer(minLength: 0)

                // 中间：上一集 / 播放 / 下一集（剧集才显示上下集）
                if !model.episodes.isEmpty {
                    PlayerIconButton(
                        systemName: "backward.end.fill",
                        size: 26,
                        color: model.hasPrevEpisode ? .white : PlayerPalette.white24,
                        help: "上一集 (P)",
                        identifier: "player_prev_episode",
                        isEnabled: model.hasPrevEpisode
                    ) {
                        Task { await model.playAdjacentEpisode(-1) }
                    }
                }
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(Circle().fill(Color.white.opacity(playHovered ? 0.22 : 0.13)))
                        )
                        .overlay(Circle().strokeBorder(Color.white.opacity(playHovered ? 0.34 : 0.22), lineWidth: 0.8))
                        .contentShape(Circle())
                }
                .buttonStyle(PlayerPressStyle())
                .onHover { playHovered = $0 }
                .help(model.playing ? "暂停 (Space)" : "播放 (Space)")
                .accessibilityLabel(model.playing ? "暂停" : "播放")
                .accessibilityIdentifier("player_play_pause_button")
                .padding(.horizontal, 6)
                if !model.episodes.isEmpty {
                    PlayerIconButton(
                        systemName: "forward.end.fill",
                        size: 26,
                        color: model.hasNextEpisode ? .white : PlayerPalette.white24,
                        help: "下一集 (N)",
                        identifier: "player_next_episode",
                        isEnabled: model.hasNextEpisode
                    ) {
                        Task { await model.playAdjacentEpisode(1) }
                    }
                }

                Spacer(minLength: 0)

                PlayerIconButton(
                    systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    size: 21,
                    color: isFullScreen ? PlayerPalette.accent : PlayerPalette.chromeDim,
                    help: "全屏 (F)"
                ) {
                    model.toggleFullScreen()
                }
                PlayerIconButton(
                    systemName: "waveform",
                    size: 20,
                    color: model.sidePanel == .audio ? PlayerPalette.accent : PlayerPalette.chromeDim,
                    help: "音轨"
                ) {
                    model.openAudioPanel()
                }
                PlayerIconButton(
                    systemName: "sparkles",
                    size: 20,
                    color: PlayerPalette.chromeDim,
                    help: "AI 伴看",
                    identifier: "player_companion_button"
                ) {
                    model.openCompanion()
                }
                PlayerIconButton(
                    systemName: "captions.bubble",
                    size: 20,
                    color: model.sidePanel == .subtitle ? PlayerPalette.accent : PlayerPalette.chromeDim,
                    help: "字幕"
                ) {
                    model.openSubtitlePanel()
                }
                // 选集（剧集）
                if !model.episodes.isEmpty {
                    PlayerIconButton(
                        systemName: "line.3.horizontal",
                        size: 22,
                        color: model.sidePanel == .episodes ? PlayerPalette.accent : PlayerPalette.chromeDim,
                        help: "选集",
                        identifier: "player_episode_list"
                    ) {
                        model.toggleEpisodePanel()
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 0, leading: 18, bottom: 14, trailing: 18))
    }
}

// MARK: - 桌面右侧抽屉

/// 烟熏磨砂右侧抽屉外壳（选集 / 音轨 / 字幕共用）。
private struct PlayerDesktopDrawer<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(PlayerPalette.drawer.opacity(0.84))
                }
                .environment(\.colorScheme, .dark)
            )
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.10)).frame(width: 0.6)
            }
            .shadow(color: .black.opacity(0.45), radius: 16, x: -4, y: 0)
            // 抽屉自身吞掉点击，避免落到下面的画面手势层上。
            .contentShape(Rectangle())
            .onTapGesture {}
    }
}

private struct PlayerDesktopDrawerHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .filmlyText(size: 15, weight: .semibold)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(EdgeInsets(top: 16, leading: 16, bottom: 10, trailing: 12))
    }
}

private struct PlayerDesktopAudioPanel: View {
    let model: PlayerSessionModel

    var body: some View {
        PlayerDesktopDrawer(width: 300) {
            VStack(spacing: 0) {
                PlayerDesktopDrawerHeader(title: "音轨") { EmptyView() }
                ScrollView {
                    VStack(spacing: 0) {
                        if model.audioTracks.isEmpty {
                            PlayerDrawerHint(text: "未检测到可切换的音轨")
                        } else {
                            ForEach(model.audioTracks) { track in
                                PlayerDrawerTile(
                                    label: PlayerFormatting.trackLabel(track, fallbackPrefix: "音轨"),
                                    selected: track.id == model.selectedAudioId
                                ) {
                                    model.selectAudioTrack(track)
                                }
                            }
                        }
                    }
                    .padding(EdgeInsets(top: 4, leading: 8, bottom: 16, trailing: 8))
                }
            }
        }
    }
}

private struct PlayerDesktopSubtitlePanel: View {
    let model: PlayerSessionModel

    var body: some View {
        let embedded = model.embeddedSubtitleTracks
        let externals = model.uniqueExternalSubs
        PlayerDesktopDrawer(width: 320) {
            VStack(spacing: 0) {
                PlayerDesktopDrawerHeader(title: "字幕") {
                    PlayerTextButton(title: "+ 手动添加", color: PlayerPalette.white70, verticalPadding: 4) {
                        model.requestSubtitleImport()
                    }
                }
                ScrollView {
                    VStack(spacing: 0) {
                        PlayerDrawerTile(label: "关闭字幕", selected: model.subtitlesOff) {
                            model.disableSubtitles()
                        }
                        if embedded.isEmpty, externals.isEmpty {
                            PlayerDrawerHint(text: model.externalSubsLoaded ? "未检测到字幕（内嵌或同目录外挂）" : "正在扫描字幕…")
                        }
                        ForEach(embedded) { track in
                            PlayerDrawerTile(
                                label: PlayerFormatting.trackLabel(track, fallbackPrefix: "字幕"),
                                selected: model.isEmbeddedSubtitleSelected(track)
                            ) {
                                model.selectEmbeddedSubtitle(track)
                            }
                        }
                        ForEach(externals) { subtitle in
                            PlayerDrawerTile(
                                label: PlayerPalette.cleanSubtitleDisplayTitle(subtitle.title),
                                selected: model.selectedExternalSubtitleUri == subtitle.uri
                            ) {
                                model.selectExternalSubtitle(subtitle)
                            }
                        }
                    }
                    .padding(EdgeInsets(top: 4, leading: 8, bottom: 16, trailing: 8))
                }
            }
        }
    }
}

private struct PlayerDesktopEpisodePanel: View {
    @Bindable var model: PlayerSessionModel

    var body: some View {
        let layout = model.episodePanelLayout
        PlayerDesktopDrawer(width: 360) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("第\(layout.panelSeason)季（共\(layout.seasonEpisodes.count)集）")
                        .filmlyText(size: 15, weight: .semibold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if model.loadingSeasonMeta {
                        PlayerSpinner(size: 14, lineWidth: 2, color: PlayerPalette.white38, trackColor: .clear)
                    }
                }
                .padding(EdgeInsets(top: 16, leading: 16, bottom: 10, trailing: 16))

                // 季标签：这部剧的所有季，而不只是当前季。
                if layout.seasonNumbers.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(layout.seasonNumbers, id: \.self) { season in
                                PlayerChoiceChip(title: "第\(season)季", selected: layout.panelSeason == season) {
                                    model.selectPanelSeason(season, keepPlayingPage: true)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.bottom, 8)
                }

                // 按集号分页（1-10 / 11-20 / 21-24 …），而不是按列表下标。
                if layout.pageCount > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(0..<layout.pageCount, id: \.self) { page in
                                PlayerChoiceChip(title: layout.pageLabel(page), selected: layout.page == page) {
                                    model.episodePageIndex = page
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                    .padding(.bottom, 8)
                }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(layout.pageEpisodes) { episode in
                            PlayerDesktopEpisodeRow(model: model, episode: episode)
                        }
                    }
                    .padding(EdgeInsets(top: 0, leading: 12, bottom: 16, trailing: 12))
                }
            }
        }
    }
}

private struct PlayerDesktopEpisodeRow: View {
    let model: PlayerSessionModel
    let episode: Episode

    @State private var hovering = false

    var body: some View {
        let globalIndex = model.globalIndex(of: episode)
        let playing = globalIndex == model.episodeIndex
        let overview = model.displayEpisodeOverview(episode)
        Button {
            Task { await model.playEpisode(at: globalIndex, toast: "第\(episode.episodeNumber)集") }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                thumbnail(playing: playing)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(episode.episodeNumber). \(model.displayEpisodeTitle(episode))")
                        .filmlyText(size: 13, weight: .semibold)
                        .foregroundStyle(Color.white.opacity(playing ? 1 : 0.92))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !overview.isEmpty {
                        Text(overview)
                            .filmlyText(size: 11, lineHeight: 1.3)
                            .foregroundStyle(PlayerPalette.white38)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(playing ? 0.08 : (hovering ? 0.06 : 0.03)))
            )
            .playerBorder(radius: 10, color: playing ? PlayerPalette.white30 : PlayerPalette.white10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .onHover { hovering = $0 }
    }

    private func thumbnail(playing: Bool) -> some View {
        ZStack(alignment: .bottom) {
            numberPlaceholder
            if let still = model.meta(for: episode)?.stillUrl, !still.isEmpty, let url = URL(string: still) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 100, height: 56)
                .clipped()
            }
            if playing {
                Text("正在播放")
                    .filmlyText(size: 10, weight: .bold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.54))
            }
        }
        .frame(width: 100, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var numberPlaceholder: some View {
        ZStack {
            PlayerPalette.white10
            Text("\(episode.episodeNumber)")
                .filmlyText(size: 18, weight: .semibold)
                .foregroundStyle(PlayerPalette.white54)
        }
        .frame(width: 100, height: 56)
    }
}

// MARK: - 桌面倍速浮层

/// 贴着倍速按钮上方弹出的倍速面板：连续滑块 + 快捷档位。
struct PlayerSpeedPopover: View {
    let model: PlayerSessionModel
    let anchor: CGRect

    @State private var draftRate: Double = 1

    var body: some View {
        GeometryReader { geo in
            let left = min(max(12, anchor.minX), max(12, geo.size.width - 300))
            let bottom = anchor == .zero ? 96 : geo.size.height - anchor.minY + 8
            ZStack(alignment: .bottomLeading) {
                // 点击浮层外任意位置关闭。
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { model.dismissSpeedPopover() }

                panel
                    .padding(.leading, left)
                    .padding(.bottom, bottom)
            }
        }
        .ignoresSafeArea()
        .onAppear { draftRate = model.rate }
        .onChange(of: model.rate) { _, next in draftRate = next }
        .transition(.opacity)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("播放速度")
                    .filmlyText(size: 14, weight: .bold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Text(PlayerFormatting.formatRate(PlayerFormatting.clampRate(draftRate)))
                    .filmlyText(size: 14, weight: .bold)
                    .monospacedDigit()
                    .foregroundStyle(PlayerPalette.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: 0) {
                PlayerIconButton(systemName: "minus", size: 18, color: PlayerPalette.white70, help: "减速") {
                    model.setRate(draftRate - PlayerFormatting.rateStep)
                }
                PlayerSlider(
                    value: min(PlayerFormatting.maxRate, max(PlayerFormatting.minRate, draftRate)),
                    range: PlayerFormatting.minRate...PlayerFormatting.maxRate,
                    trackHeight: 3,
                    thumbRadius: 6,
                    overlayRadius: 12,
                    activeColor: PlayerPalette.accent,
                    inactiveColor: PlayerPalette.white24,
                    // 连续自由调节，松手后才真正应用。
                    onChanged: { draftRate = $0 },
                    onEditingEnded: { model.setRate($0) }
                )
                PlayerIconButton(systemName: "plus", size: 18, color: PlayerPalette.white70, help: "加速") {
                    model.setRate(draftRate + PlayerFormatting.rateStep)
                }
            }
            .padding(.top, 8)
            PlayerWrapLayout(spacing: 6, runSpacing: 6) {
                ForEach(PlayerFormatting.speedPresets, id: \.self) { preset in
                    PlayerChoiceChip(
                        title: PlayerFormatting.formatRate(preset),
                        selected: abs(draftRate - preset) < 0.01,
                        selectedColor: PlayerPalette.accent.opacity(0.35)
                    ) {
                        model.setRate(preset)
                    }
                }
            }
            .padding(.top, 4)
            HStack {
                Spacer(minLength: 0)
                PlayerTextButton(title: "重置 1x", color: PlayerPalette.white54, fontSize: 14, horizontalPadding: 12) {
                    model.setRate(1.0)
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 12, trailing: 16))
        .frame(width: 280)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PlayerPalette.popover))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
        .contentShape(Rectangle())
        .onTapGesture {}
    }
}
