import XCTest

#if os(iOS)

// MARK: - 壳层 / 首页 / 分类 / 收藏 / 最近播放

/// 交互验收（iPhone 布局）：4 Tab + 悬浮坞站、二级页进出、首页与媒体库各页。
/// 对照 Flutter `lib/features/shell/app_shell.dart`、`lib/features/home/home_page.dart`、
/// `lib/features/library/*`。
@MainActor
final class OpenFilmlyUITests: FilmlyUITestCase {
    // MARK: 4 Tab 与坞站

    func testTabsSwitchAndDockOnlyOnRootPages() throws {
        launch()
        require("dock_tab_home")
        require("media_card_demo-dune2", "首页应渲染演示电影")

        el("dock_tab_sources").tap()
        require("sources_add_button")
        XCTAssertTrue(el("dock_tab_sources").isSelected)
        XCTAssertFalse(el("media_card_demo-dune2").exists, "切到资源 Tab 后首页内容应移除")

        el("dock_tab_search").tap()
        require("search_input_field")
        XCTAssertTrue(el("dock_tab_search").isSelected)

        el("dock_tab_me").tap()
        require("me_agent_card")
        XCTAssertTrue(el("dock_tab_me").isSelected)

        el("dock_tab_home").tap()
        require("home_refresh_button")
        XCTAssertTrue(el("dock_tab_home").isSelected)

        // 进入二级页：坞站隐藏；返回根页：坞站恢复。
        el("home_category_shelf_movie").tap()
        require("library_sort_button")
        requireGone("dock_tab_home", "二级页不显示坞站")
        el("page_header_back").tap()
        require("dock_tab_home", "回到根页后坞站恢复")

        // 每个 Tab 的二级页都隐藏坞站。
        el("dock_tab_sources").tap()
        tap("sources_add_button")
        require("source_card_smb")
        requireGone("dock_tab_sources")
        el("resource_page_back_button").tap()
        require("dock_tab_sources")

        el("dock_tab_me").tap()
        tap("me_config_card")
        require("theme_segment_dark")
        requireGone("dock_tab_me")
        el("page_header_back").tap()
        require("dock_tab_me")

        // 在二级页里点别的 Tab 不可能（坞站已隐藏）；回根后切 Tab，再切回来应回到该 Tab 根页。
        el("dock_tab_home").tap()
        require("home_refresh_button")
    }

    // MARK: 二级页进入与返回（返回键 + 边缘右滑）

    private struct SecondaryPage {
        let name: String
        let tab: String
        /// 从 Tab 根页依次点击的入口。
        let path: [String]
        /// 进入后必须出现的元素。
        let marker: String
        /// 页面自绘返回键。
        let back: String
        /// 返回后根页上必须出现的元素。
        let rootMarker: String
    }

    private var secondaryPages: [SecondaryPage] {
        [
            SecondaryPage(name: "分类页", tab: "dock_tab_home", path: ["home_category_shelf_tv"], marker: "library_sort_button", back: "page_header_back", rootMarker: "home_refresh_button"),
            SecondaryPage(name: "收藏页", tab: "dock_tab_me", path: ["me_favorites_entry"], marker: "media_card_favgrid_demo-dune2", back: "page_header_back", rootMarker: "me_agent_card"),
            SecondaryPage(name: "最近播放", tab: "dock_tab_home", path: ["continue_more_button"], marker: "media_card_recent_demo-dune2", back: "page_header_back", rootMarker: "home_refresh_button"),
            SecondaryPage(name: "详情页", tab: "dock_tab_home", path: ["media_card_fav_demo-opp"], marker: "detail_play_button", back: "detail_back_button", rootMarker: "home_refresh_button"),
            SecondaryPage(name: "设置页", tab: "dock_tab_me", path: ["me_config_card"], marker: "theme_segment_dark", back: "page_header_back", rootMarker: "me_agent_card"),
            SecondaryPage(name: "Agent", tab: "dock_tab_me", path: ["me_agent_card"], marker: "agent_prompt_field", back: "agent_back_button", rootMarker: "me_agent_card"),
            SecondaryPage(name: "我的·分类", tab: "dock_tab_me", path: ["me_shelf_anime"], marker: "library_sort_button", back: "page_header_back", rootMarker: "me_agent_card"),
            SecondaryPage(name: "本地目录", tab: "dock_tab_sources", path: ["source_card_local"], marker: "local_folders_scan_button", back: "local_folders_back_button", rootMarker: "sources_add_button"),
            SecondaryPage(name: "添加文件源", tab: "dock_tab_sources", path: ["sources_add_button"], marker: "source_card_webdav", back: "resource_page_back_button", rootMarker: "sources_add_button"),
            SecondaryPage(name: "搜索·分类", tab: "dock_tab_search", path: ["search_shortcut_movie"], marker: "library_sort_button", back: "page_header_back", rootMarker: "search_input_field"),
        ]
    }

    func testSecondaryPagesEnterAndReturnWithBackButton() throws {
        launch()
        for page in secondaryPages {
            XCTContext.runActivity(named: "\(page.name)：返回键") { _ in
                el(page.tab).tap()
                for step in page.path { tap(step) }
                require(page.marker, "\(page.name) 应打开")
                requireGone(page.tab, "\(page.name) 不显示坞站")
                XCTAssertTrue(el(page.back).isHittable, "\(page.name) 返回键应可点")
                el(page.back).tap()
                require(page.rootMarker, "\(page.name) 返回后应回到根页")
                require(page.tab)
            }
        }
    }

    func testSecondaryPagesReturnWithEdgeSwipe() throws {
        launch()
        for page in secondaryPages {
            XCTContext.runActivity(named: "\(page.name)：边缘右滑") { _ in
                el(page.tab).tap()
                for step in page.path { tap(step) }
                require(page.marker, "\(page.name) 应打开")
                swipeBackFromEdge()
                require(page.rootMarker, "\(page.name) 边缘右滑后应回到根页")
                requireGone(page.marker, "\(page.name) 应已出栈")
                require(page.tab)
            }
        }
    }

    /// 多级压栈：设置 → AI 服务 → 返回键回设置 → 边缘右滑回我的。
    func testNestedStackReturnsLevelByLevel() throws {
        launch()
        el("dock_tab_me").tap()
        tap("me_config_card")
        tap("config_ai_settings_row")
        require("ai_provider_pill_gemini")
        el("ai_settings_back_button").tap()
        require("theme_segment_dark", "应回到设置页而不是根页")
        tap("config_ai_settings_row")
        require("ai_provider_pill_gemini")
        swipeBackFromEdge()
        require("theme_segment_dark")
        swipeBackFromEdge()
        require("me_agent_card")
        require("dock_tab_me")
    }

    // MARK: 首页

    func testHomeCategoryChipsOpenShelfPages() throws {
        launch()
        let chips: [(id: String, title: String)] = [
            ("home_category_shelf_movie", "电影"),
            ("home_category_shelf_tv", "电视剧"),
            ("home_category_shelf_anime", "动漫"),
            ("home_category_shelf_documentary", "纪录片"),
        ]
        for chip in chips {
            tap(chip.id, scroll: false)
            require("library_sort_button")
            XCTAssertTrue(app.staticTexts[chip.title].firstMatch.waitForExistence(timeout: 4), "分类页标题应为 \(chip.title)")
            XCTAssertEqual(fieldPlaceholder("library_search_field"), "搜索\(chip.title)...")
            el("page_header_back").tap()
            require("home_refresh_button")
        }
        // 计数与首页一致：电影 3 部。
        XCTAssertEqual(el("home_category_shelf_movie").label, "电影, 3")
        tap("home_category_shelf_movie", scroll: false)
        requireText("共 3 部")
        XCTAssertEqual(elements(withIdentifierPrefix: "media_card_grid_").count, 3)
        el("page_header_back").tap()

        // 胶囊栏横向滚动后可点「收藏」。
        let favorites = el("home_category_favorites")
        el("home_category_shelf_documentary").swipeLeft()
        XCTAssertTrue(favorites.waitForExistence(timeout: 4))
        favorites.tap()
        requireText("我的收藏")
        require("media_card_favgrid_demo-dune2")
        el("page_header_back").tap()
        require("home_refresh_button")
    }

    func testHomeShelfMoreLinksAndPosterOpenDetail() throws {
        launch()
        require("media_card_fav_demo-dune2")

        tapButton(labelled: "最近播放，全部 2")
        requireText("最近播放")
        require("media_card_recent_demo-dune2")
        el("page_header_back").tap()

        tapButton(labelled: "收藏，全部 3")
        requireText("我的收藏")
        el("page_header_back").tap()

        let moviesMore = button(labelled: "电影，全部 3")
        scrollIntoView(moviesMore, bottomMargin: 120)
        moviesMore.tap()
        require("media_card_grid_demo-opp")
        el("page_header_back").tap()

        let tvMore = button(labelled: "电视剧，全部 1")
        scrollIntoView(tvMore, bottomMargin: 120)
        tvMore.tap()
        require("media_card_grid_demo-severance")
        el("page_header_back").tap()

        // 海报进详情。
        let poster = el("media_card_demo-opp")
        scrollIntoView(poster, bottomMargin: 120)
        poster.tap()
        require("detail_play_button")
        requireText("奥本海默")
        el("detail_back_button").tap()
        require("home_refresh_button")
    }

    func testHomeRefreshAndAddSourceButtons() throws {
        launch()
        tap("home_refresh_button", scroll: false)
        requireRefreshToast()
        // 刷新不应弄丢演示数据。
        require("media_card_fav_demo-dune2")
        XCTAssertEqual(el("home_category_shelf_movie").label, "电影, 3")
        XCTAssertEqual(el("home_category_shelf_tv").label, "电视剧, 1")
        require("continue_card_demo-severance")

        tap("home_add_source_button", scroll: false)
        require("sources_add_button", "「+」应跳到资源 Tab")
        XCTAssertTrue(el("dock_tab_sources").isSelected)
    }

    func testHomePullToRefresh() throws {
        launch()
        require("media_card_fav_demo-dune2")
        // 从竖向滚动区内容标题（最近播放）向下慢速拖拽并释放触发 .refreshable（避开底部系统条区域）。
        let anchor = app.staticTexts["最近播放"].firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 6))
        let start = anchor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        requireRefreshToast()
        require("media_card_fav_demo-dune2")
    }

    func testHomeContinueCardTapAndLongPressMenu() throws {
        launch()
        let card = require("continue_card_demo-dune2")
        XCTAssertEqual(card.label, "沙丘2，已播放 39:00 / 2:46:00")

        // 长按：弹出「继续播放 / 查看影片详情」菜单。
        card.press(forDuration: 0.9)
        let detailItem = button(labelled: "查看影片详情")
        XCTAssertTrue(detailItem.waitForExistence(timeout: 5), "长按续播卡应弹出菜单")
        XCTAssertTrue(button(labelled: "继续播放").exists)
        XCTAssertFalse(el("player_close_button").exists, "长按不应直接起播")
        detailItem.tap()
        require("detail_play_button", "「查看影片详情」应进入详情页")
        requireText("沙丘2")
        el("detail_back_button").tap()

        // 再次长按 → 继续播放 → 打开播放器。
        require("continue_card_demo-dune2").press(forDuration: 0.9)
        tapButton(labelled: "继续播放")
        require("player_close_button", timeout: 12, "菜单里的「继续播放」应打开播放器")
        closePlayer()

        // 单击直接续播。
        require("continue_card_demo-severance").tap()
        require("player_close_button", timeout: 12, "点击续播卡应直接打开播放器")
        closePlayer()
        require("home_refresh_button")
    }

    // MARK: 分类页

    func testShelfPageSearchFiltersGrid() throws {
        launch(route: "push:shelf.movie")
        require("library_sort_button")
        XCTAssertEqual(elements(withIdentifierPrefix: "media_card_grid_").count, 3)

        type("奥本", into: "library_search_field")
        requireGone("media_card_grid_demo-dune2")
        require("media_card_grid_demo-opp")
        XCTAssertEqual(elements(withIdentifierPrefix: "media_card_grid_").count, 1)
        requireText("共 1 部")

        type("zzzz", into: "library_search_field", clear: true)
        requireGone("media_card_grid_demo-opp")
        XCTAssertEqual(elements(withIdentifierPrefix: "media_card_grid_").count, 0)
        shot("ios_dark_shelf_search_empty")

        type("", into: "library_search_field", clear: true)
        require("media_card_grid_demo-dune2")
        XCTAssertEqual(elements(withIdentifierPrefix: "media_card_grid_").count, 3)

        // 从搜索结果进详情再返回，仍在分类页。
        el("media_card_grid_demo-dune2").tap()
        require("detail_play_button")
        el("detail_back_button").tap()
        require("library_sort_button")
    }

    func testShelfPageSortMenuChangesOrder() throws {
        launch(route: "push:shelf.movie")
        let sort = require("library_sort_button")
        XCTAssertEqual(sort.label, "排序方式：标题 A-Z")
        let byTitle = identifiersInReadingOrder(prefix: "media_card_grid_")
        XCTAssertEqual(byTitle.count, 3)

        func choose(_ option: String) {
            el("library_sort_button").tap()
            let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", option)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "排序菜单应有「\(option)」")
            item.tap()
            waitUntil("排序按钮应显示「\(option)」") { self.el("library_sort_button").label == "排序方式：\(option)" }
        }

        choose("年份")
        let byYear = identifiersInReadingOrder(prefix: "media_card_grid_")
        XCTAssertEqual(
            byYear,
            ["media_card_grid_demo-dune2", "media_card_grid_demo-opp", "media_card_grid_demo-dirty"],
            "按年份应为 2024 → 2023 → 2014"
        )

        choose("评分")
        let byRating = identifiersInReadingOrder(prefix: "media_card_grid_")
        XCTAssertEqual(
            byRating,
            ["media_card_grid_demo-dirty", "media_card_grid_demo-opp", "media_card_grid_demo-dune2"],
            "按评分应为 9.0 → 8.8 → 8.6"
        )
        XCTAssertNotEqual(byYear, byRating)

        choose("标题 A-Z")
        XCTAssertEqual(identifiersInReadingOrder(prefix: "media_card_grid_"), byTitle)

        // 菜单可取消，取消后排序不变。
        el("library_sort_button").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "最近添加")).firstMatch.waitForExistence(timeout: 5))
        dismissSortMenu()
        waitUntil("取消后排序不变") { self.el("library_sort_button").label == "排序方式：标题 A-Z" }
    }

    func testEmptyShelfShowsGuideAndAddSource() throws {
        launch(route: "push:shelf.variety")
        requireText("综艺")
        requireText("添加来源并扫描后，内容将自动出现")
        tapButton(labelled: "添加来源")
        require("sources_add_button", "空态「添加来源」应跳到资源页")
    }

    // MARK: 收藏页 / 最近播放页

    func testFavoritesPageListsAndOpensDetail() throws {
        launch(route: "tab:me,,push:favorites")
        requireText("我的收藏")
        requireText("共 3 部")
        XCTAssertEqual(
            Set(elements(withIdentifierPrefix: "media_card_favgrid_").map(\.identifier)),
            ["media_card_favgrid_demo-dune2", "media_card_favgrid_demo-opp", "media_card_favgrid_demo-severance"]
        )
        el("media_card_favgrid_demo-severance").tap()
        require("detail_play_button")
        require("season_tab_1")
        el("detail_back_button").tap()
        requireText("我的收藏")
    }

    func testRecentPageResumeAndDetailButtons() throws {
        launch(route: "push:recent")
        requireText("最近播放")
        requireText("共 2 部")
        XCTAssertEqual(require("media_card_recent_demo-dune2").label, "沙丘2，已播放 39:00 / 2:46:00")

        // 「查看详情」进详情页。
        tap("recent_detail_demo-dune2")
        require("detail_play_button")
        requireText("上次播放到 39:00 / 2:46:00")
        el("detail_back_button").tap()
        require("media_card_recent_demo-dune2")

        // 点卡片直接续播。
        el("media_card_recent_demo-severance").tap()
        require("player_close_button", timeout: 12)
        closePlayer()
        require("media_card_recent_demo-severance")
    }

    // MARK: 辅助

    /// 刷新结束后的 Snackbar：「已刷新…」或「刷新完成：…」，不能是「刷新失败」。
    private func requireRefreshToast(file: StaticString = #filePath, line: UInt = #line) {
        let toast = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@", "已刷新", "刷新完成", "刷新失败")
        ).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 15), "刷新后应弹出结果提示", file: file, line: line)
        XCTAssertFalse(toast.label.hasPrefix("刷新失败"), "刷新不应失败：\(toast.label)", file: file, line: line)
    }

    private func fieldPlaceholder(_ identifier: String) -> String {
        el(identifier).placeholderValue ?? ""
    }

    private func dismissSortMenu() {
        let cancel = button(labelled: "取消")
        if cancel.exists, cancel.isHittable {
            cancel.tap()
        } else {
            // iOS 26 的操作菜单没有显式取消键时，点菜单外部关闭。
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        }
    }

    /// 演示库条目的路径是假的：播放器会落到错误态，这里只负责把它关掉。
    func closePlayer() {
        let errorBack = el("player_error_back_button")
        if errorBack.waitForExistence(timeout: 12) {
            errorBack.tap()
        } else {
            el("player_close_button").tap()
        }
        requireGone("player_close_button", timeout: 10)
    }
}

#endif
