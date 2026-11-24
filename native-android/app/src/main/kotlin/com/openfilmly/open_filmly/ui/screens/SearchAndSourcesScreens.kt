package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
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
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyDimens
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography

/**
 * 资源库与媒体源挂载页：SMB、WebDAV、Emby/Jellyfin 与本地目录挂载、扫描与连通性校验。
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
    var newPath by remember { mutableStateOf("Movies") }
    var newUser by remember { mutableStateOf("xiaoyu") }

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
                Text(text = "SOURCES & LIBRARY", color = c.accent, style = FilmlyTypography.micro)
                Spacer(modifier = Modifier.height(2.dp))
                Text(text = "片源挂载与刮削", color = c.inkPrimary, style = FilmlyTypography.screenTitle)
            }
            FilmlyButton(
                text = if (showAddForm) "收起" else "添加源",
                icon = Icons.Rounded.Add,
                variant = FilmlyButtonVariant.SECONDARY,
                onClick = { showAddForm = !showAddForm },
                tag = "sources_add_toggle"
            )
        }

        if (ui.sourceStatusMessage.isNotBlank()) {
            FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
                Text(text = ui.sourceStatusMessage, color = c.accent, style = FilmlyTypography.body)
            }
        }

        if (showAddForm) {
            FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
                Text(text = "新增网络或本地片源", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
                Spacer(modifier = Modifier.height(10.dp))
                FilmlySegmentedControl(
                    options = listOf(
                        ResourceSourceType.SMB to "SMB",
                        ResourceSourceType.WEBDAV to "WebDAV",
                        ResourceSourceType.EMBY to "Emby"
                    ),
                    selected = newType,
                    onSelect = { newType = it }
                )
                Spacer(modifier = Modifier.height(10.dp))
                FilmlyTextField(value = newName, onValueChange = { newName = it }, placeholder = "名称（如：卧室群晖）")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newHost, onValueChange = { newHost = it }, placeholder = "主机地址或 URL（如 192.168.31.252）")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newPath, onValueChange = { newPath = it }, placeholder = "共享目录（如 Movies/4K）")
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyTextField(value = newUser, onValueChange = { newUser = it }, placeholder = "账号")
                Spacer(modifier = Modifier.height(12.dp))
                FilmlyButton(
                    text = "保存并加密存储凭据",
                    onClick = {
                        if (newHost.isNotBlank()) {
                            state.addSource(
                                ResourceSource(
                                    name = newName.ifBlank { "${newType.label} $newHost" },
                                    type = newType,
                                    endpoint = newHost,
                                    port = if (newType == ResourceSourceType.SMB) "445" else "8080",
                                    username = newUser,
                                    path = newPath
                                )
                            )
                            showAddForm = false
                        }
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }

        FilmlySectionHeader(
            title = "已挂载数据源 (${ui.config.resourceSources.size})",
            subtitle = "所有密码均剥离 SQLite 并存入 Android Keystore"
        )

        ui.config.resourceSources.forEach { src ->
            FilmlyCard(modifier = Modifier.fillMaxWidth()) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    FilmlyIconPlate(
                        icon = when (src.type) {
                            ResourceSourceType.SMB -> Icons.Rounded.Dns
                            ResourceSourceType.LOCAL -> Icons.Rounded.Folder
                            else -> Icons.Rounded.CloudQueue
                        }
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(text = src.name, color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                        Spacer(modifier = Modifier.height(2.dp))
                        Text(
                            text = "${src.type.label} · ${src.endpoint}/${src.path}",
                            color = c.inkSecondary,
                            style = FilmlyTypography.caption
                        )
                    }
                    FilmlyStatusBadge(text = if (src.enabled) "已启用" else "已停用", accent = src.enabled)
                }
                Spacer(modifier = Modifier.height(12.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    FilmlyButton(
                        text = "连通测试",
                        variant = FilmlyButtonVariant.SECONDARY,
                        onClick = { state.testSourceConnection(src) },
                        modifier = Modifier.weight(1f)
                    )
                    FilmlyButton(
                        text = "移除",
                        variant = FilmlyButtonVariant.GHOST,
                        onClick = { state.removeSource(src.id) },
                        modifier = Modifier.weight(1f)
                    )
                }
            }
        }

        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            FilmlySectionHeader(
                title = "快速索引与刮削刷新",
                subtitle = "扫描本地及已挂载片源，并同步生成智能合集"
            )
            Spacer(modifier = Modifier.height(12.dp))
            FilmlyButton(
                text = "立即扫描片库并更新片单",
                icon = Icons.Rounded.Refresh,
                onClick = { state.runManualRescanDemo() },
                modifier = Modifier.fillMaxWidth(),
                tag = "sources_rescan_btn"
            )
        }
    }
}

/**
 * 检索与 Ask Filmly 自然语言台词语义搜索页。
 */
@Composable
fun SearchAndAskScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    var mode by remember { mutableStateOf("ask") }
    var askInput by remember { mutableStateOf("良夜 引力方程") }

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
        Column {
            Text(text = "SEARCH & ASK FILMLY", color = c.accent, style = FilmlyTypography.micro)
            Spacer(modifier = Modifier.height(2.dp))
            Text(text = "全库与剧情语义检索", color = c.inkPrimary, style = FilmlyTypography.screenTitle)
        }

        FilmlySegmentedControl(
            options = listOf("ask" to "Ask Filmly 语义问答", "fts" to "片名 FTS 检索"),
            selected = mode,
            onSelect = { mode = it },
            tagPrefix = "search_mode"
        )

        if (mode == "ask") {
            FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilmlyIconPlate(icon = Icons.Rounded.AutoAwesome, size = 32.dp)
                    Column(modifier = Modifier.weight(1f)) {
                        Text(text = "Ask Filmly（按台词、意象找片）", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                        Text(
                            text = if (ui.proState.isUnlocked) "AI Pro 已解锁 · 支持毫秒级台词定位" else "AI Pro 专属权益 · 点击检索可解锁或开启调试开关",
                            color = c.inkSecondary,
                            style = FilmlyTypography.caption
                        )
                    }
                }
                Spacer(modifier = Modifier.height(12.dp))
                FilmlyTextField(
                    value = askInput,
                    onValueChange = { askInput = it },
                    placeholder = "例如：库珀、良夜、工作与私人记忆切割…",
                    leadingIcon = Icons.Rounded.Search,
                    tag = "ask_input_field"
                )
                Spacer(modifier = Modifier.height(10.dp))
                FilmlyButton(
                    text = if (ui.askLoading) "检索推理中…" else "提问 Ask Filmly",
                    icon = Icons.Rounded.AutoAwesome,
                    onClick = { state.askFilmly(askInput) },
                    modifier = Modifier.fillMaxWidth(),
                    tag = "ask_submit_btn"
                )
            }

            ui.askResult?.let { result ->
                FilmlyCard(modifier = Modifier.fillMaxWidth()) {
                    Text(text = "可验证回答", color = c.accent, style = FilmlyTypography.micro)
                    Spacer(modifier = Modifier.height(6.dp))
                    Text(text = result.answer, color = c.inkPrimary, style = FilmlyTypography.body)
                    if (result.citations.isNotEmpty()) {
                        Spacer(modifier = Modifier.height(12.dp))
                        result.citations.forEach { cite ->
                            val tsLabel = cite.timestampMs?.let { PlaybackProgress.formatClock(it) } ?: "片库简介"
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(vertical = 4.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(c.surfaceMuted)
                                    .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                                    .clickable { state.openDetail(cite.mediaId) }
                                    .padding(10.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(text = "《${cite.title}》", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                                    Text(text = cite.excerpt, color = c.inkSecondary, style = FilmlyTypography.caption)
                                }
                                FilmlyStatusBadge(text = tsLabel, accent = true)
                            }
                        }
                    }
                }
            }
        } else {
            FilmlyTextField(
                value = ui.searchQuery,
                onValueChange = { state.updateSearchQuery(it) },
                placeholder = "输入片名、类型或简介关键字（FTS5 索引）",
                leadingIcon = Icons.Rounded.Search,
                tag = "fts_input_field"
            )

            val list = if (ui.searchQuery.isBlank()) ui.allMedia else ui.ftsResults
            list.forEach { m ->
                FilmlyCard(
                    modifier = Modifier.fillMaxWidth(),
                    padding = PaddingValues(14.dp),
                    onClick = { state.openDetail(m.id) }
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(text = m.title, color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                            Text(
                                text = "${m.year} · ${m.genres.joinToString(" / ")}",
                                color = c.inkSecondary,
                                style = FilmlyTypography.caption
                            )
                        }
                        if (!m.rating.isNullOrBlank()) {
                            FilmlyStatusBadge("★ ${m.rating}", accent = true)
                        }
                    }
                }
            }
        }
    }
}
