package com.openfilmly.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.LightMode
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.rounded.Animation
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.KeyboardCommandKey
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.desktop.platform.DesktopWindowChrome
import com.openfilmly.desktop.state.DesktopAppState
import com.openfilmly.desktop.state.DesktopRoute
import com.openfilmly.desktop.state.DesktopUiState

/**
 * 桌面端主壳层：212dp 固定侧边栏 + 40dp 顶部统一工具栏 + 主内容区 + 搜索/命令面板/播放器浮层。
 */
@Composable
fun DesktopAppShell(
    state: DesktopAppState,
    onBringPlayerToFront: () -> Unit = {}
) {
    val ui by state.ui.collectAsState()
    val colors = DesktopPalettes.resolve(ui.config.themeMode)

    DesktopTheme(colors) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(colors.canvas)
                .onPreviewKeyEvent { event ->
                    if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                    val mod = event.isCtrlPressed || event.isMetaPressed
                    when {
                        mod && event.key == Key.K -> {
                            state.toggleCommandPalette()
                            true
                        }
                        mod && event.key == Key.F -> {
                            state.setGlobalSearchVisible(true)
                            true
                        }
                        mod && event.key == Key.Comma -> {
                            state.selectRoot(DesktopRoute.Config)
                            true
                        }
                        event.key == Key.Escape && (ui.showCommandPalette || ui.showGlobalSearch) -> {
                            state.setGlobalSearchVisible(false)
                            if (ui.showCommandPalette) state.toggleCommandPalette()
                            true
                        }
                        else -> false
                    }
                }
        ) {
            Row(modifier = Modifier.fillMaxSize()) {
                DesktopSidebar(state = state, ui = ui)
                Box(
                    modifier = Modifier
                        .width(0.8.dp)
                        .fillMaxHeight()
                        .background(colors.divider)
                )
                Column(modifier = Modifier.weight(1f).fillMaxHeight()) {
                    DesktopTopToolbar(state = state, ui = ui, onBringPlayerToFront = onBringPlayerToFront)
                    Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                        DesktopRouteContent(state = state, ui = ui)
                    }
                }
            }

            if (ui.showGlobalSearch) {
                DesktopGlobalSearchModal(state = state, ui = ui)
            }
            if (ui.showCommandPalette) {
                DesktopCommandPaletteModal(state = state, ui = ui)
            }

            DesktopToastHost(ui.toastMessage)
        }
    }
}

@Composable
private fun DesktopSidebar(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val navItems: List<Triple<String, ImageVector, DesktopRoute>> = listOf(
        Triple("首页", Icons.Rounded.Home, DesktopRoute.Home),
        Triple("最近观看", Icons.Rounded.History, DesktopRoute.Recent),
        Triple("电影", Icons.Rounded.Movie, DesktopRoute.Shelf(LibraryShelf.MOVIE)),
        Triple("电视剧", Icons.Rounded.Tv, DesktopRoute.Shelf(LibraryShelf.TV)),
        Triple("动漫", Icons.Rounded.Animation, DesktopRoute.Shelf(LibraryShelf.ANIME)),
        Triple("综艺", Icons.Rounded.LiveTv, DesktopRoute.Shelf(LibraryShelf.VARIETY)),
        Triple("演唱会", Icons.Rounded.MusicNote, DesktopRoute.Shelf(LibraryShelf.CONCERT)),
        Triple("纪录片", Icons.AutoMirrored.Rounded.MenuBook, DesktopRoute.Shelf(LibraryShelf.DOCUMENTARY)),
        Triple("其他", Icons.Rounded.MoreHoriz, DesktopRoute.Shelf(LibraryShelf.OTHER))
    )

    Column(
        modifier = Modifier
            .width(212.dp)
            .fillMaxHeight()
            .background(c.sidebarBg)
            .padding(horizontal = 12.dp, vertical = 14.dp)
    ) {
        // 品牌标识
        Row(
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(9.dp)
        ) {
            DesktopBrandMark(26.dp)
            Text(
                text = "Open Filmly",
                color = c.textPrimary,
                fontSize = 14.5.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1
            )
        }

        Spacer(Modifier.height(12.dp))

        // 全局搜索触发框
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(9.dp))
                .background(c.surface2)
                .border(0.6.dp, c.borderSubtle, RoundedCornerShape(9.dp))
                .pointerHoverIcon(PointerIcon.Hand)
                .clickable { state.setGlobalSearchVisible(true) }
                .padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Rounded.Search, contentDescription = null, tint = c.textMuted, modifier = Modifier.size(15.dp))
            Spacer(Modifier.width(7.dp))
            Text(
                text = "搜索影视库 / Ctrl+K",
                color = c.textMuted,
                fontSize = 12.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }

        Spacer(Modifier.height(14.dp))
        Text(
            text = "媒体库",
            color = c.textMuted,
            fontSize = 11.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
        )

        Column(
            modifier = Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            navItems.forEach { (label, icon, route) ->
                val selected = ui.currentRoute == route
                val itemCount = when (route) {
                    DesktopRoute.Recent -> ui.continueWatching.size.takeIf { it > 0 }
                    is DesktopRoute.Shelf -> ui.library.count(route.shelf).takeIf { it > 0 }
                    else -> null
                }
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(34.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .background(if (selected) c.sidebarActiveBg else Color.Transparent)
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { state.selectRoot(route) }
                        .padding(horizontal = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = icon,
                        contentDescription = null,
                        tint = if (selected) c.accent else c.textSecondary,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = label,
                        color = if (selected) c.accent else c.textPrimary,
                        fontSize = 13.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier.weight(1f)
                    )
                    if (itemCount != null) {
                        Text(
                            text = itemCount.toString(),
                            color = if (selected) c.accent.copy(alpha = 0.85f) else c.textMuted,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Medium,
                            maxLines = 1,
                            softWrap = false
                        )
                    }
                }
            }
        }

        // Filmly Agent 入口
        val agentSelected = ui.currentRoute == DesktopRoute.Agent
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(36.dp)
                .clip(RoundedCornerShape(9.dp))
                .background(if (agentSelected) c.sidebarActiveBg else c.surface2.copy(alpha = 0.6f))
                .pointerHoverIcon(PointerIcon.Hand)
                .clickable { state.selectRoot(DesktopRoute.Agent) }
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(9.dp)
        ) {
            Icon(Icons.Outlined.AutoAwesome, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
            Text(
                text = "Filmly Agent",
                color = if (agentSelected) c.accent else c.textPrimary,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold
            )
        }

        Spacer(Modifier.height(10.dp))

        // 底部 3 个快捷功能按钮：收藏 / 文件源 / 设置
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            SidebarFooterIconButton(
                icon = Icons.Rounded.FavoriteBorder,
                selected = ui.currentRoute == DesktopRoute.Favorites
            ) { state.selectRoot(DesktopRoute.Favorites) }
            SidebarFooterIconButton(
                icon = Icons.Outlined.Folder,
                selected = ui.currentRoute == DesktopRoute.Sources || ui.currentRoute == DesktopRoute.LocalFolders
            ) { state.selectRoot(DesktopRoute.Sources) }
            SidebarFooterIconButton(
                icon = Icons.Outlined.Settings,
                selected = ui.currentRoute == DesktopRoute.Config || ui.currentRoute == DesktopRoute.AiSettings
            ) { state.selectRoot(DesktopRoute.Config) }
        }
    }
}

@Composable
private fun SidebarFooterIconButton(icon: ImageVector, selected: Boolean, onClick: () -> Unit) {
    val c = LocalDesktopColors.current
    Box(
        modifier = Modifier
            .size(34.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(if (selected) c.sidebarActiveBg else Color.Transparent)
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = null, tint = if (selected) c.accent else c.textSecondary, modifier = Modifier.size(17.dp))
    }
}

@Composable
private fun DesktopTopToolbar(
    state: DesktopAppState,
    ui: DesktopUiState,
    onBringPlayerToFront: () -> Unit
) {
    val c = LocalDesktopColors.current
    val title = when (val r = ui.currentRoute) {
        DesktopRoute.Home -> "媒体库"
        DesktopRoute.Recent -> "最近观看"
        is DesktopRoute.Shelf -> r.shelf.label
        is DesktopRoute.Detail -> ui.library.mediaById(r.mediaId)?.title?.takeIf { it.isNotBlank() } ?: "作品详情"
        DesktopRoute.Sources -> "文件源"
        is DesktopRoute.EditSource -> "编辑来源"
        DesktopRoute.LocalFolders -> "本地目录"
        DesktopRoute.Search -> "搜索"
        DesktopRoute.Agent -> "Filmly Agent"
        DesktopRoute.Favorites -> "收藏"
        DesktopRoute.Config -> "设置"
        DesktopRoute.AiSettings -> "AI 服务与模型"
    }
    Column {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(40.dp)
                .background(c.canvas)
                .padding(horizontal = 14.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (ui.canGoBack) {
                Box(
                    modifier = Modifier
                        .size(28.dp)
                        .clip(RoundedCornerShape(7.dp))
                        .background(c.surface2)
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { state.goBack() },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回", tint = c.textPrimary, modifier = Modifier.size(15.dp))
                }
                Spacer(Modifier.width(8.dp))
            }
            Text(
                text = title,
                color = c.textSecondary,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            if (ui.playback != null) {
                Row(
                    modifier = Modifier
                        .height(26.dp)
                        .clip(CircleShape)
                        .background(c.accentSoft, CircleShape)
                        .border(0.6.dp, c.accent.copy(alpha = 0.35f), CircleShape)
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { onBringPlayerToFront() }
                        .padding(horizontal = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(Icons.Rounded.PlayCircle, contentDescription = null, tint = c.accent, modifier = Modifier.size(13.dp))
                    Text(
                        text = "正在播放",
                        color = c.textPrimary,
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        softWrap = false
                    )
                }
                Spacer(Modifier.width(8.dp))
            }
            ToolbarActionIcon(Icons.Rounded.Search) { state.setGlobalSearchVisible(true) }
            Spacer(Modifier.width(4.dp))
            ToolbarActionIcon(Icons.Rounded.KeyboardCommandKey) { state.toggleCommandPalette() }
            Spacer(Modifier.width(4.dp))
            ToolbarActionIcon(Icons.Rounded.Refresh) { state.refreshAll() }
            Spacer(Modifier.width(4.dp))
            ToolbarActionIcon(if (c.isDark) Icons.Outlined.LightMode else Icons.Outlined.DarkMode) { state.toggleThemeMode() }
        }
        Box(modifier = Modifier.fillMaxWidth().height(0.8.dp).background(c.divider))
    }
}

@Composable
private fun ToolbarActionIcon(icon: ImageVector, onClick: () -> Unit) {
    val c = LocalDesktopColors.current
    Box(
        modifier = Modifier
            .size(28.dp)
            .clip(RoundedCornerShape(7.dp))
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(icon, contentDescription = null, tint = c.textSecondary, modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun DesktopRouteContent(state: DesktopAppState, ui: DesktopUiState) {
    when (val r = ui.currentRoute) {
        DesktopRoute.Home -> DesktopHomeView(state, ui)
        DesktopRoute.Recent -> DesktopRecentView(state, ui)
        is DesktopRoute.Shelf -> DesktopShelfGridView(state, ui, r.shelf)
        is DesktopRoute.Detail -> DesktopDetailView(state, ui, r.mediaId)
        DesktopRoute.Sources -> DesktopSourcesView(state, ui)
        is DesktopRoute.EditSource -> DesktopEditSourceView(state, ui, r.type, r.sourceId)
        DesktopRoute.LocalFolders -> DesktopLocalFoldersView(state, ui)
        DesktopRoute.Search -> DesktopSearchView(state, ui)
        DesktopRoute.Agent -> DesktopAgentView(state, ui)
        DesktopRoute.Favorites -> DesktopFavoritesView(state, ui)
        DesktopRoute.Config -> DesktopConfigView(state, ui)
        DesktopRoute.AiSettings -> DesktopAiSettingsView(state, ui)
    }
}

@Composable
private fun DesktopGlobalSearchModal(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(16.dp)
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.54f))
            .pointerInput(Unit) { detectTapGestures { state.setGlobalSearchVisible(false) } }
            .padding(top = 72.dp),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .width(560.dp)
                .clip(shape)
                .background(c.surface1, shape)
                .border(0.8.dp, c.borderStrong, shape)
                .pointerInput(Unit) { detectTapGestures { } }
                .padding(16.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                DesktopTextField(
                    value = ui.searchQuery,
                    onValueChange = { state.updateSearchQuery(it) },
                    placeholder = "搜索片名、演员或关键词…",
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(8.dp))
                Box(
                    modifier = Modifier.size(34.dp).clip(CircleShape).clickable { state.setGlobalSearchVisible(false) },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(Icons.Rounded.Close, contentDescription = "关闭", tint = c.textSecondary, modifier = Modifier.size(16.dp))
                }
            }
            Spacer(Modifier.height(12.dp))
            val hits = if (ui.searchQuery.isBlank()) {
                ui.library.recentlyAdded.take(6)
            } else {
                ui.library.browse(searchTerm = ui.searchQuery, limit = 8)
            }
            if (hits.isEmpty()) {
                Text("没有找到匹配影视作品", color = c.textMuted, fontSize = 13.sp, modifier = Modifier.padding(12.dp))
            } else {
                hits.forEach { m ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .pointerHoverIcon(PointerIcon.Hand)
                            .clickable {
                                state.setGlobalSearchVisible(false)
                                state.pushRoute(DesktopRoute.Detail(m.id))
                            }
                            .padding(horizontal = 10.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(Icons.Rounded.Movie, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(10.dp))
                        Text(
                            TitleCleanup.cleanDisplayTitle(m.title),
                            color = c.textPrimary,
                            fontSize = 13.5.sp,
                            modifier = Modifier.weight(1f),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (m.year.isNotBlank()) {
                            Text(m.year, color = c.textMuted, fontSize = 12.sp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun DesktopCommandPaletteModal(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(16.dp)
    val commands = listOf(
        "前往 首页" to { state.selectRoot(DesktopRoute.Home) },
        "前往 文件源管理" to { state.selectRoot(DesktopRoute.Sources) },
        "管理 本地扫描目录" to { state.selectRoot(DesktopRoute.LocalFolders) },
        "打开 Filmly Agent" to { state.selectRoot(DesktopRoute.Agent) },
        "打开 系统设置" to { state.selectRoot(DesktopRoute.Config) },
        "刷新媒体库" to { state.refreshAll(); state.toggleCommandPalette() },
        "切换深色 / 暖纸浅色" to { state.toggleThemeMode(); state.toggleCommandPalette() }
    )
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.54f))
            .pointerInput(Unit) { detectTapGestures { state.toggleCommandPalette() } }
            .padding(top = 80.dp),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .width(460.dp)
                .clip(shape)
                .background(c.surface1, shape)
                .border(0.8.dp, c.borderStrong, shape)
                .pointerInput(Unit) { detectTapGestures { } }
                .padding(14.dp)
        ) {
            Text("命令面板 (Ctrl+K)", color = c.textMuted, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp))
            Spacer(Modifier.height(6.dp))
            commands.forEach { (label, action) ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { action() }
                        .padding(horizontal = 10.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Rounded.KeyboardCommandKey, contentDescription = null, tint = c.accent, modifier = Modifier.size(15.dp))
                    Spacer(Modifier.width(10.dp))
                    Text(label, color = c.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}

@Composable
fun DesktopAiPrivacyConsentDialog(
    providerName: String,
    onDecline: () -> Unit,
    onAccept: () -> Unit
) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(18.dp)
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.56f))
            .pointerInput(Unit) { detectTapGestures { onDecline() } }
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 460.dp)
                .fillMaxWidth()
                .clip(shape)
                .background(c.surface1, shape)
                .border(0.8.dp, c.borderStrong, shape)
                .pointerInput(Unit) { detectTapGestures { } }
                .padding(22.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier.size(36.dp).background(c.accentSoft, RoundedCornerShape(10.dp)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(Icons.Rounded.VerifiedUser, contentDescription = null, tint = c.accent, modifier = Modifier.size(18.dp))
                }
                Spacer(Modifier.width(10.dp))
                Column {
                    Text("第三方 AI 服务数据说明", color = c.textPrimary, fontSize = 16.sp, fontWeight = FontWeight.Bold)
                    Text("当前将使用您配置的「$providerName」", color = c.textMuted, fontSize = 12.sp)
                }
            }
            Spacer(Modifier.height(14.dp))
            Text("• 传输内容：仅包含您的提问文本，以及回答所需的片名、简介或当前进度前的字幕摘录。", color = c.textSecondary, fontSize = 12.5.sp, lineHeight = 18.sp)
            Spacer(Modifier.height(6.dp))
            Text("• 直连机制：请求直接使用您填写的 API Key 发往「$providerName」，Open Filmly 不设中转服务器。", color = c.textSecondary, fontSize = 12.5.sp, lineHeight = 18.sp)
            Spacer(Modifier.height(6.dp))
            Text("• 拒绝影响：如暂不开启，您仍可使用全部本地与局域网播放功能，或切换本地 Ollama。", color = c.textSecondary, fontSize = 12.5.sp, lineHeight = 18.sp)
            Spacer(Modifier.height(10.dp))
            Text(
                text = "查看完整《隐私政策》",
                color = c.accent,
                fontSize = 12.5.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier
                    .pointerHoverIcon(PointerIcon.Hand)
                    .clickable { DesktopWindowChrome.openExternalUrl("https://filmly.doctoroyy.net/privacy") }
                    .padding(vertical = 4.dp)
            )
            Spacer(Modifier.height(16.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                DesktopButton("暂不开启", style = DesktopButtonStyle.GHOST) { onDecline() }
                Spacer(Modifier.width(10.dp))
                DesktopButton("同意并继续", style = DesktopButtonStyle.PRIMARY) { onAccept() }
            }
        }
    }
}
