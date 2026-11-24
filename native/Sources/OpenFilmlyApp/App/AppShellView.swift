import OpenFilmlyCore
import SwiftUI

/// 跨平台应用主体外壳：
/// - iOS 17+：无原生 TabView，采用自研悬浮胶囊底栏 `FilmlyFloatingDock` 与每页独立 `NavigationStack`
/// - macOS 14+：原生 `NavigationSplitView` 影院侧边栏 + 快捷键 `Cmd+K` 命令面板
public struct AppShellView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(AppState.self) private var appState

    public init() {}

    private var effectiveTokens: FilmlyThemeTokens {
        switch appState.themePreference {
        case .dark: return .cinemaDark
        case .light: return .editorialLight
        case .system: return FilmlyThemeTokens.forScheme(systemColorScheme)
        }
    }

    public var body: some View {
        @Bindable var state = appState

        Group {
            #if os(iOS)
            iosShell
            #else
            macShell
            #endif
        }
        .environment(\.filmlyTokens, effectiveTokens)
        .tint(effectiveTokens.accent)
        .preferredColorScheme(appState.resolvedColorScheme)
        .task {
            await appState.bootstrap()
        }
        #if os(iOS)
        .fullScreenCover(item: $state.activePlayback) { playbackCtx in
            PlayerView(context: playbackCtx)
                .environment(\.filmlyTokens, effectiveTokens)
                .environment(appState)
        }
        #else
        .sheet(item: $state.activePlayback) { playbackCtx in
            PlayerView(context: playbackCtx)
                .frame(minWidth: 880, minHeight: 540)
                .environment(\.filmlyTokens, effectiveTokens)
                .environment(appState)
        }
        #endif
        .sheet(isPresented: $state.showCommandPalette) {
            CommandPaletteSheet()
                .environment(\.filmlyTokens, effectiveTokens)
                .environment(appState)
        }
    }

    #if os(iOS)
    private var iosShell: some View {
        @Bindable var state = appState
        return ZStack(alignment: .bottom) {
            Group {
                switch appState.selectedDockTab {
                case .home:
                    NavigationStack(path: $state.homeNavPath) {
                        HomeView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                case .sources:
                    NavigationStack(path: $state.sourcesNavPath) {
                        SourcesView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                case .search:
                    NavigationStack(path: $state.searchNavPath) {
                        SearchAndAskView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                case .me:
                    NavigationStack(path: $state.meNavPath) {
                        MeView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if currentNavigationStackIsEmpty {
                FilmlyFloatingDock(selection: $state.selectedDockTab)
            }
        }
        .background(effectiveTokens.canvas.ignoresSafeArea())
    }

    private var currentNavigationStackIsEmpty: Bool {
        switch appState.selectedDockTab {
        case .home: return appState.homeNavPath.isEmpty
        case .sources: return appState.sourcesNavPath.isEmpty
        case .search: return appState.searchNavPath.isEmpty
        case .me: return appState.meNavPath.isEmpty
        }
    }
    #endif

    #if os(macOS)
    private var macShell: some View {
        HStack(spacing: 0) {
            MacFilmlySidebar()

            Rectangle()
                .fill(effectiveTokens.divider)
                .frame(width: 0.5)
                .ignoresSafeArea()

            ZStack(alignment: .top) {
                if let topDestination = appState.homeNavPath.last {
                    VStack(spacing: 0) {
                        macSubpageHeader
                        destinationView(topDestination)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    macDetailRoot
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(effectiveTokens.canvas.ignoresSafeArea())
        }
        .background(effectiveTokens.canvas.ignoresSafeArea())
    }

    private var macSubpageHeader: some View {
        HStack(spacing: 12) {
            Button {
                if !appState.homeNavPath.isEmpty {
                    appState.homeNavPath.removeLast()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Text("返回")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(effectiveTokens.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(effectiveTokens.surface1))
                .overlay(
                    Capsule().strokeBorder(effectiveTokens.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("mac_back_button")

            Spacer()
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 4)
        .background(effectiveTokens.canvas)
    }

    @ViewBuilder
    private var macDetailRoot: some View {
        switch appState.selectedMacItem ?? .home {
        case .home:
            HomeView().onAppear { appState.selectedShelfFilter = nil }
        case .shelf(let s):
            HomeView().onAppear { appState.selectedShelfFilter = s }
        case .sources:
            SourcesView()
        case .search:
            SearchAndAskView(initialMode: .keyword)
        case .askFilmly:
            SearchAndAskView(initialMode: .askAi)
        case .agent:
            AgentWorkbenchView()
        case .intelligence:
            IntelligenceHubView()
        case .favorites:
            FavoritesAndRecentView(showFavoritesOnly: true)
        case .recent:
            FavoritesAndRecentView(showFavoritesOnly: false)
        case .settings:
            ConfigView()
        case .aiSettings:
            AiProviderSettingsView()
        case .paywall:
            AiProPaywallView()
        }
    }
    #endif

    @ViewBuilder
    private func destinationView(_ destination: AppDestination) -> some View {
        switch destination {
        case .mediaDetail(let mediaId):
            MediaDetailView(mediaId: mediaId)
        case .agentWorkbench:
            AgentWorkbenchView()
        case .askFilmly:
            SearchAndAskView(initialMode: .askAi)
        case .intelligenceHub:
            IntelligenceHubView()
        case .config:
            ConfigView()
        case .aiSettings:
            AiProviderSettingsView()
        case .paywall:
            AiProPaywallView()
        case .favorites:
            FavoritesAndRecentView(showFavoritesOnly: true)
        case .recentPlayed:
            FavoritesAndRecentView(showFavoritesOnly: false)
        }
    }
}

// MARK: - 全局 Cmd+K 命令面板

public struct CommandPaletteSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var query = ""

    public init() {}

    public var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filteredMedia = appState.allMedia.filter {
            trimmed.isEmpty || $0.title.lowercased().contains(trimmed)
        }.prefix(8)

        return NavigationStack {
            VStack(spacing: 14) {
                TextField("搜索影片、切换功能页或执行斜杠命令…", text: $query)
                    .textFieldStyle(.plain)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(t.surface2))
                    .foregroundStyle(t.textPrimary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(filteredMedia)) { media in
                            Button {
                                dismiss()
                                appState.pushDestination(.mediaDetail(media.id))
                            } label: {
                                HStack {
                                    Image(systemName: "film")
                                        .foregroundStyle(t.accent)
                                    Text(media.title)
                                        .foregroundStyle(t.textPrimary)
                                    Spacer()
                                    Text(media.year)
                                        .font(.caption)
                                        .foregroundStyle(t.textSecondary)
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(18)
            .background(t.canvas.ignoresSafeArea())
            .navigationTitle("快捷指令与跳片面板")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.foregroundStyle(t.accent)
                }
            }
        }
    }
}

#if os(macOS)
import AppKit

/// 原版 macOS 212pt 克制审美侧边栏（完全对齐 Flutter `app_shell.dart` 桌面结构，摒弃系统默认 SplitView 蓝条）：
/// 品牌行 -> 搜索占位 -> 单一「媒体库」9 项 -> 细线分隔 -> 统一 `Filmly Agent` 入口 -> 底部 3 工具图标。
private struct MacFilmlySidebar: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private let libraryItems: [(title: String, icon: String, item: MacSidebarItem)] = [
        ("首页", "house.fill", .home),
        ("最近观看", "clock.arrow.circlepath", .recent),
        ("电影", "film", .shelf(.movie)),
        ("电视剧", "tv", .shelf(.tv)),
        ("动漫", "wand.and.stars", .shelf(.anime)),
        ("综艺", "play.tv", .shelf(.variety)),
        ("演唱会", "music.note", .shelf(.concert)),
        ("纪录片", "book.closed", .shelf(.documentary)),
        ("其他", "ellipsis", .shelf(.other))
    ]

    var body: some View {
        let activeItem = appState.selectedMacItem ?? .home
        VStack(alignment: .leading, spacing: 0) {
            // Brand header (38pt top clearance for window traffic lights)
            HStack(spacing: 9) {
                brandBadge
                Text("Open Filmly")
                    .font(.system(size: 14.5, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.bottom, 4)

            Spacer().frame(height: 10)

            // Search placeholder button
            Button {
                appState.selectMacSidebar(.search)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(t.textMuted)
                    Text("输入影片名称搜索")
                        .font(.system(size: 12))
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(t.surface2))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .accessibilityIdentifier("mac_sidebar_search")

            Spacer().frame(height: 10)

            Text("媒体库")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(t.textMuted)
                .padding(.leading, 10)
                .padding(.bottom, 6)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(libraryItems, id: \.item.id) { entry in
                        MacSidebarRow(
                            title: entry.title,
                            systemImage: entry.icon,
                            selected: activeItem == entry.item && appState.homeNavPath.isEmpty
                        ) {
                            appState.selectMacSidebar(entry.item)
                        }
                        .accessibilityIdentifier("mac_sidebar_\(entry.item.id)")
                    }
                }
            }

            Spacer(minLength: 10)
            Rectangle().fill(t.divider).frame(height: 0.5)
            Spacer().frame(height: 8)

            // 统一单入口「Filmly Agent」
            MacSidebarRow(
                title: "Filmly Agent",
                systemImage: "sparkles",
                selected: activeItem == .agent && appState.homeNavPath.isEmpty
            ) {
                if appState.entitlementStore.isEntitled {
                    appState.selectMacSidebar(.agent)
                } else {
                    appState.selectMacSidebar(.paywall)
                }
            }
            .accessibilityIdentifier("mac_sidebar_agent")

            Spacer().frame(height: 8)
            Rectangle().fill(t.divider).frame(height: 0.5)
            Spacer().frame(height: 10)

            // 底部 3 枚工具图标：收藏、来源、设置
            HStack {
                MacSidebarIconButton(
                    systemImage: "heart.fill",
                    tooltip: "收藏",
                    selected: activeItem == .favorites && appState.homeNavPath.isEmpty
                ) {
                    appState.selectMacSidebar(.favorites)
                }
                .accessibilityIdentifier("mac_sidebar_favorites")

                Spacer()

                MacSidebarIconButton(
                    systemImage: "externaldrive.fill",
                    tooltip: "来源",
                    selected: activeItem == .sources && appState.homeNavPath.isEmpty
                ) {
                    appState.selectMacSidebar(.sources)
                }
                .accessibilityIdentifier("mac_sidebar_sources")

                Spacer()

                MacSidebarIconButton(
                    systemImage: "gearshape.fill",
                    tooltip: "设置",
                    selected: (activeItem == .settings || activeItem == .aiSettings || activeItem == .paywall) && appState.homeNavPath.isEmpty
                ) {
                    appState.selectMacSidebar(.settings)
                }
                .accessibilityIdentifier("mac_sidebar_settings")
            }
            .padding(.horizontal, 10)
        }
        .padding(.top, 38)
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .frame(width: 212)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(t.surface1.opacity(t.isDark ? 0.65 : 0.45))
    }

    @ViewBuilder
    private var brandBadge: some View {
        if let appIcon = NSApp?.applicationIconImage {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(t.accentSoft)
                Image(systemName: "film.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.accent)
            }
            .frame(width: 26, height: 26)
        }
    }
}

private struct MacSidebarRow: View {
    @Environment(\.filmlyTokens) private var t
    let title: String
    let systemImage: String
    let selected: Bool
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        let bg = selected ? t.accentSoft : (hovered ? t.surface2 : Color.clear)
        let fg = selected ? t.accent : t.textPrimary

        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(fg)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(bg))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct MacSidebarIconButton: View {
    @Environment(\.filmlyTokens) private var t
    let systemImage: String
    let tooltip: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(selected ? t.accent : t.textSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(selected ? t.accentSoft : Color.clear))
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }
}
#endif
