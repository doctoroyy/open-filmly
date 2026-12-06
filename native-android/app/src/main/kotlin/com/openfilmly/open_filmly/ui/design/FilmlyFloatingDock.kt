package com.openfilmly.open_filmly.ui.design

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PersonOutline
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material.icons.rounded.PlayCircleOutline
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

/**
 * 底部悬浮坞站的 4 个一级 Tab（Flutter `FilmlyFloatingDock.defaultItems`：媒体库 / 资源 / 搜索 / 我的）。
 *
 * @param icon 未选中图标
 * @param activeIcon 选中图标
 * @param path Flutter 路由地址
 */
enum class FilmlyDockTab(
    val id: String,
    val label: String,
    val icon: ImageVector,
    val activeIcon: ImageVector,
    val path: String
) {
    HOME("home", "媒体库", Icons.Rounded.PlayCircleOutline, Icons.Rounded.PlayCircle, "/"),
    SOURCES("sources", "资源", Icons.Outlined.Folder, Icons.Rounded.Folder, "/sources"),
    SEARCH("search", "搜索", Icons.Rounded.Search, Icons.Rounded.Search, "/search"),
    ME("me", "我的", Icons.Rounded.PersonOutline, Icons.Rounded.Person, "/me")
}

/**
 * Open Filmly 自研悬浮胶囊底栏（Flutter `FilmlyFloatingDock`）：完全替代系统导航栏，双主题自适应。
 *
 * 度量：左右外边距 20、距安全区底部 10；胶囊高 62、圆角 31、0.75 描边 + 悬浮投影；
 * 内部水平内边距 6，每个 Tab 等分宽度，选中胶囊外边距 3×6、圆角 25。
 *
 * 底部安全区取系统导航栏（手势条 / 三键导航）与刘海的并集，不含输入法：
 * 键盘弹出时坞站留在屏幕底部被键盘遮住，与 Flutter `Scaffold.bottomNavigationBar` 的行为一致。
 */
@Composable
fun FilmlyFloatingDock(
    selectedTab: FilmlyDockTab,
    onSelectTab: (FilmlyDockTab) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val view = LocalView.current
    val shape = RoundedCornerShape(31.dp)
    Box(
        modifier = modifier
            .fillMaxWidth()
            .windowInsetsPadding(
                WindowInsets.systemBars.union(WindowInsets.displayCutout)
                    .only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)
            )
            .padding(start = 20.dp, end = 20.dp, bottom = 10.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(62.dp)
                .filmlyShadow(c.floatingShadow, shape)
                .background(c.dockBackground, shape)
                .border(0.75.dp, c.dockBorder, shape)
                .padding(horizontal = 6.dp)
                .semantics { testTag = "floating_dock" },
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyDockTab.entries.forEach { tab ->
                FilmlyDockTabButton(
                    tab = tab,
                    active = tab == selectedTab,
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxHeight(),
                    onTap = {
                        FilmlyHaptics.selectionClick(view)
                        onSelectTab(tab)
                    }
                )
            }
        }
    }
}

@Composable
private fun FilmlyDockTabButton(
    tab: FilmlyDockTab,
    active: Boolean,
    modifier: Modifier,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) 0.93f else 1f,
        animationSpec = tween(110, easing = FilmlyEaseOutCubic),
        label = "dockPress"
    )
    val fill by animateColorAsState(
        targetValue = if (active) c.dockActiveFill else Color.Transparent,
        animationSpec = tween(220, easing = FilmlyEaseOutCubic),
        label = "dockFill"
    )
    val fg = if (active) c.dockActiveForeground else c.dockInactiveForeground

    Box(
        modifier = modifier
            .semantics(mergeDescendants = true) {
                testTag = "dock_${tab.id}"
                selected = active
                contentDescription = tab.label
            }
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Tab,
                onClick = onTap
            )
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
            }
            .padding(horizontal = 3.dp, vertical = 6.dp)
            .background(fill, RoundedCornerShape(25.dp)),
        contentAlignment = Alignment.Center
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            Icon(
                imageVector = if (active) tab.activeIcon else tab.icon,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(20.dp)
            )
            Spacer(Modifier.height(2.dp))
            Text(
                text = tab.label,
                color = fg,
                style = filmlyTextStyle(
                    10.5,
                    if (active) FontWeight.Bold else FontWeight.Medium,
                    lineHeight = 1.1,
                    letterSpacing = -0.1
                ),
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
