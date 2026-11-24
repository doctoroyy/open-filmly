package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.HighQuality
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Palette
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.SmartToy
import androidx.compose.material.icons.rounded.Star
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
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.OverlayRoute
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyDimens
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlySwitch
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography
import kotlinx.coroutines.launch

/**
 * 「我的」私人映象空间与智能统计中心。
 */
@Composable
fun MeHubScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val favCount = ui.allMedia.count { it.isFavorite }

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
                Text(text = "PERSONAL ARCHIVE", color = c.accent, style = FilmlyTypography.micro)
                Spacer(modifier = Modifier.height(2.dp))
                Text(text = "我的映象档案馆", color = c.inkPrimary, style = FilmlyTypography.screenTitle)
            }
            FilmlyButton(
                text = "系统设置",
                icon = Icons.Rounded.Settings,
                variant = FilmlyButtonVariant.SECONDARY,
                onClick = { state.openOverlay(OverlayRoute.CONFIG) },
                tag = "me_config_btn"
            )
        }

        // AI Pro 状态主卡片
        FilmlyCard(
            modifier = Modifier.fillMaxWidth(),
            elevated = true,
            onClick = { state.openOverlay(OverlayRoute.PAYWALL) }
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.AutoAwesome, size = 44.dp)
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = if (ui.proState.isUnlocked) "Open Filmly AI Pro 已激活" else "解锁 Open Filmly AI Pro",
                        color = c.inkPrimary,
                        style = FilmlyTypography.sectionHeading
                    )
                    Spacer(modifier = Modifier.height(2.dp))
                    Text(
                        text = ui.proState.accessSource.label,
                        color = c.inkSecondary,
                        style = FilmlyTypography.caption
                    )
                }
                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = null, tint = c.inkMuted)
            }
        }

        // 数据统计网格
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            StatTile("片库总计", "${ui.allMedia.size}", Modifier.weight(1f))
            StatTile("我的珍藏", "$favCount", Modifier.weight(1f))
            StatTile("台词索引", "${ui.intelCounts.transcriptCount}", Modifier.weight(1f))
            StatTile("智能片单", "${ui.intelCounts.smartCollectionCount}", Modifier.weight(1f))
        }

        // 智能工具入口清单
        FilmlySectionHeader(title = "智能助手与配置", subtitle = "所有本地模型配置与记忆可一键掌控")

        FilmlyCard(
            modifier = Modifier
                .fillMaxWidth()
                .semantics { testTag = "me_agent_row" },
            padding = PaddingValues(14.dp),
            onClick = {
                state.openAgentUnchecked()
            }
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.SmartToy)
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "媒体库 Agent 管家", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(text = "支持 /audit 体检、/collections 策展与快照回滚", color = c.inkSecondary, style = FilmlyTypography.caption)
                }
                FilmlyStatusBadge(text = "/audit", accent = true)
            }
        }

        FilmlyCard(
            modifier = Modifier
                .fillMaxWidth()
                .semantics { testTag = "me_ai_providers_row" },
            padding = PaddingValues(14.dp),
            onClick = { state.openOverlay(OverlayRoute.AI_PROVIDER_SETTINGS) }
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.Key)
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "多大模型供应商配置", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(text = "11 家云端与本地模型当前激活：${ui.config.effectiveLlmSettings.activeProviderId}", color = c.inkSecondary, style = FilmlyTypography.caption)
                }
                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, contentDescription = null, tint = c.inkMuted)
            }
        }

        FilmlyCard(
            modifier = Modifier.fillMaxWidth(),
            padding = PaddingValues(14.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.Star, accentTinted = false)
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "个人观影记忆轨迹", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(text = "累计 ${ui.intelCounts.watchEventCount} 条交互与断点足迹", color = c.inkSecondary, style = FilmlyTypography.caption)
                }
                FilmlyButton(
                    text = "清空",
                    icon = Icons.Rounded.DeleteOutline,
                    variant = FilmlyButtonVariant.DESTRUCTIVE,
                    onClick = { state.clearWatchMemory() }
                )
            }
        }
    }
}

@Composable
private fun StatTile(
    label: String,
    value: String,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    FilmlyCard(modifier = modifier, padding = PaddingValues(vertical = 12.dp, horizontal = 8.dp)) {
        Column(modifier = Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(text = value, color = c.accent, fontSize = 20.sp, fontWeight = FontWeight.Bold)
            Spacer(modifier = Modifier.height(3.dp))
            Text(text = label, color = c.inkSecondary, style = FilmlyTypography.caption, maxLines = 1)
        }
    }
}

/**
 * 系统偏好配置中心（包含双主题即时切换、默认解码内核切换、TMDB Key 配置、AI 多服务商及 Pro 会员中心）。
 */
@Composable
fun ConfigScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    var tmdbInput by remember(ui.config.tmdbApiKey) { mutableStateOf(ui.config.tmdbApiKey) }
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
        // 顶栏
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .background(c.surface, androidx.compose.foundation.shape.RoundedCornerShape(999.dp))
                    .clickable { state.closeOverlay() }
                    .padding(horizontal = 12.dp, vertical = 7.dp)
                    .semantics { testTag = "config_back_btn" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回", tint = c.inkPrimary, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(5.dp))
                Text(text = "返回", color = c.inkPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }
            Text(text = "系统偏好设置", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
            Spacer(modifier = Modifier.width(56.dp))
        }

        // 外观双主题切换卡
        FilmlyCard(modifier = Modifier.fillMaxWidth(), elevated = true) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.Palette)
                Column {
                    Text(text = "映象主题美学", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(text = "暗影银幕 Dark 与纸本暖阳 Light 一键切换", color = c.inkSecondary, style = FilmlyTypography.caption)
                }
            }
            Spacer(modifier = Modifier.height(12.dp))
            FilmlySegmentedControl(
                options = listOf("dark" to "暗夜剧院", "light" to "纸本暖阳"),
                selected = ui.themeMode,
                onSelect = { state.setThemeMode(it) },
                tagPrefix = "theme_segment"
            )
        }

        // 默认播放解码器
        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FilmlyIconPlate(icon = Icons.Rounded.HighQuality)
                Column {
                    Text(text = "双核播放引擎", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(text = "ASS 特效字幕 / ISO 镜像自动优先路由 LibVLC", color = c.inkSecondary, style = FilmlyTypography.caption)
                }
            }
            Spacer(modifier = Modifier.height(12.dp))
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

        // AI 功能入口
        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            FilmlySectionHeader(title = "AI 智能引擎", subtitle = "完全支持自备 API Key 或切换本地离线向量")
            Spacer(modifier = Modifier.height(12.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                FilmlyButton(
                    text = "11 家大模型设置",
                    variant = FilmlyButtonVariant.SECONDARY,
                    onClick = { state.openOverlay(OverlayRoute.AI_PROVIDER_SETTINGS) },
                    modifier = Modifier.weight(1f),
                    tag = "config_open_ai_settings"
                )
                FilmlyButton(
                    text = "AI Pro 权益与调试",
                    onClick = { state.openOverlay(OverlayRoute.PAYWALL) },
                    modifier = Modifier.weight(1f),
                    tag = "config_open_paywall"
                )
            }
        }

        // 刮削与扫描偏好
        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(text = "启动时自动增量扫描", color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                    Text(text = "后台对比文件路径哈希与更新状态", color = c.inkSecondary, style = FilmlyTypography.caption)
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
            Spacer(modifier = Modifier.height(12.dp))
            FilmlyTextField(
                value = tmdbInput,
                onValueChange = { tmdbInput = it },
                placeholder = "TMDB API Key（可选，留空仍保留本地整理能力）"
            )
            Spacer(modifier = Modifier.height(8.dp))
            FilmlyButton(
                text = "保存 TMDB 凭据",
                variant = FilmlyButtonVariant.GHOST,
                onClick = {
                    scope.launch {
                        state.configRepository.saveConfig(ui.config.copy(tmdbApiKey = tmdbInput))
                        state.refreshState()
                    }
                },
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}
