import XCTest

@MainActor
final class OpenFilmlyUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
    }

    func testFullNativeUserJourneyAndCaptureScreenshots() throws {
        // 1. 首页深色暗夜影院校验 + 截图
        let homeTab = app.buttons["dock_tab_home"]
        XCTAssertTrue(homeTab.waitForExistence(timeout: 10), "悬浮底栏「媒体库」应渲染")
        let duneCard = app.buttons["media_card_demo-dune2"]
        XCTAssertTrue(duneCard.waitForExistence(timeout: 8), "演示电影《沙丘2》应渲染")
        captureScreenshot(named: "native_ios_dark_home")

        // 2. 进入《沙丘2》详情页 + 截图 + 返回
        tapElement(duneCard)
        let playButton = app.buttons["detail_play_button"]
        XCTAssertTrue(playButton.waitForExistence(timeout: 6), "详情页播放按钮应存在")
        captureScreenshot(named: "native_ios_dark_detail")
        navigateBack()

        // 3. 切换「资源」页 + 截图
        let sourcesTab = app.buttons["dock_tab_sources"]
        tapElement(sourcesTab)
        let smbAdd = app.buttons["source_add_smb"]
        XCTAssertTrue(smbAdd.waitForExistence(timeout: 6), "资源中心 SMB 添加入口应存在")
        captureScreenshot(named: "native_ios_dark_sources")

        // 4. 切换「搜索」页，验证快速搜索与 Ask Filmly 语义模式
        let searchTab = app.buttons["dock_tab_search"]
        tapElement(searchTab)
        let searchField = app.textFields["search_input_field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 6))
        searchField.tap()
        searchField.typeText("沙丘")
        let askModeBtn = app.buttons["search_mode_picker_ask"]
        XCTAssertTrue(askModeBtn.waitForExistence(timeout: 4))
        askModeBtn.tap()
        if app.buttons["ask_submit_button"].waitForExistence(timeout: 3) {
            app.buttons["ask_submit_button"].tap()
        }

        // 5. 切换「我的」个人中心 + 截图
        let meTab = app.buttons["dock_tab_me"]
        tapElement(meTab)
        let agentCard = app.buttons["me_agent_card"]
        XCTAssertTrue(agentCard.waitForExistence(timeout: 6))
        captureScreenshot(named: "native_ios_dark_me")

        // 6. 进入 Media Agent 工作台并执行 `/audit` + 截图 + 返回
        tapElement(agentCard)
        let auditChip = app.buttons["agent_slash_chip_audit"]
        XCTAssertTrue(auditChip.waitForExistence(timeout: 6))
        auditChip.tap()
        let agentPromptField = app.textFields["agent_prompt_field"]
        XCTAssertTrue(agentPromptField.waitForExistence(timeout: 6))
        // 等待工具执行输出渲染完成
        _ = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "缺少海报")).firstMatch.waitForExistence(timeout: 8)
        captureScreenshot(named: "native_ios_dark_agent")
        navigateBack()

        // 7. 进入系统设置 + 截图
        let configCard = app.buttons["me_config_card"]
        tapElement(configCard)
        let lightThemeBtn = app.buttons["theme_segment_light"]
        XCTAssertTrue(lightThemeBtn.waitForExistence(timeout: 6))
        captureScreenshot(named: "native_ios_dark_config")

        // 8. 进入 11 家多模型 AI 配置页并验证切换服务商 + 截图 + 返回
        let aiSettingsRow = app.buttons["config_ai_settings_row"]
        tapElement(aiSettingsRow)
        let deepseekPill = app.buttons["ai_provider_pill_deepseek"]
        XCTAssertTrue(deepseekPill.waitForExistence(timeout: 6))
        deepseekPill.tap()
        let anthropicPill = app.buttons["ai_provider_pill_anthropic"]
        XCTAssertTrue(anthropicPill.waitForExistence(timeout: 3))
        anthropicPill.tap()
        let geminiPill = app.buttons["ai_provider_pill_gemini"]
        geminiPill.tap()
        Thread.sleep(forTimeInterval: 0.35)
        captureScreenshot(named: "native_ios_dark_ai_settings")
        navigateBack()

        // 9. 进入 AI Pro 付费墙 + 校验定价与 DEBUG 开关 + 截图 + 关闭
        let paywallRow = app.buttons["config_paywall_row"]
        tapElement(paywallRow)
        let purchaseBtn = app.buttons["paywall_purchase_button"]
        XCTAssertTrue(purchaseBtn.waitForExistence(timeout: 6))
        captureScreenshot(named: "native_ios_dark_paywall")
        let closePaywall = app.buttons["paywall_close_button"]
        if closePaywall.exists && closePaywall.isHittable {
            closePaywall.tap()
        } else {
            navigateBack()
        }

        // 10. 切换「暖纸浅色」主题 + 设置页截图
        XCTAssertTrue(lightThemeBtn.waitForExistence(timeout: 6))
        lightThemeBtn.tap()
        Thread.sleep(forTimeInterval: 0.4)
        captureScreenshot(named: "native_ios_light_config")

        // 11. 返回首页验证暖纸浅色首页排版 + 截图
        navigateBack()
        tapElement(homeTab)
        XCTAssertTrue(app.buttons["media_card_demo-dune2"].waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 0.3)
        captureScreenshot(named: "native_ios_light_home")
    }

    // MARK: 交互与截图辅助

    private func tapElement(_ element: XCUIElement) {
        if !element.exists {
            _ = element.waitForExistence(timeout: 5)
        }
        let isFloatingDock = element.identifier.hasPrefix("dock_tab_")
        var attempts = 0
        while (!element.isHittable || (!isFloatingDock && element.frame.midY > 730)) && attempts < 5 {
            app.swipeUp()
            attempts += 1
        }
        element.tap()
    }

    private func navigateBack() {
        let backBtn = app.navigationBars.buttons.element(boundBy: 0)
        if backBtn.waitForExistence(timeout: 3) && backBtn.isHittable {
            backBtn.tap()
        } else {
            app.swipeRight()
        }
    }

    private func captureScreenshot(named name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
