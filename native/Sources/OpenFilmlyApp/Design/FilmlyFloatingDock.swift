import SwiftUI

/// iOS 主导航浮点标签枚举。
public enum FilmlyDockTab: String, CaseIterable, Identifiable, Sendable {
    case home
    case sources
    case search
    case me

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .home: return "媒体库"
        case .sources: return "资源"
        case .search: return "搜索"
        case .me: return "我的"
        }
    }

    public var systemImage: String {
        switch self {
        case .home: return "play.circle"
        case .sources: return "folder"
        case .search: return "magnifyingglass"
        case .me: return "person"
        }
    }

    public var selectedSystemImage: String {
        switch self {
        case .home: return "play.circle.fill"
        case .sources: return "folder.fill"
        case .search: return "magnifyingglass"
        case .me: return "person.fill"
        }
    }

    public var accessibilityIdentifier: String {
        "dock_tab_\(rawValue)"
    }
}

/// 自研悬浮磨砂胶囊底栏：彻底替代系统原生 UITabBar，保持暗夜黑曜石与暖纸深墨对比质感。
///
/// 对应 Flutter `FilmlyFloatingDock`：外边距 20/0/20/10（位于底部安全区之上）、高 62、圆角 31、
/// 26σ 背景模糊 + `dockBackground` + 0.75px `dockBorder` + 浮层投影；
/// 条目外边距 3×6、选中胶囊圆角 25（`dockActiveFill`，220ms easeOutCubic）、图标 20、
/// 标签 10.5pt（选中 w700 / 未选中 w500），按压缩放 0.93（110ms），点按触发选择触感。
public struct FilmlyFloatingDock: View {
    @Environment(\.filmlyTokens) private var t
    @Binding public var selection: FilmlyDockTab
    private let onSelect: ((FilmlyDockTab) -> Void)?

    public init(selection: Binding<FilmlyDockTab>, onSelect: ((FilmlyDockTab) -> Void)? = nil) {
        self._selection = selection
        self.onSelect = onSelect
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 31, style: .continuous)
        HStack(spacing: 0) {
            ForEach(FilmlyDockTab.allCases) { tab in
                let active = selection == tab
                Button {
                    FilmlyHaptics.selectionClick()
                    if let onSelect {
                        onSelect(tab)
                    } else {
                        selection = tab
                    }
                } label: {
                    VStack(spacing: 2) {
                        FilmlyIcon(active ? tab.selectedSystemImage : tab.systemImage, size: 20)
                        Text(tab.label)
                            .font(.system(size: 10.5, weight: active ? .bold : .medium))
                            .kerning(-0.1)
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? t.dockActiveForeground : t.dockInactiveForeground)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 25, style: .continuous)
                            .fill(active ? t.dockActiveFill : Color.clear)
                    )
                    .padding(.horizontal, 3)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .animation(.easeOut(duration: 0.22), value: active)
                }
                .buttonStyle(FilmlyDockTabButtonStyle())
                .accessibilityIdentifier(tab.accessibilityIdentifier)
                .accessibilityLabel(tab.label)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 62)
        .background(
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(t.dockBackground)
            }
        )
        .overlay(shape.strokeBorder(t.dockBorder, lineWidth: 0.75))
        .clipShape(shape)
        .shadow(color: t.floatingShadowColor, radius: t.floatingShadowRadius, x: 0, y: t.floatingShadowY)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }
}

private struct FilmlyDockTabButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}
