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
        @Bindable var state = appState
        return NavigationSplitView {
            List(selection: $state.selectedMacItem) {
                Section("影院库") {
                    Label("全部媒体库", systemImage: "film.stack").tag(MacSidebarItem.home)
                    ForEach([LibraryShelf.movie, .tv, .anime, .documentary, .concert], id: \.rawValue) { shelf in
                        Label(shelf.label, systemImage: "rectangle.stack").tag(MacSidebarItem.shelf(shelf))
                    }
                }
                Section("资源与搜索") {
                    Label("资源源中心", systemImage: "externaldrive.connected.to.line.below").tag(MacSidebarItem.sources)
                    Label("片库快搜", systemImage: "magnifyingglass").tag(MacSidebarItem.search)
                    Label("我的收藏", systemImage: "heart").tag(MacSidebarItem.favorites)
                    Label("最近播放", systemImage: "clock").tag(MacSidebarItem.recent)
                }
                Section("AI 工作台") {
                    Label("Media Agent", systemImage: "sparkles").tag(MacSidebarItem.agent)
                    Label("Ask Filmly", systemImage: "text.magnifyingglass").tag(MacSidebarItem.askFilmly)
                    Label("智能合集与记忆", systemImage: "cpu").tag(MacSidebarItem.intelligence)
                }
                Section("设置与授权") {
                    Label("多模型 AI 设置", systemImage: "brain.head.profile").tag(MacSidebarItem.aiSettings)
                    Label("AI Pro 会员", systemImage: "crown").tag(MacSidebarItem.paywall)
                    Label("外观与系统设置", systemImage: "slider.horizontal.3").tag(MacSidebarItem.settings)
                }
            }
            .navigationTitle("Open Filmly")
        } detail: {
            NavigationStack(path: $state.homeNavPath) {
                macDetailRoot
                    .navigationDestination(for: AppDestination.self, destination: destinationView)
            }
        }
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
