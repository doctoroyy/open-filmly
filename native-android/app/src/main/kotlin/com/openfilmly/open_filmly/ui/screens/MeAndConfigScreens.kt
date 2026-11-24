package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SmartToy
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.OverlayRoute
import com.openfilmly.open_filmly.ui.design.FilmlyBrandIcon
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyDimens
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import com.openfilmly.open_filmly.ui.design.FilmlyListTile
import com.openfilmly.open_filmly.ui.design.FilmlySection
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlySwitch
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography
import kotlinx.coroutines.launch

/**
 * 「我的」个人中心（1:1 对齐 Flutter `me_page.dart`）：品牌统计卡片 + 影音与智能 + 浏览分类 + 应用。
 */
@Composable
fun MeHubScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val movieCount = ui.allMedia.count { LibraryShelfClassifier.classify(it) == LibraryShelf.MOVIE }
    val tvCount = ui.allMedia.count { LibraryShelfClassifier.classify(it) == LibraryShelf.TV }
    val favCount = ui.allMedia.count { it.isFavorite }
    val srcCount = ui.config.resourceSources.size + ui.config.selectedFolders.size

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
        Text(
            text = "我的",
            color = c.inkPrimary,
            fontSize = 30.sp,
            fontWeight = FontWeight.Bold,
            letterSpacing = (-0.6).sp
        )

        // 品牌统计卡
        FilmlyCard(modifier = Modifier.fillMaxWidth(), padding = PaddingValues(18.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilmlyBrandIcon(size = 46.dp)
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "Open Filmly", color = c.inkPrimary, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                    Text(text = "私人智能影音库 · 无广告纯净观影", color = c.inkMuted, fontSize = 12.sp)
                }
                if (ui.proState.isUnlocked) {
                    FilmlyStatusBadge("PRO", accent = true)
                }
            }
            Spacer(modifier = Modifier.height(14.dp))
            HorizontalDivider(thickness = 0.6.dp, color = c.hairline)
            Spacer(modifier = Modifier.height(12.dp))
            Row(modifier = Modifier.fillMaxWidth()) {
                StatCell("电影", "$movieCount", Modifier.weight(1f)) {
                    state.selectShelf(LibraryShelf.MOVIE)
                    state.selectTab(FilmlyDockTab.HOME)
                }
                StatCell("剧集", "$tvCount", Modifier.weight(1f)) {
                    state.selectShelf(LibraryShelf.TV)
                    state.selectTab(FilmlyDockTab.HOME)
                }
                StatCell("收藏", "$favCount", Modifier.weight(1f)) {
                    state.selectTab(FilmlyDockTab.HOME)
                }
                StatCell("文件源", "$srcCount", Modifier.weight(1f)) {
                    state.selectTab(FilmlyDockTab.SOURCES)
                }
            }
        }

        // 影音与智能
        FilmlySection("影音与智能") {
            FilmlyListTile(
                icon = Icons.Rounded.Favorite,
                title = "收藏",
                trailingText = if (favCount > 0) "$favCount" else null,
                showDividerAfter = true,
                onClick = { state.selectTab(FilmlyDockTab.HOME) }
            )
            FilmlyListTile(
                icon = Icons.Rounded.SmartToy,
                title = "Filmly Agent",
                subtitle = "全能片库管家 · 批处理与回滚",
                badgeText = "PRO",
                emphasized = true,
                showDividerAfter = true,
                tag = "me_agent_row",
                onClick = { state.openAgentUnchecked() }
            )
            FilmlyListTile(
                icon = Icons.Rounded.Key,
                title = "AI 服务配置",
                subtitle = "11 家大模型预设：${ui.config.effectiveLlmSettings.activeProviderId}",
                tag = "me_ai_providers_row",
                onClick = { state.openOverlay(OverlayRoute.AI_PROVIDER_SETTINGS) }
            )
        }

        // 浏览分类
        FilmlySection("浏览分类") {
            val shelves = listOf(
                Triple(LibraryShelf.ANIME, "动漫", Icons.Rounded.AutoAwesome),
                Triple(LibraryShelf.VARIETY, "综艺", Icons.Rounded.MusicNote),
                Triple(LibraryShelf.CONCERT, "演唱会", Icons.Rounded.LiveTv),
                Triple(LibraryShelf.DOCUMENTARY, "纪录片", Icons.Rounded.Public),
                Triple(LibraryShelf.OTHER, "其他", Icons.Rounded.Movie)
            )
            shelves.forEachIndexed { idx, (shelf, label, icon) ->
                val cnt = ui.allMedia.count { LibraryShelfClassifier.classify(it) == shelf }
                FilmlyListTile(
                    icon = icon,
                    title = label,
                    trailingText = if (cnt > 0) "$cnt" else null,
                    showDividerAfter = idx < shelves.lastIndex,
                    onClick = {
                        state.selectShelf(shelf)
                        state.selectTab(FilmlyDockTab.HOME)
                    }
                )
            }
        }

        // 应用
        FilmlySection("应用") {
            FilmlyListTile(
                icon = Icons.Rounded.Settings,
                title = "设置",
                subtitle = "外观主题、解码内核、TMDB 与 SMB 默认连接",
                tag = "me_config_btn",
                onClick = { state.openOverlay(OverlayRoute.CONFIG) }
            )
        }
    }
}

@Composable
private fun StatCell(
    label: String,
    value: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = modifier
            .clickable(onClick = onClick)
            .padding(vertical = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(text = value, color = c.inkPrimary, fontSize = 19.sp, fontWeight = FontWeight.Bold)
        Spacer(modifier = Modifier.height(2.dp))
        Text(text = label, color = c.inkMuted, fontSize = 11.5.sp)
    }
}

/**
 * 系统设置页面（1:1 对齐 Flutter `config_page.dart` 分组样式）。
 */
@Composable
fun ConfigScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    var tmdbInput by remember(ui.config.tmdbApiKey) { mutableStateOf(ui.config.tmdbApiKey) }
    var smbHostInput by remember(ui.config.smbHost) { mutableStateOf(ui.config.smbHost) }
    var smbShareInput by remember(ui.config.smbShare) { mutableStateOf(ui.config.smbShare) }
    var smbUserInput by remember(ui.config.smbUsername) { mutableStateOf(ui.config.smbUsername) }
    var autoScan by remember(ui.config.autoScanOnStartup) { mutableStateOf(ui.config.autoScanOnStartup) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .navigationBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .background(c.surface, RoundedCornerShape(999.dp))
                    .clickable { state.closeOverlay() }
                    .padding(horizontal = 12.dp, vertical = 7.dp)
                    .semantics { testTag = "config_back_btn" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回", tint = c.inkPrimary, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(5.dp))
                Text(text = "返回", color = c.inkPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }
            Text(text = "设置", color = c.inkPrimary, fontSize = 17.sp, fontWeight = FontWeight.Bold)
            Spacer(modifier = Modifier.width(56.dp))
        }

        FilmlySection("外观主题") {
            Box(modifier = Modifier.padding(14.dp)) {
                FilmlySegmentedControl(
                    options = listOf("dark" to "暗夜影院", "light" to "暖纸浅色"),
                    selected = ui.themeMode,
                    onSelect = { state.setThemeMode(it) },
                    tagPrefix = "theme_segment"
                )
            }
        }

        FilmlySection("播放解码与媒体库") {
            Box(modifier = Modifier.padding(14.dp)) {
                FilmlySegmentedControl(
                    options = listOf(
                        PlaybackEngineKind.EXOPLAYER to "ExoPlayer 硬解",
                        PlaybackEngineKind.LIBVLC to "LibVLC 全格式"
                    ),
                    selected = ui.preferredPlayer,
                    onSelect = { state.setPreferredPlayer(it) },
                    tagPrefix = "player_segment"
                )
            }
            HorizontalDivider(thickness = 0.6.dp, color = c.hairline)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(14.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "启动时自动扫描目录", color = c.inkPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.Medium)
                    Text(text = "自动发现新增影片与外挂字幕", color = c.inkSecondary, fontSize = 12.sp)
                }
                FilmlySwitch(
                    checked = autoScan,
                    onCheckedChange = {
                        autoScan = it
                        scope.launch {
                            state.configRepository.saveConfig(ui.config.copy(autoScanOnStartup = it))
                            state.refreshState()
                        }
                    }
                )
            }
        }

        FilmlySection("AI 服务与权益") {
            FilmlyListTile(
                icon = Icons.Rounded.AutoAwesome,
                title = "AI 服务",
                subtitle = "11 家大模型预设与自定义端点",
                emphasized = true,
                showDividerAfter = true,
                tag = "config_open_ai_settings",
                onClick = { state.openOverlay(OverlayRoute.AI_PROVIDER_SETTINGS) }
            )
            FilmlyListTile(
                icon = Icons.Rounded.Key,
                title = "Open Filmly AI Pro",
                subtitle = if (ui.proState.isUnlocked) "已解锁" else "一次买断终身解锁",
                badgeText = if (ui.proState.isUnlocked) "PRO" else null,
                emphasized = true,
                tag = "config_open_paywall",
                onClick = { state.openOverlay(OverlayRoute.PAYWALL) }
            )
        }

        FilmlySection("元数据与默认 SMB 连接") {
            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                FilmlyTextField(
                    value = tmdbInput,
                    onValueChange = { tmdbInput = it },
                    placeholder = "TMDB API Key"
                )
                FilmlyTextField(
                    value = smbHostInput,
                    onValueChange = { smbHostInput = it },
                    placeholder = "默认 SMB 主机 IP（如 192.168.31.252）"
                )
                FilmlyTextField(
                    value = smbShareInput,
                    onValueChange = { smbShareInput = it },
                    placeholder = "默认共享名（如 wd）"
                )
                FilmlyTextField(
                    value = smbUserInput,
                    onValueChange = { smbUserInput = it },
                    placeholder = "SMB 用户名（如 xiaoyu）"
                )
                FilmlyButton(
                    text = "保存设置",
                    variant = FilmlyButtonVariant.PRIMARY,
                    onClick = {
                        scope.launch {
                            state.configRepository.saveConfig(
                                ui.config.copy(
                                    tmdbApiKey = tmdbInput.trim(),
                                    smbHost = smbHostInput.trim(),
                                    smbShare = smbShareInput.trim(),
                                    smbUsername = smbUserInput.trim()
                                )
                            )
                            state.refreshState()
                        }
                    },
                    modifier = Modifier.fillMaxWidth()
                )
            }
        }
    }
}
