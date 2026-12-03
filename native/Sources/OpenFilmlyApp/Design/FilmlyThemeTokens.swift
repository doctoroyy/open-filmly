import SwiftUI

/// Open Filmly 外观主题偏好：默认暗夜影院，支持暖纸浅色与跟随系统。
public enum FilmlyThemePreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case dark
    case light
    case system

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dark: return "暗夜影院"
        case .light: return "暖纸浅色"
        case .system: return "跟随系统"
        }
    }

    public static func fromStorage(_ raw: String?) -> FilmlyThemePreference {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "light": return .light
        case "system": return .system
        default: return .dark
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

/// 十六进制构造 SwiftUI `Color` 辅助扩展。
public extension Color {
    init(argb: UInt32) {
        let a = Double((argb >> 24) & 0xFF) / 255.0
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    init(rgb: UInt32, opacity: Double = 1.0) {
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

/// Open Filmly 自研双主题语义 Token 系统：
/// - 暗夜影院 · 胶片琥珀（`cinemaDark`，默认）
/// - 暖纸杂志 · 焦糖墨色（`editorialLight`）
public struct FilmlyThemeTokens: Sendable {
    public let isDark: Bool
    public let canvas: Color
    public let surface1: Color
    public let surface2: Color
    public let surface3: Color
    public let dockBackground: Color
    public let dockBorder: Color
    public let dockActiveFill: Color
    public let dockActiveForeground: Color
    public let dockInactiveForeground: Color
    public let divider: Color
    public let borderSubtle: Color
    public let accent: Color
    public let accentSoft: Color
    public let onAccent: Color
    public let primary: Color
    public let onPrimary: Color
    public let textPrimary: Color
    public let textSecondary: Color
    public let textMuted: Color
    public let iconPlateBg: Color
    public let iconPlateFg: Color
    public let iconPlateAccentBg: Color
    public let iconPlateAccentFg: Color
    public let success: Color
    public let successSoft: Color
    public let danger: Color
    public let dangerSoft: Color
    public let ratingGold: Color

    public static let borderWidth: CGFloat = 0.6

    /// 默认深色主题：暗夜影院 · 胶片琥珀（Cinema Obsidian & Warm Amber）。
    public static let cinemaDark = FilmlyThemeTokens(
        isDark: true,
        canvas: Color(argb: 0xFF0A0B0E),
        surface1: Color(argb: 0xFF13151B),
        surface2: Color(argb: 0xFF1B1E26),
        surface3: Color(argb: 0xFF252934),
        dockBackground: Color(argb: 0xDF14161D),
        dockBorder: Color(argb: 0x28FFFFFF),
        dockActiveFill: Color(argb: 0x26E89B3C),
        dockActiveForeground: Color(argb: 0xFFF0A84B),
        dockInactiveForeground: Color(argb: 0xFF8A8780),
        divider: Color(argb: 0x18FFFFFF),
        borderSubtle: Color(argb: 0x1EFFFFFF),
        accent: Color(argb: 0xFFE89B3C),
        accentSoft: Color(argb: 0x24E89B3C),
        onAccent: Color(argb: 0xFF140E06),
        primary: Color(argb: 0xFFE89B3C),
        onPrimary: Color(argb: 0xFF140E06),
        textPrimary: Color(argb: 0xFFF3EFE8),
        textSecondary: Color(argb: 0xFFA09C94),
        textMuted: Color(argb: 0xFF68655F),
        iconPlateBg: Color(argb: 0xFF1E212B),
        iconPlateFg: Color(argb: 0xFFE6E1D7),
        iconPlateAccentBg: Color(argb: 0x24E89B3C),
        iconPlateAccentFg: Color(argb: 0xFFF0A84B),
        success: Color(argb: 0xFF5FB88C),
        successSoft: Color(argb: 0x205FB88C),
        danger: Color(argb: 0xFFE25D52),
        dangerSoft: Color(argb: 0x20E25D52),
        ratingGold: Color(argb: 0xFFF0A84B)
    )

    /// 浅色主题：暖纸杂志 · 焦糖墨色（Warm Editorial Ivory & Espresso）。
    public static let editorialLight = FilmlyThemeTokens(
        isDark: false,
        canvas: Color(argb: 0xFFF5F0E7),
        surface1: Color(argb: 0xFFFCF9F3),
        surface2: Color(argb: 0xFFEBE4D7),
        surface3: Color(argb: 0xFFE0D7C7),
        dockBackground: Color(argb: 0xF0FCF9F3),
        dockBorder: Color(argb: 0x221C1814),
        dockActiveFill: Color(argb: 0x20C45B33),
        dockActiveForeground: Color(argb: 0xFFC45B33),
        dockInactiveForeground: Color(argb: 0xFF635B52),
        divider: Color(argb: 0x1A1C1814),
        borderSubtle: Color(argb: 0x161C1814),
        accent: Color(argb: 0xFFC45B33),
        accentSoft: Color(argb: 0x1BC45B33),
        onAccent: Color(argb: 0xFFFFFDF9),
        primary: Color(argb: 0xFF1A1714),
        onPrimary: Color(argb: 0xFFFCF9F3),
        textPrimary: Color(argb: 0xFF1A1714),
        textSecondary: Color(argb: 0xFF635B52),
        textMuted: Color(argb: 0xFF948B80),
        iconPlateBg: Color(argb: 0xFFEFE9DD),
        iconPlateFg: Color(argb: 0xFF2B2621),
        iconPlateAccentBg: Color(argb: 0x1FC45B33),
        iconPlateAccentFg: Color(argb: 0xFFC45B33),
        success: Color(argb: 0xFF3E8C69),
        successSoft: Color(argb: 0x1A3E8C69),
        danger: Color(argb: 0xFFC94A3D),
        dangerSoft: Color(argb: 0x1AC94A3D),
        ratingGold: Color(argb: 0xFFC78626)
    )

    public static func forScheme(_ colorScheme: ColorScheme) -> FilmlyThemeTokens {
        colorScheme == .dark ? .cinemaDark : .editorialLight
    }

    /// 卡片投影颜色（Flutter `cardShadow`：深 `0x3D000000` / 浅 `0x0D1A1714`）。
    public var cardShadowColor: Color {
        isDark ? Color(argb: 0x3D00_0000) : Color(argb: 0x0D1A_1714)
    }

    /// 浮层投影颜色（Flutter `floatingShadow`：深 `0x66000000` / 浅 `0x281A1714`）。
    public var floatingShadowColor: Color {
        isDark ? Color(argb: 0x6600_0000) : Color(argb: 0x281A_1714)
    }

    /// 卡片投影模糊半径。Flutter `blurRadius`（深 16 / 浅 12）等于 2σ，SwiftUI `radius` 约等于 σ，故取一半。
    public var cardShadowRadius: CGFloat { isDark ? 8 : 6 }
    public var cardShadowY: CGFloat { isDark ? 6 : 3 }

    /// 浮层投影模糊半径（Flutter 深 28 / 浅 24）。
    public var floatingShadowRadius: CGFloat { isDark ? 14 : 12 }
    public var floatingShadowY: CGFloat { 10 }

    /// 高强调描边（浮层胶囊、悬停卡片高光）。
    public var borderStrong: Color {
        isDark ? Color.white.opacity(0.18) : Color(argb: 0x281C_1814)
    }
}

// MARK: - 语义装饰（对应 Flutter `cardDecoration` / `floatingDecoration` / `insetDecoration`）

private struct FilmlyCardDecorationModifier: ViewModifier {
    @Environment(\.filmlyTokens) private var t
    let radius: CGFloat
    let color: Color?
    let withBorder: Bool
    let withShadow: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(
                shape
                    .fill(color ?? t.surface1)
                    .shadow(
                        color: withShadow ? t.cardShadowColor : .clear,
                        radius: withShadow ? t.cardShadowRadius : 0,
                        x: 0,
                        y: withShadow ? t.cardShadowY : 0
                    )
            )
            .overlay(
                shape.strokeBorder(withBorder ? t.borderSubtle : .clear, lineWidth: FilmlyThemeTokens.borderWidth)
            )
    }
}

private struct FilmlyFloatingDecorationModifier: ViewModifier {
    @Environment(\.filmlyTokens) private var t
    let radius: CGFloat
    let color: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(
                shape
                    .fill(color ?? t.surface1)
                    .shadow(color: t.floatingShadowColor, radius: t.floatingShadowRadius, x: 0, y: t.floatingShadowY)
            )
            .overlay(shape.strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
    }
}

private struct FilmlyInsetDecorationModifier: ViewModifier {
    @Environment(\.filmlyTokens) private var t
    let radius: CGFloat
    let color: Color?

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(color ?? t.surface2)
        )
    }
}

private struct FilmlyShadowModifier: ViewModifier {
    @Environment(\.filmlyTokens) private var t
    let floating: Bool

    func body(content: Content) -> some View {
        content.shadow(
            color: floating ? t.floatingShadowColor : t.cardShadowColor,
            radius: floating ? t.floatingShadowRadius : t.cardShadowRadius,
            x: 0,
            y: floating ? t.floatingShadowY : t.cardShadowY
        )
    }
}

public extension View {
    /// 卡片容器装饰：surface1 底 + 0.6px 语义描边 + 轻柔卡片投影。
    func filmlyCardDecoration(
        radius: CGFloat = 16,
        color: Color? = nil,
        withBorder: Bool = true,
        withShadow: Bool = true
    ) -> some View {
        modifier(
            FilmlyCardDecorationModifier(radius: radius, color: color, withBorder: withBorder, withShadow: withShadow)
        )
    }

    /// 悬浮输入栏、弹窗与独立浮层装饰。
    func filmlyFloatingDecoration(radius: CGFloat = 18, color: Color? = nil) -> some View {
        modifier(FilmlyFloatingDecorationModifier(radius: radius, color: color))
    }

    /// 内嵌输入框或卡片内子区块装饰。
    func filmlyInsetDecoration(radius: CGFloat = 12, color: Color? = nil) -> some View {
        modifier(FilmlyInsetDecorationModifier(radius: radius, color: color))
    }

    /// 仅叠加语义卡片投影。
    func filmlyCardShadow() -> some View {
        modifier(FilmlyShadowModifier(floating: false))
    }

    /// 仅叠加语义浮层投影。
    func filmlyFloatingShadow() -> some View {
        modifier(FilmlyShadowModifier(floating: true))
    }
}

/// 桌面侧边栏布局标记：macOS 恒为 true；iPad 宽度 ≥ 840 且非手机时为 true；iPhone 为 false。
/// 对应 Flutter `AppShell` 的 `useSidebar`，页面可据此选择桌面 / 移动分支。
private struct FilmlyUsesSidebarLayoutKey: EnvironmentKey {
    #if os(macOS)
    static let defaultValue: Bool = true
    #else
    static let defaultValue: Bool = false
    #endif
}

public extension EnvironmentValues {
    var filmlyUsesSidebarLayout: Bool {
        get { self[FilmlyUsesSidebarLayoutKey.self] }
        set { self[FilmlyUsesSidebarLayoutKey.self] = newValue }
    }
}

private struct FilmlyThemeTokensKey: EnvironmentKey {
    static let defaultValue: FilmlyThemeTokens = .cinemaDark
}

public extension EnvironmentValues {
    var filmlyTokens: FilmlyThemeTokens {
        get { self[FilmlyThemeTokensKey.self] }
        set { self[FilmlyThemeTokensKey.self] = newValue }
    }
}
