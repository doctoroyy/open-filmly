package com.openfilmly.desktop

import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.WindowPlacement
import androidx.compose.ui.window.WindowPosition
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.Media
import com.openfilmly.desktop.platform.DesktopSqlDriver
import com.openfilmly.desktop.platform.DesktopWindowChrome
import com.openfilmly.desktop.state.DesktopAppState
import com.openfilmly.desktop.state.DesktopPlaybackSession
import com.openfilmly.desktop.state.DesktopRoute
import com.openfilmly.core.diagnostics.FilmlyHangWatchdog
import com.openfilmly.desktop.ui.DesktopAppShell
import com.openfilmly.desktop.ui.DesktopPlayerOverlay
import kotlinx.coroutines.delay
import java.util.concurrent.atomic.AtomicReference
import javax.swing.SwingUtilities
import kotlinx.coroutines.runBlocking
import org.jetbrains.skia.EncodedImageFormat
import java.awt.Dimension
import java.io.File

/**
 * Open Filmly Windows / JVM 桌面客户端入口。
 * 支持正常 GUI 启动以及 `--smoke-render-dir=<dir>` 离屏渲染冒烟截图验收。
 */
fun main(args: Array<String>) {
    val smokeDir = args.firstOrNull { it.startsWith("--smoke-render-dir=") }
        ?.substringAfter("=")
        ?.trim()
        ?.takeIf { it.isNotEmpty() }

    if (smokeDir != null) {
        runSmokeRender(File(smokeDir))
        return
    }

    val state = DesktopAppState()
    val edtThreadRef = AtomicReference<Thread?>(null)
    FilmlyHangWatchdog.start(
        uiPoster = { task ->
            SwingUtilities.invokeLater {
                if (edtThreadRef.get() == null) {
                    edtThreadRef.set(Thread.currentThread())
                }
                task.run()
            }
        },
        uiThreadProvider = { edtThreadRef.get() }
    )
    application {
        val ui by state.ui.collectAsState()
        val windowState = rememberWindowState(
            size = DpSize(1280.dp, 800.dp),
            position = WindowPosition(androidx.compose.ui.Alignment.Center)
        )
        var focusPlayerRequest by remember { mutableStateOf(0) }

        Window(
            onCloseRequest = {
                state.closePlayer()
                state.shutdown()
                exitApplication()
            },
            state = windowState,
            title = "Open Filmly"
        ) {
            LaunchedEffect(Unit) {
                window.minimumSize = Dimension(960, 640)
            }
            val isDark = !ui.config.themeMode.equals("light", ignoreCase = true)
            LaunchedEffect(isDark) {
                DesktopWindowChrome.applyWindowDarkMode(window, isDark)
            }
            DesktopAppShell(
                state = state,
                onBringPlayerToFront = { focusPlayerRequest += 1 }
            )
        }

        // 独立桌面播放窗口：拥有隔离的 WindowState（全屏 / 置顶 / 尺寸均不污染主窗口）。
        val activeSession = ui.playback
        if (activeSession != null) {
            val playerWindowState = rememberWindowState(
                size = DpSize(1120.dp, 680.dp),
                position = WindowPosition(androidx.compose.ui.Alignment.Center)
            )
            var alwaysOnTop by remember { mutableStateOf(false) }
            val cleanTitle = TitleCleanup.cleanDisplayTitle(activeSession.displayTitle)
            Window(
                onCloseRequest = {
                    alwaysOnTop = false
                    state.closePlayer()
                },
                state = playerWindowState,
                title = if (cleanTitle.isBlank()) "播放器" else "$cleanTitle — 播放器",
                alwaysOnTop = alwaysOnTop
            ) {
                LaunchedEffect(Unit) {
                    window.minimumSize = Dimension(720, 420)
                    DesktopWindowChrome.applyWindowDarkMode(window, true)
                }
                LaunchedEffect(focusPlayerRequest, activeSession.media.id, activeSession.episode?.id) {
                    window.toFront()
                    window.requestFocus()
                }
                val isFullScreen = playerWindowState.placement == WindowPlacement.Fullscreen
                DesktopPlayerOverlay(
                    state = state,
                    ui = ui,
                    session = activeSession,
                    isFullScreen = isFullScreen,
                    onToggleFullScreen = {
                        playerWindowState.placement = if (isFullScreen) {
                            WindowPlacement.Floating
                        } else {
                            WindowPlacement.Fullscreen
                        }
                    },
                    onExitFullScreen = {
                        if (isFullScreen) {
                            playerWindowState.placement = WindowPlacement.Floating
                        }
                    },
                    alwaysOnTop = alwaysOnTop,
                    onToggleAlwaysOnTop = { alwaysOnTop = !alwaysOnTop }
                )
            }
        }
    }
}

private fun runSmokeRender(outputDir: File) {
    outputDir.mkdirs()
    val tmpDir = File(outputDir, ".smoke_db").apply { mkdirs() }
    val state = DesktopAppState(
        appDataDir = tmpDir,
        autoInitialize = false
    )
    runBlocking {
        state.seedSmokeRenderState()
    }

    fun captureScene(fileName: String) {
        val scene = ImageComposeScene(
            width = 1280,
            height = 800,
            density = Density(1f),
            content = { DesktopAppShell(state) }
        )
        try {
            val image = scene.render(nanoTime = 1_000_000L)
            val bytes = image.encodeToData(EncodedImageFormat.PNG)?.bytes
                ?: error("无法编码离屏渲染 PNG：$fileName")
            File(outputDir, fileName).writeBytes(bytes)
        } finally {
            scene.close()
        }
    }

    // 1. 暗色首页
    state.selectRoot(DesktopRoute.Home)
    state.setThemeMode("dark")
    captureScene("01_home_dark.png")

    // 2. 浅色首页
    state.setThemeMode("light")
    captureScene("02_home_light.png")

    // 3. 作品详情页（无图紧凑头区）
    state.setThemeMode("dark")
    state.pushRoute(DesktopRoute.Detail("demo-3"))
    runBlocking {
        state.refreshLibrarySnapshot()
        delay(60)
    }
    captureScene("03_detail_no_artwork.png")

    // 4. 设置页（含目录管理与法律/LGPL入口）
    state.selectRoot(DesktopRoute.Config)
    captureScene("04_settings_legal.png")

    // 5. 桌面播放器暖琥珀控制层
    runBlocking {
        val firstMedia = state.ui.value.library.rawMedia.first()
        state.playMedia(firstMedia, startOffsetMs = 600_000L)
        repeat(40) {
            if (state.ui.value.playback != null) return@repeat
            delay(25)
        }
    }
    captureScene("05_player_overlay.png")
    tmpDir.deleteRecursively()
}
