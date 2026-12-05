package com.openfilmly.open_filmly

import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.ShellController
import com.openfilmly.open_filmly.state.ShellLocation
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** 壳层导航栈的行为（对应 Flutter `context.go / push / pop` 与 `_mobileTabIndex`）。 */
class ShellNavigationUnitTest {

    private var unlocked = false
    private fun newShell() = ShellController(isProUnlocked = { unlocked })

    @Test
    fun `push and back keep one stack per tab and dock only shows on tab roots`() {
        val shell = newShell()
        assertTrue(shell.isOnRootTabPage)
        assertFalse(shell.handlesSystemBack)

        shell.push(AppDestination.ShelfGrid(LibraryShelf.MOVIE))
        shell.push(AppDestination.MediaDetail("/nas/电影/教父 3.mkv"))
        // 重复压入同一目标不叠栈。
        shell.push(AppDestination.MediaDetail("/nas/电影/教父 3.mkv"))
        assertEquals(2, shell.homeNavPath.size)
        assertFalse(shell.isOnRootTabPage)
        assertTrue(shell.canPop)

        shell.goBack()
        assertEquals(listOf(AppDestination.ShelfGrid(LibraryShelf.MOVIE)), shell.homeNavPath)
        shell.goBack()
        assertTrue(shell.isOnRootTabPage)
    }

    @Test
    fun `selecting a tab clears stacks and back on a non-home root returns home`() {
        val shell = newShell()
        shell.push(AppDestination.Config)
        shell.selectDockTab(FilmlyDockTab.SOURCES)
        assertEquals(FilmlyDockTab.SOURCES, shell.selectedDockTab)
        assertTrue(shell.homeNavPath.isEmpty())
        assertTrue(shell.handlesSystemBack)

        shell.push(AppDestination.SmbBrowser("nas"))
        shell.goBack()
        assertEquals(ShellLocation.Root(ShellRootItem.Sources), shell.location)

        // canPop ? pop : go('/')
        shell.goBack()
        assertEquals(FilmlyDockTab.HOME, shell.selectedDockTab)
        assertFalse(shell.handlesSystemBack)
    }

    @Test
    fun `go maps non-tab roots to pushes on phones and to roots on sidebar layout`() {
        val shell = newShell()
        shell.go(ShellRootItem.Settings)
        assertEquals(listOf<AppDestination>(AppDestination.Config), shell.homeNavPath)

        shell.applySidebarLayout(true)
        // 首页 Tab 的栈整体迁到侧边栏内容栈。
        assertEquals(ShellRootItem.Home, shell.sidebarRoot)
        assertEquals(listOf<AppDestination>(AppDestination.Config), shell.sidebarNavPath)

        shell.go(ShellRootItem.Shelf(LibraryShelf.ANIME))
        assertEquals(ShellRootItem.Shelf(LibraryShelf.ANIME), shell.sidebarRoot)
        assertTrue(shell.sidebarNavPath.isEmpty())
        // 根页面已是同一目标时不重复压栈。
        shell.push(AppDestination.ShelfGrid(LibraryShelf.ANIME))
        assertTrue(shell.sidebarNavPath.isEmpty())

        shell.push(AppDestination.MediaDetail("a"))
        shell.applySidebarLayout(false)
        // 动漫归「我的」Tab（Flutter `_mobileTabIndex`），根页面变成栈底的压栈页。
        assertEquals(FilmlyDockTab.ME, shell.selectedDockTab)
        assertEquals(
            listOf(AppDestination.ShelfGrid(LibraryShelf.ANIME), AppDestination.MediaDetail("a")),
            shell.meNavPath
        )
    }

    @Test
    fun `mobile tab ownership follows the flutter rule`() {
        assertEquals(FilmlyDockTab.HOME, ShellController.mobileTabIndex("/"))
        assertEquals(FilmlyDockTab.HOME, ShellController.mobileTabIndex("/movies"))
        assertEquals(FilmlyDockTab.HOME, ShellController.mobileTabIndex("/media?id=x"))
        assertEquals(FilmlyDockTab.SOURCES, ShellController.mobileTabIndex("/smb?sourceId=1"))
        assertEquals(FilmlyDockTab.SOURCES, ShellController.mobileTabIndex("/openlist?sourceId=1"))
        assertEquals(FilmlyDockTab.SOURCES, ShellController.mobileTabIndex("/sources/add"))
        assertEquals(FilmlyDockTab.SEARCH, ShellController.mobileTabIndex("/search"))
        assertEquals(FilmlyDockTab.ME, ShellController.mobileTabIndex("/config/ai"))
        assertEquals(FilmlyDockTab.ME, ShellController.mobileTabIndex("/agent"))
        assertEquals(FilmlyDockTab.ME, ShellController.mobileTabIndex("/documentary"))
    }

    @Test
    fun `agent entry stages the prompt and does not stack twice`() {
        val shell = newShell()
        shell.openAskFilmly("  雨夜 长安 ")
        assertEquals("/find 雨夜 长安", shell.pendingAgentPrompt)
        assertEquals(1, shell.agentEpoch)
        assertEquals(listOf<AppDestination>(AppDestination.AgentWorkbench), shell.homeNavPath)

        shell.openAgent("/audit")
        assertEquals("/audit", shell.pendingAgentPrompt)
        assertEquals(2, shell.agentEpoch)
        assertEquals(1, shell.homeNavPath.size)

        shell.openAgent()
        assertEquals(2, shell.agentEpoch)
    }

    @Test
    fun `requireAiPro runs immediately when unlocked and after the paywall otherwise`() {
        val shell = newShell()
        var ran = 0

        shell.requireAiPro { ran += 1 }
        assertEquals(0, ran)
        assertTrue(shell.showAiProPaywall)
        // 未解锁就关闭：动作作废。
        shell.dismissAiProPaywall()
        assertFalse(shell.showAiProPaywall)
        assertEquals(0, ran)

        shell.requireAiPro { ran += 1 }
        unlocked = true
        shell.dismissAiProPaywall()
        assertEquals(1, ran)

        shell.requireAiPro { ran += 1 }
        assertEquals(2, ran)
        assertFalse(shell.showAiProPaywall)
    }

    @Test
    fun `overlays are mutually exclusive and toasts restart their timer`() {
        val shell = newShell()
        shell.presentGlobalSearch()
        shell.toggleCommandPalette()
        assertFalse(shell.showGlobalSearch)
        assertTrue(shell.showCommandPalette)
        shell.toggleCommandPalette()
        assertFalse(shell.showCommandPalette)

        shell.showToast("  ")
        assertNull(shell.toastMessage)
        shell.showToast("已自动更新媒体库：新增 3 项")
        shell.showToast("已自动更新媒体库：新增 3 项")
        assertEquals(2, shell.toastSerial)
    }

    @Test
    fun `destination routes round-trip with raw path ids`() {
        val destinations = listOf(
            AppDestination.MediaDetail("smb://nas/影视/教父 3 (1990)/a&b=c?.mkv"),
            AppDestination.AgentWorkbench,
            AppDestination.Config,
            AppDestination.AiSettings(),
            AppDestination.AiSettings("deepseek"),
            AppDestination.Favorites,
            AppDestination.RecentPlayed,
            AppDestination.ShelfGrid(LibraryShelf.DOCUMENTARY),
            AppDestination.SmbBrowser("source 1"),
            AppDestination.WebDavBrowser(null),
            AppDestination.OpenListBrowser("ol-1"),
            AppDestination.EmbyBrowser("e"),
            AppDestination.LocalFolders,
            AppDestination.AddResourceSource,
            AppDestination.EditResourceSource(ResourceSourceType.OPENLIST, null),
            AppDestination.EditResourceSource(ResourceSourceType.SMB, "id/1"),
            AppDestination.EditResourceSource(ResourceSourceType.EMBY, null),
        )
        for (destination in destinations) {
            assertEquals(destination, AppDestination.fromRoute(destination.route))
        }
        assertEquals("/movies", AppDestination.ShelfGrid(LibraryShelf.MOVIE).route)
        assertNull(AppDestination.fromRoute("/nope"))
    }
}
