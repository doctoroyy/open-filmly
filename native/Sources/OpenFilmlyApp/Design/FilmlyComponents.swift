import SwiftUI

// MARK: - 卡片表面容器

/// Open Filmly 统一层级卡片容器（暗夜黑曜石微高光框 / 暖纸象牙卡面）。
public struct FilmlyCard<Content: View>: View {
    @Environment(\.filmlyTokens) private var t

    private let radius: CGFloat
    private let padding: CGFloat
    private let backgroundColor: Color?
    private let content: Content

    public init(
        radius: CGFloat = 16,
        padding: CGFloat = 16,
        backgroundColor: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.backgroundColor = backgroundColor
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(backgroundColor ?? t.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
            .shadow(color: t.cardShadowColor, radius: 12, x: 0, y: 4)
    }
}

// MARK: - 单色/暖调图标托盘（杜绝彩虹网格）

public struct FilmlyIconPlate: View {
    @Environment(\.filmlyTokens) private var t

    private let systemName: String
    private let emphasized: Bool
    private let size: CGFloat

    public init(systemName: String, emphasized: Bool = false, size: CGFloat = 34) {
        self.systemName = systemName
        self.emphasized = emphasized
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(emphasized ? t.iconPlateAccentBg : t.iconPlateBg)
            Image(systemName: systemName)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(emphasized ? t.iconPlateAccentFg : t.iconPlateFg)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 自定义按钮组件

public enum FilmlyButtonVariant {
    case primary
    case accent
    case secondary
    case ghost
    case danger
}

public struct FilmlyButton: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String
    private let systemImage: String?
    private let variant: FilmlyButtonVariant
    private let fullWidth: Bool
    private let action: () -> Void

    public init(
        _ title: String,
        systemImage: String? = nil,
        variant: FilmlyButtonVariant = .primary,
        fullWidth: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.variant = variant
        self.fullWidth = fullWidth
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, 16)
            .frame(height: 42)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: FilmlyThemeTokens.borderWidth)
            )
        }
        .buttonStyle(.plain)
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary: return t.onPrimary
        case .accent: return t.onAccent
        case .secondary: return t.textPrimary
        case .ghost: return t.accent
        case .danger: return t.danger
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .primary: return t.primary
        case .accent: return t.accent
        case .secondary: return t.surface2
        case .ghost: return t.accentSoft
        case .danger: return t.dangerSoft
        }
    }

    private var borderColor: Color {
        switch variant {
        case .secondary: return t.borderSubtle
        case .danger: return t.danger.opacity(0.35)
        case .ghost: return t.accent.opacity(0.28)
        default: return .clear
        }
    }
}

// MARK: - 自定义胶片琥珀/焦糖开关（禁用 iOS 原生绿开关）

public struct FilmlySwitch: View {
    @Environment(\.filmlyTokens) private var t
    @Binding private var isOn: Bool

    public init(isOn: Binding<Bool>) {
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? t.accent : t.surface3)
                    .frame(width: 48, height: 28)
                    .overlay(
                        Capsule()
                            .strokeBorder(isOn ? t.accent.opacity(0.4) : t.borderSubtle, lineWidth: 0.7)
                    )
                Circle()
                    .fill(isOn ? t.onAccent : t.textPrimary)
                    .frame(width: 22, height: 22)
                    .padding(3)
                    .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "1" : "0")
    }
}

// MARK: - 自定义胶囊分段选择器

public struct FilmlySegmentedControl<Option: Identifiable & Hashable>: View {
    @Environment(\.filmlyTokens) private var t

    private let options: [Option]
    @Binding private var selection: Option
    private let labelBuilder: (Option) -> String
    private let idBuilder: (Option) -> String

    public init(
        options: [Option],
        selection: Binding<Option>,
        idPrefix: String = "segment",
        label: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.labelBuilder = label
        self.idBuilder = { "\(idPrefix)_\($0.id)" }
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selection = option
                    }
                } label: {
                    Text(labelBuilder(option))
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? t.textPrimary : t.textSecondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? t.surface1 : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(isSelected ? t.borderSubtle : Color.clear, lineWidth: 0.6)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(idBuilder(option))
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(t.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
    }
}

// MARK: - 徽章与空状态组件

public struct FilmlyBadge: View {
    @Environment(\.filmlyTokens) private var t

    public enum Tone {
        case neutral, accent, success, danger, gold
    }

    private let text: String
    private let tone: Tone

    public init(_ text: String, tone: Tone = .neutral) {
        self.text = text
        self.tone = tone
    }

    public var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(bg))
    }

    private var fg: Color {
        switch tone {
        case .neutral: return t.textSecondary
        case .accent: return t.iconPlateAccentFg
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
        case .gold: return t.ratingGold.opacity(0.16)
        }
    }
}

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
        VStack(spacing: 12) {
            FilmlyIconPlate(systemName: icon, emphasized: true, size: 52)
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(t.textPrimary)
            Text(message)
                .font(.system(size: 13.5))
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if let actionTitle, let action {
                FilmlyButton(actionTitle, variant: .accent, action: action)
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

public struct FilmlySectionHeader: View {
    @Environment(\.filmlyTokens) private var t

    private let title: String
    private let subtitle: String?
    private let trailingLabel: String?
    private let onTapTrailing: (() -> Void)?

    public init(
        _ title: String,
        subtitle: String? = nil,
        trailingLabel: String? = nil,
        onTapTrailing: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailingLabel = trailingLabel
        self.onTapTrailing = onTapTrailing
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 18, weight: .bold))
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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(t.accent)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
