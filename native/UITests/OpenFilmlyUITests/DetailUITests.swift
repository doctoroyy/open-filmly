import XCTest

#if os(iOS)

// MARK: - 详情页 / 播放器打开与返回

/// 交互验收：详情页（对照 Flutter `lib/features/library/media_detail_page.dart`）与播放器的「打开 → 错误态 → 返回」。
/// 演示库条目的路径是假的，真实播放由 `PlayerLiveUITests` 覆盖。
@MainActor
final class DetailUITests: FilmlyUITestCase {
    // MARK: 播放按钮

    func testMovieWithProgressShowsResumeAndRestartThenOpensPlayer() throws {
        launch(route: "media:demo-dune2")
        XCTAssertEqual(require("detail_play_button").label, "继续播放")
        XCTAssertEqual(require("detail_restart_button").label, "从头播放")
        requireText("上次播放到 39:00 / 2:46:00")
        shot("ios_dark_detail_movie")

        // 继续播放 → 播放器从断点打开 → 错误态 → 返回。
        el("detail_play_button").tap()
        require("player_close_button", timeout: 12, "继续播放应打开播放器")
        XCTAssertTrue(playerProgressValue().hasPrefix("39:00"), "应从断点 39:00 打开，实际 \(playerProgressValue())")
        requirePlayerErrorState()
        shot("ios_dark_player_error")
        el("player_error_back_button").tap()
        requireGone("player_close_button", timeout: 10)
        require("detail_play_button", "关闭播放器后回到详情页")

        // 从头播放 → 播放器从 0 打开。
        el("detail_restart_button").tap()
        require("player_close_button", timeout: 12, "从头播放应打开播放器")
        XCTAssertTrue(playerProgressValue().hasPrefix("00:00"), "从头播放不应带断点，实际 \(playerProgressValue())")
        requirePlayerErrorState()
        // 用左上角关闭键退出。
        el("player_close_button").tap()
        requireGone("player_close_button", timeout: 10)
        require("detail_play_button")
    }

    func testMovieWithoutProgressShowsPlayOnly() throws {
        launch(route: "media:demo-opp")
        XCTAssertEqual(require("detail_play_button").label, "播放")
        XCTAssertFalse(el("detail_restart_button").exists, "没有断点时不显示从头播放")
        el("detail_play_button").tap()
        require("player_close_button", timeout: 12)
        requirePlayerErrorState()
        // 错误态「重试播放」仍停留在播放器并再次回到错误态。
        el("player_error_retry_button").tap()
        requirePlayerErrorState()
        el("player_error_back_button").tap()
        requireGone("player_close_button", timeout: 10)
        require("detail_play_button")
    }

    // MARK: 收藏同步

    func testFavoriteToggleSyncsHomeMeAndFavoritesPage() throws {
        launch()
        XCTAssertEqual(require("home_category_shelf_movie").label, "电影, 3")
        require("media_card_fav_demo-opp").tap()
        let favorite = require("detail_favorite_button")
        XCTAssertEqual(favorite.label, "取消收藏")

        // 取消收藏。
        favorite.tap()
        waitUntil("收藏按钮应变为「收藏」") { self.el("detail_favorite_button").label == "收藏" }
        el("detail_back_button").tap()

        // 首页：收藏货架少一张、计数 2。
        require("home_refresh_button")
        requireGone("media_card_fav_demo-opp", "首页收藏货架应移除该片")
        require("media_card_fav_demo-dune2")
        XCTAssertEqual(el("home_shelf_more_favorites").label, "收藏，全部 2")

        // 我的：统计与入口计数同步。
        el("dock_tab_me").tap()
        XCTAssertEqual(require("me_stat_收藏").label, "2, 收藏")
        XCTAssertEqual(el("me_favorites_entry").label, "收藏, 2")

        // 收藏页：只剩 2 部。
        el("me_favorites_entry").tap()
        requireText("共 2 部")
        requireGone("media_card_favgrid_demo-opp")
        XCTAssertEqual(elements(withIdentifierPrefix: "media_card_favgrid_").count, 2)
        el("page_header_back").tap()

        // 重新收藏（从分类页进入），各处恢复为 3。
        el("dock_tab_home").tap()
        tap("home_category_shelf_movie", scroll: false)
        tap("media_card_grid_demo-opp")
        XCTAssertEqual(require("detail_favorite_button").label, "收藏")
        el("detail_favorite_button").tap()
        waitUntil("收藏按钮应变回「取消收藏」") { self.el("detail_favorite_button").label == "取消收藏" }
        el("detail_back_button").tap()
        el("page_header_back").tap()
        require("media_card_fav_demo-opp", "首页收藏货架应恢复该片")
        XCTAssertEqual(el("home_shelf_more_favorites").label, "收藏，全部 3")
        el("dock_tab_me").tap()
        XCTAssertEqual(require("me_stat_收藏").label, "3, 收藏")
    }

    // MARK: 简介「更多」

    func testOverviewMoreOpensFullTextSheet() throws {
        // 短简介：不显示「更多」。
        launch(route: "media:demo-dune2")
        require("detail_play_button")
        XCTAssertFalse(el("detail_overview_more_button").exists, "两行以内的简介不显示「更多」")
        app.terminate()

        launch(route: "media:demo-opp")
        let more = require("detail_overview_more_button", "超过两行的简介应显示「更多」")
        more.tap()
        let sheetTitle = require("detail_overview_sheet_title")
        XCTAssertEqual(sheetTitle.label, "奥本海默")
        requireText("彻底改变了他的一生，也改变了整个世界的走向")
        shot("ios_dark_detail_overview_sheet")
        swipeDownSheet(from: 0.34)
        requireGone("detail_overview_sheet_title", "下拉应关闭简介弹层")
        require("detail_play_button")
    }

    // MARK: 季 Tab 与分集

    func testSeasonTabsSwitchEpisodes() throws {
        launch(route: "media:demo-severance")
        let season1 = require("season_tab_1")
        let season2 = require("season_tab_2", "演示剧应有第 2 季")
        XCTAssertEqual(season1.label, "第1季, 3集")
        XCTAssertEqual(season2.label, "第2季, 2集")
        XCTAssertTrue(season1.isSelected)
        require("episode_card_ep-sev-1")
        XCTAssertFalse(el("episode_card_ep-sev-s2-1").exists)
        // 有进度的分集读出进度。
        XCTAssertEqual(el("episode_card_ep-sev-2").value as? String, "已播放 36%")
        XCTAssertEqual((el("episode_card_ep-sev-1").value as? String) ?? "", "")
        shot("ios_dark_detail_tv")

        season2.tap()
        require("episode_card_ep-sev-s2-1")
        requireGone("episode_card_ep-sev-1", "切到第 2 季后第 1 季分集应移除")
        XCTAssertTrue(el("season_tab_2").isSelected)
        XCTAssertFalse(el("season_tab_1").isSelected)
        XCTAssertEqual(el("episode_card_ep-sev-s2-1").label, "第 1 集 你好，科贝尔女士")

        season1.tap()
        require("episode_card_ep-sev-1")
        requireGone("episode_card_ep-sev-s2-1")

        // 分集横向滚动到第 3 集。
        el("episode_card_ep-sev-2").swipeLeft()
        waitUntil("第 3 集应滚入屏幕") { self.el("episode_card_ep-sev-3").frame.minX < self.windowFrame.maxX - 40 }
    }

    func testEpisodeInfoSheetAndEpisodePlayback() throws {
        launch(route: "media:demo-severance")
        require("episode_info_ep-sev-1").tap()
        let sheetPlay = require("episode_sheet_play_button", "ⓘ 应打开本集详情弹层")
        requireText("S01E01")
        XCTAssertTrue(app.staticTexts["善意地狱的好消息"].firstMatch.waitForExistence(timeout: 4))
        shot("ios_dark_detail_episode_sheet")

        // 下拉关闭。
        swipeDownSheet(from: 0.3)
        requireGone("episode_sheet_play_button", "下拉应关闭分集弹层")

        // 再次打开 →「播放本集」→ 播放器标题带分集。
        el("episode_info_ep-sev-1").tap()
        require("episode_sheet_play_button").tap()
        _ = sheetPlay
        require("player_close_button", timeout: 12, "「播放本集」应打开播放器")
        requireGone("episode_sheet_play_button", "起播后弹层应关闭")
        requirePlayerErrorState()
        el("player_error_back_button").tap()
        requireGone("player_close_button", timeout: 10)

        // 直接点分集卡播放（带分集断点）。
        require("episode_card_ep-sev-2").tap()
        require("player_close_button", timeout: 12, "点分集卡应打开播放器")
        XCTAssertTrue(playerProgressValue().hasPrefix("18:40"), "应从分集断点打开，实际 \(playerProgressValue())")
        requirePlayerErrorState()
        el("player_error_back_button").tap()
        requireGone("player_close_button", timeout: 10)
        require("season_tab_1")
    }

    func testTvPrimaryPlayResumesLatestEpisode() throws {
        launch(route: "media:demo-severance")
        XCTAssertEqual(require("detail_play_button").label, "继续播放")
        el("detail_play_button").tap()
        require("player_close_button", timeout: 12)
        requirePlayerErrorState()
        el("player_error_back_button").tap()
        requireGone("player_close_button", timeout: 10)
        require("detail_play_button")
    }

    // MARK: 重新匹配

    func testRematchDialogWithoutKeyGuidesToSettings() throws {
        launch(route: "media:demo-dune2")
        require("detail_re-match_button").tap()
        require("re-match_close_button", "应打开修正匹配弹层")
        requireText("未配置 TMDB API 密钥")
        XCTAssertFalse(el("re-match_search_input").exists, "未配置 Key 时不显示搜索框")
        shot("ios_dark_detail_rematch_no_key")

        // 关闭键。
        el("re-match_close_button").tap()
        requireGone("re-match_close_button")
        require("detail_play_button")

        // 下拉关闭。
        el("detail_re-match_button").tap()
        require("re-match_close_button")
        swipeDownSheet(from: 0.2)
        requireGone("re-match_close_button", "下拉应关闭修正匹配弹层")

        //「去设置」跳设置页。
        el("detail_re-match_button").tap()
        tapButton(labelled: "去设置")
        require("theme_segment_dark", "「去设置」应进入设置页")
        requireGone("re-match_close_button")
        el("page_header_back").tap()
        require("detail_play_button", "从设置返回应回到详情页")
    }

    func testRematchDialogSearchAndFilterWithKey() throws {
        // 配一个假的 TMDB Key，并把 API 指到本机不可达端口：不发任何真实网络请求。
        launch(route: "tab:me,,push:config")
        type("ui-test-key", into: "config_tmdb_api_key")
        type("http://127.0.0.1:9", into: "config_tmdb_api_base_url")
        tap("config_save_metadata_button")
        requireText("设置已保存")
        el("page_header_back").tap()
        dismissSavePasswordPromptIfNeeded()
        require("me_agent_card")
        waitUntil("回到「我的」页后底栏应可点击") { self.el("dock_tab_home").isHittable }
        el("dock_tab_home").tap()
        if !el("media_card_fav_demo-dune2").waitForExistence(timeout: 3) {
            el("dock_tab_home").tap()
        }
        require("media_card_fav_demo-dune2").tap()

        require("detail_re-match_button").tap()
        let input = require("re-match_search_input", "配置 Key 后应显示搜索框")
        XCTAssertEqual(input.value as? String, "沙丘2", "搜索框应预填片名")
        requireText("未找到匹配条目，请修改关键字重新检索。", timeout: 20)

        // 类型过滤三段切换。
        // 默认按条目类型过滤（电影条目 → 「电影」）。
        XCTAssertTrue(require("re-match_filter_movie").isSelected, "电影条目默认选中「电影」")
        XCTAssertFalse(el("re-match_filter_all").isSelected)
        el("re-match_filter_tv").tap()
        waitUntil("「电视剧」应选中") { self.el("re-match_filter_tv").isSelected && !self.el("re-match_filter_movie").isSelected }
        requireText("未找到匹配条目，请修改关键字重新检索。", timeout: 20)
        el("re-match_filter_all").tap()
        waitUntil("「全部」应选中") { self.el("re-match_filter_all").isSelected && !self.el("re-match_filter_tv").isSelected }
        el("re-match_filter_movie").tap()
        waitUntil("「电影」应选中") { self.el("re-match_filter_movie").isSelected && !self.el("re-match_filter_all").isSelected }

        // 改关键字再搜。
        type("Dune", into: "re-match_search_input", clear: true)
        el("re-match_search_button").tap()
        requireText("未找到匹配条目，请修改关键字重新检索。", timeout: 20)
        XCTAssertEqual(el("re-match_search_input").value as? String, "Dune")
        shot("ios_dark_detail_rematch_search")

        el("re-match_close_button").tap()
        requireGone("re-match_search_input")
        // 匹配未发生，条目保持不变。
        requireText("沙丘2")
    }

    // MARK: 演员 / 相关推荐

    func testCastConfigHintAndRelatedCards() throws {
        launch(route: "media:demo-dune2")
        let castHint = el("detail_cast_config_button")
        scrollIntoView(castHint)
        XCTAssertEqual(castHint.label, "配置 TMDB Key 查看演员 · 去设置")

        // 相关推荐 → 进入另一部的详情 → 返回回到原详情。
        let related = el("detail_related_card_demo-opp")
        scrollIntoView(related, bottomMargin: 120)
        related.tap()
        requireText("奥本海默")
        waitUntil("应进入《奥本海默》详情") { self.el("detail_play_button").exists && self.el("detail_play_button").label == "播放" }
        el("detail_back_button").tap()
        waitUntil("返回后应回到《沙丘2》详情") { self.text(containing: "沙丘2").exists }

        // 演员区的「去设置」。
        scrollIntoView(el("detail_cast_config_button"))
        el("detail_cast_config_button").tap()
        require("theme_segment_dark", "应进入设置页")
        el("page_header_back").tap()
        requireText("沙丘2")
    }

    func testMissingMediaShowsNotFoundAndBack() throws {
        launch(route: "media:does-not-exist")
        requireText("未找到")
        XCTAssertFalse(el("detail_play_button").exists)
        el("detail_back_button").tap()
        require("home_refresh_button")
    }

    // MARK: 辅助

    /// 播放器进度条的无障碍值，形如 `39:00 / 00:00`。
    private func playerProgressValue() -> String {
        (require("player_progress_slider").value as? String) ?? ""
    }

    private func requirePlayerErrorState(file: StaticString = #filePath, line: UInt = #line) {
        require("player_error_back_button", timeout: 20, "假路径应落到播放错误态", file: file, line: line)
        require("player_error_retry_button", file: file, line: line)
        requireText("找不到媒体文件", file: file, line: line)
    }
}

#endif
