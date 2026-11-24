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
public struct FilmlyFloatingDock: View {
    @Environment(\.filmlyTokens) private var t
    @Binding public var selection: FilmlyDockTab

    public init(selection: Binding<FilmlyDockTab>) {
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 4) {
            ForEach(FilmlyDockTab.allCases) { tab in
                let active = selection == tab
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                        selection = tab
                    }
                    #if os(iOS)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: active ? tab.selectedSystemImage : tab.systemImage)
                            .font(.system(size: 17, weight: active ? .semibold : .regular))
                        Text(tab.label)
                            .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? t.dockActiveForeground : t.dockInactiveForeground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 25, style: .continuous)
                            .fill(active ? t.dockActiveFill : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(tab.accessibilityIdentifier)
                .accessibilityLabel(tab.label)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 62)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 31, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 31, style: .continuous)
                    .fill(t.dockBackground)
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 31, style: .continuous)
                .strokeBorder(t.dockBorder, lineWidth: 0.75)
        )
        .shadow(color: t.floatingShadowColor, radius: 22, x: 0, y: 10)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
    }
}
