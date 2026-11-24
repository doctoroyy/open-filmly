import OpenFilmlyCore
import SwiftUI

/// Open Filmly 100% 纯原生 Apple 多端入口（iOS 17+ / macOS 14+）。
@main
public struct OpenFilmlyApp: App {
    @State private var appState = AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            AppShellView()
                .environment(appState)
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandMenu("Open Filmly") {
                Button("全局搜索片库") {
                    appState.selectMacSidebar(.search)
                }
                .keyboardShortcut("f", modifiers: [.command])

                Button("打开快捷指令面板") {
                    appState.showCommandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: [.command])

                Button("打开 Media Agent 工作台") {
                    appState.selectMacSidebar(.agent)
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])

                Button("打开系统设置") {
                    appState.selectMacSidebar(.settings)
                }
                .keyboardShortcut(",", modifiers: [.command])

                Divider()

                Button("暗夜影院主题") {
                    Task { await appState.setTheme(.dark) }
                }
                Button("暖纸浅色主题") {
                    Task { await appState.setTheme(.light) }
                }
            }
        }
        #endif
    }
}
