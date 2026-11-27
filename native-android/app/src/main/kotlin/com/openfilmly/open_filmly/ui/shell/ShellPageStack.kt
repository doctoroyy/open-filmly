package com.openfilmly.open_filmly.ui.shell

import androidx.activity.OnBackPressedDispatcher
import androidx.activity.OnBackPressedDispatcherOwner
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.ui.design.FilmlyTheme

/** 返回栈里的一页：根页面（[root]）或压栈的二级页面（[destination]）。 */
@Immutable
internal data class ShellStackEntry(
    val key: String,
    val root: ShellRootItem? = null,
    val destination: AppDestination? = null
)

/** Flutter `Curves.easeOutCubic`。 */
internal val ShellEaseOutCubic = CubicBezierEasing(0.215f, 0.61f, 0.355f, 1f)

/** Flutter `_fadePage`：进入 240ms、返回 160ms，淡入 + 自下而上 2% 位移。 */
private const val ENTER_MILLIS = 240
private const val EXIT_MILLIS = 160
private const val SLIDE_FRACTION = 0.02f

/** 预测性返回手势进行中，栈顶页面的最大缩小 / 变淡幅度。 */
private const val BACK_SCALE_DELTA = 0.06f
private const val BACK_ALPHA_DELTA = 0.30f

/**
 * 每个页面独享的返回键分发器：页面内部的 `BackHandler` 注册到这里而不是 Activity，
 * 这样被压在栈下面（仍保持组合以保留滚动位置与页面状态）的页面不会拦截系统返回键；
 * 只有栈顶页面的 `BackHandler` 会被壳层转发。
 */
private class ShellEntryBackOwner(
    private val parent: LifecycleOwner,
    onEnabledChanged: (Boolean) -> Unit
) : OnBackPressedDispatcherOwner {
    override val onBackPressedDispatcher: OnBackPressedDispatcher =
        OnBackPressedDispatcher(null) { enabled -> onEnabledChanged(enabled) }

    override val lifecycle: Lifecycle
        get() = parent.lifecycle
}

/** 页面栈的转场与返回键状态。 */
@Stable
internal class ShellStackState {
    private var entries: List<ShellStackEntry> = emptyList()
    private var initialized = false

    /** 正在淡入的页面。 */
    var enteringKey by mutableStateOf<String?>(null)
        private set

    /** 压栈淡入期间仍需绘制在下方的旧栈顶（仍在栈内）。 */
    var enterUnderKey by mutableStateOf<String?>(null)
        private set

    /**
     * 换根（Tab 切换 / `go`）淡入期间垫在下方的旧页面（已不在栈内）。
     * Flutter 的 Navigator 在新页面的进入动画结束前不会移除被替换的旧页面，新页面是盖着旧页面淡入的。
     */
    var underlay by mutableStateOf<ShellStackEntry?>(null)
        private set
    var enterAnim by mutableStateOf(Animatable(1f))
        private set

    /** 正在淡出的已出栈页面。 */
    var exiting by mutableStateOf<ShellStackEntry?>(null)
        private set
    var exitAnim by mutableStateOf(Animatable(0f))
        private set

    /** 出栈时冻结的预测性返回进度，保证手势松手后动画连续。 */
    var exitFrozenBack = 0f
        private set

    /** 壳层在提交预测性返回前写入，供下一次出栈读取。 */
    var pendingFrozenBack = 0f

    private val backOwners = HashMap<String, ShellEntryBackOwner>()
    private val backEnabled = mutableStateMapOf<String, Boolean>()

    /** 需要释放保存状态的页面 key（由宿主在组合后处理）。 */
    val removedKeys = mutableStateOf<List<String>>(emptyList())

    val topKey: String?
        get() = entries.lastOrNull()?.key

    /** 栈顶页面是否注册了启用中的 `BackHandler`。 */
    val topHasBackCallbacks: Boolean
        get() = topKey?.let { backEnabled[it] } == true

    /** 把系统返回键转发给栈顶页面自己的 `BackHandler`。 */
    fun dispatchBackToTop() {
        topKey?.let { backOwners[it] }?.onBackPressedDispatcher?.onBackPressed()
    }

    fun backOwnerFor(key: String, parent: LifecycleOwner): OnBackPressedDispatcherOwner =
        backOwners.getOrPut(key) {
            ShellEntryBackOwner(parent) { enabled -> backEnabled[key] = enabled }
        }

    /** 在组合阶段同步比对新旧页面栈，决定转场（避免新页面先以不透明状态闪一帧）。 */
    fun update(next: List<ShellStackEntry>) {
        if (!initialized) {
            initialized = true
            entries = next
            return
        }
        val prev = entries
        if (prev.size == next.size && prev.indices.all { prev[it].key == next[it].key }) return
        entries = next

        val nextKeys = next.mapTo(HashSet()) { it.key }
        val prevKeys = prev.mapTo(HashSet()) { it.key }
        val prevTop = prev.lastOrNull()
        val nextTop = next.lastOrNull()
        val oldTransient = listOfNotNull(exiting, underlay)
        var exitingNow: ShellStackEntry? = null
        var underlayNow: ShellStackEntry? = null

        if (prevTop != null && nextTop != null && prevTop.key != nextTop.key) {
            when {
                // 压栈：新页面淡入，旧栈顶留在下方。
                prevTop.key in nextKeys -> {
                    enteringKey = nextTop.key
                    enterUnderKey = prevTop.key
                    enterAnim = Animatable(0f)
                }
                // 出栈：旧栈顶淡出，露出下方页面。
                nextTop.key in prevKeys -> {
                    enteringKey = null
                    enterUnderKey = null
                    exitingNow = prevTop
                    exitFrozenBack = pendingFrozenBack
                    exitAnim = Animatable(1f)
                }
                // 换根（Tab 切换 / `go`）：新页面盖着旧页面淡入。
                else -> {
                    enteringKey = nextTop.key
                    enterUnderKey = null
                    underlayNow = prevTop
                    enterAnim = Animatable(0f)
                }
            }
        } else {
            enteringKey = null
            enterUnderKey = null
        }
        pendingFrozenBack = 0f
        exiting = exitingNow
        underlay = underlayNow

        val keep = HashSet(nextKeys)
        exitingNow?.let { keep += it.key }
        underlayNow?.let { keep += it.key }
        val toRelease = (prev.map { it.key } + oldTransient.map { it.key }).filter { it !in keep }.distinct()
        if (toRelease.isNotEmpty()) removedKeys.value = removedKeys.value + toRelease
    }

    fun finishEnter(anim: Animatable<Float, AnimationVector1D>) {
        if (enterAnim !== anim) return
        enteringKey = null
        enterUnderKey = null
        underlay?.let { old ->
            if (entries.none { it.key == old.key }) removedKeys.value = removedKeys.value + old.key
        }
        underlay = null
    }

    fun finishExit(anim: Animatable<Float, AnimationVector1D>) {
        if (exitAnim !== anim) return
        exiting?.let { old ->
            if (entries.none { it.key == old.key }) removedKeys.value = removedKeys.value + old.key
        }
        exiting = null
        exitFrozenBack = 0f
    }

    /** 页面是否仍在栈内或处于转场中（仍需保留其状态）。 */
    fun isAlive(key: String): Boolean =
        entries.any { it.key == key } || exiting?.key == key || underlay?.key == key

    fun release(key: String) {
        backOwners.remove(key)
        backEnabled.remove(key)
    }
}

/**
 * 自维护的页面栈宿主（不依赖 navigation-compose）。
 *
 * - 栈内所有页面保持组合（等价 Flutter 路由的 `maintainState`），返回时滚动位置与页面内状态原样保留；
 *   非可见页面不参与摆放与绘制。
 * - 转场对应 Flutter `_fadePage`：新页面 240ms `easeOutCubic` 淡入并自下而上位移 2%，返回时 160ms 反向播放。
 * - [backProgress] 为预测性返回手势进度（0…1）：手势进行中栈顶页面随之缩小变淡，露出下方页面。
 */
@Composable
internal fun ShellPageStack(
    entries: List<ShellStackEntry>,
    stackState: ShellStackState,
    backProgress: () -> Float,
    modifier: Modifier = Modifier,
    content: @Composable (ShellStackEntry) -> Unit
) {
    val canvas = FilmlyTheme.colors.canvas
    val holder = rememberSaveableStateHolder()
    val lifecycleOwner = LocalLifecycleOwner.current
    val focusManager = LocalFocusManager.current

    stackState.update(entries)

    val enterAnim = stackState.enterAnim
    LaunchedEffect(enterAnim) {
        if (enterAnim.value < 1f) {
            enterAnim.animateTo(1f, tween(ENTER_MILLIS, easing = LinearEasing))
        }
        stackState.finishEnter(enterAnim)
    }
    val exitAnim = stackState.exitAnim
    LaunchedEffect(exitAnim) {
        if (exitAnim.value > 0f) {
            exitAnim.animateTo(0f, tween(EXIT_MILLIS, easing = LinearEasing))
        }
        stackState.finishExit(exitAnim)
    }

    // 页面切换时收起键盘焦点（等价 Flutter 路由切换时旧页面 FocusScope 失焦）。
    val topKey = entries.lastOrNull()?.key
    LaunchedEffect(topKey) { focusManager.clearFocus() }

    // 已彻底离开的页面：释放保存的状态与返回键分发器（同一个 key 若又回到栈里则保留）。
    val removed = stackState.removedKeys.value
    LaunchedEffect(removed) {
        if (removed.isNotEmpty()) {
            removed.forEach { key ->
                if (!stackState.isAlive(key)) {
                    holder.removeState(key)
                    stackState.release(key)
                }
            }
            stackState.removedKeys.value = stackState.removedKeys.value - removed.toSet()
        }
    }

    val exiting = stackState.exiting
    val underlay = stackState.underlay
    val renderList = buildList {
        if (underlay != null && entries.none { it.key == underlay.key }) add(underlay)
        addAll(entries)
        if (exiting != null && entries.none { it.key == exiting.key }) add(exiting)
    }
    val underKey = if (entries.size >= 2) entries[entries.size - 2].key else null

    Box(modifier = modifier.fillMaxSize()) {
        for (entry in renderList) {
            key(entry.key) {
                val isTop = entry.key == topKey
                val isExiting = !isTop && exiting != null && entry.key == exiting.key
                val isUnderlay = !isTop && underlay != null && entry.key == underlay.key
                val isEntering = entry.key == stackState.enteringKey
                // 被压在下面的页面保持组合但对无障碍与 UI 测试不可见。
                val exposed = isTop || isExiting || isUnderlay || entry.key == stackState.enterUnderKey
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .then(if (exposed) Modifier else Modifier.clearAndSetSemantics { })
                        .layout { measurable, constraints ->
                            val placeable = measurable.measure(constraints)
                            layout(placeable.width, placeable.height) {
                                val visible = isExiting || isTop || isUnderlay ||
                                    entry.key == stackState.enterUnderKey ||
                                    (entry.key == underKey && backProgress() > 0f)
                                if (visible) placeable.place(0, 0)
                            }
                        }
                        .graphicsLayer {
                            when {
                                isExiting -> {
                                    val v = ShellEaseOutCubic.transform(stackState.exitAnim.value)
                                    val frozen = stackState.exitFrozenBack
                                    alpha = v * (1f - BACK_ALPHA_DELTA * frozen)
                                    translationY = (1f - v) * SLIDE_FRACTION * size.height
                                    val s = 1f - BACK_SCALE_DELTA * frozen
                                    scaleX = s
                                    scaleY = s
                                }
                                isEntering -> {
                                    val v = ShellEaseOutCubic.transform(stackState.enterAnim.value)
                                    alpha = v
                                    translationY = (1f - v) * SLIDE_FRACTION * size.height
                                }
                                isTop -> {
                                    val p = backProgress()
                                    if (p > 0f) {
                                        alpha = 1f - BACK_ALPHA_DELTA * p
                                        val s = 1f - BACK_SCALE_DELTA * p
                                        scaleX = s
                                        scaleY = s
                                    }
                                }
                            }
                        }
                        .background(canvas)
                        // 页面空白处的触摸不穿透到下方页面（转场期间新旧页面会同时存在）。
                        .pointerInput(Unit) { }
                ) {
                    val backOwner = remember(entry.key) { stackState.backOwnerFor(entry.key, lifecycleOwner) }
                    CompositionLocalProvider(LocalOnBackPressedDispatcherOwner provides backOwner) {
                        holder.SaveableStateProvider(entry.key) {
                            content(entry)
                        }
                    }
                }
            }
        }
    }
}
