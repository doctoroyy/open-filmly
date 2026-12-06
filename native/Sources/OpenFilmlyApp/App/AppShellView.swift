import OpenFilmlyCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 跨端应用壳体
//
// 对应 Flutter `lib/features/shell/app_shell.dart` + `lib/core/router/app_router.dart`：
// - 宽度 ≥ 840 且非手机（macOS、iPad 宽屏）：212pt 侧边栏 + 0.5px 分隔线 + 内容区；
// - 其余（iPhone、iPad 窄分屏）：4 个一级 Tab + 悬浮磨砂坞站，仅在 Tab 根页面显示坞站；
// - 全局搜索（⌘F）、命令面板（⌘K）、AI Pro 付费墙与 Snackbar 都作为壳层之上的浮层呈现；
// - 启动后自动扫描 / 补全元数据 / 静默建立智能索引。

public struct AppShellView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(AppState.self) private var appState
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    @State private var palette = ShellCommandPaletteModel()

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

        GeometryReader { geo in
            let useSidebar = Self.resolveUsesSidebar(geo)
            ZStack {
                tokens.canvas.ignoresSafeArea()

                Group {
                    if useSidebar {
                        sidebarShell(state: $state)
                    } else {
                        mobileShell(state: $state)
                    }
                }
                #if os(macOS)
                // Flutter 桌面端没有系统安全区：侧边栏自留 38pt 给红绿灯，页面自带顶部留白。
                .ignoresSafeArea(.container, edges: .top)
                #endif

                toastHost(useSidebar: useSidebar)
                overlayHost
                playerLaunchLoadingHost

                #if os(iOS)
                hardwareKeyboardShortcuts
                #endif
            }
            .environment(\.filmlyUsesSidebarLayout, useSidebar)
            .onChange(of: useSidebar, initial: true) { _, value in
                appState.shellSetUsesSidebarLayout(value)
            }
        }
        #if os(macOS)
        .frame(minWidth: ShellWindowConfigurator.minimumSize.width, minHeight: ShellWindowConfigurator.minimumSize.height)
        .background(
            ShellWindowAccessor { window in
                ShellWindowConfigurator.configure(window)
                ShellKeyMonitor.shared.attach(window: window, appState: appState, palette: palette)
            }
        )
        #endif
        .aiProPaywallHost()
        .environment(\.filmlyTokens, tokens)
        .tint(tokens.accent)
        // 状态栏 / 系统控件样式随主题切换（对应 `AnnotatedRegion<SystemUiOverlayStyle>`）。
        // iOS 不能再在根视图挂 `.preferredColorScheme`，否则切到 `.light`/`.dark` 再回 `nil` 时会锁死外观。
        #if os(macOS)
        .preferredColorScheme(appState.resolvedColorScheme)
        #elseif os(iOS)
        .onAppear {
            Self.syncWindowUserInterfaceStyle(appState.themePreference)
        }
        .onChange(of: appState.themePreference, initial: true) { _, preference in
            Self.syncWindowUserInterfaceStyle(preference)
        }
        .fullScreenCover(item: $state.activePlayback) { playbackCtx in
            PlayerView(context: playbackCtx)
                // 伴看面板里点「解锁」时，付费墙要盖在全屏播放器之上（多个宿主并存时只有最上层渲染）。
                .aiProPaywallHost()
                .environment(appState)
                .environment(\.filmlyTokens, .cinemaDark)
        }
        #endif
        .onChange(of: appState.showCommandPalette, initial: true) { _, shown in
            if shown { palette.prepareForPresentation() }
        }
        #if os(macOS)
        .onChange(of: appState.activePlayback?.id, initial: true) { _, activeId in
            if activeId != nil {
                openWindow(id: "player")
                Task { @MainActor in
                    PlayerWindowActions.bringToFront()
                }
            } else {
                dismissWindow(id: "player")
            }
        }
        #endif
        #if os(iOS)
        .onChange(of: appState.activePlayback != nil) { _, isPlaying in
            ShellOrientationLock.playbackPresentationDidChange(isPlaying: isPlaying)
        }
        #endif
        .task {
            palette.attach(appState)
            #if os(iOS)
            ShellOrientationLock.appState = appState
            #endif
            if !appState.isReady {
                await appState.bootstrap()
            }
            await appState.runStartupScanIfNeeded()
        }
    }

    /// SwiftUI 在从 `.light/.dark` 切回 `.preferredColorScheme(nil)` 时不会重置底层 UIWindow 外观，
    /// 这里显式同步给各窗口，确保「跟随系统」立即生效。
    #if os(iOS)
    private static func syncWindowUserInterfaceStyle(_ preference: FilmlyThemePreference) {
        let style: UIUserInterfaceStyle
        switch preference {
        case .dark: style = .dark
        case .light: style = .light
        case .system: style = .unspecified
        }
        let apply = {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
        apply()
        DispatchQueue.main.async {
            apply()
        }
    }
    #endif

    /// 手机端（最短边 < 600）即使在横屏过渡帧也绝不切出桌面侧边栏。
    private static func resolveUsesSidebar(_ geo: GeometryProxy) -> Bool {
        #if os(macOS)
        return true
        #else
        let insets = geo.safeAreaInsets
        let fullWidth = geo.size.width + insets.leading + insets.trailing
        let fullHeight = geo.size.height + insets.top + insets.bottom
        let isPhone = min(fullWidth, fullHeight) < 600
        return !isPhone && fullWidth >= 840
        #endif
    }

    // MARK: - 移动端：iOS 原生 Liquid Glass 4-Tab 底部导航栏（支持按住滑选）

    private func mobileShell(state: Bindable<AppState>) -> some View {
        #if os(iOS)
        let tabSelection = Binding<FilmlyDockTab>(
            get: { appState.selectedDockTab },
            set: { newTab in
                if appState.selectedDockTab != newTab {
                    FilmlyHaptics.selectionClick()
                }
                appState.shellSelectDockTab(newTab)
            }
        )
        return Group {
            if #available(iOS 26.0, *) {
                modernTabView(state: state, selection: tabSelection)
                    .tabBarMinimizeBehavior(.never)
            } else if #available(iOS 18.0, *) {
                modernTabView(state: state, selection: tabSelection)
            } else {
                legacyTabView(state: state, selection: tabSelection)
            }
        }
        #else
        EmptyView()
        #endif
    }

    #if os(iOS)
    @available(iOS 18.0, *)
    private func modernTabView(
        state: Bindable<AppState>,
        selection: Binding<FilmlyDockTab>
    ) -> some View {
        TabView(selection: selection) {
            Tab(
                FilmlyDockTab.home.label,
                systemImage: appState.selectedDockTab == .home ? FilmlyDockTab.home.selectedSystemImage : FilmlyDockTab.home.systemImage,
                value: FilmlyDockTab.home
            ) {
                tabRootNavigation(path: state.homeNavPath) { HomeView() }
            }
            Tab(
                FilmlyDockTab.sources.label,
                systemImage: appState.selectedDockTab == .sources ? FilmlyDockTab.sources.selectedSystemImage : FilmlyDockTab.sources.systemImage,
                value: FilmlyDockTab.sources
            ) {
                tabRootNavigation(path: state.sourcesNavPath) { SourcesView() }
            }
            Tab(
                FilmlyDockTab.search.label,
                systemImage: appState.selectedDockTab == .search ? FilmlyDockTab.search.selectedSystemImage : FilmlyDockTab.search.systemImage,
                value: FilmlyDockTab.search
            ) {
                tabRootNavigation(path: state.searchNavPath) { SearchAndAskView() }
            }
            Tab(
                FilmlyDockTab.me.label,
                systemImage: appState.selectedDockTab == .me ? FilmlyDockTab.me.selectedSystemImage : FilmlyDockTab.me.systemImage,
                value: FilmlyDockTab.me
            ) {
                tabRootNavigation(path: state.meNavPath) { MeView() }
            }
        }
    }

    private func legacyTabView(
        state: Bindable<AppState>,
        selection: Binding<FilmlyDockTab>
    ) -> some View {
        TabView(selection: selection) {
            tabRootNavigation(path: state.homeNavPath) { HomeView() }
                .tabItem {
                    Label(
                        FilmlyDockTab.home.label,
                        systemImage: appState.selectedDockTab == .home ? FilmlyDockTab.home.selectedSystemImage : FilmlyDockTab.home.systemImage
                    )
                }
                .tag(FilmlyDockTab.home)
            tabRootNavigation(path: state.sourcesNavPath) { SourcesView() }
                .tabItem {
                    Label(
                        FilmlyDockTab.sources.label,
                        systemImage: appState.selectedDockTab == .sources ? FilmlyDockTab.sources.selectedSystemImage : FilmlyDockTab.sources.systemImage
                    )
                }
                .tag(FilmlyDockTab.sources)
            tabRootNavigation(path: state.searchNavPath) { SearchAndAskView() }
                .tabItem {
                    Label(
                        FilmlyDockTab.search.label,
                        systemImage: appState.selectedDockTab == .search ? FilmlyDockTab.search.selectedSystemImage : FilmlyDockTab.search.systemImage
                    )
                }
                .tag(FilmlyDockTab.search)
            tabRootNavigation(path: state.meNavPath) { MeView() }
                .tabItem {
                    Label(
                        FilmlyDockTab.me.label,
                        systemImage: appState.selectedDockTab == .me ? FilmlyDockTab.me.selectedSystemImage : FilmlyDockTab.me.systemImage
                    )
                }
                .tag(FilmlyDockTab.me)
        }
    }

    private func tabRootNavigation<Root: View>(
        path: Binding<[AppDestination]>,
        @ViewBuilder root: () -> Root
    ) -> some View {
        NavigationStack(path: path) {
            root()
                .shellPageChrome(fadesIn: false)
                .navigationDestination(for: AppDestination.self) { destination in
                    destinationView(destination)
                        .shellPageChrome(fadesIn: false)
                        .toolbar(.hidden, for: .tabBar)
                }
        }
    }
    #endif

    private var isOnRootTabPage: Bool {
        switch appState.selectedDockTab {
        case .home: return appState.homeNavPath.isEmpty
        case .sources: return appState.sourcesNavPath.isEmpty
        case .search: return appState.searchNavPath.isEmpty
        case .me: return appState.meNavPath.isEmpty
        }
    }

    // MARK: - 桌面 / 宽屏：212pt 侧边栏 + 内容区

    private func sidebarShell(state: Bindable<AppState>) -> some View {
        let root = appState.selectedMacItem ?? .home
        return ZStack {
            HStack(spacing: 0) {
                ShellSidebarView()

                Rectangle()
                    .fill(tokens.divider)
                    .frame(width: 0.5)
                    .padding(.horizontal, 0.25)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    #if os(macOS)
                    macDesktopToolbar
                    #endif
                    NavigationStack(path: state.homeNavPath) {
                        macContentView(for: root)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .shellPageChrome()
                            .id(root.id)
                            .navigationDestination(for: AppDestination.self) { destination in
                                destinationView(destination).shellPageChrome()
                            }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(tokens.canvas)
            }

            #if os(macOS)
            // 侧边栏红绿灯右侧留出 78..212 的拖窗区（不遮挡系统红绿灯按钮热区）。
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: 78, height: 38).allowsHitTesting(false)
                    ShellWindowDragArea().frame(width: ShellSidebarView.width - 78, height: 38)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .accessibilityHidden(true)
            #endif
        }
    }

    #if os(macOS)
    /// macOS 桌面端统一顶栏：导航返回、居中拖窗热区、播放窗快捷呼出、搜索/命令面板/刷新/主题快速切换。
    private var macDesktopToolbar: some View {
        HStack(spacing: 6) {
            if appState.shellCanPop {
                HStack(spacing: 6) {
                    MacToolbarIconButton(systemName: "chevron.left", tooltip: "返回 (⌥←)", identifier: "mac_toolbar_back_button") {
                        appState.shellGoBack()
                    }
                    Text(macToolbarTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tokens.textSecondary)
                        .lineLimit(1)
                }
            } else {
                Text(macToolbarTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tokens.textSecondary)
                    .lineLimit(1)
                    .padding(.leading, 4)
            }

            ShellWindowDragArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 6) {
                if let active = appState.activePlayback {
                    Button {
                        openWindow(id: "player")
                        PlayerWindowActions.bringToFront()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.accent)
                            Text("正在播放")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(tokens.textPrimary)
                                .lineLimit(1)
                        }
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(Capsule().fill(tokens.accentSoft))
                        .overlay(Capsule().strokeBorder(tokens.accent.opacity(0.35), lineWidth: 0.6))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .shellPointingHandCursor()
                    .help("回到正在播放的窗口：\(active.media.title)")
                    .accessibilityLabel("正在播放：\(active.media.title)")
                    .accessibilityIdentifier("mac_toolbar_now_playing_button")
                }

                MacToolbarIconButton(systemName: "magnifyingglass", tooltip: "全局搜索 (⌘F)", identifier: "mac_toolbar_search_button") {
                    appState.performShellCommand(.openSearch)
                }
                MacToolbarIconButton(systemName: "command", tooltip: "命令面板 (⌘K)", identifier: "mac_toolbar_palette_button") {
                    appState.performShellCommand(.toggleCommandPalette)
                }
                MacToolbarIconButton(systemName: "arrow.clockwise", tooltip: "刷新媒体库", identifier: "mac_toolbar_refresh_button") {
                    Task {
                        let msg = await appState.refreshLibrary()
                        appState.showToast(msg)
                    }
                }
                MacToolbarIconButton(
                    systemName: tokens.isDark ? "sun.max" : "moon",
                    tooltip: tokens.isDark ? "切换暖纸浅色" : "切换暗夜影院",
                    identifier: "mac_toolbar_theme_button"
                ) {
                    let next: FilmlyThemePreference = tokens.isDark ? .light : .dark
                    Task { await appState.configSetTheme(next) }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(tokens.canvas)
        .overlay(alignment: .bottom) {
            Rectangle().fill(tokens.divider).frame(height: 0.5)
        }
    }

    private var macToolbarTitle: String {
        switch appState.shellLocation {
        case .root(let item):
            switch item {
            case .home: return "媒体库"
            case .recent: return "最近观看"
            case .shelf(let s): return s.label
            case .sources: return "文件源"
            case .search, .askFilmly: return "搜索与发现"
            case .agent, .intelligence: return "Filmly Agent"
            case .favorites: return "收藏"
            case .settings: return "设置"
            case .aiSettings: return "AI 服务"
            case .paywall: return "Filmly AI Pro"
            }
        case .destination(let dest):
            switch dest {
            case .mediaDetail(let id):
                if let media = appState.allMedia.first(where: { $0.id == id }), !media.title.isEmpty {
                    return media.title
                }
                return "影片详情"
            case .agentWorkbench: return "Filmly Agent"
            case .askFilmly: return "搜索与发现"
            case .intelligenceHub: return "Filmly Agent"
            case .config: return "设置"
            case .aiSettings: return "AI 服务"
            case .paywall: return "Filmly AI Pro"
            case .favorites: return "收藏"
            case .recentPlayed: return "最近观看"
            case .shelfGrid(let s): return s.label
            case .smbBrowser(let s): return s.name.isEmpty ? "SMB" : s.name
            case .webDavBrowser(let s): return s.name.isEmpty ? "WebDAV" : s.name
            case .openListBrowser(let s): return s.name.isEmpty ? "OpenList" : s.name
            case .embyBrowser(let s): return s.name.isEmpty ? "Emby" : s.name
            case .localFolders: return "本地目录"
            case .addResourceSource: return "添加文件源"
            case .editResourceSource(let type, let sourceId):
                return sourceId == nil ? "添加 \(type.label)" : "编辑 \(type.label)"
            }
        }
    }
    #endif

    // MARK: - 侧边栏根页面路由（等价 `context.go(...)` 的目标）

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
            // AI 路由守卫：未解锁 AI Pro 时展示整页买断门控视图，解锁后立即呈现目标页面。
            AiProRouteGuard {
                AgentWorkbenchView()
            }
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

    // MARK: - 统一导航目标路由（等价 `context.push(...)` 的目标）

    @ViewBuilder
    private func destinationView(_ dest: AppDestination) -> some View {
        switch dest {
        case .mediaDetail(let mediaId):
            MediaDetailView(mediaId: mediaId)
        case .agentWorkbench:
            // AI 路由守卫：未解锁 AI Pro 时展示整页买断门控视图，解锁后立即呈现目标页面。
            AiProRouteGuard {
                AgentWorkbenchView()
            }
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
        case .openListBrowser(let source):
            OpenListBrowserView(source: source)
        case .embyBrowser(let source):
            EmbyBrowserView(source: source)
        case .localFolders:
            LocalFoldersView()
        case .addResourceSource:
            AddResourceSourceView()
        case .editResourceSource(let type, let sourceId):
            ResourceSourceEditorView(type: type, sourceId: sourceId)
        }
    }

    // MARK: - 全局浮层：全局搜索 / 命令面板

    private var overlayHost: some View {
        ZStack {
            if appState.showGlobalSearch {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { appState.showGlobalSearch = false }
                    .transition(.opacity)
                    .accessibilityLabel("搜索")
                    .zIndex(10)
                ShellGlobalSearchView()
                    .transition(.opacity.combined(with: .offset(y: -28)))
                    .zIndex(11)
            }

            if appState.showCommandPalette {
                Color.black.opacity(0.34)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { appState.showCommandPalette = false }
                    .transition(.opacity)
                    .accessibilityLabel("Search your library")
                    .zIndex(20)
                ShellCommandPaletteView(model: palette)
                    .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                    .zIndex(21)
            }
        }
        .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.22), value: appState.showGlobalSearch)
        .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.18), value: appState.showCommandPalette)
    }

    // MARK: - 「正在打开…」播放启动加载层（对应 `withPlayerLaunchLoading`）

    @ViewBuilder
    private var playerLaunchLoadingHost: some View {
        let visible = appState.shellPlayerLaunchDepth > 0
        ZStack {
            if visible {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                    .transition(.opacity)
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.24), lineWidth: 3)
                            .padding(1.5)
                        FilmlySpinner(size: 36, lineWidth: 3, color: .white)
                    }
                    .frame(width: 36, height: 36)
                    Text("正在打开…")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.white)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(argb: 0xF01C_1C1E))
                        .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 6)
                )
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isModal)
            }
        }
        .animation(.easeOut(duration: 0.15), value: visible)
    }

    // MARK: - Snackbar（对应 `ScaffoldMessenger.showSnackBar`）

    private func toastHost(useSidebar: Bool) -> some View {
        let banner = appState.statusBanner ?? ""
        // 手机 Tab 根页面上 Snackbar 位于悬浮坞站之上。
        let bottomInset: CGFloat = (!useSidebar && isOnRootTabPage) ? 80 : (useSidebar ? 16 : 12)
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if !banner.isEmpty {
                FilmlyToast(banner) {
                    appState.statusBanner = nil
                }
                .frame(maxWidth: useSidebar ? 440 : 560)
                .padding(.horizontal, useSidebar ? 16 : 12)
                .padding(.bottom, bottomInset)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .id(banner)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeOut(duration: 0.25), value: banner)
        .task(id: "\(appState.shellToastSerial)|\(banner)") {
            guard !banner.isEmpty else { return }
            #if DEBUG
            let durationNs: UInt64 = ProcessInfo.processInfo.arguments.contains("--ui-testing")
                ? 6_000_000_000
                : 4_000_000_000
            #else
            let durationNs: UInt64 = 4_000_000_000
            #endif
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled, appState.statusBanner == banner else { return }
            appState.statusBanner = nil
        }
    }

    // MARK: - iPad 外接键盘快捷键

    #if os(iOS)
    /// iPadOS 外接键盘快捷键（macOS 由 `ShellKeyMonitor` 与菜单命令实现同一张表）。
    private var hardwareKeyboardShortcuts: some View {
        Group {
            Button("全局搜索") { appState.performShellCommand(.openSearch) }
                .keyboardShortcut("f", modifiers: .command)
            Button("命令面板") { appState.performShellCommand(.toggleCommandPalette) }
                .keyboardShortcut("k", modifiers: .command)
            Button("设置") { appState.performShellCommand(.openSettings) }
                .keyboardShortcut(",", modifiers: .command)
            Button("首页") { appState.performShellCommand(.navigate(.home)) }
                .keyboardShortcut("1", modifiers: .command)
            Button("最近观看") { appState.performShellCommand(.navigate(.recent)) }
                .keyboardShortcut("2", modifiers: .command)
            Button("电影") { appState.performShellCommand(.navigate(.shelf(.movie))) }
                .keyboardShortcut("3", modifiers: .command)
            Button("电视剧") { appState.performShellCommand(.navigate(.shelf(.tv))) }
                .keyboardShortcut("4", modifiers: .command)
            Button("返回") { appState.performShellCommand(.back) }
                .keyboardShortcut(.leftArrow, modifiers: .option)
        }
        .frame(width: 1, height: 1)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    #endif
}

#if os(macOS)
/// macOS 顶部工具栏图标按钮（28×28 胶囊底座 + 悬停态 + 指针样式）。
private struct MacToolbarIconButton: View {
    @Environment(\.filmlyTokens) private var t

    let systemName: String
    let tooltip: String
    let identifier: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            FilmlyIcon(systemName, size: 13.5, weight: .semibold)
                .foregroundStyle(hovered ? t.textPrimary : t.textSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovered ? t.surface2 : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(hovered ? t.borderSubtle : Color.clear, lineWidth: 0.6)
                )
                .contentShape(Rectangle())
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .shellPointingHandCursor()
        .help(tooltip)
        .accessibilityLabel(tooltip)
        .accessibilityIdentifier(identifier)
    }
}
#endif
