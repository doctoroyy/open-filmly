package com.openfilmly.open_filmly

import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.ui.OpenFilmlyAppRoot

/**
 * Open Filmly 纯原生 Android 主入口 Activity（Edge-to-Edge 沉浸式渲染）。
 */
class MainActivity : ComponentActivity() {
    private lateinit var appState: AppState

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uiTesting = intent?.getBooleanExtra("ui_testing", false) == true
        appState = AppState(applicationContext, uiTestingSeed = uiTesting)
        appState.attachActivity(this)

        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT)
        )

        setContent {
            val ui by appState.ui.collectAsState()
            val isLight = ui.themeMode.equals("light", ignoreCase = true)

            LaunchedEffect(isLight) {
                val style = if (isLight) {
                    SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                } else {
                    SystemBarStyle.dark(Color.TRANSPARENT)
                }
                enableEdgeToEdge(statusBarStyle = style, navigationBarStyle = style)
            }

            OpenFilmlyAppRoot(state = appState)
        }
    }

    override fun onDestroy() {
        appState.attachActivity(null)
        appState.rangeProxy.stop()
        super.onDestroy()
    }
}
