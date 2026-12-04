import Foundation
import OpenFilmlyCore
import SwiftUI

/// 内容区当前所在的“位置”，等价 Flutter `GoRouterState.of(context).uri.path`。
public enum ShellLocation: Equatable {
    /// 侧边栏 / Tab 根页面。
    case root(MacSidebarItem)
    /// 压栈的二级页面。
    case destination(AppDestination)
}

/// AppState 拓展：壳层导航（go / push / back）、AI Pro 付费墙入口、全局浮层与启动自动扫描。
/// 对应 Flutter `lib/features/shell/app_shell.dart` 与 `lib/core/router/app_router.dart`。
@MainActor
public extension AppState {
    // MARK: - 布局模式

    nonisolated static var shellDefaultUsesSidebarLayout: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    /// 当前内容区顶部页面。
    var shellLocation: ShellLocation {
        if usesSidebarLayout {
            if let top = homeNavPath.last { return .destination(top) }
            return .root(selectedMacItem ?? .home)
        }
        if let top = shellMobilePath.last { return .destination(top) }
        switch selectedDockTab {
        case .home: return .root(.home)
        case .sources: return .root(.sources)
        case .search: return .root(.search)
        case .me: return .root(.home)
        }
    }

    /// 移动端当前 Tab 的导航栈。
    private var shellMobilePath: [AppDestination] {
        switch selectedDockTab {
        case .home: return homeNavPath
        case .sources: return sourcesNavPath
        case .search: return searchNavPath
        case .me: return meNavPath
        }
    }

    private func shellMutateMobilePath(_ body: (inout [AppDestination]) -> Void) {
        switch selectedDockTab {
        case .home: body(&homeNavPath)
        case .sources: body(&sourcesNavPath)
        case .search: body(&searchNavPath)
        case .me: body(&meNavPath)
        }
    }

    /// 是否存在可返回的上一页（等价 `context.canPop()`）。
    var shellCanPop: Bool {
        usesSidebarLayout ? !homeNavPath.isEmpty : !shellMobilePath.isEmpty
    }

    /// 壳层在布局宽度跨越 840 断点时调用：在“侧边栏模型”与“4 Tab 模型”间迁移导航状态，
    /// 归属规则对应 Flutter `_mobileTabIndex`。
    func shellSetUsesSidebarLayout(_ value: Bool) {
        guard usesSidebarLayout != value else { return }
        if value {
            // 4 Tab → 侧边栏
            switch selectedDockTab {
            case .home:
                selectedMacItem = .home
            case .sources:
                selectedMacItem = .sources
                homeNavPath = sourcesNavPath
            case .search:
                selectedMacItem = .search
                homeNavPath = searchNavPath
            case .me:
                selectedMacItem = .home
                homeNavPath = meNavPath
            }
            sourcesNavPath.removeAll()
            searchNavPath.removeAll()
            meNavPath.removeAll()
            usesSidebarLayout = true
        } else {
            // 侧边栏 → 4 Tab
            let stack = homeNavPath
            let root = selectedMacItem ?? .home
            homeNavPath.removeAll()
            sourcesNavPath.removeAll()
            searchNavPath.removeAll()
            meNavPath.removeAll()
            switch root {
            case .home, .paywall, .askFilmly, .intelligence:
                selectedDockTab = .home
                homeNavPath = stack
            case .sources:
                selectedDockTab = .sources
                sourcesNavPath = stack
            case .search:
                selectedDockTab = .search
                searchNavPath = stack
            case .recent:
                selectedDockTab = .home
                homeNavPath = [.recentPlayed] + stack
            case .shelf(let shelf):
                if shelf == .movie || shelf == .tv {
                    selectedDockTab = .home
                    homeNavPath = [.shelfGrid(shelf)] + stack
                } else {
                    selectedDockTab = .me
                    meNavPath = [.shelfGrid(shelf)] + stack
                }
            case .favorites:
                selectedDockTab = .me
                meNavPath = [.favorites] + stack
            case .settings:
                selectedDockTab = .me
                meNavPath = [.config] + stack
            case .aiSettings:
                selectedDockTab = .me
                meNavPath = [.config, .aiSettings] + stack
            case .agent:
                selectedDockTab = .me
                meNavPath = [.agentWorkbench] + stack
            }
            selectedMacItem = .home
            usesSidebarLayout = false
        }
    }

    // MARK: - go / push / back

    /// 等价 Flutter `context.go(...)`：清空内容栈并切换根页面。
    /// 侧边栏布局下切换根页面；手机布局下映射为切换 Tab 或在当前 Tab 压栈。
    func shellGo(_ item: MacSidebarItem) {
        var target = item
        switch item {
        case .askFilmly:
            // Flutter: `/ask` → `/agent?prompt=/find`
            shellStageAgentPrompt("/find")
            target = .agent
        case .intelligence:
            // Flutter: `/intelligence` → `/agent?prompt=/audit`
            shellStageAgentPrompt("/audit")
            target = .agent
        default:
            break
        }
        FilmlyLog.info(.navigation, "shellGo", [
            "target": target.id,
            "sidebar": "\(usesSidebarLayout)",
        ])

        if usesSidebarLayout {
            shellWithoutSystemAnimation {
                homeNavPath.removeAll()
                selectedMacItem = target
            }
            switch target {
            case .home: selectedShelfFilter = nil
            case .shelf(let shelf): selectedShelfFilter = shelf
            default: break
            }
            return
        }

        switch target {
        case .home:
            selectedDockTab = .home
            homeNavPath.removeAll()
            selectedShelfFilter = nil
        case .sources:
            selectedDockTab = .sources
            sourcesNavPath.removeAll()
        case .search:
            selectedDockTab = .search
            searchNavPath.removeAll()
        case .shelf(let shelf):
            shellPush(.shelfGrid(shelf))
        case .agent:
            shellPush(.agentWorkbench)
        case .favorites:
            shellPush(.favorites)
        case .recent:
            shellPush(.recentPlayed)
        case .settings:
            shellPush(.config)
        case .aiSettings:
            shellPush(.aiSettings)
        case .paywall:
            presentAiProPaywall()
        case .askFilmly, .intelligence:
            break
        }
    }

    /// 切换移动端一级 Tab（等价 `context.go('/' | '/sources' | '/search' | '/me')`）。
    func shellSelectDockTab(_ tab: FilmlyDockTab) {
        FilmlyLog.info(.navigation, "shellSelectDockTab", ["tab": tab.rawValue])
        switch tab {
        case .home: homeNavPath.removeAll()
        case .sources: sourcesNavPath.removeAll()
        case .search: searchNavPath.removeAll()
        case .me: meNavPath.removeAll()
        }
        selectedDockTab = tab
    }

    /// 等价 Flutter `context.push(...)`：在当前内容栈上压入页面。
    func shellPush(_ destination: AppDestination) {
        FilmlyLog.info(.navigation, "shellPush", [
            "dest": destination.id,
            "sidebar": "\(usesSidebarLayout)",
        ])
        switch destination {
        case .askFilmly:
            openAgent(prompt: "/find")
            return
        case .intelligenceHub:
            openAgent(prompt: "/audit")
            return
        case .paywall:
            presentAiProPaywall()
            return
        default:
            break
        }

        if usesSidebarLayout {
            guard homeNavPath.last != destination else { return }
            // 根页面已是同一目标时不重复压栈（例如已在「设置」根页再次 push 设置）。
            if homeNavPath.isEmpty, let root = selectedMacItem, Self.shellRootItem(for: destination) == root {
                return
            }
            shellWithoutSystemAnimation {
                homeNavPath.append(destination)
            }
        } else {
            guard shellMobilePath.last != destination else { return }
            shellMutateMobilePath { $0.append(destination) }
        }
    }

    /// 等价 Flutter `context.canPop() ? context.pop() : context.go('/')`。
    func shellGoBack() {
        FilmlyLog.info(.navigation, "shellGoBack", [
            "sidebar": "\(usesSidebarLayout)",
            "depth": "\(usesSidebarLayout ? homeNavPath.count : shellMobilePath.count)",
        ])
        if usesSidebarLayout {
            if homeNavPath.isEmpty {
                shellGo(.home)
            } else {
                shellWithoutSystemAnimation {
                    _ = homeNavPath.removeLast()
                }
            }
        } else if shellMobilePath.isEmpty {
            shellSelectDockTab(.home)
        } else {
            shellMutateMobilePath { _ = $0.removeLast() }
        }
    }

    /// 仅当存在上一页时返回（⌥← 快捷键，等价 `if (context.canPop()) context.pop()`）。
    func shellPopIfPossible() {
        guard shellCanPop else { return }
        shellGoBack()
    }

    /// 侧边栏根页面与压栈目标的等价关系（同一页面的两种呈现方式）。
    static func shellRootItem(for destination: AppDestination) -> MacSidebarItem? {
        switch destination {
        case .agentWorkbench: return .agent
        case .config: return .settings
        case .aiSettings: return .aiSettings
        case .favorites: return .favorites
        case .recentPlayed: return .recent
        case .shelfGrid(let shelf): return .shelf(shelf)
        default: return nil
        }
    }

    /// macOS 的内容区转场由壳层自绘（淡入 + 轻微上移，对应 Flutter `_fadePage`），
    /// 因此压栈 / 出栈时关闭 NavigationStack 的系统滑动动画；iOS / iPadOS 保留原生侧滑转场。
    private func shellWithoutSystemAnimation(_ body: () -> Void) {
        #if os(macOS)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
        #else
        body()
        #endif
    }

    // MARK: - Filmly Agent 入口

    private func shellStageAgentPrompt(_ prompt: String?) {
        let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return }
        pendingAgentPrompt = trimmed
        shellAgentEpoch += 1
    }

    /// 等价 Flutter `context.push(agentLocation(prompt: ...))`：打开 Filmly Agent，可附带初始提示词或斜杠指令。
    /// 路由守卫（未解锁时显示整页买断门控）由壳层在目标页外包裹。
    func openAgent(prompt: String? = nil) {
        shellStageAgentPrompt(prompt)
        switch shellLocation {
        case .root(.agent), .destination(.agentWorkbench):
            return
        default:
            break
        }
        if usesSidebarLayout {
            shellWithoutSystemAnimation {
                homeNavPath.append(.agentWorkbench)
            }
        } else {
            shellMutateMobilePath { $0.append(.agentWorkbench) }
        }
    }

    /// 等价 Flutter `/ask?q=...` → `/agent?prompt=/find ...` 重定向。
    func openAskFilmly(query: String? = nil) {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        openAgent(prompt: trimmed.isEmpty ? "/find" : "/find \(trimmed)")
    }

    // MARK: - AI Pro 付费墙（等价 `AiProPaywallSheet.show(context)`）

    /// 弹出 AI Pro 付费墙；`onUnlocked` 在弹层关闭且权益已解锁时执行。
    func presentAiProPaywall(onUnlocked: (@MainActor () -> Void)? = nil) {
        shellPendingProAction = onUnlocked
        showAiProPaywall = true
    }

    /// 已解锁则立即执行 `action`；否则先弹付费墙，用户买断或恢复成功后再执行。
    func requireAiPro(_ action: @escaping @MainActor () -> Void) {
        if entitlementStore.isEntitled {
            action()
        } else {
            presentAiProPaywall(onUnlocked: action)
        }
    }

    /// 付费墙弹层关闭回调（由壳层调用）。
    func shellPaywallDidDismiss() {
        let action = shellPendingProAction
        shellPendingProAction = nil
        if entitlementStore.isEntitled {
            action?()
        }
    }

    // MARK: - 全局浮层

    /// ⌘F / 侧边栏搜索占位框 / 首页搜索入口：弹出全局搜索浮层。
    func presentGlobalSearch() {
        showCommandPalette = false
        showGlobalSearch = true
    }

    /// ⌘K：弹出（或收起）命令面板。
    func toggleCommandPalette() {
        showGlobalSearch = false
        showCommandPalette.toggle()
    }

    /// 在轻量「正在打开…」加载层下执行 `action`（通常是解析播放源 + 打开播放器），
    /// 让播放器出现前的空档不至于毫无反馈。对应 Flutter `withPlayerLaunchLoading`。
    func withPlayerLaunchLoading<T>(_ action: () async throws -> T) async rethrows -> T {
        shellPlayerLaunchDepth += 1
        defer { shellPlayerLaunchDepth = max(0, shellPlayerLaunchDepth - 1) }
        return try await action()
    }

    /// 显示一条 Snackbar（4 秒后自动消失）。
    func showToast(_ message: String) {
        statusBanner = message
        shellToastSerial += 1
    }

    // MARK: - 全局搜索 / 命令面板取数（对应 Flutter mediaSearchProvider / askFilmlyProvider）

    /// 等价 `mediaSearchProvider(query)`（Flutter `MediaRepository.search`）：
    /// 在去重后的媒体库里按关键词检索，按最近入库排序，最多 24 条。
    func shellSearchMedia(_ query: String) async throws -> [Media] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        return librarySnapshot.browse(searchTerm: term, sort: .recentlyAdded, limit: 24)
    }

    /// 等价 `recentlyWatchedMediaProvider` + `recentMediaProvider`：最近观看优先，其次最近入库，去重后最多 3 条。
    /// 取数走 `librarySnapshot`，与首页口径一致（同一剧集多来源已去重）。
    func shellRecentDestinations(limit: Int = 3) -> [Media] {
        var seen = Set<String>()
        var output: [Media] = []
        for media in libraryContinueWatching.map(\.media) + librarySnapshot.recentlyAdded {
            guard seen.insert(media.id).inserted else { continue }
            output.append(media)
            if output.count >= limit { break }
        }
        return output
    }

    // MARK: - 启动自动扫描（对应 Flutter `_runStartupScan`）

    /// 启动后增量刷新媒体库（清理垃圾条目、重新推导脏标题、可选的本地目录重扫、补全缺海报条目的元数据），
    /// 有变化时刷新界面并弹出 Snackbar，最后静默为前 40 部作品建立智能索引。全程 best-effort。
    /// 扫描本体复用首页刷新所用的 `runLibraryAutoScan()`，保证两处口径一致。
    func runStartupScanIfNeeded() async {
        guard !shellStartupScanStarted else { return }
        shellStartupScanStarted = true
        // 自动化测试（UI 测试 / 单元测试宿主）不触碰真实磁盘与网络。
        guard !isUITesting,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        #if DEBUG
        // 截图对照用的调试启动（--debug-route / --debug-snapshot）同样不触发整理与联网补全。
        let debugArgs = ProcessInfo.processInfo.arguments
        if debugArgs.contains("--debug-route") || debugArgs.contains("--debug-snapshot") { return }
        #endif
        // 内购状态已在 bootstrap 中预热；先让出首屏渲染与用户初始滑动，避免启动清洗在首帧争抢 SQLite 与主线程。
        try? await Task.sleep(nanoseconds: 800_000_000)

        // 中途失败时已完成的计数仍会保留；启动扫描是 best-effort，失败原因不打扰用户。
        let summary = await runLibraryAutoScan()
        if summary.hasChanges {
            try? await reloadAllData()
            if summary.importedItems > 0 || summary.enrichedItems > 0 {
                let enrichedNote = summary.enrichedItems > 0 ? "，补全元数据 \(summary.enrichedItems) 项" : ""
                showToast("已自动更新媒体库：新增 \(summary.importedItems) 项\(enrichedNote)")
            }
        }

        // 静默登记资产并摄取本地外挂字幕，让问 Filmly / 伴看在没有云端 ASR 时也能逐步变好。
        // 已登记过资产的条目跳过，避免每次启动都重复计算向量。
        guard let indexer else { return }
        var alreadyIndexed = Set<String>()
        if let intelligenceStore, let assets = try? await intelligenceStore.assets.fetchAll() {
            alreadyIndexed = Set(assets.map(\.mediaId))
        }
        let targets = allMedia.prefix(40).filter { !alreadyIndexed.contains($0.id) }
        for media in targets {
            if Task.isCancelled { break }
            _ = try? await indexer.indexMedia(media)
        }
        if !targets.isEmpty, let intelligenceStore,
           let profiles = try? await intelligenceStore.technicalProfiles.fetchAll() {
            technicalProfiles = Dictionary(profiles.map { ($0.mediaId, $0) }, uniquingKeysWith: { _, new in new })
        }
    }
}
