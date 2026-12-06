import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 卡片表面容器

/// Open Filmly 统一层级卡片容器（暗夜黑曜石微高光框 / 暖纸象牙卡面）。
/// 对应 Flutter `FilmlyCard`：圆角 16、0.6px 语义描边、轻柔卡片投影，可选强调色微渐变与点按缩放。
public struct FilmlyCard<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let radius: CGFloat
    private let padding: CGFloat
    private let backgroundColor: Color?
    private let glowAccent: Bool
    private let onTap: (() -> Void)?
    private let content: Content

    public init(
        radius: CGFloat = 16,
        padding: CGFloat = 16,
        backgroundColor: Color? = nil,
        glowAccent: Bool = false,
        onTap: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.backgroundColor = backgroundColor
        self.glowAccent = glowAccent
        self.onTap = onTap
        self.content = content()
    }

    public var body: some View {
        if let onTap {
            FilmlyTapScale(pressedScale: 0.985, onTap: onTap) { card }
        } else {
            card
        }
    }

    @ViewBuilder
    private var card: some View {
        if glowAccent {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content
                .padding(padding)
                .background(
                    shape
                        .fill(t.surface1)
                        .overlay(
                            shape.fill(
                                LinearGradient(
                                    colors: [t.accent.opacity(t.isDark ? 0.14 : 0.08), t.accent.opacity(0)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        )
                        .shadow(color: t.cardShadowColor, radius: t.cardShadowRadius, x: 0, y: t.cardShadowY)
                )
                .overlay(
                    shape.strokeBorder(
                        t.accent.opacity(t.isDark ? 0.28 : 0.18),
                        lineWidth: FilmlyThemeTokens.borderWidth
                    )
                )
        } else {
            content
                .padding(padding)
                .filmlyCardDecoration(radius: radius, color: backgroundColor)
        }
    }
}

// MARK: - 单色/暖调图标托盘（杜绝彩虹网格）

/// 单色图标槽：默认 32×32、圆角 9、图标 17（按 `size` 等比缩放）。
public struct FilmlyIconPlate: View {
    @Environment(\.filmlyTokens) private var t

    private let systemName: String
    private let emphasized: Bool
    private let size: CGFloat
    private let cornerRadius: CGFloat?
    private let iconSize: CGFloat?

    public init(
        systemName: String,
        emphasized: Bool = false,
        size: CGFloat = 34,
        cornerRadius: CGFloat? = nil,
        iconSize: CGFloat? = nil
    ) {
        self.systemName = systemName
        self.emphasized = emphasized
        self.size = size
        self.cornerRadius = cornerRadius
        self.iconSize = iconSize
    }

    public var body: some View {
        FilmlyIcon(systemName, size: iconSize ?? size * 17 / 32)
            .foregroundStyle(emphasized ? t.iconPlateAccentFg : t.iconPlateFg)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius ?? size * 9 / 32, style: .continuous)
                    .fill(emphasized ? t.iconPlateAccentBg : t.iconPlateBg)
            )
    }
}

// MARK: - 自定义按钮组件

/// 自研按钮层级变体。
public enum FilmlyButtonVariant: Sendable {
    case primary
    case accent
    case secondary
    case ghost
    case danger
}

/// 自研交互按钮：彻底替代系统原生默认按钮，全部走语义 Token。
/// 对应 Flutter `FilmlyButton`：高 44、圆角 12、水平内边距 18、14pt w600，
/// 悬停变色（160ms）、按压缩放 0.97、loading 细线圆环、禁用态 surface3 / textMuted。
public struct FilmlyButton: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.isEnabled) private var environmentEnabled

    private let title: String
    private let systemImage: String?
    private let variant: FilmlyButtonVariant
    private let fullWidth: Bool
    private let selected: Bool
    private let isLoading: Bool
    private let isEnabled: Bool
    private let height: CGFloat
    private let radius: CGFloat
    private let horizontalPadding: CGFloat
    private let foregroundOverride: Color?
    private let action: () -> Void

    @State private var hovered = false

    public init(
        _ title: String,
        systemImage: String? = nil,
        variant: FilmlyButtonVariant = .primary,
        fullWidth: Bool = false,
        selected: Bool = false,
        isLoading: Bool = false,
        isEnabled: Bool = true,
        height: CGFloat = 44,
        radius: CGFloat = 12,
        horizontalPadding: CGFloat = 18,
        foregroundColor: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.variant = variant
        self.fullWidth = fullWidth
        self.selected = selected
        self.isLoading = isLoading
        self.isEnabled = isEnabled
        self.height = height
        self.radius = radius
        self.horizontalPadding = horizontalPadding
        self.foregroundOverride = foregroundColor
        self.action = action
    }

    private var enabled: Bool { environmentEnabled && isEnabled && !isLoading }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Button {
            FilmlyHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 8) {
                if isLoading {
                    FilmlySpinner(size: 16, lineWidth: 2, color: foregroundColor)
                } else if let systemImage {
                    FilmlyIcon(systemImage, size: 18, weight: .semibold)
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .kerning(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .allowsTightening(true)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .fixedSize(horizontal: !fullWidth, vertical: false)
            .background(shape.fill(backgroundColor))
            .overlay(shape.strokeBorder(borderColor, lineWidth: borderColor == .clear ? 0 : FilmlyThemeTokens.borderWidth))
            .contentShape(shape)
            .animation(.easeOut(duration: 0.16), value: hovered)
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.97))
        .disabled(!enabled)
        .onHover { hovered = $0 }
    }

    private var foregroundColor: Color {
        if let foregroundOverride { return foregroundOverride }
        switch variant {
        case .primary: return enabled ? t.onPrimary : t.textMuted
        case .accent: return enabled ? t.onAccent : t.textMuted
        case .secondary:
            if selected { return t.accent }
            return enabled ? t.textPrimary : t.textMuted
        case .ghost: return enabled ? t.textSecondary : t.textMuted
        case .danger: return enabled ? t.danger : t.textMuted
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .primary:
            return enabled ? (hovered ? t.primary.opacity(0.88) : t.primary) : t.surface3
        case .accent:
            return enabled ? (hovered ? t.accent.opacity(0.88) : t.accent) : t.surface3
        case .secondary:
            if selected { return t.accentSoft }
            return hovered && enabled ? t.surface3 : t.surface2
        case .ghost:
            return hovered && enabled ? t.surface2 : .clear
        case .danger:
            return enabled ? (hovered ? t.danger.opacity(0.3) : t.dangerSoft) : t.surface3
        }
    }

    private var borderColor: Color {
        switch variant {
        case .secondary: return selected ? t.accent.opacity(0.45) : t.borderSubtle
        case .danger: return t.danger.opacity(0.35)
        case .primary, .accent, .ghost: return .clear
        }
    }
}

// MARK: - 自定义胶片琥珀/焦糖开关（禁用 iOS 原生绿开关）

/// 自研胶片胶囊开关：46×26 轨道、20 滑块、180ms easeOutCubic。
public struct FilmlySwitch: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.isEnabled) private var isEnabled
    @Binding private var isOn: Bool

    public init(isOn: Binding<Bool>) {
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            FilmlyHaptics.selectionClick()
            withAnimation(.easeOut(duration: 0.18)) {
                isOn.toggle()
            }
        } label: {
            Circle()
                .fill(isOn ? t.onAccent : (t.isDark ? t.textPrimary : Color.white))
                .frame(width: 20, height: 20)
                .shadow(color: Color(argb: 0x3000_0000), radius: 2, x: 0, y: 1.5)
                .padding(3)
                .frame(width: 46, height: 26, alignment: isOn ? .trailing : .leading)
                .background(
                    FilmlyCapsulePlate(
                        fill: isOn ? t.accent : t.surface3,
                        border: isOn ? t.accent.opacity(0.4) : t.borderSubtle
                    )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.55)
        .animation(.easeOut(duration: 0.18), value: isOn)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "1" : "0")
    }
}

// MARK: - 自定义胶囊分段选择器

/// 自研滑块分段选择器，用于外观主题、筛选等切换。
public struct FilmlySegmentedControl<Option: Identifiable & Hashable>: View {
    @Environment(\.filmlyTokens) private var t

    private let options: [Option]
    @Binding private var selection: Option
    private let labelBuilder: (Option) -> String
    private let iconBuilder: ((Option) -> String?)?
    private let idBuilder: (Option) -> String

    public init(
        options: [Option],
        selection: Binding<Option>,
        idPrefix: String = "segment",
        icon: ((Option) -> String?)? = nil,
        label: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.labelBuilder = label
        self.iconBuilder = icon
        self.idBuilder = { "\(idPrefix)_\($0.id)" }
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                let isSelected = selection == option
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                Button {
                    FilmlyHaptics.selectionClick()
                    withAnimation(.easeOut(duration: 0.18)) {
                        selection = option
                    }
                } label: {
                    HStack(spacing: 5) {
                        if let icon = iconBuilder?(option) {
                            FilmlyIcon(icon, size: 14)
                                .foregroundStyle(isSelected ? t.accent : t.textMuted)
                        }
                        Text(labelBuilder(option))
                            .filmlyText(size: 12.5, weight: isSelected ? .bold : .medium, kerning: -0.1)
                            .foregroundStyle(isSelected ? t.textPrimary : t.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .allowsTightening(true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(
                        shape
                            .fill(isSelected ? t.surface1 : Color.clear)
                            .shadow(
                                color: isSelected ? t.cardShadowColor : .clear,
                                radius: isSelected ? t.cardShadowRadius : 0,
                                x: 0,
                                y: isSelected ? t.cardShadowY : 0
                            )
                    )
                    .overlay(
                        shape.strokeBorder(
                            isSelected ? t.borderSubtle : Color.clear,
                            lineWidth: FilmlyThemeTokens.borderWidth
                        )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(idBuilder(option))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(t.surface2)
        )
    }
}

// MARK: - 徽章与空状态组件

/// 自研状态徽标，用于 PRO 标识、当前激活态与轻量标注。
/// 对应 Flutter `FilmlyBadge`：圆角 6、内边距 7×3、10.5pt w700、字距 0.4、0.6px 描边。
public struct FilmlyBadge: View {
    @Environment(\.filmlyTokens) private var t

    public enum Tone: Sendable {
        case neutral, accent, success, danger, gold
    }

    private let text: String
    private let tone: Tone
    private let systemImage: String?

    public init(_ text: String, tone: Tone = .neutral, systemImage: String? = nil) {
        self.text = text
        self.tone = tone
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                FilmlyIcon(systemImage, size: 11, weight: .semibold)
            }
            Text(text)
                .filmlyText(size: 10.5, weight: .bold, kerning: 0.4)
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(bg))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(border, lineWidth: FilmlyThemeTokens.borderWidth)
        )
    }

    private var fg: Color {
        switch tone {
        case .neutral: return t.textSecondary
        case .accent: return t.accent
        case .success: return t.success
        case .danger: return t.danger
        case .gold: return t.ratingGold
        }
    }

    private var bg: Color {
        switch tone {
        case .neutral: return t.surface2
        case .accent: return t.accentSoft
        case .success: return t.successSoft
        case .danger: return t.dangerSoft
        case .gold: return t.ratingGold.opacity(0.14)
        }
    }

    private var border: Color {
        switch tone {
        case .neutral: return t.borderSubtle
        case .accent: return t.accent.opacity(0.30)
        case .success: return t.success.opacity(0.30)
        case .danger: return t.danger.opacity(0.30)
        case .gold: return t.ratingGold.opacity(0.30)
        }
    }
}

/// 通用空态：与 `FilmlyErrorState` 同一套度量（72 图标槽 / 18 标题 / 14 正文）。
public struct FilmlyEmptyState: View {
    @Environment(\.filmlyTokens) private var t

    private let icon: String
    private let title: String
    private let message: String
    private let actionTitle: String?
    private let action: (() -> Void)?

    public init(
        icon: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: 0) {
            FilmlyIcon(icon, size: 32)
                .foregroundStyle(t.textMuted)
                .frame(width: 72, height: 72)
                .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(t.surface2))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
            Text(title)
                .filmlyText(size: 18, weight: .bold, kerning: -0.3)
                .foregroundStyle(t.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.top, 18)
            if !message.isEmpty {
                Text(message)
                    .filmlyText(size: 14, lineHeight: 1.5)
                    .foregroundStyle(t.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                    .padding(.top, 8)
            }
            if let actionTitle, let action {
                FilmlyButton(actionTitle, variant: .accent, action: action)
                    .padding(.top, 20)
            }
        }
        .padding(.vertical, 48)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }
}

/// 区块标题。
///
/// - `.index`：对应 Flutter `FilmlySectionHeader`（12pt w600 低饱和索引标题，字距 0.35，内边距 4/0/4/8）。
/// - `.shelf`：首页货架式大标题（18pt bold + 右侧「全部」入口）。
///
/// 未显式指定 `style` 时：带副标题或右侧文字入口的按 `.shelf`，否则按 `.index`。
public struct FilmlySectionHeader: View {
    @Environment(\.filmlyTokens) private var t

    public enum Style: Sendable {
        case index
        case shelf
    }

    private let title: String
    private let subtitle: String?
    private let trailingLabel: String?
    private let onTapTrailing: (() -> Void)?
    private let style: Style
    private let padding: EdgeInsets?
    private let trailing: AnyView?

    public init(
        _ title: String,
        subtitle: String? = nil,
        trailingLabel: String? = nil,
        style: Style? = nil,
        padding: EdgeInsets? = nil,
        trailing: AnyView? = nil,
        onTapTrailing: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailingLabel = trailingLabel
        self.onTapTrailing = onTapTrailing
        let hasShelfExtras = (subtitle?.isEmpty == false) || trailingLabel != nil
        self.style = style ?? (hasShelfExtras ? .shelf : .index)
        self.padding = padding
        self.trailing = trailing
    }

    public var body: some View {
        switch style {
        case .index:
            HStack(spacing: 0) {
                Text(title)
                    .filmlyText(size: 12, weight: .semibold, kerning: 0.35)
                    .foregroundStyle(t.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let trailing { trailing }
            }
            .padding(padding ?? EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
        case .shelf:
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 18, weight: .bold))
                        .kerning(-0.4)
                        .foregroundStyle(t.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(t.textSecondary)
                    }
                }
                Spacer()
                if let trailingLabel, let onTapTrailing {
                    Button(action: onTapTrailing) {
                        Text(trailingLabel)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if let trailing { trailing }
            }
            .padding(padding ?? EdgeInsets())
        }
    }
}

/// 原版 `FilmlyBrandIcon`：应用图标（缺资源时回退为影院暗夜微渐变 + 播放三角）。
public struct FilmlyBrandIcon: View {
    @Environment(\.filmlyTokens) private var t
    private let size: CGFloat
    private let cornerRadius: CGFloat?

    public init(size: CGFloat = 28, cornerRadius: CGFloat? = nil) {
        self.size = size
        self.cornerRadius = cornerRadius
    }

    private static let assetName = "BrandIcon"

    private static let hasAsset: Bool = {
        #if canImport(UIKit)
        return UIImage(named: assetName) != nil
        #elseif canImport(AppKit)
        return NSImage(named: assetName) != nil
        #else
        return false
        #endif
    }()

    public var body: some View {
        let radius = cornerRadius ?? size * 0.24
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if Self.hasAsset {
                Image(Self.assetName)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(argb: 0xFF17_1A24), Color(argb: 0xFF28_2D3C)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    shape.strokeBorder(t.accent.opacity(0.3), lineWidth: 0.8)
                    FilmlyIcon("play.fill", size: size * 0.62)
                        .foregroundStyle(t.ratingGold)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// 分组内 0.5px 语义分隔线（对应 Flutter `Divider(height: 1, thickness: 0.5, indent: 58)`）。
public struct FilmlySectionDivider: View {
    @Environment(\.filmlyTokens) private var t
    private let indent: CGFloat

    public init(indent: CGFloat = 58) {
        self.indent = indent
    }

    public var body: some View {
        Rectangle()
            .fill(t.divider)
            .frame(height: 0.5)
            .padding(.vertical, 0.25)
            .padding(.leading, indent)
    }
}

/// 原版 `FilmlySection`：圆角 16 表层分组容器（0.6px 描边 + 卡片投影），可选标题 / 脚注。
///
/// 传入 `dividerIndent` 时会像 Flutter 版一样在子项之间自动插入 0.5px 分隔线；
/// 不传则由调用方自行用 `FilmlySectionDivider` 分隔。
public struct FilmlySection<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String?
    private let footer: String?
    private let radius: CGFloat
    private let dividerIndent: CGFloat?
    private let content: Content

    public init(
        _ title: String? = nil,
        footer: String? = nil,
        radius: CGFloat = 16,
        dividerIndent: CGFloat? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.radius = radius
        self.dividerIndent = dividerIndent
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title, !title.isEmpty {
                Text(title)
                    .filmlyText(size: 12, weight: .semibold, kerning: 0.35)
                    .foregroundStyle(t.textMuted)
                    .padding(.horizontal, 4)
                    .padding(.bottom, 8)
            }

            VStack(spacing: 0) {
                if let dividerIndent {
                    _VariadicView.Tree(FilmlyDividedRows(indent: dividerIndent, color: t.divider)) {
                        content
                    }
                } else {
                    content
                }
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .filmlyCardDecoration(radius: radius)

            if let footer, !footer.isEmpty {
                Text(footer)
                    .filmlyText(size: 11.5)
                    .foregroundStyle(t.textMuted)
                    .padding(.horizontal, 4)
                    .padding(.top, 8)
            }
        }
    }
}

private struct FilmlyDividedRows: _VariadicView_MultiViewRoot {
    let indent: CGFloat
    let color: Color

    @ViewBuilder
    func body(children: _VariadicView.Children) -> some View {
        let lastID = children.last?.id
        ForEach(children) { child in
            child
            if child.id != lastID {
                Rectangle()
                    .fill(color)
                    .frame(height: 0.5)
                    .padding(.vertical, 0.25)
                    .padding(.leading, indent)
            }
        }
    }
}

/// 原版 `FilmlyListTile`：32×32 单色圆角图标槽 + 标题/副标题 + 右侧文字/徽章/箭头，桌面端带悬停底色。
public struct FilmlyListTile: View {
    @Environment(\.filmlyTokens) private var t

    private let systemName: String
    private let title: String
    private let subtitle: String?
    private let trailingText: String?
    private let badgeText: String?
    private let badgeTone: FilmlyBadge.Tone
    private let emphasized: Bool
    private let showChevron: Bool
    private let action: (() -> Void)?
    /// 自定义右侧内容（对应 Flutter `trailing:`，提供后不再显示右侧文字与箭头）。
    private let trailing: AnyView?

    @State private var hovered = false

    public init(
        systemName: String,
        title: String,
        subtitle: String? = nil,
        trailingText: String? = nil,
        badgeText: String? = nil,
        badgeTone: FilmlyBadge.Tone = .accent,
        emphasized: Bool = false,
        showChevron: Bool = true,
        trailing: AnyView? = nil,
        action: (() -> Void)? = nil
    ) {
        self.systemName = systemName
        self.title = title
        self.subtitle = subtitle
        self.trailingText = trailingText
        self.badgeText = badgeText
        self.badgeTone = badgeTone
        self.emphasized = emphasized
        self.showChevron = showChevron
        self.trailing = trailing
        self.action = action
    }

    public var body: some View {
        Group {
            if let action {
                Button(action: action) { tileContent }
                    .buttonStyle(.plain)
            } else {
                tileContent
            }
        }
        .onHover { hovered = $0 }
    }

    private var tileContent: some View {
        HStack(spacing: 0) {
            FilmlyIconPlate(systemName: systemName, emphasized: emphasized, size: 32)
                .padding(.trailing, 12)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(title)
                        .filmlyText(size: 15, weight: .medium, kerning: -0.2)
                        .foregroundStyle(t.textPrimary)
                    if let badgeText, !badgeText.isEmpty {
                        FilmlyBadge(badgeText, tone: badgeTone)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .filmlyText(size: 12)
                        .foregroundStyle(t.textMuted)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let trailing {
                trailing
            } else {
                if let trailingText, !trailingText.isEmpty {
                    Text(trailingText)
                        .filmlyText(size: 13.5)
                        .monospacedDigit()
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                        .padding(.leading, 8)
                        .padding(.trailing, 6)
                }
                if showChevron && action != nil {
                    FilmlyIcon("chevron.right", size: 18, weight: .semibold)
                        .foregroundStyle(t.textMuted)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(hovered && action != nil ? t.surface2.opacity(0.55) : Color.clear)
        .animation(.easeOut(duration: 0.14), value: hovered)
        .contentShape(Rectangle())
    }
}

/// 单色工具圆形 / 圆角按钮，用于顶栏与轻操作入口。
/// 对应 Flutter `FilmlyCircleButton`：38×38、图标 19；移动端为圆形，桌面端为圆角 11 的方形；
/// 0.6px 描边 + 卡片投影，悬停 surface3，按压缩放 0.92。
public struct FilmlyCircleButton: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.isEnabled) private var isEnabled

    private let systemName: String
    private let size: CGFloat
    private let iconSize: CGFloat?
    private let circle: Bool?
    private let accent: Bool
    private let action: () -> Void

    @State private var hovered = false

    public init(
        systemName: String,
        size: CGFloat = 38,
        iconSize: CGFloat? = nil,
        circle: Bool? = nil,
        accent: Bool = false,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.size = size
        self.iconSize = iconSize
        self.circle = circle
        self.accent = accent
        self.action = action
    }

    public var body: some View {
        let isCircle = circle ?? FilmlyMetrics.isMobilePlatform
        let hitSide = FilmlyMetrics.isMobilePlatform ? max(44, size) : max(34, size)
        let shape = RoundedRectangle(cornerRadius: isCircle ? size / 2 : 11, style: isCircle ? .circular : .continuous)
        Button {
            FilmlyHaptics.lightImpact()
            action()
        } label: {
            FilmlyIcon(systemName, size: iconSize ?? size * 0.5)
                .foregroundStyle(accent ? t.accent : (isEnabled ? t.textPrimary : t.textMuted))
                .frame(width: size, height: size)
                .background(
                    shape
                        .fill(accent ? t.accentSoft : (hovered && isEnabled ? t.surface3 : t.surface1))
                        .shadow(color: t.cardShadowColor, radius: t.cardShadowRadius, x: 0, y: t.cardShadowY)
                )
                .overlay(
                    shape.strokeBorder(
                        accent ? t.accent.opacity(0.35) : (hovered && isEnabled ? t.borderStrong : t.borderSubtle),
                        lineWidth: FilmlyThemeTokens.borderWidth
                    )
                )
                .frame(minWidth: hitSide, minHeight: hitSide)
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.16), value: hovered)
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.92))
        .onHover { hovered = $0 }
    }
}

/// 顶栏及工具操作单色图标按钮（对应 Flutter `FilmlyIconButton`：40×40，iOS 为圆形）。
public struct FilmlyIconButton: View {
    private let systemName: String
    private let size: CGFloat
    private let action: () -> Void

    public init(systemName: String, size: CGFloat = 40, action: @escaping () -> Void) {
        self.systemName = systemName
        self.size = size
        self.action = action
    }

    public var body: some View {
        FilmlyCircleButton(systemName: systemName, size: size, iconSize: 19, action: action)
    }
}

/// 带 0.6px 描边的不透明胶囊底板。
///
/// 用「底色 → 描边色 → 内缩一圈的底色」三层填充代替 `Capsule().strokeBorder`：
/// 后者在胶囊落在非整数像素位置时，会在左右两端各多渲染出一条细竖线。仅适用于不透明底色。
struct FilmlyCapsulePlate: View {
    let fill: Color
    let border: Color
    var lineWidth: CGFloat = FilmlyThemeTokens.borderWidth
    var shadowColor: Color = .clear
    var shadowRadius: CGFloat = 0
    var shadowY: CGFloat = 0

    var body: some View {
        ZStack {
            Capsule()
                .fill(fill)
                .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
            Capsule().fill(border)
            Capsule().fill(fill).padding(lineWidth)
        }
    }
}

/// 原版 `FilmlyChip` 单色胶囊标签（支持数字徽标与选中态）。
/// 选中：primary 实底 + onPrimary 文字；未选中：surface1 + 0.6px 描边；均带卡片投影，按压缩放 0.95。
public struct FilmlyChip: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String
    private let systemImage: String?
    private let count: Int?
    private let selected: Bool
    private let action: () -> Void

    public init(
        _ title: String,
        systemImage: String? = nil,
        count: Int? = nil,
        selected: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.count = count
        self.selected = selected
        self.action = action
    }

    public var body: some View {
        Button {
            FilmlyHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 0) {
                if let systemImage {
                    FilmlyIcon(systemImage, size: 15)
                        .foregroundStyle(selected ? t.onPrimary : t.textSecondary)
                        .padding(.trailing, 6)
                }
                Text(title)
                    .filmlyText(size: 13, weight: selected ? .bold : .semibold, kerning: -0.1)
                    .foregroundStyle(selected ? t.onPrimary : t.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: true, vertical: false)
                if let count, count > 0 {
                    // 用 verbatim，避免本地化把 2278 显示成「2,278」。
                    Text(verbatim: String(count))
                        .font(.system(size: 11.5, weight: .medium))
                        .kerning(FilmlyTypography.defaultKerning)
                        .monospacedDigit()
                        .foregroundStyle(selected ? t.onPrimary.opacity(0.72) : t.textMuted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, 5)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(
                FilmlyCapsulePlate(
                    fill: selected ? t.primary : t.surface1,
                    border: selected ? t.primary : t.borderSubtle,
                    shadowColor: t.cardShadowColor,
                    shadowRadius: t.cardShadowRadius,
                    shadowY: t.cardShadowY
                )
            )
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.95))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 原版 `FilmlySearchField` 统一搜索输入框：高 44、圆角 14、surface1 + 0.6px 描边（移动端带卡片投影）。
public struct FilmlySearchField: View {
    @Environment(\.filmlyTokens) private var t

    @Binding private var text: String
    private let placeholder: String
    private let focused: FocusState<Bool>.Binding?
    private let fieldIdentifier: String?
    private let onSubmit: (() -> Void)?

    public init(
        text: Binding<String>,
        placeholder: String = "搜索电影、剧集、演员或台词…",
        focused: FocusState<Bool>.Binding? = nil,
        fieldIdentifier: String? = nil,
        onSubmit: (() -> Void)? = nil
    ) {
        self._text = text
        self.placeholder = placeholder
        self.focused = focused
        self.fieldIdentifier = fieldIdentifier
        self.onSubmit = onSubmit
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(spacing: 9) {
            FilmlyIcon("magnifyingglass", size: 18)
                .foregroundStyle(t.textMuted)
            field
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    FilmlyIcon("xmark", size: 13, weight: .semibold)
                        .foregroundStyle(t.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(t.surface3))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(
            shape
                .fill(t.surface1)
                .shadow(
                    color: FilmlyMetrics.isMobilePlatform ? t.cardShadowColor : .clear,
                    radius: FilmlyMetrics.isMobilePlatform ? t.cardShadowRadius : 0,
                    x: 0,
                    y: FilmlyMetrics.isMobilePlatform ? t.cardShadowY : 0
                )
        )
        .overlay(shape.strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
    }

    @ViewBuilder
    private var field: some View {
        let base = TextField(
            "",
            text: $text,
            prompt: Text(placeholder)
                .font(.system(size: 14.5))
                .kerning(FilmlyTypography.inputKerning)
                .foregroundStyle(t.textMuted)
        )
        .textFieldStyle(.plain)
        .font(.system(size: 14.5))
        .foregroundStyle(t.textPrimary)
        .tint(t.accent)
        .submitLabel(.search)
        .autocorrectionDisabled()
        .onSubmit { onSubmit?() }

        if let focused, let fieldIdentifier {
            base.focused(focused).accessibilityIdentifier(fieldIdentifier)
        } else if let focused {
            base.focused(focused)
        } else if let fieldIdentifier {
            base.accessibilityIdentifier(fieldIdentifier)
        } else {
            base
        }
    }
}
