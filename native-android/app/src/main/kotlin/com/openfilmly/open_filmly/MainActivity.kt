package com.openfilmly.open_filmly

import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import com.openfilmly.core.diagnostics.FilmlyCrashHandler
import com.openfilmly.core.diagnostics.FilmlyHangWatchdog
import com.openfilmly.core.diagnostics.FilmlyLog
import com.openfilmly.core.diagnostics.FilmlyLogCategory
import com.openfilmly.core.diagnostics.FilmlyLogLevel
import com.openfilmly.core.diagnostics.FilmlySentryClient
import java.io.File
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.ShellCommand
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.state.playerRestoreInstanceState
import com.openfilmly.open_filmly.state.playerSaveInstanceState
import com.openfilmly.open_filmly.state.setDebugLaunchArguments
import com.openfilmly.open_filmly.ui.OpenFilmlyAppRoot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/**
 * Open Filmly 原生 Android 主入口 Activity：edge-to-edge、单 Activity + Compose 壳层。
 *
 * Intent extras：
 * - `ui_testing`（Boolean）：以内存演示库启动，供 UI 测试使用；
 * - `debug_route`（String，仅 debug 构建）：启动直达路由，语法见 `state/AppStateDebugRoutes.kt`；
 * - `debug_theme`（String，仅 debug 构建）：`light` / `dark`，本次启动临时覆盖主题（不落库）。
 */
class MainActivity : ComponentActivity() {
    private lateinit var appState: AppState

    override fun onCreate(savedInstanceState: Bundle?) {
        // 透明系统栏；图标深浅由壳层随主题切换（见 `ShellSystemChrome`）。
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT)
        )
        super.onCreate(savedInstanceState)

        FilmlyLog.bootstrap(
            directory = File(applicationContext.filesDir, "Diagnostics"),
            platformTag = "android"
        ) { level, category, body ->
            val tag = "Filmly.${category.tag}"
            when (level) {
                FilmlyLogLevel.DEBUG -> Log.d(tag, body)
                FilmlyLogLevel.INFO, FilmlyLogLevel.NOTICE -> Log.i(tag, body)
                FilmlyLogLevel.WARNING -> Log.w(tag, body)
                FilmlyLogLevel.ERROR, FilmlyLogLevel.FAULT -> Log.e(tag, body)
            }
        }
        FilmlyCrashHandler.install()
        // 启动阶段先保持上报关闭，待 AppState 加载已保存的诊断配置（含用户关闭上报的选择）后再启用。
        FilmlySentryClient.shared.configure(dsn = "", enabled = false)
        val mainHandler = Handler(Looper.getMainLooper())
        FilmlyHangWatchdog.start(
            uiPoster = mainHandler::post,
            uiThreadProvider = { Looper.getMainLooper().thread }
        )

        val uiTesting = intent?.getBooleanExtra("ui_testing", false) == true
        appState = AppState(applicationContext, uiTestingSeed = uiTesting)
        appState.attachActivity(this)
        // 进程被系统回收后重建：恢复各 Tab 的导航栈与活动播放位置。
        appState.shell.restoreState(savedInstanceState?.getBundle(KEY_SHELL_STATE))
        appState.playerRestoreInstanceState(savedInstanceState?.getBundle(KEY_PLAYER_STATE))
        if (savedInstanceState == null) applyDebugExtras(intent)

        setContent {
            OpenFilmlyAppRoot(state = appState)
        }
    }

    override fun onStart() {
        super.onStart()
        FilmlyLog.info(FilmlyLogCategory.LIFECYCLE, "MainActivity onStart")
    }

    override fun onStop() {
        FilmlyLog.info(FilmlyLogCategory.LIFECYCLE, "MainActivity onStop")
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        applyDebugExtras(intent)
    }

    private fun applyDebugExtras(intent: Intent?) {
        if (!BuildConfig.DEBUG || intent == null) return
        appState.setDebugLaunchArguments(
            route = intent.getStringExtra("debug_route"),
            theme = intent.getStringExtra("debug_theme")
        )
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBundle(KEY_SHELL_STATE, appState.shell.saveState())
        appState.playerSaveInstanceState()?.let { outState.putBundle(KEY_PLAYER_STATE, it) }
    }

    /**
     * 外接键盘快捷键（Flutter `AppShell` 的 Shortcuts 表；Ctrl 与 Meta/⌘ 等价）：
     * F 全局搜索、K 命令面板、`,` 设置、1–4 首页 / 最近观看 / 电影 / 电视剧、Alt+← 返回、Esc 关闭浮层。
     * 在 Activity 层拦截，不依赖 Compose 焦点；播放器显示期间不生效（Flutter 的播放页不在 AppShell 内）。
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0 && handleShellShortcut(event)) {
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun handleShellShortcut(event: KeyEvent): Boolean {
        if (!::appState.isInitialized || appState.ui.value.playerTarget != null) return false
        val shell = appState.shell
        val primary = (event.isCtrlPressed || event.isMetaPressed) && !event.isAltPressed
        // 浮层 / 付费墙显示期间只响应关闭类按键（Flutter 的对话框在根 Navigator 上，AppShell 的快捷键此时不生效）。
        if (shell.showGlobalSearch || shell.showCommandPalette) {
            val closes = event.keyCode == KeyEvent.KEYCODE_ESCAPE ||
                (shell.showCommandPalette && primary && event.keyCode == KeyEvent.KEYCODE_K)
            if (closes) {
                shell.showGlobalSearch = false
                shell.showCommandPalette = false
            }
            return closes
        }
        if (shell.showAiProPaywall) {
            if (event.keyCode == KeyEvent.KEYCODE_ESCAPE) {
                shell.dismissAiProPaywall()
                return true
            }
            return false
        }
        val command: ShellCommand? = when {

            primary && !event.isShiftPressed -> when (event.keyCode) {
                KeyEvent.KEYCODE_F -> ShellCommand.OpenSearch
                KeyEvent.KEYCODE_K -> ShellCommand.ToggleCommandPalette
                KeyEvent.KEYCODE_COMMA -> ShellCommand.OpenSettings
                KeyEvent.KEYCODE_1 -> ShellCommand.Navigate(ShellRootItem.Home)
                KeyEvent.KEYCODE_2 -> ShellCommand.Navigate(ShellRootItem.Recent)
                KeyEvent.KEYCODE_3 -> ShellCommand.Navigate(ShellRootItem.Shelf(LibraryShelf.MOVIE))
                KeyEvent.KEYCODE_4 -> ShellCommand.Navigate(ShellRootItem.Shelf(LibraryShelf.TV))
                else -> null
            }

            event.isAltPressed && !event.isCtrlPressed && !event.isMetaPressed &&
                event.keyCode == KeyEvent.KEYCODE_DPAD_LEFT -> ShellCommand.Back

            else -> null
        }
        command ?: return false
        shell.perform(command)
        return true
    }

    override fun onDestroy() {
        appState.attachActivity(null)
        // 避免在主线程同步关闭活跃套接字导致 ANR，将代理停机放到后台 IO 线程执行。
        val proxy = appState.rangeProxy
        CoroutineScope(Dispatchers.IO).launch {
            runCatching { proxy.stop() }
        }
        super.onDestroy()
    }

    private companion object {
        const val KEY_SHELL_STATE = "open_filmly.shell_state"
        const val KEY_PLAYER_STATE = "open_filmly.player_state"
    }
}
