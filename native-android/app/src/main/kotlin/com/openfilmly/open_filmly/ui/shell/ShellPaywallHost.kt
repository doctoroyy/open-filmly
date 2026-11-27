package com.openfilmly.open_filmly.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.screens.AiProPaywallHost
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/**
 * AI Pro 付费墙弹层内容（Flutter `_AiProPaywallCard(isSheet: true, showCloseButton: true)`）。
 */
@Composable
private fun ShellAiProPaywallContent(state: AppState, ui: AppUiSnapshot, onClose: () -> Unit) {
    AiProPaywallHost(state = state, ui = ui, onClose = onClose)
}

/**
 * AI Pro 付费墙宿主（等价 Flutter `AiProPaywallSheet.show(context)` 的移动端分支 `showModalBottomSheet`）：
 * - 遮罩：黑色，深色主题 62% / 浅色主题 38%，点击关闭；
 * - 底部弹层自下而上滑入（250ms），可下拉关闭，系统返回键关闭；
 * - 购买或恢复成功解锁后自动关闭，并继续执行 `requireAiPro { … }` 挂起的动作。
 *
 * 状态在 `appState.shell.showAiProPaywall`；页面只调用 `appState.requireAiPro { }` / `presentAiProPaywall()`。
 */
@Composable
internal fun ShellAiProPaywallHost(state: AppState, ui: AppUiSnapshot) {
    val shell = state.shell
    val c = FilmlyTheme.colors
    val visible = shell.showAiProPaywall
    val transition = remember { MutableTransitionState(false) }
    transition.targetState = visible

    // 一旦购买或恢复成功解锁，自动关闭弹层并执行挂起的动作。
    LaunchedEffect(visible, ui.proState.isUnlocked) {
        if (visible && ui.proState.isUnlocked) shell.dismissAiProPaywall()
    }

    if (!transition.currentState && !transition.targetState) return

    val scope = rememberCoroutineScope()
    val dragOffset = remember { Animatable(0f) }
    val dismissThresholdPx = with(LocalDensity.current) { 96.dp.toPx() }
    LaunchedEffect(visible) { if (visible) dragOffset.snapTo(0f) }

    fun settleDrag(velocityY: Float) {
        if (dragOffset.value > dismissThresholdPx || velocityY > 1400f) {
            shell.dismissAiProPaywall()
        } else {
            scope.launch { dragOffset.animateTo(0f, tween(180, easing = ShellEaseOutCubic)) }
        }
    }

    // 内容滚到顶后继续下拉 → 拖动整个弹层（`showModalBottomSheet` 的 enableDrag）。
    val nestedScroll = remember {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (dragOffset.value > 0f && available.y < 0f) {
                    val consumed = maxOf(available.y, -dragOffset.value)
                    scope.launch { dragOffset.snapTo(dragOffset.value + consumed) }
                    return Offset(0f, consumed)
                }
                return Offset.Zero
            }

            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (source == NestedScrollSource.UserInput && available.y > 0f) {
                    scope.launch { dragOffset.snapTo(dragOffset.value + available.y) }
                    return Offset(0f, available.y)
                }
                return Offset.Zero
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                if (dragOffset.value > 0f) {
                    settleDrag(available.y)
                    return available
                }
                return Velocity.Zero
            }
        }
    }

    BackHandler(enabled = visible) { shell.dismissAiProPaywall() }
    Box(modifier = Modifier.fillMaxSize()) {
        AnimatedVisibility(
            visibleState = transition,
            enter = fadeIn(tween(250)),
            exit = fadeOut(tween(200))
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = if (c.isDark) 0.62f else 0.38f))
                    .semantics { contentDescription = "关闭" }
                    .pointerInput(Unit) { detectTapGestures { shell.dismissAiProPaywall() } }
            )
        }
        AnimatedVisibility(
            visibleState = transition,
            enter = slideInVertically(tween(250, easing = ShellEaseOutCubic)) { it },
            exit = slideOutVertically(tween(200)) { it },
            modifier = Modifier.align(Alignment.BottomCenter)
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    // useSafeArea: true —— 弹层不伸进状态栏。
                    .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top))
                    .offset { IntOffset(0, dragOffset.value.roundToInt().coerceAtLeast(0)) }
                    .nestedScroll(nestedScroll)
                    .draggable(
                        orientation = Orientation.Vertical,
                        state = rememberDraggableState { delta ->
                            scope.launch { dragOffset.snapTo((dragOffset.value + delta).coerceAtLeast(0f)) }
                        },
                        onDragStopped = { velocity -> settleDrag(velocity) }
                    )
                    .pointerInput(Unit) { detectTapGestures { } }
                    .semantics { testTag = "ai_pro_paywall_sheet" },
                contentAlignment = Alignment.BottomCenter
            ) {
                ShellAiProPaywallContent(state = state, ui = ui, onClose = { shell.dismissAiProPaywall() })
            }
        }
    }
}
