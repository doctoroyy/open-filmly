package com.openfilmly.open_filmly.ui.shell

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.ui.design.FilmlyErrorState
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.screens.AddResourceSourceScreen
import com.openfilmly.open_filmly.ui.screens.AgentChatScreen
import com.openfilmly.open_filmly.ui.screens.AiProGateView
import com.openfilmly.open_filmly.ui.screens.AiProviderSettingsScreen
import com.openfilmly.open_filmly.ui.screens.ConfigScreen
import com.openfilmly.open_filmly.ui.screens.EditResourceSourceScreen
import com.openfilmly.open_filmly.ui.screens.EmbyBrowserScreen
import com.openfilmly.open_filmly.ui.screens.HomeScreen
import com.openfilmly.open_filmly.ui.screens.LibraryFavoritesScreen
import com.openfilmly.open_filmly.ui.screens.LibraryRecentScreen
import com.openfilmly.open_filmly.ui.screens.LibraryShelfGridScreen
import com.openfilmly.open_filmly.ui.screens.LocalFoldersScreen
import com.openfilmly.open_filmly.ui.screens.MeHubScreen
import com.openfilmly.open_filmly.ui.screens.MediaDetailScreen
import com.openfilmly.open_filmly.ui.screens.OpenListBrowserScreen
import com.openfilmly.open_filmly.ui.screens.PlayerScreen
import com.openfilmly.open_filmly.ui.screens.SearchAndAskScreen
import com.openfilmly.open_filmly.ui.screens.SmbBrowserScreen
import com.openfilmly.open_filmly.ui.screens.SourcesScreen
import com.openfilmly.open_filmly.ui.screens.WebDavBrowserScreen

// ─────────────────────────────────────────────────────────────────────────────
// 路由表：根页面（`context.go` 的目标）与二级页面（`context.push` 的目标）到具体页面的映射。
// 对应 Flutter `lib/core/router/app_router.dart` 的 GoRoute 列表。
//
// 页面任务接入自己的页面时，只需要改这里对应的那一个 `when` 分支（最小增量编辑）。
// ─────────────────────────────────────────────────────────────────────────────

/** 根页面内容（手机 4 个 Tab 的根页；宽屏侧边栏布局下内容区的根）。 */
@Composable
internal fun ShellRootContent(item: ShellRootItem, state: AppState, ui: AppUiSnapshot) {
    when (item) {
        ShellRootItem.Home -> HomeScreen(state = state, ui = ui)
        ShellRootItem.Sources -> SourcesScreen(state = state, ui = ui)
        ShellRootItem.Search -> SearchAndAskScreen(state = state, ui = ui)
        ShellRootItem.Me -> MeHubScreen(state = state, ui = ui)
        // 以下根页面只在宽屏侧边栏布局出现，内容与对应的压栈页面相同。
        ShellRootItem.Recent -> ShellDestinationContent(AppDestination.RecentPlayed, state, ui)
        is ShellRootItem.Shelf -> ShellDestinationContent(AppDestination.ShelfGrid(item.shelf), state, ui)
        ShellRootItem.Favorites -> ShellDestinationContent(AppDestination.Favorites, state, ui)
        ShellRootItem.Settings -> ShellDestinationContent(AppDestination.Config, state, ui)
        ShellRootItem.AiSettings -> ShellDestinationContent(AppDestination.AiSettings(), state, ui)
        ShellRootItem.Agent -> ShellDestinationContent(AppDestination.AgentWorkbench, state, ui)
    }
}

/** 二级页面内容。 */
@Composable
internal fun ShellDestinationContent(destination: AppDestination, state: AppState, ui: AppUiSnapshot) {
    when (destination) {
        is AppDestination.MediaDetail -> {
            // 先查内存快照（O(1)）；快照尚未建好时回退到全量列表。
            val media = state.librarySnapshot.mediaById(destination.id)
                ?: ui.allMedia.firstOrNull { it.id == destination.id }
            when {
                media != null -> MediaDetailScreen(media = media, state = state, ui = ui)
                !ui.isReady -> ShellCenteredLoading()
                else -> ShellMissingPage(title = "作品详情", message = "没有找到这部作品，可能已被移出媒体库。", state = state)
            }
        }

        AppDestination.AgentWorkbench -> ShellAiProRouteGuard(state = state, ui = ui) {
            AgentChatScreen(state = state, ui = ui)
        }

        AppDestination.Config -> ConfigScreen(state = state, ui = ui)
        is AppDestination.AiSettings -> AiProviderSettingsScreen(
            state = state,
            ui = ui,
            initialProviderId = destination.initialProviderId
        )

        // ↓ 以下目标的页面由各页面任务落地后接入（当前旧 Kotlin 工程里没有对应页面）。
        // 收藏 / 最近播放 / 分类海报墙（android-home，见 `ui/screens/LibraryScreens.kt`）。
        AppDestination.Favorites -> LibraryFavoritesScreen(state = state)
        AppDestination.RecentPlayed -> LibraryRecentScreen(state = state)
        is AppDestination.ShelfGrid -> LibraryShelfGridScreen(shelf = destination.shelf, state = state)
        is AppDestination.SmbBrowser -> SmbBrowserScreen(sourceId = destination.sourceId, state = state, ui = ui)
        is AppDestination.WebDavBrowser -> WebDavBrowserScreen(sourceId = destination.sourceId, state = state, ui = ui)
        is AppDestination.OpenListBrowser -> OpenListBrowserScreen(sourceId = destination.sourceId, state = state, ui = ui)
        is AppDestination.EmbyBrowser -> EmbyBrowserScreen(sourceId = destination.sourceId, state = state, ui = ui)
        AppDestination.LocalFolders -> LocalFoldersScreen(state = state, ui = ui)
        AppDestination.AddResourceSource -> AddResourceSourceScreen(state = state, ui = ui)
        is AppDestination.EditResourceSource -> EditResourceSourceScreen(
            type = destination.type,
            sourceId = destination.sourceId,
            state = state,
            ui = ui
        )
    }
}

/**
 * 全屏播放器（Flutter `/player`，挂在根 Navigator 上、盖住整个壳层）。
 * 由 `appState.openPlayer(...)` 触发；播放页由 android-player 任务维护。
 */
@Composable
internal fun ShellPlayerContent(state: AppState, ui: AppUiSnapshot) {
    val target = ui.playerTarget ?: return
    val media = state.librarySnapshot.mediaById(target.mediaId)
        ?: ui.allMedia.firstOrNull { it.id == target.mediaId }
        ?: target.ephemeralMedia
    if (media != null) {
        PlayerScreen(media = media, state = state, ui = ui)
    } else {
        ShellCenteredLoading()
    }
}

/**
 * AI 路由守卫（Flutter `_AiProRouteGuard`）：未解锁 AI Pro 时展示整页买断门控视图，解锁后立即呈现目标页面。
 * 门控视图由 android-ai-settings 任务提供（Flutter `AiProGateView`），落地前先用旧的付费墙页面承接。
 */
@Composable
internal fun ShellAiProRouteGuard(
    state: AppState,
    ui: AppUiSnapshot,
    content: @Composable () -> Unit
) {
    when {
        ui.proState.isUnlocked -> content()
        !ui.isReady -> ShellCenteredLoading()
        else -> AiProGateView(state = state, ui = ui)
    }
}

@Composable
private fun ShellCenteredLoading() {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        FilmlyLoadingIndicator()
    }
}

/** 目标不存在 / 尚未接入时的兜底页：自绘头部 + 返回键 + 错误态。 */
@Composable
private fun ShellMissingPage(title: String, message: String, state: AppState) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .padding(horizontal = 16.dp)
            .padding(top = 12.dp)
    ) {
        FilmlyPageHeader(title = title, onBack = { state.shellGoBack() })
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            FilmlyErrorState(message = message)
        }
    }
}
