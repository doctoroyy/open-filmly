import OpenFilmlyCore
import SwiftUI

// 搜索 / 问 Filmly / 我的 / 设置 四个页面共用的小部件（`Smc` 前缀，仅这几页使用）。

// MARK: - 自动换行流式布局（对应 Flutter `Wrap`）

/// 自动换行布局：子项按固有尺寸从左到右排布，放不下则换行。
/// - `spacing`：同一行内的间距（Flutter `Wrap.spacing`）
/// - `runSpacing`：行间距（Flutter `Wrap.runSpacing`）
/// - `alignment`：每一行在主轴上的对齐（Flutter `WrapAlignment.start / center`）
struct SmcFlowLayout: Layout {
    var spacing: CGFloat = 8
    var runSpacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(maxWidth: CGFloat, sizes: [CGSize]) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (index, size) in sizes.enumerated() {
            let proposedWidth = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if !current.indices.isEmpty, proposedWidth > maxWidth {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil)) }
        let laidOut = rows(maxWidth: maxWidth, sizes: sizes)
        let height = laidOut.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, laidOut.count - 1)) * runSpacing
        let contentWidth = laidOut.map(\.width).max() ?? 0
        // 居中对齐时占满提议宽度，行内容才能相对整行居中。
        let width = (alignment == .center && maxWidth.isFinite) ? maxWidth : contentWidth
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
        var y = bounds.minY
        for row in rows(maxWidth: bounds.width, sizes: sizes) {
            var x = bounds.minX
            if alignment == .center {
                x += max(0, (bounds.width - row.width) / 2)
            } else if alignment == .trailing {
                x += max(0, bounds.width - row.width)
            }
            for index in row.indices {
                let size = sizes[index]
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + runSpacing
        }
    }
}

// MARK: - 紧凑徽标（对应 Flutter `FilmlyBadge(padding: 6×2)`）

/// 与 `FilmlyBadge` 同规格、但内边距为 6×2 的紧凑徽标（搜索结果的类型标记）。
struct SmcCompactBadge: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    var accent = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(label)
            .font(.system(size: 10.5, weight: .bold))
            .lineLimit(1)
            .smcMetrics(10.5, tracking: 0.4)
            .foregroundStyle(accent ? t.accent : t.textSecondary)
            // Flutter `Container` 的内边距会叠加描边宽度（0.6）。
            .padding(.horizontal, 6 + FilmlyThemeTokens.borderWidth)
            .padding(.vertical, 2 + FilmlyThemeTokens.borderWidth)
            .background(shape.fill(accent ? t.accentSoft : t.surface2))
            .overlay(
                shape.strokeBorder(
                    accent ? t.accent.opacity(0.30) : t.borderSubtle,
                    lineWidth: FilmlyThemeTokens.borderWidth
                )
            )
    }
}

// MARK: - 排版辅助

/// Flutter 侧是 Material 3：没有显式写 `height` / `letterSpacing` 的 `Text` 会继承 M3 默认值
///（行高 = 字号 × 1.43、字距 0.25）；输入框内文字是行高 1.5、字距 0.5。
enum SmcTypography {
    static let defaultHeight: CGFloat = 1.43
    static let defaultTracking: CGFloat = 0.25
    static let inputHeight: CGFloat = 1.5
    static let inputTracking: CGFloat = 0.5
    /// 系统字体的自然行高约为字号的 1.2 倍。
    static let naturalHeight: CGFloat = 1.2
}

extension View {
    /// 还原 Flutter 文本的行盒与字距：行高倍数多出的部分平均分到每行上下（even leading），
    /// 所以单行文本的高度也等于 `字号 × height`。
    func smcMetrics(
        _ fontSize: CGFloat,
        height: CGFloat = SmcTypography.defaultHeight,
        tracking: CGFloat = SmcTypography.defaultTracking
    ) -> some View {
        let extra = max(0, fontSize * (height - SmcTypography.naturalHeight))
        return self
            .tracking(tracking)
            .lineSpacing(extra)
            .padding(.vertical, extra / 2)
    }
}

// MARK: - 按 Flutter 实际渲染度量还原的页面组件
//
// 共享的 `FilmlyListTile` / `FilmlyTextField` 表达不了这几页需要的细节
//（标题旁可自定义的紧凑徽标、固定行数的多行输入框、Material 细箭头），所以保留页面私有版本；
// 其余控件直接用 `Design/` 里的共享组件。

/// `chevron_right` 的近似：Material 字形高度约为图标框的一半、笔画较细。
struct SmcChevron: View {
    @Environment(\.filmlyTokens) private var t
    let size: CGFloat

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size * 0.62, weight: .medium))
            .foregroundStyle(t.textMuted)
            .frame(width: size, height: size)
    }
}

/// 单色列表行（Flutter `FilmlyListTile`）：32×32 图标槽 + 标题 / 徽标 / 副标题 + 右侧文字与箭头。
struct SmcListTile<Badge: View>: View {
    @Environment(\.filmlyTokens) private var t

    let icon: String
    let title: String
    var subtitle: String?
    var trailingText: String?
    var accentIcon = false
    let onTap: () -> Void
    @ViewBuilder let badge: Badge

    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 0) {
                FilmlyIcon(icon, size: 17)
                    .foregroundStyle(accentIcon ? t.iconPlateAccentFg : t.iconPlateFg)
                    .frame(width: 32, height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(accentIcon ? t.iconPlateAccentBg : t.iconPlateBg)
                    )
                    .padding(.trailing, 12)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.system(size: 15, weight: .medium))
                            .smcMetrics(15, tracking: -0.2)
                            .foregroundStyle(t.textPrimary)
                        badge
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .smcMetrics(12)
                            .foregroundStyle(t.textMuted)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let trailingText, !trailingText.isEmpty {
                    Text(trailingText)
                        .font(.system(size: 13.5))
                        .monospacedDigit()
                        .smcMetrics(13.5)
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                        .padding(.trailing, 6)
                }
                SmcChevron(size: 18)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(hovered ? t.surface2.opacity(0.55) : Color.clear)
            .animation(.easeOut(duration: 0.14), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

extension SmcListTile where Badge == EmptyView {
    init(
        icon: String,
        title: String,
        subtitle: String? = nil,
        trailingText: String? = nil,
        accentIcon: Bool = false,
        onTap: @escaping () -> Void
    ) {
        self.init(
            icon: icon,
            title: title,
            subtitle: subtitle,
            trailingText: trailingText,
            accentIcon: accentIcon,
            onTap: onTap,
            badge: { EmptyView() }
        )
    }
}

/// 内嵌输入框（Flutter `FilmlyTextField`）：标签 12.5pt w600 + surface2 圆角 12 输入区。
/// 输入文字 14pt、行高 1.4；`lines > 1` 时固定占满该行数（对应 `maxLines` 且未给 `minLines`）。
/// 多行时每行按 18pt 计——对着 macOS 基准截图实测，4 行输入框总高 100（= 4 × 18 + 22 + 6）。
struct SmcTextField<Trailing: View>: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    @Binding var text: String
    var hint = ""
    var isSecure = false
    var lines = 1
    var identifier: String?
    @ViewBuilder let trailing: Trailing

    private static var lineHeight: CGFloat { 14 * 1.4 }
    private static var multilineLineHeight: CGFloat { 18 }

    private var contentMinHeight: CGFloat {
        lines > 1 ? Self.multilineLineHeight * CGFloat(lines) : Self.lineHeight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12.5, weight: .semibold))
                .smcMetrics(12.5)
                .foregroundStyle(t.textSecondary)
            HStack(spacing: 0) {
                field
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .tracking(SmcTypography.inputTracking)
                    .foregroundStyle(t.textPrimary)
                    .tint(t.accent)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .frame(
                        maxWidth: .infinity,
                        minHeight: contentMinHeight,
                        alignment: lines > 1 ? .topLeading : .leading
                    )
                    .padding(.vertical, 11)
                    .accessibilityIdentifier(identifier ?? label)
                trailing
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 3)
            .filmlyInsetDecoration(radius: 12)
        }
    }

    private var prompt: Text {
        Text(hint)
            .font(.system(size: 13.5))
            .tracking(SmcTypography.inputTracking)
            .foregroundStyle(t.textMuted)
    }

    @ViewBuilder
    private var field: some View {
        if isSecure {
            SecureField("", text: $text, prompt: prompt)
        } else if lines <= 1 {
            TextField("", text: $text, prompt: prompt)
        } else {
            TextField("", text: $text, prompt: prompt, axis: .vertical)
                .lineLimit(1...lines)
                .lineSpacing(max(0, Self.multilineLineHeight - 14 * SmcTypography.naturalHeight))
        }
    }
}

// MARK: - 页面度量

enum SmcMetrics {
    /// 对应 Flutter `PlatformCapabilities.isMobile`（iPhone / iPad 为 true，macOS 为 false）。
    static var isMobile: Bool { FilmlyMetrics.isMobilePlatform }

    static var horizontalPadding: CGFloat { FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile) }

    static var bottomClearance: CGFloat { FilmlyMetrics.bottomScrollClearance(isMobile: isMobile) }
}

extension View {
    /// 对应 Flutter `SafeArea(bottom: !PlatformCapabilities.isIOS)`：
    /// iOS 上滚动内容延伸到底部安全区下方（悬浮底栏盖在内容之上），其余平台保持默认。
    @ViewBuilder
    func smcExtendsUnderBottomSafeArea() -> some View {
        #if os(iOS)
        ignoresSafeArea(.container, edges: .bottom)
        #else
        self
        #endif
    }
}
