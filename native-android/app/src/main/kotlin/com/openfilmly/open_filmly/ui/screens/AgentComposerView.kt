package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.agent.AgentSlashCommandSpec
import com.openfilmly.core.agent.AgentSlashCommandType
import com.openfilmly.core.agent.AgentSlashCommands
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyFloatingDecoration
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

/**
 * 底部统一悬浮 Composer（移植自 Flutter `AgentComposer` / Swift `AgentComposer`）：
 * - 输入 `/` 自动在上方弹出轻量斜杠命令面板；
 * - 底部内置克制的模式微标（点击快速前往 AI 服务配置页）；
 * - 运行中将发送按钮切换为「停止生成」按钮；
 * - 支持外接键盘 Enter / Cmd+Enter / Ctrl+Enter 发送、Shift+Enter 换行、Esc 停止生成。
 */
@Composable
fun AgentComposer(
    value: TextFieldValue,
    onValueChange: (TextFieldValue) -> Unit,
    isRunning: Boolean,
    hasApiKey: Boolean,
    compactHeight: Boolean,
    onSend: (String) -> Unit,
    onStop: () -> Unit,
    onTapModeBadge: () -> Unit,
    onClearSession: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val focusRequester = remember { FocusRequester() }
    val hasText = value.text.trim().isNotEmpty()
    val slashMatches = remember(value.text) { AgentSlashCommands.matchSuggestions(value.text) }
    val showLearningHelp = value.text.trimStart().substringBefore(' ').equals("/learning", ignoreCase = true)
    val maxLines = if (compactHeight) 3 else 5

    fun handleSubmit() {
        val trimmed = value.text.trim()
        if (trimmed.isEmpty()) return
        onValueChange(TextFieldValue(""))
        if (!isRunning && trimmed == "/clear") {
            onClearSession()
            return
        }
        onSend(trimmed)
    }

    fun handleSelectSlash(spec: AgentSlashCommandSpec) {
        if (spec.type == AgentSlashCommandType.CLEAR) {
            onValueChange(TextFieldValue(""))
            onClearSession()
            return
        }
        if (AgentSlashCommands.shouldSendImmediately(spec.type)) {
            onValueChange(TextFieldValue(""))
            onSend(spec.command)
            return
        }
        val fill = "${spec.command} "
        onValueChange(TextFieldValue(text = fill, selection = TextRange(fill.length)))
        runCatching { focusRequester.requestFocus() }
    }

    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(
                start = hPad,
                top = if (compactHeight) 4.dp else 8.dp,
                end = hPad,
                bottom = if (isMobile) (if (compactHeight) 6.dp else 10.dp) else 16.dp
            ),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 760.dp)
                .fillMaxWidth()
        ) {
            if (showLearningHelp) {
                Text(
                    text = "/learning status · 查看学习状态\n" +
                            "/learning off · 停止对话学习，暂停按推断偏好排序\n" +
                            "/learning on · 恢复对话学习和推断偏好排序\n" +
                            "/learning clear · 清除对话推断，保留手工偏好和播放历史",
                    color = c.textMuted,
                    style = filmlyTextStyle(12, lineHeight = 1.45),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp)
                )
            } else if (slashMatches.isNotEmpty() && !isRunning) {
                AgentSlashMenu(
                    commands = slashMatches,
                    onSelect = ::handleSelectSlash,
                    modifier = Modifier.padding(bottom = 8.dp)
                )
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyFloatingDecoration(radius = 18.dp)
                    .padding(
                        start = 14.dp,
                        top = if (compactHeight) 6.dp else 10.dp,
                        end = 10.dp,
                        bottom = if (compactHeight) 6.dp else 8.dp
                    )
            ) {
                BasicTextField(
                    value = value,
                    onValueChange = { next ->
                        // 手机端单行/多行输入法的 Send 动作有时只触发换行：按需保持正常输入，Send 走 ImeAction.Send
                        onValueChange(next)
                    },
                    minLines = 1,
                    maxLines = maxLines,
                    textStyle = filmlyTextStyle(14.5, lineHeight = 1.45, letterSpacing = 0.0, color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(
                        imeAction = if (isMobile) ImeAction.Send else ImeAction.Default
                    ),
                    keyboardActions = KeyboardActions(
                        onSend = { handleSubmit() }
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .focusRequester(focusRequester)
                        .filmlyTag("agent_prompt_field")
                        .onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                            when {
                                event.key == Key.Escape && isRunning -> {
                                    onStop()
                                    true
                                }
                                (event.key == Key.Enter || event.key == Key.NumPadEnter) &&
                                    (event.isMetaPressed || event.isCtrlPressed) -> {
                                    handleSubmit()
                                    true
                                }
                                !isMobile && (event.key == Key.Enter || event.key == Key.NumPadEnter) &&
                                    !event.isShiftPressed -> {
                                    handleSubmit()
                                    true
                                }
                                else -> false
                            }
                        },
                    decorationBox = { innerTextField ->
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = 2.dp, vertical = 4.dp),
                            contentAlignment = Alignment.CenterStart
                        ) {
                            if (value.text.isEmpty()) {
                                Text(
                                    text = "输入问题、/learning 或其他快捷指令…",
                                    color = c.textMuted,
                                    style = filmlyTextStyle(14, lineHeight = 1.45, letterSpacing = 0.0)
                                )
                            }
                            innerTextField()
                        }
                    }
                )

                Spacer(Modifier.height(if (compactHeight) 4.dp else 8.dp))

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                        AgentModeBadge(hasApiKey = hasApiKey, onTap = onTapModeBadge)
                    }
                    Spacer(Modifier.width(8.dp))
                    if (!isMobile && !isRunning) {
                        Text(
                            text = "Enter 发送 · Shift+Enter 换行",
                            color = c.textMuted,
                            style = filmlyTextStyle(11, letterSpacing = 0.0),
                            maxLines = 1,
                            modifier = Modifier.padding(end = 10.dp)
                        )
                    }
                    if (isRunning) {
                        if (hasText) {
                            AgentActionCircleButton(
                                contentDescription = "加入待发送队列",
                                background = c.accent,
                                foreground = c.onAccent,
                                icon = Icons.Rounded.ArrowUpward,
                                enabled = true,
                                tag = "agent_queue_send_button",
                                onClick = ::handleSubmit
                            )
                            Spacer(Modifier.width(8.dp))
                        }
                        AgentActionCircleButton(
                            contentDescription = "停止生成",
                            background = c.primary,
                            foreground = c.onPrimary,
                            icon = Icons.Rounded.Stop,
                            enabled = true,
                            tag = "agent_stop_button",
                            onClick = onStop
                        )
                    } else {
                        AgentActionCircleButton(
                            contentDescription = "发送",
                            background = if (hasText) c.accent else c.surface2,
                            foreground = if (hasText) c.onAccent else c.textMuted,
                            icon = Icons.Rounded.ArrowUpward,
                            enabled = hasText,
                            tag = "agent_send_button",
                            onClick = ::handleSubmit
                        )
                    }
                }
            }
        }
    }
}

/** 轻量斜杠命令提示浮层（双主题语义 Floating Surface）。移植自 Flutter `AgentSlashMenu`。 */
@Composable
private fun AgentSlashMenu(
    commands: List<AgentSlashCommandSpec>,
    onSelect: (AgentSlashCommandSpec) -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val dividerColor = c.divider
    val shape = RoundedCornerShape(14.dp)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .filmlyTag("agent_slash_menu")
            .filmlyFloatingDecoration(radius = 14.dp)
            .clip(shape)
    ) {
        commands.forEachIndexed { index, spec ->
            if (index > 0) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp)
                        .height(1.dp)
                        .drawBehind {
                            drawLine(
                                color = dividerColor,
                                start = Offset(0f, size.height / 2f),
                                end = Offset(size.width, size.height / 2f),
                                strokeWidth = 0.5.dp.toPx()
                            )
                        }
                )
            }
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyTag("agent_slash_item_${spec.type.rawValue}")
                    .filmlyClickable(role = Role.Button) { onSelect(spec) }
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = spec.command,
                    color = c.accent,
                    style = filmlyTextStyle(
                        13,
                        FontWeight.Bold,
                        letterSpacing = 0.0,
                        fontFamily = FontFamily.Monospace
                    )
                )
                Spacer(Modifier.width(8.dp))
                Text(
                    text = spec.title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(12.5, FontWeight.Medium, letterSpacing = 0.0)
                )
                Spacer(Modifier.width(10.dp))
                Text(
                    text = spec.description,
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, letterSpacing = 0.0),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    textAlign = TextAlign.End,
                    modifier = Modifier.weight(1f)
                )
            }
        }
    }
}

@Composable
private fun AgentModeBadge(
    hasApiKey: Boolean,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .filmlyTag("agent_mode_badge")
            .clip(CircleShape)
            .filmlyClickable(role = Role.Button, onClick = onTap)
            .background(c.surface2, CircleShape)
            .padding(horizontal = 9.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(6.dp)
                .background(if (hasApiKey) c.success else c.textMuted, CircleShape)
        )
        Spacer(Modifier.width(6.dp))
        Text(
            text = if (hasApiKey) "模型已就绪" else "离线规则 · 配置 AI",
            color = c.textSecondary,
            style = filmlyTextStyle(11.5, FontWeight.Medium, letterSpacing = 0.0),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
private fun AgentActionCircleButton(
    contentDescription: String,
    background: Color,
    foreground: Color,
    icon: ImageVector,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    val animatedBg by animateColorAsState(background, tween(140), label = "composerActionBg")
    Box(
        modifier = Modifier
            .size(34.dp)
            .filmlyTag(tag)
            .clip(CircleShape)
            .filmlyClickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .background(animatedBg, CircleShape),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = foreground,
            modifier = Modifier.size(18.dp)
        )
    }
}
