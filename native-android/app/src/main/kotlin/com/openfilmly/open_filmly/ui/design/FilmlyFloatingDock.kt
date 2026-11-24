package com.openfilmly.open_filmly.ui.design

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PlayCircle
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * 底部胶囊悬浮导航目标（1:1 对齐 Flutter / iOS：媒体库、资源、搜索、我的）。
 */
enum class FilmlyDockTab(
    val id: String,
    val label: String,
    val icon: ImageVector
) {
    HOME("home", "媒体库", Icons.Rounded.PlayCircle),
    SOURCES("sources", "资源", Icons.Rounded.Folder),
    SEARCH("search", "搜索", Icons.Rounded.Search),
    ME("me", "我的", Icons.Rounded.Person)
}

/**
 * 定制悬浮胶囊导航坞站（Floating Capsule Dock，62dp 高，31dp 圆角）。
 */
@Composable
fun FilmlyFloatingDock(
    selectedTab: FilmlyDockTab,
    onSelectTab: (FilmlyDockTab) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    Box(
        modifier = modifier
            .fillMaxWidth()
            .navigationBarsPadding()
            .padding(horizontal = 20.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(62.dp)
                .shadow(
                    elevation = 18.dp,
                    shape = RoundedCornerShape(31.dp),
                    ambientColor = Color.Black.copy(alpha = 0.45f),
                    spotColor = Color.Black.copy(alpha = 0.45f)
                )
                .clip(RoundedCornerShape(31.dp))
                .background(c.dockBackground)
                .border(0.8.dp, c.dockBorder, RoundedCornerShape(31.dp))
                .padding(horizontal = 6.dp, vertical = 6.dp)
                .semantics { testTag = "floating_dock" },
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyDockTab.entries.forEach { tab ->
                val selected = tab == selectedTab
                val pillBg by animateColorAsState(
                    targetValue = if (selected) c.accent.copy(alpha = 0.18f) else Color.Transparent,
                    label = "dockBg"
                )
                val fgColor by animateColorAsState(
                    targetValue = if (selected) c.accent else c.dockInactiveInk,
                    label = "dockFg"
                )

                Column(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(25.dp))
                        .background(pillBg)
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null
                        ) { onSelectTab(tab) }
                        .padding(vertical = 5.dp)
                        .semantics { testTag = "dock_${tab.id}" },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    Icon(
                        imageVector = tab.icon,
                        contentDescription = tab.label,
                        tint = fgColor,
                        modifier = Modifier.size(19.dp)
                    )
                    Spacer(modifier = Modifier.height(2.dp))
                    Text(
                        text = tab.label,
                        color = fgColor,
                        fontSize = 10.5.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                        maxLines = 1
                    )
                }
            }
        }
    }
}
