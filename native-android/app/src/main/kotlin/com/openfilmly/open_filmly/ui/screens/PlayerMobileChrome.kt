package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.PlaylistPlay
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.BrightnessHigh
import androidx.compose.material.icons.rounded.BrightnessLow
import androidx.compose.material.icons.rounded.BrightnessMedium
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.FastForward
import androidx.compose.material.icons.rounded.FastRewind
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.Fullscreen
import androidx.compose.material.icons.rounded.FullscreenExit
import androidx.compose.material.icons.rounded.GraphicEq
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.LockOpen
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material.icons.rounded.Speed
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Subtitles
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.VolumeDown
import androidx.compose.material.icons.rounded.VolumeOff
import androidx.compose.material.icons.rounded.VolumeUp
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.Episode
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlayerFormatting
import com.openfilmly.open_filmly.ui.design.FilmlyEaseOutCubic
import com.openfilmly.open_filmly.ui.design.FilmlyHaptics
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.FilmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 移动端播放器控制层（1:1 对齐 Flutter `_mobileChrome` / Swift `PlayerMobileChrome`）：
 * 统一手势层（单击显隐、三区双击、水平 Seek、左亮度/右音量竖滑、锁屏防误触）、
 * 顶底渐变与控制栏、左侧锁屏键、右侧毛玻璃抽屉（选集 / 倍速 / 音轨 / 字幕）及双内核热切。
 */
@Composable
internal fun PlayerMobileChrome(
    model: PlayerSessionModel,
    isPhone: Boolean = false,
    isPortraitInline: Boolean = false,
    onToggleFullscreen: () -> Unit = {},
    onRequestSubtitleImport: () -> Unit
) {
    val view = LocalView.current

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val fullWidthDp = maxWidth
        val drawerWidth = min(352f, max(272f, fullWidthDp.value * 0.44f)).dp

        val chromeAlpha by animateFloatAsState(
            targetValue = if (model.controlsVisible && !model.screenLocked) 1f else 0f,
            animationSpec = tween(220),
            label = "chromeAlpha"
        )
        val lockAlpha by animateFloatAsState(
            targetValue = if (model.controlsVisible) 1f else 0f,
            animationSpec = tween(220),
            label = "lockAlpha"
        )

        // 1. 顶底渐变暗角
        if (chromeAlpha > 0.01f) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .alpha(chromeAlpha)
                    .background(
                        Brush.verticalGradient(
                            0.0f to Color.Black.copy(alpha = 0.62f),
                            0.26f to Color.Transparent,
                            0.64f to Color.Transparent,
                            1.0f to Color.Black.copy(alpha = 0.78f)
                        )
                    )
            )
        }

        // 2. 统一手势层
        PlayerMobileGestureLayer(
            model = model,
            onDoubleTapHaptic = { kind ->
                when (kind) {
                    1 -> FilmlyHaptics.lightImpact(view)
                    2 -> FilmlyHaptics.selectionClick(view)
                }
            }
        )

        // 3. 加载 / 缓冲浮层
        if (model.showsBufferingOverlay) {
            PlayerBufferingOverlay(model)
        }

        // 4. 左右双击快退 / 快进涟漪提示
        if (model.doubleTapHint != PlayerDoubleTapHint.NONE) {
            val isBackward = model.doubleTapHint == PlayerDoubleTapHint.BACKWARD
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(horizontal = 48.dp),
                contentAlignment = if (isBackward) Alignment.CenterStart else Alignment.CenterEnd
            ) {
                PlayerDoubleTapHintPill(
                    isBackward = isBackward,
                    seconds = model.doubleTapAccumSeconds
                )
            }
        }

        // 5. 水平拖动居中 Seek HUD
        val dragTarget = model.dragSeekTargetMs
        val dragOrigin = model.dragSeekOriginMs
        if (dragTarget != null && dragOrigin != null) {
            PlayerSeekHud(
                targetMs = dragTarget,
                originMs = dragOrigin,
                durationMs = model.durationMs
            )
        }

        // 6. 垂直拖动居中亮度 / 音量 HUD
        if (model.verticalHudVisible && model.verticalGestureMode != PlayerVerticalGestureMode.NONE) {
            PlayerVerticalHud(
                isBrightness = model.verticalGestureMode == PlayerVerticalGestureMode.BRIGHTNESS,
                brightness = model.screenBrightness,
                volume = model.volume
            )
        }

        // 7. 左侧锁屏按钮（横屏或平板显示；竖屏 16:9 保持干净不遮挡画面）
        if (!isPortraitInline && !model.anySidePanelOpen && lockAlpha > 0.01f) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .windowInsetsPadding(WindowInsets.displayCutout)
                    .padding(start = 14.dp)
                    .alpha(lockAlpha),
                contentAlignment = Alignment.CenterStart
            ) {
                PlayerLockButton(
                    locked = model.screenLocked,
                    onClick = {
                        if (model.controlsVisible) {
                            FilmlyHaptics.selectionClick(view)
                            model.toggleScreenLock()
                        }
                    }
                )
            }
        }

        // 8. 控制层（竖屏仅在 16:9 画面上保留简洁居中播控与单行时间轴；横屏展示完整顶底栏）
        if (!model.screenLocked && (isPortraitInline || !model.anySidePanelOpen) && chromeAlpha > 0.01f) {
            if (isPortraitInline) {
                PlayerPortraitVideoControls(
                    model = model,
                    alpha = chromeAlpha,
                    onToggleFullscreen = onToggleFullscreen
                )
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .alpha(chromeAlpha)
                        .windowInsetsPadding(
                            WindowInsets.displayCutout
                                .union(WindowInsets.statusBars)
                                .union(WindowInsets.navigationBars)
                        )
                ) {
                    PlayerMobileTopBar(
                        model = model,
                        isPhoneLandscapeFullscreen = isPhone,
                        onExitFullscreen = onToggleFullscreen
                    )
                    Spacer(Modifier.weight(1f))
                    PlayerMobileBottomBar(
                        model = model,
                        isPhone = isPhone,
                        isPortraitInline = false,
                        onToggleFullscreen = onToggleFullscreen
                    )
                }
            }
        }

        // 9. 中央短时 Toast
        PlayerToastOverlay(model.toast)

        // 10. 右下角交互浮层（跳过片头片尾 / 自动连播）
        if (!model.screenLocked) {
            PlayerCornerActions(model, bottomInset = if (isPortraitInline) 64.dp else 96.dp)
        }

        // 11. 错误提示卡片
        if (model.error != null) {
            PlayerErrorOverlay(model)
        }

        // 12. 横屏时右侧抽屉暗色蒙层与毛玻璃抽屉（竖屏下改用下方信息区面板）
        if (!isPortraitInline && model.anySidePanelOpen) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.28f))
                    .semantics { testTag = "player_mobile_drawer_scrim" }
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null
                    ) { model.closeAllSidePanels() }
            )
        }

        // 13. 右侧毛玻璃抽屉：选集 / 倍速 / 音轨 / 字幕（仅横屏或平板）
        if (!isPortraitInline) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.CenterEnd) {
            PlayerRightDrawerSlide(
                visible = model.sidePanel == PlayerSidePanel.EPISODES && model.episodes.isNotEmpty(),
                width = drawerWidth,
                tag = "player_mobile_episode_drawer"
            ) {
                PlayerMobileEpisodeDrawerContent(model)
            }
            PlayerRightDrawerSlide(
                visible = model.sidePanel == PlayerSidePanel.SPEED,
                width = min(drawerWidth.value, 286f).dp,
                tag = "player_mobile_speed_drawer"
            ) {
                PlayerMobileSpeedDrawerContent(model)
            }
            PlayerRightDrawerSlide(
                visible = model.sidePanel == PlayerSidePanel.AUDIO,
                width = drawerWidth,
                tag = "player_mobile_audio_drawer"
            ) {
                PlayerMobileAudioDrawerContent(model)
            }
            PlayerRightDrawerSlide(
                visible = model.sidePanel == PlayerSidePanel.SUBTITLE,
                width = drawerWidth,
                tag = "player_mobile_subtitle_drawer"
            ) {
                PlayerMobileSubtitleDrawerContent(model, onRequestSubtitleImport)
            }
            }
        }
    }
}

// ───────────────────────────── 统一手势层 ─────────────────────────────

@Composable
private fun PlayerMobileGestureLayer(
    model: PlayerSessionModel,
    onDoubleTapHaptic: (Int) -> Unit
) {
    val blocked = model.gesturesBlocked
    Box(
        modifier = Modifier
            .fillMaxSize()
            .semantics { testTag = "player_mobile_gesture_layer" }
            .pointerInput(blocked) {
                detectTapGestures(
                    onTap = { model.surfaceTapped() },
                    onDoubleTap = { offset ->
                        if (!blocked) {
                            val haptic = model.handleMobileDoubleTap(offset.x, size.width.toFloat())
                            if (haptic > 0) onDoubleTapHaptic(haptic)
                        }
                    }
                )
            }
            .pointerInput(blocked) {
                if (blocked) return@pointerInput
                val touchSlopPx = 18.dp.toPx()
                awaitEachGesture {
                    val down = awaitFirstDown(requireUnconsumed = false)
                    var totalDx = 0f
                    var totalDy = 0f
                    var axisLocked = 0 // 0=未定, 1=水平seek, 2=垂直亮度/音量
                    try {
                        while (true) {
                            val event = awaitPointerEvent()
                            val change = event.changes.firstOrNull { it.id == down.id } ?: break
                            if (!change.pressed) {
                                if (axisLocked == 1) model.horizontalDragEnded()
                                else if (axisLocked == 2) model.verticalDragEnded()
                                break
                            }
                            if (event.changes.count { it.pressed } > 1) {
                                if (axisLocked == 1) model.horizontalDragCancelled()
                                else if (axisLocked == 2) model.verticalDragEnded()
                                break
                            }
                            val delta = change.positionChange()
                            if (delta == androidx.compose.ui.geometry.Offset.Zero) continue
                            totalDx += delta.x
                            totalDy += delta.y

                            if (axisLocked == 0) {
                                if (abs(totalDx) >= touchSlopPx || abs(totalDy) >= touchSlopPx) {
                                    if (abs(totalDx) >= abs(totalDy)) {
                                        axisLocked = 1
                                        model.horizontalDragBegan()
                                        model.horizontalDragChanged(totalDx, size.width.toFloat())
                                    } else {
                                        axisLocked = 2
                                        model.verticalDragBegan(down.position.x < size.width * 0.5f)
                                        model.verticalDragChanged(totalDy, size.height.toFloat())
                                    }
                                    change.consume()
                                }
                            } else if (axisLocked == 1) {
                                change.consume()
                                model.horizontalDragChanged(delta.x, size.width.toFloat())
                            } else {
                                change.consume()
                                model.verticalDragChanged(delta.y, size.height.toFloat())
                            }
                        }
                    } catch (_: Exception) {
                        if (axisLocked == 1) model.horizontalDragCancelled()
                        else if (axisLocked == 2) model.verticalDragEnded()
                    }
                }
            }
    )
}

// ───────────────────────────── HUD 浮层 ─────────────────────────────

@Composable
private fun PlayerDoubleTapHintPill(isBackward: Boolean, seconds: Int) {
    Row(
        modifier = Modifier
            .semantics {
                testTag = if (isBackward) "player_double_tap_backward_hint" else "player_double_tap_forward_hint"
            }
            .playerGlassBox(radius = 28.dp, alpha = 0.76f, borderAlpha = 0.16f)
            .padding(horizontal = 18.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        if (isBackward) {
            Icon(Icons.Rounded.FastRewind, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
        }
        Text(
            text = if (isBackward) "快退 ${seconds}s" else "快进 ${seconds}s",
            color = Color.White,
            style = filmlyTextStyle(13.5, FontWeight.Bold, tabularFigures = true)
        )
        if (!isBackward) {
            Icon(Icons.Rounded.FastForward, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
        }
    }
}

@Composable
private fun PlayerSeekHud(targetMs: Long, originMs: Long, durationMs: Long) {
    val diffSec = ((targetMs - originMs) / 1000L).toInt()
    val sign = if (diffSec >= 0) "+" else ""
    val progress = if (durationMs > 0L) (targetMs.toFloat() / durationMs.toFloat()).coerceIn(0f, 1f) else 0f

    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(
            modifier = Modifier
                .semantics { testTag = "player_seek_hud" }
                .width(224.dp)
                .playerGlassBox(radius = 16.dp, alpha = 0.80f, borderAlpha = 0.14f)
                .padding(start = 18.dp, top = 13.dp, end = 18.dp, bottom = 14.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(
                    imageVector = if (diffSec >= 0) Icons.Rounded.FastForward else Icons.Rounded.FastRewind,
                    contentDescription = null,
                    tint = PlayerPalette.hudBlue,
                    modifier = Modifier.size(18.dp)
                )
                Text(
                    text = "$sign${diffSec}s",
                    color = PlayerPalette.hudBlue,
                    style = filmlyTextStyle(13, FontWeight.Bold, tabularFigures = true),
                    maxLines = 1,
                    softWrap = false
                )
            }
            Spacer(Modifier.height(4.dp))
            Text(
                text = "${PlayerFormatting.formatDuration(targetMs)} / ${PlayerFormatting.formatDuration(durationMs)}",
                color = Color.White,
                style = filmlyTextStyle(15, FontWeight.Bold, tabularFigures = true),
                maxLines = 1,
                softWrap = false
            )
            Spacer(Modifier.height(10.dp))
            LinearProgressIndicator(
                progress = { progress },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(3.5.dp)
                    .clip(RoundedCornerShape(3.dp)),
                color = PlayerPalette.hudBlue,
                trackColor = PlayerPalette.white24
            )
        }
    }
}

@Composable
private fun PlayerVerticalHud(isBrightness: Boolean, brightness: Float, volume: Float) {
    val normalized = if (isBrightness) brightness.coerceIn(0f, 1f) else (volume / 100f).coerceIn(0f, 1f)
    val percent = (normalized * 100f).roundToInt()
    val icon: ImageVector = if (isBrightness) {
        when {
            normalized < 0.34f -> Icons.Rounded.BrightnessLow
            normalized < 0.68f -> Icons.Rounded.BrightnessMedium
            else -> Icons.Rounded.BrightnessHigh
        }
    } else {
        when {
            percent == 0 -> Icons.Rounded.VolumeOff
            percent < 50 -> Icons.Rounded.VolumeDown
            else -> Icons.Rounded.VolumeUp
        }
    }
    val barColor = if (isBrightness) PlayerPalette.hudAmber else PlayerPalette.hudBlue

    Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Row(
            modifier = Modifier
                .semantics { testTag = if (isBrightness) "player_brightness_hud" else "player_volume_hud" }
                .width(208.dp)
                .playerGlassBox(radius = 16.dp, alpha = 0.80f, borderAlpha = 0.14f)
                .padding(horizontal = 16.dp, vertical = 13.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(imageVector = icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            LinearProgressIndicator(
                progress = { normalized },
                modifier = Modifier
                    .weight(1f)
                    .height(4.dp)
                    .clip(RoundedCornerShape(3.dp)),
                color = barColor,
                trackColor = PlayerPalette.white24
            )
            Spacer(Modifier.width(10.dp))
            Text(
                text = "$percent%",
                color = Color.White,
                style = filmlyTextStyle(12.5, FontWeight.Bold, tabularFigures = true),
                textAlign = TextAlign.End,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.widthIn(min = 46.dp)
            )
        }
    }
}

// ───────────────────────────── 锁屏 & 顶底栏 ─────────────────────────────

@Composable
private fun PlayerLockButton(locked: Boolean, onClick: () -> Unit) {
    val bg = if (locked) PlayerPalette.accent.copy(alpha = 0.84f) else PlayerPalette.card.copy(alpha = 0.65f)
    Box(
        modifier = Modifier
            .semantics { testTag = "player_lock_button" }
            .filmlyShadow(listOf(FilmlyShadow(Color.Black.copy(alpha = 0.28f), 10.dp, offsetY = 2.dp)), CircleShape)
            .size(42.dp)
            .clip(CircleShape)
            .background(bg)
            .border(1.dp, Color.White.copy(alpha = 0.22f), CircleShape)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = onClick
            ),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = if (locked) Icons.Rounded.Lock else Icons.Rounded.LockOpen,
            contentDescription = if (locked) "解锁屏幕" else "锁定屏幕",
            tint = Color.White,
            modifier = Modifier.size(19.dp)
        )
    }
}

@Composable
private fun PlayerMobileTopBar(
    model: PlayerSessionModel,
    isPhoneLandscapeFullscreen: Boolean = false,
    onExitFullscreen: () -> Unit = {}
) {
    val rateLabel = if (model.isNetworkSource) model.transferRateLabel else ""
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = { model.showControls() }
            )
            .padding(start = 12.dp, top = 8.dp, end = 12.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        PlayerBarIconButton(
            icon = Icons.AutoMirrored.Rounded.ArrowBack,
            contentDescription = if (isPhoneLandscapeFullscreen) "退出全屏" else "返回",
            iconSize = 18.dp,
            touchSize = 44.dp,
            pillSize = 38.dp,
            tag = "player_close_btn",
            onClick = {
                if (isPhoneLandscapeFullscreen) onExitFullscreen()
                else model.handleBack()
            }
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = TitleCleanup.cleanDisplayTitle(model.title),
            color = Color.White,
            style = filmlyTextStyle(16.5, FontWeight.SemiBold, letterSpacing = -0.2),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        if (rateLabel.isNotEmpty()) {
            Spacer(Modifier.width(8.dp))
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(12.dp))
                    .background(PlayerPalette.white14)
                    .border(1.dp, PlayerPalette.white12, RoundedCornerShape(12.dp))
                    .padding(horizontal = 9.dp, vertical = 4.dp)
            ) {
                Text(
                    text = rateLabel,
                    color = Color.White,
                    style = filmlyTextStyle(11.5, FontWeight.SemiBold, tabularFigures = true)
                )
            }
        }
        if (model.hasPrevEpisode) {
            PlayerBarIconButton(
                icon = Icons.Rounded.SkipPrevious,
                contentDescription = "上一集",
                iconSize = 24.dp,
                tag = "player_prev_episode",
                onClick = { model.playAdjacentEpisode(-1) }
            )
        }
        if (model.hasNextEpisode) {
            PlayerBarIconButton(
                icon = Icons.Rounded.SkipNext,
                contentDescription = "下一集",
                iconSize = 24.dp,
                tag = "player_next_episode",
                onClick = { model.playAdjacentEpisode(1) }
            )
        }
    }
}

@Composable
private fun PlayerMobileBottomBar(
    model: PlayerSessionModel,
    isPhone: Boolean = false,
    isPortraitInline: Boolean = false,
    onToggleFullscreen: () -> Unit = {}
) {
    val view = LocalView.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = { model.showControls() }
            )
            .padding(
                start = if (isPortraitInline) 12.dp else 16.dp,
                end = if (isPortraitInline) 12.dp else 16.dp,
                bottom = if (isPortraitInline) 6.dp else 8.dp
            )
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = PlayerFormatting.formatDuration(model.positionMs),
                color = Color.White,
                style = filmlyTextStyle(12, FontWeight.Medium, tabularFigures = true),
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.widthIn(min = 58.dp)
            )
            PlayerProgressSlider(
                valueMs = model.positionMs,
                bufferedMs = model.bufferMs,
                durationMs = model.durationMs,
                onDragBegan = { model.sliderDragBegan() },
                onDragChanged = { model.sliderDragChanged(it) },
                onDragEnded = { model.sliderDragEnded(it) },
                modifier = Modifier.weight(1f)
            )
            Text(
                text = PlayerFormatting.formatDuration(model.durationMs),
                color = PlayerPalette.white70,
                style = filmlyTextStyle(12, FontWeight.Medium, tabularFigures = true),
                textAlign = TextAlign.End,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.widthIn(min = 58.dp)
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            PlayerBarIconButton(
                icon = if (model.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                contentDescription = if (model.playing) "暂停" else "播放",
                iconSize = 22.dp,
                touchSize = 46.dp,
                pillSize = 42.dp,
                tag = "player_play_pause_button",
                onClick = { model.togglePlay() }
            )
            Spacer(Modifier.width(4.dp))
            PlayerBarIconButton(
                icon = if (model.muted || model.volume <= 0f) Icons.Rounded.VolumeOff else Icons.Rounded.VolumeUp,
                contentDescription = if (model.muted || model.volume <= 0f) "取消静音" else "静音",
                iconSize = 21.dp,
                tint = PlayerPalette.white70,
                onClick = { model.toggleMute() }
            )
            PlayerBarIconButton(
                icon = Icons.Rounded.AutoAwesome,
                contentDescription = "影音伴看",
                iconSize = 20.dp,
                tint = PlayerPalette.white70,
                tag = "player_companion_toggle",
                onClick = { model.openCompanion() }
            )
            Spacer(Modifier.width(8.dp))
            if (!isPortraitInline) {
                Box(
                    modifier = Modifier.weight(1f),
                    contentAlignment = Alignment.CenterEnd
                ) {
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        if (model.episodes.isNotEmpty()) {
                            PlayerMobilePill(
                                label = "选集",
                                icon = Icons.AutoMirrored.Rounded.PlaylistPlay,
                                active = model.sidePanel == PlayerSidePanel.EPISODES,
                                tag = "player_mobile_episodes_button",
                                onClick = {
                                    FilmlyHaptics.selectionClick(view)
                                    model.openEpisodePanel()
                                }
                            )
                        }
                        PlayerMobilePill(
                            label = PlayerFormatting.formatRate(model.rate),
                            active = model.sidePanel == PlayerSidePanel.SPEED || abs(model.rate - 1.0) > 0.01,
                            tag = "player_mobile_speed_button",
                            onClick = {
                                FilmlyHaptics.selectionClick(view)
                                model.openMobileSpeedPanel()
                            }
                        )
                        PlayerMobilePill(
                            label = "音轨",
                            icon = Icons.Rounded.GraphicEq,
                            active = model.sidePanel == PlayerSidePanel.AUDIO,
                            tag = "player_mobile_audio_button",
                            onClick = {
                                FilmlyHaptics.selectionClick(view)
                                model.openAudioPanel()
                            }
                        )
                        PlayerMobilePill(
                            label = "字幕",
                            icon = Icons.Rounded.Subtitles,
                            active = model.sidePanel == PlayerSidePanel.SUBTITLE,
                            tag = "player_mobile_subtitle_button",
                            onClick = {
                                FilmlyHaptics.selectionClick(view)
                                model.openSubtitlePanel()
                            }
                        )
                        // 双内核热切（Android 独有：ExoPlayer 硬解 <-> LibVLC 全格式）
                        val nextKind = if (model.currentEngineKind == PlaybackEngineKind.EXOPLAYER) {
                            PlaybackEngineKind.LIBVLC
                        } else {
                            PlaybackEngineKind.EXOPLAYER
                        }
                        PlayerMobilePill(
                            label = if (model.currentEngineKind == PlaybackEngineKind.EXOPLAYER) "Exo" else "VLC",
                            icon = Icons.Rounded.Tune,
                            active = model.currentEngineKind == PlaybackEngineKind.LIBVLC,
                            tag = "player_engine_switch_button",
                            onClick = {
                                FilmlyHaptics.selectionClick(view)
                                model.switchEngine(nextKind)
                            }
                        )
                    }
                }
            } else {
                Spacer(Modifier.weight(1f))
            }
            if (isPhone) {
                PlayerBarIconButton(
                    icon = if (isPortraitInline) Icons.Rounded.Fullscreen else Icons.Rounded.FullscreenExit,
                    contentDescription = if (isPortraitInline) "全屏播放" else "退出全屏",
                    iconSize = 22.dp,
                    tint = Color.White,
                    tag = "player_fullscreen_button",
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        onToggleFullscreen()
                    }
                )
            }
        }
    }
}

@Composable
private fun PlayerBarIconButton(
    icon: ImageVector,
    contentDescription: String,
    iconSize: Dp,
    touchSize: Dp = 44.dp,
    pillSize: Dp? = null,
    tint: Color = Color.White,
    tag: String? = null,
    onClick: () -> Unit
) {
    Box(
        modifier = Modifier
            .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            .size(touchSize)
            .clip(CircleShape)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = onClick
            ),
        contentAlignment = Alignment.Center
    ) {
        if (pillSize != null) {
            Box(
                modifier = Modifier
                    .size(pillSize)
                    .clip(CircleShape)
                    .background(PlayerPalette.pill)
                    .border(0.7.dp, PlayerPalette.pillBorder, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = icon,
                    contentDescription = contentDescription,
                    tint = tint,
                    modifier = Modifier.size(iconSize)
                )
            }
        } else {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = tint,
                modifier = Modifier.size(iconSize)
            )
        }
    }
}

@Composable
private fun PlayerMobilePill(
    label: String,
    icon: ImageVector? = null,
    active: Boolean = false,
    tag: String? = null,
    onClick: () -> Unit
) {
    val tint = if (active) PlayerPalette.activeBlue else Color.White
    val shape = RoundedCornerShape(16.dp)
    Row(
        modifier = Modifier
            .then(if (tag != null) Modifier.semantics { testTag = tag } else Modifier)
            .filmlyTapScale(onClick = onClick, pressedScale = 0.95f)
            .clip(shape)
            .background(if (active) PlayerPalette.accent.copy(alpha = 0.28f) else PlayerPalette.white12, shape)
            .border(
                1.dp,
                if (active) PlayerPalette.accent.copy(alpha = 0.72f) else PlayerPalette.white12,
                shape
            )
            .padding(horizontal = 11.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        if (icon != null) {
            Icon(imageVector = icon, contentDescription = null, tint = tint, modifier = Modifier.size(15.dp))
        }
        Text(
            text = label,
            color = tint,
            style = filmlyTextStyle(12.5, FontWeight.SemiBold),
            maxLines = 1
        )
    }
}

// ───────────────────────────── 右侧抽屉 ─────────────────────────────

@Composable
private fun PlayerRightDrawerSlide(
    visible: Boolean,
    width: Dp,
    tag: String,
    content: @Composable () -> Unit
) {
    AnimatedVisibility(
        visible = visible,
        enter = slideInHorizontally(tween(180, easing = FilmlyEaseOutCubic)) { it } + fadeIn(tween(140)),
        exit = slideOutHorizontally(tween(160, easing = FilmlyEaseOutCubic)) { it } + fadeOut(tween(120))
    ) {
        Row(
            modifier = Modifier
                .fillMaxHeight()
                .width(width)
                .semantics { testTag = tag }
                .background(PlayerPalette.drawer)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null
                ) { /* 消费点击，避免穿透到蒙层关闭 */ }
        ) {
            Box(
                modifier = Modifier
                    .width(0.8.dp)
                    .fillMaxHeight()
                    .background(PlayerPalette.white12)
            )
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .windowInsetsPadding(WindowInsets.displayCutout.union(WindowInsets.statusBars))
            ) {
                content()
            }
        }
    }
}

@Composable
private fun PlayerMobileDrawerHeader(
    title: String,
    onClose: () -> Unit,
    trailing: (@Composable () -> Unit)? = null
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 16.dp, top = 14.dp, end = 10.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = title,
            color = Color.White,
            style = filmlyTextStyle(15.5, FontWeight.Bold),
            modifier = Modifier.weight(1f)
        )
        if (trailing != null) trailing()
        PlayerBarIconButton(
            icon = Icons.Rounded.Close,
            contentDescription = "关闭",
            iconSize = 19.dp,
            touchSize = 40.dp,
            tint = PlayerPalette.white70,
            onClick = onClose
        )
    }
}

@Composable
private fun PlayerMobileOptionTile(
    label: String,
    selected: Boolean,
    onClick: () -> Unit
) {
    val view = LocalView.current
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTapScale(onClick = {
                FilmlyHaptics.selectionClick(view)
                onClick()
            }, pressedScale = 0.98f)
            .clip(shape)
            .background(if (selected) PlayerPalette.accent.copy(alpha = 0.24f) else PlayerPalette.white08, shape)
            .border(1.dp, if (selected) PlayerPalette.accent else PlayerPalette.white08, shape)
            .padding(horizontal = 13.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            color = if (selected) Color.White else PlayerPalette.white70,
            style = filmlyTextStyle(13.5, if (selected) FontWeight.Bold else FontWeight.Medium),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        if (selected) {
            Spacer(Modifier.width(8.dp))
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = PlayerPalette.activeBlue,
                modifier = Modifier.size(18.dp)
            )
        }
    }
}

@Composable
private fun PlayerMobileSpeedDrawerContent(model: PlayerSessionModel) {
    Column(modifier = Modifier.fillMaxSize()) {
        PlayerMobileDrawerHeader(title = "播放倍速", onClose = { model.closeAllSidePanels() })
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 14.dp, top = 4.dp, end = 14.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            items(PlayerFormatting.speedPresets) { preset ->
                PlayerMobileOptionTile(
                    label = PlayerFormatting.formatRate(preset),
                    selected = abs(model.rate - preset) < 0.01,
                    onClick = {
                        model.updateRate(preset)
                        model.closeAllSidePanels()
                    }
                )
            }
        }
    }
}

@Composable
private fun PlayerMobileAudioDrawerContent(model: PlayerSessionModel) {
    Column(modifier = Modifier.fillMaxSize()) {
        PlayerMobileDrawerHeader(title = "音轨选择", onClose = { model.closeAllSidePanels() })
        if (model.audioTracks.isEmpty()) {
            Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    text = "未检测到可切换的音轨",
                    color = PlayerPalette.white54,
                    style = filmlyTextStyle(13)
                )
            }
        } else {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(start = 14.dp, top = 4.dp, end = 14.dp, bottom = 16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(model.audioTracks, key = { it.id }) { track ->
                    PlayerMobileOptionTile(
                        label = PlayerFormatting.trackLabel(track, fallbackPrefix = "音轨"),
                        selected = track.id == model.selectedAudioId,
                        onClick = {
                            model.selectAudioTrack(track)
                            model.showToast("已切换音轨")
                            model.closeAllSidePanels()
                        }
                    )
                }
            }
        }
    }
}

@Composable
private fun PlayerMobileSubtitleDrawerContent(
    model: PlayerSessionModel,
    onRequestSubtitleImport: () -> Unit
) {
    val embedded = model.embeddedSubtitleTracks
    val externals = model.uniqueExternalSubs

    Column(modifier = Modifier.fillMaxSize()) {
        PlayerMobileDrawerHeader(
            title = "字幕选择",
            onClose = { model.closeAllSidePanels() },
            trailing = {
                TextButton(
                    onClick = {
                        model.closeAllSidePanels()
                        onRequestSubtitleImport()
                    },
                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 4.dp)
                ) {
                    Text(
                        text = "+ 外挂",
                        color = PlayerPalette.activeBlue,
                        style = filmlyTextStyle(13, FontWeight.SemiBold),
                        maxLines = 1,
                        softWrap = false
                    )
                }
            }
        )
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 14.dp, top = 4.dp, end = 14.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            item {
                PlayerMobileOptionTile(
                    label = "关闭字幕",
                    selected = model.subtitlesOff,
                    onClick = {
                        model.disableSubtitles()
                        model.showToast("字幕已关闭")
                        model.closeAllSidePanels()
                    }
                )
            }
            if (embedded.isNotEmpty()) {
                item {
                    Text(
                        text = "内嵌字幕",
                        color = PlayerPalette.white54,
                        style = filmlyTextStyle(12, FontWeight.SemiBold),
                        modifier = Modifier.padding(start = 4.dp, top = 6.dp)
                    )
                }
                items(embedded, key = { "emb_${it.id}" }) { track ->
                    PlayerMobileOptionTile(
                        label = PlayerFormatting.trackLabel(track, fallbackPrefix = "字幕"),
                        selected = model.isEmbeddedSubtitleSelected(track),
                        onClick = {
                            model.selectEmbeddedSubtitle(track)
                            model.showToast("已切换字幕")
                            model.closeAllSidePanels()
                        }
                    )
                }
            }
            if (externals.isNotEmpty()) {
                item {
                    Text(
                        text = "外挂字幕",
                        color = PlayerPalette.white54,
                        style = filmlyTextStyle(12, FontWeight.SemiBold),
                        modifier = Modifier.padding(start = 4.dp, top = 6.dp)
                    )
                }
                items(externals, key = { "ext_${it.uri}" }) { sub ->
                    PlayerMobileOptionTile(
                        label = cleanSubtitleDisplayTitle(sub.title),
                        selected = model.selectedExternalSubtitleUri == sub.uri,
                        onClick = {
                            model.selectExternalSubtitle(sub)
                            model.showToast("已加载外挂字幕")
                            model.closeAllSidePanels()
                        }
                    )
                }
            }
            if (embedded.isEmpty() && externals.isEmpty()) {
                item {
                    Text(
                        text = "暂未检测到内嵌或同目录字幕，可点击右上角“+ 外挂”导入。",
                        color = PlayerPalette.white54,
                        style = filmlyTextStyle(12.5, lineHeight = 1.45),
                        modifier = Modifier.padding(top = 8.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun PlayerMobileEpisodeDrawerContent(model: PlayerSessionModel) {
    val layout = model.episodePanelLayout
    Column(modifier = Modifier.fillMaxSize()) {
        PlayerMobileDrawerHeader(
            title = "选集（共 ${layout.seasonEpisodes.size} 集）",
            onClose = { model.closeAllSidePanels() }
        )
        if (layout.seasonNumbers.size > 1) {
            LazyRow(
                modifier = Modifier.height(34.dp),
                contentPadding = PaddingValues(horizontal = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                items(layout.seasonNumbers) { season ->
                    val selected = season == layout.panelSeason
                    Box(
                        modifier = Modifier
                            .height(34.dp)
                            .clip(RoundedCornerShape(14.dp))
                            .background(if (selected) PlayerPalette.accent else PlayerPalette.white10)
                            .clickable { model.selectPanelSeason(season, keepPlayingPage = false) }
                            .padding(horizontal = 12.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = "第 $season 季",
                            color = if (selected) Color.White else PlayerPalette.white70,
                            style = filmlyTextStyle(12, FontWeight.SemiBold),
                            maxLines = 1,
                            softWrap = false
                        )
                    }
                }
            }
        }
        if (layout.pageCount > 1) {
            Spacer(Modifier.height(8.dp))
            LazyRow(
                modifier = Modifier.height(30.dp),
                contentPadding = PaddingValues(horizontal = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                items(layout.pageCount) { page ->
                    val selected = page == layout.page
                    Box(
                        modifier = Modifier
                            .height(30.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(if (selected) Color.White.copy(alpha = 0.22f) else PlayerPalette.white06)
                            .clickable { model.episodePageIndex = page }
                            .padding(horizontal = 10.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = layout.pageLabel(page),
                            color = if (selected) Color.White else PlayerPalette.white60,
                            style = filmlyTextStyle(11.5, FontWeight.SemiBold, tabularFigures = true),
                            maxLines = 1,
                            softWrap = false
                        )
                    }
                }
            }
        }
        Spacer(Modifier.height(8.dp))
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(start = 14.dp, top = 2.dp, end = 14.dp, bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            items(layout.pageEpisodes, key = { it.id }) { ep ->
                PlayerMobileEpisodeRow(model = model, episode = ep)
            }
        }
    }
}

@Composable
private fun PlayerMobileEpisodeRow(
    model: PlayerSessionModel,
    episode: Episode
) {
    val globalIndex = model.globalIndex(episode)
    val isCurrent = globalIndex == model.episodeIndex
    val title = model.displayEpisodeTitle(episode)
    val epTag = String.format(java.util.Locale.ROOT, "E%02d", episode.episodeNumber)
    val shape = RoundedCornerShape(12.dp)

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics { testTag = "player_mobile_episode_${episode.id}" }
            .filmlyTapScale(onClick = {
                if (globalIndex >= 0 && globalIndex != model.episodeIndex) {
                    model.playEpisodeAt(globalIndex)
                }
                model.closeAllSidePanels()
            }, pressedScale = 0.98f)
            .clip(shape)
            .background(if (isCurrent) PlayerPalette.accent.copy(alpha = 0.24f) else PlayerPalette.white08, shape)
            .border(1.dp, if (isCurrent) PlayerPalette.accent else PlayerPalette.white08, shape)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .clip(RoundedCornerShape(6.dp))
                .background(if (isCurrent) PlayerPalette.accent else PlayerPalette.white14)
                .padding(horizontal = 7.dp, vertical = 3.dp)
        ) {
            Text(
                text = epTag,
                color = Color.White,
                style = filmlyTextStyle(11.5, FontWeight.Bold, tabularFigures = true)
            )
        }
        Spacer(Modifier.width(10.dp))
        Text(
            text = title,
            color = if (isCurrent) Color.White else PlayerPalette.white70,
            style = filmlyTextStyle(13.5, if (isCurrent) FontWeight.SemiBold else FontWeight.Medium),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
        if (isCurrent) {
            Spacer(Modifier.width(8.dp))
            Icon(
                imageVector = Icons.Rounded.GraphicEq,
                contentDescription = "正在播放",
                tint = PlayerPalette.activeBlue,
                modifier = Modifier.size(16.dp)
            )
        }
    }
}

/** 竖屏 16:9 画面内极简控制层：左上返回、右上静音、居中播控、底行进度与全屏（对齐主流播放 App）。 */
@Composable
private fun PlayerPortraitVideoControls(
    model: PlayerSessionModel,
    alpha: Float,
    onToggleFullscreen: () -> Unit
) {
    val view = LocalView.current
    Box(
        modifier = Modifier
            .fillMaxSize()
            .alpha(alpha)
            .padding(horizontal = 4.dp)
    ) {
        // 顶行：返回 + 静音
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .align(Alignment.TopCenter)
                .padding(top = 2.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            PlayerBarIconButton(
                icon = Icons.AutoMirrored.Rounded.ArrowBack,
                contentDescription = "返回",
                iconSize = 20.dp,
                tag = "player_close_btn",
                onClick = { model.handleBack() }
            )
            Spacer(Modifier.weight(1f))
            if (model.error == null) {
                PlayerBarIconButton(
                    icon = if (model.muted || model.volume <= 0f) Icons.Rounded.VolumeOff else Icons.Rounded.VolumeUp,
                    contentDescription = if (model.muted || model.volume <= 0f) "取消静音" else "静音",
                    iconSize = 21.dp,
                    onClick = { model.toggleMute() }
                )
            }
        }

        // 居中播控：上一集 / 播放暂停 / 下一集
        if (model.error == null && !model.showsBufferingOverlay) {
            Row(
                modifier = Modifier.align(Alignment.Center),
                horizontalArrangement = Arrangement.spacedBy(24.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(modifier = Modifier.width(48.dp), contentAlignment = Alignment.Center) {
                    if (model.hasPrevEpisode) {
                        PlayerBarIconButton(
                            icon = Icons.Rounded.SkipPrevious,
                            contentDescription = "上一集",
                            iconSize = 24.dp,
                            tag = "player_prev_episode",
                            onClick = { model.playAdjacentEpisode(-1) }
                        )
                    }
                }
                PlayerBarIconButton(
                    icon = if (model.playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                    contentDescription = if (model.playing) "暂停" else "播放",
                    iconSize = 26.dp,
                    touchSize = 52.dp,
                    pillSize = 48.dp,
                    tag = "player_play_pause_button",
                    onClick = { model.togglePlay() }
                )
                Box(modifier = Modifier.width(48.dp), contentAlignment = Alignment.Center) {
                    if (model.hasNextEpisode) {
                        PlayerBarIconButton(
                            icon = Icons.Rounded.SkipNext,
                            contentDescription = "下一集",
                            iconSize = 24.dp,
                            tag = "player_next_episode",
                            onClick = { model.playAdjacentEpisode(1) }
                        )
                    }
                }
            }
        }

        // 底行：单行时间码 + 52dp 大热区进度条 + 全屏按钮
        if (model.error == null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.BottomCenter)
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = { model.showControls() }
                    )
                    .padding(start = 10.dp, end = 2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = PlayerFormatting.formatDuration(model.positionMs),
                    color = Color.White,
                    style = filmlyTextStyle(12, FontWeight.SemiBold, tabularFigures = true),
                    maxLines = 1,
                    softWrap = false
                )
                PlayerProgressSlider(
                    valueMs = model.positionMs,
                    bufferedMs = model.bufferMs,
                    durationMs = model.durationMs,
                    onDragBegan = { model.sliderDragBegan() },
                    onDragChanged = { model.sliderDragChanged(it) },
                    onDragEnded = { model.sliderDragEnded(it) },
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = PlayerFormatting.formatDuration(model.durationMs),
                    color = Color.White,
                    style = filmlyTextStyle(12, FontWeight.SemiBold, tabularFigures = true),
                    maxLines = 1,
                    softWrap = false
                )
                PlayerBarIconButton(
                    icon = Icons.Rounded.Fullscreen,
                    contentDescription = "全屏播放",
                    iconSize = 22.dp,
                    tint = Color.White,
                    tag = "player_fullscreen_button",
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        onToggleFullscreen()
                    }
                )
            }
        }
    }
}

/** 竖屏 16:9 下方影片详情、5 键等宽工具条与选集面板（对齐 iOS PlayerPortraitDetails 与主流播放 App）。 */
@Composable
internal fun PlayerPortraitInfoPanel(
    model: PlayerSessionModel,
    onRequestSubtitleImport: () -> Unit,
    modifier: Modifier = Modifier
) {
    val view = LocalView.current
    val media = model.media
    val currentEp = model.currentEpisode
    val overview = media.overview?.trim().orEmpty()
    val pathText = currentEp?.fullPath ?: currentEp?.path ?: media.fullPath ?: media.path
    var showSource by remember { mutableStateOf(false) }

    Box(
        modifier = modifier
            .background(Color(0xFF0D0E12))
            .navigationBarsPadding()
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 20.dp)
        ) {
            // 标题与评分元信息
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = media.title.ifEmpty { model.title },
                    color = Color.White,
                    style = filmlyTextStyle(21, FontWeight.Bold, letterSpacing = -0.3),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                val rating = media.rating?.trim().orEmpty()
                val metaParts = (listOf(media.year) + media.genres.take(3)).filter { it.isNotEmpty() }
                if (rating.isNotEmpty() || metaParts.isNotEmpty()) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        if (rating.isNotEmpty()) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Star,
                                    contentDescription = null,
                                    tint = PlayerPalette.hudAmber,
                                    modifier = Modifier.size(14.dp)
                                )
                                Text(
                                    text = rating,
                                    color = PlayerPalette.hudAmber,
                                    style = filmlyTextStyle(13.5, FontWeight.SemiBold, tabularFigures = true),
                                    maxLines = 1,
                                    softWrap = false
                                )
                            }
                        }
                        if (metaParts.isNotEmpty()) {
                            Text(
                                text = metaParts.joinToString("  ·  "),
                                color = PlayerPalette.white60,
                                style = filmlyTextStyle(13.5, FontWeight.Normal),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }

            // 5 键等宽图标工具栏（倍速 / 音轨 / 字幕 / AI 伴看 / 内核）
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                PortraitToolAction(
                    icon = Icons.Rounded.Speed,
                    label = if (abs(model.rate - 1.0) < 0.01) "倍速" else PlayerFormatting.formatRate(model.rate),
                    active = model.sidePanel == PlayerSidePanel.SPEED || abs(model.rate - 1.0) > 0.01,
                    tag = "player_portrait_speed_button",
                    modifier = Modifier.weight(1f),
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        model.openMobileSpeedPanel()
                    }
                )
                PortraitToolAction(
                    icon = Icons.Rounded.GraphicEq,
                    label = "音轨",
                    active = model.sidePanel == PlayerSidePanel.AUDIO,
                    tag = "player_portrait_audio_button",
                    modifier = Modifier.weight(1f),
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        model.openAudioPanel()
                    }
                )
                PortraitToolAction(
                    icon = Icons.Rounded.Subtitles,
                    label = "字幕",
                    active = model.sidePanel == PlayerSidePanel.SUBTITLE,
                    tag = "player_portrait_subtitle_button",
                    modifier = Modifier.weight(1f),
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        model.openSubtitlePanel()
                    }
                )
                PortraitToolAction(
                    icon = Icons.Rounded.AutoAwesome,
                    label = "AI 伴看",
                    active = false,
                    tag = "player_portrait_companion_button",
                    modifier = Modifier.weight(1f),
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        model.openCompanion()
                    }
                )
                val nextKind = if (model.currentEngineKind == PlaybackEngineKind.EXOPLAYER) {
                    PlaybackEngineKind.LIBVLC
                } else {
                    PlaybackEngineKind.EXOPLAYER
                }
                PortraitToolAction(
                    icon = Icons.Rounded.Tune,
                    label = if (model.currentEngineKind == PlaybackEngineKind.EXOPLAYER) "Exo" else "VLC",
                    active = model.currentEngineKind == PlaybackEngineKind.LIBVLC,
                    tag = "player_portrait_engine_button",
                    modifier = Modifier.weight(1f),
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        model.switchEngine(nextKind)
                    }
                )
            }

            HorizontalDivider(color = PlayerPalette.white10, thickness = 0.8.dp)

            if (model.episodes.isNotEmpty()) {
                val layout = model.episodePanelLayout
                Column(
                    modifier = Modifier.padding(top = 18.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Text(
                            text = "选集",
                            color = Color.White,
                            style = filmlyTextStyle(16, FontWeight.SemiBold),
                            maxLines = 1
                        )
                        Text(
                            text = "共 ${layout.seasonEpisodes.size} 集",
                            color = PlayerPalette.white54,
                            style = filmlyTextStyle(13.5, FontWeight.Normal),
                            maxLines = 1
                        )
                    }
                    if (layout.seasonNumbers.size > 1) {
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            items(layout.seasonNumbers) { season ->
                                val selected = season == layout.panelSeason
                                Box(
                                    modifier = Modifier
                                        .height(34.dp)
                                        .clip(RoundedCornerShape(10.dp))
                                        .background(if (selected) PlayerPalette.accent.copy(alpha = 0.20f) else PlayerPalette.white08)
                                        .clickable { model.selectPanelSeason(season, keepPlayingPage = false) }
                                        .padding(horizontal = 12.dp),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        text = "第 $season 季",
                                        color = if (selected) PlayerPalette.activeBlue else PlayerPalette.white70,
                                        style = filmlyTextStyle(12.5, FontWeight.SemiBold),
                                        maxLines = 1,
                                        softWrap = false
                                    )
                                }
                            }
                        }
                    }
                    LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        items(layout.seasonEpisodes, key = { it.id }) { ep ->
                            val idx = model.globalIndex(ep)
                            val isCurrent = idx == model.episodeIndex
                            val epTitle = model.displayEpisodeTitle(ep)
                            val tint = if (isCurrent) PlayerPalette.activeBlue else Color.White
                            Column(
                                modifier = Modifier
                                    .widthIn(min = 104.dp, max = 148.dp)
                                    .heightIn(min = 66.dp)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(if (isCurrent) PlayerPalette.accent.copy(alpha = 0.16f) else Color.White.copy(alpha = 0.065f))
                                    .clickable {
                                        if (idx >= 0 && idx != model.episodeIndex) {
                                            model.playEpisodeAt(idx)
                                        }
                                    }
                                    .padding(horizontal = 12.dp, vertical = 12.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    if (isCurrent) {
                                        Icon(
                                            imageVector = Icons.Rounded.GraphicEq,
                                            contentDescription = "正在播放",
                                            tint = tint,
                                            modifier = Modifier.size(14.dp)
                                        )
                                    }
                                    Text(
                                        text = "第 ${ep.episodeNumber} 集",
                                        color = tint,
                                        style = filmlyTextStyle(13.5, FontWeight.SemiBold, tabularFigures = true),
                                        maxLines = 1,
                                        softWrap = false
                                    )
                                }
                                if (epTitle != "第${ep.episodeNumber}集") {
                                    Text(
                                        text = epTitle,
                                        color = if (isCurrent) tint else PlayerPalette.white60,
                                        style = filmlyTextStyle(12),
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if (overview.isNotEmpty()) {
                Column(
                    modifier = Modifier.padding(top = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Text(
                        text = "剧情简介",
                        color = Color.White,
                        style = filmlyTextStyle(16, FontWeight.SemiBold),
                        maxLines = 1
                    )
                    Text(
                        text = overview,
                        color = PlayerPalette.white70,
                        style = filmlyTextStyle(14, lineHeight = 1.55)
                    )
                }
            }

            if (pathText.isNotEmpty()) {
                Column(modifier = Modifier.padding(top = 14.dp)) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(44.dp)
                            .clickable { showSource = !showSource },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Folder,
                            contentDescription = null,
                            tint = PlayerPalette.white60,
                            modifier = Modifier.size(16.dp)
                        )
                        Text(
                            text = "片源信息",
                            color = PlayerPalette.white60,
                            style = filmlyTextStyle(13.5, FontWeight.Normal),
                            modifier = Modifier.weight(1f)
                        )
                        Icon(
                            imageVector = if (showSource) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                            contentDescription = null,
                            tint = PlayerPalette.white54,
                            modifier = Modifier.size(18.dp)
                        )
                    }
                    if (showSource) {
                        Text(
                            text = pathText,
                            color = PlayerPalette.white60,
                            style = filmlyTextStyle(12, lineHeight = 1.45),
                            modifier = Modifier.padding(bottom = 8.dp)
                        )
                    }
                }
            }
        }

        val activePanel = model.sidePanel
        AnimatedVisibility(
            visible = activePanel != null && activePanel != PlayerSidePanel.EPISODES,
            enter = slideInVertically { it } + fadeIn(tween(160)),
            exit = slideOutVertically { it } + fadeOut(tween(140))
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color(0xFF121318))
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null
                    ) { }
            ) {
                when (activePanel) {
                    PlayerSidePanel.SPEED -> PlayerMobileSpeedDrawerContent(model)
                    PlayerSidePanel.AUDIO -> PlayerMobileAudioDrawerContent(model)
                    PlayerSidePanel.SUBTITLE -> PlayerMobileSubtitleDrawerContent(model, onRequestSubtitleImport)
                    else -> Unit
                }
            }
        }
    }
}

@Composable
private fun PortraitToolAction(
    icon: ImageVector,
    label: String,
    active: Boolean,
    tag: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val tint = if (active) PlayerPalette.activeBlue else Color(0xFFEEECE7)
    Column(
        modifier = modifier
            .semantics { testTag = tag }
            .heightIn(min = 58.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onClick)
            .padding(vertical = 8.dp, horizontal = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Icon(
            imageVector = icon,
            contentDescription = label,
            tint = tint,
            modifier = Modifier.size(21.dp)
        )
        Text(
            text = label,
            color = tint,
            style = filmlyTextStyle(11.5, FontWeight.Medium),
            maxLines = 1,
            softWrap = false
        )
    }
}
