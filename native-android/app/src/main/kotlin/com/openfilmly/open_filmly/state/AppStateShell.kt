package com.openfilmly.open_filmly.state

import android.os.Bundle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab

/** 外接键盘 / 菜单快捷指令（对应 Flutter `AppShell` 的 Shortcuts → Actions 表）。 */
sealed interface ShellCommand {
    /** ⌘/Ctrl+F：全局搜索浮层。 */
    data object OpenSearch : ShellCommand

    /** ⌘/Ctrl+K：命令面板。 */
    data object ToggleCommandPalette : ShellCommand

    /** ⌘/Ctrl+,：设置。 */
    data object OpenSettings : ShellCommand

    /** ⌘/Ctrl+1…4：`context.go(...)`。 */
    data class Navigate(val item: ShellRootItem) : ShellCommand

    /** Alt+←：`if (context.canPop()) context.pop()`。 */
    data object Back : ShellCommand
}

/** 最近一次导航动作的类型，壳层据此选择转场。 */
enum class ShellNavAction { NONE, PUSH, POP, REPLACE }

/**
 * 壳层导航与全局浮层状态（对应 Flutter `lib/features/shell/app_shell.dart` + `lib/core/router/app_router.dart`，
 * 语义与 Swift `AppState+Shell.swift` 一致）。
 *
 * 所有字段都是 Compose 快照状态：在 Composable 里直接读取即可触发重组。只能在主线程修改。
 * 页面代码请通过 `AppState` 上的同名委托方法调用（`shellPush` / `shellGo` / `shellGoBack` …）。
 */
class ShellController internal constructor(
    private val isProUnlocked: () -> Boolean
) {
    // ── 手机 4 Tab 布局：每个 Tab 一条返回栈 ──
    var selectedDockTab by mutableStateOf(FilmlyDockTab.HOME)
        private set
    var homeNavPath by mutableStateOf<List<AppDestination>>(emptyList())
        private set
    var sourcesNavPath by mutableStateOf<List<AppDestination>>(emptyList())
        private set
    var searchNavPath by mutableStateOf<List<AppDestination>>(emptyList())
        private set
    var meNavPath by mutableStateOf<List<AppDestination>>(emptyList())
        private set

    // ── 宽屏侧边栏布局：一个根页面 + 一条返回栈 ──
    /** 当前是否为侧边栏布局（最短边 ≥ 600 且宽 ≥ 840）。由壳层在布局变化时通过 [applySidebarLayout] 维护。 */
    var usesSidebarLayout by mutableStateOf(false)
        private set
    var sidebarRoot by mutableStateOf<ShellRootItem>(ShellRootItem.Home)
        private set
    var sidebarNavPath by mutableStateOf<List<AppDestination>>(emptyList())
        private set

    /** 最近一次导航动作（供转场选择方向）。 */
    var lastNavAction by mutableStateOf(ShellNavAction.NONE)
        private set

    // ── Filmly Agent 入口 ──
    /** Agent 页的初始提示词 / 斜杠指令（对应 Flutter `/agent?prompt=`），由 Agent 页读取后置 null。 */
    var pendingAgentPrompt by mutableStateOf<String?>(null)

    /** 每次带 prompt 打开 Agent 时自增，让已显示的 Agent 页重新读取 [pendingAgentPrompt]。 */
    var agentEpoch by mutableIntStateOf(0)
        private set

    // ── 全局浮层 ──
    var showGlobalSearch by mutableStateOf(false)
    var showCommandPalette by mutableStateOf(false)
    var showAiProPaywall by mutableStateOf(false)
        private set
    private var pendingProAction: (() -> Unit)? = null

    /** 当前 Snackbar 文案；null 表示不显示。 */
    var toastMessage by mutableStateOf<String?>(null)
        private set

    /** Snackbar 序号：同一文案重复出现时也能重新计时。 */
    var toastSerial by mutableIntStateOf(0)
        private set

    /** 「正在打开…」播放启动加载层的嵌套计数。 */
    var playerLaunchDepth by mutableIntStateOf(0)
        private set

    /** 启动自动扫描只跑一次。 */
    internal var startupScanStarted = false

    /** 调试启动参数 `debug_theme` 指定的主题（仅 debug 构建会写入，不落库）。 */
    var debugThemeOverride by mutableStateOf<String?>(null)
        internal set

    /** 本次启动是否带调试直达路由（带则不触发启动扫描）。 */
    internal var launchedWithDebugRoute = false

    /** 待执行的调试直达路由（见 `AppStateDebugRoutes.kt`）。 */
    internal var pendingDebugRoutes: List<String> = emptyList()

    /** 每收到一批新的调试路由自增，壳层据此重新执行。 */
    var debugRouteEpoch by mutableIntStateOf(0)
        internal set

    // MARK: - 位置

    /** 手机布局下当前 Tab 的返回栈。 */
    val mobilePath: List<AppDestination>
        get() = pathOf(selectedDockTab)

    fun pathOf(tab: FilmlyDockTab): List<AppDestination> = when (tab) {
        FilmlyDockTab.HOME -> homeNavPath
        FilmlyDockTab.SOURCES -> sourcesNavPath
        FilmlyDockTab.SEARCH -> searchNavPath
        FilmlyDockTab.ME -> meNavPath
    }

    private fun setPath(tab: FilmlyDockTab, path: List<AppDestination>) {
        when (tab) {
            FilmlyDockTab.HOME -> homeNavPath = path
            FilmlyDockTab.SOURCES -> sourcesNavPath = path
            FilmlyDockTab.SEARCH -> searchNavPath = path
            FilmlyDockTab.ME -> meNavPath = path
        }
    }

    /** 当前布局下生效的返回栈。 */
    val currentPath: List<AppDestination>
        get() = if (usesSidebarLayout) sidebarNavPath else mobilePath

    /** 当前布局下的根页面。 */
    val currentRoot: ShellRootItem
        get() = if (usesSidebarLayout) sidebarRoot else rootItemOf(selectedDockTab)

    /** 内容区顶部页面。 */
    val location: ShellLocation
        get() = currentPath.lastOrNull()?.let { ShellLocation.Destination(it) }
            ?: ShellLocation.Root(currentRoot)

    /** 是否存在可返回的上一页（等价 `context.canPop()`）。 */
    val canPop: Boolean
        get() = currentPath.isNotEmpty()

    /** 手机布局下是否位于 4 个一级 Tab 的根页面（只有这时显示坞站）。 */
    val isOnRootTabPage: Boolean
        get() = !usesSidebarLayout && mobilePath.isEmpty()

    /**
     * 系统返回键是否由壳层消费：有上一页时出栈；位于非首页的根页面时回到首页（`context.go('/')`）；
     * 已在首页根页面时交还系统（退到桌面）。
     */
    val handlesSystemBack: Boolean
        get() = canPop || currentRoot != ShellRootItem.Home

    /** 等价 Flutter `_mobileTabIndex`：当前位置在手机底栏上归属哪个 Tab。 */
    val mobileTabForLocation: FilmlyDockTab
        get() = if (usesSidebarLayout) mobileTabIndex(location.route) else selectedDockTab

    // MARK: - 布局切换

    /**
     * 壳层在布局跨越 840 断点（折叠屏展开 / 平板分屏 / 旋转）时调用：
     * 在“侧边栏模型”与“4 Tab 模型”之间迁移导航状态，归属规则对应 Flutter `_mobileTabIndex`。
     */
    fun applySidebarLayout(value: Boolean) {
        if (usesSidebarLayout == value) return
        lastNavAction = ShellNavAction.NONE
        if (value) {
            // 4 Tab → 侧边栏
            sidebarRoot = rootItemOf(selectedDockTab)
            sidebarNavPath = mobilePath
            homeNavPath = emptyList()
            sourcesNavPath = emptyList()
            searchNavPath = emptyList()
            meNavPath = emptyList()
            usesSidebarLayout = true
        } else {
            // 侧边栏 → 4 Tab
            val stack = sidebarNavPath
            val root = sidebarRoot
            homeNavPath = emptyList()
            sourcesNavPath = emptyList()
            searchNavPath = emptyList()
            meNavPath = emptyList()
            sidebarNavPath = emptyList()
            when (root) {
                ShellRootItem.Home -> {
                    selectedDockTab = FilmlyDockTab.HOME
                    homeNavPath = stack
                }
                ShellRootItem.Sources -> {
                    selectedDockTab = FilmlyDockTab.SOURCES
                    sourcesNavPath = stack
                }
                ShellRootItem.Search -> {
                    selectedDockTab = FilmlyDockTab.SEARCH
                    searchNavPath = stack
                }
                ShellRootItem.Me -> {
                    selectedDockTab = FilmlyDockTab.ME
                    meNavPath = stack
                }
                ShellRootItem.Recent -> {
                    selectedDockTab = FilmlyDockTab.HOME
                    homeNavPath = listOf(AppDestination.RecentPlayed) + stack
                }
                is ShellRootItem.Shelf -> {
                    val entry = AppDestination.ShelfGrid(root.shelf)
                    if (root.shelf == LibraryShelf.MOVIE || root.shelf == LibraryShelf.TV) {
                        selectedDockTab = FilmlyDockTab.HOME
                        homeNavPath = listOf(entry) + stack
                    } else {
                        selectedDockTab = FilmlyDockTab.ME
                        meNavPath = listOf(entry) + stack
                    }
                }
                ShellRootItem.Favorites -> {
                    selectedDockTab = FilmlyDockTab.ME
                    meNavPath = listOf(AppDestination.Favorites) + stack
                }
                ShellRootItem.Settings -> {
                    selectedDockTab = FilmlyDockTab.ME
                    meNavPath = listOf(AppDestination.Config) + stack
                }
                ShellRootItem.AiSettings -> {
                    selectedDockTab = FilmlyDockTab.ME
                    meNavPath = listOf(AppDestination.Config, AppDestination.AiSettings()) + stack
                }
                ShellRootItem.Agent -> {
                    selectedDockTab = FilmlyDockTab.ME
                    meNavPath = listOf(AppDestination.AgentWorkbench) + stack
                }
            }
            sidebarRoot = ShellRootItem.Home
            usesSidebarLayout = false
        }
    }

    // MARK: - go / push / back

    /**
     * 等价 Flutter `context.go(...)`：清空内容栈并切换根页面。
     * 侧边栏布局下切换根页面；手机布局下 Home/Sources/Search/Me 切换 Tab，其余目标在当前 Tab 压栈。
     */
    fun go(item: ShellRootItem) {
        if (usesSidebarLayout) {
            if (sidebarRoot == item && sidebarNavPath.isEmpty()) return
            lastNavAction = ShellNavAction.REPLACE
            sidebarNavPath = emptyList()
            sidebarRoot = item
            return
        }
        when (item) {
            ShellRootItem.Home -> selectDockTab(FilmlyDockTab.HOME)
            ShellRootItem.Sources -> selectDockTab(FilmlyDockTab.SOURCES)
            ShellRootItem.Search -> selectDockTab(FilmlyDockTab.SEARCH)
            ShellRootItem.Me -> selectDockTab(FilmlyDockTab.ME)
            ShellRootItem.Recent -> push(AppDestination.RecentPlayed)
            is ShellRootItem.Shelf -> push(AppDestination.ShelfGrid(item.shelf))
            ShellRootItem.Favorites -> push(AppDestination.Favorites)
            ShellRootItem.Settings -> push(AppDestination.Config)
            ShellRootItem.AiSettings -> push(AppDestination.AiSettings())
            ShellRootItem.Agent -> push(AppDestination.AgentWorkbench)
        }
    }

    /** 切换手机一级 Tab（等价 `context.go('/' | '/sources' | '/search' | '/me')`）：清空目标 Tab 的栈并换根。 */
    fun selectDockTab(tab: FilmlyDockTab) {
        if (usesSidebarLayout) {
            go(rootItemOf(tab))
            return
        }
        if (selectedDockTab == tab && pathOf(tab).isEmpty()) return
        lastNavAction = ShellNavAction.REPLACE
        // 离开的 Tab 不保留压栈页面：Flutter 的 `go` 会整体替换页面栈。
        setPath(selectedDockTab, emptyList())
        setPath(tab, emptyList())
        selectedDockTab = tab
    }

    /** 等价 Flutter `context.push(...)`：在当前内容栈上压入页面。 */
    fun push(destination: AppDestination) {
        if (usesSidebarLayout) {
            if (sidebarNavPath.lastOrNull() == destination) return
            // 根页面已是同一目标时不重复压栈（例如已在「设置」根页再次 push 设置）。
            if (sidebarNavPath.isEmpty() && ShellRootItem.forDestination(destination) == sidebarRoot) return
            lastNavAction = ShellNavAction.PUSH
            sidebarNavPath = sidebarNavPath + destination
        } else {
            if (mobilePath.lastOrNull() == destination) return
            lastNavAction = ShellNavAction.PUSH
            setPath(selectedDockTab, mobilePath + destination)
        }
    }

    /** 等价 Flutter `context.canPop() ? context.pop() : context.go('/')`。 */
    fun goBack() {
        if (usesSidebarLayout) {
            if (sidebarNavPath.isEmpty()) {
                go(ShellRootItem.Home)
            } else {
                lastNavAction = ShellNavAction.POP
                sidebarNavPath = sidebarNavPath.dropLast(1)
            }
        } else if (mobilePath.isEmpty()) {
            selectDockTab(FilmlyDockTab.HOME)
        } else {
            lastNavAction = ShellNavAction.POP
            setPath(selectedDockTab, mobilePath.dropLast(1))
        }
    }

    /** 仅当存在上一页时返回（Alt+← 快捷键，等价 `if (context.canPop()) context.pop()`）。 */
    fun popIfPossible() {
        if (canPop) goBack()
    }

    /** 把当前栈顶替换为 [destination]（等价 `context.pushReplacement`）。 */
    fun replaceTop(destination: AppDestination) {
        val path = currentPath
        if (path.isEmpty()) {
            push(destination)
            return
        }
        lastNavAction = ShellNavAction.REPLACE
        val next = path.dropLast(1) + destination
        if (usesSidebarLayout) sidebarNavPath = next else setPath(selectedDockTab, next)
    }

    // MARK: - Filmly Agent 入口

    private fun stageAgentPrompt(prompt: String?) {
        val trimmed = prompt?.trim().orEmpty()
        if (trimmed.isEmpty()) return
        pendingAgentPrompt = trimmed
        agentEpoch += 1
    }

    /**
     * 等价 Flutter `context.push(agentLocation(prompt: ...))`：打开 Filmly Agent，可附带初始提示词或斜杠指令。
     * 路由守卫（未解锁时显示整页买断门控）由壳层在目标页外包裹。
     */
    fun openAgent(prompt: String? = null) {
        stageAgentPrompt(prompt)
        val loc = location
        if (loc == ShellLocation.Root(ShellRootItem.Agent) ||
            loc == ShellLocation.Destination(AppDestination.AgentWorkbench)
        ) {
            return
        }
        push(AppDestination.AgentWorkbench)
    }

    /** 等价 Flutter `/ask?q=...` → `/agent?prompt=/find ...` 重定向。 */
    fun openAskFilmly(query: String? = null) {
        val trimmed = query?.trim().orEmpty()
        openAgent(if (trimmed.isEmpty()) "/find" else "/find $trimmed")
    }

    // MARK: - AI Pro 付费墙（等价 `AiProPaywallSheet.show(context)`）

    /** 弹出 AI Pro 付费墙；[onUnlocked] 在弹层关闭且权益已解锁时执行。 */
    fun presentAiProPaywall(onUnlocked: (() -> Unit)? = null) {
        pendingProAction = onUnlocked
        showAiProPaywall = true
    }

    /** 已解锁则立即执行 [action]；否则先弹付费墙，用户买断或恢复成功后再执行。 */
    fun requireAiPro(action: () -> Unit) {
        if (isProUnlocked()) action() else presentAiProPaywall(action)
    }

    /** 关闭付费墙弹层；若此时权益已解锁则继续执行挂起的动作。由付费墙宿主调用。 */
    fun dismissAiProPaywall() {
        val action = pendingProAction
        pendingProAction = null
        showAiProPaywall = false
        if (isProUnlocked()) action?.invoke()
    }

    // MARK: - 全局浮层

    /** ⌘F / 侧边栏搜索占位框 / 首页搜索入口：弹出全局搜索浮层。 */
    fun presentGlobalSearch() {
        showCommandPalette = false
        showGlobalSearch = true
    }

    /** ⌘K：弹出（或收起）命令面板。 */
    fun toggleCommandPalette() {
        showGlobalSearch = false
        showCommandPalette = !showCommandPalette
    }

    /** 显示一条 Snackbar（4 秒后自动消失）。 */
    fun showToast(message: String) {
        val text = message.trim()
        if (text.isEmpty()) return
        toastMessage = text
        toastSerial += 1
    }

    fun dismissToast() {
        toastMessage = null
    }

    /**
     * 在轻量「正在打开…」加载层下执行 [action]（通常是解析播放源 + 打开播放器），
     * 让播放器出现前的空档不至于毫无反馈。对应 Flutter `withPlayerLaunchLoading`。
     */
    suspend fun <T> withPlayerLaunchLoading(action: suspend () -> T): T {
        playerLaunchDepth += 1
        try {
            return action()
        } finally {
            playerLaunchDepth = (playerLaunchDepth - 1).coerceAtLeast(0)
        }
    }

    /** 执行键盘快捷指令。 */
    fun perform(command: ShellCommand) {
        when (command) {
            ShellCommand.OpenSearch -> presentGlobalSearch()
            ShellCommand.ToggleCommandPalette -> toggleCommandPalette()
            ShellCommand.OpenSettings -> go(ShellRootItem.Settings)
            is ShellCommand.Navigate -> go(command.item)
            ShellCommand.Back -> popIfPossible()
        }
    }

    // MARK: - 进程重建后的状态保存 / 恢复

    fun saveState(): Bundle = Bundle().apply {
        putString(KEY_TAB, selectedDockTab.id)
        putStringArrayList(KEY_HOME, routes(homeNavPath))
        putStringArrayList(KEY_SOURCES, routes(sourcesNavPath))
        putStringArrayList(KEY_SEARCH, routes(searchNavPath))
        putStringArrayList(KEY_ME, routes(meNavPath))
        putBoolean(KEY_SIDEBAR, usesSidebarLayout)
        putString(KEY_SIDEBAR_ROOT, sidebarRoot.route)
        putStringArrayList(KEY_SIDEBAR_PATH, routes(sidebarNavPath))
    }

    fun restoreState(bundle: Bundle?) {
        bundle ?: return
        lastNavAction = ShellNavAction.NONE
        selectedDockTab = FilmlyDockTab.entries.firstOrNull { it.id == bundle.getString(KEY_TAB) }
            ?: FilmlyDockTab.HOME
        homeNavPath = destinations(bundle.getStringArrayList(KEY_HOME))
        sourcesNavPath = destinations(bundle.getStringArrayList(KEY_SOURCES))
        searchNavPath = destinations(bundle.getStringArrayList(KEY_SEARCH))
        meNavPath = destinations(bundle.getStringArrayList(KEY_ME))
        usesSidebarLayout = bundle.getBoolean(KEY_SIDEBAR, false)
        sidebarRoot = bundle.getString(KEY_SIDEBAR_ROOT)?.let { ShellRootItem.fromRoute(it) }
            ?: ShellRootItem.Home
        sidebarNavPath = destinations(bundle.getStringArrayList(KEY_SIDEBAR_PATH))
    }

    companion object {
        private const val KEY_TAB = "shell.tab"
        private const val KEY_HOME = "shell.path.home"
        private const val KEY_SOURCES = "shell.path.sources"
        private const val KEY_SEARCH = "shell.path.search"
        private const val KEY_ME = "shell.path.me"
        private const val KEY_SIDEBAR = "shell.sidebar"
        private const val KEY_SIDEBAR_ROOT = "shell.sidebar.root"
        private const val KEY_SIDEBAR_PATH = "shell.sidebar.path"

        private fun routes(path: List<AppDestination>): ArrayList<String> =
            ArrayList(path.map { it.route })

        private fun destinations(routes: List<String>?): List<AppDestination> =
            routes.orEmpty().mapNotNull { AppDestination.fromRoute(it) }

        fun rootItemOf(tab: FilmlyDockTab): ShellRootItem = when (tab) {
            FilmlyDockTab.HOME -> ShellRootItem.Home
            FilmlyDockTab.SOURCES -> ShellRootItem.Sources
            FilmlyDockTab.SEARCH -> ShellRootItem.Search
            FilmlyDockTab.ME -> ShellRootItem.Me
        }

        /** Flutter `_mobileTabIndex`：按路由地址判断手机底栏归属。 */
        fun mobileTabIndex(location: String): FilmlyDockTab {
            val path = location.substringBefore('?')
            if (path.startsWith("/sources") || path.startsWith("/smb") ||
                path.startsWith("/webdav") || path.startsWith("/openlist") || path.startsWith("/emby")
            ) {
                return FilmlyDockTab.SOURCES
            }
            if (path.startsWith("/search") || path.startsWith("/ask")) return FilmlyDockTab.SEARCH
            if (path == "/me" || path.startsWith("/me/") || path.startsWith("/config") ||
                path.startsWith("/memory") || path.startsWith("/intelligence") ||
                path.startsWith("/agent") || path.startsWith("/favorites") ||
                path.startsWith("/anime") || path.startsWith("/variety") ||
                path.startsWith("/concert") || path.startsWith("/documentary") ||
                path.startsWith("/other")
            ) {
                return FilmlyDockTab.ME
            }
            // 首页、最近观看、电影、电视剧、作品详情 → 媒体库
            return FilmlyDockTab.HOME
        }
    }
}
