import OpenFilmlyCore
import SwiftUI
import UniformTypeIdentifiers

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - 全屏播放器（1:1 移植 Flutter `PlayerPage`：VLCKit 内核 + 爆米花风格控制层）

public struct PlayerView: View {
    @Environment(AppState.self) private var appState

    public let context: ActivePlaybackContext

    @State private var model: PlayerSessionModel?
    @State private var isPhonePortrait = true

    public init(context: ActivePlaybackContext) {
        self.context = context
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                PlayerScene(model: model, isPhonePortrait: $isPhonePortrait)
                    .id(model.context.id)
            }
        }
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        .preferredColorScheme(.dark)
        .statusBarHidden(!isPhonePortrait)
        .persistentSystemOverlays(isPhonePortrait ? .automatic : .hidden)
        #endif
        .task(id: context.id) {
            // 播放器还开着时又发起了一次新的播放（例如从命令面板）：先收掉旧会话。
            if let existing = model, existing.context.id != context.id {
                existing.viewDidDisappear()
                model = nil
            }
            if model == nil {
                let created = PlayerSessionModel(context: context, appState: appState)
                model = created
                await created.start()
            }
        }
        .onDisappear {
            model?.viewDidDisappear()
        }
        #if DEBUG
        .onChange(of: appState.debugClosePlayerRequest) { _, _ in
            guard let model else { return }
            Task { await model.handleBack() }
        }
        #endif
    }
}

/// 倍速按钮在播放器坐标系里的位置（桌面端倍速浮层据此定位）。
struct PlayerRateButtonFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private struct PlayerScene: View {
    @Bindable var model: PlayerSessionModel
    @Binding var isPhonePortrait: Bool
    @Environment(\.scenePhase) private var scenePhase

    @State private var rateButtonFrame: CGRect = .zero
    #if os(macOS)
    @State private var keyMonitor = PlayerKeyMonitor()
    #endif

    private static let subtitleTypes: [UTType] = {
        let extensions = ["srt", "ass", "ssa", "vtt", "sub", "sup", "idx"]
        let types = extensions.compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.data] : types + [.plainText]
    }()

    var body: some View {
        GeometryReader { geo in
            let portrait = Self.resolveIsPhonePortrait(geo)
            let viewportHeight: CGFloat = portrait
                ? floor(geo.size.width * 9.0 / 16.0)
                : geo.size.height

            VStack(spacing: 0) {
                ZStack {
                    // 1. 单一持续视频宿主（竖屏 16:9 与横屏全屏间无缝切换，绝不重创解码器）
                    videoSurface
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black)
                        .ignoresSafeArea(edges: portrait ? [] : .all)

                    // 后台切回前台重建硬解期间显示离场截帧，避免生硬黑屏或花屏撕裂
                    #if canImport(UIKit)
                    if let snapshot = model.vlcEngine?.backgroundSnapshotImage,
                       model.vlcEngine?.isRecoveringFromBackground == true {
                        Image(uiImage: snapshot)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .ignoresSafeArea(edges: portrait ? [] : .all)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    } else if model.vlcEngine?.isRecoveringFromBackground == true {
                        Color.black
                            .ignoresSafeArea(edges: portrait ? [] : .all)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                    #else
                    if model.vlcEngine?.isRecoveringFromBackground == true {
                        Color.black
                            .ignoresSafeArea(edges: portrait ? [] : .all)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                    #endif

                    // 2. 移动端画面亮度遮罩（只压暗视频画面，不遮挡控制栏与 HUD）
                    if !PlayerPlatform.isDesktop, model.screenBrightness < 0.999 {
                        Color.black
                            .opacity(min(0.78, max(0, (1 - model.screenBrightness) * 0.78)))
                            .ignoresSafeArea(edges: portrait ? [] : .all)
                            .allowsHitTesting(false)
                            .accessibilityIdentifier("player_brightness_dim_overlay")
                    }

                    // 3. 手势层 + 控制层
                    if PlayerPlatform.isDesktop {
                        PlayerDesktopChrome(model: model)
                    } else {
                        PlayerMobileChrome(model: model, isPortraitInline: portrait)
                    }

                    // 4. 桌面端倍速浮层
                    if model.speedPopoverVisible {
                        PlayerSpeedPopover(model: model, anchor: rateButtonFrame)
                    }

                    if PlayerPlatform.probeEnabled {
                        VStack { HStack { PlayerDebugProbe(model: model); Spacer() }; Spacer() }
                            .onChange(of: geo.size.width > geo.size.height, initial: true) { _, landscape in
                                model.debugIsLandscape = landscape
                            }
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: geo.size.width, height: viewportHeight)
                .clipped()

                if portrait {
                    PlayerPortraitInfoPanel(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: portrait, initial: true) { _, newValue in
                if isPhonePortrait != newValue {
                    isPhonePortrait = newValue
                }
            }
            // 5. AI 伴看面板覆盖整个播放器容器
            .overlay {
                if let request = model.companionRequest {
                    PlayerCompanionOverlay(model: model, request: request)
                        .transition(.opacity)
                }
            }
        }
        .coordinateSpace(name: "playerRoot")
        .onPreferenceChange(PlayerRateButtonFrameKey.self) { frame in
            rateButtonFrame = frame
        }
        .animation(.easeOut(duration: 0.2), value: model.companionRequest)
        .fileImporter(
            isPresented: $model.subtitleImporterPresented,
            allowedContentTypes: Self.subtitleTypes,
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.importSubtitle(from: url)
            } else {
                model.scheduleHideControls()
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.vlcEngine?.isRecoveringFromBackground == true)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .inactive:
                model.appWillResignActive()
            case .background:
                model.appDidEnterBackground()
            case .active:
                model.appDidBecomeActive()
            default:
                break
            }
        }
        #if os(macOS)
        .onContinuousHover { phase in
            if case .active = phase {
                model.pointerMoved()
            }
        }
        .onAppear { keyMonitor.install(model: model) }
        .onDisappear { keyMonitor.uninstall() }
        #endif
    }

    private static func resolveIsPhonePortrait(_ geo: GeometryProxy) -> Bool {
        #if os(iOS)
        guard !PlayerPlatform.isDesktop, UIDevice.current.userInterfaceIdiom == .phone else {
            return false
        }
        let fullW = geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing
        let fullH = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
        return fullH > fullW
        #else
        return false
        #endif
    }

    @ViewBuilder
    private var videoSurface: some View {
        if let vlc = model.vlcEngine {
            NativeVLCVideoSurface(engine: vlc)
        } else if let av = model.avEngine {
            NativeAVPlayerSurface(player: av.player)
        } else {
            Color.black
        }
    }
}

// MARK: - 共享浮层（桌面与移动端通用）

/// 加载 / 缓冲：柔和暗化 + 居中毛玻璃小卡片（加载环 + 实时网速或「正在加载…」）。
struct PlayerBufferingOverlay: View {
    let model: PlayerSessionModel

    var body: some View {
        let rate = model.transferRateLabel
        ZStack {
            Color.black.opacity(model.opening ? 0.52 : 0.22).ignoresSafeArea()
            VStack(spacing: 12) {
                PlayerSpinner()
                Text(rate.isEmpty ? "正在加载…" : rate)
                    .filmlyText(size: 12.5, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .playerGlass(radius: 18, tintOpacity: 0.72, borderOpacity: 0.12)
        }
        .allowsHitTesting(false)
    }
}

struct PlayerErrorOverlay: View {
    let model: PlayerSessionModel
    var inline = false

    var body: some View {
        if inline {
            errorContent
                .padding(.horizontal, 24)
                .padding(.top, 24)
        } else {
            VStack(spacing: 0) {
                PlayerIcon(systemName: "exclamationmark.circle", size: 26, color: PlayerPalette.errorTint, weight: .regular)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.white.opacity(0.1)))
                errorContent
            }
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 18, trailing: 24))
            .frame(maxWidth: 360)
            .playerGlass(radius: 20, tintOpacity: 0.84, borderOpacity: 0.14)
            .padding(.horizontal, 28)
        }
    }

    private var errorContent: some View {
        VStack(spacing: 0) {
            Text(model.error ?? "播放出错，请检查网络或片源")
                .filmlyText(size: 14.5, weight: .medium, lineHeight: 1.4)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.top, 12)
            HStack(spacing: 12) {
                Button {
                    Task { await model.handleBack() }
                } label: {
                    Text("返回")
                        .filmlyText(size: 14, weight: .medium, kerning: 0.1)
                        .foregroundStyle(PlayerPalette.white70)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 24)
                        .frame(height: PlayerPlatform.buttonHeight)
                        .playerBorder(radius: 20, color: Color.white.opacity(0.2))
                        .contentShape(Capsule())
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityIdentifier("player_error_back_button")

                Button {
                    model.retry()
                } label: {
                    Text("重试播放")
                        .filmlyText(size: 14, weight: .medium, kerning: 0.1)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 24)
                        .frame(height: PlayerPlatform.buttonHeight)
                        .background(Capsule().fill(PlayerPalette.accent))
                        .contentShape(Capsule())
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityIdentifier("player_error_retry_button")
            }
            .padding(.top, 18)
        }
    }
}

struct PlayerToastOverlay: View {
    let text: String

    var body: some View {
        Text(text)
            .filmlyText(size: 14.5, weight: .semibold)
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .playerGlass(radius: 22, tintOpacity: 0.78, borderOpacity: 0.14)
            .allowsHitTesting(false)
            .transition(.opacity.animation(.easeOut(duration: 0.15)))
    }
}

/// 「Ns 后播放下一集」倒计时卡片。
struct PlayerAutoNextCard: View {
    let model: PlayerSessionModel
    let next: Episode

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(model.autoNextSeconds)s 后播放下一集")
                .filmlyText(size: 12, weight: .medium)
                .foregroundStyle(PlayerPalette.white70)
            Text(PlayerFormatting.episodeLabel(next))
                .filmlyText(size: 14.5, weight: .semibold)
                .foregroundStyle(.white)
                .lineLimit(2)
                .padding(.top, 5)
            HStack {
                PlayerTextButton(title: "取消", color: PlayerPalette.white70, fontSize: 14, horizontalPadding: 12) {
                    model.cancelAutoNext()
                }
                Spacer(minLength: 0)
                Button {
                    Task { await model.playAdjacentEpisode(1) }
                } label: {
                    Text("立即播放")
                        .filmlyText(size: 14, weight: .medium, kerning: 0.1)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 64, minHeight: PlayerPlatform.buttonHeight)
                        .background(Capsule().fill(PlayerPalette.accent))
                        .contentShape(Capsule())
                }
                .buttonStyle(PlayerPressStyle())
            }
            .padding(.top, 10)
        }
        .padding(14)
        .frame(width: 268, alignment: .leading)
        .playerGlass(radius: 16, tintOpacity: 0.83, borderOpacity: 0.14)
    }
}

/// 「跳过片头 / 片尾」按钮。
struct PlayerSmartSkipButton: View {
    let model: PlayerSessionModel
    let marker: PlayerSmartSkipMarker

    var body: some View {
        Button {
            model.skipActiveMarker()
        } label: {
            HStack(spacing: 8) {
                PlayerIcon(systemName: "forward.end.fill", size: 18)
                Text(marker.label)
                    .filmlyText(size: 13, weight: .semibold, kerning: 0.1)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: PlayerPlatform.buttonHeight)
            .playerGlass(radius: 22, tintOpacity: 0.8, borderOpacity: 0.16)
            .contentShape(Capsule())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityIdentifier("player_smart_skip_\(marker.kind)")
    }
}

/// 右下角的可交互浮层：自动连播倒计时 + 智能跳过。
struct PlayerCornerActions: View {
    let model: PlayerSessionModel
    var bottomInset: CGFloat? = nil

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            HStack {
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 10) {
                    if let marker = model.activeSkipMarker {
                        PlayerSmartSkipButton(model: model, marker: marker)
                    }
                    if model.autoNextSeconds > 0, let next = model.nextEpisode {
                        PlayerAutoNextCard(model: model, next: next)
                    }
                }
            }
        }
        .padding(.trailing, 20)
        .padding(.bottom, bottomInset ?? (PlayerPlatform.isDesktop ? 110 : 96))
    }
}

// MARK: - 抽屉里共用的行

/// 桌面抽屉的选项行（音轨 / 字幕）。
struct PlayerDrawerTile: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label)
                    .filmlyText(size: 14, weight: selected ? .semibold : .regular)
                    .foregroundStyle(selected ? Color.white : PlayerPalette.white70)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if selected {
                    PlayerIcon(systemName: "checkmark.circle", size: 18, color: PlayerPalette.white70, weight: .regular)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.08 : (hovering ? 0.04 : 0)))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .onHover { hovering = $0 }
    }
}

struct PlayerDrawerHint: View {
    let text: String

    var body: some View {
        Text(text)
            .filmlyText(size: 13)
            .foregroundStyle(PlayerPalette.white38)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 20)
    }
}
