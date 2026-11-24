package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.CloudQueue
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyChip
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyDimens
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import com.openfilmly.open_filmly.ui.design.FilmlyListTile
import com.openfilmly.open_filmly.ui.design.FilmlyPosterImage
import com.openfilmly.open_filmly.ui.design.FilmlySection
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography

/**
 * 资源库页面（1:1 对齐 Flutter `sources_page.dart`）：分组列出本地、快速添加、WebDAV、SMB/NAS、Emby。
 */
@Composable
fun SourcesScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    var showAddForm by remember { mutableStateOf(false) }
    var newType by remember { mutableStateOf(ResourceSourceType.SMB) }
    var newName by remember { mutableStateOf("") }
    var newHost by remember { mutableStateOf("") }
    var newPath by remember { mutableStateOf("wd") }
    var newUser by remember { mutableStateOf("xiaoyu") }
    var newPassword by remember { mutableStateOf("") }

    val webdavSources = ui.config.resourceSources.filter { it.type == ResourceSourceType.WEBDAV }
    val smbSources = ui.config.resourceSources.filter { it.type == ResourceSourceType.SMB }
    val mediaServers = ui.config.resourceSources.filter { it.type == ResourceSourceType.EMBY || it.type == ResourceSourceType.JELLYFIN }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp)
            .padding(top = 12.dp, bottom = FilmlyDimens.dockBottomClearance),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column {
                Text(
                    text = "资源库",
                    color = c.inkPrimary,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = (-0.6).sp
                )
                Text(text = "管理你的本地与网络文件源", color = c.inkMuted, fontSize = 13.sp)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilmlyCircleButton(
                    icon = Icons.Rounded.Refresh,
                    contentDescription = "扫描",
                    tag = "sources_rescan_btn",
                    onClick = { state.runManualRescanDemo() }
                )
                FilmlyCircleButton(
                    icon = Icons.Rounded.Add,
                    contentDescription = "添加来源",
                    tag = "sources_add_toggle",
                    onClick = { showAddForm = !showAddForm }
                )
            }
        }

        if (ui.sourceStatusMessage.isNotBlank()) {
            FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
                Text(text = ui.sourceStatusMessage, color = c.accent, style = FilmlyTypography.body)
            }
        }

        if (showAddForm) {
            FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
                Text(text = "新增网络文件源", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
                Spacer(modifier = Modifier.height(10.dp))
                FilmlySegmentedControl(
                    options = listOf(
                        ResourceSourceType.SMB to "SMB / NAS",
                        ResourceSourceType.WEBDAV to "WebDAV",
                        ResourceSourceType.EMBY to "Emby"
                    ),
                    selected = newType,
                    onSelect = { newType = it }
                )
                Spacer(modifier = Modifier.height(10.dp))
                FilmlyTextField(value = newName, onValueChange = { newName = it }, placeholder = "名称（如：家庭 NAS）")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newHost, onValueChange = { newHost = it }, placeholder = "主机 IP 或 URL（如 192.168.31.252）")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newPath, onValueChange = { newPath = it }, placeholder = "共享目录 / 根路径（如 wd）")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newUser, onValueChange = { newUser = it }, placeholder = "用户名")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newPassword, onValueChange = { newPassword = it }, placeholder = "密码（加密存入 Keystore）")
                Spacer(modifier = Modifier.height(12.dp))
                FilmlyButton(
                    text = "保存并连接",
                    onClick = {
                        if (newHost.isNotBlank()) {
                            state.addSource(
                                ResourceSource(
                                    name = newName.ifBlank { "${newType.label} $newHost" },
                                    type = newType,
                                    endpoint = newHost.trim(),
                                    port = if (newType == ResourceSourceType.SMB) "445" else "8080",
                                    username = newUser.trim(),
                                    password = newPassword,
                                    path = newPath.trim()
                                )
                            )
                            showAddForm = false
                        }
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }

        FilmlySection("本地存储") {
            FilmlyListTile(
                icon = Icons.Rounded.Folder,
                title = "本地下载与挂载目录",
                subtitle = if (ui.config.selectedFolders.isEmpty()) "尚未绑定本地目录" else "已挂载 ${ui.config.selectedFolders.size} 个目录",
                trailingText = "${ui.config.selectedFolders.size}",
                emphasized = true,
                onClick = { state.runManualRescanDemo() }
            )
        }

        if (webdavSources.isEmpty() || smbSources.isEmpty()) {
            FilmlySection("快速添加") {
                if (webdavSources.isEmpty()) {
                    FilmlyListTile(
                        icon = Icons.Rounded.CloudQueue,
                        title = "添加 WebDAV",
                        subtitle = "Alist / 坚果云 / 网盘挂载",
                        showDividerAfter = smbSources.isEmpty(),
                        onClick = {
                            newType = ResourceSourceType.WEBDAV
                            showAddForm = true
                        }
                    )
                }
                if (smbSources.isEmpty()) {
                    FilmlyListTile(
                        icon = Icons.Rounded.Dns,
                        title = "添加 SMB / NAS",
                        subtitle = "极空间 / 群晖 / 飞牛 / 树莓派共享",
                        emphasized = true,
                        onClick = {
                            newType = ResourceSourceType.SMB
                            showAddForm = true
                        }
                    )
                }
            }
        }

        if (webdavSources.isNotEmpty()) {
            SourceSectionGroup(title = "WebDAV", sources = webdavSources, icon = Icons.Rounded.CloudQueue, state = state)
        }

        if (smbSources.isNotEmpty()) {
            SourceSectionGroup(title = "SMB / NAS", sources = smbSources, icon = Icons.Rounded.Dns, state = state)
        }

        if (mediaServers.isNotEmpty()) {
            SourceSectionGroup(title = "媒体服务器", sources = mediaServers, icon = Icons.Rounded.LiveTv, state = state)
        }

        FilmlyButton(
            text = "+ 添加新文件源",
            variant = FilmlyButtonVariant.SECONDARY,
            onClick = { showAddForm = true },
            modifier = Modifier.fillMaxWidth()
        )
    }
}

@Composable
private fun SourceSectionGroup(
    title: String,
    sources: List<ResourceSource>,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    state: AppState
) {
    FilmlySection(title) {
        sources.forEachIndexed { idx, src ->
            FilmlyListTile(
                icon = icon,
                title = src.name,
                subtitle = "${src.endpoint}/${src.path}",
                trailingText = if (src.enabled) "测试" else "停用",
                emphasized = true,
                showDividerAfter = idx < sources.lastIndex,
                onClick = { state.testSourceConnection(src) }
            )
        }
    }
}

/**
 * 搜索页面（1:1 对齐 Flutter `search_page.dart`）：`搜索` + 输入框 + 快速探索 + 内联 Ask Filmly + 最近入库。
 */
@Composable
fun SearchAndAskScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    var askInput by remember { mutableStateOf("良夜 引力方程") }
    var showAskBox by remember { mutableStateOf(true) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp)
            .padding(top = 12.dp, bottom = FilmlyDimens.dockBottomClearance),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Text(
            text = "搜索",
            color = c.inkPrimary,
            fontSize = 30.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-0.6).sp
        )

        FilmlyTextField(
            value = ui.searchQuery,
            onValueChange = { state.updateSearchQuery(it) },
            placeholder = "搜索电影、剧集、台词或年份…",
            leadingIcon = Icons.Rounded.Search,
            tag = "fts_input_field"
        )

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            FilmlyChip("电影", icon = Icons.Rounded.Movie) {
                state.selectShelf(LibraryShelf.MOVIE)
                state.selectTab(FilmlyDockTab.HOME)
            }
            FilmlyChip("电视剧", icon = Icons.Rounded.LiveTv) {
                state.selectShelf(LibraryShelf.TV)
                state.selectTab(FilmlyDockTab.HOME)
            }
            FilmlyChip("动漫", icon = Icons.Rounded.AutoAwesome) {
                state.selectShelf(LibraryShelf.ANIME)
                state.selectTab(FilmlyDockTab.HOME)
            }
            FilmlyChip("纪录片", icon = Icons.Rounded.Public) {
                state.selectShelf(LibraryShelf.DOCUMENTARY)
                state.selectTab(FilmlyDockTab.HOME)
            }
            FilmlyChip("问 Filmly", icon = Icons.Rounded.AutoAwesome, selected = showAskBox) {
                showAskBox = !showAskBox
            }
        }

        if (showAskBox) {
            FilmlyCard(modifier = Modifier.fillMaxWidth()) {
                Text(text = "问 Filmly · 语义剧情与台词检索", color = c.inkPrimary, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                Spacer(modifier = Modifier.height(10.dp))
                FilmlyTextField(
                    value = askInput,
                    onValueChange = { askInput = it },
                    placeholder = "描述一段台词或画面…",
                    leadingIcon = Icons.Rounded.AutoAwesome,
                    tag = "ask_input_field"
                )
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyButton(
                    text = if (ui.askLoading) "检索中…" else "提问 Ask Filmly",
                    icon = Icons.Rounded.AutoAwesome,
                    onClick = { state.askFilmly(askInput) },
                    modifier = Modifier.fillMaxWidth(),
                    tag = "ask_submit_btn"
                )
                ui.askResult?.let { result ->
                    Spacer(modifier = Modifier.height(10.dp))
                    Text(text = result.answer, color = c.inkSecondary, style = FilmlyTypography.body)
                    result.citations.forEach { cite ->
                        val tsLabel = cite.timestampMs?.let { PlaybackProgress.formatClock(it) } ?: "片库简介"
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(top = 6.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .background(c.surfaceMuted)
                                .border(0.8.dp, c.hairline, RoundedCornerShape(10.dp))
                                .clickable { state.openDetail(cite.mediaId) }
                                .padding(10.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(text = "《${cite.title}》", color = c.inkPrimary, fontSize = 13.5.sp, fontWeight = FontWeight.SemiBold)
                                Text(text = cite.excerpt, color = c.inkSecondary, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                            FilmlyStatusBadge(text = tsLabel, accent = true)
                        }
                    }
                }
            }
        }

        if (ui.searchQuery.isBlank()) {
            val recent = ui.allMedia.take(9)
            if (recent.isNotEmpty()) {
                Text(text = "最近入库", color = c.inkPrimary, fontSize = 16.sp, fontWeight = FontWeight.Bold)
                recent.chunked(3).forEach { row ->
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        row.forEach { m ->
                            MediaPosterTile(
                                media = m,
                                state = state,
                                tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                                modifier = Modifier.weight(1f)
                            )
                        }
                        repeat(3 - row.size) { Spacer(modifier = Modifier.weight(1f)) }
                    }
                }
            }
        } else {
            Text(text = "匹配结果 (${ui.ftsResults.size})", color = c.inkMuted, style = FilmlyTypography.caption)
            FilmlySection {
                ui.ftsResults.forEachIndexed { idx, m ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { state.openDetail(m.id) }
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        FilmlyPosterImage(
                            title = m.title,
                            posterUrl = m.posterPath,
                            tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                            cornerRadius = 8.dp,
                            imageCache = state.imageCache,
                            compact = true,
                            modifier = Modifier
                                .width(44.dp)
                                .height(64.dp)
                        )
                        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            Text(text = m.title, color = c.inkPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                                FilmlyStatusBadge(LibraryShelfClassifier.classify(m).label)
                                if (m.year.isNotBlank()) Text(text = m.year, color = c.inkMuted, fontSize = 12.sp)
                                if (!m.rating.isNullOrBlank()) {
                                    Icon(Icons.Rounded.Star, contentDescription = null, tint = Color(0xFFE89B3C), modifier = Modifier.size(11.dp))
                                    Text(text = m.rating!!, color = c.inkSecondary, fontSize = 11.5.sp)
                                }
                            }
                        }
                    }
                    if (idx < ui.ftsResults.lastIndex) {
                        HorizontalDivider(thickness = 0.6.dp, color = c.hairline, modifier = Modifier.padding(start = 70.dp))
                    }
                }
            }
        }
    }
}
