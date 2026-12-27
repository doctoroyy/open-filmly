import OpenFilmlyCore
import SwiftUI

/// Open Filmly 100% 纯原生 Apple 多端入口（iOS 17+ / macOS 14+）。
@main
public struct OpenFilmlyApp: App {
    @State private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ShellAppDelegate.self) private var appDelegate
    #endif

    public init() {
        FilmlyLog.bootstrap()
        FilmlySentryClient.shared.installCrashHandler()
        // 启动阶段先保持上报关闭，待 AppState 异步加载已保存的诊断配置（含用户关闭上报的选择）后再启用，
        // 避免已关闭上报的用户在启动窗口内被冲刷离线队列或上报新事件。
        FilmlySentryClient.shared.setUser(FilmlySentryUser(id: FilmlyUserIdentity.shared.userId))
        FilmlySentryClient.shared.configure(dsn: "", enabled: false)
        FilmlyHangWatchdog.shared.start()
        #if canImport(MetricKit)
        FilmlyMetricKitReporter.shared.start()
        #endif
    }

    private static func scenePhaseLabel(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    public var body: some Scene {
        #if os(macOS)
        // 单一媒体库主窗口（对应 Flutter `DesktopWindow.initialize`）：
        // 隐藏标题栏保留红绿灯、最小 960×640、默认 1280×800。
        Window("Open Filmly", id: "main") {
            AppShellView()
                .environment(appState)
                .onChange(of: scenePhase, initial: true) { oldPhase, newPhase in
                    FilmlyLog.info(.lifecycle, "场景阶段变化", [
                        "from": Self.scenePhaseLabel(oldPhase),
                        "to": Self.scenePhaseLabel(newPhase),
                    ])
                    FilmlyHangWatchdog.shared.setForegroundActive(newPhase == .active)
                    if newPhase == .active {
                        FilmlyUserHeartbeat.shared.sendHeartbeatIfNeeded()
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1280, height: 800)
        .commands {
            // ⌘, 设置
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    appState.performShellCommand(.openSettings)
                }
                .keyboardShortcut(",", modifiers: [.command])
            }

            // 与 Flutter 壳层同一张快捷键表（⌃ 组合键、F11 由 `ShellKeyMonitor` 补齐；
            // ⌃⌘F 全屏与 ⌘M 最小化沿用系统「显示」「窗口」菜单的标准项）。
            CommandMenu("前往") {
                Button("首页") {
                    appState.performShellCommand(.navigate(.home))
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("最近观看") {
                    appState.performShellCommand(.navigate(.recent))
                }
                .keyboardShortcut("2", modifiers: [.command])

                Button("电影") {
                    appState.performShellCommand(.navigate(.shelf(.movie)))
                }
                .keyboardShortcut("3", modifiers: [.command])

                Button("电视剧") {
                    appState.performShellCommand(.navigate(.shelf(.tv)))
                }
                .keyboardShortcut("4", modifiers: [.command])

                Divider()

                // ⌥← 由 `ShellKeyMonitor` 处理：菜单键位会抢走输入框里的“按词左移”，故此处不绑定。
                Button("返回（⌥←）") {
                    appState.performShellCommand(.back)
                }

                Divider()

                Button("全局搜索") {
                    appState.performShellCommand(.openSearch)
                }
                .keyboardShortcut("f", modifiers: [.command])

                Button("命令面板") {
                    appState.performShellCommand(.toggleCommandPalette)
                }
                .keyboardShortcut("k", modifiers: [.command])
            }
        }

        // 独立桌面播放窗口：拥有隔离的 NSWindow、原生全屏与置顶状态，绝不改变媒体库主窗口的窗口尺寸或全屏状态。
        Window("播放器", id: "player") {
            MacPlayerWindowRoot()
                .environment(appState)
                .environment(\.filmlyTokens, .cinemaDark)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1120, height: 660)
        #else
        WindowGroup {
            AppShellView()
                .environment(appState)
                .onChange(of: scenePhase, initial: true) { oldPhase, newPhase in
                    FilmlyLog.info(.lifecycle, "场景阶段变化", [
                        "from": Self.scenePhaseLabel(oldPhase),
                        "to": Self.scenePhaseLabel(newPhase),
                    ])
                    FilmlyHangWatchdog.shared.setForegroundActive(newPhase == .active)
                    if newPhase == .active {
                        FilmlyUserHeartbeat.shared.sendHeartbeatIfNeeded()
                    }
                }
        }
        #endif
    }
}

#if os(macOS)
/// macOS 独立播放窗口宿主视图：将独立的 `NSWindow` 注册到 `PlayerWindowRegistry`，并与 `appState.activePlayback` 双向同步。
private struct MacPlayerWindowRoot: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let playbackCtx = appState.activePlayback {
                PlayerView(context: playbackCtx)
                    .environment(appState)
                    .environment(\.filmlyTokens, .cinemaDark)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ShellWindowAccessor { window in
                let state = appState
                PlayerWindowRegistry.shared.register(window) {
                    if state.activePlayback != nil {
                        state.activePlayback = nil
                    }
                }
            }
        )
        .aiProPaywallHost()
        .onAppear {
            if appState.activePlayback == nil {
                dismissWindow(id: "player")
            }
        }
        .onChange(of: appState.activePlayback == nil) { _, isClosed in
            if isClosed {
                dismissWindow(id: "player")
            }
        }
    }
}
#endif
