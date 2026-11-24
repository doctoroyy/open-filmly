import OpenFilmlyCore
import SwiftUI

// MARK: - 跨端应用壳体（iOS 悬浮坞站 + macOS 212pt 侧边栏与全窗口影院播放器）

public struct AppShellView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(AppState.self) private var appState

    public init() {}

    private var tokens: FilmlyThemeTokens {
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
            iosShell(state: $state)
            #else
            macosShell(state: $state)
            #endif
        }
        .environment(\.filmlyTokens, tokens)
        .preferredColorScheme(appState.resolvedColorScheme)
        .overlay(alignment: toastAlignment) {
            if let banner = appState.statusBanner, !banner.isEmpty {
                toastBanner(banner)
            }
        }
        #if os(iOS)
        .fullScreenCover(item: $state.activePlayback) { playbackCtx in
            PlayerView(context: playbackCtx)
                .environment(appState)
                .environment(\.filmlyTokens, .cinemaDark)
        }
        #endif
        .sheet(isPresented: $state.showCommandPalette) {
            commandPaletteSheet
        }
        .task {
            if !appState.isReady {
                await appState.bootstrap()
            }
        }
    }

    // MARK: - iOS 4 Tab + 悬浮胶囊坞站

    #if os(iOS)
    private func iosShell(state: Bindable<AppState>) -> some View {
        ZStack(alignment: .bottom) {
            Group {
                switch appState.selectedDockTab {
                case .home:
                    NavigationStack(path: state.homeNavPath) {
                        HomeView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                case .sources:
                    NavigationStack(path: state.sourcesNavPath) {
                        SourcesView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                case .search:
                    NavigationStack(path: state.searchNavPath) {
                        SearchAndAskView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                case .me:
                    NavigationStack(path: state.meNavPath) {
                        MeView()
                            .navigationDestination(for: AppDestination.self, destination: destinationView)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isOnRootTabPage {
                FilmlyFloatingDock(selection: state.selectedDockTab)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(tokens.canvas.ignoresSafeArea())
    }

    private var isOnRootTabPage: Bool {
        switch appState.selectedDockTab {
        case .home: return appState.homeNavPath.isEmpty
        case .sources: return appState.sourcesNavPath.isEmpty
        case .search: return appState.searchNavPath.isEmpty
        case .me: return appState.meNavPath.isEmpty
        }
    }
    #endif

    // MARK: - macOS 原版 212pt 侧边栏 + 全窗口黑底播放器覆盖层

    #if os(macOS)
    @State private var sidebarSearchText: String = ""

    private func macosShell(state: Bindable<AppState>) -> some View {
        ZStack {
            HStack(spacing: 0) {
                macSidebar
                    .frame(width: 212)
                    .frame(maxHeight: .infinity)
                    .background(tokens.surface1)
                    .overlay(
                        Rectangle()
                            .frame(width: FilmlyThemeTokens.borderWidth)
                            .foregroundStyle(tokens.divider),
                        alignment: .trailing
                    )

                NavigationStack(path: state.homeNavPath) {
                    macContentView(for: appState.selectedMacItem ?? .home)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .navigationDestination(for: AppDestination.self, destination: destinationView)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(tokens.canvas)
            }

            if let playbackCtx = appState.activePlayback {
                PlayerView(context: playbackCtx)
                    .environment(appState)
                    .environment(\.filmlyTokens, .cinemaDark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(100)
                    .transition(.opacity.animation(.easeInOut(duration: 0.18)))
            }
        }
        .background(tokens.canvas.ignoresSafeArea())
    }

    private var macSidebar: some View {
        let libraryItems: [MacSidebarItem] = [
            .home,
            .shelf(.movie),
            .shelf(.tv),
            .shelf(.anime),
            .shelf(.variety),
            .shelf(.concert),
            .shelf(.documentary),
            .shelf(.other),
            .recent,
        ]
        let agentItems: [MacSidebarItem] = [.agent, .askFilmly, .intelligence]

        return VStack(alignment: .leading, spacing: 0) {
            // 顶部品牌区
            HStack(spacing: 9) {
                FilmlyBrandIcon(size: 28)
                Text("Open Filmly")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tokens.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 12)

            // 侧边搜索框
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.textMuted)
                TextField("搜索", text: $sidebarSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(tokens.textPrimary)
                    .onSubmit {
                        appState.searchQuery = sidebarSearchText
                        appState.selectMacSidebar(.search)
                    }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tokens.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(tokens.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("媒体库")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)

                    ForEach(libraryItems) { item in
                        macSidebarRow(item)
                    }

                    Divider().overlay(tokens.divider)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                    Text("Filmly Agent")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)

                    ForEach(agentItems) { item in
                        macSidebarRow(item)
                    }
                }
                .padding(.bottom, 10)
            }

            Spacer(minLength: 0)

            Divider().overlay(tokens.divider)

            // 底部 3 个功能图标按钮（收藏 / 文件源 / 设置）
            HStack(spacing: 4) {
                macBottomButton(icon: "heart", title: "收藏", selected: appState.selectedMacItem == .favorites) {
                    appState.selectMacSidebar(.favorites)
                }
                macBottomButton(icon: "externaldrive.connected.to.line.below", title: "资源", selected: appState.selectedMacItem == .sources) {
                    appState.selectMacSidebar(.sources)
                }
                macBottomButton(icon: "gearshape", title: "设置", selected: appState.selectedMacItem == .settings) {
                    appState.selectMacSidebar(.settings)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    private func macSidebarRow(_ item: MacSidebarItem) -> some View {
        let selected = appState.selectedMacItem == item
        return Button {
            appState.selectMacSidebar(item)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.sidebarIcon)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? tokens.accent : tokens.textSecondary)
                    .frame(width: 18)

                Text(item.sidebarLabel)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? tokens.textPrimary : tokens.textSecondary)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? tokens.accentSoft : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
    }

    private func macBottomButton(icon: String, title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? tokens.accent : tokens.textSecondary)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(selected ? tokens.accent : tokens.textMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? tokens.accentSoft : Color.clear))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func macContentView(for item: MacSidebarItem) -> some View {
        switch item {
        case .home:
            HomeView()
        case .shelf(let s):
            LibraryShelfGridView(shelf: s)
        case .sources:
            SourcesView()
        case .search:
            SearchAndAskView()
        case .askFilmly:
            AskFilmlyView()
        case .agent:
            AgentWorkbenchView()
        case .intelligence:
            IntelligenceHubView()
        case .favorites:
            FavoritesAndRecentView(mode: .favorites)
        case .recent:
            FavoritesAndRecentView(mode: .recent)
        case .settings:
            ConfigView()
        case .aiSettings:
            AiProviderSettingsView()
        case .paywall:
            AiProPaywallView()
        }
    }
    #endif

    // MARK: - 统一导航目标路由

    @ViewBuilder
    private func destinationView(_ dest: AppDestination) -> some View {
        switch dest {
        case .mediaDetail(let mediaId):
            MediaDetailView(mediaId: mediaId)
        case .agentWorkbench:
            AgentWorkbenchView()
        case .askFilmly:
            AskFilmlyView()
        case .intelligenceHub:
            IntelligenceHubView()
        case .config:
            ConfigView()
        case .aiSettings:
            AiProviderSettingsView()
        case .paywall:
            AiProPaywallView()
        case .favorites:
            FavoritesAndRecentView(mode: .favorites)
        case .recentPlayed:
            FavoritesAndRecentView(mode: .recent)
        case .shelfGrid(let shelf):
            LibraryShelfGridView(shelf: shelf)
        case .smbBrowser(let source):
            SmbBrowserView(source: source)
        case .webDavBrowser(let source):
            WebDavBrowserView(source: source)
        case .embyBrowser(let source):
            EmbyBrowserView(source: source)
        case .localFolders:
            LocalFoldersView()
        }
    }

    private var toastAlignment: Alignment {
        #if os(macOS)
        return .bottomTrailing
        #else
        return .top
        #endif
    }

    private func toastBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tokens.textPrimary)
                .lineLimit(2)
            Button {
                appState.statusBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tokens.textMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().fill(tokens.surface2))
        .overlay(Capsule().strokeBorder(tokens.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
        .shadow(color: tokens.floatingShadowColor, radius: 10, y: 4)
        #if os(macOS)
        .padding(.trailing, 22)
        .padding(.bottom, 22)
        #else
        .padding(.top, 12)
        #endif
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var commandPaletteSheet: some View {
        NavigationStack {
            List {
                Button("首页") {
                    appState.showCommandPalette = false
                    #if os(macOS)
                    appState.selectMacSidebar(.home)
                    #else
                    appState.selectedDockTab = .home
                    #endif
                }
                Button("Filmly Agent 管家") {
                    appState.showCommandPalette = false
                    appState.pushDestination(.agentWorkbench)
                }
                Button("重建全库语义索引") {
                    appState.showCommandPalette = false
                    Task { await appState.rebuildIntelligenceIndex() }
                }
                Button("扫描本地媒体目录") {
                    appState.showCommandPalette = false
                    Task { await appState.scanLocalFolders() }
                }
                Button("系统设置") {
                    appState.showCommandPalette = false
                    appState.pushDestination(.config)
                }
            }
            .navigationTitle("命令面板")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { appState.showCommandPalette = false }
                }
            }
        }
        .environment(\.filmlyTokens, tokens)
    }
}

private extension MacSidebarItem {
    var sidebarLabel: String {
        switch self {
        case .home: return "首页"
        case .shelf(let s): return s.label
        case .sources: return "资源库"
        case .search: return "搜索"
        case .askFilmly: return "问 Filmly"
        case .agent: return "Filmly Agent"
        case .intelligence: return "智能中枢"
        case .favorites: return "收藏"
        case .recent: return "最近观看"
        case .settings: return "设置"
        case .aiSettings: return "AI 服务"
        case .paywall: return "AI Pro"
        }
    }

    var sidebarIcon: String {
        switch self {
        case .home: return "house.fill"
        case .shelf(let s):
            switch s {
            case .movie: return "film"
            case .tv: return "tv"
            case .anime: return "sparkles.tv"
            case .variety: return "music.mic"
            case .concert: return "music.note.list"
            case .documentary: return "globe.asia.australia"
            case .other: return "square.grid.2x2"
            }
        case .sources: return "externaldrive.connected.to.line.below"
        case .search: return "magnifyingglass"
        case .askFilmly: return "text.magnifyingglass"
        case .agent: return "sparkles"
        case .intelligence: return "cpu"
        case .favorites: return "heart"
        case .recent: return "clock"
        case .settings: return "gearshape"
        case .aiSettings: return "cpu"
        case .paywall: return "crown"
        }
    }
}
