package com.openfilmly.open_filmly.ui.design

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp

// ─────────────────────────────────────────────────────────────────────────────
// 输入类组件与 Snackbar：对应 Flutter `filmly_controls.dart` 的 FilmlyTextField、
// `filmly_design.dart` 的 FilmlySearchField，以及 `ScaffoldMessenger.showSnackBar` 的外观。
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Flutter `FilmlyTextField`：内嵌输入框——`surface2` 圆角 12 底纹、无外框、品牌色光标；
 * 文字 14（行高 1.4），占位 13.5；可选上方标签（12.5 w600）与右侧插槽。
 *
 * @param leadingIcon 旧参数：输入框内左侧的 18dp 图标
 * @param obscureText 密码输入（强制单行）
 */
@Composable
fun FilmlyTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    leadingIcon: ImageVector? = null,
    singleLine: Boolean = true,
    tag: String? = null,
    label: String? = null,
    obscureText: Boolean = false,
    maxLines: Int = if (singleLine) 1 else Int.MAX_VALUE,
    minLines: Int = 1,
    enabled: Boolean = true,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    keyboardActions: KeyboardActions = KeyboardActions.Default,
    focusRequester: FocusRequester? = null,
    trailing: (@Composable () -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    val textStyle = filmlyTextStyle(14, lineHeight = 1.4, letterSpacing = 0.5, color = c.textPrimary)
    val effectiveSingleLine = obscureText || (singleLine && maxLines == 1)

    Column(modifier = modifier.fillMaxWidth()) {
        if (!label.isNullOrEmpty()) {
            Text(
                text = label,
                color = c.textSecondary,
                style = filmlyTextStyle(12.5, FontWeight.SemiBold)
            )
            Spacer(Modifier.height(6.dp))
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyInsetDecoration(radius = 12.dp)
                .padding(horizontal = 13.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (leadingIcon != null) {
                Icon(
                    imageVector = leadingIcon,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(Modifier.width(9.dp))
            }
            BasicTextField(
                value = value,
                onValueChange = onValueChange,
                enabled = enabled,
                singleLine = effectiveSingleLine,
                maxLines = if (effectiveSingleLine) 1 else maxLines,
                minLines = if (effectiveSingleLine) 1 else minLines,
                textStyle = textStyle,
                cursorBrush = SolidColor(c.accent),
                keyboardOptions = keyboardOptions,
                keyboardActions = keyboardActions,
                visualTransformation = if (obscureText) PasswordVisualTransformation() else VisualTransformation.None,
                modifier = Modifier
                    .weight(1f)
                    .then(if (focusRequester != null) Modifier.focusRequester(focusRequester) else Modifier)
                    .filmlyTag(tag),
                decorationBox = { innerTextField ->
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 11.dp),
                        contentAlignment = Alignment.CenterStart
                    ) {
                        if (value.isEmpty()) {
                            Text(
                                text = placeholder,
                                color = c.textMuted,
                                style = filmlyTextStyle(13.5, lineHeight = 1.4, letterSpacing = 0.5),
                                maxLines = if (effectiveSingleLine) 1 else Int.MAX_VALUE,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        innerTextField()
                    }
                }
            )
            if (trailing != null) trailing()
        }
    }
}

/**
 * Flutter `FilmlySearchField`：高 44、圆角 14 的搜索输入框（`surface1` + 微描边 + 卡片浮影），
 * 左侧 18dp 搜索图标，有内容时右侧出现 22dp 清除圆键。
 *
 * @param onSearch 键盘「搜索」键回调
 * @param autoFocus 首次出现时自动聚焦并弹出键盘
 */
@Composable
fun FilmlySearchField(
    value: String,
    onValueChange: (String) -> Unit,
    hintText: String,
    modifier: Modifier = Modifier,
    focusRequester: FocusRequester? = null,
    autoFocus: Boolean = false,
    tag: String? = null,
    onSearch: ((String) -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(14.dp)
    val requester = focusRequester ?: if (autoFocus) androidx.compose.runtime.remember { FocusRequester() } else null
    if (autoFocus && requester != null) {
        LaunchedEffect(requester) { runCatching { requester.requestFocus() } }
    }

    Row(
        modifier = modifier
            .fillMaxWidth()
            .height(44.dp)
            .filmlyShadow(c.cardShadow, shape)
            .background(c.surface1, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            .padding(horizontal = 14.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = Icons.Rounded.Search,
            contentDescription = null,
            tint = c.textMuted,
            modifier = Modifier.size(18.dp)
        )
        Spacer(Modifier.width(9.dp))
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = filmlyInputTextStyle(14.5, color = c.textPrimary),
            cursorBrush = SolidColor(c.accent),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { onSearch?.invoke(value) }),
            modifier = Modifier
                .weight(1f)
                .then(if (requester != null) Modifier.focusRequester(requester) else Modifier)
                .filmlyTag(tag),
            decorationBox = { innerTextField ->
                Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) {
                        Text(
                            text = hintText,
                            color = c.textMuted,
                            style = filmlyInputTextStyle(14.5),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    innerTextField()
                }
            }
        )
        if (value.isNotEmpty()) {
            Box(
                modifier = Modifier
                    .filmlyClickable(role = Role.Button, onClickLabel = "清除") { onValueChange("") }
                    .size(22.dp)
                    .background(c.surface3, RoundedCornerShape(11.dp)),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Close,
                    contentDescription = "清除",
                    tint = c.textSecondary,
                    modifier = Modifier.size(13.dp)
                )
            }
        }
    }
}

/**
 * 全局 Snackbar 的外观（对应 Flutter `ScaffoldMessenger.showSnackBar`）：
 * Material 3 反色表面（底 = onSurface，字 = surface）、13sp 正文、最小高度 48。
 * 显示 / 4 秒自动消失 / 位置由壳层的 Snackbar 宿主负责，页面通过 `appState.showToast(message)` 触发。
 */
@Composable
fun FilmlyToast(
    message: String,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(14.dp)
    val dotColor = remember(message, c) {
        val lower = message.lowercase()
        when {
            lower.contains("失败") || lower.contains("错误") || lower.contains("异常") ||
                lower.contains("无法") || lower.contains("未配置") -> c.danger
            lower.contains("已") || lower.contains("成功") || lower.contains("完成") ||
                lower.contains("恢复") || lower.contains("解锁") -> c.success
            else -> c.accent
        }
    }
    Row(
        modifier = modifier
            .fillMaxWidth()
            .filmlyShadow(
                listOf(
                    FilmlyShadow(
                        Color.Black.copy(alpha = if (c.isDark) 0.44f else 0.16f),
                        blurRadius = 20.dp,
                        offsetY = 6.dp
                    )
                ),
                shape
            )
            .background(if (c.isDark) c.surface2.copy(alpha = 0.94f) else c.surface1.copy(alpha = 0.96f), shape)
            .border(0.8.dp, c.borderStrong, shape)
            .defaultMinSize(minHeight = 44.dp)
            .padding(PaddingValues(horizontal = 16.dp, vertical = 11.dp)),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(8.dp)
                .background(dotColor, CircleShape)
        )
        Spacer(Modifier.width(10.dp))
        Text(
            text = message,
            color = c.textPrimary,
            style = filmlyTextStyle(13, FontWeight.Medium),
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
    }
}
