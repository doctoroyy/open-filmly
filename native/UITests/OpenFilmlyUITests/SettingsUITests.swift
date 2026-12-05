import XCTest

#if os(iOS)

// MARK: - 搜索 / 我的 / 设置 / AI 设置 / 付费墙

/// 交互验收：对照 Flutter `lib/features/home/search_page.dart`、`me_page.dart`、
/// `lib/features/config/config_page.dart`、`ai_provider_settings_page.dart`、`lib/features/purchase/ai_pro_paywall.dart`。
@MainActor
final class SettingsUITests: FilmlyUITestCase {
    override func tearDown() async throws {
        XCUIDevice.shared.appearance = .dark
        try await super.tearDown()
    }

    // MARK: 搜索

    func testSearchTypeResultsOpenDetailAndNoResultState() throws {
        launch(route: "tab:search")
        require("search_input_field")
        require("search_mode_picker_ask", "查询为空时显示「问 Filmly」")
        require("search_recent_demo-dune2", "查询为空时显示最近入库")

        type("沙丘", into: "search_input_field")
        require("search_result_demo-dune2", "应搜到《沙丘2》")
        XCTAssertEqual(elements(withIdentifierPrefix: "search_result_").count, 1)
        requireGone("search_mode_picker_ask", "有查询时隐藏快速探索")
        shot("ios_dark_search_results")

        // 结果 → 详情 → 返回后查询仍在。
        el("search_result_demo-dune2").tap()
        require("detail_play_button")
        requireText("沙丘2")
        el("detail_back_button").tap()
        require("search_result_demo-dune2")
        XCTAssertEqual(fieldValue("search_input_field"), "沙丘")

        // 按题材 / 简介也能搜到（「科幻」命中 2 部电影）。
        type("科幻", into: "search_input_field", clear: true)
        require("search_result_demo-dirty")
        require("search_result_demo-dune2")
        require("search_result_demo-severance")

        // 无结果态。
        type("zzzqqq", into: "search_input_field", clear: true)
        requireText("没有找到与「zzzqqq」匹配的内容")
        XCTAssertEqual(elements(withIdentifierPrefix: "search_result_").count, 0)
        shot("ios_dark_search_no_results")

        // 清除键恢复空态。
        tapButton(labelled: "清除")
        require("search_mode_picker_ask", "清除后回到快速探索")
        XCTAssertTrue(["", "搜索影片、剧集、演员或简介…"].contains(fieldValue("search_input_field")), "输入框应已清空")
    }

    func testSearchQuickExploreChipsAndRecentGrid() throws {
        launch(route: "tab:search")
        let chips: [(id: String, title: String)] = [
            ("search_shortcut_movie", "电影"),
            ("search_shortcut_tv", "电视剧"),
            ("search_shortcut_anime", "动漫"),
            ("search_shortcut_documentary", "纪录片"),
        ]
        for chip in chips {
            tap(chip.id, scroll: false)
            require("library_sort_button")
            XCTAssertEqual(el("library_search_field").placeholderValue, "搜索\(chip.title)...")
            el("page_header_back").tap()
            require("search_input_field")
        }

        // 最近入库海报 → 详情。
        tap("search_recent_demo-opp")
        require("detail_play_button")
        requireText("奥本海默")
        el("detail_back_button").tap()
        require("search_input_field")

        // 「问 Filmly」→ Agent 工作台并自动发出 /find。
        scrollIntoView(el("search_mode_picker_ask"))
        tap("search_mode_picker_ask", scroll: false)
        require("agent_prompt_field", "「问 Filmly」应打开 Agent")
        require("agent_conversation_thread", timeout: 15, "带 /find 进入后应开始会话")
        el("agent_back_button").tap()
        require("search_input_field")
    }

    // MARK: 我的

    func testMePageEntriesNavigate() throws {
        launch(route: "tab:me")
        XCTAssertEqual(require("me_stat_电影").label, "3, 电影")
        XCTAssertEqual(el("me_stat_剧集").label, "1, 剧集")
        XCTAssertEqual(el("me_stat_收藏").label, "3, 收藏")
        XCTAssertEqual(el("me_stat_文件源").label, "3, 文件源")
        shot("ios_dark_me")

        func visit(_ entry: String, marker: String, title: String? = nil, back: String = "page_header_back") {
            tap(entry)
            require(marker, "\(entry) 应打开目标页")
            if let title { requireText(title) }
            el(back).tap()
            require("me_brand_settings_button", "\(entry) 返回后应回到我的页")
        }

        visit("me_stat_电影", marker: "media_card_grid_demo-opp", title: "共 3 部")
        visit("me_stat_剧集", marker: "media_card_grid_demo-severance", title: "共 1 部")
        visit("me_stat_收藏", marker: "media_card_favgrid_demo-dune2", title: "我的收藏")
        visit("me_favorites_entry", marker: "media_card_favgrid_demo-dune2", title: "我的收藏")
        visit("me_agent_card", marker: "agent_prompt_field", back: "agent_back_button")
        visit("me_shelf_anime", marker: "media_card_grid_demo-frieren", title: "动漫")
        visit("me_shelf_concert", marker: "media_card_grid_demo-eras", title: "演唱会")
        visit("me_shelf_documentary", marker: "media_card_grid_demo-planet", title: "纪录片")
        visit("me_shelf_variety", marker: "library_sort_button", title: "综艺")
        visit("me_shelf_other", marker: "library_sort_button", title: "其他")
        visit("me_config_card", marker: "theme_segment_dark")
        visit("me_brand_settings_button", marker: "theme_segment_dark")

        // 「文件源」统计跳到资源 Tab。
        scrollIntoView(el("me_stat_文件源"))
        el("me_stat_文件源").tap()
        require("sources_add_button")
        XCTAssertTrue(el("dock_tab_sources").isSelected)
    }

    // MARK: 设置：主题

    /// 页头右侧空白画布区域：深色主题很暗、浅色主题很亮。
    private var canvasProbe: CGRect { CGRect(x: 0.80, y: 0.085, width: 0.15, height: 0.03) }

    func testThemeSegmentsApplyImmediatelyAndPersistAcrossRelaunch() throws {
        launch(route: "tab:me,,push:config", store: "theme", resetStore: true)
        require("theme_segment_dark")
        XCTAssertTrue(el("theme_segment_dark").isSelected, "默认深色")
        XCTAssertLessThan(luminance(in: canvasProbe), 0.2, "深色主题画布应为暗色")
        shot("ios_dark_config")

        // 浅色：立即生效。
        el("theme_segment_light").tap()
        waitUntil("切到浅色后画布应立即变亮") { self.luminance(in: self.canvasProbe) > 0.75 }
        XCTAssertTrue(el("theme_segment_light").isSelected)
        XCTAssertFalse(el("theme_segment_dark").isSelected)
        shot("ios_light_config")

        // 跟随系统：随系统外观变化。
        el("theme_segment_system").tap()
        waitUntil("「跟随系统」应选中") { self.el("theme_segment_system").isSelected }
        XCUIDevice.shared.appearance = .dark
        waitUntil("系统深色时画布应为暗色") { self.luminance(in: self.canvasProbe) < 0.2 }
        XCUIDevice.shared.appearance = .light
        waitUntil("系统浅色时画布应为亮色") { self.luminance(in: self.canvasProbe) > 0.75 }
        XCUIDevice.shared.appearance = .dark

        // 选回浅色 → 重启后仍为浅色（此时系统外观为深色，排除「恰好跟随系统」）。
        el("theme_segment_light").tap()
        waitUntil("画布应变亮") { self.luminance(in: self.canvasProbe) > 0.75 }
        relaunch(route: "tab:me,,push:config", store: "theme")
        require("theme_segment_light")
        XCTAssertTrue(el("theme_segment_light").isSelected, "重启后仍应选中浅色")
        XCTAssertGreaterThan(luminance(in: canvasProbe), 0.75, "重启后画布仍应为亮色")

        // 浅色下其它页面也生效。
        el("page_header_back").tap()
        require("me_agent_card")
        XCTAssertGreaterThan(luminance(in: CGRect(x: 0.6, y: 0.085, width: 0.3, height: 0.03)), 0.75)
        shot("ios_light_me")

        // 改回深色 → 重启后保持深色（系统外观切到浅色）。
        tap("me_config_card")
        el("theme_segment_dark").tap()
        waitUntil("画布应变暗") { self.luminance(in: self.canvasProbe) < 0.2 }
        XCUIDevice.shared.appearance = .light
        relaunch(route: "tab:me,,push:config", store: "theme")
        require("theme_segment_dark")
        XCTAssertTrue(el("theme_segment_dark").isSelected, "重启后仍应选中深色")
        XCTAssertLessThan(luminance(in: canvasProbe), 0.2)
    }

    // MARK: 设置：输入保存

    func testConfigInputsSaveAndPersistAcrossRelaunch() throws {
        launch(route: "tab:me,,push:config", store: "config", resetStore: true)
        require("theme_segment_dark")

        let autoScan = app.switches["config_auto_scan_switch"]
        scrollIntoView(autoScan)
        XCTAssertEqual(autoScan.value as? String, "1")
        autoScan.tap()
        waitUntil("自动扫描开关应关闭") { (autoScan.value as? String) == "0" }

        type("tmdb-key-123", into: "config_tmdb_api_key")
        type("http://127.0.0.1:9/3", into: "config_tmdb_api_base_url")
        type("http://127.0.0.1:9/img", into: "config_tmdb_image_base_url")
        tap("config_save_metadata_button")
        requireText("设置已保存")

        type("192.168.50.9", into: "config_smb_host", clear: true)
        type("tester", into: "config_smb_username", clear: true)
        type("WORKGROUP", into: "config_smb_domain")
        type("Movies", into: "config_smb_share", clear: true)

        let remoteText = app.switches["config_ai_remote_text_switch"]
        scrollIntoView(remoteText)
        XCTAssertEqual(remoteText.value as? String, "0")
        remoteText.tap()
        waitUntil("云端文本开关应打开") { (remoteText.value as? String) == "1" }
        requireTextGone("设置已保存", timeout: 8)
        tap("config_save_button")
        requireText("设置已保存")

        // 重启后全部保持。
        relaunch(route: "tab:me,,push:config", store: "config")
        require("theme_segment_dark")
        let autoScanAfter = app.switches["config_auto_scan_switch"]
        scrollIntoView(autoScanAfter)
        XCTAssertEqual(autoScanAfter.value as? String, "0", "自动扫描开关应保持关闭")
        scrollIntoView(el("config_tmdb_api_base_url"))
        XCTAssertEqual(fieldValue("config_tmdb_api_base_url"), "http://127.0.0.1:9/3")
        XCTAssertEqual(fieldValue("config_tmdb_image_base_url"), "http://127.0.0.1:9/img")
        // 密钥框默认密文；点「显示」后可核对明文。
        let reveal = app.buttons.matching(NSPredicate(format: "label == %@", "显示")).element(boundBy: 0)
        scrollIntoView(reveal)
        reveal.tap()
        waitUntil("TMDB Key 应保持") { self.fieldValue("config_tmdb_api_key") == "tmdb-key-123" }
        scrollIntoView(el("config_smb_share"))
        XCTAssertEqual(fieldValue("config_smb_host"), "192.168.50.9")
        XCTAssertEqual(fieldValue("config_smb_username"), "tester")
        XCTAssertEqual(fieldValue("config_smb_domain"), "WORKGROUP")
        XCTAssertEqual(fieldValue("config_smb_share"), "Movies")
        let remoteAfter = app.switches["config_ai_remote_text_switch"]
        scrollIntoView(remoteAfter)
        XCTAssertEqual(remoteAfter.value as? String, "1", "云端文本开关应保持打开")
    }

    // MARK: 设置：清缓存 / 导入导出入口

    func testConfigClearCacheAndTransferEntrances() throws {
        launch(route: "tab:me,,push:config")
        tap("config_clear_cache_button")
        requireText("海报缓存已清除")

        // 导出：生成快照后弹出系统保存面板，取消后回到设置页且不报错。
        tap("config_export_database_button")
        dismissSystemDocumentPicker(named: "导出")
        require("config_export_database_button")
        XCTAssertFalse(text(containing: "导出失败").exists)

        // 导入：弹出系统文件选择器，取消后回到设置页且不报错。
        tap("config_import_database_button")
        dismissSystemDocumentPicker(named: "导入")
        require("config_import_database_button")
        XCTAssertFalse(text(containing: "导入失败").exists)
        XCTAssertFalse(el("config_import_confirm_button").exists)
    }

    func testDiagnosticsSentryConfigAndExportButton() throws {
        launch(route: "tab:me,,push:config", store: "diagnostics", resetStore: true)
        require("theme_segment_dark")

        // 验证 Sentry 开关默认开启，关闭并填写自定义 DSN 后可持久化。
        let crashSwitch = app.switches["config_crash_reporting_switch"]
        scrollIntoView(crashSwitch)
        XCTAssertEqual(crashSwitch.value as? String, "1")
        crashSwitch.tap()
        waitUntil("崩溃上报开关应关闭") { (crashSwitch.value as? String) == "0" }

        let dsnSample = ["https://", "demo", "@", "example.invalid", "/789"].joined()
        type(dsnSample, into: "config_sentry_dsn", clear: true)
        scrollIntoView(el("config_export_diagnostics_button"))
        XCTAssertTrue(el("config_export_diagnostics_button").exists, "应展示导出诊断日志入口")

        tap("config_save_button")
        requireText("设置已保存")

        // 重启后诊断配置应保持。
        relaunch(route: "tab:me,,push:config", store: "diagnostics")
        require("theme_segment_dark")
        let crashSwitchAfter = app.switches["config_crash_reporting_switch"]
        scrollIntoView(crashSwitchAfter)
        XCTAssertEqual(crashSwitchAfter.value as? String, "0", "重启后崩溃上报开关应保持关闭")
        scrollIntoView(el("config_sentry_dsn"))
        XCTAssertEqual(fieldValue("config_sentry_dsn"), dsnSample)
    }

    // MARK: AI 设置

    func testAiProviderSwitchValidationTestFailureAndSave() throws {
        launch(route: "tab:me,,push:config", store: "ai", resetStore: true)
        scrollIntoView(el("config_ai_settings_row"))
        XCTAssertEqual(el("config_ai_settings_row").label, "AI 服务与模型, 未配置，点击设置")
        el("config_ai_settings_row").tap()

        // 切服务商：表单随之切换。
        XCTAssertTrue(require("ai_provider_pill_gemini").isSelected)
        XCTAssertTrue(fieldValue("ai_baseurl_field").contains("generative"))
        shot("ios_dark_ai_settings")
        el("ai_provider_pill_ollama").tap()
        waitUntil("Ollama 应选中") { self.el("ai_provider_pill_ollama").isSelected && !self.el("ai_provider_pill_gemini").isSelected }
        require("ai_provider_no_key_notice", "本地服务应提示无需 API Key")
        el("ai_provider_pill_deepseek").tap()
        waitUntil("DeepSeek 应选中") { self.el("ai_provider_pill_deepseek").isSelected }
        requireGone("ai_provider_no_key_notice")
        waitUntil("Base URL 应切到 DeepSeek 默认值") { self.fieldValue("ai_baseurl_field").contains("deepseek") }
        XCTAssertFalse(el("ai_provider_clear_button").exists, "未保存时不显示清除配置")

        func status() -> String { el("ai_provider_test_status").label }
        func tapTest() {
            scrollIntoView(el("ai_test_button"), bottomMargin: 60)
            el("ai_test_button").tap()
            require("ai_provider_test_status")
        }

        // 校验 1：缺 API Key。
        tapTest()
        waitUntil("应提示填写 API Key，实际：\(status())") { status() == "请先填写 DeepSeek 的 API Key" }
        shot("ios_dark_ai_settings_validation")

        // 校验 2：Base URL 为空。
        type("sk-fake-key-0001", into: "ai_apikey_field")
        type("", into: "ai_baseurl_field", clear: true)
        tapTest()
        waitUntil("应提示填写 Base URL，实际：\(status())") { status() == "请先填写 Base URL" }

        // 校验 3：Base URL 格式不对。
        type("ftp://example", into: "ai_baseurl_field")
        tapTest()
        waitUntil("应提示 Base URL 格式不正确，实际：\(status())") {
            status() == "Base URL 格式不正确，请使用 http:// 或 https:// 开头的地址"
        }

        //「恢复默认地址」。
        scrollIntoView(el("ai_provider_reset_base_url"))
        el("ai_provider_reset_base_url").tap()
        waitUntil("应恢复默认 Base URL") { self.fieldValue("ai_baseurl_field").contains("deepseek") }
        requireGone("ai_provider_reset_base_url")

        // 校验 4：模型为空；再用快捷模型填回。
        type("", into: "ai_model_field", clear: true)
        tapTest()
        waitUntil("应提示填写模型，实际：\(status())") { status() == "请先填写或选择一个模型名称" }
        let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ai_provider_model_chip_")).firstMatch
        scrollIntoView(chip)
        let chipModel = chip.label
        chip.tap()
        waitUntil("点快捷模型应填入模型名") { self.fieldValue("ai_model_field") == chipModel }

        // 测试连接失败态：本机不可达端口 + 假 Key。
        type("http://127.0.0.1:9/v1", into: "ai_baseurl_field", clear: true)
        tapTest()
        waitUntil("测试连接应以失败结束，实际：\(status())", timeout: 40) {
            let label = status()
            return !label.isEmpty && !label.hasPrefix("正在连接") && !label.hasPrefix("请先")
        }
        XCTAssertFalse(status().contains("连接成功"), "不可达地址不应连接成功：\(status())")
        XCTAssertFalse(status().contains("sk-fake-key-0001"), "错误文案不应泄露 API Key")
        shot("ios_dark_ai_settings_test_failed")

        // 保存并激活。
        scrollIntoView(el("ai_save_button"), bottomMargin: 60)
        el("ai_save_button").tap()
        requireText("已保存并切换至 DeepSeek（\(chipModel)）")
        scrollIntoView(el("ai_provider_clear_button"), topMargin: 120)
        require("ai_provider_clear_button", "保存后显示清除配置")

        // 设置页入口同步。
        el("ai_settings_back_button").tap()
        dismissSavePasswordPromptIfNeeded()
        scrollIntoView(el("config_ai_settings_row"))
        waitUntil("设置页入口应显示当前服务商：\(self.el("config_ai_settings_row").label)") {
            self.el("config_ai_settings_row").label.contains("DeepSeek")
        }

        // 重启后保持激活，并可清除。
        relaunch(route: "tab:me,,push:config,,push:aiSettings", store: "ai")
        waitUntil("重启后仍应激活 DeepSeek") { self.el("ai_provider_pill_deepseek").isSelected }
        XCTAssertEqual(fieldValue("ai_baseurl_field"), "http://127.0.0.1:9/v1")
        XCTAssertEqual(fieldValue("ai_model_field"), chipModel)
        el("ai_provider_toggle_obscure").tap()
        waitUntil("API Key 应保持") { self.fieldValue("ai_apikey_field") == "sk-fake-key-0001" }
        scrollIntoView(el("ai_provider_clear_button"), topMargin: 120)
        el("ai_provider_clear_button").tap()
        requireText("已清除 DeepSeek 配置")
        requireGone("ai_provider_clear_button")
    }

    // MARK: 付费墙

    func testPaywallOpenCloseAndSimulatedLockBlocksAgent() throws {
        launch(route: "tab:me")
        XCTAssertTrue(require("me_agent_card").label.contains("已解锁"))

        // 打开调试「模拟未购买」。
        tap("me_config_card")
        let lockSwitch = app.switches["paywall_debug_lock_switch"]
        scrollIntoView(lockSwitch, bottomMargin: 80)
        XCTAssertEqual(lockSwitch.value as? String, "0")
        lockSwitch.tap()
        waitUntil("模拟未购买开关应打开") { (lockSwitch.value as? String) == "1" }
        requireText("已开启模拟锁住")

        //「立即预览付费墙」弹层：打开 → 关闭键关闭。
        tap("dev_preview_paywall_button")
        require("ai_pro_paywall_sheet")
        XCTAssertEqual(require("paywall_purchase_button").label, "立即解锁（一次性买断）")
        XCTAssertTrue(el("paywall_purchase_button").isEnabled)
        require("paywall_restore_button")
        XCTAssertFalse(el("paywall_unlocked_banner").exists, "未购买时不显示已解锁横幅")
        shot("ios_dark_paywall")
        el("paywall_close_button").tap()
        requireGone("ai_pro_paywall_sheet")

        // 回到我的：Agent 入口被拦截，弹付费墙而不是进入 Agent。
        scrollIntoView(el("page_header_back"))
        el("page_header_back").tap()
        waitUntil("Agent 入口应显示「需买断」") { self.el("me_agent_card").label.contains("需买断") }
        el("me_agent_card").tap()
        require("ai_pro_paywall_sheet", "未解锁时点 Agent 应弹付费墙")
        XCTAssertFalse(el("agent_prompt_field").exists, "未解锁不应进入 Agent")

        // 点遮罩关闭。
        tapButton(labelled: "关闭付费墙")
        requireGone("ai_pro_paywall_sheet")
        require("me_agent_card")
        XCTAssertFalse(el("agent_prompt_field").exists)

        // 下拉关闭。
        el("me_agent_card").tap()
        require("ai_pro_paywall_sheet")
        let sheet = el("ai_pro_paywall_sheet")
        let start = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
        requireGone("ai_pro_paywall_sheet", "下拉应关闭付费墙")

        // 路由直达 Agent（搜索页「问 Filmly」）：整页买断门控。
        el("dock_tab_search").tap()
        tap("search_mode_picker_ask", scroll: false)
        require("ai_pro_gate_view", "未解锁时 Agent 路由应显示整页门控")
        XCTAssertFalse(el("agent_prompt_field").exists)
        shot("ios_dark_agent_gate")
        el("paywall_close_button").tap()
        require("search_input_field", "门控页关闭键应返回上一页")

        // 关闭模拟锁：Agent 恢复可进入。
        el("dock_tab_me").tap()
        tap("me_config_card")
        let lockAgain = app.switches["paywall_debug_lock_switch"]
        scrollIntoView(lockAgain, bottomMargin: 80)
        lockAgain.tap()
        waitUntil("模拟未购买开关应关闭") { (lockAgain.value as? String) == "0" }
        scrollIntoView(el("page_header_back"))
        el("page_header_back").tap()
        waitUntil("Agent 入口应恢复「已解锁」") { self.el("me_agent_card").label.contains("已解锁") }
        el("me_agent_card").tap()
        require("agent_prompt_field", "解锁后应进入 Agent")
    }

    // MARK: 辅助

    /// 关闭系统文件选择器 / 保存面板（由系统进程绘制，禁用全树 descendants(.any) 以免触发远程进程快照超时）。
    private func dismissSystemDocumentPicker(named name: String, file: StaticString = #filePath, line: UInt = #line) {
        // 不再匹配 `otherElements["Cancel"]`（iOS 26.5 保存面板里会误中顶栏 `...` 更多按钮）。
        let cancelButtons: [XCUIElement] = [
            app.buttons["取消"],
            app.buttons["Cancel"],
            app.navigationBars.buttons["Cancel"],
            app.navigationBars.buttons["取消"],
            app.buttons["关闭"],
            app.buttons["Close"],
        ]
        let sheetButtons: [XCUIElement] = [
            app.buttons["保存"],
            app.buttons["Save"],
        ]
        var cancelHit: XCUIElement?
        var sheetPresented = false
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if let found = cancelButtons.first(where: { $0.exists && $0.isHittable }) ?? cancelButtons.first(where: { $0.exists }) {
                cancelHit = found
                sheetPresented = true
                break
            }
            if sheetButtons.contains(where: { $0.exists }) {
                sheetPresented = true
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(sheetPresented, "点击「\(name)数据库」应弹出系统文件面板", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.4)
        if let target = cancelHit {
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if !target.waitForNonExistence(timeout: 4) {
                swipeDownSheet(from: 0.13)
                _ = target.waitForNonExistence(timeout: 4)
            }
        } else {
            // iOS 26.5 fileExporter 为 pageSheet（只有 `<` / `...` / `保存`，无显式取消按钮），下拉收起面板。
            swipeDownSheet(from: 0.13)
            if !el("config_export_database_button").isHittable {
                Thread.sleep(forTimeInterval: 2.0)
                if !el("config_export_database_button").isHittable {
                    swipeDownSheet(from: 0.15)
                }
            }
        }
        waitUntil("关闭面板后页面应恢复可点击", timeout: 8) {
            self.el("config_export_database_button").isHittable && self.el("config_import_database_button").isHittable
        }
    }
}

#endif
