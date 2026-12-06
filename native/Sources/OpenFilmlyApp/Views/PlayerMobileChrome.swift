import OpenFilmlyCore
import SwiftUI

// MARK: - 移动端控制层（Flutter `_mobileChrome`：统一手势层 + 顶底栏 + 锁屏 + 右侧磨砂抽屉）

struct PlayerMobileChrome: View {
    @Bindable var model: PlayerSessionModel
    var isPortraitInline: Bool = false

    var body: some View {
        GeometryReader { geo in
            let fullWidth = isPortraitInline
                ? geo.size.width
                : (geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing)
            let fullHeight = isPortraitInline
                ? geo.size.height
                : (geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
            let drawerWidth = min(352, max(272, fullWidth * 0.44))
            ZStack {
                // 顶底渐变暗角，保证白色图标与文字在亮画面上依然清晰。
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.62), location: 0),
                        .init(color: .clear, location: 0.28),
                        .init(color: .clear, location: 0.62),
                        .init(color: .black.opacity(0.78), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .opacity(model.controlsVisible && !model.screenLocked ? 1 : 0)
                .ignoresSafeArea(edges: isPortraitInline ? [] : .all)
                .allowsHitTesting(false)

                // 统一手势层：单击显隐、分区双击、水平 Seek、左侧亮度、右侧音量；锁屏后只保留单击。
                PlayerMobileGestureLayer(model: model, width: fullWidth, height: fullHeight)
                    .ignoresSafeArea(edges: isPortraitInline ? [] : .all)

                if model.showsBufferingOverlay {
                    PlayerBufferingOverlay(model: model)
                }

                // 左右双击快进 / 快退方向提示。
                if model.doubleTapHint != .none {
                    PlayerDoubleTapHintView(
                        isBackward: model.doubleTapHint == .backward,
                        seconds: model.doubleTapAccumSeconds
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: (model.doubleTapHint == .backward ? -0.31 : 0.31) * fullWidth)
                    .allowsHitTesting(false)
                }
                // 水平拖动居中磨砂 Seek HUD。
                if let target = model.dragSeekTargetMs, let origin = model.dragSeekOriginMs {
                    PlayerSeekHud(targetMs: target, originMs: origin, durationMs: model.durationMs)
                        .allowsHitTesting(false)
                }
                // 垂直拖动居中磨砂亮度 / 音量 HUD。
                if model.verticalHudVisible, model.verticalGestureMode != .none {
                    PlayerVerticalHud(
                        isBrightness: model.verticalGestureMode == .brightness,
                        brightness: model.screenBrightness,
                        volume: model.volume
                    )
                    .allowsHitTesting(false)
                }
                // 长按 2.0x 倍速播放顶部居中磨砂提示胶囊。
                if model.longPressSpeedActive {
                    VStack {
                        HStack(spacing: 6) {
                            PlayerIcon(systemName: "forward.fill", size: 14, color: PlayerPalette.hudBlue)
                            Text("\(PlayerFormatting.formatRate(model.rate)) 倍速播放中")
                                .filmlyText(size: 13, weight: .bold)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .playerGlass(radius: 20, tintOpacity: 0.78, borderOpacity: 0.16)
                        .padding(.top, isPortraitInline ? 18 : 56)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("player_long_press_speed_hud")
                }

                if isPortraitInline || !model.anySidePanelOpen {
                    // 横屏模式显示左侧防误触锁屏按钮（竖屏半屏时界面简洁不遮挡画面）
                    if !isPortraitInline {
                        HStack {
                            lockButton
                                .padding(.leading, 14)
                                .opacity(model.controlsVisible ? 1 : 0)
                                .allowsHitTesting(model.controlsVisible)
                            Spacer(minLength: 0)
                        }
                    }

                    if !model.screenLocked {
                        VStack(spacing: 0) {
                            topBar
                            Spacer(minLength: 0)
                            bottomBar
                        }
                        .opacity(model.controlsVisible ? 1 : 0)
                        .allowsHitTesting(model.controlsVisible)
                    }
                }

                if let toast = model.toast {
                    PlayerToastOverlay(text: toast)
                }

                if !model.screenLocked {
                    PlayerCornerActions(model: model, bottomInset: isPortraitInline ? 64 : 96)
                }

                if model.error != nil {
                    PlayerErrorOverlay(model: model)
                }

                // 横屏时抽屉打开的轻暗蒙层 + 右侧毛玻璃抽屉；竖屏模式下由下方信息面板内嵌展示，绝不遮挡 16:9 画面
                if !isPortraitInline && model.anySidePanelOpen {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { model.closeAllSidePanels() }
                        .accessibilityIdentifier("player_mobile_drawer_scrim")
                        .transition(.opacity)

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        ZStack(alignment: .trailing) {
                            if model.sidePanel == .episodes, !model.episodes.isEmpty {
                                PlayerMobileEpisodeDrawer(model: model, width: drawerWidth)
                                    .transition(.move(edge: .trailing))
                            }
                            if model.sidePanel == .speed {
                                PlayerMobileSpeedDrawer(model: model, width: min(drawerWidth, 286))
                                    .transition(.move(edge: .trailing))
                            }
                            if model.sidePanel == .audio {
                                PlayerMobileAudioDrawer(model: model, width: drawerWidth)
                                    .transition(.move(edge: .trailing))
                            }
                            if model.sidePanel == .subtitle {
                                PlayerMobileSubtitleDrawer(model: model, width: drawerWidth)
                                    .transition(.move(edge: .trailing))
                            }
                        }
                    }
                }
            }
            .animation(.easeInOut(duration: 0.22), value: model.controlsVisible)
            .animation(.easeInOut(duration: 0.22), value: model.screenLocked)
            .animation(.playerEaseOutCubic(0.18), value: model.sidePanel)
            .animation(.easeOut(duration: 0.15), value: model.toast)
        }
    }

    // MARK: 锁屏按钮

    private var lockButton: some View {
        Button {
            model.toggleScreenLock()
        } label: {
            PlayerIcon(systemName: model.screenLocked ? "lock.fill" : "lock.open.fill", size: 19)
                .frame(width: 42, height: 42)
                .background(
                    Circle().fill(model.screenLocked ? PlayerPalette.accent.opacity(0.84) : PlayerPalette.card.opacity(0.65))
                )
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 10, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityIdentifier("player_lock_button")
        .accessibilityLabel(model.screenLocked ? "解锁屏幕" : "锁定屏幕")
    }

    // MARK: 顶栏

    private var isPhoneDevice: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
        #else
        return false
        #endif
    }

    private var topBar: some View {
        let rateLabel = model.isNetworkSource ? model.transferRateLabel : ""
        let isPhoneLandscapeFullscreen = !isPortraitInline && isPhoneDevice
        return HStack(spacing: 8) {
            Button {
                if isPhoneLandscapeFullscreen {
                    model.toggleFullscreen(currentlyLandscape: true)
                } else {
                    Task { await model.handleBack() }
                }
            } label: {
                PlayerIcon(systemName: "chevron.left", size: 18)
                    .frame(width: 38, height: 38)
                    .background(
                        Circle()
                            .fill(.ultraThinMaterial)
                            .overlay(Circle().fill(PlayerPalette.card.opacity(0.55)))
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerPressStyle())
            .accessibilityLabel(isPhoneLandscapeFullscreen ? "退出全屏" : "返回")
            .accessibilityIdentifier("player_close_button")

            Text(model.title)
                .filmlyText(size: 16.5, weight: .semibold, kerning: -0.2)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !rateLabel.isEmpty {
                Text(rateLabel)
                    .filmlyText(size: 11.5, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.14)))
                    .playerBorder(radius: 12, color: Color.white.opacity(0.12))
                    .padding(.leading, 8)
            }
            if model.hasPrevEpisode {
                PlayerIconButton(systemName: "backward.end.fill", size: 24, help: "上一集", identifier: "player_prev_episode") {
                    Task { await model.playAdjacentEpisode(-1) }
                }
            }
            if model.hasNextEpisode {
                PlayerIconButton(systemName: "forward.end.fill", size: 24, help: "下一集", identifier: "player_next_episode") {
                    Task { await model.playAdjacentEpisode(1) }
                }
            }
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 4, trailing: 12))
        .contentShape(Rectangle())
        .onTapGesture { model.showControls() }
    }

    // MARK: 底栏

    private var bottomBar: some View {
        let total = Double(model.durationMs)
        let current = total <= 0 ? 0 : min(Double(model.positionMs), total)
        let buffered = total <= 0 ? 0 : min(Double(model.bufferMs), total)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(PlayerFormatting.formatDuration(milliseconds: model.positionMs))
                    .filmlyText(size: 12, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 58, alignment: .leading)
                PlayerSlider(
                    value: current,
                    secondaryValue: buffered,
                    range: 0...(total <= 0 ? 1 : total),
                    trackHeight: 4.0,
                    thumbRadius: 6.5,
                    overlayRadius: 15,
                    height: 52,
                    activeColor: PlayerPalette.accent,
                    secondaryColor: PlayerPalette.bufferTrack,
                    inactiveColor: PlayerPalette.trackBg,
                    accessibilityName: "播放进度",
                    accessibilityText: "\(PlayerFormatting.formatDuration(milliseconds: model.positionMs)) / \(PlayerFormatting.formatDuration(milliseconds: model.durationMs))",
                    previewLabel: { PlayerFormatting.formatDuration(milliseconds: Int($0.rounded())) },
                    onEditingBegan: { model.sliderDragBegan() },
                    onChanged: { model.sliderDragChanged($0) },
                    onEditingEnded: { model.sliderDragEnded($0) }
                )
                .accessibilityIdentifier("player_progress_slider")
                Text(PlayerFormatting.formatDuration(milliseconds: model.durationMs))
                    .filmlyText(size: 12, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(PlayerPalette.white70)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 58, alignment: .trailing)
            }
            HStack(spacing: 0) {
                Button {
                    model.togglePlay()
                } label: {
                    PlayerIcon(systemName: model.playing ? "pause.fill" : "play.fill", size: 22)
                        .frame(width: 42, height: 42)
                        .background(
                            Circle()
                                .fill(.ultraThinMaterial)
                                .overlay(Circle().fill(Color.white.opacity(0.16)))
                        )
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.26), lineWidth: 0.8))
                        .frame(width: 46, height: 46)
                        .contentShape(Circle())
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityLabel(model.playing ? "暂停" : "播放")
                .accessibilityIdentifier("player_play_pause_button")
                .padding(.trailing, 4)
                PlayerIconButton(
                    systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    size: 21,
                    color: PlayerPalette.white70,
                    help: model.muted || model.volume == 0 ? "取消静音" : "静音"
                ) {
                    model.toggleMute()
                }
                PlayerIconButton(
                    systemName: "sparkles",
                    size: 20,
                    color: PlayerPalette.white70,
                    help: "影音伴看",
                    identifier: "player_companion_button"
                ) {
                    model.openCompanion()
                }
                Spacer(minLength: 8)
                if !isPortraitInline {
                    // 横屏时展示完整胶囊操控栏，放不下可横向滚动。
                    ViewThatFits(in: .horizontal) {
                        pillRow
                        ScrollView(.horizontal, showsIndicators: false) { pillRow }
                            .defaultScrollAnchor(.trailing)
                    }
                }
                if isPhoneDevice {
                    PlayerIconButton(
                        systemName: isPortraitInline
                            ? "arrow.up.left.and.arrow.down.right"
                            : "arrow.down.right.and.arrow.up.left",
                        size: 20,
                        color: .white,
                        help: isPortraitInline ? "全屏播放" : "退出全屏",
                        identifier: "player_fullscreen_button"
                    ) {
                        model.toggleFullscreen(currentlyLandscape: !isPortraitInline)
                    }
                    .padding(.leading, 4)
                }
            }
        }
        .padding(EdgeInsets(top: 0, leading: isPortraitInline ? 12 : 16, bottom: isPortraitInline ? 6 : 8, trailing: isPortraitInline ? 12 : 16))
        .contentShape(Rectangle())
        .onTapGesture { model.showControls() }
    }

    private var pillRow: some View {
        HStack(spacing: 6) {
            if !model.episodes.isEmpty {
                PlayerMobilePill(
                    label: "选集",
                    systemImage: "list.triangle",
                    active: model.sidePanel == .episodes,
                    identifier: "player_mobile_episodes_button"
                ) {
                    model.openEpisodePanel()
                }
            }
            PlayerMobilePill(
                label: PlayerFormatting.formatRate(model.rate),
                active: model.sidePanel == .speed || abs(model.rate - 1.0) > 0.01,
                identifier: "player_mobile_speed_button"
            ) {
                model.openMobileSpeedPanel()
            }
            PlayerMobilePill(
                label: "音轨",
                systemImage: "waveform",
                active: model.sidePanel == .audio,
                identifier: "player_mobile_audio_button"
            ) {
                model.openAudioPanel()
            }
            PlayerMobilePill(
                label: "字幕",
                systemImage: "captions.bubble.fill",
                active: model.sidePanel == .subtitle,
                identifier: "player_mobile_subtitle_button"
            ) {
                model.openSubtitlePanel()
            }
        }
    }
}

// MARK: - 手势层

private struct PlayerMobileGestureLayer: View {
    let model: PlayerSessionModel
    let width: CGFloat
    let height: CGFloat

    private enum DragAxis {
        case horizontal, vertical
    }

    @State private var axis: DragAxis?
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        let blocked = model.gesturesBlocked
        Color.clear
            .contentShape(Rectangle())
            .highPriorityGesture(blocked ? nil : doubleTap)
            .onTapGesture { model.surfaceTapped() }
            .simultaneousGesture(blocked ? nil : longPressBoost)
            .simultaneousGesture(blocked ? nil : drag)
            .simultaneousGesture(blocked ? nil : pinch)
            .accessibilityIdentifier("player_mobile_gesture_layer")
    }

    private var doubleTap: some Gesture {
        SpatialTapGesture(count: 2).onEnded { tap in
            model.handleMobileDoubleTap(x: tap.location.x, width: width)
        }
    }

    /// 长按 0.35s 触发 2.0x 倍速播放，松手后立即恢复原倍速。
    private var longPressBoost: some Gesture {
        LongPressGesture(minimumDuration: 0.35, maximumDistance: 14)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                switch value {
                case .second(true, _):
                    if axis == nil {
                        model.longPressSpeedBegan()
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                model.longPressSpeedEnded()
            }
    }

    /// 双指捏合切换原始比例 / 铺满屏幕。
    private var pinch: some Gesture {
        MagnificationGesture()
            .onEnded { scale in
                if scale > 1.12 {
                    model.setAspectFill(true)
                } else if scale < 0.88 {
                    model.setAspectFill(false)
                }
            }
    }

    private var drag: some Gesture {
        // 10pt 轻快触发阈值，保证 Seek / 亮度 / 音量跟手顺滑；先越过阈值的方向锁定手势轴。
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                guard !model.longPressSpeedActive else { return }
                if axis == nil {
                    let horizontal = abs(value.translation.width) >= abs(value.translation.height)
                    axis = horizontal ? .horizontal : .vertical
                    lastTranslation = value.translation
                    if horizontal {
                        model.horizontalDragBegan()
                    } else {
                        model.verticalDragBegan(isLeftHalf: value.startLocation.x < width * 0.5)
                    }
                    return
                }
                switch axis {
                case .horizontal:
                    model.horizontalDragChanged(totalDx: value.translation.width - lastTranslation.width, screenWidth: width)
                case .vertical:
                    let deltaY = value.translation.height - lastTranslation.height
                    lastTranslation = value.translation
                    model.verticalDragChanged(deltaY: deltaY, screenHeight: height)
                case nil:
                    break
                }
            }
            .onEnded { _ in
                switch axis {
                case .horizontal: model.horizontalDragEnded()
                case .vertical: model.verticalDragEnded()
                case nil: break
                }
                axis = nil
                lastTranslation = .zero
            }
    }
}

// MARK: - HUD

private struct PlayerDoubleTapHintView: View {
    let isBackward: Bool
    let seconds: Int

    var body: some View {
        HStack(spacing: 6) {
            if isBackward {
                PlayerIcon(systemName: "backward.fill", size: 20)
            }
            Text(isBackward ? "快退 \(seconds)s" : "快进 \(seconds)s")
                .filmlyText(size: 13.5, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            if !isBackward {
                PlayerIcon(systemName: "forward.fill", size: 20)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .playerGlass(radius: 28, tintOpacity: 0.76, borderOpacity: 0.16)
        .accessibilityIdentifier(isBackward ? "player_double_tap_backward_hint" : "player_double_tap_forward_hint")
    }
}

private struct PlayerSeekHud: View {
    let targetMs: Int
    let originMs: Int
    let durationMs: Int

    var body: some View {
        let diff = (targetMs - originMs) / 1000
        let progress = durationMs > 0 ? min(1, max(0, Double(targetMs) / Double(durationMs))) : 0
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                PlayerIcon(systemName: diff >= 0 ? "forward.fill" : "backward.fill", size: 18, color: PlayerPalette.hudBlue)
                Text("\(diff >= 0 ? "+" : "")\(diff)s")
                    .filmlyText(size: 13, weight: .bold)
                    .monospacedDigit()
                    .foregroundStyle(PlayerPalette.hudBlue)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Text("\(PlayerFormatting.formatDuration(milliseconds: targetMs)) / \(PlayerFormatting.formatDuration(milliseconds: durationMs))")
                .filmlyText(size: 15, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.top, 4)
            PlayerLinearProgress(value: progress, height: 3.5, color: PlayerPalette.hudBlue)
                .padding(.top, 10)
        }
        .padding(EdgeInsets(top: 13, leading: 18, bottom: 14, trailing: 18))
        .frame(width: 224)
        .playerGlass(radius: 16, tintOpacity: 0.8, borderOpacity: 0.14)
        .accessibilityIdentifier("player_seek_hud")
    }
}

private struct PlayerVerticalHud: View {
    let isBrightness: Bool
    let brightness: Double
    let volume: Double

    var body: some View {
        let normalized = isBrightness
            ? min(1, max(0, (brightness - 0.15) / 0.85))
            : min(1, max(0, volume / 100))
        let percent = Int((normalized * 100).rounded())
        HStack(spacing: 10) {
            PlayerIcon(systemName: iconName(normalized: normalized, percent: percent), size: 20)
            PlayerLinearProgress(
                value: normalized,
                height: 4,
                color: isBrightness ? PlayerPalette.hudAmber : PlayerPalette.hudBlue
            )
            Text("\(percent)%")
                .filmlyText(size: 12.5, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 46, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .frame(width: 208)
        .playerGlass(radius: 16, tintOpacity: 0.8, borderOpacity: 0.14)
        .accessibilityIdentifier(isBrightness ? "player_brightness_hud" : "player_volume_hud")
    }

    private func iconName(normalized: Double, percent: Int) -> String {
        if isBrightness {
            if normalized < 0.34 { return "sun.min.fill" }
            if normalized < 0.68 { return "sun.max" }
            return "sun.max.fill"
        }
        if percent == 0 { return "speaker.slash.fill" }
        if percent < 50 { return "speaker.wave.1.fill" }
        return "speaker.wave.2.fill"
    }
}

// MARK: - 底栏胶囊按钮

private struct PlayerMobilePill: View {
    let label: String
    var systemImage: String?
    var active = false
    var identifier: String?
    let action: () -> Void

    var body: some View {
        let tint = active ? PlayerPalette.activeBlue : Color.white
        Button {
            PlayerPlatform.selectionHaptic()
            action()
        } label: {
            HStack(spacing: 4) {
                if let systemImage {
                    PlayerIcon(systemName: systemImage, size: 15, color: tint)
                }
                Text(label)
                    .filmlyText(size: 12.5, weight: .semibold)
                    .foregroundStyle(tint)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(active ? PlayerPalette.accent.opacity(0.28) : Color.white.opacity(0.12))
            )
            .playerBorder(radius: 16, color: active ? PlayerPalette.accent.opacity(0.72) : Color.white.opacity(0.12))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .modifier(PlayerOptionalIdentifier(identifier: identifier))
    }
}

// MARK: - 右侧磨砂抽屉

/// 抽屉容器：避让右侧灵动岛，绝不挤压底部安全区。
private struct PlayerMobileDrawer<Content: View>: View {
    let width: CGFloat
    let identifier: String
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(
                ZStack(alignment: .leading) {
                    Rectangle().fill(.ultraThinMaterial)
                    PlayerPalette.card.opacity(0.86)
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 0.8)
                }
                .environment(\.colorScheme, .dark)
                .ignoresSafeArea()
            )
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityIdentifier(identifier)
    }
}

private struct PlayerMobileDrawerHeader<Trailing: View>: View {
    let model: PlayerSessionModel
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .filmlyText(size: 15.5, weight: .bold)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
            PlayerIconButton(systemName: "xmark", size: 19, color: PlayerPalette.white70, minSide: 40, help: "关闭") {
                model.closeAllSidePanels()
            }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 10))
    }
}

private struct PlayerMobileOptionTile: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            PlayerPlatform.selectionHaptic()
            action()
        } label: {
            HStack(spacing: 8) {
                Text(label)
                    .filmlyText(size: 13.5, weight: selected ? .bold : .medium)
                    .foregroundStyle(selected ? Color.white : PlayerPalette.white70)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if selected {
                    PlayerIcon(systemName: "checkmark", size: 18, color: PlayerPalette.activeBlue, weight: .bold)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? PlayerPalette.accent.opacity(0.24) : Color.white.opacity(0.08))
            )
            .playerBorder(radius: 12, color: selected ? PlayerPalette.accent : Color.white.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
    }
}

private struct PlayerMobileSpeedDrawer: View {
    let model: PlayerSessionModel
    let width: CGFloat

    var body: some View {
        PlayerMobileDrawer(width: width, identifier: "player_mobile_speed_drawer") {
            VStack(spacing: 0) {
                PlayerMobileDrawerHeader(model: model, title: "播放倍速") { EmptyView() }
                PlayerSpeedPickerList(model: model)
            }
        }
    }
}

private struct PlayerSpeedPickerList: View {
    let model: PlayerSessionModel

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(PlayerFormatting.speedPresets, id: \.self) { preset in
                    PlayerMobileOptionTile(
                        label: PlayerFormatting.formatRate(preset),
                        selected: abs(model.rate - preset) < 0.01
                    ) {
                        model.setRate(preset)
                        model.closeAllSidePanels()
                    }
                }
            }
            .padding(EdgeInsets(top: 4, leading: 14, bottom: 16, trailing: 14))
        }
    }
}

private struct PlayerMobileAudioDrawer: View {
    let model: PlayerSessionModel
    let width: CGFloat

    var body: some View {
        PlayerMobileDrawer(width: width, identifier: "player_mobile_audio_drawer") {
            VStack(spacing: 0) {
                PlayerMobileDrawerHeader(model: model, title: "音轨选择") { EmptyView() }
                PlayerAudioPickerList(model: model)
            }
        }
    }
}

private struct PlayerAudioPickerList: View {
    let model: PlayerSessionModel

    var body: some View {
        if model.audioTracks.isEmpty {
            Text("未检测到可切换的音轨")
                .filmlyText(size: 13)
                .foregroundStyle(PlayerPalette.white54)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 32)
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.audioTracks) { track in
                        PlayerMobileOptionTile(
                            label: PlayerFormatting.trackLabel(track, fallbackPrefix: "音轨"),
                            selected: track.id == model.selectedAudioId
                        ) {
                            model.selectAudioTrack(track)
                            model.showToast("已切换音轨")
                            model.closeAllSidePanels()
                        }
                    }
                }
                .padding(EdgeInsets(top: 4, leading: 14, bottom: 16, trailing: 14))
            }
        }
    }
}

private struct PlayerMobileSubtitleDrawer: View {
    let model: PlayerSessionModel
    let width: CGFloat

    var body: some View {
        PlayerMobileDrawer(width: width, identifier: "player_mobile_subtitle_drawer") {
            VStack(spacing: 0) {
                PlayerMobileDrawerHeader(model: model, title: "字幕选择") {
                    PlayerTextButton(title: "+ 外挂", color: PlayerPalette.activeBlue, weight: .semibold, horizontalPadding: 12) {
                        model.closeAllSidePanels()
                        model.requestSubtitleImport()
                    }
                }
                PlayerSubtitlePickerList(model: model)
            }
        }
    }
}

private struct PlayerSubtitlePickerList: View {
    let model: PlayerSessionModel

    var body: some View {
        let embedded = model.embeddedSubtitleTracks
        let externals = model.uniqueExternalSubs
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PlayerMobileOptionTile(label: "关闭字幕", selected: model.subtitlesOff) {
                    model.disableSubtitles()
                    model.showToast("字幕已关闭")
                    model.closeAllSidePanels()
                }
                if !embedded.isEmpty {
                    sectionLabel("内嵌字幕")
                        .padding(EdgeInsets(top: 14, leading: 4, bottom: 8, trailing: 4))
                    ForEach(embedded) { track in
                        PlayerMobileOptionTile(
                            label: PlayerFormatting.trackLabel(track, fallbackPrefix: "字幕"),
                            selected: model.isEmbeddedSubtitleSelected(track)
                        ) {
                            model.selectEmbeddedSubtitle(track)
                            model.showToast("已切换字幕")
                            model.closeAllSidePanels()
                        }
                        .padding(.bottom, 8)
                    }
                }
                if !externals.isEmpty {
                    sectionLabel("外挂字幕")
                        .padding(EdgeInsets(top: 10, leading: 4, bottom: 8, trailing: 4))
                    ForEach(externals) { subtitle in
                        PlayerMobileOptionTile(
                            label: PlayerPalette.cleanSubtitleDisplayTitle(subtitle.title),
                            selected: model.selectedExternalSubtitleUri == subtitle.uri
                        ) {
                            model.selectExternalSubtitle(subtitle)
                            model.showToast("已加载外挂字幕")
                            model.closeAllSidePanels()
                        }
                        .padding(.bottom, 8)
                    }
                }
                if embedded.isEmpty, externals.isEmpty {
                    Text("暂未检测到内嵌或同目录字幕，可点击右上角“+ 外挂”导入。")
                        .filmlyText(size: 12.5, lineHeight: 1.45)
                        .foregroundStyle(PlayerPalette.white54)
                        .padding(.top, 16)
                }
            }
            .padding(EdgeInsets(top: 4, leading: 14, bottom: 16, trailing: 14))
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .filmlyText(size: 12, weight: .semibold)
            .foregroundStyle(PlayerPalette.white54)
            .lineLimit(1)
    }
}

// MARK: - 竖屏 16:9 下方影片详情与单手操控面板（对齐网易爆米花 / B站竖屏播放器）

struct PlayerPortraitInfoPanel: View {
    @Bindable var model: PlayerSessionModel

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(red: 0x0D / 255, green: 0x0E / 255, blue: 0x12 / 255)
                .ignoresSafeArea(edges: .bottom)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    headerSection
                    quickActionsRow
                    if !model.episodes.isEmpty {
                        episodesSection
                    }
                    overviewAndPathSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }

            // 竖屏下点「倍速 / 音轨 / 字幕」只在下方信息区弹出半屏面板，绝不遮挡上方 16:9 画面
            if let activePanel = model.sidePanel, activePanel != .episodes {
                VStack(spacing: 0) {
                    PlayerMobileDrawerHeader(model: model, title: panelTitle(activePanel)) {
                        if activePanel == .subtitle {
                            PlayerTextButton(title: "+ 外挂", color: PlayerPalette.activeBlue, weight: .semibold, horizontalPadding: 12) {
                                model.closeAllSidePanels()
                                model.requestSubtitleImport()
                            }
                        }
                    }
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.6)
                    switch activePanel {
                    case .speed:
                        PlayerSpeedPickerList(model: model)
                    case .audio:
                        PlayerAudioPickerList(model: model)
                    case .subtitle:
                        PlayerSubtitlePickerList(model: model)
                    case .episodes:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(
                    Color(red: 0x12 / 255, green: 0x13 / 255, blue: 0x18 / 255)
                        .ignoresSafeArea(edges: .bottom)
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.playerEaseOutCubic(0.2), value: model.sidePanel)
        .accessibilityIdentifier("player_portrait_info_panel")
    }

    private func panelTitle(_ panel: PlayerSidePanel) -> String {
        switch panel {
        case .speed: return "播放倍速"
        case .audio: return "音轨选择"
        case .subtitle: return "字幕选择"
        case .episodes: return "选集"
        }
    }

    private var headerSection: some View {
        let m = model.media
        return VStack(alignment: .leading, spacing: 8) {
            Text(m.title.isEmpty ? model.title : m.title)
                .filmlyText(size: 19, weight: .bold, kerning: -0.2)
                .foregroundStyle(.white)
                .lineLimit(2)

            if let ep = model.currentEpisode {
                Text("正在播放：\(PlayerFormatting.episodeLabel(ep))")
                    .filmlyText(size: 13, weight: .medium)
                    .foregroundStyle(PlayerPalette.activeBlue)
                    .lineLimit(1)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if !m.year.isEmpty {
                        portraitMetaBadge(m.year)
                    }
                    if let rating = m.rating?.trimmingCharacters(in: .whitespacesAndNewlines), !rating.isEmpty {
                        portraitMetaBadge("★ \(rating)")
                    }
                    ForEach(m.genres.prefix(3), id: \.self) { genre in
                        portraitMetaBadge(genre)
                    }
                    if model.isNetworkSource, !model.transferRateLabel.isEmpty {
                        portraitMetaBadge(model.transferRateLabel)
                    }
                }
            }
        }
    }

    private func portraitMetaBadge(_ text: String) -> some View {
        Text(text)
            .filmlyText(size: 11.5, weight: .medium)
            .foregroundStyle(PlayerPalette.white70)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private var quickActionsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                PlayerMobilePill(
                    label: "倍速 \(PlayerFormatting.formatRate(model.rate))",
                    systemImage: "gauge.with.needle",
                    active: model.sidePanel == .speed || abs(model.rate - 1.0) > 0.01,
                    identifier: "player_portrait_speed_button"
                ) {
                    model.openMobileSpeedPanel()
                }
                PlayerMobilePill(
                    label: "音轨",
                    systemImage: "waveform",
                    active: model.sidePanel == .audio,
                    identifier: "player_portrait_audio_button"
                ) {
                    model.openAudioPanel()
                }
                PlayerMobilePill(
                    label: "字幕",
                    systemImage: "captions.bubble.fill",
                    active: model.sidePanel == .subtitle,
                    identifier: "player_portrait_subtitle_button"
                ) {
                    model.openSubtitlePanel()
                }
                PlayerMobilePill(
                    label: "AI 伴看",
                    systemImage: "sparkles",
                    identifier: "player_portrait_companion_button"
                ) {
                    model.openCompanion()
                }
                PlayerMobilePill(
                    label: model.aspectFill ? "原始比例" : "铺满画面",
                    systemImage: model.aspectFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    active: model.aspectFill,
                    identifier: "player_portrait_aspect_button"
                ) {
                    model.setAspectFill(!model.aspectFill)
                }
            }
        }
    }

    private var episodesSection: some View {
        let layout = model.episodePanelLayout
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("选集（共 \(layout.seasonEpisodes.count) 集）")
                    .filmlyText(size: 14.5, weight: .bold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            if layout.seasonNumbers.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(layout.seasonNumbers, id: \.self) { season in
                            let selected = season == layout.panelSeason
                            Button {
                                model.selectPanelSeason(season, keepPlayingPage: false)
                            } label: {
                                Text("第 \(season) 季")
                                    .filmlyText(size: 12, weight: .semibold)
                                    .foregroundStyle(selected ? Color.white : PlayerPalette.white70)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(selected ? PlayerPalette.accent : Color.white.opacity(0.1))
                                    )
                            }
                            .buttonStyle(PlayerPressStyle())
                        }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(layout.seasonEpisodes) { ep in
                        let idx = model.globalIndex(of: ep)
                        let isCurrent = idx == model.episodeIndex
                        Button {
                            if idx >= 0, idx != model.episodeIndex {
                                Task { await model.playEpisode(at: idx) }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(String(format: "E%02d", ep.episodeNumber))
                                        .filmlyText(size: 13, weight: .bold)
                                        .monospacedDigit()
                                        .foregroundStyle(isCurrent ? PlayerPalette.activeBlue : .white)
                                        .lineLimit(1)
                                    if isCurrent {
                                        PlayerIcon(systemName: "waveform", size: 13, color: PlayerPalette.activeBlue)
                                    }
                                }
                                let cleanTitle = ep.title.trimmingCharacters(in: .whitespacesAndNewlines)
                                Text(cleanTitle.isEmpty ? "第 \(ep.episodeNumber) 集" : cleanTitle)
                                    .filmlyText(size: 11.5, weight: .regular)
                                    .foregroundStyle(isCurrent ? Color.white : PlayerPalette.white60)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .frame(minWidth: 92, maxWidth: 164, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isCurrent ? PlayerPalette.accent.opacity(0.24) : Color.white.opacity(0.08))
                            )
                            .playerBorder(radius: 12, color: isCurrent ? PlayerPalette.accent : Color.white.opacity(0.1))
                        }
                        .buttonStyle(PlayerPressStyle())
                    }
                }
            }
        }
    }

    private var overviewAndPathSection: some View {
        let overview = model.media.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let path = model.media.fullPath ?? model.media.path
        return VStack(alignment: .leading, spacing: 10) {
            if !overview.isEmpty {
                Text("剧情简介")
                    .filmlyText(size: 14, weight: .bold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(overview)
                    .filmlyText(size: 13, weight: .regular, lineHeight: 1.5)
                    .foregroundStyle(PlayerPalette.white70)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !path.isEmpty {
                Text("片源路径：\(path)")
                    .filmlyText(size: 11.5, weight: .regular)
                    .foregroundStyle(PlayerPalette.white54)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
            }
        }
    }
}

private struct PlayerMobileEpisodeDrawer: View {
    @Bindable var model: PlayerSessionModel
    let width: CGFloat

    var body: some View {
        let layout = model.episodePanelLayout
        PlayerMobileDrawer(width: width, identifier: "player_mobile_episode_drawer") {
            VStack(spacing: 0) {
                PlayerMobileDrawerHeader(model: model, title: "选集（共 \(layout.seasonEpisodes.count) 集）") { EmptyView() }

                if layout.seasonNumbers.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(layout.seasonNumbers, id: \.self) { season in
                                let selected = season == layout.panelSeason
                                Button {
                                    model.selectPanelSeason(season, keepPlayingPage: false)
                                } label: {
                                    Text("第 \(season) 季")
                                        .filmlyText(size: 12, weight: .semibold)
                                        .foregroundStyle(selected ? Color.white : PlayerPalette.white70)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 12)
                                        .frame(height: 34)
                                        .background(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(selected ? PlayerPalette.accent : Color.white.opacity(0.1))
                                        )
                                }
                                .buttonStyle(PlayerPressStyle())
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .frame(height: 34)
                }

                if layout.pageCount > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(0..<layout.pageCount, id: \.self) { page in
                                let selected = page == layout.page
                                Button {
                                    model.episodePageIndex = page
                                } label: {
                                    Text(layout.pageLabel(page))
                                        .filmlyText(size: 11.5, weight: .semibold)
                                        .monospacedDigit()
                                        .foregroundStyle(selected ? Color.white : PlayerPalette.white60)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.horizontal, 10)
                                        .frame(height: 30)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.white.opacity(selected ? 0.22 : 0.06))
                                        )
                                }
                                .buttonStyle(PlayerPressStyle())
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .frame(height: 30)
                    .padding(.top, 8)
                }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(layout.pageEpisodes) { episode in
                            episodeRow(episode)
                        }
                    }
                    .padding(EdgeInsets(top: 2, leading: 14, bottom: 16, trailing: 14))
                }
                .padding(.top, 8)
            }
        }
    }

    private func episodeRow(_ episode: Episode) -> some View {
        let globalIndex = model.globalIndex(of: episode)
        let isCurrent = globalIndex == model.episodeIndex
        let trimmed = episode.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button {
            if globalIndex >= 0, globalIndex != model.episodeIndex {
                Task { await model.playEpisode(at: globalIndex) }
            }
            model.closeAllSidePanels()
        } label: {
            HStack(spacing: 0) {
                Text(String(format: "E%02d", episode.episodeNumber))
                    .filmlyText(size: 11.5, weight: .bold)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isCurrent ? PlayerPalette.accent : Color.white.opacity(0.14))
                    )
                Text(trimmed.isEmpty ? "第 \(episode.episodeNumber) 集" : trimmed)
                    .filmlyText(size: 13.5, weight: isCurrent ? .semibold : .medium)
                    .foregroundStyle(isCurrent ? Color.white : PlayerPalette.white70)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                if isCurrent {
                    PlayerIcon(systemName: "waveform", size: 16, color: PlayerPalette.activeBlue)
                        .padding(.leading, 8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isCurrent ? PlayerPalette.accent.opacity(0.24) : Color.white.opacity(0.08))
            )
            .playerBorder(radius: 12, color: isCurrent ? PlayerPalette.accent : Color.white.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityIdentifier("player_mobile_episode_\(episode.id)")
    }
}
