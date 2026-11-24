package com.openfilmly.open_filmly.ui.design

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.FolderCopy
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.Person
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
 * 底部胶囊悬浮导航坞站目标枚举（彻底替代原生 Android BottomNavigationBar）。
 */
enum class FilmlyDockTab(
    val id: String,
    val label: String,
    val icon: ImageVector
) {
    HOME("home", "首页", Icons.Rounded.Home),
    SOURCES("sources", "资源库", Icons.Rounded.FolderCopy),
    SEARCH("search", "检索", Icons.Rounded.Search),
    ME("me", "我的", Icons.Rounded.Person)
}

/**
 * 定制悬浮胶囊导航坞站（Floating Capsule Dock）。
 * 支持 cinemaDark（深空黑曜石）与 editorialLight（浓缩咖啡黑金高亮）。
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
            .padding(horizontal = 20.dp, vertical = 12.dp),
        contentAlignment = Alignment.Center
    ) {
        Row(
            modifier = Modifier
                .shadow(
                    elevation = 18.dp,
                    shape = RoundedCornerShape(999.dp),
                    ambientColor = Color.Black.copy(alpha = 0.45f),
                    spotColor = Color.Black.copy(alpha = 0.45f)
                )
                .clip(RoundedCornerShape(999.dp))
                .background(c.dockBackground)
                .border(1.dp, c.dockBorder, RoundedCornerShape(999.dp))
                .padding(horizontal = 8.dp, vertical = 6.dp)
                .semantics { testTag = "floating_dock" },
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyDockTab.entries.forEach { tab ->
                val selected = tab == selectedTab
                val bgColor by animateColorAsState(
                    targetValue = if (selected) c.accent else Color.Transparent,
                    label = "dockBg"
                )
                val contentColor by animateColorAsState(
                    targetValue = if (selected) c.onAccent else c.dockInactiveInk,
                    label = "dockFg"
                )

                Row(
                    modifier = Modifier
                        .clip(RoundedCornerShape(999.dp))
                        .background(bgColor)
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null
                        ) { onSelectTab(tab) }
                        .padding(
                            horizontal = if (selected) 16.dp else 13.dp,
                            vertical = 9.dp
                        )
                        .height(22.dp)
                        .semantics { testTag = "dock_${tab.id}" },
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = tab.icon,
                        contentDescription = tab.label,
                        tint = contentColor,
                        modifier = Modifier.size(18.dp)
                    )
                    if (selected) {
                        Spacer(modifier = Modifier.width(6.dp))
                        Text(
                            text = tab.label,
                            color = contentColor,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1
                        )
                    }
                }
            }
        }
    }
}
