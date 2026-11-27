package com.openfilmly.open_filmly.ui.design

import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.unit.Velocity
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.sign

/**
 * Flutter `BouncingScrollPhysics` 的等价物：列表滚到头后继续拖动会带阻尼地越界，松手后弹回；
 * 甩动撞到边缘时带着剩余速度弹一下。Flutter 版在手机上全局使用它（`app.dart` 的 `_FilmlyScrollBehavior`），
 * 所以 Android 上的滚动容器也应该是这种手感，而不是系统默认的拉伸过冲。
 *
 * 用法：加在滚动容器自己的 modifier 上（要在 `verticalScroll` / `horizontalScroll` 之前）：
 * ```
 * LazyColumn(modifier = Modifier.fillMaxSize().filmlyBouncingOverscroll()) { … }
 * Column(Modifier.filmlyBouncingOverscroll().verticalScroll(state)) { … }
 * LazyRow(modifier = Modifier.filmlyBouncingOverscroll(Orientation.Horizontal)) { … }
 * ```
 * 越界的滚动量被这里吃掉，系统的拉伸效果不会再出现。
 *
 * @param bounceAtStart 起始端（顶部 / 左侧）是否回弹。外面套了下拉刷新时传 false，把顶部的下拉留给刷新指示器。
 * @param bounceAtEnd 末端（底部 / 右侧）是否回弹。
 */
fun Modifier.filmlyBouncingOverscroll(
    orientation: Orientation = Orientation.Vertical,
    bounceAtStart: Boolean = true,
    bounceAtEnd: Boolean = true
): Modifier = composed {
    val scope = rememberCoroutineScope()
    val bounce = remember(orientation, scope) { FilmlyBounceConnection(orientation, scope) }
    bounce.bounceAtStart = bounceAtStart
    bounce.bounceAtEnd = bounceAtEnd
    this
        .clipToBounds()
        .onSizeChanged { size ->
            bounce.viewport = (if (orientation == Orientation.Vertical) size.height else size.width).toFloat()
        }
        .nestedScroll(bounce)
        .graphicsLayer {
            if (orientation == Orientation.Vertical) translationY = bounce.offset else translationX = bounce.offset
        }
}

private class FilmlyBounceConnection(
    private val orientation: Orientation,
    private val scope: CoroutineScope
) : NestedScrollConnection {
    var bounceAtStart = true
    var bounceAtEnd = true
    var viewport = 0f

    /** 当前越界位移（像素）：> 0 表示内容被拉离起始端，< 0 表示被拉离末端。 */
    var offset by mutableFloatStateOf(0f)
        private set

    private var settleJob: Job? = null

    private fun Offset.main(): Float = if (orientation == Orientation.Vertical) y else x
    private fun Velocity.main(): Float = if (orientation == Orientation.Vertical) y else x
    private fun mainOffset(value: Float): Offset =
        if (orientation == Orientation.Vertical) Offset(0f, value) else Offset(value, 0f)

    /** Flutter `BouncingScrollPhysics.frictionFactor`：越界越深阻尼越大。 */
    private fun frictionFactor(overscroll: Float): Float {
        val fraction = if (viewport > 0f) (overscroll / viewport).coerceIn(0f, 1f) else 0f
        return 0.52f * (1f - fraction).pow(2)
    }

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (source != NestedScrollSource.UserInput) return Offset.Zero
        val delta = available.main()
        val current = offset
        if (current == 0f || delta == 0f) return Offset.Zero
        settleJob?.cancel()
        // 只处理「往回拖」：先把越界量还回去，还完之后剩下的才交给列表滚动。
        if (sign(delta) == sign(current)) return Offset.Zero
        val gamma = frictionFactor((abs(current) - abs(delta)).coerceAtLeast(0f)).coerceAtLeast(0.01f)
        val deltaToRest = abs(current) / gamma
        return if (abs(delta) < deltaToRest) {
            offset = current + delta * gamma
            mainOffset(delta)
        } else {
            offset = 0f
            mainOffset(sign(delta) * deltaToRest)
        }
    }

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
        if (source != NestedScrollSource.UserInput) return Offset.Zero
        val delta = available.main()
        if (delta == 0f) return Offset.Zero
        if (delta > 0f && !bounceAtStart && offset >= 0f) return Offset.Zero
        if (delta < 0f && !bounceAtEnd && offset <= 0f) return Offset.Zero
        settleJob?.cancel()
        offset += delta * frictionFactor(abs(offset))
        return mainOffset(delta)
    }

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (offset == 0f) return Velocity.Zero
        // 越界状态下松手：弹回原位，不再触发列表惯性滚动。
        settle(initialVelocity = 0f)
        return available
    }

    override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
        val velocity = available.main()
        if (abs(velocity) < MIN_BOUNCE_VELOCITY || offset != 0f) return Velocity.Zero
        if (velocity > 0f && !bounceAtStart) return Velocity.Zero
        if (velocity < 0f && !bounceAtEnd) return Velocity.Zero
        // 甩动撞到边缘：带着剩余速度弹出去再回来。
        settle(initialVelocity = velocity.coerceIn(-MAX_BOUNCE_VELOCITY, MAX_BOUNCE_VELOCITY))
        return available
    }

    private fun settle(initialVelocity: Float) {
        settleJob?.cancel()
        settleJob = scope.launch {
            // Flutter `BouncingScrollSimulation` 的弹簧：mass 0.5、stiffness 100、阻尼比 1.1。
            animate(
                initialValue = offset,
                targetValue = 0f,
                initialVelocity = initialVelocity,
                animationSpec = spring(dampingRatio = 1.1f, stiffness = 200f, visibilityThreshold = 0.5f)
            ) { value, _ -> offset = value }
            offset = 0f
        }
    }

    private companion object {
        const val MIN_BOUNCE_VELOCITY = 200f
        const val MAX_BOUNCE_VELOCITY = 12_000f
    }
}
