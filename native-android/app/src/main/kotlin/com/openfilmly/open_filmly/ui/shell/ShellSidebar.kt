package com.openfilmly.open_filmly.ui.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.rounded.Animation
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ShellLocation
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.ui.design.FilmlyBrandIcon
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

private data class ShellNavItem(
    val icon: ImageVector,
    val label: String,
    val path: String,
    val target: ShellRootItem
)

/** Flutter `AppShell._navItems`。 */
private val SHELL_NAV_ITEMS = listOf(
    ShellNavItem(Icons.Rounded.Home, "首页", "/", ShellRootItem.Home),
    ShellNavItem(Icons.Rounded.History, "最近观看", "/recent", ShellRootItem.Recent),
    ShellNavItem(Icons.Rounded.Movie, "电影", "/movies", ShellRootItem.Shelf(LibraryShelf.MOVIE)),
    ShellNavItem(Icons.Rounded.Tv, "电视剧", "/tv", ShellRootItem.Shelf(LibraryShelf.TV)),
    ShellNavItem(Icons.Rounded.Animation, "动漫", "/anime", ShellRootItem.Shelf(LibraryShelf.ANIME)),
    ShellNavItem(Icons.Rounded.LiveTv, "综艺", "/variety", ShellRootItem.Shelf(LibraryShelf.VARIETY)),
    ShellNavItem(Icons.Rounded.MusicNote, "演唱会", "/concert", ShellRootItem.Shelf(LibraryShelf.CONCERT)),
    ShellNavItem(
        Icons.AutoMirrored.Rounded.MenuBook,
        "纪录片",
        "/documentary",
        ShellRootItem.Shelf(LibraryShelf.DOCUMENTARY)
    ),
    ShellNavItem(Icons.Rounded.MoreHoriz, "其他", "/other", ShellRootItem.Shelf(LibraryShelf.OTHER)),
)

/**
 * Flutter `_AppShellState._selectedIndex`：媒体库导航项的选中下标；`-1` 表示不点亮任何一项。
 * 作品详情页按类型归属：电影 → 「电影」，剧集 → 「电视剧」，其余不点亮。
 */
private fun shellSidebarSelectedIndex(location: ShellLocation, state: AppState, ui: AppUiSnapshot): Int {
    if (location is ShellLocation.Destination && location.destination is AppDestination.MediaDetail) {
        val id = (location.destination as AppDestination.MediaDetail).id
        val media = state.librarySnapshot.mediaById(id) ?: ui.allMedia.firstOrNull { it.id == id }
        return when (media?.type) {
            MediaType.MOVIE -> 2
            MediaType.TV -> 3
            else -> -1
        }
    }
    val path = location.route.substringBefore('?')
    for (i in SHELL_NAV_ITEMS.indices.reversed()) {
        val itemPath = SHELL_NAV_ITEMS[i].path
        if (itemPath == "/") {
            if (path == "/") return i
        } else if (path.startsWith(itemPath)) {
            return i
        }
    }
    return 0
}

/**
 * 常驻分栏侧边栏（Flutter `_Sidebar`）：品牌 + 搜索入口 + 媒体库导航 + Filmly Agent + 底部快捷图标。
 * 宽 212（外加左侧安全区），`surface1` 透明度 0.65（深）/ 0.45（浅），内边距 12 / 16 / 12 / 14。
 */
@Composable
internal fun ShellSidebar(state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val shell = state.shell
    val location = shell.location
    val path = location.route.substringBefore('?')

    val settingsSelected = path.startsWith("/config")
    val favoritesSelected = path.startsWith("/favorites")
    // Flutter 只判断 `/sources`，浏览 SMB / WebDAV / Emby 目录时会误点亮「首页」；
    // 这里按移动端 `_mobileTabIndex` 的归属规则把三类浏览页一并归入「来源」。
    val sourcesSelected = listOf("/sources", "/smb", "/webdav", "/emby").any { path.startsWith(it) }
    val agentSelected = path.startsWith("/agent")
    val selectedIndex = shellSidebarSelectedIndex(location, state, ui)
    val navHighlightAllowed = !settingsSelected && !favoritesSelected && !sourcesSelected && !agentSelected

    // SafeArea(right: false)：避让状态栏、导航栏与左侧刘海。
    val safeInsets = WindowInsets.systemBars.union(WindowInsets.displayCutout)
        .only(WindowInsetsSides.Start + WindowInsetsSides.Vertical)

    Column(
        modifier = Modifier
            .fillMaxHeight()
            .background(c.surface1.copy(alpha = if (c.isDark) 0.65f else 0.45f))
            .windowInsetsPadding(safeInsets)
            .width(212.dp)
            .padding(start = 12.dp, top = 16.dp, end = 12.dp, bottom = 14.dp)
            .semantics { testTag = "shell_sidebar" }
    ) {
        // 品牌
        Row(
            modifier = Modifier.padding(start = 8.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyBrandIcon(size = 26.dp, cornerRadius = 7.dp)
            Spacer(Modifier.width(9.dp))
            Text(
                text = "Open Filmly",
                color = c.textPrimary,
                style = filmlyTextStyle(14.5, FontWeight.Bold, letterSpacing = -0.3),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
            )
        }
        Spacer(Modifier.height(10.dp))

        // 搜索占位框：点击弹出全局搜索浮层
        val searchShape = RoundedCornerShape(8.dp)
        Row(
            modifier = Modifier
                .padding(horizontal = 4.dp, vertical = 6.dp)
                .fillMaxWidth()
                .semantics {
                    testTag = "sidebar_search"
                    contentDescription = "搜索"
                }
                .filmlyClickable(role = Role.Button) { state.presentGlobalSearch() }
                .height(32.dp)
                .background(c.surface2, searchShape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, searchShape)
                .padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = Icons.Rounded.Search,
                contentDescription = null,
                tint = c.textMuted,
                modifier = Modifier.size(15.dp)
            )
            Spacer(Modifier.width(8.dp))
            Text(
                text = "输入影片名称搜索",
                color = c.textMuted,
                style = filmlyTextStyle(12, FontWeight.Normal),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
        }
        Spacer(Modifier.height(10.dp))

        Text(
            text = "媒体库",
            color = c.textMuted,
            style = filmlyTextStyle(11, FontWeight.SemiBold, letterSpacing = 0.3),
            modifier = Modifier.padding(start = 10.dp, bottom = 6.dp)
        )

        LazyColumn(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
        ) {
            itemsIndexed(SHELL_NAV_ITEMS, key = { _, item -> item.path }) { index, item ->
                ShellSidebarItem(
                    icon = item.icon,
                    label = item.label,
                    selected = index == selectedIndex && navHighlightAllowed,
                    tag = "sidebar_${item.path}",
                    onTap = { state.shellGo(item.target) }
                )
            }
        }

        Spacer(Modifier.height(12.dp))
        ShellSidebarDivider()
        Spacer(Modifier.height(8.dp))
        // 统一 AI 入口：收敛为单一「Filmly Agent」导航项，避免底栏堆砌多个 AI 图标。
        ShellSidebarItem(
            icon = Icons.Outlined.AutoAwesome,
            label = "Filmly Agent",
            selected = agentSelected,
            tag = "sidebar_/agent",
            // 点击 Filmly Agent 前先核验 AI Pro 买断权益。
            onTap = { state.requireAiPro { state.shellGo(ShellRootItem.Agent) } }
        )
        Spacer(Modifier.height(8.dp))
        ShellSidebarDivider()
        Spacer(Modifier.height(10.dp))

        // 底部快捷图标仅保留核心非 AI 工具：收藏、来源、设置。
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 10.dp),
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            ShellSidebarIconButton(
                icon = Icons.Rounded.Favorite,
                selected = favoritesSelected,
                tooltip = "收藏",
                tag = "sidebar_/favorites",
                onTap = { state.shellGo(ShellRootItem.Favorites) }
            )
            ShellSidebarIconButton(
                icon = Icons.Rounded.Dns,
                selected = sourcesSelected,
                tooltip = "来源",
                tag = "sidebar_/sources",
                onTap = { state.shellGo(ShellRootItem.Sources) }
            )
            ShellSidebarIconButton(
                icon = Icons.Rounded.Settings,
                selected = settingsSelected,
                tooltip = "设置",
                tag = "sidebar_/config",
                onTap = { state.shellGo(ShellRootItem.Settings) }
            )
        }
    }
}

/** Flutter `Divider(height: 1, thickness: 0.5, color: t.divider)`。 */
@Composable
private fun ShellSidebarDivider() {
    val color = FilmlyTheme.colors.divider
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(1.dp)
            .drawBehind {
                drawLine(
                    color = color,
                    start = Offset(0f, size.height / 2f),
                    end = Offset(size.width, size.height / 2f),
                    strokeWidth = 0.5.dp.toPx()
                )
            }
    )
}

/**
 * Flutter `_SidebarItem`：高 34、上下外边距 1、水平内边距 10、圆角 8；图标 17、文字 13.5。
 * 选中：`accentSoft` 底 + `accent` 前景 + w600；未选中：`textPrimary` + w500，鼠标悬停 `surface2`。
 */
@Composable
private fun ShellSidebarItem(
    icon: ImageVector,
    label: String,
    selected: Boolean,
    tag: String,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val bg = if (selected) c.accentSoft else if (hovered) c.surface2 else Color.Transparent
    val fg = if (selected) c.accent else c.textPrimary

    Row(
        modifier = Modifier
            .padding(vertical = 1.dp)
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {
                testTag = tag
                this.selected = selected
            }
            .hoverable(interaction)
            .filmlyClickable(role = Role.Button, onClick = onTap)
            .height(34.dp)
            .background(bg, RoundedCornerShape(8.dp))
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(imageVector = icon, contentDescription = null, tint = fg, modifier = Modifier.size(17.dp))
        Spacer(Modifier.width(10.dp))
        Text(
            text = label,
            color = fg,
            style = filmlyTextStyle(13.5, if (selected) FontWeight.SemiBold else FontWeight.Medium),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
    }
}

/** Flutter `_SidebarIconButton`：28×28 纯图标圆形按钮（图标 16）。 */
@Composable
private fun ShellSidebarIconButton(
    icon: ImageVector,
    selected: Boolean,
    tooltip: String,
    tag: String,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    Box(
        modifier = Modifier
            .semantics {
                testTag = tag
                this.selected = selected
            }
            .filmlyClickable(role = Role.Button, onClickLabel = tooltip, onClick = onTap)
            .size(28.dp)
            .background(if (selected) c.accentSoft else Color.Transparent, CircleShape),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = tooltip,
            tint = if (selected) c.accent else c.textSecondary,
            modifier = Modifier.size(16.dp)
        )
    }
}
