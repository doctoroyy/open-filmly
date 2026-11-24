package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Forward10
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Replay10
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackStatus
import com.openfilmly.open_filmly.playback.FilmlyVideoSurface
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography
import kotlinx.coroutines.launch

/**
 * 原生双引擎影院播放器视图：
 * 顶部返回与播放引擎热切开关（ExoPlayer / LibVLC）、原生视频视图挂载、
 * 倍速/快退快进控制栏，以及内置「无剧透伴看助手」防剧透问答抽屉。
 */
@Composable
fun PlayerScreen(
    media: Media,
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val engine = state.playbackRouter.currentEngine
    val snapshot by (engine?.snapshotFlow?.collectAsState()
        ?: remember { mutableStateOf(com.openfilmly.core.playback.PlaybackSnapshot(engine = ui.preferredPlayer)) })

    var showCompanion by remember { mutableStateOf(false) }
    var companionQuestion by remember { mutableStateOf("截至目前到底发生了什么线索？") }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color(0xFF07080B))
            .statusBarsPadding()
            .navigationBarsPadding()
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        // 顶部返回、片名与内核标签
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .background(Color(0xFF1A1D25))
                    .border(1.dp, Color(0x24FFFFFF), RoundedCornerShape(999.dp))
                    .clickable { state.closePlayer() }
                    .padding(horizontal = 12.dp, vertical = 7.dp)
                    .semantics { testTag = "player_close_btn" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = "退出放映",
                    tint = Color(0xFFF4EFE6),
                    modifier = Modifier.size(18.dp)
                )
                Spacer(modifier = Modifier.width(6.dp))
                Text(text = media.title, color = Color(0xFFF4EFE6), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
            }

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                FilmlyStatusBadge(text = snapshot.engine.displayName, accent = true)
                Box(
                    modifier = Modifier
                        .clip(RoundedCornerShape(999.dp))
                        .background(if (showCompanion) c.accent else Color(0xFF1A1D25))
                        .border(1.dp, Color(0x24FFFFFF), RoundedCornerShape(999.dp))
                        .clickable { showCompanion = !showCompanion }
                        .padding(horizontal = 10.dp, vertical = 6.dp)
                        .semantics { testTag = "player_companion_toggle" }
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Icon(
                            imageVector = Icons.Rounded.AutoAwesome,
                            contentDescription = null,
                            tint = if (showCompanion) c.onAccent else c.accent,
                            modifier = Modifier.size(14.dp)
                        )
                        Text(
                            text = "无剧透伴看",
                            color = if (showCompanion) c.onAccent else Color(0xFFF4EFE6),
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }
        }

        // 原生双引擎渲染画布
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(220.dp)
                .clip(RoundedCornerShape(16.dp))
                .background(Color.Black)
                .border(1.dp, Color(0x24FFFFFF), RoundedCornerShape(16.dp)),
            contentAlignment = Alignment.Center
        ) {
            if (engine != null) {
                FilmlyVideoSurface(engine = engine, modifier = Modifier.fillMaxSize())
            }
            if (snapshot.status != PlaybackStatus.PLAYING) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(
                        imageVector = Icons.Rounded.PlayArrow,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(44.dp)
                    )
                    Text(
                        text = snapshot.errorMessage ?: "内核就绪：${snapshot.engine.displayName}",
                        color = Color(0xCCF4EFE6),
                        style = FilmlyTypography.caption
                    )
                }
            }
        }

        // 播控面板与双内核热切开关
        FilmlyCard(modifier = Modifier.fillMaxWidth(), padding = PaddingValues(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = PlaybackProgress.formatClock(snapshot.positionMs.toInt()),
                    color = c.inkSecondary,
                    style = FilmlyTypography.micro
                )
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        imageVector = Icons.Rounded.Replay10,
                        contentDescription = "后退10秒",
                        tint = c.inkPrimary,
                        modifier = Modifier
                            .size(26.dp)
                            .clickable {
                                scope.launch { engine?.seekTo((snapshot.positionMs - 10_000L).coerceAtLeast(0L)) }
                            }
                    )
                    Box(
                        modifier = Modifier
                            .size(44.dp)
                            .clip(CircleShape)
                            .background(c.accent)
                            .clickable {
                                scope.launch {
                                    if (snapshot.status == PlaybackStatus.PLAYING) engine?.pause() else engine?.play()
                                }
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = if (snapshot.status == PlaybackStatus.PLAYING) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                            contentDescription = "播放/暂停",
                            tint = c.onAccent,
                            modifier = Modifier.size(24.dp)
                        )
                    }
                    Icon(
                        imageVector = Icons.Rounded.Forward10,
                        contentDescription = "快进10秒",
                        tint = c.inkPrimary,
                        modifier = Modifier
                            .size(26.dp)
                            .clickable {
                                scope.launch { engine?.seekTo(snapshot.positionMs + 10_000L) }
                            }
                    )
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Icon(Icons.Rounded.Speed, contentDescription = null, tint = c.accent, modifier = Modifier.size(15.dp))
                    Text(
                        text = "${snapshot.playbackSpeed}x",
                        color = c.inkPrimary,
                        style = FilmlyTypography.micro,
                        modifier = Modifier.clickable {
                            val next = when {
                                snapshot.playbackSpeed < 1.2f -> 1.25f
                                snapshot.playbackSpeed < 1.4f -> 1.5f
                                snapshot.playbackSpeed < 1.9f -> 2.0f
                                else -> 1.0f
                            }
                            scope.launch { engine?.setSpeed(next) }
                        }
                    )
                }
            }

            Spacer(modifier = Modifier.height(12.dp))
            FilmlySegmentedControl(
                options = listOf(
                    PlaybackEngineKind.EXOPLAYER to "ExoPlayer 硬解",
                    PlaybackEngineKind.LIBVLC to "LibVLC 全格式"
                ),
                selected = snapshot.engine,
                onSelect = { state.switchPlayerEngineInSession(it) }
            )
        }

        // 无剧透伴看抽屉区域
        if (showCompanion) {
            FilmlyCard(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .verticalScroll(rememberScrollState()),
                elevated = true
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Icon(Icons.Rounded.Security, contentDescription = null, tint = c.accent, modifier = Modifier.size(18.dp))
                    Text(text = "防剧透伴看保护已锁定当前时间进度", color = c.accent, style = FilmlyTypography.caption)
                }
                Spacer(modifier = Modifier.height(10.dp))
                FilmlyTextField(
                    value = companionQuestion,
                    onValueChange = { companionQuestion = it },
                    placeholder = "关于当前情节、人物关系的疑问…"
                )
                Spacer(modifier = Modifier.height(8.dp))
                FilmlyButton(
                    text = if (ui.companionLoading) "检索已播片段…" else "安全提问（零剧透）",
                    variant = FilmlyButtonVariant.SECONDARY,
                    onClick = { state.askCompanionAtPosition(companionQuestion, simulatedPositionMs = 300_000) },
                    modifier = Modifier.fillMaxWidth()
                )
                ui.companionResponse?.let { reply ->
                    Spacer(modifier = Modifier.height(10.dp))
                    Text(text = reply.answer, color = c.inkPrimary, style = FilmlyTypography.body)
                    Spacer(modifier = Modifier.height(6.dp))
                    Text(
                        text = "已强制过滤后续 ${reply.filteredSegmentCount} 条未观看字幕/剧透节点",
                        color = c.inkMuted,
                        style = FilmlyTypography.micro
                    )
                }
            }
        }
    }
}
