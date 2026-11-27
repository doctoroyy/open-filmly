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

    // MARK: - 移动端：4 Tab + 悬浮胶囊坞站

    private func mobileShell(state: Bindable<AppState>) -> some View {
        let showDock = isOnRootTabPage
        return ZStack(alignment: .bottom) {
            // Tab 切换不带转场（对应 iOS 上的 `NoTransitionPage`）。
            Group {
                switch appState.selectedDockTab {
                case .home:
                    NavigationStack(path: state.homeNavPath) {
                        HomeView()
                            .shellPageChrome(fadesIn: false)
                            .navigationDestination(for: AppDestination.self) { destination in
                                destinationView(destination).shellPageChrome(fadesIn: false)
                            }
                    }
                case .sources:
                    NavigationStack(path: state.sourcesNavPath) {
                        SourcesView()
                            .shellPageChrome(fadesIn: false)
                            .navigationDestination(for: AppDestination.self) { destination in
                                destinationView(destination).shellPageChrome(fadesIn: false)
                            }
                    }
                case .search:
                    NavigationStack(path: state.searchNavPath) {
                        SearchAndAskView()
                            .shellPageChrome(fadesIn: false)
                            .navigationDestination(for: AppDestination.self) { destination in
                                destinationView(destination).shellPageChrome(fadesIn: false)
                            }
                    }
                case .me:
                    NavigationStack(path: state.meNavPath) {
                        MeView()
                            .shellPageChrome(fadesIn: false)
                            .navigationDestination(for: AppDestination.self) { destination in
                                destinationView(destination).shellPageChrome(fadesIn: false)
                            }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 仅在 4 个一级 Tab 根页面显示底部悬浮玻璃栏（模拟 iOS hidesBottomBarWhenPushed），
            // 进入详情页、分类页、设置、SMB 浏览、Agent 对话等二级页面后自动隐藏。
            // 键盘弹出时坞站留在屏幕底部被键盘遮住，而不是被顶到键盘上方（与 Flutter bottomNavigationBar 一致）。
            if showDock {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    FilmlyFloatingDock(selection: state.selectedDockTab) { tab in
                        appState.shellSelectDockTab(tab)
                    }
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: showDock)
    }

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
                .background(tokens.canvas)
            }

            #if os(macOS)
            // 窗口顶部拖拽区：距左 76（避开红绿灯）、高 30，覆盖在内容之上。
            VStack(spacing: 0) {
                ShellWindowDragArea()
                    .frame(height: 30)
                    .padding(.leading, 76)
                Spacer(minLength: 0)
            }
            .accessibilityHidden(true)

            if let playbackCtx = appState.activePlayback {
                PlayerView(context: playbackCtx)
                    .environment(appState)
                    .environment(\.filmlyTokens, .cinemaDark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(100)
                    .transition(.opacity.animation(.easeInOut(duration: 0.18)))
            }
            #endif
        }
    }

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
                .frame(maxWidth: 560)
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
            let durationNs: UInt64 = ProcessInfo.processInfo.arguments.contains("--ui-testing")
                ? 6_000_000_000
                : 4_000_000_000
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
