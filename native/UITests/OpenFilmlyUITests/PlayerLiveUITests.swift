import XCTest

/// 播放器实机验收（真实媒体库 + 真实 NAS）。默认跳过，避免在 CI 上失败。
///
/// 启用：`TEST_RUNNER_FILMLY_LIVE_PLAYER=1 xcodebuild test … -only-testing:OpenFilmlyUITests-iOS/PlayerLiveUITests`
/// 可用环境变量覆盖片源（都要加 `TEST_RUNNER_` 前缀）：
/// - `FILMLY_LIVE_MOVIE_A` / `FILMLY_LIVE_MOVIE_B`：两部电影的 mediaId（建议分属两个 SMB 共享）
/// - `FILMLY_LIVE_SHOW`：剧集 showId；`FILMLY_LIVE_SUB_SHOW`：带同目录外挂字幕的剧集 showId
///
/// App 以 `--debug-route play:…` 直接起播，并带 `--player-probe` 在无障碍树里暴露播放状态；
/// **不**传 `--ui-testing`（那会切到内存演示库）。
@MainActor
final class PlayerLiveUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let env = ProcessInfo.processInfo.environment
    private static let movieA = env["FILMLY_LIVE_MOVIE_A"]
        ?? "smb://192.168.31.252/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv"
    private static let movieB = env["FILMLY_LIVE_MOVIE_B"]
        ?? "smb://192.168.31.252/wd-downloads/aria2-downloads/教父3 (1990) 1080P/The.Godfather.Part.III.1990.BluRay.1080p.x265.10bit.2Audio.MNHD-FRDS.mkv"
    private static let show = env["FILMLY_LIVE_SHOW"] ?? "tv:怪奇物语"
    private static let subtitleShow = env["FILMLY_LIVE_SUB_SHOW"] ?? "tv:billions"
    private static let shotDirectory = env["FILMLY_LIVE_SHOT_DIR"] ?? "/tmp/filmly-shots/player"

    override func setUp() async throws {
        try XCTSkipUnless(Self.env["FILMLY_LIVE_PLAYER"] == "1", "未设置 FILMLY_LIVE_PLAYER=1，跳过播放器实机验收")
        continueAfterFailure = true
        app = XCUIApplication()
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    // MARK: - 1. 手机控制层与手势

    func testPhoneControlsGesturesAndDrawers() throws {
        launch(route: "play:\(Self.movieA)@@600000")
        waitForState("起播", timeout: 40) { $0["playing"] == "1" && self.int($0, "dur") > 0 }
        shot("ios_10_playing_controls")

        // 进入后转横屏。
        XCTAssertTrue(waitUntil(6) { self.state()["land"] == "1" }, "播放器应为横屏")
        XCTAssertTrue(int(state(), "pos") >= 590_000, "应从指定位置起播")

        // 3 秒自动隐藏。
        waitForState("控制层自动隐藏", timeout: 8) { $0["controls"] == "0" }
        shot("ios_11_controls_hidden")

        // 单击显隐。
        tap(0.5, 0.35)
        waitForState("单击显示控制层", timeout: 3) { $0["controls"] == "1" }
        shot("ios_12_controls_on_video")
        tap(0.5, 0.35)
        waitForState("再次单击隐藏控制层", timeout: 3) { $0["controls"] == "0" }

        // 右侧双击 +10s。
        var before = int(state(), "pos")
        doubleTap(0.85, 0.45)
        shot("ios_13_double_tap_forward")
        waitForState("右侧双击快进 10s", timeout: 6) { self.int($0, "pos") >= before + 8_000 }
        // 左侧双击 −10s。
        Thread.sleep(forTimeInterval: 1.5)
        before = int(state(), "pos")
        doubleTap(0.15, 0.45)
        shot("ios_14_double_tap_backward")
        waitForState("左侧双击快退 10s", timeout: 6) { self.int($0, "pos") <= before - 5_000 }
        // 中间双击暂停 / 继续。
        Thread.sleep(forTimeInterval: 1.5)
        doubleTap(0.5, 0.45)
        waitForState("中间双击暂停", timeout: 5) { $0["playing"] == "0" }
        shot("ios_15_paused")
        doubleTap(0.5, 0.45)
        waitForState("中间双击继续", timeout: 5) { $0["playing"] == "1" }

        // 水平拖动 seek（整屏宽 ≈ 90s，这里拖 40% ≈ +36s）。
        Thread.sleep(forTimeInterval: 1.0)
        before = int(state(), "pos")
        drag(from: (0.30, 0.40), to: (0.70, 0.40), hold: 1.2, shotWhileHolding: "ios_16a_seek_hud")
        waitForState("水平拖动快进", timeout: 6) { self.int($0, "pos") >= before + 25_000 && self.int($0, "pos") <= before + 50_000 }
        shot("ios_16_after_horizontal_seek")

        // 右半屏下滑降低音量（起止点都避开顶栏与底栏：控制层可见时进度条在手势层之上）。
        let volumeBefore = int(state(), "vol")
        drag(from: (0.80, 0.22), to: (0.80, 0.62), hold: 0.8)
        waitForState("右半屏下滑降低音量", timeout: 4) { self.int($0, "vol") < volumeBefore - 20 }
        shot("ios_17a_volume_hud")
        drag(from: (0.80, 0.64), to: (0.80, 0.20), hold: 0.3)
        waitForState("右半屏上滑恢复音量", timeout: 4) { self.int($0, "vol") > volumeBefore - 20 }
        // 左半屏下滑降低亮度。
        drag(from: (0.25, 0.22), to: (0.25, 0.62), hold: 0.8)
        waitForState("左半屏下滑降低亮度", timeout: 4) { (Double($0["bright"] ?? "1") ?? 1) < 0.8 }
        shot("ios_17_brightness_dimmed")
        drag(from: (0.25, 0.66), to: (0.25, 0.18), hold: 0.3)
        waitForState("左半屏上滑恢复亮度", timeout: 4) { (Double($0["bright"] ?? "0") ?? 0) > 0.9 }

        // 锁屏：手势全部失效，只剩单击显隐与解锁按钮。
        tapWhileControlsVisible("player_lock_button")
        waitForState("锁屏", timeout: 3) { $0["locked"] == "1" }
        shot("ios_18_locked")
        Thread.sleep(forTimeInterval: 1.2)
        before = int(state(), "pos")
        doubleTap(0.85, 0.45)
        drag(from: (0.30, 0.40), to: (0.70, 0.40), hold: 0.2)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertLessThan(int(state(), "pos") - before, 8_000, "锁屏后双击 / 拖动不应 seek")
        XCTAssertEqual(state()["playing"], "1", "锁屏后中间区域手势不应暂停")
        showControls()
        XCTAssertFalse(app.buttons["player_close_button"].exists, "锁屏后不应显示返回键")
        tapWhileControlsVisible("player_lock_button")
        waitForState("解锁", timeout: 3) { $0["locked"] == "0" }

        // 倍速抽屉。
        tapWhileControlsVisible("player_mobile_speed_button")
        waitForState("打开倍速抽屉", timeout: 3) { $0["panel"] == "speed" }
        shot("ios_19_speed_drawer")
        app.buttons["1.50x"].tap()
        waitForState("选择 1.5x 后抽屉关闭", timeout: 3) { $0["panel"] == "none" && $0["rate"] == "1.50" }
        let rateStart = int(state(), "pos")
        Thread.sleep(forTimeInterval: 4)
        let advanced = int(state(), "pos") - rateStart
        XCTAssertTrue(advanced > 4_800 && advanced < 8_500, "1.5x 下 4 秒应前进约 6 秒，实际 \(advanced)ms")
        tapWhileControlsVisible("player_mobile_speed_button")
        waitForState("再次打开倍速抽屉", timeout: 3) { $0["panel"] == "speed" }
        app.buttons["1x"].tap()
        waitForState("恢复 1x", timeout: 3) { $0["rate"] == "1.00" }

        // 音轨抽屉：点蒙层关闭。
        tapWhileControlsVisible("player_mobile_audio_button")
        waitForState("打开音轨抽屉", timeout: 3) { $0["panel"] == "audio" }
        shot("ios_20_audio_drawer")
        XCTAssertGreaterThan(int(state(), "audio"), 0, "应枚举到音轨")
        tap(0.2, 0.5)
        waitForState("点蒙层关闭抽屉", timeout: 3) { $0["panel"] == "none" }

        // 字幕抽屉：关闭字幕。
        tapWhileControlsVisible("player_mobile_subtitle_button")
        waitForState("打开字幕抽屉", timeout: 3) { $0["panel"] == "subtitle" }
        shot("ios_21_subtitle_drawer")
        app.buttons["关闭字幕"].tap()
        waitForState("选择后抽屉关闭", timeout: 3) { $0["panel"] == "none" && $0["sub"] == "-" }

        // 进度条拖动。
        showControls()
        let slider = app.descendants(matching: .any)["player_progress_slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 3), "进度条应存在")
        let duration = int(state(), "dur")
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
            .press(forDuration: 0.15, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        waitForState("拖动进度条到中间", timeout: 10) {
            abs(self.int($0, "pos") - duration / 2) < duration / 12 && $0["playing"] == "1" && $0["buffering"] == "0"
        }
        shot("ios_22_after_slider_seek")

        // 返回：播放器关闭并转回竖屏。
        tapWhileControlsVisible("player_close_button")
        XCTAssertTrue(waitUntil(8) { !self.probe.exists }, "返回后播放器应关闭")
        XCTAssertTrue(waitUntil(6) { self.app.windows.firstMatch.frame.height > self.app.windows.firstMatch.frame.width * 1.5 }, "返回后应转回竖屏，实际 \(app.windows.firstMatch.frame)")
        shot("ios_23_back_portrait")
    }

    // MARK: - 2. 续播

    func testResumeFromDetailAfterExit() throws {
        launch(route: "play:\(Self.movieB)@@1500000")
        waitForState("起播", timeout: 40) { $0["playing"] == "1" && self.int($0, "dur") > 0 }
        XCTAssertEqual(state()["net"], "1", "手机上 SMB 片源应走本地代理")
        Thread.sleep(forTimeInterval: 6)
        let exitPosition = int(state(), "pos")
        XCTAssertGreaterThan(exitPosition, 1_500_000)
        tapWhileControlsVisible("player_close_button")
        XCTAssertTrue(waitUntil(8) { !self.probe.exists })
        Thread.sleep(forTimeInterval: 2)
        shot("ios_30_home_after_exit")
        app.terminate()

        // 重新进入详情页：主按钮应为「继续播放」，点击后从退出位置附近续播。
        launch(route: "media:\(Self.movieB)")
        let play = app.buttons["detail_play_button"]
        XCTAssertTrue(play.waitForExistence(timeout: 15), "详情页播放按钮应存在")
        shot("ios_31_detail_resume")
        XCTAssertTrue(play.label.contains("继续播放"), "有断点时应显示「继续播放」，实际：\(play.label)")
        play.tap()
        waitForState("续播起播", timeout: 40) { $0["playing"] == "1" && self.int($0, "dur") > 0 }
        let resumed = int(state(), "pos")
        XCTAssertTrue(abs(resumed - exitPosition) < 12_000, "应从 \(exitPosition) 附近续播，实际 \(resumed)")
        shot("ios_32_resumed")
    }

    // MARK: - 3. 剧集

    func testEpisodeNavigationDrawerAndAutoNext() throws {
        launch(route: "playep:\(Self.show)||1x1@@60000")
        waitForState("起播第 1 集", timeout: 40) { $0["playing"] == "1" && self.int($0, "dur") > 0 && self.int($0, "epcount") > 1 }
        XCTAssertEqual(state()["epindex"], "0")
        let firstTitle = state()["title"] ?? ""
        XCTAssertTrue(firstTitle.contains("S01E01"), "标题应带分集号：\(firstTitle)")

        // 第一集只有「下一集」。
        showControls()
        XCTAssertFalse(app.buttons["player_prev_episode"].exists, "第一集不应显示上一集")
        app.buttons["player_next_episode"].tap()
        waitForState("下一集", timeout: 40) { $0["epindex"] == "1" && $0["playing"] == "1" && self.int($0, "dur") > 0 }
        XCTAssertTrue((state()["title"] ?? "").contains("S01E02"))
        XCTAssertLessThan(int(state(), "pos"), 20_000, "切集后应从头播放")
        shot("ios_40_next_episode")

        tapWhileControlsVisible("player_prev_episode")
        waitForState("上一集", timeout: 40) { $0["epindex"] == "0" && $0["playing"] == "1" && self.int($0, "dur") > 0 }

        // 选集抽屉切到第 3 集。
        tapWhileControlsVisible("player_mobile_episodes_button")
        waitForState("打开选集抽屉", timeout: 3) { $0["panel"] == "episodes" }
        shot("ios_41_episode_drawer")
        let third = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player_mobile_episode_'")).element(boundBy: 2)
        XCTAssertTrue(third.waitForExistence(timeout: 3))
        third.tap()
        waitForState("抽屉切到第 3 集", timeout: 40) {
            $0["panel"] == "none" && $0["epindex"] == "2" && $0["playing"] == "1" && self.int($0, "dur") > 0
        }

        // 拖到片尾 → 5s 倒计时 → 自动连播。
        showControls()
        let slider = app.descendants(matching: .any)["player_progress_slider"]
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.15, thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)))
        waitForState("播到片尾出现连播倒计时", timeout: 90) { self.int($0, "autonext") > 0 }
        shot("ios_42_auto_next_countdown")
        waitForState("自动连播到第 4 集", timeout: 40) { $0["epindex"] == "3" && $0["playing"] == "1" && self.int($0, "dur") > 0 }
        XCTAssertLessThan(int(state(), "pos"), 20_000)
        shot("ios_43_auto_next_playing")
    }

    // MARK: - 4. 字幕

    func testSidecarSubtitleSelectionAndSwitching() throws {
        launch(route: "playep:\(Self.subtitleShow)||1x1@@300000")
        waitForState("起播", timeout: 50) { $0["playing"] == "1" && self.int($0, "dur") > 0 }
        waitForState("发现并自动选中同目录外挂字幕", timeout: 20) { self.int($0, "extsubs") > 0 && $0["ext"] == "1" }
        Thread.sleep(forTimeInterval: 6)
        shot("ios_50_sidecar_subtitle_rendered")

        tapWhileControlsVisible("player_mobile_subtitle_button")
        waitForState("打开字幕抽屉", timeout: 3) { $0["panel"] == "subtitle" }
        shot("ios_51_subtitle_drawer_with_tracks")
        app.buttons["关闭字幕"].tap()
        waitForState("关闭字幕", timeout: 5) { $0["sub"] == "-" && $0["ext"] == "0" }
        Thread.sleep(forTimeInterval: 4)
        shot("ios_52_subtitle_off")

        // 重新选回外挂字幕。
        tapWhileControlsVisible("player_mobile_subtitle_button")
        waitForState("再次打开字幕抽屉", timeout: 3) { $0["panel"] == "subtitle" }
        let external = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外挂 ·'")).firstMatch
        XCTAssertTrue(external.waitForExistence(timeout: 3), "应列出外挂字幕")
        external.tap()
        waitForState("重新选中外挂字幕", timeout: 8) { $0["ext"] == "1" }
        Thread.sleep(forTimeInterval: 5)
        shot("ios_53_subtitle_back_on")
    }

    // MARK: - 5. NAS 不可达

    func testUnreachableNasShowsErrorAndRetry() throws {
        launch(route: "playbad:x", extra: ["--debug-smb-port", "9"])
        waitForState("出现错误态", timeout: 25) { !($0["err"] ?? "").isEmpty }
        let message = state()["err"] ?? ""
        XCTAssertTrue(message.contains("无法打开媒体"), "错误文案：\(message)")
        XCTAssertEqual(state()["opening"], "0", "出错后不应继续转圈")
        shot("ios_60_error_unreachable")

        app.buttons["player_error_retry_button"].tap()
        waitForState("重试后进入加载", timeout: 3) { $0["opening"] == "1" || !($0["err"] ?? "").isEmpty }
        waitForState("重试后仍然报错（而不是卡住）", timeout: 25) { !($0["err"] ?? "").isEmpty && $0["opening"] == "0" }
        shot("ios_61_error_after_retry")

        app.buttons["player_error_back_button"].tap()
        XCTAssertTrue(waitUntil(8) { !self.probe.exists }, "点「返回」应关闭播放器")
    }

    // MARK: - 6. 稳定性

    func testRapidOpenCloseAndBackgrounding() throws {
        launch(route: "media:\(Self.movieA)")
        let play = app.buttons["detail_play_button"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))

        for round in 0..<10 {
            play.tap()
            XCTAssertTrue(probe.waitForExistence(timeout: 10), "第 \(round + 1) 次打开播放器")
            // 轮流在「刚开始加载」「出画面前后」「已经在播」三种时机关闭。
            switch round % 3 {
            case 0: Thread.sleep(forTimeInterval: 0.3)
            case 1: Thread.sleep(forTimeInterval: 1.5)
            default: _ = waitUntil(15) { self.state()["playing"] == "1" }
            }
            tapWhileControlsVisible("player_close_button")
            XCTAssertTrue(waitUntil(10) { !self.probe.exists }, "第 \(round + 1) 次关闭播放器")
            XCTAssertEqual(app.state, .runningForeground, "第 \(round + 1) 轮后 App 应仍在运行")
            XCTAssertTrue(play.waitForExistence(timeout: 10))
        }
        shot("ios_70_after_rapid_open_close")

        // 播放中切到后台再回来。
        play.tap()
        waitForState("起播", timeout: 40) { $0["playing"] == "1" && self.int($0, "dur") > 0 }
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 5)
        app.activate()
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "回到前台后播放器仍在")
        let afterResume = int(state(), "pos")
        if state()["playing"] != "1" {
            // 系统在后台暂停了播放：点一下播放键应能继续。
            tapWhileControlsVisible("player_play_pause_button")
        }
        waitForState("回到前台后继续播放", timeout: 20) { $0["playing"] == "1" && self.int($0, "pos") > afterResume + 1_500 }
        XCTAssertTrue((state()["err"] ?? "").isEmpty, "切后台不应导致错误：\(state()["err"] ?? "")")
        shot("ios_71_after_background")
    }

    // MARK: - 辅助

    private var probe: XCUIElement {
        app.descendants(matching: .any)["player_debug_state"]
    }

    private func launch(route: String, extra: [String] = []) {
        app.launchArguments = ["--debug-route", route, "--player-probe"] + extra
        app.launch()
    }

    private func state() -> [String: String] {
        guard probe.exists, let raw = probe.value as? String else { return [:] }
        var result: [String: String] = [:]
        // 末尾的 toast / err / title 可能含有分隔符，按已知键切分。
        var head = raw
        for key in ["title", "err", "toast"] {
            if let range = head.range(of: ";\(key)=", options: .backwards) {
                result[key] = String(head[range.upperBound...])
                head = String(head[..<range.lowerBound])
            }
        }
        for field in head.split(separator: ";") {
            guard let separator = field.firstIndex(of: "=") else { continue }
            result[String(field[..<separator])] = String(field[field.index(after: separator)...])
        }
        return result
    }

    private func int(_ state: [String: String], _ key: String) -> Int {
        Int(state[key] ?? "") ?? 0
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition()
    }

    private func waitForState(
        _ what: String,
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping ([String: String]) -> Bool
    ) {
        let ok = waitUntil(timeout) { condition(self.state()) }
        if !ok {
            let snapshot = state().sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            shot("FAIL_\(what)")
            XCTFail("\(what) 未在 \(Int(timeout))s 内达成；状态：\(snapshot)", file: file, line: line)
        }
    }

    private func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func tap(_ x: Double, _ y: Double) {
        point(x, y).tap()
    }

    private func doubleTap(_ x: Double, _ y: Double) {
        point(x, y).doubleTap()
    }

    private func drag(from: (Double, Double), to: (Double, Double), hold: TimeInterval, shotWhileHolding: String? = nil) {
        if let shotWhileHolding {
            // 手指按住不放期间从另一个线程截图，才能拍到拖动中的 HUD。
            let name = shotWhileHolding
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.6) { [weak self] in
                let screenshot = XCUIScreen.main.screenshot()
                let url = URL(fileURLWithPath: Self.shotDirectory).appendingPathComponent("\(name).png")
                try? screenshot.pngRepresentation.write(to: url)
                _ = self
            }
        }
        point(from.0, from.1).press(
            forDuration: 0.05,
            thenDragTo: point(to.0, to.1),
            withVelocity: .slow,
            thenHoldForDuration: hold
        )
    }

    /// 控制层 3 秒就会自动隐藏，而 XCUITest 的元素查询与 `tap()` 都比较慢（要等界面空闲）。
    /// 这里先量出按钮位置，再「叫出控制层 → 立刻按坐标点击」，保证点击落在控制层可见的窗口内。
    private func tapWhileControlsVisible(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<4 {
            showControls()
            let button = app.buttons[identifier]
            guard button.exists else { continue }
            let frame = button.frame
            guard frame.width > 0, frame.height > 0 else { continue }
            showControls()
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
                .tap()
            return
        }
        XCTFail("没能点到 \(identifier)", file: file, line: line)
    }

    /// 控制层隐藏时先单击画面把它叫出来。
    private func showControls() {
        if state()["controls"] != "1" {
            tap(0.5, 0.35)
            _ = waitUntil(3) { self.state()["controls"] == "1" }
        }
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let directory = URL(fileURLWithPath: Self.shotDirectory, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = name.replacingOccurrences(of: "/", with: "_")
        try? screenshot.pngRepresentation.write(to: directory.appendingPathComponent("\(safe).png"))
    }
}
