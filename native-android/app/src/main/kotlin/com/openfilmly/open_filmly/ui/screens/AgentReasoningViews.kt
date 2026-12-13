package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.delay

/**
 * 推理型模型思考过程折叠卡片（移植自 Swift `AgentReasoningCard`）。
 * 思考内容独立展示且默认可展开查看，绝不混入最终正文。
 */
@Composable
fun AgentReasoningCard(
    text: String,
    isStreaming: Boolean,
    modifier: Modifier = Modifier
) {
    val trimmed = text.trim()
    if (trimmed.isEmpty()) return
    val c = FilmlyTheme.colors
    var expanded by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .filmlyTag("agent_reasoning_card")
            .clip(shape)
            .background(c.surface1, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyClickable(role = Role.Button) { expanded = !expanded }
                .padding(horizontal = 12.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            if (isStreaming) {
                FilmlyLoadingIndicator(radius = 6.dp)
            } else {
                Icon(
                    imageVector = Icons.Rounded.AutoAwesome,
                    contentDescription = null,
                    tint = c.accent,
                    modifier = Modifier.size(14.dp)
                )
            }
            Spacer(Modifier.width(7.dp))
            Text(
                text = if (isStreaming) "正在深度思考…" else "思考过程",
                color = c.textSecondary,
                style = filmlyTextStyle(12.5, FontWeight.SemiBold, letterSpacing = 0.0),
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Text(
                text = "${trimmed.length} 字",
                color = c.textMuted,
                style = filmlyTextStyle(11, letterSpacing = 0.0),
                maxLines = 1,
                softWrap = false
            )
            Spacer(Modifier.width(4.dp))
            Icon(
                imageVector = if (expanded) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                contentDescription = if (expanded) "收起思考过程" else "展开思考过程",
                tint = c.textMuted,
                modifier = Modifier.size(16.dp)
            )
        }

        if (expanded) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 220.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(start = 12.dp, end = 12.dp, bottom = 10.dp)
            ) {
                SelectionContainer {
                    Text(
                        text = trimmed,
                        color = c.textMuted,
                        style = filmlyTextStyle(12, lineHeight = 1.5, letterSpacing = 0.0)
                    )
                }
            }
        }
    }
}

/**
 * 运行中排队追问栏（移植自 Swift `AgentPromptQueueBar`）：
 * 允许用户在 Agent 仍在回答时预先输入后续指令，本轮结束后自动依次执行。
 */
@Composable
fun AgentPromptQueueBar(
    prompts: List<String>,
    onRemove: (Int) -> Unit,
    onClear: () -> Unit,
    modifier: Modifier = Modifier
) {
    if (prompts.isEmpty()) return
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(12.dp)

    Box(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 760.dp)
                .fillMaxWidth()
                .filmlyTag("agent_prompt_queue_bar")
                .clip(shape)
                .background(c.surface1, shape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "待发送队列（${prompts.size}）",
                    color = c.textSecondary,
                    style = filmlyTextStyle(11.5, FontWeight.SemiBold, letterSpacing = 0.0),
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = "清空",
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, FontWeight.Medium, letterSpacing = 0.0),
                    maxLines = 1,
                    softWrap = false,
                    modifier = Modifier
                        .filmlyClickable(role = Role.Button, onClick = onClear)
                        .padding(horizontal = 4.dp, vertical = 2.dp)
                )
            }
            prompts.forEachIndexed { idx, prompt ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .background(c.surface2, RoundedCornerShape(8.dp))
                        .padding(start = 10.dp, end = 6.dp, top = 5.dp, bottom = 5.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "${idx + 1}. $prompt",
                        color = c.textPrimary,
                        style = filmlyTextStyle(12, letterSpacing = 0.0),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    Spacer(Modifier.width(6.dp))
                    Box(
                        modifier = Modifier
                            .size(22.dp)
                            .clip(CircleShape)
                            .filmlyClickable(role = Role.Button) { onRemove(idx) },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "移除排队消息",
                            tint = c.textMuted,
                            modifier = Modifier.size(13.dp)
                        )
                    }
                }
            }
        }
    }
}

/**
 * 助手消息底部轻量操作栏：一键复制回复正文 + 重新生成（移植自 Swift `AgentAssistantActionBar`）。
 */
@Composable
fun AgentAssistantActionBar(
    content: String,
    canRegenerate: Boolean,
    onRegenerate: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val clipboard = LocalClipboardManager.current
    var copied by remember { mutableStateOf(false) }

    LaunchedEffect(copied) {
        if (copied) {
            delay(1_600L)
            copied = false
        }
    }

    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Row(
            modifier = Modifier
                .clip(RoundedCornerShape(6.dp))
                .filmlyClickable(role = Role.Button) {
                    clipboard.setText(AnnotatedString(content))
                    copied = true
                }
                .padding(horizontal = 6.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Icon(
                imageVector = if (copied) Icons.Rounded.Check else Icons.Rounded.ContentCopy,
                contentDescription = "复制回复",
                tint = if (copied) c.success else c.textMuted,
                modifier = Modifier.size(13.dp)
            )
            Text(
                text = if (copied) "已复制" else "复制",
                color = if (copied) c.success else c.textMuted,
                style = filmlyTextStyle(11.5, FontWeight.Medium, letterSpacing = 0.0),
                maxLines = 1,
                softWrap = false
            )
        }

        if (canRegenerate) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .filmlyClickable(role = Role.Button, onClick = onRegenerate)
                    .padding(horizontal = 6.dp, vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Refresh,
                    contentDescription = "重新生成",
                    tint = c.textMuted,
                    modifier = Modifier.size(13.dp)
                )
                Text(
                    text = "重新生成",
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, FontWeight.Medium, letterSpacing = 0.0),
                    maxLines = 1,
                    softWrap = false
                )
            }
        }
    }
}
