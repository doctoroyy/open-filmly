package com.openfilmly.open_filmly.ui.screens

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ConfigAiAccess
import com.openfilmly.open_filmly.state.configAiAccess
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

/**
 * 第三方 AI 服务首次传输知情同意管理（App Store 5.1.2 / Play AI 数据声明一致）。
 */
internal object AndroidAiPrivacyConsent {
    private const val PREF_NAME = "filmly_ai_privacy_consent"
    private const val KEY_ACCEPTED = "accepted_v1"

    fun needsCloudConsent(context: Context, state: AppState, ui: AppUiSnapshot): Boolean {
        if (state.isUiTesting) return false
        if (!ui.proState.isUnlocked) return false
        if (configAiAccess(ui) != ConfigAiAccess.READY) return false
        val activeId = ui.config.effectiveLlmSettings.activeProviderId
        if (LlmProviderPresets.isLocalProvider(activeId)) return false
        val prefs = context.applicationContext.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        return !prefs.getBoolean(KEY_ACCEPTED, false)
    }

    fun markConsented(context: Context) {
        context.applicationContext
            .getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_ACCEPTED, true)
            .apply()
    }

    fun activeProviderName(ui: AppUiSnapshot): String {
        val activeId = ui.config.effectiveLlmSettings.activeProviderId
        return LlmProviderPresets.byIdOrCustom(activeId).displayName
    }
}

@Composable
internal fun AndroidAiPrivacyConsentDialog(
    providerName: String,
    onDecline: () -> Unit,
    onAccept: () -> Unit
) {
    val c = FilmlyTheme.colors
    val uriHandler = LocalUriHandler.current
    val shape = RoundedCornerShape(20.dp)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.56f))
            .pointerInput(Unit) { detectTapGestures { onDecline() } }
            .padding(horizontal = 24.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 460.dp)
                .fillMaxWidth()
                .filmlyShadow(c.floatingShadow, shape)
                .clip(shape)
                .background(c.surface1, shape)
                .border(FilmlyColors.borderWidth, c.borderStrong, shape)
                .pointerInput(Unit) { detectTapGestures { /* 拦截穿透 */ } }
                .padding(22.dp)
                .filmlyTag("ai_privacy_consent_dialog")
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .background(c.accentSoft, RoundedCornerShape(10.dp)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.VerifiedUser,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(18.dp)
                    )
                }
                Spacer(Modifier.width(10.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "第三方 AI 服务数据说明",
                        color = c.textPrimary,
                        style = filmlyTextStyle(17, FontWeight.Bold)
                    )
                    Text(
                        text = "当前将使用您自行配置的「$providerName」",
                        color = c.textMuted,
                        style = filmlyTextStyle(12)
                    )
                }
            }

            Spacer(Modifier.height(14.dp))
            ConsentBullet("传输内容：仅包含您的提问文本，以及回答所需的片名、简介或当前进度前的字幕摘录。")
            Spacer(Modifier.height(8.dp))
            ConsentBullet("直连机制：请求直接使用您填写的 API Key 发往「$providerName」，Open Filmly 不设中转服务器，也不保存聊天与观影隐私。")
            Spacer(Modifier.height(8.dp))
            ConsentBullet("拒绝影响：如不同意，您仍可使用完整本地与局域网播放功能，或切换本地 Ollama 模型。")

            Spacer(Modifier.height(12.dp))
            Text(
                text = "查看完整《隐私政策》",
                color = c.accent,
                style = filmlyTextStyle(12.5, FontWeight.Medium),
                modifier = Modifier
                    .filmlyClickable(role = Role.Button) {
                        runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/privacy") }
                    }
                    .padding(vertical = 4.dp)
            )

            Spacer(Modifier.height(16.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End
            ) {
                FilmlyButton(
                    text = "暂不开启",
                    variant = FilmlyButtonVariant.GHOST,
                    height = 38.dp,
                    contentPadding = PaddingValues(horizontal = 16.dp),
                    tag = "ai_consent_decline_button",
                    onClick = onDecline
                )
                Spacer(Modifier.width(10.dp))
                FilmlyButton(
                    text = "同意并继续",
                    variant = FilmlyButtonVariant.PRIMARY,
                    height = 38.dp,
                    contentPadding = PaddingValues(horizontal = 18.dp),
                    tag = "ai_consent_accept_button",
                    onClick = onAccept
                )
            }
        }
    }
}

@Composable
private fun ConsentBullet(text: String) {
    val c = FilmlyTheme.colors
    Row(verticalAlignment = Alignment.Top) {
        Box(
            modifier = Modifier
                .padding(top = 7.dp)
                .size(5.dp)
                .background(c.accent, CircleShape)
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = text,
            color = c.textSecondary,
            style = filmlyTextStyle(13, lineHeight = 1.45),
            modifier = Modifier.weight(1f)
        )
    }
}
