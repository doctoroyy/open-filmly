import OpenFilmlyCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 配色（与 Flutter `player_page.dart` 中的常量一致；播放器始终为深色）

enum PlayerPalette {
    /// 与主视觉暗夜影院一致的胶片暖琥珀强调色。
    static let accent = Color(red: 0xE8 / 255, green: 0x9B / 255, blue: 0x3C / 255)
    /// 桌面控制层的柔和灰。
    static let chromeFg = Color(red: 0xEE / 255, green: 0xEC / 255, blue: 0xE7 / 255)
    static let chromeDim = Color(red: 0xB4 / 255, green: 0xB0 / 255, blue: 0xA8 / 255)
    /// 烟熏玻璃浮层底色 `#111216`。
    static let card = Color(red: 0x11 / 255, green: 0x12 / 255, blue: 0x16 / 255)
    /// 桌面抽屉底色 `#101115`。
    static let drawer = Color(red: 0x10 / 255, green: 0x11 / 255, blue: 0x15 / 255)
    static let popover = Color(red: 0x17 / 255, green: 0x18 / 255, blue: 0x1E / 255)
    static let activeBlue = Color(red: 0xF4 / 255, green: 0xCE / 255, blue: 0x8F / 255)
    static let hudBlue = Color(red: 0xF0 / 255, green: 0xA8 / 255, blue: 0x4B / 255)
    static let hudAmber = Color(red: 0xFB / 255, green: 0xBF / 255, blue: 0x24 / 255)
    static let errorTint = Color(red: 0xFC / 255, green: 0xA5 / 255, blue: 0xA5 / 255)

    /// 提炼外挂字幕显示标题与格式徽章（例如 `SAW (2004) · SRT`），避免直接暴露杂乱压制组长串文件名。
    static func cleanSubtitleDisplayTitle(_ raw: String) -> String {
        let stripped = raw
            .replacingOccurrences(of: "外挂 · ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(fileURLWithPath: stripped)
        let ext = url.pathExtension.uppercased()
        let base = TitleCleanup.cleanTitle(url.deletingPathExtension().lastPathComponent)
        let name = base.isEmpty ? stripped : base
        return ext.isEmpty ? name : "\(name) · \(ext)"
    }

    static let white70 = Color.white.opacity(0.70)
    static let white60 = Color.white.opacity(0.60)
    static let white54 = Color.white.opacity(0.54)
    static let white38 = Color.white.opacity(0.38)
    static let white30 = Color.white.opacity(0.30)
    static let white24 = Color.white.opacity(0.24)
    static let white10 = Color.white.opacity(0.10)
    /// 进度条三层高对比着色：未缓冲底轨 / 已缓冲缓存轨 / 已播放轨使用 accent
    static let trackBg = Color.white.opacity(0.20)
    static let bufferTrack = Color.white.opacity(0.58)
}

/// Flutter `Curves.easeOutCubic`。
extension Animation {
    static func playerEaseOutCubic(_ duration: Double) -> Animation {
        .timingCurve(0.215, 0.61, 0.355, 1, duration: duration)
    }
}

// MARK: - 平台差异

@MainActor
enum PlayerPlatform {
    /// 对应 Flutter `PlatformCapabilities.isDesktop`：播放器的桌面控制层只用于 macOS，iOS / iPadOS 一律用触控控制层。
    static var isDesktop: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    /// 桌面端 Material 紧凑密度下的图标按钮点击区；移动端为标准 48。
    static var iconButtonMinSide: CGFloat { isDesktop ? 40 : 48 }

    /// `--player-probe`：在无障碍树里暴露一份播放状态，供 UI 测试断言。
    static let probeEnabled = ProcessInfo.processInfo.arguments.contains("--player-probe")

    /// Material 3 按钮最小高度：标准密度 40，桌面紧凑密度 32。
    static var buttonHeight: CGFloat { isDesktop ? 32 : 40 }

    static func selectionHaptic() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    static func lightImpactHaptic() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    static func hideCursorUntilMouseMoves() {
        #if os(macOS)
        NSCursor.setHiddenUntilMouseMoves(true)
        #endif
    }

    /// 手机进入播放器后立即转到横屏（平板保持自由旋转）。
    @MainActor
    static func requestLandscapeOnPhone() {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        ShellOrientationLock.refreshSupportedOrientationsChain()
        requestLandscapeGeometry(attempt: 1)
        #endif
    }

    #if os(iOS)
    @MainActor
    private static func requestLandscapeGeometry(attempt: Int) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for windowScene in scenes {
            let current = ShellOrientationLock.describeOrientation(windowScene.interfaceOrientation)
            let needsGeometryUpdate = !windowScene.interfaceOrientation.isLandscape
            FilmlyLog.info(.orientation, "播放器请求横屏", [
                "attempt": "\(attempt)",
                "current": current,
                "needsGeometryUpdate": "\(needsGeometryUpdate)",
                "mask": ShellOrientationLock.describeMask(ShellOrientationLock.supportedOrientations),
            ])
            guard needsGeometryUpdate else { continue }
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { error in
                FilmlyLog.warning(.orientation, "requestGeometryUpdate(.landscape) 失败", [
                    "attempt": "\(attempt)",
                    "error": error.localizedDescription,
                    "current": ShellOrientationLock.currentSceneOrientationLabel(),
                ])
                if attempt == 1 {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        guard ShellOrientationLock.appState?.activePlayback != nil else { return }
                        ShellOrientationLock.refreshSupportedOrientationsChain()
                        requestLandscapeGeometry(attempt: 2)
                    }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard ShellOrientationLock.appState?.activePlayback != nil else { return }
                FilmlyLog.info(.orientation, "播放器请求横屏结果", [
                    "attempt": "\(attempt)",
                    "current": ShellOrientationLock.currentSceneOrientationLabel(),
                ])
            }
        }
    }
    #endif
}

// MARK: - 图标

/// 把 Material 图标的名义尺寸映射到视觉上接近的 SF Symbol。
struct PlayerIcon: View {
    let systemName: String
    let size: CGFloat
    var color: Color = .white
    var weight: Font.Weight = .semibold

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.74, weight: weight))
            .foregroundStyle(color)
            .frame(width: size, height: size)
    }
}

/// Material `IconButton` 的等价物：固定最小点击区 + 悬停 / 按压高亮。
struct PlayerIconButton: View {
    let systemName: String
    let size: CGFloat
    var color: Color = .white
    var minSide: CGFloat?
    var help: String?
    var identifier: String?
    var isEnabled = true
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let side = max(minSide ?? PlayerPlatform.iconButtonMinSide, size + 16)
        Button(action: action) {
            PlayerIcon(systemName: systemName, size: size, color: color)
                .frame(width: side, height: side)
                .background(Circle().fill(Color.white.opacity(hovering && isEnabled ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .modifier(PlayerOptionalHelp(text: help))
        .modifier(PlayerOptionalIdentifier(identifier: identifier))
        .accessibilityLabel(help ?? "")
    }
}

struct PlayerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct PlayerOptionalHelp: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text, !text.isEmpty {
            content.help(text)
        } else {
            content
        }
    }
}

struct PlayerOptionalIdentifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

/// Material `TextButton`（无最小尺寸、仅水平内边距）。
struct PlayerTextButton: View {
    let title: String
    var color: Color = PlayerPalette.white70
    var fontSize: CGFloat = 13
    var weight: Font.Weight = .medium
    var horizontalPadding: CGFloat = 8
    var verticalPadding: CGFloat = 8
    var identifier: String?
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .filmlyText(size: fontSize, weight: weight, kerning: 0.1)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(Capsule().fill(Color.white.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .onHover { hovering = $0 }
        .modifier(PlayerOptionalIdentifier(identifier: identifier))
    }
}

// MARK: - 磨砂浮层底板

extension View {
    /// `BackdropFilter` 模糊 + 半透明深色底 + 细描边。
    func playerGlass(radius: CGFloat, tintOpacity: Double, borderOpacity: Double = 0.14) -> some View {
        background(
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(PlayerPalette.card.opacity(tintOpacity))
            }
            .environment(\.colorScheme, .dark)
        )
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(PlayerHairlineBorder(radius: radius, color: Color.white.opacity(borderOpacity)))
    }

    /// 1pt 细描边（见 `PlayerHairlineBorder`）。
    func playerBorder(radius: CGFloat, color: Color) -> some View {
        overlay(PlayerHairlineBorder(radius: radius, color: color))
    }
}

/// 1pt 圆角描边。圆角不小于半高时按胶囊绘制，并用「内缩半个线宽 + stroke」代替 `strokeBorder`：
/// 后者在这种退化圆角 / 非整数像素位置上会在两端画出多余的竖线。
struct PlayerHairlineBorder: View {
    let radius: CGFloat
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let effective = min(radius, geo.size.height / 2, geo.size.width / 2)
            if effective >= min(geo.size.height, geo.size.width) / 2 - 0.25 {
                Capsule(style: .circular).inset(by: 0.5).stroke(color, lineWidth: 1)
            } else {
                RoundedRectangle(cornerRadius: effective, style: .continuous).inset(by: 0.5).stroke(color, lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 滑块

/// 按主流播放器（YouTube / B站 / Infuse）手感自绘的高响应进度滑块：
/// - 52pt 级大垂直触控热区 + `.highPriorityGesture` 独占捕获；
/// - 按住/拖动瞬间轨道与圆点平滑放大、触发轻触感、悬浮预览气泡；
/// - 支持高对比三级轨道（未缓冲底轨 / 已缓冲缓存轨 / 已播放轨）。
struct PlayerSlider: View {
    let value: Double
    var secondaryValue: Double?
    var range: ClosedRange<Double> = 0...1
    var trackHeight: CGFloat = 3.5
    var thumbRadius: CGFloat = 6.0
    /// 轨道两端的留白（等于 Material 滑块的 overlay 半径）。
    var overlayRadius: CGFloat = 14
    var height: CGFloat = 44
    var activeColor: Color = .white
    var secondaryColor: Color = PlayerPalette.bufferTrack
    var inactiveColor: Color = PlayerPalette.trackBg
    var thumbColor: Color = .white
    var accessibilityName = "滑块"
    var accessibilityText: String?
    var previewLabel: ((Double) -> String)? = nil
    var onEditingBegan: () -> Void = {}
    let onChanged: (Double) -> Void
    var onEditingEnded: (Double) -> Void = { _ in }

    @State private var isDragging = false
    @State private var hovering = false
    @State private var dragValue: Double?

    private func fraction(_ raw: Double) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return CGFloat(min(1, max(0, (raw - range.lowerBound) / span)))
    }

    private func value(at x: CGFloat, width: CGFloat) -> Double {
        let usable = max(1, width - overlayRadius * 2)
        let ratio = Double(min(1, max(0, (x - overlayRadius) / usable)))
        return range.lowerBound + ratio * (range.upperBound - range.lowerBound)
    }

    var body: some View {
        GeometryReader { geo in
            let currentDisplayValue = isDragging ? (dragValue ?? value) : value
            let usable = max(1, geo.size.width - overlayRadius * 2)
            let activeWidth = usable * fraction(currentDisplayValue)
            let midY = geo.size.height / 2
            let currentTrackHeight: CGFloat = isDragging ? max(trackHeight * 2.0, 8.0) : trackHeight
            let currentThumbRadius: CGFloat = isDragging ? max(thumbRadius * 1.5, 10.0) : thumbRadius
            let thumbX = overlayRadius + activeWidth

            ZStack(alignment: .topLeading) {
                Capsule()
                    .fill(inactiveColor)
                    .frame(width: usable, height: currentTrackHeight)
                    .offset(x: overlayRadius, y: midY - currentTrackHeight / 2)
                if let secondaryValue {
                    Capsule()
                        .fill(secondaryColor)
                        .frame(width: usable * fraction(secondaryValue), height: currentTrackHeight)
                        .offset(x: overlayRadius, y: midY - currentTrackHeight / 2)
                }
                Capsule()
                    .fill(activeColor)
                    .frame(width: activeWidth, height: currentTrackHeight)
                    .offset(x: overlayRadius, y: midY - currentTrackHeight / 2)
                if isDragging || hovering {
                    Circle()
                        .fill(activeColor.opacity(isDragging ? 0.26 : 0.14))
                        .frame(width: (overlayRadius + 3) * 2, height: (overlayRadius + 3) * 2)
                        .offset(x: thumbX - (overlayRadius + 3), y: midY - (overlayRadius + 3))
                }
                Circle()
                    .fill(thumbColor)
                    .frame(width: currentThumbRadius * 2, height: currentThumbRadius * 2)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 0.8)
                    .offset(x: thumbX - currentThumbRadius, y: midY - currentThumbRadius)

                if isDragging, let previewLabel {
                    let clampedX = min(max(44, thumbX), max(44, geo.size.width - 44))
                    Text(previewLabel(currentDisplayValue))
                        .filmlyText(size: 12, weight: .bold)
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .playerGlass(radius: 10, tintOpacity: 0.9, borderOpacity: 0.22)
                        .position(x: clampedX, y: midY - 34)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isDragging)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let nextVal = value(at: drag.location.x, width: geo.size.width)
                        if !isDragging {
                            isDragging = true
                            PlayerPlatform.lightImpactHaptic()
                            onEditingBegan()
                        }
                        dragValue = nextVal
                        onChanged(nextVal)
                    }
                    .onEnded { drag in
                        let finalVal = value(at: drag.location.x, width: geo.size.width)
                        isDragging = false
                        dragValue = nil
                        onEditingEnded(finalVal)
                    }
            )
            .onHover { hovering = $0 }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(accessibilityText ?? "\(Int((fraction(value) * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 20
            let next = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? step : -step)))
            onEditingBegan()
            onChanged(next)
            onEditingEnded(next)
        }
    }
}

/// UI 测试用的播放状态探针（仅在带 `--player-probe` 启动参数时出现）。
struct PlayerDebugProbe: View {
    let model: PlayerSessionModel

    var body: some View {
        Color.clear
            .frame(width: 2, height: 2)
            .accessibilityElement()
            .accessibilityIdentifier("player_debug_state")
            .accessibilityLabel("player state")
            .accessibilityValue(model.debugStateDescription)
            .allowsHitTesting(false)
    }
}

// MARK: - 细线进度条 / 加载环

struct PlayerLinearProgress: View {
    let value: Double
    let height: CGFloat
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(PlayerPalette.white24)
                Rectangle().fill(color).frame(width: geo.size.width * CGFloat(min(1, max(0, value))))
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

/// Material `CircularProgressIndicator`（不确定进度）。
struct PlayerSpinner: View {
    var size: CGFloat = 34
    var lineWidth: CGFloat = 2.8
    var color: Color = .white
    var trackColor: Color = PlayerPalette.white24

    @State private var spinning = false

    var body: some View {
        ZStack {
            Circle().stroke(trackColor, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
        }
        .frame(width: size, height: size)
        .onAppear { spinning = true }
        .accessibilityLabel("加载中")
    }
}

// MARK: - Material 3 ChoiceChip（紧凑）

struct PlayerChoiceChip: View {
    let title: String
    let selected: Bool
    var selectedColor: Color = PlayerPalette.white24
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text(title)
                    .filmlyText(size: 12, weight: .medium, kerning: 0.1)
                    .foregroundStyle(selected ? Color.white : PlayerPalette.white70)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? selectedColor : PlayerPalette.white10))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
    }
}

// MARK: - 流式换行布局（Flutter `Wrap`）

struct PlayerWrapLayout: Layout {
    var spacing: CGFloat = 6
    var runSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + runSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + runSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - macOS：键盘与窗口拖拽

#if os(macOS)

/// 播放器键盘快捷键（对应 Flutter `_handleKey`）。只处理不带 ⌘ / ⌃ 的按键，其余交还给壳层的快捷键表。
@MainActor
final class PlayerKeyMonitor {
    private var monitor: Any?
    private weak var model: PlayerSessionModel?

    func install(model: PlayerSessionModel) {
        self.model = model
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        model = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let model,
              let window = event.window,
              window === PlayerWindowRegistry.shared.window,
              window.attachedSheet == nil else { return false }
        // 付费墙等上层浮层打开时不拦截。
        guard !model.appState.showAiProPaywall else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let escape: UInt16 = 53

        // 伴看面板：只响应 Esc，其余按键留给输入框。
        if model.companionRequest != nil {
            if event.keyCode == escape, flags.isEmpty, !((window.firstResponder as? NSTextView)?.hasMarkedText() ?? false) {
                model.dismissCompanion()
                return true
            }
            return false
        }
        if window.firstResponder is NSTextView { return false }
        if flags.contains(.command) || flags.contains(.control) { return false }

        switch event.keyCode {
        case 49: // 空格
            model.togglePlay()
        case 123: // ←
            model.skip(deltaMs: -PlayerSessionModel.skipStepMs)
        case 124: // →
            model.skip(deltaMs: PlayerSessionModel.skipStepMs)
        case 126: // ↑
            model.setVolume(model.volume + 10)
            model.showControls()
        case 125: // ↓
            model.setVolume(model.volume - 10)
            model.showControls()
        case 103: // F11
            model.toggleFullScreen()
        case 36, 76: // ⌥↵
            guard flags == [.option] else { return false }
            model.toggleFullScreen()
        case escape:
            if model.speedPopoverVisible {
                model.dismissSpeedPopover()
            } else if model.anySidePanelOpen {
                model.closeAllSidePanels()
            } else if PlayerWindowActions.isFullScreen {
                // 独立播放窗处于全屏时，Esc 优先退出全屏而不直接关闭播放器。
                PlayerWindowActions.exitFullScreenIfNeeded()
            } else {
                Task { await model.handleBack() }
            }
        default:
            guard flags.isEmpty || flags == [.shift] else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f":
                model.toggleFullScreen()
            case "m":
                model.toggleMute()
            case "n":
                if model.hasNextEpisode { Task { await model.playAdjacentEpisode(1) } }
            case "p":
                if model.hasPrevEpisode { Task { await model.playAdjacentEpisode(-1) } }
            case "[":
                model.nudgeRate(-PlayerFormatting.rateStep)
            case "]":
                model.nudgeRate(PlayerFormatting.rateStep)
            default:
                return false
            }
        }
        return true
    }
}

/// 标题栏整行的窗口拖拽区（Flutter `DragToMoveArea`）：拖动移动窗口，双击缩放，单击则回调（切换控制层）。
struct PlayerWindowDragArea: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        nsView.onClick = onClick
    }

    final class DragView: NSView {
        var onClick: (() -> Void)?
        private var downEvent: NSEvent?
        private var didDrag = false

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                downEvent = nil
                window?.zoom(nil)
                return
            }
            downEvent = event
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let downEvent, !didDrag else { return }
            didDrag = true
            window?.performDrag(with: downEvent)
        }

        override func mouseUp(with event: NSEvent) {
            defer { downEvent = nil }
            guard downEvent != nil, !didDrag, event.clickCount == 1 else { return }
            onClick?()
        }
    }
}

#endif
