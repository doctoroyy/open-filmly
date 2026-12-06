package com.openfilmly.open_filmly.ui.screens

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.openfilmly.core.models.Media
import com.openfilmly.open_filmly.playback.FilmlyVideoSurface
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot

/**
 * 全屏原生影院播放器页面（1:1 移植 Flutter `PlayerPage` 移动端形态）。
 *
 * 保持与 `ShellDestinations.kt` 中 `ShellPlayerContent` 完全兼容的入口签名；
 * 进入时在手机上锁定横屏 + 沉浸式隐藏系统栏 + 保持屏幕常亮，退出时立即恢复竖屏与系统栏。
 */
@Composable
fun PlayerScreen(
    media: Media,
    state: AppState,
    ui: AppUiSnapshot
) {
    val context = LocalContext.current
    val view = LocalView.current
    val activity = remember(context) { context.findActivity() }
    val configuration = LocalConfiguration.current
    val isPhone = configuration.smallestScreenWidthDp < 600
    val isLandscape = configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
    val isPortraitInline = isPhone && !isLandscape
    val target = ui.playerTarget
    val sessionKey = target?.sessionId ?: 0L

    // 平台行为：默认保持竖屏并允许自由横竖旋转；横屏时隐藏系统栏全屏沉浸，退出即刻恢复竖屏与系统栏。
    DisposableEffect(activity, isPhone) {
        val window = activity?.window
        if (window != null) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        if (activity != null && isPhone) {
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }
        onDispose {
            if (window != null) {
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                WindowCompat.getInsetsController(window, view).show(WindowInsetsCompat.Type.systemBars())
                val attrs = window.attributes
                if (attrs.screenBrightness != WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE) {
                    attrs.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    window.attributes = attrs
                }
            }
            if (activity != null) {
                activity.requestedOrientation = if (isPhone) {
                    ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                } else {
                    ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                }
            }
        }
    }

    LaunchedEffect(activity, isPortraitInline) {
        val window = activity?.window ?: return@LaunchedEffect
        val controller = WindowCompat.getInsetsController(window, view)
        if (isPortraitInline) {
            controller.show(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        }
    }

    key(sessionKey, media.id, target?.episodeId) {
        val model = remember(sessionKey, media.id, target?.episodeId) {
            PlayerSessionModel(
                appState = state,
                baseMedia = media,
                initialEpisodeId = target?.episodeId,
                initialOffsetMs = target?.startOffsetMs,
                appContext = context.applicationContext,
                activity = activity
            )
        }

        LaunchedEffect(model) {
            model.start(target?.episodeId)
        }

        DisposableEffect(model) {
            onDispose { model.disposeWithoutBack() }
        }

        // 前后台切换：切后台自动暂停并落盘进度，回前台恢复播放。
        val lifecycleOwner = LocalLifecycleOwner.current
        DisposableEffect(lifecycleOwner, model) {
            val observer = LifecycleEventObserver { _, event ->
                when (event) {
                    Lifecycle.Event.ON_PAUSE, Lifecycle.Event.ON_STOP -> model.onAppPaused()
                    Lifecycle.Event.ON_RESUME -> model.onAppResumed()
                    else -> Unit
                }
            }
            lifecycleOwner.lifecycle.addObserver(observer)
            onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
        }

        val toggleFullscreen: () -> Unit = {
            if (activity != null && isPhone) {
                activity.requestedOrientation = if (isLandscape) {
                    ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                } else {
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                }
            }
        }

        // 系统返回键优先收起伴看弹层 / 面板，横屏先退回竖屏，再退出播放器。
        BackHandler {
            when {
                model.companionRequest != null -> model.dismissCompanion()
                model.anySidePanelOpen -> model.closeAllSidePanels()
                isPhone && isLandscape -> toggleFullscreen()
                else -> model.handleBack()
            }
        }

        // 外挂字幕文件选择器（.srt / .ass / .ssa / .vtt / .sub / .sup / .idx）。
        val subtitlePicker = rememberLauncherForActivityResult(
            contract = ActivityResultContracts.OpenDocument()
        ) { uri ->
            if (uri != null) {
                model.importSubtitleFromContentUri(uri)
            } else {
                model.scheduleHideControls()
            }
        }

        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black)
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                if (isPortraitInline) {
                    Spacer(
                        modifier = Modifier
                            .fillMaxWidth()
                            .windowInsetsPadding(WindowInsets.statusBars)
                    )
                }

                // 1. 单一持续视频宿主（竖屏 16:9 与横屏全屏无缝切换，绝不重建播放引擎）
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .then(
                            if (isPortraitInline) Modifier.aspectRatio(16f / 9f)
                            else Modifier.fillMaxSize()
                        )
                        .background(Color.Black)
                ) {
                    FilmlyVideoSurface(
                        engine = model.activeEngine,
                        modifier = Modifier.fillMaxSize()
                    )

                    // 2. 移动端手势层、HUD、顶底栏、锁屏与右侧毛玻璃抽屉
                    PlayerMobileChrome(
                        model = model,
                        isPhone = isPhone,
                        isPortraitInline = isPortraitInline,
                        onToggleFullscreen = toggleFullscreen,
                        onRequestSubtitleImport = {
                            subtitlePicker.launch(arrayOf("*/*"))
                        }
                    )
                }

                if (isPortraitInline) {
                    PlayerPortraitInfoPanel(
                        model = model,
                        onRequestSubtitleImport = {
                            subtitlePicker.launch(arrayOf("*/*"))
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                    )
                }
            }

            // 3. 防剧透 AI 伴看底部弹层
            PlayerCompanionOverlay(
                model = model,
                state = state,
                ui = ui
            )
        }
    }
}

private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}
