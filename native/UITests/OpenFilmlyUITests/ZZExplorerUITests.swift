import XCTest

/// 临时探查用：按调试路由逐页导出无障碍树（验收完成后删除）。
@MainActor
final class ZZExplorerUITests: XCTestCase {
    func testDumpHierarchies() throws {
        let routes: [(String, String)] = [
            ("home", "tab:home"),
            ("sources", "tab:sources"),
            ("search", "tab:search"),
            ("me", "tab:me"),
            ("shelf_movie", "push:shelf.movie"),
            ("favorites", "tab:me,,push:favorites"),
            ("recent", "push:recent"),
            ("detail_movie", "media:demo-dune2"),
            ("detail_tv", "media:demo-severance"),
            ("config", "tab:me,,push:config"),
            ("ai_settings", "tab:me,,push:config,,push:aiSettings"),
            ("paywall", "tab:me,,push:paywall"),
            ("agent", "tab:me,,push:agent"),
            ("local_folders", "tab:sources,,push:localFolders"),
            ("add_source", "tab:sources,,push:addSource"),
            ("player", "play:demo-dune2"),
        ]
        let only = ProcessInfo.processInfo.environment["FILMLY_EXPLORE_ONLY"]
        for (name, route) in routes {
            if let only, !only.isEmpty, !only.split(separator: ",").map(String.init).contains(name) { continue }
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing", "--debug-route", route]
            app.launch()
            _ = app.wait(for: .runningForeground, timeout: 10)
            Thread.sleep(forTimeInterval: 3.5)
            let text = app.debugDescription
            try? text.write(toFile: "/tmp/filmly-uitest-dump/\(name).txt", atomically: true, encoding: .utf8)
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try? png.write(to: URL(fileURLWithPath: "/tmp/filmly-uitest-dump/\(name).png"))
            app.terminate()
        }
    }
}
