package com.openfilmly.open_filmly.ui

import androidx.compose.animation.Crossfade
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.OverlayRoute
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import com.openfilmly.open_filmly.ui.design.FilmlyFloatingDock
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyThemeProvider
import com.openfilmly.open_filmly.ui.screens.AgentChatScreen
import com.openfilmly.open_filmly.ui.screens.AiProPaywallScreen
import com.openfilmly.open_filmly.ui.screens.AiProviderSettingsScreen
import com.openfilmly.open_filmly.ui.screens.ConfigScreen
import com.openfilmly.open_filmly.ui.screens.HomeScreen
import com.openfilmly.open_filmly.ui.screens.MeHubScreen
import com.openfilmly.open_filmly.ui.screens.MediaDetailScreen
import com.openfilmly.open_filmly.ui.screens.PlayerScreen
import com.openfilmly.open_filmly.ui.screens.SearchAndAskScreen
import com.openfilmly.open_filmly.ui.screens.SourcesScreen

/**
 * 顶层纯原生 Compose 应用导航壳层（单 Activity + 悬浮胶囊导航坞站 + 全屏覆盖堆栈）。
 */
@Composable
fun OpenFilmlyAppRoot(state: AppState) {
    val ui by state.ui.collectAsState()

    FilmlyThemeProvider(themeMode = ui.themeMode) {
        val c = FilmlyTheme.colors
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(c.canvas)
        ) {
            when {
                ui.playerTarget != null -> {
                    val media = ui.allMedia.firstOrNull { it.id == ui.playerTarget!!.mediaId }
                    if (media != null) {
                        PlayerScreen(media = media, state = state, ui = ui)
                    } else {
                        state.closePlayer()
                    }
                }

                ui.overlayRoute == OverlayRoute.AI_PROVIDER_SETTINGS ->
                    AiProviderSettingsScreen(state = state, ui = ui)

                ui.overlayRoute == OverlayRoute.PAYWALL ->
                    AiProPaywallScreen(state = state, ui = ui)

                ui.overlayRoute == OverlayRoute.AGENT_CHAT ->
                    AgentChatScreen(state = state, ui = ui)

                ui.overlayRoute == OverlayRoute.CONFIG ->
                    ConfigScreen(state = state, ui = ui)

                ui.detailMediaId != null -> {
                    val detailMedia = ui.allMedia.firstOrNull { it.id == ui.detailMediaId }
                    if (detailMedia != null) {
                        MediaDetailScreen(media = detailMedia, state = state, ui = ui)
                    } else {
                        state.closeDetail()
                    }
                }

                else -> {
                    Box(modifier = Modifier.fillMaxSize()) {
                        Crossfade(targetState = ui.activeTab, label = "dockTab") { tab ->
                            when (tab) {
                                FilmlyDockTab.HOME -> HomeScreen(state = state, ui = ui)
                                FilmlyDockTab.SOURCES -> SourcesScreen(state = state, ui = ui)
                                FilmlyDockTab.SEARCH -> SearchAndAskScreen(state = state, ui = ui)
                                FilmlyDockTab.ME -> MeHubScreen(state = state, ui = ui)
                            }
                        }

                        FilmlyFloatingDock(
                            selectedTab = ui.activeTab,
                            onSelectTab = { state.selectTab(it) },
                            modifier = Modifier.align(Alignment.BottomCenter)
                        )
                    }
                }
            }
        }
    }
}
