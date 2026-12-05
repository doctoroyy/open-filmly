package com.openfilmly.open_filmly

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.provider.MediaStore
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.io.FileOutputStream

@RunWith(AndroidJUnit4::class)
class OpenFilmlyComposeUiTests {

    @get:Rule
    val composeRule = createEmptyComposeRule()

    private lateinit var screenshotDir: File

    @Before
    fun cleanAppStateAndPrepareScreenshots() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        File(ctx.filesDir, "filmly_db").deleteRecursively()
        ctx.getSharedPreferences("filmly_secure_vault", Context.MODE_PRIVATE).edit().clear().commit()

        screenshotDir = File(ctx.getExternalFilesDir(null), "screenshots").apply {
            deleteRecursively()
            mkdirs()
        }
    }

    @Test
    fun walkthroughAllScreensInDarkAndLightThemesCapturingScreenshots() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val launchIntent = Intent(ctx, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra("ui_testing", true)
        }

        ActivityScenario.launch<MainActivity>(launchIntent).use {
            // 1. 暗夜首页（CinemaDark）
            waitForTag("media_card_first")
            captureScreen("native_android_dark_home.png")

            // 2. 作品详情页
            tapTag("media_card_first")
            waitForTag("detail_back_btn")
            captureScreen("native_android_dark_detail.png")
            tapTag("detail_back_btn")

            // 3. 片源挂载页
            tapTag("dock_sources")
            waitForTag("sources_rescan_btn")
            captureScreen("native_android_dark_sources.png")

            // 4. 全库 FTS 检索与「问 Filmly」快捷入口
            tapTag("dock_search")
            waitForTag("fts_input_field")
            waitForTag("search_mode_picker_ask")
            captureScreen("native_android_dark_search.png")
            composeRule.onNodeWithTag("fts_input_field", useUnmergedTree = true).performTextInput("沙丘")
            composeRule.waitUntil(8_000L) {
                composeRule.onAllNodesWithText("沙丘2", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }
            composeRule.onNodeWithTag("fts_input_field", useUnmergedTree = true).performTextReplacement("")
            composeRule.waitForIdle()

            // 5. 「我的」档案馆页
            tapTag("dock_me")
            waitForTag("me_config_btn")
            captureScreen("native_android_dark_me.png")

            // 6. 暗色系统偏好设置页 & 11 家多模型 AI 服务商设置页（顶部设置齿轮不受底部悬浮坞站遮挡）
            tapTag("me_brand_settings_button")
            waitForTag("config_open_ai_settings")
            captureScreen("native_android_dark_config.png")

            tapTag("config_open_ai_settings")
            waitForTag("ai_provider_item_deepseek")
            tapTag("ai_provider_item_deepseek")
            captureScreen("native_android_dark_ai_settings.png")
            tapTag("ai_settings_back_button")

            // 7. 开发者调试模拟锁 & AI Pro 付费墙弹层（已在设置页底部）
            tapTag("dev_simulate_locked_switch")
            tapTag("dev_preview_paywall_button")
            waitForTag("paywall_close_button")
            captureScreen("native_android_dark_paywall.png")
            tapTag("paywall_close_button")
            // 关闭模拟锁恢复调试解锁，以便下一步验证 Agent 对话
            tapTag("dev_simulate_locked_switch")
            tapTag("config_back_btn")

            // 8. 媒体库 Agent 管家与 /audit 体检执行
            waitForTag("me_agent_row")
            tapTag("me_agent_row")
            waitForTag("slash_audit")
            tapTag("slash_audit")
            composeRule.waitUntil(10_000L) {
                composeRule.onAllNodesWithText("媒体库只读体检完成", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }
            captureScreen("native_android_dark_agent.png")
            tapTag("agent_back_btn")

            // 9. 切换「纸本暖阳」浅色主题并验证设置页 + 首页 + 浓缩黑咖悬浮坞站
            waitForTag("me_brand_settings_button")
            tapTag("me_brand_settings_button")
            waitForTag("theme_segment_1")
            tapTag("theme_segment_1")
            composeRule.waitForIdle()
            Thread.sleep(450L)
            captureScreen("native_android_light_config.png")
            tapTag("config_back_btn")

            waitForTag("dock_home")
            tapTag("dock_home")
            waitForTag("media_card_first")
            captureScreen("native_android_light_home.png")
        }
    }

    @Test
    fun verifyOpenListSourceFlowAndDiagnosticsSettings() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val launchIntent = Intent(ctx, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra("ui_testing", true)
        }

        ActivityScenario.launch<MainActivity>(launchIntent).use {
            waitForTag("media_card_first")

            // 1. 验证文件源页与添加文件源页展示 OpenList 入口并可打开编辑页
            tapTag("dock_sources")
            waitForTag("sources_add_btn")
            composeRule.waitUntil(8_000L) {
                composeRule.onAllNodesWithText("OpenList", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }
            tapTag("sources_add_btn")
            composeRule.waitUntil(8_000L) {
                composeRule.onAllNodesWithText("OpenList", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }
            composeRule.onAllNodesWithText("OpenList", substring = true)[0].performClick()
            composeRule.waitUntil(8_000L) {
                composeRule.onAllNodesWithText("5244", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }

            // 2. 验证设置页展示 Sentry 崩溃上报开关与导出诊断日志入口
            tapTag("dock_me")
            waitForTag("me_brand_settings_button")
            tapTag("me_brand_settings_button")
            waitForTag("config_open_ai_settings")
            composeRule.waitUntil(8_000L) {
                composeRule.onAllNodesWithText("诊断与错误上报", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }
            composeRule.waitUntil(8_000L) {
                composeRule.onAllNodesWithText("导出诊断日志", substring = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty()
            }
        }
    }

    private fun waitForTag(tag: String, timeoutMs: Long = 10_000L) {
        composeRule.waitUntil(timeoutMs) {
            composeRule.onAllNodesWithTag(tag, useUnmergedTree = true)
                .fetchSemanticsNodes()
                .isNotEmpty()
        }
        composeRule.waitForIdle()
    }

    private fun tapTag(tag: String) {
        waitForTag(tag)
        val node = composeRule.onNodeWithTag(tag, useUnmergedTree = true)
        runCatching { node.performScrollTo() }
        node.performClick()
        composeRule.waitForIdle()
    }

    private fun captureScreen(fileName: String) {
        composeRule.waitForIdle()
        Thread.sleep(400L)
        val bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
            ?: error("无法获取设备截图: $fileName")

        // 同时落盘应用私有目录与公共 MediaStore Pictures/OpenFilmlyUI，确保连接测试清理包后截图仍可 adb pull 验收
        val target = File(screenshotDir, fileName)
        FileOutputStream(target).use { out ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        }

        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        val resolver = ctx.contentResolver
        runCatching {
            resolver.delete(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                "${MediaStore.Images.Media.DISPLAY_NAME} = ?",
                arrayOf(fileName)
            )
        }
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/OpenFilmlyUI")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
        if (uri != null) {
            resolver.openOutputStream(uri)?.use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        }

        bitmap.recycle()
    }
}
