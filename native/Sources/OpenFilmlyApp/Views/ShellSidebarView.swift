import OpenFilmlyCore
import SwiftUI

#if os(macOS)
import AppKit
#endif

// MARK: - 侧边栏选中态（对应 Flutter `_selectedIndex` 与各 `*Selected` 标记）

@MainActor
extension AppState {
    /// 把当前内容区位置映射为 Flutter 路由路径，供侧边栏沿用原版的选中判定规则。
    var shellLocationPath: String {
        switch shellLocation {
        case .root(let item):
            return Self.shellPath(forRoot: item)
        case .destination(let destination):
            return Self.shellPath(forDestination: destination)
        }
    }

    static func shellPath(forShelf shelf: LibraryShelf) -> String {
        switch shelf {
        case .movie: return "/movies"
        case .tv: return "/tv"
        case .anime: return "/anime"
        case .variety: return "/variety"
        case .concert: return "/concert"
        case .documentary: return "/documentary"
        case .other: return "/other"
        }
    }

    static func shellPath(forRoot item: MacSidebarItem) -> String {
        switch item {
        case .home: return "/"
        case .shelf(let shelf): return shellPath(forShelf: shelf)
        case .sources: return "/sources"
        case .search: return "/search"
        case .askFilmly, .agent, .intelligence, .paywall: return "/agent"
        case .favorites: return "/favorites"
        case .recent: return "/recent"
        case .settings: return "/config"
        case .aiSettings: return "/config/ai"
        }
    }

    static func shellPath(forDestination destination: AppDestination) -> String {
        switch destination {
        case .mediaDetail: return "/media"
        case .agentWorkbench, .askFilmly, .intelligenceHub, .paywall: return "/agent"
        case .config: return "/config"
        case .aiSettings: return "/config/ai"
        case .favorites: return "/favorites"
        case .recentPlayed: return "/recent"
        case .shelfGrid(let shelf): return shellPath(forShelf: shelf)
        case .smbBrowser: return "/smb"
        case .webDavBrowser: return "/webdav"
        case .openListBrowser: return "/openlist"
        case .embyBrowser: return "/emby"
        case .localFolders: return "/sources/local"
        default:
            // 其他任务新增的目的地：约定 id 以 `sources_` 开头的归属「来源」，其余不点亮任何一级入口。
            let id = destination.id
            return id.hasPrefix("sources_") ? "/sources/\(id)" : "/_/\(id)"
        }
    }

    /// 媒体库导航项的选中下标；`-1` 表示不点亮任何一项。
    func shellSidebarSelectedIndex(paths: [String]) -> Int {
        if case .destination(.mediaDetail(let mediaId)) = shellLocation {
            // 详情页按作品类型归属：电影 → 「电影」，剧集 → 「电视剧」，其余不点亮。
            switch allMedia.first(where: { $0.id == mediaId })?.type {
            case .movie: return paths.firstIndex(of: "/movies") ?? -1
            case .tv: return paths.firstIndex(of: "/tv") ?? -1
            default: return -1
            }
        }
        let location = shellLocationPath
        for index in paths.indices.reversed() {
            let path = paths[index]
            if path == "/" {
                if location == "/" { return index }
            } else if location.hasPrefix(path) {
                return index
            }
        }
        return 0
    }
}

/// 侧边栏导航图标：形似的用 SF Symbol，其余用自绘的 Material 图标。
enum ShellSidebarIcon {
    case symbol(String)
    case glyph(FilmlyGlyph)
}

// MARK: - 桌面侧边栏

/// 常驻的 macOS 风格分栏侧边栏（品牌 + 搜索入口 + 媒体库导航 + Filmly Agent + 底部快捷图标）。
///
/// 对应 Flutter `_Sidebar`：宽 212，`surface1` 透明度 0.65（深）/ 0.45（浅）；
/// 内边距 12 / 38（macOS，给红绿灯留位）或 16 / 12 / 14。
struct ShellSidebarView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.filmlyTokens) private var t

    private struct NavItem: Identifiable {
        let icon: ShellSidebarIcon
        let label: String
        let path: String
        let target: MacSidebarItem
        var id: String { path }
    }

    private static let navItems: [NavItem] = [
        NavItem(icon: .symbol("house.fill"), label: "首页", path: "/", target: .home),
        NavItem(icon: .symbol("clock.arrow.circlepath"), label: "最近观看", path: "/recent", target: .recent),
        NavItem(icon: .symbol("movieclapper.fill"), label: "电影", path: "/movies", target: .shelf(.movie)),
        NavItem(icon: .glyph(.tv), label: "电视剧", path: "/tv", target: .shelf(.tv)),
        NavItem(icon: .glyph(.animation), label: "动漫", path: "/anime", target: .shelf(.anime)),
        NavItem(icon: .glyph(.liveTv), label: "综艺", path: "/variety", target: .shelf(.variety)),
        NavItem(icon: .symbol("music.note"), label: "演唱会", path: "/concert", target: .shelf(.concert)),
        NavItem(icon: .symbol("book.fill"), label: "纪录片", path: "/documentary", target: .shelf(.documentary)),
        NavItem(icon: .symbol("ellipsis"), label: "其他", path: "/other", target: .shelf(.other)),
    ]

    static let width: CGFloat = 212

    private var topPadding: CGFloat {
        #if os(macOS)
        return 38
        #else
        return 16
        #endif
    }

    var body: some View {
        let location = appState.shellLocationPath
        let settingsSelected = location.hasPrefix("/config")
        let favoritesSelected = location.hasPrefix("/favorites")
        // Flutter 仅判断 `/sources`，导致浏览 SMB / WebDAV / Emby 目录时误点亮「首页」；
        // 这里按移动端 `_mobileTabIndex` 的归属规则把三类浏览页一并归入「来源」。
        let sourcesSelected = ["/sources", "/smb", "/webdav", "/openlist", "/emby"].contains { location.hasPrefix($0) }
        let agentSelected = location.hasPrefix("/agent")
        let selectedIndex = appState.shellSidebarSelectedIndex(paths: Self.navItems.map(\.path))
        let navHighlightAllowed = !settingsSelected && !favoritesSelected && !sourcesSelected && !agentSelected

        VStack(alignment: .leading, spacing: 0) {
            // 品牌
            HStack(spacing: 9) {
                FilmlyBrandIcon(size: 26, cornerRadius: 7)
                Text("Open Filmly")
                    .font(.system(size: 14.5, weight: .bold))
                    .kerning(-0.3)
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.bottom, 4)

            // 搜索占位框：点击弹出全局搜索浮层
            Button {
                appState.presentGlobalSearch()
            } label: {
                HStack(spacing: 8) {
                    FilmlyIcon("magnifyingglass", size: 15)
                        .foregroundStyle(t.textMuted)
                    Text("输入影片名称搜索")
                        .font(.system(size: 12))
                        .kerning(FilmlyTypography.defaultKerning)
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.surface2))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .padding(.top, 10)
            .accessibilityIdentifier("sidebar_search")
            .accessibilityLabel("搜索")

            Text("媒体库")
                .filmlyText(size: 11, weight: .semibold, kerning: 0.3)
                .foregroundStyle(t.textMuted)
                .padding(.leading, 10)
                .padding(.bottom, 6)
                .padding(.top, 10)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(Self.navItems.enumerated()), id: \.element.id) { index, item in
                        ShellSidebarItem(
                            icon: item.icon,
                            label: item.label,
                            count: count(for: item.target),
                            selected: index == selectedIndex && navHighlightAllowed
                        ) {
                            appState.shellGo(item.target)
                        }
                        .accessibilityIdentifier("sidebar_\(item.path)")
                    }
                }
            }
            .frame(maxHeight: .infinity)

            sidebarDivider
                .padding(.top, 12)

            // 统一 AI 入口：收敛为单一「Filmly Agent」导航项，避免底栏堆砌多个 AI 图标。
            ShellSidebarItem(icon: .symbol("sparkles"), label: "Filmly Agent", count: nil, selected: agentSelected) {
                // 点击 Filmly Agent 前先核验 AI Pro 买断权益。
                appState.requireAiPro {
                    appState.shellGo(.agent)
                }
            }
            .accessibilityIdentifier("sidebar_/agent")
            .padding(.vertical, 8)

            sidebarDivider

            // 底部快捷图标仅保留核心非 AI 工具：收藏、来源、设置。
            HStack(spacing: 0) {
                ShellSidebarIconButton(icon: .symbol("heart.fill"), selected: favoritesSelected, tooltip: "收藏") {
                    appState.shellGo(.favorites)
                }
                .accessibilityIdentifier("sidebar_/favorites")
                Spacer(minLength: 0)
                ShellSidebarIconButton(icon: .glyph(.dns), selected: sourcesSelected, tooltip: "来源") {
                    appState.shellGo(.sources)
                }
                .accessibilityIdentifier("sidebar_/sources")
                Spacer(minLength: 0)
                ShellSidebarIconButton(icon: .symbol("gearshape.fill"), selected: settingsSelected, tooltip: "设置") {
                    appState.shellGo(.settings)
                }
                .accessibilityIdentifier("sidebar_/config")
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)
        }
        .padding(EdgeInsets(top: topPadding, leading: 12, bottom: 14, trailing: 12))
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(t.surface1.opacity(t.isDark ? 0.65 : 0.45).ignoresSafeArea())
    }

    private func count(for target: MacSidebarItem) -> Int? {
        switch target {
        case .recent:
            let n = appState.libraryContinueWatching.count
            return n > 0 ? n : nil
        case .shelf(let shelf):
            let n = appState.librarySnapshot.count(for: shelf)
            return n > 0 ? n : nil
        default:
            return nil
        }
    }

    private var sidebarDivider: some View {
        Rectangle()
            .fill(t.divider)
            .frame(height: 0.5)
            .padding(.vertical, 0.25)
    }
}

/// 侧边栏导航行：高 34、上下外边距 1、水平内边距 10、圆角 8；图标 17、文字 13.5。
/// 选中：`accentSoft` 底 + `accent` 前景 + w600；未选中：`textPrimary` + w500，悬停 `surface2`。
private struct ShellSidebarItem: View {
    @Environment(\.filmlyTokens) private var t

    let icon: ShellSidebarIcon
    let label: String
    let count: Int?
    let selected: Bool
    let onTap: () -> Void

    @State private var hovered = false

    var body: some View {
        let foreground = selected ? t.accent : t.textPrimary
        Button(action: onTap) {
            HStack(spacing: 10) {
                switch icon {
                case .symbol(let name): FilmlyIcon(name, size: 17)
                case .glyph(let glyph): FilmlyGlyphIcon(glyph, size: 17)
                }
                Text(label)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .kerning(FilmlyTypography.defaultKerning)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let count, count > 0 {
                    // verbatim：保持纯数字格式，不插千位逗号。
                    Text(verbatim: "\(count)")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(selected ? t.accent.opacity(0.85) : t.textMuted)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? t.accentSoft : (hovered ? t.surface2 : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 1)
        .onHover { hovered = $0 }
        .shellPointingHandCursor()
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// 侧边栏底部快捷图标按钮（带悬停态与 tooltip）。
private struct ShellSidebarIconButton: View {
    @Environment(\.filmlyTokens) private var t

    let icon: ShellSidebarIcon
    let selected: Bool
    let tooltip: String
    let onTap: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            Group {
                switch icon {
                case .symbol(let name): FilmlyIcon(name, size: 16)
                case .glyph(let glyph): FilmlyGlyphIcon(glyph, size: 16)
                }
            }
            .foregroundStyle(selected ? t.accent : (hovered ? t.textPrimary : t.textSecondary))
            .frame(width: 34, height: 34)
            .background(Circle().fill(selected ? t.accentSoft : (hovered ? t.surface2 : Color.clear)))
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.14), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .shellPointingHandCursor()
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 指针样式

private struct ShellPointingHandCursorModifier: ViewModifier {
    #if os(macOS)
    @State private var pushed = false
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .onHover { inside in
                if inside, !pushed {
                    NSCursor.pointingHand.push()
                    pushed = true
                } else if !inside, pushed {
                    NSCursor.pop()
                    pushed = false
                }
            }
            .onDisappear {
                if pushed {
                    NSCursor.pop()
                    pushed = false
                }
            }
        #else
        content
        #endif
    }
}

extension View {
    /// 悬停时显示手型指针（对应 Flutter `SystemMouseCursors.click`，仅 macOS 生效）。
    func shellPointingHandCursor() -> some View {
        modifier(ShellPointingHandCursorModifier())
    }
}
