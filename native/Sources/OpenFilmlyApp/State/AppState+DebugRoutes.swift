import Foundation
import OpenFilmlyCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - 调试用启动直达路由（仅 DEBUG 构建；用于截图对照验收，不影响正式行为）
//
// 用法：simctl launch <sim> com.openfilmly.openFilmly --debug-route <spec> [--debug-theme light|dark]
//   tab:home|sources|search|me        切到移动端一级 Tab
//   item:home|recent|favorites|sources|search|settings|aiSettings|agent|shelf.<movie|tv|...>   等价侧边栏/路由跳转
//   push:config|aiSettings|paywall|agent|favorites|recent|localFolders|addSource|shelf.<x>     压入二级页
//   media:<mediaId>                   打开作品详情
//   play:<mediaId>[@@<毫秒>]          直接起播（可指定起播位置）
//   playep:<showId>||<季>x<集>[@@<毫秒>] 起播指定分集
//   playbad:x                         起播一个连不上的 SMB 片源（配合 --debug-smb-port 9 验收错误态）
// 多个 spec 用 `,,` 连接按序执行。
// macOS 额外支持：--debug-window <宽x高> 设定窗口尺寸；--debug-snapshot <png路径> 在路由执行完后把主窗口内容
// 渲染成 PNG 并退出（应用内离屏渲染，不依赖屏幕录制权限）；--debug-snapshot-delay <秒> 调整等待时间（默认 4）。

extension AppState {
    @MainActor
    func applyDebugLaunchRouteIfNeeded() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--debug-theme"), idx + 1 < args.count {
            themePreference = FilmlyThemePreference.fromStorage(args[idx + 1])
        }
        var specs: [String] = []
        if let idx = args.firstIndex(of: "--debug-route"), idx + 1 < args.count {
            specs = args[idx + 1].components(separatedBy: ",,")
        }
        let snapshotPath: String? = {
            guard let idx = args.firstIndex(of: "--debug-snapshot"), idx + 1 < args.count else { return nil }
            return args[idx + 1]
        }()
        let snapshotDelay: Double = {
            guard let idx = args.firstIndex(of: "--debug-snapshot-delay"), idx + 1 < args.count else { return 4 }
            return Double(args[idx + 1]) ?? 4
        }()
        guard !specs.isEmpty || snapshotPath != nil else { return }
        Task { @MainActor in
            #if os(macOS)
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            if let idx = args.firstIndex(of: "--debug-window"), idx + 1 < args.count {
                let parts = args[idx + 1].lowercased().split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if let window = Self.debugMainWindow() {
                        window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                        window.makeKeyAndOrderFront(nil)
                    }
                }
            }
            #endif
            for spec in specs {
                try? await Task.sleep(nanoseconds: 450_000_000)
                if spec.hasPrefix("wait:") {
                    let ms = UInt64(spec.dropFirst("wait:".count)) ?? 0
                    FilmlyLog.info(.app, "调试路由等待", ["waitMs": "\(ms)"])
                    if ms > 0 {
                        try? await Task.sleep(nanoseconds: ms * 1_000_000)
                    }
                    continue
                }
                self.applyDebugRoute(spec)
            }
            #if os(macOS)
            if let snapshotPath {
                try? await Task.sleep(nanoseconds: UInt64(snapshotDelay * 1_000_000_000))
                Self.debugWriteWindowSnapshot(to: snapshotPath)
                NSApp.terminate(nil)
                // 兜底退出，防止后台任务阻止 AppKit 终止导致脚本挂起
                exit(0)
            }
            #endif
        }
        #endif
    }

    #if DEBUG && os(macOS)
    @MainActor
    private static func debugMainWindow() -> NSWindow? {
        NSApp.windows.filter { $0.contentView != nil && $0.frame.height > 200 }
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
    }

    @MainActor
    private static func debugWriteWindowSnapshot(to path: String) {
        guard let window = debugMainWindow(), let view = window.contentView?.superview ?? window.contentView else { return }
        window.displayIfNeeded()
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
    #endif

    #if DEBUG
    @MainActor
    private func applyDebugRoute(_ spec: String) {
        guard let sep = spec.firstIndex(of: ":") else { return }
        let kind = String(spec[..<sep])
        let value = String(spec[spec.index(after: sep)...])
        switch kind {
        case "tab":
            if let tab = FilmlyDockTab(rawValue: value) { shellSelectDockTab(tab) }
        case "item":
            if let item = Self.debugSidebarItem(value) { shellGo(item) }
        case "push":
            if let dest = Self.debugDestination(value) { shellPush(dest) }
        case "media":
            shellPush(.mediaDetail(value))
        case "play", "playep", "playbad":
            // play:<mediaId>[@@<起播毫秒>] / playep:<showId>||<季>x<集>[@@<毫秒>] / playbad:（不可达 SMB 片源，验收错误态）
            playerDebugPlay(kind: kind, value: value)
        case "closeplay":
            FilmlyLog.info(.playback, "调试路由触发关闭播放器")
            debugClosePlayerRequest += 1
        default:
            break
        }
    }

    private static func debugShelf(_ value: String) -> LibraryShelf? {
        guard value.hasPrefix("shelf.") else { return nil }
        return LibraryShelf(rawValue: String(value.dropFirst("shelf.".count)))
    }

    private static func debugSidebarItem(_ value: String) -> MacSidebarItem? {
        if let shelf = debugShelf(value) { return .shelf(shelf) }
        switch value {
        case "home": return .home
        case "recent": return .recent
        case "favorites": return .favorites
        case "sources": return .sources
        case "search": return .search
        case "settings": return .settings
        case "aiSettings": return .aiSettings
        case "agent": return .agent
        default: return nil
        }
    }

    private static func debugDestination(_ value: String) -> AppDestination? {
        if let shelf = debugShelf(value) { return .shelfGrid(shelf) }
        switch value {
        case "config": return .config
        case "aiSettings": return .aiSettings
        case "paywall": return .paywall
        case "agent": return .agentWorkbench
        case "favorites": return .favorites
        case "recent": return .recentPlayed
        case "localFolders": return .localFolders
        case "addSource": return .addResourceSource
        default: return nil
        }
    }
    #endif
}
