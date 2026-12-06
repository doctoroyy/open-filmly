import OpenFilmlyCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// 资源库相关页面共用的界面构件。
//
// 这些是 Flutter 设计组件（`lib/design/components/*.dart`、`lib/widgets/filmly_design.dart`）
// 的逐项移植，数值全部照抄；之所以不直接用 `Design/FilmlyComponents.swift`，是因为那边的
// 组件缺少加载态 / 禁用态 / 悬停态 / 自定义高度等参数。类型统一加 `Sources` 前缀避免撞名。

// MARK: - 度量与平台

enum SourcesMetrics {
    /// `FilmlyMetrics.pageHorizontalPadding`
    static func pageHorizontalPadding(_ isMobile: Bool) -> CGFloat { isMobile ? 16 : 28 }

    /// `FilmlyMetrics.bottomScrollClearance`：原生 TabView 已注入底部安全区。
    static func bottomScrollClearance(_ isMobile: Bool) -> CGFloat { isMobile ? 28 : 36 }

    /// `PlatformCapabilities.isIOS`
    static var isIOS: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }
}

@MainActor
enum SourcesHaptics {
    /// `HapticFeedback.lightImpact()`
    static func light() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    /// `HapticFeedback.selectionClick()`
    static func selection() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

@MainActor
enum SourcesClipboard {
    static func string() -> String? {
        #if os(iOS)
        return UIPasteboard.general.string
        #else
        return NSPasteboard.general.string(forType: .string)
        #endif
    }
}

extension View {
    /// `FilmlyThemeTokens.cardShadow`
    func sourcesCardShadow(_ t: FilmlyThemeTokens) -> some View {
        shadow(
            color: t.isDark ? Color(argb: 0x3D00_0000) : Color(argb: 0x0D1A_1714),
            radius: t.isDark ? 8 : 6,
            x: 0,
            y: t.isDark ? 6 : 3
        )
    }

    /// `FilmlyThemeTokens.floatingShadow`
    func sourcesFloatingShadow(_ t: FilmlyThemeTokens) -> some View {
        shadow(
            color: t.isDark ? Color(argb: 0x6600_0000) : Color(argb: 0x281A_1714),
            radius: t.isDark ? 14 : 12,
            x: 0,
            y: 10
        )
    }

    /// 可点击元素在桌面端显示手型指针（`SystemMouseCursors.click`）。
    @ViewBuilder
    func sourcesPointerCursor(_ enabled: Bool = true) -> some View {
        #if os(macOS)
        onHover { inside in
            guard enabled else { return }
            if inside {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        #else
        self
        #endif
    }

    /// 资源库各页面的公共外壳：画布底色、隐藏系统导航栏（页面自绘页头）。
    func sourcesPageChrome(_ t: FilmlyThemeTokens) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(t.canvas.ignoresSafeArea())
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .scrollDismissesKeyboard(.interactively)
            #endif
    }
}

// MARK: - 文本

/// 带 Flutter 行盒语义的文本。
///
/// Flutter 版所有 `Text` 都继承 Material 3 的 `bodyMedium`：字距 0.25、行高 1.43 倍字号
///（除非样式里显式写了 `letterSpacing` / `height`）。列表行、卡片的高度都是由这个行盒撑出来的，
/// 所以这里按同样的规则给文本一个确定的行高，而不是用系统字体的自然行高。
struct SourcesText: View {
    private let text: String
    private let size: CGFloat
    private let weight: Font.Weight
    private let color: Color
    private let tracking: CGFloat
    private let height: CGFloat
    private let lines: Int?
    private let alignment: TextAlignment

    /// - Parameters:
    ///   - tracking: Flutter `letterSpacing`，未显式指定时为 0.25。
    ///   - height: Flutter `height`（行高倍数），未显式指定时为 1.43。
    ///   - lines: 最大行数；`nil` 表示自动换行不限行数。
    init(
        _ text: String,
        size: CGFloat,
        weight: Font.Weight = .regular,
        color: Color,
        tracking: CGFloat = 0.25,
        height: CGFloat = 1.43,
        lines: Int? = 1,
        alignment: TextAlignment = .leading
    ) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
        self.tracking = tracking
        self.height = height
        self.lines = lines
        self.alignment = alignment
    }

    var body: some View {
        let lineHeight = size * height
        let label = Text(text)
            .font(.system(size: size, weight: weight))
            .tracking(tracking)
            .foregroundStyle(color)
        if lines == 1 {
            label
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(height: lineHeight)
        } else {
            // 系统字体的自然行高约为字号的 1.2 倍，差额一半补在段前段后、其余作为行间距。
            let extra = max(0, lineHeight - size * 1.2)
            label
                .lineLimit(lines)
                .multilineTextAlignment(alignment)
                .lineSpacing(extra)
                .padding(.vertical, extra / 2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 图标

/// 用 SF Symbol 还原一个 Material 图标：`size` 是 Flutter `Icon(size:)` 的逻辑像素，
/// 图标占位框保持这个尺寸，字形按比例缩到与 Material 字形的视觉大小接近。
struct SourcesIcon: View {
    let name: String
    let size: CGFloat
    var weight: Font.Weight = .medium

    /// Material 字形在 24 网格里留了约 2pt 的安全边距，SF Symbol 的字形则更接近撑满字号。
    private var glyphScale: CGFloat {
        switch name {
        case "chevron.left", "chevron.right": return 0.60
        case "plus", "xmark", "checkmark", "arrow.up", "arrow.clockwise", "ellipsis": return 0.70
        default: return 0.76
        }
    }

    var body: some View {
        Group {
            if name == SourcesIcon.linkOff {
                // SF Symbols 没有与 Material `link_off` 对应的字形，用「链接 + 斜杠」合成。
                Image(systemName: "link")
                    .font(.system(size: size * 0.76, weight: weight))
                    .overlay(
                        Capsule()
                            .frame(width: size * 1.02, height: max(1.4, size * 0.09))
                            .rotationEffect(.degrees(45))
                    )
            } else if name == SourcesIcon.folderCopy {
                // Material `folder_copy_rounded`：文件夹 + 左下角的 L 形叠层描边（按 24 网格原样绘制）。
                let k = size / 24
                ZStack {
                    SourcesFolderCopyBody().fill()
                    SourcesFolderCopyStack()
                        .stroke(style: StrokeStyle(lineWidth: 2 * k, lineCap: .round, lineJoin: .round))
                }
            } else if name == SourcesIcon.storage {
                // Material `storage_rounded`：三条带指示点的横条。
                let k = size / 24
                VStack(spacing: 2 * k) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 1.4 * k)
                            .frame(width: 20 * k, height: 4 * k)
                            .overlay(alignment: .leading) {
                                Circle()
                                    .fill(Color.black)
                                    .frame(width: 2 * k, height: 2 * k)
                                    .padding(.leading, 2 * k)
                                    .blendMode(.destinationOut)
                            }
                    }
                }
                .compositingGroup()
            } else if name == SourcesIcon.videoFile {
                // Material `video_file_rounded`：文档 + 镂空的摄像机字形。
                Image(systemName: "doc.fill")
                    .font(.system(size: size * 0.80, weight: .regular))
                    .overlay {
                        Image(systemName: "video.fill")
                            .font(.system(size: size * 0.30, weight: .bold))
                            .foregroundStyle(Color.black)
                            .offset(y: size * 0.12)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
            } else {
                Image(systemName: name)
                    .font(.system(size: size * glyphScale, weight: weight))
            }
        }
        .frame(width: size, height: size)
    }

    nonisolated static let linkOff = "sources.link.off"
    nonisolated static let folderCopy = "sources.folder.copy"
    nonisolated static let storage = "sources.storage"
    nonisolated static let videoFile = "sources.video.file"
}

/// `folder_copy_rounded` 的文件夹主体（24 网格：x 5…23，y 2…17）。
private struct SourcesFolderCopyBody: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * k, y: rect.minY + y * k)
        }
        var path = Path()
        path.move(to: p(7, 2))
        path.addLine(to: p(11.6, 2))
        path.addLine(to: p(13.6, 4))
        path.addLine(to: p(21, 4))
        path.addQuadCurve(to: p(23, 6), control: p(23, 4))
        path.addLine(to: p(23, 15))
        path.addQuadCurve(to: p(21, 17), control: p(23, 17))
        path.addLine(to: p(7, 17))
        path.addQuadCurve(to: p(5, 15), control: p(5, 17))
        path.addLine(to: p(5, 4))
        path.addQuadCurve(to: p(7, 2), control: p(5, 2))
        path.closeSubpath()
        return path
    }
}

/// `folder_copy_rounded` 左下角的 L 形叠层。
private struct SourcesFolderCopyStack: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * k, y: rect.minY + y * k)
        }
        var path = Path()
        path.move(to: p(2, 7))
        path.addLine(to: p(2, 18.5))
        path.addQuadCurve(to: p(3.5, 20), control: p(2, 20))
        path.addLine(to: p(19, 20))
        return path
    }
}

// MARK: - 加载指示

/// Material `CircularProgressIndicator` 的不定进度圆环。
struct SourcesSpinner: View {
    let size: CGFloat
    let lineWidth: CGFloat
    let color: Color

    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0.0, to: 0.72)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            .padding(lineWidth / 2)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
    }
}

/// `FilmlyLoadingIndicator`：iOS 用系统菊花（半径 12），其余平台用品牌强调色细线圆环。
struct SourcesLoadingIndicator: View {
    @Environment(\.filmlyTokens) private var t

    var body: some View {
        #if os(iOS)
        ProgressView()
            .progressViewStyle(.circular)
            .tint(t.textSecondary)
            .scaleEffect(1.2)
            .frame(width: 24, height: 24)
        #else
        SourcesSpinner(size: 24, lineWidth: 2.5, color: t.accent)
        #endif
    }
}

// MARK: - 按压反馈

/// `FilmlyTapScale`：按下时缩放到 `pressedScale`，120ms easeOutCubic。
struct SourcesTapScaleStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.12), value: configuration.isPressed)
    }
}

/// 只把按压状态同步给外部绑定，缩放由外层统一处理（用于内部还嵌着独立可点控件的卡片）。
struct SourcesPressTrackingStyle: ButtonStyle {
    @Binding var pressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, isPressed in
                pressed = isPressed
            }
    }
}

// MARK: - 按钮

enum SourcesButtonVariant {
    case primary, accent, secondary, ghost, danger
}

/// `FilmlyButton`：高 44、圆角 12、水平内边距 18，图标 18 + 间距 8，文字 14/w600。
/// `action == nil` 或 `loading` 时为禁用态。
struct SourcesButton: View {
    @Environment(\.filmlyTokens) private var t

    private let label: String
    private let icon: String?
    private let variant: SourcesButtonVariant
    private let loading: Bool
    private let expanded: Bool
    private let height: CGFloat
    private let horizontalPadding: CGFloat
    private let action: (() -> Void)?

    @State private var hovered = false

    init(
        _ label: String,
        icon: String? = nil,
        variant: SourcesButtonVariant = .secondary,
        loading: Bool = false,
        expanded: Bool = false,
        height: CGFloat = 44,
        horizontalPadding: CGFloat = 18,
        action: (() -> Void)?
    ) {
        self.label = label
        self.icon = icon
        self.variant = variant
        self.loading = loading
        self.expanded = expanded
        self.height = height
        self.horizontalPadding = horizontalPadding
        self.action = action
    }

    private var enabled: Bool { action != nil && !loading }

    private var background: Color {
        switch variant {
        case .primary:
            return enabled ? (hovered ? t.primary.opacity(0.88) : t.primary) : t.surface3
        case .accent:
            return enabled ? (hovered ? t.accent.opacity(0.88) : t.accent) : t.surface3
        case .secondary:
            return hovered && enabled ? t.surface3 : t.surface2
        case .ghost:
            return hovered && enabled ? t.surface2 : .clear
        case .danger:
            return enabled ? (hovered ? t.dangerSoft.opacity(0.3) : t.dangerSoft) : t.surface3
        }
    }

    private var foreground: Color {
        switch variant {
        case .primary: return enabled ? t.onPrimary : t.textMuted
        case .accent: return enabled ? t.onAccent : t.textMuted
        case .secondary: return enabled ? t.textPrimary : t.textMuted
        case .ghost: return enabled ? t.textSecondary : t.textMuted
        case .danger: return enabled ? t.danger : t.textMuted
        }
    }

    private var border: Color? {
        switch variant {
        case .secondary: return t.borderSubtle
        case .danger: return t.danger.opacity(0.35)
        default: return nil
        }
    }

    var body: some View {
        Button {
            SourcesHaptics.light()
            action?()
        } label: {
            HStack(spacing: 8) {
                if loading {
                    SourcesSpinner(size: 16, lineWidth: 2, color: foreground)
                } else if let icon {
                    SourcesIcon(name: icon, size: 18)
                        .foregroundStyle(foreground)
                }
                Text(label)
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .allowsTightening(true)
                    .foregroundStyle(foreground)
            }
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: expanded ? .infinity : nil)
            .frame(height: height)
            .fixedSize(horizontal: !expanded, vertical: false)
            .background(RoundedRectangle(cornerRadius: 12).fill(background))
            .overlay {
                if let border {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(border, lineWidth: FilmlyThemeTokens.borderWidth)
                }
            }
            .animation(.easeInOut(duration: 0.16), value: hovered)
            .animation(.easeInOut(duration: 0.16), value: enabled)
        }
        .buttonStyle(SourcesTapScaleStyle(pressedScale: 0.97))
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .sourcesPointerCursor(enabled)
    }
}

/// `FilmlyCircleButton`：单色工具圆形 / 圆角按钮。移动端为正圆，桌面端为圆角 11 的方形。
struct SourcesCircleButton: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let icon: String
    var size: CGFloat = 38
    var iconSize: CGFloat = 19
    /// nil 时跟随布局：移动端正圆、桌面端圆角方形。
    var circle: Bool?
    var accent = false
    let action: (() -> Void)?

    @State private var hovered = false

    var body: some View {
        let enabled = action != nil
        let isCircle = circle ?? !appState.usesSidebarLayout
        let shape = RoundedRectangle(cornerRadius: isCircle ? size / 2 : 11)
        let background = accent ? t.accentSoft : (hovered && enabled ? t.surface3 : t.surface1)
        let foreground = accent ? t.accent : (enabled ? t.textPrimary : t.textMuted)

        Button {
            SourcesHaptics.light()
            action?()
        } label: {
            SourcesIcon(name: icon, size: iconSize)
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .background(
                    ZStack {
                        // accentSoft 是半透明色，先垫一层画布色，阴影才不会透出来。
                        shape.fill(t.canvas).sourcesCardShadow(t)
                        shape.fill(background)
                    }
                )
                .overlay(
                    shape.strokeBorder(
                        accent ? t.accent.opacity(0.35) : t.borderSubtle,
                        lineWidth: FilmlyThemeTokens.borderWidth
                    )
                )
                .animation(.easeInOut(duration: 0.16), value: hovered)
        }
        .buttonStyle(SourcesTapScaleStyle(pressedScale: 0.92))
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .sourcesPointerCursor(enabled)
    }
}

// MARK: - 表面容器

/// `FilmlyCard`：圆角表面卡片，极细描边 + 轻柔浮影；`glowAccent` 为强调色微渐变版本。
struct SourcesCard<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let radius: CGFloat
    private let padding: EdgeInsets
    private let color: Color?
    private let glowAccent: Bool
    private let content: Content

    init(
        radius: CGFloat = 16,
        padding: EdgeInsets = EdgeInsets(),
        color: Color? = nil,
        glowAccent: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.color = color
        self.glowAccent = glowAccent
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    shape.fill(color ?? t.surface1).sourcesCardShadow(t)
                    if glowAccent {
                        shape.fill(
                            LinearGradient(
                                colors: [t.accent.opacity(t.isDark ? 0.14 : 0.08), t.accent.opacity(0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            )
            .overlay(
                shape.strokeBorder(
                    glowAccent ? t.accent.opacity(t.isDark ? 0.28 : 0.18) : t.borderSubtle,
                    lineWidth: FilmlyThemeTokens.borderWidth
                )
            )
    }
}

/// `FilmlySectionHeader`：低饱和索引小标题。
struct SourcesSectionHeader: View {
    @Environment(\.filmlyTokens) private var t
    let title: String

    var body: some View {
        SourcesText(title, size: 12, weight: .semibold, color: t.textMuted, tracking: 0.35)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
    }
}

/// `FilmlySection`：分组容器，子项之间自动插入 0.5px 语义分隔线。
struct SourcesGroupSection<Item, Row: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let items: [Item]
    private let radius: CGFloat
    private let dividerIndent: CGFloat
    private let row: (Item) -> Row

    init(
        _ items: [Item],
        radius: CGFloat = 16,
        dividerIndent: CGFloat = 58,
        @ViewBuilder row: @escaping (Item) -> Row
    ) {
        self.items = items
        self.radius = radius
        self.dividerIndent = dividerIndent
        self.row = row
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(t.divider)
                        .frame(height: 0.5)
                        .padding(.leading, dividerIndent)
                        .frame(height: 1)
                }
                row(item)
            }
        }
        .frame(maxWidth: .infinity)
        .background(t.surface1)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay(
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
    }
}

/// Material `InkWell` 行：整行可点，悬停 / 按下时有淡淡的底色反馈。
struct SourcesInkRow<Label: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let action: (() -> Void)?
    private let label: Label

    @State private var hovered = false

    init(action: (() -> Void)?, @ViewBuilder label: () -> Label) {
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button {
            action?()
        } label: {
            label.frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(InkStyle(tint: t.surface2, hovered: hovered && action != nil))
        .disabled(action == nil)
        .onHover { hovered = $0 }
        .sourcesPointerCursor(action != nil)
    }

    private struct InkStyle: ButtonStyle {
        let tint: Color
        let hovered: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                // 主题：`hoverColor = surface2 @ 0.55`；Flutter 关掉了水波纹，按下时沿用同一层淡底色作触感反馈。
                .background(tint.opacity(configuration.isPressed || hovered ? 0.55 : 0))
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
        }
    }
}

/// 图标托盘：单色圆角底板 + 居中图标。
struct SourcesIconPlate: View {
    @Environment(\.filmlyTokens) private var t

    let icon: String
    var size: CGFloat = 36
    var radius: CGFloat = 10
    var iconSize: CGFloat = 19
    var accent = false
    var bordered = false

    var body: some View {
        SourcesIcon(name: icon, size: iconSize)
            .foregroundStyle(accent ? t.iconPlateAccentFg : t.iconPlateFg)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: radius)
                    .fill(accent ? t.iconPlateAccentBg : t.iconPlateBg)
            )
            .overlay {
                if bordered {
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                }
            }
    }
}

/// `FilmlyBadge(accent: true)`：强调色小徽标。
struct SourcesAccentBadge: View {
    @Environment(\.filmlyTokens) private var t
    let label: String

    var body: some View {
        SourcesText(label, size: 10.5, weight: .bold, color: t.accent, tracking: 0.4)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(t.accentSoft))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(t.accent.opacity(0.30), lineWidth: FilmlyThemeTokens.borderWidth)
            )
    }
}

// MARK: - 页头

/// `FilmlyPageHeader`：返回圆键 + 26/w800 大标题 + 12.5 副标题 + 右侧操作。
struct SourcesPageHeader<Trailing: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String
    private let subtitle: String
    private let backIdentifier: String
    private let onBack: (() -> Void)?
    private let trailing: Trailing

    init(
        title: String,
        subtitle: String = "",
        backIdentifier: String = "sources_page_back_button",
        onBack: (() -> Void)?,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.backIdentifier = backIdentifier
        self.onBack = onBack
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let onBack {
                SourcesCircleButton(icon: "chevron.left", size: 38, iconSize: 22, action: onBack)
                    .accessibilityIdentifier(backIdentifier)
                    .accessibilityLabel("返回")
            }
            VStack(alignment: .leading, spacing: 4) {
                SourcesText(title, size: 26, weight: .heavy, color: t.textPrimary, tracking: -0.7, height: 1.12)
                if !subtitle.isEmpty {
                    SourcesText(subtitle, size: 12.5, color: t.textSecondary, height: 1.35, lines: nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}

extension SourcesPageHeader where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String = "",
        backIdentifier: String = "sources_page_back_button",
        onBack: (() -> Void)?
    ) {
        self.init(title: title, subtitle: subtitle, backIdentifier: backIdentifier, onBack: onBack) {
            EmptyView()
        }
    }
}

// MARK: - 输入框

enum SourcesFieldKind {
    case plain
    /// 主机 / 地址 / 用户名：关闭首字母大写与自动纠错。
    case identifier
    case url
    case number
}

/// 输入框本体：统一处理占位文字、明文 / 密文切换与键盘特性。
struct SourcesTextInput: View {
    @Environment(\.filmlyTokens) private var t

    @Binding var text: String
    let hint: String
    var fontSize: CGFloat = 15
    var hintFontSize: CGFloat = 15
    /// 输入行的行高倍数：Material 3 `bodyLarge` 为 1.5，`FilmlyTextField` 显式指定 1.4。
    var lineHeight: CGFloat = 1.5
    var obscured = false
    var kind: SourcesFieldKind = .plain
    var identifier: String?
    var onSubmit: (() -> Void)?

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(hint)
                    .font(.system(size: hintFontSize))
                    .tracking(0.5)
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            field
                .textFieldStyle(.plain)
                .font(.system(size: fontSize))
                // 输入文字继承 Material 3 `bodyLarge` 的字距 0.5。
                .tracking(0.5)
                .foregroundStyle(t.textPrimary)
                .tint(t.accent)
                .onSubmit { onSubmit?() }
                .accessibilityIdentifier(identifier ?? "")
                #if os(iOS)
                .textInputAutocapitalization(kind == .plain ? .sentences : .never)
                .autocorrectionDisabled(kind != .plain || obscured)
                .keyboardType(keyboardType)
                #endif
        }
        .frame(height: fontSize * lineHeight)
    }

    @ViewBuilder
    private var field: some View {
        if obscured {
            SecureField("", text: $text)
        } else {
            TextField("", text: $text)
        }
    }

    #if os(iOS)
    private var keyboardType: UIKeyboardType {
        switch kind {
        case .plain, .identifier: return .default
        case .url: return .URL
        case .number: return .numberPad
        }
    }
    #endif
}

/// 密码明文 / 密文切换按钮（Material `IconButton` + visibility 图标，19pt）。
struct SourcesObscureToggle: View {
    @Environment(\.filmlyTokens) private var t
    @Binding var obscured: Bool
    var hitSize: CGFloat = 40

    var body: some View {
        Button {
            obscured.toggle()
        } label: {
            SourcesIcon(name: obscured ? "eye.slash" : "eye", size: 19, weight: .regular)
                .foregroundStyle(t.textMuted)
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(obscured ? "显示密码" : "隐藏密码")
    }
}

/// 内嵌式输入框（无描边、surface2 底纹），标题在输入框上方。
///
/// - `.compact`：`FilmlyTextField`（WebDAV / Emby 页）——标题 12.5/w600、间距 6、圆角 12、字号 14；
/// - `.regular`：SMB 页的 `_field`——标题 13/w500、间距 8、圆角 13、字号 15。
struct SourcesInsetField: View {
    enum Style {
        case compact, regular
    }

    @Environment(\.filmlyTokens) private var t

    let label: String
    @Binding var text: String
    let hint: String
    var style: Style = .compact
    var kind: SourcesFieldKind = .identifier
    /// 非 nil 时是密码框，并显示明文切换按钮。
    var obscured: Binding<Bool>?
    var identifier: String?
    var onSubmit: (() -> Void)?

    @FocusState private var focused: Bool

    var body: some View {
        let regular = style == .regular
        VStack(alignment: .leading, spacing: regular ? 8 : 6) {
            if !label.isEmpty {
                SourcesText(
                    label,
                    size: regular ? 13 : 12.5,
                    weight: regular ? .medium : .semibold,
                    color: t.textSecondary
                )
            }
            HStack(spacing: 0) {
                SourcesTextInput(
                    text: $text,
                    hint: hint,
                    fontSize: regular ? 15 : 14,
                    hintFontSize: regular ? 15 : 13.5,
                    lineHeight: regular ? 1.5 : 1.4,
                    obscured: obscured?.wrappedValue ?? false,
                    kind: kind,
                    identifier: identifier,
                    onSubmit: onSubmit
                )
                .focused($focused)
                .padding(.vertical, 11)
                if let obscured {
                    SourcesObscureToggle(obscured: obscured, hitSize: 36)
                        .padding(.vertical, -6)
                }
            }
            .padding(.horizontal, regular ? 14 : 13)
            .padding(.vertical, regular ? 2 : 3)
            .background(RoundedRectangle(cornerRadius: regular ? 13 : 12).fill(t.surface2))
            // 点输入框的任意位置（含内边距）都能聚焦。
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
        }
    }
}

/// 顶边在标题处留缺口的圆角描边（Material `OutlineInputBorder` + 常驻浮动标题）。
struct SourcesGapOutline: Shape {
    var radius: CGFloat
    var gapStart: CGFloat
    var gapWidth: CGFloat
    var inset: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let cr = min(radius, min(r.width, r.height) / 2)
        guard gapWidth > 0 else {
            return Path(roundedRect: r, cornerRadius: cr)
        }
        let start = max(r.minX + cr, r.minX + gapStart)
        let end = min(r.maxX - cr, start + gapWidth)

        var path = Path()
        path.move(to: CGPoint(x: end, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - cr, y: r.minY))
        path.addArc(
            center: CGPoint(x: r.maxX - cr, y: r.minY + cr),
            radius: cr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false
        )
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
        path.addArc(
            center: CGPoint(x: r.maxX - cr, y: r.maxY - cr),
            radius: cr, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false
        )
        path.addLine(to: CGPoint(x: r.minX + cr, y: r.maxY))
        path.addArc(
            center: CGPoint(x: r.minX + cr, y: r.maxY - cr),
            radius: cr, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false
        )
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + cr))
        path.addArc(
            center: CGPoint(x: r.minX + cr, y: r.minY + cr),
            radius: cr, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false
        )
        path.addLine(to: CGPoint(x: start, y: r.minY))
        return path
    }
}

private struct SourcesLabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 描边式输入框外框：surface2 填充、圆角 13、标题常驻浮在顶边缺口处，聚焦时描边变强调色。
/// 对应 `resource_source_pages.dart` 里 `_ResourceField` / `_inputDecoration` 的 `InputDecoration`。
struct SourcesOutlinedBox<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let label: String
    private let focused: Bool
    private let trailingInset: CGFloat
    private let content: Content

    @State private var labelWidth: CGFloat = 0

    init(label: String, focused: Bool, trailingInset: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.label = label
        self.focused = focused
        self.trailingInset = trailingInset
        self.content = content()
    }

    var body: some View {
        let lineWidth: CGFloat = focused ? 1.2 : FilmlyThemeTokens.borderWidth
        content
            .padding(EdgeInsets(top: 19, leading: 14, bottom: 12, trailing: trailingInset))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 13).fill(t.surface2))
            .overlay(
                SourcesGapOutline(
                    radius: 13,
                    gapStart: 14 - 4,
                    gapWidth: labelWidth > 0 ? labelWidth + 8 : 0,
                    inset: lineWidth / 2
                )
                .stroke(focused ? t.accent : t.borderSubtle, lineWidth: lineWidth)
            )
            .overlay(alignment: .topLeading) {
                // Material 浮动标题固定缩放到 75%：字号 13 × 0.75 = 9.75，字距 0.5 × 0.75。
                Text(label)
                    .font(.system(size: 9.75))
                    .tracking(0.375)
                    .foregroundStyle(t.textSecondary)
                    .fixedSize()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: SourcesLabelWidthKey.self, value: proxy.size.width)
                        }
                    )
                    .alignmentGuide(.top) { $0.height / 2 }
                    .padding(.leading, 14)
            }
            .onPreferenceChange(SourcesLabelWidthKey.self) { width in
                labelWidth = width
            }
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// `_ResourceField`：描边式文本输入框。
struct SourcesOutlinedField: View {
    let label: String
    @Binding var text: String
    let hint: String
    var kind: SourcesFieldKind = .identifier
    var obscured: Binding<Bool>?
    var identifier: String?

    @FocusState private var focused: Bool

    var body: some View {
        SourcesOutlinedBox(label: label, focused: focused, trailingInset: obscured == nil ? 14 : 4) {
            HStack(spacing: 0) {
                SourcesTextInput(
                    text: $text,
                    hint: hint,
                    obscured: obscured?.wrappedValue ?? false,
                    kind: kind,
                    identifier: identifier
                )
                .focused($focused)
                if let obscured {
                    SourcesObscureToggle(obscured: obscured, hitSize: 40)
                        .padding(.vertical, -10)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}

// MARK: - 分段选择器

/// `FilmlySegmentedControl`：surface2 底槽 + surface1 滑块，选中项 12.5/w700。
struct SourcesSegmentedControl<Value: Hashable>: View {
    @Environment(\.filmlyTokens) private var t

    let options: [(value: Value, label: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.value == selection
                Button {
                    SourcesHaptics.selection()
                    selection = option.value
                } label: {
                    SourcesText(
                        option.label,
                        size: 12.5,
                        weight: selected ? .bold : .medium,
                        color: selected ? t.textPrimary : t.textSecondary,
                        tracking: -0.1
                    )
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 9)
                                    .fill(t.surface1)
                                    .sourcesCardShadow(t)
                            }
                        }
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: 9)
                                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12).fill(t.surface2))
        .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.18), value: selection)
    }
}

// MARK: - 复选框

/// Material `Checkbox`：18×18、圆角 2；未选中 1px 描边，选中强调色填充 + 对勾。
struct SourcesCheckbox: View {
    @Environment(\.filmlyTokens) private var t

    let checked: Bool
    let hitSize: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 2)
                    .fill(checked ? t.accent : Color.clear)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .heavy))
                        .foregroundStyle(t.onAccent)
                } else {
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(t.textMuted, lineWidth: 1)
                }
            }
            .frame(width: 18, height: 18)
            .frame(width: hitSize, height: hitSize)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: checked)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityLabel(checked ? "取消选择" : "选择")
    }
}

// MARK: - 流式布局

/// Flutter `Wrap(spacing:runSpacing:)`：从左到右排列，放不下时换行。
struct SourcesFlowLayout: Layout {
    var spacing: CGFloat = 12
    var runSpacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = arrange(subviews: subviews, maxWidth: maxWidth)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + runSpacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, max(width, 0)) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
            }
            y += row.height + runSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty, needed > maxWidth {
                rows.append(current)
                current = Row()
                current.indices = [index]
                current.width = size.width
                current.height = size.height
            } else {
                current.indices.append(index)
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - 浏览器共用：条目卡片与批量导入面板

/// 文件浏览器里的一行（SMB / WebDAV 共用）：
/// 文件夹——强调色文件夹图标 + 复选框 + 右箭头；视频——影片图标 + 播放图标；其他文件半透明不可点。
struct SourcesBrowserEntryTile: View {
    enum Kind {
        case folder, video, other
    }

    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let name: String
    let kind: Kind
    var sizeText: String = ""
    var selected = false
    var identifier: String?
    let onTap: () -> Void
    var onToggleSelection: (() -> Void)?

    @State private var pressed = false

    /// Material 复选框的点击区域：移动端 48、桌面端（紧凑密度）40。
    private var checkboxSize: CGFloat { appState.usesSidebarLayout ? 40 : 48 }

    var body: some View {
        let tappable = kind != .other
        ZStack {
            Button {
                SourcesHaptics.light()
                onTap()
            } label: {
                SourcesCard(radius: 14, padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)) {
                    HStack(spacing: 0) {
                        SourcesIcon(name: iconName, size: 22)
                            .foregroundStyle(iconColor)
                        SourcesText(name, size: 14, color: t.textPrimary)
                            .padding(.leading, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if kind != .folder, !sizeText.isEmpty {
                            SourcesText(sizeText, size: 12, color: t.textMuted)
                                .padding(.trailing, 8)
                        }
                        switch kind {
                        case .folder:
                            // 复选框的占位；真正可点的复选框叠在卡片上层，避免按钮嵌套。
                            Color.clear.frame(width: checkboxSize, height: checkboxSize)
                            SourcesIcon(name: "chevron.right", size: 20)
                                .foregroundStyle(t.textSecondary)
                        case .video:
                            SourcesIcon(name: "play.circle", size: 20, weight: .regular)
                                .foregroundStyle(t.textSecondary)
                        case .other:
                            EmptyView()
                        }
                    }
                }
            }
            .buttonStyle(SourcesPressTrackingStyle(pressed: $pressed))
            .disabled(!tappable)
            .accessibilityIdentifier(identifier ?? "")
            .sourcesPointerCursor(tappable)

            if kind == .folder, let onToggleSelection {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    SourcesCheckbox(checked: selected, hitSize: checkboxSize, action: onToggleSelection)
                    Color.clear.frame(width: 20, height: 1)
                }
                .padding(.horizontal, 14)
            }
        }
        .scaleEffect(pressed ? 0.98 : 1)
        .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.12), value: pressed)
        .opacity(tappable ? 1 : 0.5)
    }

    private var iconName: String {
        switch kind {
        case .folder: return "folder.fill"
        case .video: return "movieclapper.fill"
        case .other: return "doc.fill"
        }
    }

    private var iconColor: Color {
        switch kind {
        case .folder: return t.accent
        case .video: return t.iconPlateFg
        case .other: return t.textMuted
        }
    }
}

/// 勾选了文件夹后出现的批量导入面板（`_SmbSelectionImportPanel` / `_SelectionImportPanel`）。
struct SourcesSelectionImportPanel: View {
    @Environment(\.filmlyTokens) private var t

    let count: Int
    let importing: Bool
    let onImport: () -> Void

    var body: some View {
        SourcesCard(
            radius: 16,
            padding: EdgeInsets(top: 13, leading: 16, bottom: 12, trailing: 12),
            color: t.surface2
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SourcesText("导入后可在 App 内展示和播放，但不会下载这些资源", size: 12, color: t.textSecondary, lines: nil)
                HStack(spacing: 0) {
                    SourcesText("导入至：", size: 14, weight: .semibold, color: t.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    SourcesText("媒体库 & 资源库", size: 14, weight: .semibold, color: t.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 8)
                    SourcesButton(
                        importing ? "导入中…" : "导入 \(count) 项",
                        icon: "arrow.down.to.line",
                        variant: .accent,
                        loading: importing,
                        height: 36,
                        action: importing ? nil : onImport
                    )
                    .layoutPriority(1)
                    .accessibilityIdentifier("sources_import_selected_button")
                }
            }
        }
    }
}

// MARK: - 模态层（底部操作面板 / 确认对话框）

/// 页面级模态层：半透明遮罩 + 居中对话框或贴底浮层，点击遮罩关闭。
/// 对应 Flutter 的 `showModalBottomSheet` / `showDialog`（遮罩为 `Colors.black54`）。
///
/// iOS 上用透明的 `fullScreenCover` 承载，这样遮罩能盖住悬浮底栏；macOS 上直接叠在页面内容之上。
struct SourcesModalHost<Item: Identifiable & Equatable, ModalContent: View>: ViewModifier {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @Binding var item: Item?
    let alignment: (Item) -> Alignment
    @ViewBuilder let modalContent: (Item) -> ModalContent

    /// 实际挂载在模态层里的内容；在退场动画结束后才清空。
    @State private var hosted: Item?
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .fullScreenCover(
                isPresented: Binding(
                    get: { hosted != nil },
                    set: { presented in
                        if !presented {
                            hosted = nil
                            item = nil
                        }
                    }
                )
            ) {
                layer
                    .presentationBackground(.clear)
                    .environment(appState)
                    .environment(\.filmlyTokens, t)
            }
            #else
            .overlay {
                if hosted != nil {
                    layer
                }
            }
            #endif
            .onChange(of: item) { _, next in
                sync(next)
            }
    }

    private var layer: some View {
        ZStack {
            Color.black.opacity(visible ? 0.54 : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { item = nil }
                .accessibilityIdentifier("sources_modal_scrim")

            if visible, let hosted {
                let anchor = alignment(hosted)
                modalContent(hosted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor)
                    .transition(
                        anchor == .bottom
                            ? .move(edge: .bottom).combined(with: .opacity)
                            : .opacity.combined(with: .scale(scale: 0.94))
                    )
                    .id(hosted.id)
            }
        }
        .onAppear {
            withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.24)) {
                visible = true
            }
        }
    }

    private func sync(_ next: Item?) {
        if let next {
            if hosted == nil {
                // 关掉系统自带的全屏滑入转场，由模态层自己做淡入 / 上滑。
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    visible = false
                    hosted = next
                }
            } else {
                withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.24)) {
                    hosted = next
                    visible = true
                }
            }
        } else if hosted != nil {
            withAnimation(.easeIn(duration: 0.18)) {
                visible = false
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard item == nil else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    hosted = nil
                }
            }
        }
    }
}

extension View {
    func sourcesModal<Item: Identifiable & Equatable, ModalContent: View>(
        item: Binding<Item?>,
        alignment: @escaping (Item) -> Alignment,
        @ViewBuilder content: @escaping (Item) -> ModalContent
    ) -> some View {
        modifier(SourcesModalHost(item: item, alignment: alignment, modalContent: content))
    }
}
