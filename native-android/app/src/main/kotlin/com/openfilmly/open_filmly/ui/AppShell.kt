package com.openfilmly.open_filmly.ui

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.graphics.drawable.ColorDrawable
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ShellController
import com.openfilmly.open_filmly.state.runDebugLaunchRoutesIfNeeded
import com.openfilmly.open_filmly.state.runStartupScanIfNeeded
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyFloatingDock
import com.openfilmly.open_filmly.ui.design.FilmlyPalettes
import com.openfilmly.open_filmly.ui.design.FilmlyShadow
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyThemeProvider
import com.openfilmly.open_filmly.ui.design.FilmlyToast
import com.openfilmly.open_filmly.ui.design.LocalFilmlyUsesSidebarLayout
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import com.openfilmly.open_filmly.ui.design.resolveFilmlyColors
import com.openfilmly.open_filmly.ui.shell.ShellAiProPaywallHost
import com.openfilmly.open_filmly.ui.shell.ShellDestinationContent
import com.openfilmly.open_filmly.ui.shell.ShellEaseOutCubic
import com.openfilmly.open_filmly.ui.shell.ShellGlobalOverlayHost
import com.openfilmly.open_filmly.ui.shell.ShellPageStack
import com.openfilmly.open_filmly.ui.shell.ShellPlayerContent
import com.openfilmly.open_filmly.ui.shell.ShellRootContent
import com.openfilmly.open_filmly.ui.shell.ShellSidebar
import com.openfilmly.open_filmly.ui.shell.ShellStackEntry
import com.openfilmly.open_filmly.ui.shell.ShellStackState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * 应用外壳（对应 Flutter `lib/features/shell/app_shell.dart` + `lib/core/router/app_router.dart`）：
 *
 * - 手机 / 窄屏：4 个一级 Tab + 悬浮胶囊坞站，坞站只在 Tab 根页面显示；每个 Tab 自带返回栈。
 * - 宽屏（最短边 ≥ 600 且宽 ≥ 840）：212dp 侧边栏 + 0.5 分隔线 + 内容区。
 * - 全局搜索、命令面板、AI Pro 付费墙、Snackbar、「正在打开…」加载层都作为壳层之上的浮层呈现。
 * - 系统返回键 / 预测性返回统一在这里处理（→ `shellGoBack()`）；页面自己的 `BackHandler` 只在位于栈顶时生效。
 * - 启动后自动扫描 / 补全元数据 / 静默建立智能索引。
 */
@Composable
fun OpenFilmlyAppRoot(state: AppState) {
    val ui by state.ui.collectAsState()
    val shell = state.shell
    val colors = resolveFilmlyColors(shell.debugThemeOverride ?: ui.themeMode)
    val playerActive = ui.playerTarget != null

    FilmlyThemeProvider(colors = colors) {
        ShellSystemChrome(colors = colors, playerActive = playerActive)

        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .background(colors.canvas)
        ) {
            // 手机端（最短边 < 600）即使在横屏过渡帧也绝不切出侧边栏。
            val isPhone = LocalConfiguration.current.smallestScreenWidthDp < 600
            val useSidebar = !isPhone && maxWidth >= 840.dp
            // 布局跨越断点时同步迁移导航状态（在读取导航状态之前完成，避免错位一帧）。
            if (Snapshot.withoutReadObservation { shell.usesSidebarLayout } != useSidebar) {
                shell.applySidebarLayout(useSidebar)
            }

            ShellOrientationLock(isPhone = isPhone, playerActive = playerActive)

            CompositionLocalProvider(LocalFilmlyUsesSidebarLayout provides useSidebar) {
                ShellLayout(state = state, ui = ui, useSidebar = useSidebar)

                ShellToastHost(shell = shell, useSidebar = useSidebar)
                ShellGlobalOverlayHost(state = state, ui = ui)
                ShellAiProPaywallHost(state = state, ui = ui)
            }

            // 播放器盖在整个壳层之上（Flutter 的 `/player` 挂在根 Navigator 上，不经过 AppShell）。
            if (playerActive) {
                BackHandler { state.closePlayer() }
                FilmlyThemeProvider(colors = FilmlyPalettes.CinemaDark) {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(Color.Black)
                            .pointerInput(Unit) { detectTapGestures { } }
                    ) {
                        ShellPlayerContent(state = state, ui = ui)
                    }
                    // 伴看面板里点「解锁」时，付费墙要盖在全屏播放器之上。
                    ShellAiProPaywallHost(state = state, ui = ui)
                }
            }

            ShellPlayerLaunchLoadingHost(visible = shell.playerLaunchDepth > 0)
        }
    }

    // 调试直达路由：首帧后执行；应用已在运行时收到新的调试 intent 也会再执行。
    LaunchedEffect(state, shell.debugRouteEpoch) { state.runDebugLaunchRoutesIfNeeded() }
    LaunchedEffect(state) { state.runStartupScanIfNeeded() }
}

// ───────────────────────────── 布局：侧边栏（宽屏）/ 悬浮坞站（手机） ─────────────────────────────

/**
 * 两种布局共用同一个页面栈调用点：折叠屏展开 / 平板分屏跨越 840 断点时，
 * 页面栈（各页面的滚动位置与页面内状态）原样保留，只是外面多出或少掉侧边栏与坞站。
 */
@Composable
private fun ShellLayout(state: AppState, ui: AppUiSnapshot, useSidebar: Boolean) {
    val c = FilmlyTheme.colors
    val shell = state.shell

    Box(modifier = Modifier.fillMaxSize()) {
        Row(modifier = Modifier.fillMaxSize()) {
            if (useSidebar) {
                ShellSidebar(state = state, ui = ui)
                // Flutter `VerticalDivider(width: 1, thickness: 0.5, color: t.divider)`
                Box(
                    modifier = Modifier
                        .fillMaxHeight()
                        .width(1.dp)
                        .drawBehind {
                            drawLine(
                                color = c.divider,
                                start = Offset(size.width / 2f, 0f),
                                end = Offset(size.width / 2f, size.height),
                                strokeWidth = 0.5.dp.toPx()
                            )
                        }
                )
            }
            ShellNavigationStack(
                state = state,
                ui = ui,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .then(
                        // 左侧安全区（横屏刘海）已由侧边栏吃掉，内容区不再重复避让。
                        if (useSidebar) {
                            Modifier.consumeWindowInsets(
                                WindowInsets.systemBars.union(WindowInsets.displayCutout)
                                    .only(WindowInsetsSides.Start)
                            )
                        } else {
                            Modifier
                        }
                    )
            )
        }

        // 仅在 4 个一级 Tab 根页面显示底部悬浮坞站；进入详情页、分类页、设置、SMB 浏览、Agent 对话等
        // 二级页面后隐藏，避免坞站遮挡输入框与底部操作栏。侧边栏布局下不显示。
        AnimatedVisibility(
            visible = shell.isOnRootTabPage,
            enter = fadeIn(tween(180)),
            exit = fadeOut(tween(120)),
            modifier = Modifier.align(Alignment.BottomCenter)
        ) {
            Box(
                modifier = Modifier.fillMaxWidth(),
                contentAlignment = Alignment.BottomCenter
            ) {
                // 底部柔和渐隐遮罩，让滚动经过 Dock 的海报柔顺淡出。
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(112.dp)
                        .background(
                            androidx.compose.ui.graphics.Brush.verticalGradient(
                                0f to c.canvas.copy(alpha = 0f),
                                0.72f to c.canvas.copy(alpha = 0.86f),
                                1f to c.canvas.copy(alpha = 0.96f)
                            )
                        )
                )
                FilmlyFloatingDock(
                    selectedTab = shell.selectedDockTab,
                    onSelectTab = { state.shellSelectDockTab(it) }
                )
            }
        }
    }
}

// ───────────────────────────── 页面栈 + 系统返回 ─────────────────────────────

@Composable
private fun ShellNavigationStack(state: AppState, ui: AppUiSnapshot, modifier: Modifier = Modifier) {
    val shell = state.shell
    val stackState = remember { ShellStackState() }
    val scope = rememberCoroutineScope()
    val backProgress = remember { Animatable(0f) }

    val root = shell.currentRoot
    val path = shell.currentPath
    val entries = remember(root, path) {
        val rootKey = "r:${root.route}"
        buildList {
            add(ShellStackEntry(key = rootKey, root = root))
            path.forEachIndexed { index, destination ->
                add(ShellStackEntry(key = "$rootKey#$index:${destination.route}", destination = destination))
            }
        }
    }

    ShellPageStack(
        entries = entries,
        stackState = stackState,
        backProgress = { backProgress.value },
        modifier = modifier.semantics { testTag = "shell_page_stack" }
    ) { entry ->
        when {
            entry.destination != null -> ShellDestinationContent(entry.destination, state, ui)
            entry.root != null -> ShellRootContent(entry.root, state, ui)
        }
    }

    // 系统返回键 / 预测性返回：
    // 1. 栈顶页面自己注册了 BackHandler（未保存的表单、选择模式、展开的面板…）→ 交给页面；
    // 2. 有上一页 → 出栈，手势进行中栈顶页面随进度缩小变淡露出下一页；
    // 3. 位于非首页的根页面 → 回到首页（`context.go('/')`）；
    // 4. 已在首页根页面 → 不拦截，交还系统（退到桌面，带系统的预测性返回动画）。
    val pageHandlesBack = stackState.topHasBackCallbacks
    PredictiveBackHandler(enabled = pageHandlesBack || shell.handlesSystemBack) { progress ->
        val animateGesture = !pageHandlesBack && shell.canPop
        try {
            progress.collect { event ->
                if (animateGesture) backProgress.snapTo(event.progress)
            }
            if (pageHandlesBack) {
                stackState.dispatchBackToTop()
            } else {
                stackState.pendingFrozenBack = backProgress.value
                state.shellGoBack()
            }
            backProgress.snapTo(0f)
        } catch (cancelled: CancellationException) {
            // 手势中途取消：回弹到原位。
            scope.launch { backProgress.animateTo(0f, tween(160, easing = ShellEaseOutCubic)) }
            throw cancelled
        }
    }
}

// ───────────────────────────── Snackbar（`ScaffoldMessenger.showSnackBar`） ─────────────────────────────

@Composable
private fun ShellToastHost(shell: ShellController, useSidebar: Boolean) {
    val message = shell.toastMessage
    val serial = shell.toastSerial
    LaunchedEffect(serial, message) {
        if (message == null) return@LaunchedEffect
        delay(4_000)
        if (shell.toastSerial == serial) shell.dismissToast()
    }

    val imeVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    // 手机 Tab 根页面上 Snackbar 位于悬浮坞站之上；键盘弹出时坞站被键盘遮住，Snackbar 贴在键盘上方。
    val bottomGap = when {
        useSidebar -> 16.dp
        shell.isOnRootTabPage && !imeVisible -> 80.dp
        else -> 12.dp
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .windowInsetsPadding(WindowInsets.safeDrawing)
            .padding(horizontal = if (useSidebar) 16.dp else 12.dp)
            .padding(bottom = bottomGap),
        contentAlignment = Alignment.BottomCenter
    ) {
        AnimatedContent(
            targetState = message,
            transitionSpec = {
                (fadeIn(tween(250)) + slideInVertically(tween(250)) { it / 2 }) togetherWith
                    (fadeOut(tween(180)) + slideOutVertically(tween(180)) { it / 2 }) using
                    SizeTransform(clip = false)
            },
            contentAlignment = Alignment.BottomCenter,
            label = "shellToast"
        ) { text ->
            if (text != null) {
                FilmlyToast(
                    message = text,
                    modifier = Modifier
                        .widthIn(max = if (useSidebar) 440.dp else 560.dp)
                        .semantics { testTag = "shell_toast" }
                        // 向下轻扫关闭（Flutter SnackBar 的默认关闭方向）。
                        .pointerInput(Unit) {
                            var dragged = 0f
                            detectVerticalDragGestures(
                                onDragStart = { dragged = 0f },
                                onDragEnd = { if (dragged > 24.dp.toPx()) shell.dismissToast() }
                            ) { _, amount -> dragged += amount }
                        }
                )
            } else {
                Spacer(Modifier.size(0.dp))
            }
        }
    }
}

// ───────────────────────────── 「正在打开…」播放启动加载层（`withPlayerLaunchLoading`） ─────────────────────────────

@Composable
private fun ShellPlayerLaunchLoadingHost(visible: Boolean) {
    AnimatedVisibility(visible = visible, enter = fadeIn(tween(150)), exit = fadeOut(tween(150))) {
        // 加载期间不可取消：拦截触摸与返回键（`barrierDismissible: false` + `PopScope(canPop: false)`）。
        BackHandler { }
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.28f))
                .pointerInput(Unit) { detectTapGestures { } },
            contentAlignment = Alignment.Center
        ) {
            val shape = RoundedCornerShape(16.dp)
            Column(
                modifier = Modifier
                    .filmlyShadow(
                        listOf(FilmlyShadow(Color.Black.copy(alpha = 0.35f), 24.dp, offsetY = 8.dp)),
                        shape
                    )
                    .background(Color(0xF01C1C1E), shape)
                    .padding(horizontal = 28.dp, vertical = 22.dp),
                horizontalAlignment = Alignment.CenterHorizontally
            ) {
                CircularProgressIndicator(
                    modifier = Modifier.size(36.dp),
                    color = Color.White,
                    strokeWidth = 3.dp,
                    trackColor = Color.White.copy(alpha = 0.24f)
                )
                Spacer(Modifier.height(14.dp))
                Text(
                    text = "正在打开…",
                    color = Color.White,
                    style = filmlyTextStyle(14, FontWeight.Medium)
                )
            }
        }
    }
}

// ───────────────────────────── 系统栏 / 屏幕方向 ─────────────────────────────

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

/**
 * 状态栏 / 导航栏图标深浅随主题切换（Flutter `AnnotatedRegion<SystemUiOverlayStyle>`），系统栏背景保持透明；
 * 同时把窗口背景设为画布色，键盘收放、转场露底时不会闪出别的颜色。
 * 播放器显示期间系统栏交给播放页（沉浸式 + 浅色图标）。
 */
@Composable
private fun ShellSystemChrome(colors: FilmlyColors, playerActive: Boolean) {
    val view = LocalView.current
    val activity = LocalContext.current.findActivity() ?: return
    DisposableEffect(activity, colors.isDark, playerActive) {
        val window = activity.window
        val lightIcons = colors.isDark || playerActive
        window.setBackgroundDrawable(
            ColorDrawable(if (playerActive) android.graphics.Color.BLACK else colors.canvas.toArgb())
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // 三键导航时不要系统自动加半透明衬底。
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        WindowCompat.getInsetsController(window, view).apply {
            isAppearanceLightStatusBars = !lightIcons
            isAppearanceLightNavigationBars = !lightIcons
        }
        onDispose { }
    }
}

/**
 * 手机端非播放页锁定竖屏（Flutter `main.dart`：最短边 < 600 时 `setPreferredOrientations([portraitUp])`），
 * 避免退出横屏播放器后卡在横屏；平板 / 折叠屏展开态保持自由旋转。播放期间方向交给播放页控制。
 */
@Composable
private fun ShellOrientationLock(isPhone: Boolean, playerActive: Boolean) {
    val activity = LocalContext.current.findActivity() ?: return
    LaunchedEffect(activity, isPhone, playerActive) {
        if (playerActive) return@LaunchedEffect
        val wanted = if (isPhone) {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        } else {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        if (activity.requestedOrientation != wanted) activity.requestedOrientation = wanted
    }
}
