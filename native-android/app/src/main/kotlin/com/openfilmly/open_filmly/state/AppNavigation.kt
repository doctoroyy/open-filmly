package com.openfilmly.open_filmly.state

import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.ResourceSourceType
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * 可压栈的二级页面（等价 Flutter `context.push(...)` 的目标，对应 `lib/core/router/app_router.dart` 的各条 GoRoute）。
 *
 * 与 Swift `AppDestination` 同名同语义；[route] 是与 Flutter 路由地址一致的字符串形式，
 * 用于进程重建后的状态恢复与 `_mobileTabIndex` 归属判断。
 */
sealed interface AppDestination {
    /** Flutter `/media?id=`。 */
    data class MediaDetail(val id: String) : AppDestination

    /** Flutter `/agent`（带 AI Pro 路由守卫）。 */
    data object AgentWorkbench : AppDestination

    /** Flutter `/config`。 */
    data object Config : AppDestination

    /** Flutter `/config/ai?provider=`。 */
    data class AiSettings(val initialProviderId: String? = null) : AppDestination

    /** Flutter `/favorites`。 */
    data object Favorites : AppDestination

    /** Flutter `/recent`。 */
    data object RecentPlayed : AppDestination

    /** Flutter `/movies` `/tv` `/anime` `/variety` `/concert` `/documentary` `/other`。 */
    data class ShelfGrid(val shelf: LibraryShelf) : AppDestination

    /** Flutter `/smb?sourceId=`。 */
    data class SmbBrowser(val sourceId: String? = null) : AppDestination

    /** Flutter `/webdav?sourceId=`。 */
    data class WebDavBrowser(val sourceId: String? = null) : AppDestination

    /** OpenList 目录浏览与导入（`/openlist?sourceId=`）。 */
    data class OpenListBrowser(val sourceId: String? = null) : AppDestination

    /** Flutter `/emby?sourceId=`。 */
    data class EmbyBrowser(val sourceId: String? = null) : AppDestination

    /** Flutter `/sources/local`。 */
    data object LocalFolders : AppDestination

    /** Flutter `/sources/add`。 */
    data object AddResourceSource : AppDestination

    /** Flutter `/sources/edit?type=&sourceId=`。 */
    data class EditResourceSource(
        val type: ResourceSourceType,
        val sourceId: String? = null
    ) : AppDestination

    /** 与 Flutter 路由一致的地址字符串。 */
    val route: String
        get() = when (this) {
            is MediaDetail -> "/media?id=${encodeQueryComponent(id)}"
            AgentWorkbench -> "/agent"
            Config -> "/config"
            is AiSettings ->
                if (initialProviderId.isNullOrEmpty()) "/config/ai"
                else "/config/ai?provider=${encodeQueryComponent(initialProviderId)}"
            Favorites -> "/favorites"
            RecentPlayed -> "/recent"
            is ShelfGrid -> shelfPath(shelf)
            is SmbBrowser -> "/smb" + sourceQuery(sourceId)
            is WebDavBrowser -> "/webdav" + sourceQuery(sourceId)
            is OpenListBrowser -> "/openlist" + sourceQuery(sourceId)
            is EmbyBrowser -> "/emby" + sourceQuery(sourceId)
            LocalFolders -> "/sources/local"
            AddResourceSource -> "/sources/add"
            is EditResourceSource ->
                "/sources/edit?type=${type.rawValue}" +
                    (if (sourceId.isNullOrEmpty()) "" else "&sourceId=${encodeQueryComponent(sourceId)}")
        }

    companion object {
        fun shelfPath(shelf: LibraryShelf): String = when (shelf) {
            LibraryShelf.MOVIE -> "/movies"
            LibraryShelf.TV -> "/tv"
            LibraryShelf.ANIME -> "/anime"
            LibraryShelf.VARIETY -> "/variety"
            LibraryShelf.CONCERT -> "/concert"
            LibraryShelf.DOCUMENTARY -> "/documentary"
            LibraryShelf.OTHER -> "/other"
        }

        private fun sourceQuery(sourceId: String?): String =
            if (sourceId.isNullOrEmpty()) "" else "?sourceId=${encodeQueryComponent(sourceId)}"

        private fun shelfForPath(path: String): LibraryShelf? =
            LibraryShelf.entries.firstOrNull { shelfPath(it) == path }

        /** 解析 [route] 生成的地址；无法识别时返回 null。 */
        fun fromRoute(route: String): AppDestination? {
            val path = route.substringBefore('?')
            val params = parseQuery(route.substringAfter('?', ""))
            return when (path) {
                "/media" -> params["id"]?.let { MediaDetail(it) }
                "/agent" -> AgentWorkbench
                "/config" -> Config
                "/config/ai" -> AiSettings(params["provider"])
                "/favorites" -> Favorites
                "/recent" -> RecentPlayed
                "/smb" -> SmbBrowser(params["sourceId"])
                "/webdav" -> WebDavBrowser(params["sourceId"])
                "/openlist" -> OpenListBrowser(params["sourceId"])
                "/emby" -> EmbyBrowser(params["sourceId"])
                "/sources/local" -> LocalFolders
                "/sources/add" -> AddResourceSource
                "/sources/edit" -> EditResourceSource(
                    type = ResourceSourceType.fromRaw(params["type"]),
                    sourceId = params["sourceId"]
                )
                else -> shelfForPath(path)?.let { ShelfGrid(it) }
            }
        }

        /** 等价 Dart `Uri.encodeQueryComponent`（媒体 id 是原始文件路径 / URI，含斜杠、空格、中文）。 */
        internal fun encodeQueryComponent(value: String): String =
            URLEncoder.encode(value, "UTF-8")

        private fun decodeQueryComponent(value: String): String =
            runCatching { URLDecoder.decode(value, "UTF-8") }.getOrDefault(value)

        private fun parseQuery(query: String): Map<String, String> {
            if (query.isEmpty()) return emptyMap()
            return query.split('&').mapNotNull { pair ->
                val idx = pair.indexOf('=')
                if (idx <= 0) null else pair.substring(0, idx) to decodeQueryComponent(pair.substring(idx + 1))
            }.toMap()
        }
    }
}

/**
 * 可作为内容区“根页面”的目标（等价 Flutter `context.go(...)` 的目标；Swift 侧名为 `MacSidebarItem`）。
 *
 * 宽屏侧边栏布局下它就是内容区的根；手机 4 Tab 布局下 [Home]/[Sources]/[Search]/[Me] 切换 Tab，
 * 其余目标映射为在当前 Tab 压栈（见 `AppState.shellGo`）。
 */
sealed interface ShellRootItem {
    data object Home : ShellRootItem
    data object Sources : ShellRootItem
    data object Search : ShellRootItem
    data object Me : ShellRootItem
    data object Recent : ShellRootItem
    data class Shelf(val shelf: LibraryShelf) : ShellRootItem
    data object Favorites : ShellRootItem
    data object Settings : ShellRootItem
    data object AiSettings : ShellRootItem
    data object Agent : ShellRootItem

    val route: String
        get() = when (this) {
            Home -> "/"
            Sources -> "/sources"
            Search -> "/search"
            Me -> "/me"
            Recent -> "/recent"
            is Shelf -> AppDestination.shelfPath(shelf)
            Favorites -> "/favorites"
            Settings -> "/config"
            AiSettings -> "/config/ai"
            Agent -> "/agent"
        }

    companion object {
        fun fromRoute(route: String): ShellRootItem? = when (route) {
            "/" -> Home
            "/sources" -> Sources
            "/search" -> Search
            "/me" -> Me
            "/recent" -> Recent
            "/favorites" -> Favorites
            "/config" -> Settings
            "/config/ai" -> AiSettings
            "/agent" -> Agent
            else -> LibraryShelf.entries
                .firstOrNull { AppDestination.shelfPath(it) == route }
                ?.let { Shelf(it) }
        }

        /** 侧边栏根页面与压栈目标的等价关系（同一页面的两种呈现方式）。 */
        fun forDestination(destination: AppDestination): ShellRootItem? = when (destination) {
            AppDestination.AgentWorkbench -> Agent
            AppDestination.Config -> Settings
            is AppDestination.AiSettings -> AiSettings
            AppDestination.Favorites -> Favorites
            AppDestination.RecentPlayed -> Recent
            is AppDestination.ShelfGrid -> Shelf(destination.shelf)
            else -> null
        }
    }
}

/** 内容区当前所在的“位置”，等价 Flutter `GoRouterState.of(context).uri.path`。 */
sealed interface ShellLocation {
    data class Root(val item: ShellRootItem) : ShellLocation
    data class Destination(val destination: AppDestination) : ShellLocation

    val route: String
        get() = when (this) {
            is Root -> item.route
            is Destination -> destination.route
        }
}
