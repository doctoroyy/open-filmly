import OpenFilmlyCore
import SwiftUI

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - 壳层快捷指令（对应 Flutter `AppShell` 的 Shortcuts / Actions 表）

/// 壳层键盘快捷键对应的动作。
public enum ShellCommand {
    /// ⌘F / ⌃F：全局搜索浮层。
    case openSearch
    /// ⌘K / ⌃K：命令面板。
    case toggleCommandPalette
    /// ⌘, / ⌃,：设置。
    case openSettings
    /// ⌘1~4 / ⌃1~4：首页 / 最近观看 / 电影 / 电视剧。
    case navigate(MacSidebarItem)
    /// ⌥←：返回上一页。
    case back
    /// ⌃⌘F / F11：切换全屏。
    case toggleFullScreen
    /// ⌘M：最小化。
    case minimize
}

@MainActor
public extension AppState {
    /// 是否有模态层（播放器 / 付费墙 / 搜索浮层 / 命令面板）盖在壳层之上。
    /// Flutter 中这些层位于根导航器，壳层快捷键此时不响应。
    var shellHasBlockingOverlay: Bool {
        #if os(macOS)
        // macOS 使用独立播放窗口承载播放器，播放期间主窗口仍可响应搜索、返回与命令面板快捷键。
        showAiProPaywall || showGlobalSearch || showCommandPalette
        #else
        activePlayback != nil || showAiProPaywall || showGlobalSearch || showCommandPalette
        #endif
    }

    /// 执行一条壳层快捷指令。
    func performShellCommand(_ command: ShellCommand) {
        switch command {
        case .toggleCommandPalette:
            // 面板打开时 ⌘K 用于关闭；其余模态层之上不响应。
            if showCommandPalette {
                showCommandPalette = false
            } else if !shellHasBlockingOverlay {
                toggleCommandPalette()
            }
        case .toggleFullScreen:
            ShellWindowActions.toggleFullScreen()
        case .minimize:
            ShellWindowActions.minimize()
        case .openSearch:
            guard !shellHasBlockingOverlay else { return }
            presentGlobalSearch()
        case .openSettings:
            guard !shellHasBlockingOverlay else { return }
            shellGo(.settings)
        case .navigate(let item):
            guard !shellHasBlockingOverlay else { return }
            shellGo(item)
        case .back:
            guard !shellHasBlockingOverlay else { return }
            shellPopIfPossible()
        }
    }
}

// MARK: - 窗口操作（对应 Flutter `DesktopWindow`）

@MainActor
public enum ShellWindowActions {
    #if os(macOS)
    /// 获取媒体库主窗口（排除独立的播放器窗口，确保全屏与关闭操作不会错作用到播放窗）。
    private static var mainWindow: NSWindow? {
        if let registered = ShellKeyMonitor.shared.window {
            return registered
        }
        let playerWindow = PlayerWindowRegistry.shared.window
        if let key = NSApp.keyWindow, key !== playerWindow { return key }
        if let main = NSApp.mainWindow, main !== playerWindow { return main }
        return NSApp.windows.first { $0 !== playerWindow && $0.canBecomeMain }
    }
    #endif

    /// 切换主窗口原生全屏（macOS 走 AppKit `toggleFullScreen`，与红绿灯绿色按钮一致）。
    public static func toggleFullScreen() {
        #if os(macOS)
        mainWindow?.toggleFullScreen(nil)
        #endif
    }

    public static func minimize() {
        #if os(macOS)
        mainWindow?.miniaturize(nil)
        #endif
    }

    public static func setAlwaysOnTop(_ value: Bool) {
        #if os(macOS)
        mainWindow?.level = value ? .floating : .normal
        #endif
    }

    public static func setTitle(_ title: String) {
        #if os(macOS)
        mainWindow?.title = title
        #endif
    }

    /// 缩放（最大化）主窗口，等价双击标题栏 / 绿色按钮的 zoom。
    public static func toggleMaximize() {
        #if os(macOS)
        mainWindow?.zoom(nil)
        #endif
    }
}

/// 独立播放器窗口操作入口（macOS 仅作用于 `PlayerWindowRegistry.shared.window`，彻底隔离主窗口状态）。
@MainActor
public enum PlayerWindowActions {
    public static var isFullScreen: Bool {
        #if os(macOS)
        return PlayerWindowRegistry.shared.window?.styleMask.contains(.fullScreen) == true
        #else
        return false
        #endif
    }

    public static func toggleFullScreen() {
        #if os(macOS)
        PlayerWindowRegistry.shared.window?.toggleFullScreen(nil)
        #endif
    }

    public static func exitFullScreenIfNeeded() {
        #if os(macOS)
        guard let window = PlayerWindowRegistry.shared.window,
              window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
        #endif
    }

    public static func setAlwaysOnTop(_ value: Bool) {
        #if os(macOS)
        PlayerWindowRegistry.shared.window?.level = value ? .floating : .normal
        #endif
    }

    public static func setTitle(_ title: String) {
        #if os(macOS)
        PlayerWindowRegistry.shared.window?.title = title
        #endif
    }

    public static func bringToFront() {
        #if os(macOS)
        guard let window = PlayerWindowRegistry.shared.window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        #endif
    }

    public static func closeWindow() {
        #if os(macOS)
        PlayerWindowRegistry.shared.window?.close()
        #endif
    }
}

#if os(macOS)
/// 维护 macOS 独立播放窗口的唯一引用与生命周期通知，避免与主窗口共享 `NSWindow`。
@MainActor
public final class PlayerWindowRegistry {
    public static let shared = PlayerWindowRegistry()

    public private(set) weak var window: NSWindow?
    private weak var configuredWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    private init() {}

    public func register(_ window: NSWindow, onWillClose: @escaping @MainActor () -> Void) {
        self.window = window
        guard configuredWindow !== window else { return }
        configuredWindow = window

        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.backgroundColor = .black
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 720, height: 420)
        for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(buttonType) {
                button.isHidden = false
                button.isEnabled = true
            }
        }

        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            Task { @MainActor in
                if let self, let window {
                    self.unregisterIfMatching(window)
                }
                onWillClose()
            }
        }
    }

    public func unregisterIfMatching(_ window: NSWindow) {
        guard self.window === window || self.configuredWindow === window else { return }
        self.window = nil
        self.configuredWindow = nil
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }
}
#endif

#if os(macOS)

// MARK: - macOS：主窗口配置

/// 取得承载壳层的 NSWindow 并完成窗口配置（对应 Flutter `DesktopWindow.initialize`）：
/// 标题 “Open Filmly”、隐藏标题栏但保留红绿灯、最小尺寸 960×640。
struct ShellWindowAccessor: NSViewRepresentable {
    let onResolve: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> ShellWindowProbeView {
        let view = ShellWindowProbeView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ShellWindowProbeView, context: Context) {
        nsView.onResolve = onResolve
    }
}

final class ShellWindowProbeView: NSView {
    var onResolve: (@MainActor (NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        onResolve?(window)
    }
}

@MainActor
enum ShellWindowConfigurator {
    static let minimumSize = NSSize(width: 960, height: 640)

    static func configure(_ window: NSWindow) {
        window.title = "Open Filmly"
        // 保留系统标题栏样式掩码以确保左上角红/黄/绿三颗窗口控制按钮始终可见与可交互，
        // 同时将标题文字隐去并把标题栏融于全出血背景。
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(buttonType) {
                button.isHidden = false
                button.isEnabled = true
            }
        }
        window.contentMinSize = minimumSize
        // 恢复出的窗口若小于最小尺寸，回到 1280×800 并居中（对应 `afterFirstFrame`）。
        let content = window.contentRect(forFrameRect: window.frame).size
        if content.width < minimumSize.width || content.height < minimumSize.height {
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.center()
        }
    }
}

// MARK: - macOS：窗口顶部可拖拽区域

/// 透明的窗口拖拽区（对应 Flutter `DragToMoveArea`：距左 76、高 30，避开红绿灯）。
/// 按住拖动移动窗口，双击按系统偏好缩放 / 最小化。
struct ShellWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> ShellWindowDragNSView { ShellWindowDragNSView() }

    func updateNSView(_ nsView: ShellWindowDragNSView, context: Context) {}
}

final class ShellWindowDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize": window.miniaturize(nil)
            case "None": break
            default: window.zoom(nil)
            }
            return
        }
        window.performDrag(with: event)
    }
}

// MARK: - macOS：键盘快捷键监听

/// 主窗口级键盘监听：统一实现 Flutter 壳层的快捷键表，并为浮层提供 ↑↓ / ↵ / ⇧↵ / Esc。
///
/// 采用本地事件监听而非仅靠菜单项，是为了同时支持 ⌃ 组合键、F11，以及在搜索框聚焦时
/// 截获方向键与回车；输入法组字期间（marked text）一律放行，保证中文输入不受影响。
@MainActor
final class ShellKeyMonitor {
    static let shared = ShellKeyMonitor()

    private(set) weak var window: NSWindow?
    private weak var appState: AppState?
    private weak var palette: ShellCommandPaletteModel?
    private var monitor: Any?

    func attach(window: NSWindow, appState: AppState, palette: ShellCommandPaletteModel) {
        self.window = window
        self.appState = appState
        self.palette = palette
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            ShellKeyMonitor.shared.handle(event) ? nil : event
        }
    }

    private enum KeyCode {
        static let returnKey: UInt16 = 36
        static let keypadEnter: UInt16 = 76
        static let escape: UInt16 = 53
        static let f11: UInt16 = 103
        static let leftArrow: UInt16 = 123
        static let downArrow: UInt16 = 125
        static let upArrow: UInt16 = 126
    }

    /// 返回 true 表示事件已被消费。
    private func handle(_ event: NSEvent) -> Bool {
        guard let appState, let window, event.window === window, window.attachedSheet == nil else {
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = event.keyCode
        let textView = window.firstResponder as? NSTextView
        let composing = textView?.hasMarkedText() ?? false
        let editingText = textView != nil

        // 命令面板：方向键切换、回车打开、⇧回车继续对话、Esc / ⌘K 关闭。
        if appState.showCommandPalette, let palette {
            if key == "k", flags == [.command] || flags == [.control] {
                palette.close()
                return true
            }
            guard !composing else { return false }
            switch code {
            case KeyCode.escape:
                palette.close()
                return true
            case KeyCode.downArrow where flags.isEmpty:
                guard !palette.entries.isEmpty else { return false }
                palette.moveSelection(1)
                return true
            case KeyCode.upArrow where flags.isEmpty:
                guard !palette.entries.isEmpty else { return false }
                palette.moveSelection(-1)
                return true
            case KeyCode.returnKey, KeyCode.keypadEnter:
                if flags == [.shift] {
                    palette.openAgent()
                    return true
                }
                if flags.isEmpty {
                    palette.activateSelected()
                    return true
                }
                return false
            default:
                return false
            }
        }

        // 全局搜索浮层：Esc 关闭，其余按键交给输入框。
        if appState.showGlobalSearch {
            if code == KeyCode.escape, !composing {
                appState.showGlobalSearch = false
                return true
            }
            return false
        }

        // 窗口级指令在任何页面都可用。
        if code == KeyCode.f11, flags.isEmpty {
            appState.performShellCommand(.toggleFullScreen)
            return true
        }
        if key == "f", flags == [.command, .control] {
            appState.performShellCommand(.toggleFullScreen)
            return true
        }
        if key == "m", flags == [.command] {
            appState.performShellCommand(.minimize)
            return true
        }

        guard !appState.shellHasBlockingOverlay else { return false }

        // ⌥←：输入框聚焦时保留“按词左移”的文本编辑语义。
        if code == KeyCode.leftArrow, flags == [.option] {
            guard !editingText else { return false }
            appState.performShellCommand(.back)
            return true
        }

        // ⌘ 组合键始终生效；⌃ 组合键在输入框聚焦时让位给 Emacs 风格的文本编辑键位。
        let isCommand = flags == [.command]
        let isControl = flags == [.control] && !editingText
        guard isCommand || isControl else { return false }

        switch key {
        case "f":
            appState.performShellCommand(.openSearch)
        case "k":
            appState.performShellCommand(.toggleCommandPalette)
        case ",":
            appState.performShellCommand(.openSettings)
        case "1":
            appState.performShellCommand(.navigate(.home))
        case "2":
            appState.performShellCommand(.navigate(.recent))
        case "3":
            appState.performShellCommand(.navigate(.shelf(.movie)))
        case "4":
            appState.performShellCommand(.navigate(.shelf(.tv)))
        default:
            return false
        }
        return true
    }
}

#endif

#if os(iOS)

// MARK: - iOS：手机端非播放页锁定竖屏（对应 Flutter `main.dart` 的 `setPreferredOrientations`）

/// 手机端非播放页锁定竖屏（参考 iOS 网易爆米花），避免退出横屏播放器后卡在横屏；
/// iPad / 平板保持自由旋转；播放器打开期间手机只允许横屏（对应 `player_page.dart` 的
/// `setPreferredOrientations([landscapeLeft, landscapeRight])`），主动转向由播放器页面发起。
@MainActor
enum ShellOrientationLock {
    static weak var appState: AppState?
    static var isClosingPlayer = false
    /// 仅在播放器锁屏时钉死当前方向；日常播放保持自由竖/横屏切换。
    static var lockedOrientationMask: UIInterfaceOrientationMask?

    static var supportedOrientations: UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return .all }
        let isPlaying = appState?.activePlayback != nil
        let mask: UIInterfaceOrientationMask
        if isClosingPlayer || !isPlaying {
            mask = .portrait
        } else {
            mask = lockedOrientationMask ?? .allButUpsideDown
        }
        FilmlyLog.debug(.orientation, "查询支持方向", [
            "current": currentSceneOrientationLabel(),
            "isPlaying": "\(isPlaying)",
            "isClosing": "\(isClosingPlayer)",
            "mask": describeMask(mask),
        ])
        return mask
    }

    /// 主动在手机端切换竖屏播放与横屏全屏（仅变更窗口几何方向，不销毁播放器实例）。
    static func requestPhoneOrientation(landscape: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        lockedOrientationMask = nil
        refreshSupportedOrientationsChain()
        let target: UIInterfaceOrientationMask = landscape ? .landscape : .portrait
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { error in
                FilmlyLog.warning(.orientation, "requestPhoneOrientation 失败", [
                    "landscape": "\(landscape)",
                    "error": error.localizedDescription,
                    "current": Self.currentSceneOrientationLabel(),
                ])
            }
        }
    }

    /// 递归沿每个窗口的 `rootViewController` 与 `presentedViewController` 链通知系统重读支持方向。
    static func refreshSupportedOrientationsChain(in targetScene: UIWindowScene? = nil) {
        let scenes: [UIWindowScene] = targetScene.map { [$0] }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for windowScene in scenes {
            for window in windowScene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
        }
    }

    /// 播放器退出前先把手机端转回竖屏，避免全屏 dismiss 动画与方向旋转并发导致卡死。
    static func rotateToPortraitBeforeDismiss() async {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        isClosingPlayer = true
        refreshSupportedOrientationsChain()

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard scenes.contains(where: { !$0.interfaceOrientation.isPortrait }) else {
            FilmlyLog.info(.orientation, "旋转完成 current=\(currentSceneOrientationLabel()) waitedMs=0")
            return
        }

        FilmlyLog.info(.orientation, "dismiss 前请求转回竖屏", ["current": currentSceneOrientationLabel()])
        for windowScene in scenes where !windowScene.interfaceOrientation.isPortrait {
            windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                FilmlyLog.warning(.orientation, "rotateToPortraitBeforeDismiss 请求竖屏失败", [
                    "error": error.localizedDescription,
                    "current": Self.currentSceneOrientationLabel(),
                ])
            }
        }

        let start = ProcessInfo.processInfo.systemUptime
        var waitedMs = 0
        while waitedMs < 800 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waitedMs = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
            let allPortrait = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .allSatisfy { $0.interfaceOrientation.isPortrait }
            if allPortrait {
                FilmlyLog.info(.orientation, "旋转完成 current=\(currentSceneOrientationLabel()) waitedMs=\(waitedMs)")
                try? await Task.sleep(nanoseconds: 100_000_000)
                return
            }
        }

        FilmlyLog.warning(.orientation, "旋转等待超时 current=\(currentSceneOrientationLabel()) waitedMs=\(waitedMs)")
        try? await Task.sleep(nanoseconds: 100_000_000)
    }

    /// 播放器打开 / 关闭后让系统重新读取可用方向；关闭时仅在仍非竖屏时兜底请求转回竖屏。
    static func playbackPresentationDidChange(isPlaying: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            let current = describeOrientation(windowScene.interfaceOrientation)
            FilmlyLog.info(.orientation, "播放展示状态变更，刷新方向限制", [
                "isPlaying": "\(isPlaying)",
                "current": current,
                "mask": (isClosingPlayer || !isPlaying) ? "portrait" : "landscape",
            ])
            refreshSupportedOrientationsChain(in: windowScene)
            if !isPlaying, !windowScene.interfaceOrientation.isPortrait {
                FilmlyLog.info(.orientation, "兜底请求转回竖屏", ["current": current])
                windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { error in
                    FilmlyLog.warning(.orientation, "requestGeometryUpdate(.portrait) 失败", [
                        "error": error.localizedDescription,
                        "current": Self.currentSceneOrientationLabel(),
                    ])
                }
            }
        }
    }

    /// 关闭播放器约 1 秒后采集窗口层级、presented 链与导航栈手势状态快照。
    static func logPostDismissSnapshot() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        var windowSummaries: [String] = []
        var firstNav: UINavigationController?

        for (index, window) in windows.enumerated() {
            let rootName = window.rootViewController.map { String(describing: type(of: $0)) } ?? "nil"
            var presentedNames: [String] = []
            var cursor = window.rootViewController?.presentedViewController
            while let current = cursor {
                presentedNames.append(String(describing: type(of: current)))
                cursor = current.presentedViewController
            }
            let presentedChain = presentedNames.isEmpty ? "none" : presentedNames.joined(separator: " > ")
            let bounds = "\(Int(window.bounds.width.rounded()))x\(Int(window.bounds.height.rounded()))"
            windowSummaries.append(
                "#\(index)(key=\(window.isKeyWindow),hidden=\(window.isHidden),interact=\(window.isUserInteractionEnabled),bounds=\(bounds),root=\(rootName),presented=\(presentedChain))"
            )
            if firstNav == nil, let root = window.rootViewController {
                firstNav = findNavigationController(in: root)
            }
        }

        var meta: [String: String] = [
            "orientation": currentSceneOrientationLabel(),
            "windowCount": "\(windows.count)",
            "windows": windowSummaries.joined(separator: "; "),
        ]
        if let nav = firstNav {
            meta["navFound"] = "true"
            meta["navCount"] = "\(nav.viewControllers.count)"
            meta["transitionCoordinator"] = "\(nav.transitionCoordinator != nil)"
            meta["popEnabled"] = "\(nav.interactivePopGestureRecognizer?.isEnabled ?? false)"
            meta["popDelegate"] = nav.interactivePopGestureRecognizer?.delegate.map { String(describing: type(of: $0)) } ?? "nil"
            meta["popState"] = "\(nav.interactivePopGestureRecognizer?.state.rawValue ?? -1)"
            if #available(iOS 26.0, *) {
                meta["contentPopEnabled"] = "\(nav.interactiveContentPopGestureRecognizer?.isEnabled ?? false)"
            }
        } else {
            meta["navFound"] = "false"
        }
        FilmlyLog.info(.ui, "关闭播放器后界面快照", meta)
    }

    private static func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController {
            return nav
        }
        for child in controller.children {
            if let found = findNavigationController(in: child) {
                return found
            }
        }
        if let presented = controller.presentedViewController {
            return findNavigationController(in: presented)
        }
        return nil
    }

    static func currentSceneOrientationLabel() -> String {
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene {
                return describeOrientation(windowScene.interfaceOrientation)
            }
        }
        return "none"
    }

    static func describeOrientation(_ orientation: UIInterfaceOrientation) -> String {
        switch orientation {
        case .portrait: return "portrait"
        case .portraitUpsideDown: return "portraitUpsideDown"
        case .landscapeLeft: return "landscapeLeft"
        case .landscapeRight: return "landscapeRight"
        case .unknown: return "unknown"
        @unknown default: return "other(\(orientation.rawValue))"
        }
    }

    static func describeMask(_ mask: UIInterfaceOrientationMask) -> String {
        if mask == .all { return "all" }
        if mask == .allButUpsideDown { return "allButUpsideDown" }
        if mask == .landscape { return "landscape" }
        if mask == .portrait { return "portrait" }
        return "mask(\(mask.rawValue))"
    }
}

final class ShellAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        ShellOrientationLock.supportedOrientations
    }
}

// MARK: - iOS：隐藏系统导航栏后恢复边缘右滑返回

/// 页面自绘头栏并隐藏系统导航栏后，系统默认会禁用边缘右滑返回；
/// 壳层把本视图放进每个导航页的 `.background`，统一恢复该原生手势。
struct ShellSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.install()
    }

    final class Controller: UIViewController {
        override func viewDidLoad() {
            super.viewDidLoad()
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            install()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            install()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
        }

        func install() {
            attachNow()
            // SwiftUI 在隐藏导航栏的异步布局周期中会重新配置 UINavigationController，
            // 下一轮 RunLoop 再校对一次 delegate 与 isEnabled，避免被系统悄悄重置。
            DispatchQueue.main.async { [weak self] in
                self?.attachNow()
            }
        }

        private func attachNow() {
            guard let navigation = navigationController else { return }
            ShellSwipeBackDelegate.attach(to: navigation)
        }
    }
}

/// 在隐藏系统导航栏（`.toolbar(.hidden, for: .navigationBar)`）时，系统原生的 `_UINavigationInteractiveTransition`
/// 会在 `gestureRecognizer(_:shouldReceive:)`（含 iOS 13.4+ 的触摸/事件接收回调）中直接拒收触摸。
/// 若继续通过 `forwardingTarget` 把未实现回调转发给系统原代理，手势会在进入 `gestureRecognizerShouldBegin` 前被拦截；
/// 因此这里直接接管边缘右滑与 iOS 26+ 全屏内容右滑（`interactiveContentPopGestureRecognizer`）的全部代理判定，
/// 并保持 `isEnabled = true`，通过实时导航栈与转场状态守卫安全防死锁。
final class ShellSwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    private static let associatedKey = malloc(1)!
    private weak var navigationController: UINavigationController?

    init(navigationController: UINavigationController) {
        self.navigationController = navigationController
        super.init()
    }

    @MainActor
    static func attach(to navigation: UINavigationController) {
        let proxy: ShellSwipeBackDelegate
        if let existing = objc_getAssociatedObject(navigation, associatedKey) as? ShellSwipeBackDelegate {
            proxy = existing
        } else {
            proxy = ShellSwipeBackDelegate(navigationController: navigation)
            objc_setAssociatedObject(navigation, associatedKey, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        proxy.navigationController = navigation

        if let edgePop = navigation.interactivePopGestureRecognizer {
            if edgePop.delegate !== proxy {
                edgePop.delegate = proxy
            }
            if !edgePop.isEnabled {
                edgePop.isEnabled = true
            }
        }

        if #available(iOS 26.0, *),
           let contentPop = navigation.interactiveContentPopGestureRecognizer {
            if contentPop.delegate !== proxy {
                contentPop.delegate = proxy
            }
            if !contentPop.isEnabled {
                contentPop.isEnabled = true
            }
        }
    }

    @MainActor
    private func resolveNavigation(for gestureRecognizer: UIGestureRecognizer) -> UINavigationController? {
        if let navigation = navigationController {
            return navigation
        }
        var responder: UIResponder? = gestureRecognizer.view
        while let current = responder {
            if let nav = current as? UINavigationController {
                return nav
            }
            responder = current.next
        }
        return nil
    }

    @MainActor
    private func isContentPopGesture(_ gestureRecognizer: UIGestureRecognizer, in navigation: UINavigationController) -> Bool {
        if #available(iOS 26.0, *) {
            return gestureRecognizer === navigation.interactiveContentPopGestureRecognizer
        }
        return false
    }

    @MainActor
    private func canPop(in navigation: UINavigationController, logReason: Bool = false) -> Bool {
        guard navigation.viewControllers.count > 1 else {
            if logReason {
                FilmlyLog.debug(.navigation, "侧滑返回手势被拦截", ["reason": "count<=1"])
            }
            return false
        }
        guard navigation.transitionCoordinator == nil else {
            if logReason {
                FilmlyLog.debug(.navigation, "侧滑返回手势被拦截", ["reason": "navigationTransitionCoordinator"])
            }
            return false
        }
        guard navigation.topViewController?.transitionCoordinator == nil else {
            if logReason {
                FilmlyLog.debug(.navigation, "侧滑返回手势被拦截", ["reason": "topTransitionCoordinator"])
            }
            return false
        }
        guard navigation.presentedViewController == nil else {
            if logReason {
                FilmlyLog.debug(.navigation, "侧滑返回手势被拦截", ["reason": "presentedViewController"])
            }
            return false
        }
        return true
    }

    @MainActor
    private func touchHitsBlockingControlOrHorizontalScroll(_ touch: UITouch) -> Bool {
        var cursor: UIView? = touch.view
        while let view = cursor {
            if view is UISlider || view is UISwitch || view is UITextField || view is UITextView {
                return true
            }
            if let scrollView = view as? UIScrollView,
               scrollView.isScrollEnabled,
               scrollView.contentSize.width > scrollView.bounds.width + 1 {
                return true
            }
            cursor = view.superview
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        MainActor.assumeIsolated {
            guard let navigation = resolveNavigation(for: gestureRecognizer) else { return false }
            guard canPop(in: navigation) else { return false }
            if isContentPopGesture(gestureRecognizer, in: navigation),
               touchHitsBlockingControlOrHorizontalScroll(touch) {
                return false
            }
            return true
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        MainActor.assumeIsolated {
            guard let navigation = resolveNavigation(for: gestureRecognizer) else { return false }
            return canPop(in: navigation)
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated {
            guard let navigation = resolveNavigation(for: gestureRecognizer) else {
                FilmlyLog.debug(.navigation, "侧滑返回手势被拦截", ["reason": "missingNavigationController"])
                return false
            }
            guard canPop(in: navigation, logReason: true) else {
                return false
            }
            let isContentPop = isContentPopGesture(gestureRecognizer, in: navigation)
            if isContentPop, let pan = gestureRecognizer as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: navigation.view)
                let isRTL = navigation.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
                let forwardX = isRTL ? -velocity.x : velocity.x
                guard forwardX > 0, abs(velocity.x) > abs(velocity.y) * 1.25 else {
                    return false
                }
            }
            FilmlyLog.debug(.navigation, "侧滑返回手势开始", [
                "kind": isContentPop ? "content" : "edge",
                "navCount": "\(navigation.viewControllers.count)",
            ])
            return true
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        MainActor.assumeIsolated {
            guard let navigation = resolveNavigation(for: gestureRecognizer) else { return false }
            guard canPop(in: navigation) else { return false }
            if isContentPopGesture(gestureRecognizer, in: navigation) {
                return false
            }
            if otherGestureRecognizer === navigation.interactivePopGestureRecognizer {
                return false
            }
            if #available(iOS 26.0, *),
               otherGestureRecognizer === navigation.interactiveContentPopGestureRecognizer {
                return false
            }
            return otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}

#endif

// MARK: - 页面外观（导航栏 / 转场）

private struct ShellPageChromeModifier: ViewModifier {
    /// 是否播放 Flutter `_fadePage` 式的淡入 + 轻微上移（仅 macOS 使用）。
    let fadesIn: Bool

    #if os(macOS)
    @State private var shown = false
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .navigationBarBackButtonHidden(true)
            .opacity(shown || !fadesIn ? 1 : 0)
            .offset(y: shown || !fadesIn ? 0 : 14)
            .onAppear {
                guard fadesIn, !shown else { return }
                withAnimation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.24)) {
                    shown = true
                }
            }
        #else
        content
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .background(ShellSwipeBackEnabler())
        #endif
    }
}

extension View {
    /// 壳层为每个导航页统一套用的外观：
    /// - 隐藏系统导航栏与返回箭头（Flutter 版没有 AppBar，页面自绘头部与返回按钮）；
    /// - iOS：恢复边缘右滑返回；压栈转场沿用系统原生侧滑（对应 `CupertinoPage`）；
    /// - macOS：240ms easeOutCubic 淡入 + 自下方 2% 上移（对应 `_fadePage`）。
    func shellPageChrome(fadesIn: Bool = true) -> some View {
        modifier(ShellPageChromeModifier(fadesIn: fadesIn))
    }
}
