package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import com.openfilmly.core.models.Episode
import com.openfilmly.core.playback.PlayerFormatting
import com.openfilmly.core.playback.PlayerSmartSkipMarker
import com.openfilmly.open_filmly.ui.design.FilmlyHaptics
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

/**
 * 播放器专用配色常量（1:1 对齐 Flutter `player_page.dart` 与 Swift `PlayerPalette`）。
 */
internal object PlayerPalette {
    val accent = Color(0xFFE89B3C)
    val onAccent = Color(0xFF14110E)
    val accentSoft = Color(0x28E89B3C)
    val card = Color(0xFF111216)
    val drawer = Color(0xE0101218)
    val pill = Color(0x5212141A)
    val pillBorder = Color(0x29FFFFFF)
    val activeBlue = Color(0xFFF3BA6B)
    val hudBlue = Color(0xFFE89B3C)
    val hudAmber = Color(0xFFFBBF24)
    val errorTint = Color(0xFFFCA5A5)

    val white70 = Color.White.copy(alpha = 0.70f)
    val white60 = Color.White.copy(alpha = 0.60f)
    val white54 = Color.White.copy(alpha = 0.54f)
    val white38 = Color.White.copy(alpha = 0.38f)
    val white24 = Color.White.copy(alpha = 0.24f)
    val trackBg = Color.White.copy(alpha = 0.20f)
    val bufferTrack = Color.White.copy(alpha = 0.58f)
    val white14 = Color.White.copy(alpha = 0.14f)
    val white12 = Color.White.copy(alpha = 0.12f)
    val white10 = Color.White.copy(alpha = 0.10f)
    val white08 = Color.White.copy(alpha = 0.08f)
    val white06 = Color.White.copy(alpha = 0.06f)
}

internal fun Modifier.playerGlassBox(
    radius: Dp,
    alpha: Float = 0.80f,
    borderAlpha: Float = 0.14f
): Modifier {
    val shape = RoundedCornerShape(radius)
    return this
        .clip(shape)
        .background(PlayerPalette.card.copy(alpha = alpha), shape)
        .border(1.dp, Color.White.copy(alpha = borderAlpha), shape)
}

/**
 * 播放器自定义进度条：52dp 级大热区、按下即扩大滑块与轨道、高对比三层缓冲轨与悬浮瞄准时间气泡。
 */
@Composable
internal fun PlayerProgressSlider(
    valueMs: Long,
    bufferedMs: Long,
    durationMs: Long,
    onDragBegan: () -> Unit,
    onDragChanged: (Long) -> Unit,
    onDragEnded: (Long) -> Unit,
    modifier: Modifier = Modifier
) {
    val view = LocalView.current
    val density = LocalDensity.current
    val maxMs = if (durationMs > 0L) durationMs.toFloat() else 1f
    val currentRatio = if (durationMs > 0L) (valueMs.toFloat() / maxMs).coerceIn(0f, 1f) else 0f
    val bufferRatio = if (durationMs > 0L) (bufferedMs.toFloat() / maxMs).coerceIn(0f, 1f) else 0f
    var isDragging by remember { mutableStateOf(false) }
    var dragRatio by remember { mutableFloatStateOf(0f) }
    val displayRatio = if (isDragging) dragRatio else currentRatio
    val trackHeightDp by animateDpAsState(targetValue = if (isDragging) 8.dp else 4.dp, animationSpec = tween(140), label = "trackH")
    val thumbRadiusDp by animateDpAsState(targetValue = if (isDragging) 10.dp else 6.5.dp, animationSpec = tween(140), label = "thumbR")

    fun ratioAt(x: Float, width: Float, overlayRadiusPx: Float): Float {
        val usable = (width - overlayRadiusPx * 2f).coerceAtLeast(1f)
        return ((x - overlayRadiusPx) / usable).coerceIn(0f, 1f)
    }

    BoxWithConstraints(
        modifier = modifier
            .height(52.dp)
            .semantics { testTag = "player_progress_slider" }
    ) {
        val widthPx = with(density) { maxWidth.toPx() }
        val overlayPx = with(density) { 15.dp.toPx() }
        val usableWidthPx = (widthPx - overlayPx * 2f).coerceAtLeast(1f)
        val thumbCenterX = overlayPx + usableWidthPx * displayRatio

        Canvas(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(durationMs) {
                    val touchOverlayPx = 15.dp.toPx()
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        down.consume()
                        isDragging = true
                        FilmlyHaptics.lightImpact(view)
                        dragRatio = ratioAt(down.position.x, size.width.toFloat(), touchOverlayPx)
                        onDragBegan()
                        onDragChanged((dragRatio * maxMs).toLong())
                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: event.changes.firstOrNull() ?: break
                            if (!change.pressed) {
                                change.consume()
                                break
                            }
                            if (change.positionChanged()) {
                                change.consume()
                                dragRatio = ratioAt(change.position.x, size.width.toFloat(), touchOverlayPx)
                                onDragChanged((dragRatio * maxMs).toLong())
                            }
                        }
                        val finalTarget = (dragRatio * maxMs).toLong()
                        isDragging = false
                        onDragEnded(finalTarget)
                    }
                }
        ) {
            val canvasOverlayPx = 15.dp.toPx()
            val trackHeightPx = trackHeightDp.toPx()
            val thumbRadiusPx = thumbRadiusDp.toPx()
            val usableWidth = (size.width - canvasOverlayPx * 2f).coerceAtLeast(1f)
            val midY = size.height / 2f
            val top = midY - trackHeightPx / 2f
            val corner = CornerRadius(trackHeightPx / 2f, trackHeightPx / 2f)

            // 未缓冲背景底轨
            drawRoundRect(
                color = PlayerPalette.trackBg,
                topLeft = Offset(canvasOverlayPx, top),
                size = Size(usableWidth, trackHeightPx),
                cornerRadius = corner
            )
            // 二级缓存轨道（高对比浅灰白）
            if (bufferRatio > 0f) {
                drawRoundRect(
                    color = PlayerPalette.bufferTrack,
                    topLeft = Offset(canvasOverlayPx, top),
                    size = Size(usableWidth * bufferRatio, trackHeightPx),
                    cornerRadius = corner
                )
            }
            // 已播暖琥珀轨道
            val activeW = usableWidth * displayRatio
            if (activeW > 0f) {
                drawRoundRect(
                    color = PlayerPalette.accent,
                    topLeft = Offset(canvasOverlayPx, top),
                    size = Size(activeW, trackHeightPx),
                    cornerRadius = corner
                )
            }
            val thumbCenter = Offset(canvasOverlayPx + activeW, midY)
            if (isDragging) {
                drawCircle(
                    color = PlayerPalette.accent.copy(alpha = 0.26f),
                    radius = canvasOverlayPx + 3.dp.toPx(),
                    center = thumbCenter
                )
            }
            drawCircle(
                color = Color.White,
                radius = thumbRadiusPx,
                center = thumbCenter
            )
        }

        if (isDragging) {
            val pillHalfPx = with(density) { 42.dp.toPx() }
            val clampedX = thumbCenterX.coerceIn(pillHalfPx, (widthPx - pillHalfPx).coerceAtLeast(pillHalfPx))
            val bubbleYOffsetPx = with(density) { (-34).dp.roundToPx() }
            Box(
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .offset { IntOffset((clampedX - pillHalfPx).roundToInt(), bubbleYOffsetPx) }
                    .playerGlassBox(radius = 10.dp, alpha = 0.90f, borderAlpha = 0.22f)
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(
                    text = PlayerFormatting.formatDuration((displayRatio * maxMs).toLong()),
                    color = Color.White,
                    style = filmlyTextStyle(12, FontWeight.Bold, tabularFigures = true),
                    maxLines = 1,
                    softWrap = false
                )
            }
        }
    }
}

/** 加载 / 缓冲浮层（居中深色毛玻璃卡片 + 加载环 + 实时速率）。 */
@Composable
internal fun PlayerBufferingOverlay(model: PlayerSessionModel) {
    val rate = model.transferRateLabel
    val label = rate.ifEmpty { "正在加载…" }
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = if (model.opening) 0.52f else 0.22f)),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .playerGlassBox(radius = 18.dp, alpha = 0.72f, borderAlpha = 0.12f)
                .padding(horizontal = 22.dp, vertical = 16.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            CircularProgressIndicator(
                modifier = Modifier.size(34.dp),
                color = Color.White,
                strokeWidth = 2.8.dp,
                trackColor = PlayerPalette.white24
            )
            Spacer(Modifier.height(12.dp))
            Text(
                text = label,
                color = Color.White,
                style = filmlyTextStyle(12.5, FontWeight.SemiBold, tabularFigures = true)
            )
        }
    }
}

/** 居中短时提示胶囊（1 秒自动消失）。 */
@Composable
internal fun PlayerToastOverlay(text: String?) {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        AnimatedVisibility(
            visible = text != null,
            enter = fadeIn(),
            exit = fadeOut()
        ) {
            Box(
                modifier = Modifier
                    .playerGlassBox(radius = 22.dp, alpha = 0.78f, borderAlpha = 0.14f)
                    .padding(horizontal = 18.dp, vertical = 9.dp)
            ) {
                Text(
                    text = text.orEmpty(),
                    color = Color.White,
                    style = filmlyTextStyle(14.5, FontWeight.SemiBold)
                )
            }
        }
    }
}

/** 播放错误居中卡片（「返回」+「重试播放」）。 */
@Composable
internal fun PlayerErrorOverlay(model: PlayerSessionModel) {
    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier
                .padding(horizontal = 28.dp)
                .widthIn(max = 360.dp)
                .playerGlassBox(radius = 20.dp, alpha = 0.84f, borderAlpha = 0.14f)
                .padding(start = 24.dp, top = 22.dp, end = 24.dp, bottom = 18.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Box(
                modifier = Modifier
                    .size(46.dp)
                    .clip(CircleShape)
                    .background(PlayerPalette.white10),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.ErrorOutline,
                    contentDescription = null,
                    tint = PlayerPalette.errorTint,
                    modifier = Modifier.size(26.dp)
                )
            }
            Spacer(Modifier.height(12.dp))
            Text(
                text = model.error ?: "播放出错，请检查网络或片源",
                color = Color.White,
                style = filmlyTextStyle(14.5, FontWeight.Medium, lineHeight = 1.4),
                textAlign = TextAlign.Center,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis
            )
            Spacer(Modifier.height(18.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedButton(
                    onClick = { model.handleBack() },
                    shape = RoundedCornerShape(20.dp),
                    border = androidx.compose.foundation.BorderStroke(1.dp, Color.White.copy(alpha = 0.20f)),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = PlayerPalette.white70),
                    modifier = Modifier.semantics { testTag = "player_error_back_button" }
                ) {
                    Text(text = "返回", style = filmlyTextStyle(14, FontWeight.Medium), maxLines = 1, softWrap = false)
                }
                Box(
                    modifier = Modifier
                        .semantics { testTag = "player_error_retry_button" }
                        .filmlyTapScale(onClick = { model.retry() }, pressedScale = 0.96f)
                        .height(40.dp)
                        .clip(RoundedCornerShape(20.dp))
                        .background(PlayerPalette.accent)
                        .padding(horizontal = 20.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(text = "重试播放", color = PlayerPalette.onAccent, style = filmlyTextStyle(14, FontWeight.SemiBold), maxLines = 1, softWrap = false)
                }
            }
        }
    }
}

/** 右下角可交互浮层：跳过片头/片尾 + 自动连播 5 秒倒计时卡片。 */
@Composable
internal fun PlayerCornerActions(
    model: PlayerSessionModel,
    bottomInset: Dp = 96.dp
) {
    val view = LocalView.current
    val marker = model.activeSkipMarker
    val next = model.nextEpisode
    if (marker == null && !(model.autoNextSeconds > 0 && next != null)) return

    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(end = 20.dp, bottom = bottomInset),
        contentAlignment = Alignment.BottomEnd
    ) {
        Column(
            horizontalAlignment = Alignment.End,
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (marker != null) {
                PlayerSmartSkipButton(
                    marker = marker,
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        model.skipActiveMarker()
                    }
                )
            }
            if (model.autoNextSeconds > 0 && next != null) {
                PlayerAutoNextCard(
                    seconds = model.autoNextSeconds,
                    nextEpisode = next,
                    onCancel = { model.cancelAutoNext() },
                    onPlayNow = { model.playAdjacentEpisode(1) }
                )
            }
        }
    }
}

@Composable
private fun PlayerSmartSkipButton(
    marker: PlayerSmartSkipMarker,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .semantics { testTag = "player_smart_skip_${marker.kind}" }
            .filmlyTapScale(onClick = onClick, pressedScale = 0.96f)
            .playerGlassBox(radius = 22.dp, alpha = 0.80f, borderAlpha = 0.16f)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(
            imageVector = Icons.Rounded.SkipNext,
            contentDescription = null,
            tint = Color.White,
            modifier = Modifier.size(18.dp)
        )
        Text(
            text = marker.label,
            color = Color.White,
            style = filmlyTextStyle(13, FontWeight.SemiBold),
            maxLines = 1,
            softWrap = false
        )
    }
}

@Composable
private fun PlayerAutoNextCard(
    seconds: Int,
    nextEpisode: Episode,
    onCancel: () -> Unit,
    onPlayNow: () -> Unit
) {
    Column(
        modifier = Modifier
            .width(268.dp)
            .playerGlassBox(radius = 16.dp, alpha = 0.83f, borderAlpha = 0.14f)
            .padding(14.dp)
    ) {
        Text(
            text = "${seconds}s 后播放下一集",
            color = PlayerPalette.white70,
            style = filmlyTextStyle(12, FontWeight.Medium)
        )
        Spacer(Modifier.height(5.dp))
        Text(
            text = PlayerFormatting.episodeLabel(nextEpisode),
            color = Color.White,
            style = filmlyTextStyle(14.5, FontWeight.SemiBold),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )
        Spacer(Modifier.height(10.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            TextButton(
                onClick = onCancel,
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
            ) {
                Text(text = "取消", color = PlayerPalette.white70, style = filmlyTextStyle(14, FontWeight.Medium), maxLines = 1, softWrap = false)
            }
            Spacer(Modifier.weight(1f))
            Box(
                modifier = Modifier
                    .filmlyTapScale(onClick = onPlayNow, pressedScale = 0.96f)
                    .height(36.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(PlayerPalette.accent)
                    .padding(horizontal = 14.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(text = "立即播放", color = PlayerPalette.onAccent, style = filmlyTextStyle(14, FontWeight.SemiBold), maxLines = 1, softWrap = false)
            }
        }
    }
}

/** 净化外挂字幕显示名，去除扩展名与多余字幕组括号。 */
internal fun cleanSubtitleDisplayTitle(raw: String): String {
    var name = raw.trim()
    name = name.replace(Regex("""\.(srt|ass|ssa|vtt|sub|smi|idx|lrc)$""", RegexOption.IGNORE_CASE), "")
    name = name.replace(Regex("""\[[^\]]*字幕组[^\]]*\]|【[^】]*字幕[^】]*】"""), "").trim()
    return name.ifEmpty { raw.trim() }
}
