package com.openfilmly.desktop.ui

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Audiotrack
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.FullscreenExit
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Subtitles
import androidx.compose.material.icons.rounded.VolumeOff
import androidx.compose.material.icons.rounded.VolumeUp
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.ui.Alignment
import androidx.compose.ui.BiasAlignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.playback.PlaybackStatus
import com.openfilmly.core.playback.PlayerFormatting
import com.openfilmly.desktop.platform.DesktopWindowChrome
import com.openfilmly.desktop.state.DesktopAppState
import com.openfilmly.desktop.state.DesktopPlaybackSession
import com.openfilmly.desktop.state.DesktopUiState
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private object DesktopPlayerColors {
    val accent = Color(0xFFE89B3C)
    val bg = Color(0xFF0A0B0E)
    val pill = Color(0x6612141A)
    val pillBorder = Color(0x2EFFFFFF)
    val drawer = Color(0xE8101218)
}

/**
 * Windows / 桌面端独立播放窗口视图（暖琥珀主题 + LGPL LibVLC JNA 帧渲染）。
 */
@Composable
fun DesktopPlayerOverlay(
    state: DesktopAppState,
    ui: DesktopUiState,
    session: DesktopPlaybackSession,
    isFullScreen: Boolean = false,
    onToggleFullScreen: () -> Unit = {},
    onExitFullScreen: () -> Unit = {},
    alwaysOnTop: Boolean = false,
    onToggleAlwaysOnTop: () -> Unit = {}
) {
    val snap by state.player.snapshotFlow.collectAsState()
    val frame by state.player.frameBitmap.collectAsState()
    val scope = rememberCoroutineScope()
    var activeDrawer by remember { mutableStateOf<String?>(null) }
    var controlsVisible by remember { mutableStateOf(true) }
    var lastInteractionMs by remember { mutableLongStateOf(System.currentTimeMillis()) }
    val cleanTitle = TitleCleanup.cleanDisplayTitle(session.displayTitle)

    fun wakeControls() {
        controlsVisible = true
        lastInteractionMs = System.currentTimeMillis()
    }

    LaunchedEffect(controlsVisible, lastInteractionMs, snap.isPlaying, activeDrawer, snap.errorMessage) {
        if (controlsVisible && snap.isPlaying && activeDrawer == null && snap.errorMessage == null) {
            delay(3000L)
            if (System.currentTimeMillis() - lastInteractionMs >= 2900L) {
                controlsVisible = false
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(DesktopPlayerColors.bg)
            .pointerInput(Unit) {
                awaitPointerEventScope {
                    while (true) {
                        awaitPointerEvent()
                        wakeControls()
                    }
                }
            }
            .pointerInput(Unit) {
                detectTapGestures(
                    onTap = {
                        if (activeDrawer != null) {
                            activeDrawer = null
                        } else {
                            controlsVisible = !controlsVisible
                            if (controlsVisible) lastInteractionMs = System.currentTimeMillis()
                        }
                    },
                    onDoubleTap = { onToggleFullScreen() }
                )
            }
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                wakeControls()
                when (event.key) {
                    Key.Escape -> {
                        when {
                            activeDrawer != null -> activeDrawer = null
                            isFullScreen -> onExitFullScreen()
                            else -> state.closePlayer()
                        }
                        true
                    }
                    Key.Spacebar -> {
                        scope.launch {
                            if (snap.isPlaying) state.player.pause() else state.player.play()
                        }
                        true
                    }
                    Key.DirectionLeft -> {
                        scope.launch { state.player.seekTo((snap.positionMs - 10_000L).coerceAtLeast(0L)) }
                        true
                    }
                    Key.DirectionRight -> {
                        scope.launch { state.player.seekTo(snap.positionMs + 10_000L) }
                        true
                    }
                    Key.F, Key.F11 -> {
                        onToggleFullScreen()
                        true
                    }
                    else -> false
                }
            }
    ) {
        // 视频画面渲染层或降级占位提示
        val bitmap = frame
        if (bitmap != null) {
            Image(
                bitmap = bitmap,
                contentDescription = cleanTitle,
                contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize()
            )
        } else {
            Column(
                modifier = Modifier.align(Alignment.Center).padding(32.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                Text(cleanTitle, color = Color.White, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(10.dp))
                val msg = snap.errorMessage
                    ?: if (!state.player.availability.available) state.player.availability.message
                    else "正在缓冲媒体流…"
                Text(msg, color = Color.White.copy(alpha = 0.7f), fontSize = 13.sp)
            }
        }

        // 上下渐隐控制层
        AnimatedVisibility(
            visible = controlsVisible || !snap.isPlaying || activeDrawer != null || snap.errorMessage != null,
            enter = fadeIn(),
            exit = fadeOut(),
            modifier = Modifier.fillMaxSize()
        ) {
        Column(modifier = Modifier.fillMaxSize()) {
            // 50dp 顶栏：磨砂返回胶囊 + 净化片名 + 置顶 + 全屏快捷键
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.65f), Color.Transparent)))
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier
                        .height(30.dp)
                        .clip(CircleShape)
                        .background(DesktopPlayerColors.pill, CircleShape)
                        .border(0.7.dp, DesktopPlayerColors.pillBorder, CircleShape)
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { state.closePlayer() }
                        .padding(horizontal = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "关闭", tint = Color.White, modifier = Modifier.size(14.dp))
                    Text("返回", color = Color.White, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false)
                }
                Spacer(Modifier.width(12.dp))
                Text(
                    text = cleanTitle,
                    color = Color.White,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Box(
                    modifier = Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .background(if (alwaysOnTop) DesktopPlayerColors.accent.copy(alpha = 0.25f) else DesktopPlayerColors.pill, CircleShape)
                        .border(0.7.dp, if (alwaysOnTop) DesktopPlayerColors.accent else DesktopPlayerColors.pillBorder, CircleShape)
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { onToggleAlwaysOnTop() },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        Icons.Rounded.PushPin,
                        contentDescription = if (alwaysOnTop) "取消置顶" else "窗口置顶",
                        tint = if (alwaysOnTop) DesktopPlayerColors.accent else Color.White,
                        modifier = Modifier.size(15.dp)
                    )
                }
                Spacer(Modifier.width(8.dp))
                Box(
                    modifier = Modifier
                        .size(30.dp)
                        .clip(CircleShape)
                        .background(DesktopPlayerColors.pill, CircleShape)
                        .border(0.7.dp, DesktopPlayerColors.pillBorder, CircleShape)
                        .pointerHoverIcon(PointerIcon.Hand)
                        .clickable { onToggleFullScreen() },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        if (isFullScreen) Icons.Rounded.FullscreenExit else Icons.Rounded.Fullscreen,
                        contentDescription = if (isFullScreen) "退出全屏" else "全屏",
                        tint = if (isFullScreen) DesktopPlayerColors.accent else Color.White,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }

            Spacer(Modifier.weight(1f))

            // 底栏控制条（暖琥珀主色）
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.78f))))
                    .padding(horizontal = 18.dp, vertical = 14.dp)
            ) {
                val effectiveDurationMs = if (snap.durationMs > 0L) snap.durationMs else session.knownDurationMs
                val totalMs = effectiveDurationMs.coerceAtLeast(1L).toFloat()
                val curMs = snap.positionMs.coerceIn(0L, effectiveDurationMs.coerceAtLeast(0L)).toFloat()
                val bufMs = snap.bufferMs.coerceIn(0L, effectiveDurationMs.coerceAtLeast(0L)).toFloat()
                val fraction = (curMs / totalMs).coerceIn(0f, 1f)
                val bufferFraction = (bufMs / totalMs).coerceIn(0f, 1f)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        PlayerFormatting.formatDuration(snap.positionMs),
                        color = Color.White,
                        fontSize = 12.sp,
                        maxLines = 1,
                        softWrap = false
                    )
                    BoxWithConstraints(
                        modifier = Modifier
                            .weight(1f)
                            .padding(horizontal = 12.dp)
                            .height(36.dp)
                            .pointerHoverIcon(PointerIcon.Hand)
                            .pointerInput(totalMs) {
                                detectTapGestures { offset ->
                                    val ratio = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                    scope.launch { state.player.seekTo((ratio * totalMs).toLong()) }
                                }
                            },
                        contentAlignment = Alignment.CenterStart
                    ) {
                        // 三层高对比进度条：未缓冲底轨 / 已缓冲轨 / 暖琥珀已播轨 + 圆形拖动点
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(4.dp)
                                .clip(CircleShape)
                                .background(Color.White.copy(alpha = 0.20f))
                        ) {
                            if (bufferFraction > 0f) {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth(bufferFraction)
                                        .height(4.dp)
                                        .clip(CircleShape)
                                        .background(Color.White.copy(alpha = 0.58f))
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(fraction)
                                    .height(4.dp)
                                    .clip(CircleShape)
                                    .background(DesktopPlayerColors.accent)
                            )
                        }
                        Box(
                            modifier = Modifier
                                .align(BiasAlignment((fraction * 2f - 1f).coerceIn(-1f, 1f), 0f))
                                .size(12.dp)
                                .clip(CircleShape)
                                .background(Color.White)
                                .border(1.5.dp, DesktopPlayerColors.accent, CircleShape)
                        )
                    }
                    Text(
                        PlayerFormatting.formatDuration(effectiveDurationMs),
                        color = Color.White.copy(alpha = 0.72f),
                        fontSize = 12.sp,
                        maxLines = 1,
                        softWrap = false
                    )
                }
                Spacer(Modifier.height(6.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        modifier = Modifier
                            .size(38.dp)
                            .clip(CircleShape)
                            .background(DesktopPlayerColors.pill, CircleShape)
                            .border(0.7.dp, DesktopPlayerColors.pillBorder, CircleShape)
                            .pointerHoverIcon(PointerIcon.Hand)
                            .clickable {
                                scope.launch {
                                    if (snap.status == PlaybackStatus.PLAYING) state.player.pause() else state.player.play()
                                }
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            if (snap.status == PlaybackStatus.PLAYING) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                            contentDescription = "播放/暂停",
                            tint = Color.White,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                    Box(
                        modifier = Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .pointerHoverIcon(PointerIcon.Hand)
                            .clickable {
                                scope.launch { state.player.setVolume(if (snap.volume > 0) 0 else 100) }
                            },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            if (snap.volume == 0) Icons.Rounded.VolumeOff else Icons.Rounded.VolumeUp,
                            contentDescription = "静音",
                            tint = Color.White,
                            modifier = Modifier.size(18.dp)
                        )
                    }
                    Spacer(Modifier.weight(1f))
                    PlayerCapsuleChip(Icons.Rounded.Speed, "${snap.playbackSpeed}x") {
                        val speeds = listOf(1.0f, 1.25f, 1.5f, 2.0f)
                        val next = speeds[(speeds.indexOf(snap.playbackSpeed) + 1) % speeds.size]
                        scope.launch { state.player.setSpeed(next) }
                    }
                    Spacer(Modifier.width(8.dp))
                    PlayerCapsuleChip(Icons.Rounded.Audiotrack, "音轨") {
                        activeDrawer = if (activeDrawer == "audio") null else "audio"
                    }
                    Spacer(Modifier.width(8.dp))
                    PlayerCapsuleChip(Icons.Rounded.Subtitles, "字幕") {
                        activeDrawer = if (activeDrawer == "sub") null else "sub"
                    }
                }
            }
        }
        }

        // 右侧磨砂音轨 / 字幕抽屉
        if (activeDrawer != null) {
            Column(
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .padding(end = 16.dp)
                    .size(width = 280.dp, height = 380.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(DesktopPlayerColors.drawer, RoundedCornerShape(16.dp))
                    .border(0.7.dp, DesktopPlayerColors.pillBorder, RoundedCornerShape(16.dp))
                    .padding(16.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = if (activeDrawer == "audio") "音轨选择" else "字幕选择",
                        color = Color.White,
                        fontSize = 14.5.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.weight(1f)
                    )
                    Icon(
                        Icons.Rounded.Close,
                        contentDescription = "关闭",
                        tint = Color.White.copy(alpha = 0.7f),
                        modifier = Modifier.size(18.dp).clickable { activeDrawer = null }
                    )
                }
                Spacer(Modifier.height(12.dp))
                Column(modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    val tracks = if (activeDrawer == "audio") snap.audioTracks else snap.subtitleTracks
                    if (tracks.isEmpty()) {
                        Text("暂无可用轨道", color = Color.White.copy(alpha = 0.6f), fontSize = 12.5.sp)
                    } else {
                        tracks.forEach { t ->
                            val cleanTrack = t.title.replace(Regex("""\.(srt|ass|ssa|vtt|sub)$""", RegexOption.IGNORE_CASE), "")
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(if (t.selected) DesktopPlayerColors.accent.copy(alpha = 0.22f) else Color.White.copy(alpha = 0.06f))
                                    .clickable {
                                        scope.launch {
                                            if (activeDrawer == "audio") state.player.selectAudioTrack(t.id)
                                            else state.player.selectSubtitleTrack(t.id)
                                        }
                                    }
                                    .padding(horizontal = 10.dp, vertical = 8.dp)
                            ) {
                                Text(cleanTrack, color = if (t.selected) DesktopPlayerColors.accent else Color.White, fontSize = 12.5.sp)
                            }
                        }
                    }
                }
                if (activeDrawer == "sub") {
                    Spacer(Modifier.height(8.dp))
                    DesktopButton("加载外挂字幕 (.srt/.ass)", style = DesktopButtonStyle.PRIMARY, modifier = Modifier.fillMaxWidth()) {
                        DesktopWindowChrome.pickSubtitleFile()?.let { file ->
                            scope.launch { state.player.addExternalSubtitle(file.absolutePath, file.name) }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlayerCapsuleChip(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .height(30.dp)
            .clip(CircleShape)
            .background(DesktopPlayerColors.pill, CircleShape)
            .border(0.7.dp, DesktopPlayerColors.pillBorder, CircleShape)
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable(onClick = onClick)
            .padding(horizontal = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(14.dp))
        Text(label, color = Color.White, fontSize = 12.sp, fontWeight = FontWeight.Medium, maxLines = 1, softWrap = false)
    }
}
