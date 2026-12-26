import XCTest

#if os(iOS)

// MARK: - 资源库 / Agent

/// 交互验收：对照 Flutter `lib/features/sources/*`、`lib/features/config/*_browser_page.dart`、
/// `lib/features/intelligence/media_agent_page.dart`。所有地址都指向本机不可达端口或不存在的主机名，不访问真实设备。
@MainActor
final class SourcesAndAgentUITests: FilmlyUITestCase {
    // MARK: 资源库：添加文件源

    func testAddSourcePageOptionsAndValidationAndSave() throws {
        launch(route: "tab:sources")
        require("sources_add_button")
        shot("ios_dark_sources")
        XCTAssertEqual(elements(withIdentifierPrefix: "resource_source_").filter { !$0.identifier.hasSuffix("_more") }.count, 3)

        tap("sources_add_button")
        require("source_card_local_folder")
        require("source_card_webdav")
        require("source_card_openlist")
        require("source_card_smb")
        require("source_card_emby")
        require("source_card_jellyfin")
        shot("ios_dark_sources_add")
        // 遵守 App Store 2.1(a)：已移除未完成功能的“即将支持”云盘死选项。
        let cloud = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source_card_cloud_")).firstMatch
        XCTAssertFalse(cloud.exists, "未开放的云盘占位项不应出现在上架页面")

        // 本地目录入口。
        el("source_card_local_folder").tap()
        require("local_folders_scan_button")
        el("local_folders_back_button").tap()
        require("source_card_smb")

        // SMB 编辑页：校验。
        el("source_card_smb").tap()
        require("resource_source_save_button")
        XCTAssertEqual(fieldValue("resource_source_name_input"), "我的 SMB")
        XCTAssertEqual(fieldValue("smb_port_input"), "445")
        type("", into: "resource_source_name_input", clear: true)
        tap("resource_source_save_button")
        XCTAssertEqual(require("resource_source_error_text").label, "请输入文件源名称")
        type("书房 NAS", into: "resource_source_name_input")
        type("", into: "smb_host_input", clear: true)
        tap("resource_source_save_button")
        waitUntil("应提示输入地址") { self.el("resource_source_error_text").label == "请输入地址" }
        shot("ios_dark_sources_edit_validation")

        // 填完保存 → 回到资源库并出现新条目。
        type("study-nas.invalid", into: "smb_host_input")
        type("alice", into: "resource_source_username_input", clear: true)
        type("media", into: "resource_source_path_input", clear: true)
        tap("resource_source_save_button")
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button", "保存后应回到资源库")
        require("dock_tab_sources")
        let created = app.buttons.matching(NSPredicate(format: "label == %@", "书房 NAS, study-nas.invalid")).firstMatch
        XCTAssertTrue(created.waitForExistence(timeout: 6), "资源库应出现新保存的 SMB 源")
        XCTAssertEqual(elements(withIdentifierPrefix: "resource_source_").filter { !$0.identifier.hasSuffix("_more") }.count, 4)

        // 「我的」统计同步为 4。
        el("dock_tab_me").tap()
        XCTAssertEqual(require("me_stat_文件源").label, "4, 文件源")
    }

    func testWebDavAndEmbyEditorsSave() throws {
        launch(route: "tab:sources,,push:addSource")

        // WebDAV：协议切换 + 地址拼装。
        tap("source_card_webdav")
        require("resource_source_save_button")
        XCTAssertEqual(fieldValue("resource_source_name_input"), "我的 WebDAV")
        let https = button(labelled: "HTTPS")
        let http = button(labelled: "HTTP")
        XCTAssertTrue(http.waitForExistence(timeout: 4))
        XCTAssertTrue(http.isSelected, "新建 WebDAV 默认 HTTP")
        https.tap()
        waitUntil("应切到 HTTPS") { https.isSelected && !http.isSelected }
        type("云端 DAV", into: "resource_source_name_input", clear: true)
        type("dav.example.invalid", into: "webdav_address_input", clear: true)
        type("8443", into: "webdav_port_input", clear: true)
        type("/dav", into: "resource_source_path_input", clear: true)
        tap("resource_source_save_button")
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")
        let dav = app.buttons.matching(NSPredicate(format: "label == %@", "云端 DAV, https://dav.example.invalid:8443/dav")).firstMatch
        XCTAssertTrue(dav.waitForExistence(timeout: 6), "应按协议 / 端口 / 路径拼出 WebDAV 地址")

        // Emby：校验 + 保存。
        tap("sources_add_button")
        tap("source_card_emby")
        require("resource_source_save_button")
        XCTAssertFalse(el("smb_port_input").exists, "媒体服务器没有端口字段")
        XCTAssertFalse(el("resource_source_path_input").exists, "媒体服务器没有路径字段")
        type("", into: "smb_host_input", clear: true)
        tap("resource_source_save_button")
        XCTAssertEqual(require("resource_source_error_text").label, "请输入地址")
        type("http://emby.example.invalid:8096", into: "smb_host_input")
        type("客厅 Emby", into: "resource_source_name_input", clear: true)
        tap("resource_source_save_button")
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")
        let emby = app.buttons.matching(NSPredicate(format: "label == %@", "客厅 Emby, http://emby.example.invalid:8096")).firstMatch
        XCTAssertTrue(emby.waitForExistence(timeout: 6))

        // 返回键：编辑页 → 添加页 → 资源库。
        tap("sources_add_button")
        tap("source_card_jellyfin")
        require("resource_source_save_button")
        el("resource_page_back_button").tap()
        require("source_card_jellyfin")
        el("resource_page_back_button").tap()
        require("sources_add_button")
    }

    func testOpenListEditorSaveAndBrowserValidation() throws {
        launch(route: "tab:sources,,push:addSource")

        // OpenList 编辑页：默认端口 5244、HTTP 协议、保存后出现在资源库。
        tap("source_card_openlist")
        require("resource_source_save_button")
        XCTAssertEqual(fieldValue("resource_source_name_input"), "我的 OpenList")
        XCTAssertEqual(fieldValue("openlist_port_input"), "5244")
        type("家庭 OpenList", into: "resource_source_name_input", clear: true)
        type("openlist.example.invalid", into: "openlist_address_input", clear: true)
        type("/aliyun", into: "resource_source_path_input", clear: true)
        tap("resource_source_save_button")
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")

        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "家庭 OpenList")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6), "保存后资源库应出现 OpenList 条目")
        card.tap()

        // OpenList 浏览器：空地址校验 + 不可达地址失败态。
        require("openlist_connect_button")
        type("", into: "openlist_url_input", clear: true)
        tap("openlist_connect_button")
        XCTAssertEqual(require("openlist_error_text").label, "请输入 OpenList 服务地址")
        type("http://127.0.0.1:9", into: "openlist_url_input")
        tap("openlist_connect_button")
        waitUntil("OpenList 应报连接失败", timeout: 30) {
            self.el("openlist_error_text").exists && self.el("openlist_error_text").label.hasPrefix("连接失败")
        }
        el("openlist_back_button").tap()
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")
    }

    // MARK: 资源库：更多面板 / 编辑 / 删除

    func testSourceMoreSheetEditAndDeleteConfirm() throws {
        launch(route: "tab:sources")
        let smbCard = app.buttons.matching(NSPredicate(format: "label == %@", "家庭 NAS · SMB2, nas.home.local")).firstMatch
        XCTAssertTrue(smbCard.waitForExistence(timeout: 8))
        let more = el("\(smbCard.identifier)_more")

        // 更多面板：打开 → 取消。
        more.tap()
        require("source_action_browse")
        require("source_action_import")
        require("source_action_edit")
        require("source_action_delete")
        shot("ios_dark_sources_more_sheet")
        el("source_action_cancel").tap()
        requireGone("source_action_edit")

        // 点遮罩关闭。
        more.tap()
        require("source_action_edit")
        let scrim = el("sources_modal_scrim")
        scrim.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        requireGone("source_action_edit", "点遮罩应关闭更多面板")

        // 编辑：预填 → 改名保存。
        more.tap()
        el("source_action_edit").tap()
        require("resource_source_save_button")
        XCTAssertEqual(fieldValue("resource_source_name_input"), "家庭 NAS · SMB2")
        XCTAssertEqual(fieldValue("smb_host_input"), "nas.home.local")
        XCTAssertEqual(fieldValue("resource_source_username_input"), "xiaoyu")
        XCTAssertEqual(fieldValue("resource_source_path_input"), "/Media")
        type("家庭 NAS 改名", into: "resource_source_name_input", clear: true)
        tap("resource_source_save_button")
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")
        let renamed = app.buttons.matching(NSPredicate(format: "label == %@", "家庭 NAS 改名, nas.home.local")).firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 6), "改名后列表应更新")
        XCTAssertEqual(elements(withIdentifierPrefix: "resource_source_").filter { !$0.identifier.hasSuffix("_more") }.count, 3, "编辑不应新增条目")

        // 删除：确认框取消。
        el("\(renamed.identifier)_more").tap()
        el("source_action_delete").tap()
        require("source_delete_confirm_button")
        requireText("删除「家庭 NAS 改名」？")
        requireText("只会移除保存的连接信息，不会删除远端文件。")
        shot("ios_dark_sources_delete_confirm")
        el("source_delete_cancel_button").tap()
        requireGone("source_delete_confirm_button")
        XCTAssertTrue(renamed.exists, "取消后条目仍在")

        // 删除：确认。
        el("\(renamed.identifier)_more").tap()
        el("source_action_delete").tap()
        require("source_delete_confirm_button").tap()
        requireText("已删除资源源「家庭 NAS 改名」")
        XCTAssertTrue(renamed.waitForNonExistence(timeout: 6), "确认后条目应移除")
        XCTAssertEqual(elements(withIdentifierPrefix: "resource_source_").filter { !$0.identifier.hasSuffix("_more") }.count, 2)

        // 刷新按钮。
        requireTextGone("已删除资源源", timeout: 8)
        tap("sources_refresh_button", scroll: false)
        requireText("已刷新资源源列表")
    }

    // MARK: 资源库：浏览器页连接校验与失败态

    func testBrowserPagesValidateAndReportConnectionFailure() throws {
        launch(route: "tab:sources")

        // SMB：点卡片进入浏览器页，预填已保存的连接信息。
        let smbCard = app.buttons.matching(NSPredicate(format: "label == %@", "家庭 NAS · SMB2, nas.home.local")).firstMatch
        XCTAssertTrue(smbCard.waitForExistence(timeout: 8))
        smbCard.tap()
        require("smb_connect_button")
        XCTAssertEqual(fieldValue("smb_host_input"), "nas.home.local")
        type("", into: "smb_host_input", clear: true)
        tap("smb_connect_button")
        XCTAssertEqual(require("smb_error_text").label, "请输入 NAS 主机地址")
        // 本机不可达端口：连接失败态。
        type("127.0.0.1", into: "smb_host_input")
        tap("smb_connect_button")
        waitUntil("SMB 应报连接失败", timeout: 30) {
            self.el("smb_error_text").exists && self.el("smb_error_text").label.hasPrefix("连接失败")
        }
        shot("ios_dark_smb_connect_failed")
        el("smb_back_button").tap()
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")

        // WebDAV。
        let davCard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "客厅 WebDAV 影音库")).firstMatch
        davCard.tap()
        require("webdav_connect_button")
        type("", into: "webdav_url_input", clear: true)
        tap("webdav_connect_button")
        XCTAssertEqual(require("webdav_error_text").label, "请输入 WebDAV 地址")
        type("http://127.0.0.1:9/dav", into: "webdav_url_input")
        tap("webdav_connect_button")
        waitUntil("WebDAV 应报连接失败", timeout: 30) {
            self.el("webdav_error_text").exists && self.el("webdav_error_text").label.hasPrefix("连接失败")
        }
        el("webdav_back_button").tap()
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")

        // Emby。
        let embyCard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Emby 主机库")).firstMatch
        embyCard.tap()
        require("emby_connect_button")
        type("", into: "emby_url_input", clear: true)
        tap("emby_connect_button")
        XCTAssertEqual(require("emby_error_text").label, "请输入服务器地址")
        type("http://127.0.0.1:9", into: "emby_url_input")
        tap("emby_connect_button")
        waitUntil("Emby 应报连接失败", timeout: 30) {
            self.el("emby_error_text").exists && self.el("emby_error_text").label.hasPrefix("连接失败")
        }
        el("emby_back_button").tap()
        dismissSavePasswordPromptIfNeeded()
        require("sources_add_button")
    }

    // MARK: 本地目录页

    func testLocalFoldersPageActions() throws {
        launch(route: "tab:sources")
        tap("source_card_local")
        requireText("本地视频")
        requireText("已添加 1 个导入目录。")
        require("local_folders_add_button")
        shot("ios_dark_local_folders")

        // 扫描全部：演示根目录不存在，条目应保留。
        tap("local_folders_scan_button")
        requireText("扫描完成：发现 0 个文件", timeout: 15)

        // 重新匹配元数据：未配置 Key 时提示。
        requireTextGone("扫描完成", timeout: 8)
        tap("local_folders_refresh_metadata_button")
        requireText("请先在设置中配置 TMDB API Key")

        // 导入视频：弹系统文件选择器，取消后回到本页。
        tap("local_folders_add_button")
        let pickerCandidates: [XCUIElement] = [
            app.buttons["取消"],
            app.buttons["Cancel"],
            app.navigationBars.buttons["Cancel"],
            app.otherElements["Cancel"],
            app.otherElements["取消"],
        ]
        var hitPicker: XCUIElement?
        let pickerDeadline = Date().addingTimeInterval(15)
        while Date() < pickerDeadline {
            if let found = pickerCandidates.first(where: { $0.exists }) {
                hitPicker = found
                break
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertNotNil(hitPicker, "「导入视频」应弹出系统文件选择器")
        hitPicker?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        require("local_folders_scan_button")

        // 移除目录 → 空态。
        tap("local_folder_remove_/NAS")
        requireText("还没有导入本地视频")
        requireGone("local_folder_remove_/NAS")
        shot("ios_dark_local_folders_empty")

        // 没有目录时「扫描全部」按钮按设计禁用。
        XCTAssertFalse(el("local_folders_scan_button").isEnabled, "没有目录时扫描按钮应禁用")

        // 扫描没有清掉演示库。
        el("local_folders_back_button").tap()
        el("dock_tab_home").tap()
        require("media_card_fav_demo-dune2")
        XCTAssertEqual(el("home_category_shelf_movie").label, "电影, 3")
    }

    // MARK: Agent

    private func openAgent() {
        launch(route: "tab:me,,push:agent")
        require("agent_prompt_field")
        XCTAssertEqual(require("agent_provider_chip").label, "本地模式")
    }

    private func send(_ prompt: String) {
        type(prompt, into: "agent_prompt_field")
        let sendButton = el("agent_send_button")
        waitUntil("发送键应可用") { sendButton.isEnabled }
        sendButton.tap()
    }

    /// 等待当前任务的实际结果，避免输入气泡或前一轮回复让断言提前通过。
    private func waitForTurnIdle(expectedFragment: String, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("等待 Agent 回复「\(expectedFragment)」", timeout: 40, file: file, line: line) {
            !self.el("agent_stop_button").exists && !self.el("agent_live_turn").exists
                && self.text(containing: expectedFragment).exists
        }
    }

    func testAgentAuditMemoryAndNaturalLanguageRespondInLocalMode() throws {
        openAgent()
        require("agent_conversation_empty")
        XCTAssertFalse(el("agent_send_button").isEnabled, "空输入时发送键禁用")
        shot("ios_dark_agent_empty")

        // /audit
        send("/audit")
        require("agent_conversation_thread", timeout: 15)
        waitForTurnIdle(expectedFragment: "媒体库只读体检完成")
        shot("ios_dark_agent_audit")

        // /memory（LazyVStack 会回收滚出顶部的旧消息，改用回复文本断言而非总数 >= 4）
        send("/memory")
        waitForTurnIdle(expectedFragment: "观看记忆摘要")

        // 演示库中《沙丘2》和《人生切割术》已有进度，仅 Interstellar 符合全部条件。
        send("推荐几部高分未看的科幻片")
        waitForTurnIdle(expectedFragment: "挑选了 1 部影片")
        let card = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "agent_result_", "Interstellar")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), "应展示未看科幻片 Interstellar 的海报卡")
        XCTAssertEqual(require("agent_followup_1").label, "收藏第一部")
        XCTAssertFalse(el("agent_error_card").exists, "本地模式不应报错")
        shot("ios_dark_agent_natural_language")
        // 输入框在发送后清空。
        XCTAssertTrue(["", "输入问题，或键入 / 使用快捷指令…"].contains(fieldValue("agent_prompt_field")))
    }

    func testAgentFollowUpRefersToSearchCard() throws {
        openAgent()
        send("/find 沙丘")
        waitForTurnIdle(expectedFragment: "共找到 1 部")
        let chip = require("agent_followup_1")
        XCTAssertEqual(chip.label, "取消收藏第一部")
        guard chip.label == "取消收藏第一部" else { return }
        chip.tap()
        waitForTurnIdle(expectedFragment: "已取消收藏《沙丘2》")
        send("收藏第1个")
        waitForTurnIdle(expectedFragment: "已将《沙丘2》加入收藏")
        shot("ios_agent_follow_up")
    }

    func testAgentSuggestionChipAndSlashMenu() throws {
        openAgent()

        // 斜杠菜单：键入 `/` 弹出，需参数的 /find 点选后填入 `/find ` 不直接发送。
        type("/", into: "agent_prompt_field")
        require("agent_slash_menu", "键入 / 应弹出斜杠菜单")
        require("agent_slash_item_audit")
        require("agent_slash_item_find")
        require("agent_slash_item_memory")
        shot("ios_dark_agent_slash_menu")
        el("agent_prompt_field").typeText("fi")
        requireGone("agent_slash_item_audit", "按前缀过滤后应只剩 /find")
        require("agent_slash_item_find").tap()
        requireGone("agent_slash_menu")
        waitUntil("点选后输入框应填入 /find，实际：\(self.fieldValue("agent_prompt_field"))") {
            self.fieldValue("agent_prompt_field").hasPrefix("/find")
        }

        // 无参数立即发送指令：/memory 点选后直接进入对话流并返回观看记忆。
        type("/me", into: "agent_prompt_field", clear: true)
        require("agent_slash_item_memory").tap()
        requireGone("agent_slash_menu")
        require("agent_conversation_thread", timeout: 15)
        waitForTurnIdle(expectedFragment: "观看记忆摘要")

        // 新对话回到空态，点建议胶囊直接发送。
        el("agent_new_conversation").tap()
        require("agent_conversation_empty")
        el("agent_slash_chip_audit").tap()
        require("agent_conversation_thread", timeout: 15)
        waitForTurnIdle(expectedFragment: "媒体库只读体检完成")
    }

    func testAgentRenameStarterPreviewsLibraryWithoutApproval() throws {
        openAgent()
        let chip = require("agent_suggestion_3")
        XCTAssertEqual(chip.label, "预览文件名整理方案")
        chip.tap()
        waitForTurnIdle(expectedFragment: "待审批")
        require("agent_plan_panel")
        requireText("Interstellar")
        XCTAssertFalse(el("agent_plan_receipt").exists)
    }

    func testAgentConversationsNewSwitchRenameDelete() throws {
        openAgent()
        send("/audit")
        waitForTurnIdle(expectedFragment: "媒体库只读体检完成")
        let firstTitle = el("agent_thread_title").label

        // 新建第二个会话。
        el("agent_new_conversation").tap()
        require("agent_conversation_empty")
        send("/memory")
        waitForTurnIdle(expectedFragment: "观看记忆摘要")
        XCTAssertFalse(text(containing: "媒体库只读体检完成").exists, "新会话不应带上一个会话的内容")

        // 历史面板里有两个会话。
        el("agent_open_history").tap()
        require("agent_conversation_history")
        var rows = elements(withIdentifierPrefix: "agent_conversation_").filter {
            !["agent_conversation_history", "agent_conversation_thread", "agent_conversation_empty"].contains($0.identifier)
        }
        XCTAssertEqual(rows.count, 2, "应有两个历史会话")
        shot("ios_dark_agent_history")

        // 切回第一个会话（列表按最近活跃排序，第一个会话在下方）。
        let rowIds = rows.map(\.identifier)
        let olderRow = el(rowIds[1])
        olderRow.buttons.firstMatch.tap()
        requireGone("agent_conversation_history", "选择会话后历史面板应关闭")
        requireText("媒体库只读体检完成")
        if !firstTitle.isEmpty {
            waitUntil("标题应切回第一个会话") { self.el("agent_thread_title").label == firstTitle }
        }

        // 重命名当前会话。
        el("agent_open_history").tap()
        require("agent_conversation_history")
        el(rowIds[1]).buttons["会话操作"].tap()
        tapButton(labelled: "重命名")
        require("agent_rename_field")
        type("体检记录", into: "agent_rename_field", clear: true)
        tapButton(labelled: "保存")
        requireGone("agent_rename_field")
        waitUntil("会话标题应更新为「体检记录」") { self.el("agent_thread_title").label == "体检记录" }

        // 删除：先取消，再确认。
        el("agent_open_history").tap()
        require("agent_conversation_history")
        el(rowIds[1]).buttons["会话操作"].tap()
        tapButton(labelled: "删除")
        requireText("删除此对话？")
        tapButton(labelled: "取消")
        requireTextGone("删除此对话？")

        el("agent_open_history").tap()
        require("agent_conversation_history")
        el(rowIds[1]).buttons["会话操作"].tap()
        tapButton(labelled: "删除")
        requireText("删除此对话？")
        shot("ios_dark_agent_delete_confirm")
        app.buttons.matching(NSPredicate(format: "label == %@", "删除")).allElementsBoundByIndex.last?.tap()
        requireTextGone("删除此对话？")

        el("agent_open_history").tap()
        require("agent_conversation_history")
        rows = elements(withIdentifierPrefix: "agent_conversation_").filter {
            !["agent_conversation_history", "agent_conversation_thread", "agent_conversation_empty"].contains($0.identifier)
        }
        XCTAssertEqual(rows.map(\.identifier), [rowIds[0]], "删除后只剩另一个会话")

        // 历史面板里的「新对话」。
        el("agent_sheet_new_conversation").tap()
        requireGone("agent_conversation_history")
        require("agent_conversation_empty")
    }

    func testAgentProviderChipAndModeBadgeOpenSwitcher() throws {
        openAgent()
        el("agent_provider_chip").tap()
        require("agent_provider_switcher", "点模型胶囊应打开模型切换面板")
        shot("ios_dark_agent_provider_switcher")
        el("agent_switcher_open_settings").tap()
        require("ai_provider_pill_gemini", "「AI 设置」应进入 AI 服务页")
        requireGone("agent_provider_switcher")
        el("ai_settings_back_button").tap()
        require("agent_prompt_field", "从 AI 设置返回应回到 Agent")

        // 输入区的模式徽标同样引导去配置。
        el("agent_mode_badge").tap()
        waitUntil("模式徽标应打开模型切换面板或 AI 设置") {
            self.el("agent_provider_switcher").exists || self.el("ai_provider_pill_gemini").exists
        }
    }
}

#endif
