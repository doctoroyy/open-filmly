package com.openfilmly.open_filmly.state

import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first

// 调试用启动直达路由（仅 debug 构建由 MainActivity 写入；用于截图对照验收，不影响正式行为）。
//
// 用法：adb shell am start -n com.openfilmly.open_filmly/.MainActivity \
//          --es debug_route '<spec>[,,<spec>…]' [--es debug_theme light|dark]
//   tab:home|sources|search|me        切到一级 Tab
//   item:home|recent|favorites|sources|search|me|settings|aiSettings|agent|shelf.<movie|tv|…>   等价 `context.go(...)`
//   push:config|aiSettings|paywall|agent|favorites|recent|localFolders|addSource|shelf.<x>      压入二级页
//   media:<mediaId>                   打开作品详情
//   mediatitle:<标题子串>              按标题打开作品详情（媒体 id 是原始路径，命令行里不方便传时用）
//   play:<mediaId>[@@<毫秒>]          直接起播（可指定起播位置）
//   playtitle:<标题子串>[@@<毫秒>]     按标题起播
//   search:x / palette:x              弹出全局搜索浮层 / 命令面板
//   toast:<文案>                      显示一条 Snackbar
// 多个 spec 用 `,,` 连接按序执行。语法与 Swift `AppState+DebugRoutes.swift` 相同（多出的几项是 Android 侧的便利项）。

/** 记录调试启动参数（由 MainActivity 在 debug 构建下调用）。 */
fun AppState.setDebugLaunchArguments(route: String?, theme: String?) {
    val normalizedTheme = theme?.trim()?.lowercase()
    if (normalizedTheme == "light" || normalizedTheme == "dark") {
        shell.debugThemeOverride = normalizedTheme
        shell.launchedWithDebugRoute = true
    }
    val specs = route?.split(",,")?.map { it.trim() }?.filter { it.isNotEmpty() }.orEmpty()
    if (specs.isNotEmpty()) {
        shell.launchedWithDebugRoute = true
        shell.pendingDebugRoutes = shell.pendingDebugRoutes + specs
        shell.debugRouteEpoch += 1
    }
}

/** 按序执行待处理的调试路由（壳层在首帧后、以及收到新的调试 intent 时调用）。 */
suspend fun AppState.runDebugLaunchRoutesIfNeeded() {
    if (shell.pendingDebugRoutes.isEmpty()) return
    ui.first { it.isReady }
    while (shell.pendingDebugRoutes.isNotEmpty()) {
        val spec = shell.pendingDebugRoutes.first()
        shell.pendingDebugRoutes = shell.pendingDebugRoutes.drop(1)
        delay(450)
        applyDebugRoute(spec)
    }
}

private fun AppState.applyDebugRoute(spec: String) {
    val sep = spec.indexOf(':')
    if (sep <= 0) return
    val kind = spec.substring(0, sep)
    val value = spec.substring(sep + 1)
    when (kind) {
        "tab" -> FilmlyDockTab.entries.firstOrNull { it.id == value }?.let { shellSelectDockTab(it) }
        "item" -> debugRootItem(value)?.let { shellGo(it) }
        "push" ->
            if (value == "paywall") presentAiProPaywall()
            else debugDestination(value)?.let { shellPush(it) }
        "media" -> shellPush(AppDestination.MediaDetail(value))
        "mediatitle" -> debugMediaIdByTitle(value)?.let { shellPush(AppDestination.MediaDetail(it)) }
        "play" -> {
            val (id, offset) = debugSplitOffset(value)
            openPlayer(id, offsetMs = offset)
        }
        "playtitle" -> {
            val (title, offset) = debugSplitOffset(value)
            debugMediaIdByTitle(title)?.let { openPlayer(it, offsetMs = offset) }
        }
        "search" -> presentGlobalSearch()
        "palette" -> toggleCommandPalette()
        "toast" -> showToast(value)
    }
}

private fun debugSplitOffset(value: String): Pair<String, Long?> {
    val idx = value.lastIndexOf("@@")
    if (idx < 0) return value to null
    return value.substring(0, idx) to value.substring(idx + 2).toLongOrNull()
}

private fun AppState.debugMediaIdByTitle(title: String): String? {
    val all = ui.value.allMedia
    return (all.firstOrNull { it.title == title } ?: all.firstOrNull { it.title.contains(title, ignoreCase = true) })?.id
}

private fun debugShelf(value: String): LibraryShelf? {
    if (!value.startsWith("shelf.")) return null
    val raw = value.removePrefix("shelf.")
    return LibraryShelf.entries.firstOrNull { it.rawValue == raw }
}

private fun debugRootItem(value: String): ShellRootItem? {
    debugShelf(value)?.let { return ShellRootItem.Shelf(it) }
    return when (value) {
        "home" -> ShellRootItem.Home
        "recent" -> ShellRootItem.Recent
        "favorites" -> ShellRootItem.Favorites
        "sources" -> ShellRootItem.Sources
        "search" -> ShellRootItem.Search
        "me" -> ShellRootItem.Me
        "settings" -> ShellRootItem.Settings
        "aiSettings" -> ShellRootItem.AiSettings
        "agent" -> ShellRootItem.Agent
        else -> null
    }
}

private fun debugDestination(value: String): AppDestination? {
    debugShelf(value)?.let { return AppDestination.ShelfGrid(it) }
    return when (value) {
        "config" -> AppDestination.Config
        "aiSettings" -> AppDestination.AiSettings()
        "agent" -> AppDestination.AgentWorkbench
        "favorites" -> AppDestination.Favorites
        "recent" -> AppDestination.RecentPlayed
        "localFolders" -> AppDestination.LocalFolders
        "addSource" -> AppDestination.AddResourceSource
        else -> null
    }
}
