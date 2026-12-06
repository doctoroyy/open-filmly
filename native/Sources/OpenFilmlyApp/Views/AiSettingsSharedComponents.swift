import OpenFilmlyCore
import SwiftUI

#if os(iOS)
import UIKit
#else
import AppKit
#endif

// AI 服务设置页与 AI Pro 付费墙共用的自研组件。
// 逐一对应 Flutter `lib/design/components/*`（FilmlyButton / FilmlyCircleButton / FilmlyCard /
// FilmlyBadge / FilmlySwitch / FilmlyPageHeader / FilmlyLoadingIndicator），数值照抄。
//
// 排版说明：Flutter 端 `useMaterial3: true`，未显式指定 `height` / `letterSpacing` 的 `Text`
// 会继承 M3 `bodyMedium` 的行高 1.43 与字距 0.25；`TextField` 继承 `bodyLarge` 的行高 1.5 与字距 0.5。
// 这里通过 `aiSetLine` / `aiSetParagraph` 两个辅助方法还原同样的行盒高度。

// MARK: - 排版辅助

/// 还原 Flutter 文本度量的排版工具。
///
/// Flutter 在 iOS / macOS 上把系统字体当作普通字体线性缩放，字距只由 `letterSpacing` 决定；
/// 而原生系统字体会随字号自动收紧字距（≥20pt 还会换成更窄的 Display 光学字形），中文回退字形也略窄。
/// 同样的 `letterSpacing` 下原生文字会比 Flutter 窄 2%~8%，导致标题偏紧、段落换行位置不同。
/// 这里按字号 / 字重实测系统字体的自动收紧量并补回去，使同一段文字的宽度与 Flutter 基准截图一致。
@MainActor
enum AiSetTypography {
    /// M3 `bodyMedium` 默认行高倍数。
    static let defaultHeight: CGFloat = 1.43
    /// M3 `bodyMedium` 默认字距。
    static let defaultTracking: CGFloat = 0.25
    /// 系统字体自然行高约为字号的 1.2 倍（中英文一致，取主字体度量）。
    static let naturalHeight: CGFloat = 1.2

    private struct CompensationKey: Hashable {
        let size: CGFloat
        let weight: Font.Weight
    }

    private static var compensationCache: [CompensationKey: (latin: CGFloat, cjk: CGFloat)] = [:]

    private static let latinReference = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    private static let cjkReference = "模型名称服务商凭证点播放设置影音"
    /// Flutter 基准截图中汉字实际步进约为字号的 1.016 倍（另加 letterSpacing）。
    private static let flutterCjkAdvanceEm: CGFloat = 1.016

    /// 每个字符需要额外补偿的字距（拉丁 / 数字 与 中日韩 分开计算）。
    static func compensation(size: CGFloat, weight: Font.Weight) -> (latin: CGFloat, cjk: CGFloat) {
        let key = CompensationKey(size: size, weight: weight)
        if let cached = compensationCache[key] { return cached }

        // 12pt 是系统字体自动字距为 0 的基准字号：把它线性缩放到目标字号，即 Flutter 的排版宽度。
        let latinCount = CGFloat(latinReference.count)
        let linear = measure(latinReference, size: 12, weight: weight) / 12 * size
        let actual = measure(latinReference, size: size, weight: weight)
        let latin = (linear - actual) / latinCount

        let cjkAdvance = measure(cjkReference, size: size, weight: weight) / CGFloat(cjkReference.count)
        let cjk = size * flutterCjkAdvanceEm - cjkAdvance

        let result = (latin: latin, cjk: cjk)
        compensationCache[key] = result
        return result
    }

    /// 生成与 Flutter 同宽的 `Text`：`tracking` 传 Flutter 的 `letterSpacing`（未指定时为 0.25）。
    static func text(
        _ string: String,
        size: CGFloat,
        weight: Font.Weight = .regular,
        tracking: CGFloat = defaultTracking,
        monospacedDigit: Bool = false
    ) -> Text {
        let comp = compensation(size: size, weight: weight)
        var font = Font.system(size: size, weight: weight)
        if monospacedDigit { font = font.monospacedDigit() }

        var result = AttributedString()
        var buffer = ""
        var bufferIsCJK = false

        func flush() {
            guard !buffer.isEmpty else { return }
            var run = AttributedString(buffer)
            run.swiftUI.font = font
            run.swiftUI.tracking = tracking + (bufferIsCJK ? comp.cjk : comp.latin)
            result.append(run)
            buffer = ""
        }

        for character in string {
            let cjk = isCJK(character)
            if cjk != bufferIsCJK {
                flush()
                bufferIsCJK = cjk
            }
            buffer.append(character)
        }
        flush()
        return Text(result)
    }

    private static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x2E80...0x9FFF,   // 部首、假名、CJK 标点、统一表意文字
             0xF900...0xFAFF,   // 兼容表意文字
             0xFE30...0xFE4F,   // 兼容标点
             0xFF00...0xFFEF,   // 全角字符
             0x20000...0x3FFFF: // 扩展区
            return true
        default:
            return false
        }
    }

    private static func measure(_ string: String, size: CGFloat, weight: Font.Weight) -> CGFloat {
        #if os(iOS)
        let font = UIFont.systemFont(ofSize: size, weight: platformWeight(weight))
        #else
        let font = NSFont.systemFont(ofSize: size, weight: platformWeight(weight))
        #endif
        return NSAttributedString(string: string, attributes: [.font: font]).size().width
    }

    #if os(iOS)
    private typealias PlatformWeight = UIFont.Weight
    #else
    private typealias PlatformWeight = NSFont.Weight
    #endif

    private static func platformWeight(_ weight: Font.Weight) -> PlatformWeight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }
}

/// 单行文本：按 Flutter 行高倍数固定行盒高度，超出以省略号截断。
struct AiSetLine: View {
    private let string: String
    private let size: CGFloat
    private let weight: Font.Weight
    private let color: Color
    private let tracking: CGFloat
    private let height: CGFloat
    private let monospacedDigit: Bool

    init(
        _ string: String,
        _ size: CGFloat,
        _ weight: Font.Weight = .regular,
        color: Color,
        tracking: CGFloat = AiSetTypography.defaultTracking,
        height: CGFloat = AiSetTypography.defaultHeight,
        monospacedDigit: Bool = false
    ) {
        self.string = string
        self.size = size
        self.weight = weight
        self.color = color
        self.tracking = tracking
        self.height = height
        self.monospacedDigit = monospacedDigit
    }

    var body: some View {
        AiSetTypography.text(string, size: size, weight: weight, tracking: tracking, monospacedDigit: monospacedDigit)
            .foregroundStyle(color)
            .lineLimit(1)
            .frame(height: size * height)
    }
}

/// 多行段落：用行距与上下半行距还原 Flutter 的 `height` 行高（even leading）。
struct AiSetParagraph: View {
    private let string: String
    private let size: CGFloat
    private let weight: Font.Weight
    private let color: Color
    private let tracking: CGFloat
    private let height: CGFloat
    private let alignment: TextAlignment
    private let reservesTrailingPunctuation: Bool

    init(
        _ string: String,
        _ size: CGFloat,
        _ weight: Font.Weight = .regular,
        color: Color,
        tracking: CGFloat = AiSetTypography.defaultTracking,
        height: CGFloat = AiSetTypography.defaultHeight,
        alignment: TextAlignment = .leading,
        reservesTrailingPunctuation: Bool = false
    ) {
        self.reservesTrailingPunctuation = reservesTrailingPunctuation
        self.string = string
        self.size = size
        self.weight = weight
        self.color = color
        self.tracking = tracking
        self.height = height
        self.alignment = alignment
    }

    /// 系统排版会压缩行尾全角标点的留白，使刚好超宽的一行仍挤在一行内；Flutter 则按整字宽度换行。
    /// 开启 `reservesTrailingPunctuation` 且段落以全角标点结尾时，在尾侧预留半个字宽，
    /// 让「恰好放不下」的单行文案与 Flutter 一样折行（仅用于一两行的短文案）。
    private var trailingReserve: CGFloat {
        guard reservesTrailingPunctuation,
              let last = string.unicodeScalars.last,
              (0x3000...0x303F).contains(last.value) || (0xFF00...0xFFEF).contains(last.value) else {
            return 0
        }
        return size * 0.5
    }

    var body: some View {
        let extra = max(0, size * (height - AiSetTypography.naturalHeight))
        AiSetTypography.text(string, size: size, weight: weight, tracking: tracking)
            .foregroundStyle(color)
            .lineSpacing(extra)
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, extra / 2)
            .padding(.trailing, trailingReserve)
    }
}

// MARK: - 阴影 / 光标 / 触感

extension FilmlyThemeTokens {
    /// Flutter `cardShadow`：深色 0x3D000000 blur16 y6；浅色 0x0D1A1714 blur12 y3。
    var aiSetCardShadow: (color: Color, radius: CGFloat, y: CGFloat) {
        isDark
            ? (Color(argb: 0x3D00_0000), 8, 6)
            : (Color(argb: 0x0D1A_1714), 6, 3)
    }

    /// Flutter `floatingShadow`：深色 0x66000000 blur28 y10；浅色 0x281A1714 blur24 y10。
    var aiSetFloatingShadow: (color: Color, radius: CGFloat, y: CGFloat) {
        isDark
            ? (Color(argb: 0x6600_0000), 14, 10)
            : (Color(argb: 0x281A_1714), 12, 10)
    }
}

extension View {
    /// 桌面端可点击元素显示手型光标（对应 Flutter `SystemMouseCursors.click`）。
    @ViewBuilder
    func aiSetPointer(_ enabled: Bool = true) -> some View {
        #if os(macOS)
        if #available(macOS 15.0, *) {
            self.pointerStyle(enabled ? .link : nil)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

@MainActor
enum AiSetHaptics {
    /// 对应 Flutter `HapticFeedback.lightImpact()`（仅移动端）。
    static func lightImpact() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    /// 对应 Flutter `HapticFeedback.selectionClick()`（仅移动端）。
    static func selectionClick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

/// 对应 Flutter `FilmlyTapScale`：按下 120ms easeOutCubic 缩放反馈。
struct AiSetTapScaleStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.12), value: configuration.isPressed)
    }
}

/// 无任何按压视觉反馈的按钮样式（对应 Flutter 裸 `GestureDetector`）。
struct AiSetPlainTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - 图标 / 加载指示

/// 以 Material 图标的方形占位盒（`box`）承载视觉大小相近的 SF Symbol。
struct AiSetIcon: View {
    let systemName: String
    /// SF Symbol 字号（已按 Material 图标可视大小换算）。
    let pointSize: CGFloat
    /// 对应 Flutter `Icon(size:)` 的占位边长。
    let box: CGFloat
    var weight: Font.Weight = .semibold
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: pointSize, weight: weight))
            .foregroundStyle(color)
            .frame(width: box, height: box)
            .accessibilityHidden(true)
    }
}

/// 对应 Flutter `CircularProgressIndicator`：品牌色细线旋转圆环。
struct AiSetSpinner: View {
    let size: CGFloat
    var lineWidth: CGFloat = 2
    let color: Color

    @State private var rotating = false

    var body: some View {
        Circle()
            .trim(from: 0.06, to: 0.78)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            .padding(lineWidth / 2)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: rotating)
            .onAppear { rotating = true }
            .accessibilityHidden(true)
    }
}

/// 对应 Flutter `FilmlyLoadingIndicator`：iOS 用系统菊花，其余平台用品牌强调色细线圆环。
struct AiSetLoadingIndicator: View {
    @Environment(\.filmlyTokens) private var t

    var radius: CGFloat = 12
    var color: Color?

    var body: some View {
        #if os(iOS)
        ProgressView()
            .progressViewStyle(.circular)
            .tint(color ?? t.textSecondary)
            .scaleEffect(radius / 10)
            .frame(width: radius * 2, height: radius * 2)
        #else
        AiSetSpinner(size: radius * 2, lineWidth: 2.5, color: color ?? t.accent)
        #endif
    }
}

// MARK: - 按钮

/// 对应 Flutter `FilmlyButton`。`action == nil` 或 `loading` 时为禁用态。
struct AiSetButton: View {
    enum Variant { case primary, accent, secondary, ghost, danger }

    @Environment(\.filmlyTokens) private var t

    let label: String
    var variant: Variant = .secondary
    /// SF Symbol 名称（占位 18pt，对应 Flutter `Icon(size: 18)`）。
    var icon: String?
    var iconPointSize: CGFloat = 13
    var loading = false
    var expanded = false
    var height: CGFloat = 44
    var radius: CGFloat = 12
    var horizontalPadding: CGFloat = 18
    var foregroundColor: Color?
    var action: (() -> Void)?

    @State private var hovered = false

    private var enabled: Bool { action != nil && !loading }

    var body: some View {
        let style = resolvedStyle
        Button {
            AiSetHaptics.lightImpact()
            action?()
        } label: {
            HStack(spacing: 0) {
                if loading {
                    AiSetSpinner(size: 16, lineWidth: 2, color: style.fg)
                    Spacer().frame(width: 8)
                } else if let icon {
                    AiSetIcon(systemName: icon, pointSize: iconPointSize, box: 18, color: style.fg)
                    Spacer().frame(width: 8)
                }
                AiSetTypography.text(label, size: 14, weight: .semibold, tracking: -0.2)
                    .foregroundStyle(style.fg)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .allowsTightening(true)
            }
            .padding(.horizontal, horizontalPadding + (style.border == nil ? 0 : FilmlyThemeTokens.borderWidth))
            .frame(maxWidth: expanded ? .infinity : nil)
            .frame(height: height)
            .fixedSize(horizontal: !expanded, vertical: false)
            .background(RoundedRectangle(cornerRadius: radius).fill(style.bg))
            .overlay {
                if let border = style.border {
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(border, lineWidth: FilmlyThemeTokens.borderWidth)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: radius))
        }
        .buttonStyle(AiSetTapScaleStyle(pressedScale: 0.97))
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .aiSetPointer(enabled)
        .animation(.easeInOut(duration: 0.16), value: hovered)
        .animation(.easeInOut(duration: 0.16), value: enabled)
    }

    private var resolvedStyle: (bg: Color, fg: Color, border: Color?) {
        switch variant {
        case .primary:
            return (
                enabled ? (hovered ? t.primary.opacity(0.88) : t.primary) : t.surface3,
                foregroundColor ?? (enabled ? t.onPrimary : t.textMuted),
                nil
            )
        case .accent:
            return (
                enabled ? (hovered ? t.accent.opacity(0.88) : t.accent) : t.surface3,
                foregroundColor ?? (enabled ? t.onAccent : t.textMuted),
                nil
            )
        case .secondary:
            return (
                hovered && enabled ? t.surface3 : t.surface2,
                foregroundColor ?? (enabled ? t.textPrimary : t.textMuted),
                t.borderSubtle
            )
        case .ghost:
            return (
                hovered && enabled ? t.surface2 : .clear,
                foregroundColor ?? (enabled ? t.textSecondary : t.textMuted),
                nil
            )
        case .danger:
            return (
                enabled ? (hovered ? t.dangerSoft.opacity(0.3) : t.dangerSoft) : t.surface3,
                foregroundColor ?? (enabled ? t.danger : t.textMuted),
                t.danger.opacity(0.35)
            )
        }
    }
}

/// 对应 Flutter `FilmlyCircleButton`：单色工具圆形 / 圆角按钮。
struct AiSetCircleButton: View {
    @Environment(\.filmlyTokens) private var t

    let systemName: String
    var size: CGFloat = 38
    /// SF Symbol 字号（已按 Material `iconSize` 换算）。
    var iconPointSize: CGFloat = 14
    /// `true` 为正圆；`false` 为 11pt 圆角方形（Flutter 桌面端默认）。
    var circle: Bool = true
    var action: (() -> Void)?

    @State private var hovered = false

    var body: some View {
        let enabled = action != nil
        let shape = AiSetRoundShape(circle: circle)
        let shadow = t.aiSetCardShadow
        Button {
            AiSetHaptics.lightImpact()
            action?()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: iconPointSize, weight: .semibold))
                .foregroundStyle(enabled ? t.textPrimary : t.textMuted)
                .frame(width: size, height: size)
                .background(
                    shape
                        .fill(hovered && enabled ? t.surface3 : t.surface1)
                        .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
                )
                .overlay(shape.strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                .contentShape(shape)
        }
        .buttonStyle(AiSetTapScaleStyle(pressedScale: 0.92))
        .disabled(!enabled)
        .onHover { hovered = $0 }
        .aiSetPointer(enabled)
        .animation(.easeInOut(duration: 0.16), value: hovered)
    }
}

/// 胶囊形内描边轮廓。系统 `Capsule` 在发丝线宽描边时两端切点处会出现竖向毛刺，
/// 这里改用半径略小于半高的圆角矩形路径（已按线宽内缩），视觉等价且无毛刺。
struct AiSetCapsuleOutline: Shape {
    var lineWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let radius = max(0, min(inner.width, inner.height) / 2 - 0.05)
        return Path(roundedRect: inner, cornerRadius: radius, style: .circular)
    }
}

/// 正圆或 11pt 圆角方形（可内缩描边）。
struct AiSetRoundShape: InsettableShape {
    var circle: Bool
    var radius: CGFloat = 11
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: insetAmount, dy: insetAmount)
        return circle
            ? Path(ellipseIn: inner)
            : Path(roundedRect: inner, cornerRadius: max(0, radius - insetAmount))
    }

    func inset(by amount: CGFloat) -> AiSetRoundShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}

// MARK: - 表面容器 / 徽标 / 标题

/// 对应 Flutter `FilmlyCard`：surface1 + 0.6pt 微描边 + 轻柔浮影。
struct AiSetCard<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    var radius: CGFloat = 16
    var padding: EdgeInsets
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shadow = t.aiSetCardShadow
        content()
            .padding(padding)
            .padding(FilmlyThemeTokens.borderWidth)
            .background(
                RoundedRectangle(cornerRadius: radius)
                    .fill(t.surface1)
                    .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
    }
}

/// 对应 Flutter `FilmlyBadge`。
struct AiSetBadge: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    var accent = false
    var icon: String?
    var horizontalPadding: CGFloat = 7
    var verticalPadding: CGFloat = 3

    var body: some View {
        let fg = accent ? t.accent : t.textSecondary
        HStack(spacing: 4) {
            if let icon {
                AiSetIcon(systemName: icon, pointSize: 9, box: 11, color: fg)
            }
            AiSetLine(label, 10.5, .bold, color: fg, tracking: 0.4)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, horizontalPadding + FilmlyThemeTokens.borderWidth)
        .padding(.vertical, verticalPadding + FilmlyThemeTokens.borderWidth)
        .background(RoundedRectangle(cornerRadius: 6).fill(accent ? t.accentSoft : t.surface2))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(accent ? t.accent.opacity(0.30) : t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
    }
}

/// 对应 Flutter `FilmlySectionHeader`：低饱和索引小标题。
struct AiSetSectionHeader: View {
    @Environment(\.filmlyTokens) private var t
    let title: String

    var body: some View {
        AiSetLine(title, 12, .semibold, color: t.textMuted, tracking: 0.35)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
    }
}

/// 对应 Flutter `FilmlyPageHeader`：38pt 返回圆键 + 26pt 大标题 + 副标题。
struct AiSetPageHeader: View {
    @Environment(\.filmlyTokens) private var t

    let title: String
    var subtitle: String = ""
    /// 移动端返回键为正圆，桌面端为 11pt 圆角方形。
    var isMobile: Bool
    var onBack: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            if let onBack {
                AiSetCircleButton(
                    systemName: "chevron.left",
                    size: 38,
                    iconPointSize: 14,
                    circle: isMobile,
                    action: onBack
                )
                .accessibilityLabel("返回")
                .accessibilityIdentifier("ai_settings_back_button")
                Spacer().frame(width: 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                AiSetTypography.text(title, size: 26, weight: .heavy, tracking: -0.7)
                    .foregroundStyle(t.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 26 * 1.12)
                if !subtitle.isEmpty {
                    Spacer().frame(height: 4)
                    AiSetParagraph(subtitle, 12.5, color: t.textSecondary, height: 1.35, reservesTrailingPunctuation: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 开关

/// 对应 Flutter `FilmlySwitch`：46×26 胶囊开关。
struct AiSetSwitch: View {
    @Environment(\.filmlyTokens) private var t

    let value: Bool
    var onChanged: ((Bool) -> Void)?

    var body: some View {
        let enabled = onChanged != nil
        Button {
            AiSetHaptics.selectionClick()
            onChanged?(!value)
        } label: {
            ZStack(alignment: value ? .trailing : .leading) {
                Capsule()
                    .fill(value ? t.accent : t.surface3)
                AiSetCapsuleOutline(lineWidth: FilmlyThemeTokens.borderWidth)
                    .stroke(value ? t.accent.opacity(0.4) : t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                Circle()
                    .fill(value ? t.onAccent : (t.isDark ? t.textPrimary : Color.white))
                    .frame(width: 20, height: 20)
                    .shadow(color: Color(argb: 0x3000_0000), radius: 2, x: 0, y: 1.5)
                    .padding(3)
            }
            .frame(width: 46, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(AiSetPlainTapStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.18), value: value)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(value ? "1" : "0")
    }
}

// MARK: - 流式换行布局

/// 对应 Flutter `Wrap`：`spacing` 为同行间距，`runSpacing` 为行间距。
/// `.leading` 时宽度收缩到最宽一行（与 `Wrap` 一致），`.trailing` 时占满可用宽度并右对齐。
struct AiSetFlowLayout: Layout {
    enum RunAlignment: Sendable { case leading, trailing }

    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8
    var alignment: RunAlignment = .leading

    private struct Run {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRuns(maxWidth: CGFloat, subviews: Subviews) -> (runs: [Run], sizes: [CGSize]) {
        var sizes: [CGSize] = []
        var runs: [Run] = []
        var current = Run()
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > maxWidth {
                size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            }
            sizes.append(size)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty && needed > maxWidth + 0.5 {
                runs.append(current)
                current = Run(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { runs.append(current) }
        return (runs, sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let runs = computeRuns(maxWidth: maxWidth, subviews: subviews).runs
        let height = runs.map(\.height).reduce(0, +) + runSpacing * CGFloat(max(0, runs.count - 1))
        let widest = runs.map(\.width).max() ?? 0
        let width: CGFloat
        if alignment == .trailing, maxWidth.isFinite {
            width = maxWidth
        } else {
            width = widest
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = computeRuns(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for run in layout.runs {
            var x = alignment == .trailing ? bounds.maxX - run.width : bounds.minX
            for index in run.indices {
                let size = layout.sizes[index]
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += run.height + runSpacing
        }
    }
}
