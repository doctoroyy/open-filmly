import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 排版（Material 3 默认行高 / 字距）

/// Flutter 版是 Material 3：`filmly_theme.dart` 的 textTheme 只覆盖了字号 / 字重 / 个别字距，
/// 因此没有显式写 `height` / `letterSpacing` 的 `Text` 会继承 M3 `bodyMedium` 的默认值
/// （行高 = 字号 × 1.43、字距 0.25）；`TextField` 内的文字继承 `bodyLarge`（行高 1.5、字距 0.5）。
/// SwiftUI 系统字体的自然行高约为字号 × 1.2，直接移植会让胶囊、列表行偏矮、文字偏密。
public enum FilmlyTypography {
    public static let defaultLineHeight: CGFloat = 1.43
    public static let defaultKerning: CGFloat = 0.25
    public static let inputLineHeight: CGFloat = 1.5
    public static let inputKerning: CGFloat = 0.5

    @MainActor private static var naturalLineHeightCache: [CGFloat: CGFloat] = [:]

    /// 系统字体在给定字号下的自然行高（SwiftUI 单行 `Text` 的实际高度）。
    @MainActor
    public static func naturalLineHeight(size: CGFloat) -> CGFloat {
        if let cached = naturalLineHeightCache[size] { return cached }
        #if canImport(UIKit)
        // iOS 上 SwiftUI 单行文字的高度即 UIFont 的 lineHeight。
        let value = UIFont.systemFont(ofSize: size).lineHeight
        #else
        // AppKit 的取整规则无法由字体度量可靠推算，直接量一次单行文字并缓存。
        let value = NSHostingView(rootView: Text(verbatim: "Ag").font(.system(size: size))).fittingSize.height
        #endif
        naturalLineHeightCache[size] = value
        return value
    }

    /// 为达到 `size × lineHeight` 的行盒高度，需要在自然行高之外补的高度（可为负）。
    @MainActor
    public static func extraLeading(size: CGFloat, lineHeight: CGFloat) -> CGFloat {
        size * lineHeight - naturalLineHeight(size: size)
    }
}

private struct FilmlyTextModifier: ViewModifier {
    let size: CGFloat
    let weight: Font.Weight
    let lineHeight: CGFloat
    let kerning: CGFloat

    func body(content: Content) -> some View {
        let font = Font.system(size: size, weight: weight)
        FilmlyLineBoxLayout(lineBoxHeight: size * lineHeight) {
            content
                .font(font)
                .kerning(kerning)
                .lineSpacing(max(0, FilmlyTypography.extraLeading(size: size, lineHeight: lineHeight)))
            // 隐藏的单行参照文字：用来在运行时量出该字体的真实自然行高
            // （各平台的取整规则不同，无法用字体度量可靠推算）。
            Text(verbatim: "Ag")
                .font(font)
                .hidden()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

/// 把文字的行盒补（或收）到指定高度：整体高度 = 文字实际高度 + (目标行高 − 自然行高)，
/// 文字在其中垂直居中，与 Flutter `TextStyle.height` 的效果一致；基线对齐参考线随文字一起下移。
private struct FilmlyLineBoxLayout: Layout {
    let lineBoxHeight: CGFloat

    private func delta(_ subviews: Subviews) -> CGFloat {
        guard subviews.count == 2 else { return 0 }
        return lineBoxHeight - subviews[1].sizeThatFits(.unspecified).height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let delta = delta(subviews)
        var inner = proposal
        if let height = proposal.height, height.isFinite {
            inner.height = max(0, height - delta)
        }
        let size = content.sizeThatFits(inner)
        return CGSize(width: size.width, height: max(0, size.height + delta))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let delta = delta(subviews)
        let origin = CGPoint(x: bounds.minX, y: bounds.minY + delta / 2)
        content.place(
            at: origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.height - delta))
        )
        for extra in subviews.dropFirst() {
            extra.place(at: origin, anchor: .topLeading, proposal: .unspecified)
        }
    }
}

public extension View {
    /// 按 Flutter 的排版度量设置文字：系统字体 + 字距 + 行盒高度（`size × lineHeight`，单行与多行都成立）。
    ///
    /// - Flutter `Text` **没有**显式写 `height` / `letterSpacing` 时用默认值（1.43 / 0.25）；
    /// - 显式写了的照抄，例如 `TextStyle(fontSize: 15, letterSpacing: -0.2)` → `.filmlyText(size: 15, kerning: -0.2)`，
    ///   `TextStyle(fontSize: 12, height: 1.35)` → `.filmlyText(size: 12, lineHeight: 1.35)`。
    /// - 用它替代 `.font(.system(size:weight:))` + `.kerning()` + `.lineSpacing()`，不要再叠加这三者。
    func filmlyText(
        size: CGFloat,
        weight: Font.Weight = .regular,
        lineHeight: CGFloat = FilmlyTypography.defaultLineHeight,
        kerning: CGFloat = FilmlyTypography.defaultKerning
    ) -> some View {
        modifier(FilmlyTextModifier(size: size, weight: weight, lineHeight: lineHeight, kerning: kerning))
    }
}

// MARK: - 图标尺寸换算

/// Material 图标尺寸 → SF Symbol 的统一换算。
///
/// Flutter 的 `Icon(size: n)` 占据 n×n 的方框，字形约占其中 80%；SF Symbol 以字号计，
/// 同字号下字形更大，因此按 0.82 换算字号并固定 n×n 的布局框，保证与原版的占位和视觉重量一致。
public struct FilmlyIcon: View {
    private let systemName: String
    private let size: CGFloat
    private let weight: Font.Weight

    public init(_ systemName: String, size: CGFloat, weight: Font.Weight = .medium) {
        self.systemName = systemName
        self.size = size
        self.weight = weight
    }

    public var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.82, weight: weight))
            .frame(width: size, height: size)
    }
}

// MARK: - 自绘 Material 图标

/// 没有形似 SF Symbol 的 Material 图标，按 24×24 网格自绘（随 `foregroundStyle` 着色）。
public enum FilmlyGlyph: Sendable {
    /// `Icons.tv_rounded`：纯描边电视 + 底座（SF 的 `tv` 屏幕带半透明填充，观感不同）。
    case tv
    /// `Icons.live_tv_rounded`：带天线与播放三角的电视。
    case liveTv
    /// `Icons.animation_rounded`：三个沿对角线层叠的圆环。
    case animation
    /// `Icons.dns_rounded`：两块上下堆叠、左侧带指示灯的服务器面板。
    case dns
}

/// 自绘图标视图，占位与 `FilmlyIcon` 一致（`size × size`）。
public struct FilmlyGlyphIcon: View {
    private let glyph: FilmlyGlyph
    private let size: CGFloat

    public init(_ glyph: FilmlyGlyph, size: CGFloat) {
        self.glyph = glyph
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvasSize in
            context.scaleBy(x: canvasSize.width / 24, y: canvasSize.height / 24)
            switch glyph {
            case .tv:
                context.stroke(
                    Path(roundedRect: CGRect(x: 2, y: 4, width: 20, height: 14), cornerRadius: 1.6),
                    with: .foreground,
                    lineWidth: 2
                )
                context.fill(
                    Path(roundedRect: CGRect(x: 8, y: 19, width: 8, height: 2), cornerRadius: 1),
                    with: .foreground
                )
            case .liveTv:
                context.stroke(
                    Path(roundedRect: CGRect(x: 2, y: 7, width: 20, height: 14), cornerRadius: 1.6),
                    with: .foreground,
                    lineWidth: 2
                )
                var antenna = Path()
                antenna.move(to: CGPoint(x: 8, y: 2.4))
                antenna.addLine(to: CGPoint(x: 12, y: 6.2))
                antenna.addLine(to: CGPoint(x: 16, y: 2.4))
                context.stroke(
                    antenna,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
                )
                var play = Path()
                play.move(to: CGPoint(x: 9.6, y: 10.4))
                play.addLine(to: CGPoint(x: 9.6, y: 17.6))
                play.addLine(to: CGPoint(x: 15.6, y: 14))
                play.closeSubpath()
                context.fill(play, with: .foreground)
            case .dns:
                for originY in [CGFloat(3), 13] {
                    context.fill(
                        Path(roundedRect: CGRect(x: 3, y: originY, width: 18, height: 8), cornerRadius: 2),
                        with: .foreground
                    )
                    context.blendMode = .destinationOut
                    context.fill(
                        Path(ellipseIn: CGRect(x: 5.5, y: originY + 2.5, width: 3, height: 3)),
                        with: .color(.black)
                    )
                    context.blendMode = .normal
                }
            case .animation:
                // 前景是左下的完整圆环，后面两个只露出右上的月牙（与 Material 图标一致）。
                let radius: CGFloat = 5.5
                let lineWidth: CGFloat = 2
                let centers = [CGPoint(x: 15.5, y: 8.5), CGPoint(x: 12, y: 12), CGPoint(x: 8.5, y: 15.5)]
                for (index, center) in centers.enumerated() {
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    if index > 0 {
                        // 挖掉被当前圆遮住的部分，并在圆环外留一条细缝。
                        let cut = lineWidth / 2 + 0.8
                        context.blendMode = .destinationOut
                        context.fill(Path(ellipseIn: rect.insetBy(dx: -cut, dy: -cut)), with: .color(.black))
                        context.blendMode = .normal
                    }
                    context.stroke(Path(ellipseIn: rect), with: .foreground, lineWidth: lineWidth)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 触感反馈

/// 移动端触感反馈（对应 Flutter `HapticFeedback.*`，桌面端为空操作）。
@MainActor
public enum FilmlyHaptics {
    public static func lightImpact() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    public static func mediumImpact() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }

    public static func selectionClick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

// MARK: - 轻量触感缩放反馈（FilmlyTapScale）

/// 按压缩放按钮样式：120ms easeOutCubic 缩放至 `pressedScale`。
public struct FilmlyTapScaleButtonStyle: ButtonStyle {
    private let pressedScale: CGFloat

    public init(pressedScale: CGFloat = 0.96) {
        self.pressedScale = pressedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 轻量触感缩放反馈容器，用于海报卡片、续播卡片与核心按钮。
public struct FilmlyTapScale<Label: View>: View {
    private let pressedScale: CGFloat
    private let enableHaptics: Bool
    private let onTap: (() -> Void)?
    private let onLongPress: (() -> Void)?
    private let label: Label

    @State private var longPressing = false

    public init(
        pressedScale: CGFloat = 0.96,
        enableHaptics: Bool = true,
        onLongPress: (() -> Void)? = nil,
        onTap: (() -> Void)?,
        @ViewBuilder label: () -> Label
    ) {
        self.pressedScale = pressedScale
        self.enableHaptics = enableHaptics
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.label = label()
    }

    public var body: some View {
        if onTap == nil && onLongPress == nil {
            label
        } else if let onLongPress {
            button
                .scaleEffect(longPressing ? pressedScale : 1)
                .animation(.easeOut(duration: 0.12), value: longPressing)
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.5)
                        .onChanged { _ in longPressing = true }
                        .onEnded { _ in
                            longPressing = false
                            if enableHaptics { FilmlyHaptics.mediumImpact() }
                            onLongPress()
                        }
                )
        } else {
            button
        }
    }

    private var button: some View {
        Button {
            guard let onTap else { return }
            if enableHaptics { FilmlyHaptics.lightImpact() }
            onTap()
        } label: {
            label.contentShape(Rectangle())
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: pressedScale))
    }
}

// MARK: - 加载指示器

/// 品牌色细线圆环（对应 Flutter `CircularProgressIndicator`）。
public struct FilmlySpinner: View {
    private let size: CGFloat
    private let lineWidth: CGFloat
    private let color: Color?

    @Environment(\.filmlyTokens) private var t
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    public init(size: CGFloat = 24, lineWidth: CGFloat = 2.5, color: Color? = nil) {
        self.size = size
        self.lineWidth = lineWidth
        self.color = color
    }

    public var body: some View {
        Circle()
            .trim(from: 0.06, to: 0.78)
            .stroke(color ?? t.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .padding(lineWidth / 2)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spinning && !reduceMotion ? 360 : 0))
            .opacity(reduceMotion ? (spinning ? 0.55 : 1.0) : 1.0)
            .animation(
                reduceMotion
                    ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                    : .linear(duration: 0.85).repeatForever(autoreverses: false),
                value: spinning
            )
            .onAppear { spinning = true }
            .accessibilityLabel("加载中")
    }
}

/// 全局自适应加载指示器：iOS 使用系统菊花，其余平台使用品牌强调色细线圆环。
public struct FilmlyLoadingIndicator: View {
    @Environment(\.filmlyTokens) private var t

    private let radius: CGFloat
    private let color: Color?

    public init(radius: CGFloat = 12, color: Color? = nil) {
        self.radius = radius
        self.color = color
    }

    public var body: some View {
        #if os(iOS)
        ProgressView()
            .progressViewStyle(.circular)
            .tint(color ?? t.textSecondary)
            .scaleEffect(radius / 10)
            .frame(width: radius * 2, height: radius * 2)
        #else
        FilmlySpinner(size: radius * 2, lineWidth: 2.5, color: color ?? t.accent)
        #endif
    }
}

// MARK: - 度量

/// 跨端间距与安全区域度量，确保悬浮磨砂底栏不遮挡页面底部内容。
public enum FilmlyMetrics {
    public static func pageHorizontalPadding(isMobile: Bool) -> CGFloat { isMobile ? 16 : 28 }

    /// 系统原生 TabView 已自动插入底部安全区，移动端列表仅保留适度呼吸边距。
    public static func bottomScrollClearance(isMobile: Bool) -> CGFloat { isMobile ? 28 : 36 }

    /// 当前编译平台是否为移动端（对应 Flutter `PlatformCapabilities.isMobile`，iPad 也算移动端）。
    public static var isMobilePlatform: Bool {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }
}

// MARK: - 设置行：开关

/// 带标题、副标题与自研开关的设置行，点击整行触发。
public struct FilmlySwitchTile: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.isEnabled) private var isEnabled

    private let title: String
    private let subtitle: String?
    private let systemName: String?
    private let accentIcon: Bool
    private let padding: EdgeInsets
    @Binding private var isOn: Bool

    public init(
        title: String,
        subtitle: String? = nil,
        systemName: String? = nil,
        accentIcon: Bool = false,
        isOn: Binding<Bool>,
        padding: EdgeInsets = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemName = systemName
        self.accentIcon = accentIcon
        self._isOn = isOn
        self.padding = padding
    }

    public var body: some View {
        HStack(spacing: 0) {
            if let systemName {
                FilmlyIconPlate(systemName: systemName, emphasized: accentIcon, size: 32)
                    .padding(.trailing, 12)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .filmlyText(size: 15, weight: .semibold, kerning: -0.2)
                    .foregroundStyle(t.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .filmlyText(size: 12, lineHeight: 1.35)
                        .foregroundStyle(t.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 14)
            FilmlySwitch(isOn: $isOn)
        }
        .padding(padding)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isEnabled else { return }
            FilmlyHaptics.selectionClick()
            withAnimation(.easeOut(duration: 0.18)) { isOn.toggle() }
        }
    }
}

// MARK: - 内嵌输入框

/// 自研内嵌输入框：统一双主题底纹、无生硬外框、品牌色光标。
public struct FilmlyTextField<Trailing: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let label: String?
    @Binding private var text: String
    private let placeholder: String
    private let isSecure: Bool
    private let minLines: Int?
    private let maxLines: Int?
    private let fieldIdentifier: String?
    private let onSubmit: (() -> Void)?
    private let trailing: Trailing

    public init(
        label: String? = nil,
        text: Binding<String>,
        placeholder: String = "",
        isSecure: Bool = false,
        minLines: Int? = nil,
        maxLines: Int? = 1,
        fieldIdentifier: String? = nil,
        onSubmit: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.isSecure = isSecure
        self.minLines = minLines
        self.maxLines = maxLines
        self.fieldIdentifier = fieldIdentifier
        self.onSubmit = onSubmit
        self.trailing = trailing()
    }

    public var body: some View {
        if let label, !label.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .filmlyText(size: 12.5, weight: .semibold)
                    .foregroundStyle(t.textSecondary)
                input
            }
        } else {
            input
        }
    }

    private var input: some View {
        HStack(spacing: 0) {
            identifiedField
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(t.textPrimary)
                .tint(t.accent)
                // 输入文字行高 1.4（Flutter 显式设置）：单行时把行盒补到 14 × 1.4。
                .padding(.vertical, 11 + max(0, FilmlyTypography.extraLeading(size: 14, lineHeight: 1.4)) / 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onSubmit { onSubmit?() }
            trailing
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 3)
        .filmlyInsetDecoration(radius: 12)
    }

    private var prompt: Text {
        Text(placeholder).font(.system(size: 13.5)).kerning(FilmlyTypography.inputKerning).foregroundStyle(t.textMuted)
    }

    @ViewBuilder
    private var identifiedField: some View {
        if let fieldIdentifier {
            field.accessibilityIdentifier(fieldIdentifier)
        } else {
            field
        }
    }

    @ViewBuilder
    private var field: some View {
        if isSecure {
            SecureField("", text: $text, prompt: prompt)
        } else if maxLines == 1 {
            TextField("", text: $text, prompt: prompt)
        } else {
            TextField("", text: $text, prompt: prompt, axis: .vertical)
                .lineLimit((minLines ?? 1)...(maxLines ?? 12))
        }
    }
}

public extension FilmlyTextField where Trailing == EmptyView {
    init(
        label: String? = nil,
        text: Binding<String>,
        placeholder: String = "",
        isSecure: Bool = false,
        minLines: Int? = nil,
        maxLines: Int? = 1,
        fieldIdentifier: String? = nil,
        onSubmit: (() -> Void)? = nil
    ) {
        self.init(
            label: label,
            text: text,
            placeholder: placeholder,
            isSecure: isSecure,
            minLines: minLines,
            maxLines: maxLines,
            fieldIdentifier: fieldIdentifier,
            onSubmit: onSubmit,
            trailing: { EmptyView() }
        )
    }
}

// MARK: - 页面头栏

/// 自研页面大标题头栏：支持返回圆键与右侧操作组。
public struct FilmlyPageHeader<Trailing: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String
    private let subtitle: String
    private let backIdentifier: String?
    private let onBack: (() -> Void)?
    private let trailing: Trailing

    public init(
        title: String,
        subtitle: String = "",
        backIdentifier: String? = nil,
        onBack: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.backIdentifier = backIdentifier
        self.onBack = onBack
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let onBack {
                FilmlyCircleButton(systemName: "chevron.left", size: 38, iconSize: 22, action: onBack)
                    .accessibilityIdentifier(backIdentifier ?? "page_header_back")
                    .accessibilityLabel("返回")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .filmlyText(size: 26, weight: .heavy, lineHeight: 1.12, kerning: -0.7)
                    .foregroundStyle(t.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .filmlyText(size: 12.5, lineHeight: 1.35)
                        .foregroundStyle(t.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}

public extension FilmlyPageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String = "", backIdentifier: String? = nil, onBack: (() -> Void)? = nil) {
        self.init(title: title, subtitle: subtitle, backIdentifier: backIdentifier, onBack: onBack, trailing: { EmptyView() })
    }
}

/// 内联标题组件：走双主题排版语义色。
public struct FilmlyInlineHeader<Leading: View, Trailing: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String
    private let subtitle: String
    private let leading: Leading
    private let trailing: Trailing

    public init(
        title: String,
        subtitle: String = "",
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .filmlyText(size: 24, weight: .bold, lineHeight: 1.15, kerning: -0.5)
                    .foregroundStyle(t.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .filmlyText(size: 12.5, lineHeight: 1.35)
                        .foregroundStyle(t.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}

public extension FilmlyInlineHeader where Leading == EmptyView, Trailing == EmptyView {
    init(title: String, subtitle: String = "") {
        self.init(title: title, subtitle: subtitle, leading: { EmptyView() }, trailing: { EmptyView() })
    }
}

public extension FilmlyInlineHeader where Leading == EmptyView {
    init(title: String, subtitle: String = "", @ViewBuilder trailing: () -> Trailing) {
        self.init(title: title, subtitle: subtitle, leading: { EmptyView() }, trailing: trailing)
    }
}

// MARK: - 表面容器面板

/// 自研表面容器面板：根据当前激活主题呈现层次、微边框与投影。
public struct FilmlyGlassPanel<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let padding: EdgeInsets
    private let radius: CGFloat
    private let color: Color?
    private let showsShadow: Bool?
    private let content: Content

    public init(
        padding: EdgeInsets = EdgeInsets(),
        radius: CGFloat = 16,
        color: Color? = nil,
        showsShadow: Bool? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.radius = radius
        self.color = color
        self.showsShadow = showsShadow
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .filmlyCardDecoration(radius: radius, color: color, withShadow: showsShadow ?? (color == nil))
    }
}

// MARK: - 错误态

/// 一致的错误态：可选重试动作。用于加载失败分支，保证网络 / 数据库错误总有出路。
public struct FilmlyErrorState: View {
    @Environment(\.filmlyTokens) private var t

    private let message: String
    private let icon: String
    private let compact: Bool
    private let onRetry: (() -> Void)?

    public init(
        message: String,
        icon: String = "exclamationmark.circle",
        compact: Bool = false,
        onRetry: (() -> Void)? = nil
    ) {
        self.message = message
        self.icon = icon
        self.compact = compact
        self.onRetry = onRetry
    }

    public var body: some View {
        if compact {
            HStack(spacing: 0) {
                FilmlyIcon(icon, size: 20)
                    .foregroundStyle(t.textMuted)
                Text(message)
                    .filmlyText(size: 13)
                    .foregroundStyle(t.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                if let onRetry {
                    FilmlyButton("重试", variant: .ghost, height: 34, horizontalPadding: 12, action: onRetry)
                }
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 12)
        } else {
            VStack(spacing: 0) {
                FilmlyIcon(icon, size: 32)
                    .foregroundStyle(t.textMuted)
                    .frame(width: 72, height: 72)
                    .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(t.surface2))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                    )
                Text("出错了")
                    .filmlyText(size: 18, weight: .bold, kerning: -0.3)
                    .foregroundStyle(t.textPrimary)
                    .padding(.top, 18)
                Text(message)
                    .filmlyText(size: 14, lineHeight: 1.5)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .foregroundStyle(t.textSecondary)
                    .padding(.top, 8)
                if let onRetry {
                    FilmlyButton("重试", systemImage: "arrow.clockwise", variant: .accent, action: onRetry)
                        .padding(.top, 20)
                }
            }
            .padding(.vertical, 48)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Snackbar

/// 全局磨砂浮动通知胶囊：双主题自适应，匹配影院暗夜与暖纸浅色质感。
public struct FilmlyToast: View {
    @Environment(\.filmlyTokens) private var t

    private let message: String
    private let onDismiss: (() -> Void)?

    public init(_ message: String, onDismiss: (() -> Void)? = nil) {
        self.message = message
        self.onDismiss = onDismiss
    }

    private var tone: (icon: String, color: Color) {
        let lower = message.lowercased()
        if lower.contains("失败") || lower.contains("错误") || lower.contains("异常") || lower.contains("无法") || lower.contains("未配置") {
            return ("exclamationmark.circle.fill", t.danger)
        }
        if lower.contains("已") || lower.contains("成功") || lower.contains("完成") || lower.contains("恢复") || lower.contains("解锁") {
            return ("checkmark.circle.fill", t.success)
        }
        return ("info.circle.fill", t.accent)
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let currentTone = tone
        HStack(spacing: 10) {
            Image(systemName: currentTone.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(currentTone.color)
                .accessibilityHidden(true)

            Text(message)
                .filmlyText(size: 13, weight: .medium)
                .foregroundStyle(t.textPrimary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let onDismiss {
                Button(action: onDismiss) {
                    FilmlyIcon("xmark", size: 13, weight: .semibold)
                        .foregroundStyle(t.textMuted)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭提示")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, onDismiss == nil ? 14 : 6)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .background(
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(t.isDark ? t.surface2.opacity(0.88) : t.surface1.opacity(0.94))
            }
            .shadow(color: t.floatingShadowColor, radius: 14, x: 0, y: 6)
        )
        .overlay(shape.strokeBorder(t.borderStrong, lineWidth: 0.8))
        .clipShape(shape)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}
