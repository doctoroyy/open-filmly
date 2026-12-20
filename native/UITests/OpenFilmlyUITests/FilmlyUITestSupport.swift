import CoreGraphics
import XCTest
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Open Filmly UI 测试公共基类（iOS 与 macOS 共用）。
///
/// - App 一律带 `--ui-testing` 启动：切到内存库 + 演示数据，绝不触碰用户真实数据；
///   需要验证「重启后保持」时用 `store:`（`--ui-testing-store`，落在系统临时目录的独立库）。
/// - 截图写到 `/tmp/filmly-shots/uitest/`，失败时把无障碍树与截图写到 `/tmp/filmly-uitest-dump/`。
@MainActor
class FilmlyUITestCase: XCTestCase {
    var app: XCUIApplication!

    static let shotDirectory = "/tmp/filmly-shots/uitest"
    static let dumpDirectory = "/tmp/filmly-uitest-dump"

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        try? FileManager.default.createDirectory(atPath: Self.shotDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: Self.dumpDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let run = testRun, run.failureCount > 0, app.state == .runningForeground {
            let name = self.name
                .replacingOccurrences(of: "-[", with: "")
                .replacingOccurrences(of: "]", with: "")
                .replacingOccurrences(of: " ", with: "_")
            try? app.debugDescription.write(
                toFile: "\(Self.dumpDirectory)/fail_\(name).txt", atomically: true, encoding: .utf8
            )
            try? XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL(fileURLWithPath: "\(Self.dumpDirectory)/fail_\(name).png")
            )
        }
        app?.terminate()
    }

    // MARK: - 启动

    func launch(
        route: String? = nil,
        theme: String? = nil,
        store: String? = nil,
        resetStore: Bool = false,
        extra: [String] = []
    ) {
        var args = ["--ui-testing"]
        if let route { args += ["--debug-route", route] }
        if let theme { args += ["--debug-theme", theme] }
        if let store {
            args += ["--ui-testing-store", store]
            if resetStore { args.append("--ui-testing-reset-store") }
        }
        #if os(macOS)
        // 不恢复上次的窗口状态，也不把窗口状态写回去。
        args += ["-ApplePersistenceIgnoreState", "YES"]
        #endif
        args += extra
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "App 应进入前台")
    }

    func relaunch(route: String? = nil, store: String? = nil) {
        app.terminate()
        launch(route: route, store: store, resetStore: false)
    }

    // MARK: - 元素查找

    func el(_ identifier: String) -> XCUIElement {
        #if os(iOS)
        let tabLabels = ["dock_tab_home": "媒体库", "dock_tab_sources": "资源",
                         "dock_tab_search": "搜索", "dock_tab_me": "我的"]
        if let label = tabLabels[identifier] {
            return app.tabBars.buttons[label].firstMatch
        }
        #endif
        return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func text(containing fragment: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    func button(labelled label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func elements(withIdentifierPrefix prefix: String) -> [XCUIElement] {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .allElementsBoundByIndex
    }

    /// 按屏幕位置（先上后下、先左后右）排列的 identifier 列表。
    func identifiersInReadingOrder(prefix: String) -> [String] {
        elements(withIdentifierPrefix: prefix)
            .map { (id: $0.identifier, frame: $0.frame) }
            .sorted { lhs, rhs in
                if abs(lhs.frame.minY - rhs.frame.minY) > 4 { return lhs.frame.minY < rhs.frame.minY }
                return lhs.frame.minX < rhs.frame.minX
            }
            .map(\.id)
    }

    // MARK: - 断言

    @discardableResult
    func require(
        _ identifier: String,
        timeout: TimeInterval = 8,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let element = el(identifier)
        XCTAssertTrue(
            element.waitForExistence(timeout: timeout),
            "应出现 \(identifier) \(message)",
            file: file, line: line
        )
        return element
    }

    func requireGone(
        _ identifier: String,
        timeout: TimeInterval = 6,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            el(identifier).waitForNonExistence(timeout: timeout),
            "\(identifier) 应消失 \(message)",
            file: file, line: line
        )
    }

    @discardableResult
    func requireText(
        _ fragment: String,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let element = text(containing: fragment)
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "应出现文案「\(fragment)」", file: file, line: line)
        return element
    }

    func requireTextGone(
        _ fragment: String,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(
            text(containing: fragment).waitForNonExistence(timeout: timeout),
            "文案「\(fragment)」应消失",
            file: file, line: line
        )
    }

    /// 等待条件成立（轮询），用于标签 / 选中态这类不产生新元素的变化。
    func waitUntil(
        _ description: String,
        timeout: TimeInterval = 8,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(condition(), description, file: file, line: line)
    }

    // MARK: - 交互

    var windowFrame: CGRect { app.windows.firstMatch.frame }

    /// 把元素滚进可点击区域（竖向滚动页）。只按 frame 判断，不调用 `isHittable`
    /// （元素在横向滚动容器的屏幕外时 `isHittable` 会直接报错）。
    func scrollIntoView(_ element: XCUIElement, bottomMargin: CGFloat = 40, topMargin: CGFloat = 60) {
        #if os(iOS)
        let effectiveTop = max(topMargin, 72)
        var attempts = 0
        while attempts < 14 {
            let window = windowFrame
            var effectiveBottom = bottomMargin
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists && !keyboard.frame.isEmpty {
                effectiveBottom = max(bottomMargin, window.maxY - keyboard.frame.minY + 64)
            }
            if element.exists {
                let frame = element.frame
                if frame.isEmpty || frame.minY < window.minY + effectiveTop {
                    dragVertically(by: 0.28)
                } else if frame.maxY > window.maxY - effectiveBottom {
                    dragVertically(by: -0.28)
                } else {
                    return
                }
            } else {
                dragVertically(by: -0.28)
            }
            attempts += 1
        }
        #else
        var attempts = 0
        while attempts < 14, element.exists {
            let window = windowFrame
            let frame = element.frame
            if frame.maxY > window.maxY - bottomMargin {
                app.windows.firstMatch.scroll(byDeltaX: 0, deltaY: -240)
            } else if frame.minY < window.minY + topMargin {
                app.windows.firstMatch.scroll(byDeltaX: 0, deltaY: 240)
            } else {
                return
            }
            attempts += 1
        }
        #endif
    }

    /// 在屏幕中部做一次慢速拖动；`fraction` 为正表示内容向下移动（手指下滑）。
    func dragVertically(by fraction: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5 + fraction))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
    }

    func tap(
        _ identifier: String,
        timeout: TimeInterval = 8,
        scroll: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let element = el(identifier)
        if !element.waitForExistence(timeout: scroll ? 2 : timeout) {
            if scroll { scrollIntoView(element) }
        }
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "应出现 \(identifier)", file: file, line: line)
        if scroll { scrollIntoView(element) }
        element.tap()
    }

    func tapButton(labelled label: String, timeout: TimeInterval = 6, file: StaticString = #filePath, line: UInt = #line) {
        let element = button(labelled: label)
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "应出现按钮「\(label)」", file: file, line: line)
        element.tap()
    }

    /// 聚焦输入框并输入；`clear` 时先删掉已有内容。
    func type(_ value: String, into identifier: String, clear: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let field = el(identifier)
        XCTAssertTrue(field.waitForExistence(timeout: 8), "应出现输入框 \(identifier)", file: file, line: line)
        scrollIntoView(field)
        if clear {
            #if os(macOS)
            field.tap()
            field.typeKey("a", modifierFlags: .command)
            field.typeKey(.delete, modifierFlags: [])
            #else
            // 先正常 tap 获焦并让键盘/自动避让就绪，再二次确保滚入键盘上方安全区间。
            field.tap()
            scrollIntoView(field)
            let placeholder = field.placeholderValue ?? ""
            for _ in 0..<2 {
                let current = (field.value as? String) ?? ""
                if current.isEmpty || current == placeholder { break }
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 20))
            }
            #endif
        } else {
            field.tap()
        }
        if !value.isEmpty {
            field.typeText(value)
        }
    }

    func fieldValue(_ identifier: String) -> String {
        (el(identifier).value as? String) ?? ""
    }

    #if os(iOS)
    /// 离开填过密码框（API Key、NAS 密码）的页面后，iOS 会弹系统级「保存密码？」；点「以后」关掉。
    /// 这是系统自动填充行为（见汇报里的已知问题），不属于 App 自己的界面。
    func dismissSavePasswordPromptIfNeeded(timeout: TimeInterval = 2.5) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for candidate in [app!, springboard] {
            let notNow = candidate.buttons.matching(
                NSPredicate(format: "label IN %@", ["以后", "Not Now", "稍后"])
            ).firstMatch
            if notNow.waitForExistence(timeout: timeout) {
                notNow.tap()
                _ = notNow.waitForNonExistence(timeout: 3)
                return
            }
        }
    }

    /// iOS 边缘右滑返回。
    func swipeBackFromEdge() {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.05)
    }

    /// 关闭系统底部弹层：从弹层顶部往下拖。
    func swipeDownSheet(from normalizedY: CGFloat = 0.3) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: normalizedY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
    }
    #endif

    // MARK: - 截图与取色

    func shot(_ name: String) {
        #if os(macOS)
        let screenshot = app.windows.firstMatch.screenshot()
        #else
        let screenshot = XCUIScreen.main.screenshot()
        #endif
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: "\(Self.shotDirectory)/\(name).png"))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// 取窗口内一小块区域的平均亮度（0 黑 ~ 1 白），用来判断当前是深色还是浅色主题。
    /// `rect` 为窗口内的归一化区域。
    func luminance(in rect: CGRect) -> Double {
        #if os(macOS)
        let screenshot = app.windows.firstMatch.screenshot()
        guard let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return -1 }
        #else
        let screenshot = XCUIScreen.main.screenshot()
        guard let image = screenshot.image.cgImage else { return -1 }
        #endif
        let crop = CGRect(
            x: CGFloat(image.width) * rect.minX,
            y: CGFloat(image.height) * rect.minY,
            width: max(1, CGFloat(image.width) * rect.width),
            height: max(1, CGFloat(image.height) * rect.height)
        ).integral
        guard let cropped = image.cropping(to: crop) else { return -1 }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return -1 }
        context.interpolationQuality = .medium
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255.0
    }
}
