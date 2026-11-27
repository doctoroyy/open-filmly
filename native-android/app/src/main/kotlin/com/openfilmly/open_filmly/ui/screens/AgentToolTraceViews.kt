package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.agent.AgentToolbox
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.open_filmly.state.AgentLiveToolTrace
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyCardDecoration
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import java.util.Locale

/** 单次工具调用在 UI 中的紧凑展示模型（对应 Flutter `AgentToolTraceViewModel`）。 */
data class AgentToolTraceViewModel(
    val callId: String,
    val toolName: String,
    val displayName: String,
    val argumentsJson: String,
    val summary: String,
    val isRunning: Boolean,
    val isError: Boolean,
    val durationMs: Int?
) {
    companion object {
        private fun normalizedArguments(json: String): String {
            val trimmed = json.trim()
            return if (trimmed.isEmpty() || trimmed == "{}") "" else trimmed
        }

        fun fromTrace(trace: AgentToolTrace): AgentToolTraceViewModel = AgentToolTraceViewModel(
            callId = trace.id,
            toolName = trace.toolName,
            displayName = AgentToolbox.displayName(trace.toolName),
            argumentsJson = normalizedArguments(trace.argumentsJson),
            summary = trace.outputSummary,
            isRunning = false,
            isError = !trace.succeeded,
            durationMs = trace.durationMs.takeIf { it > 0 }
        )

        fun fromLive(live: AgentLiveToolTrace): AgentToolTraceViewModel {
            val label = live.displayName.trim()
            return AgentToolTraceViewModel(
                callId = live.trace.id,
                toolName = live.trace.toolName,
                displayName = label.ifEmpty { AgentToolbox.displayName(live.trace.toolName) },
                argumentsJson = normalizedArguments(live.trace.argumentsJson),
                summary = live.trace.outputSummary,
                isRunning = live.isRunning,
                isError = !live.isRunning && !live.trace.succeeded,
                durationMs = live.trace.durationMs.takeIf { it > 0 }
            )
        }
    }
}

private fun formatToolDuration(ms: Int): String =
    if (ms < 1000) "${ms}ms" else String.format(Locale.US, "%.1fs", ms / 1000.0)

/**
 * 紧凑可折叠 Tool Call 步骤条（移植自 Flutter `AgentToolTraceBar` / Swift `AgentToolTraceBar`）：
 * 默认折叠为单行轨迹（状态微点/加载圈 + 工具中文名/数量 + 摘要 + 耗时），
 * 点击平滑展开查看每步的参数与返回摘要。
 */
@Composable
fun AgentToolTraceBar(
    traces: List<AgentToolTraceViewModel>,
    modifier: Modifier = Modifier,
    groupId: String = "live",
    initiallyExpanded: Boolean = false
) {
    if (traces.isEmpty()) return
    val c = FilmlyTheme.colors
    var expanded by remember(groupId) { mutableStateOf(initiallyExpanded) }

    val anyRunning = traces.any { it.isRunning }
    val anyError = traces.any { it.isError }
    val totalDurationMs = traces.sumOf { it.durationMs ?: 0 }

    val headerLabel = when {
        anyRunning -> "正在${(traces.lastOrNull { it.isRunning } ?: traces.last()).displayName}…"
        traces.size == 1 -> traces.first().displayName
        else -> "已执行 ${traces.size} 步工具调用"
    }
    val headerSummary = when {
        anyRunning -> ""
        traces.size == 1 -> traces.first().summary
        else -> traces.map { it.displayName }.distinct().joinToString(" · ")
    }

    val shape = RoundedCornerShape(12.dp)
    Column(
        modifier = modifier
            .fillMaxWidth()
            .filmlyTag("agent_tool_trace_$groupId")
            .filmlyCardDecoration(radius = 12.dp, withShadow = false)
            .clip(shape)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyTag("agent_tool_trace_toggle_$groupId")
                .filmlyClickable { expanded = !expanded }
                .padding(horizontal = 11.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            AgentToolStatusDot(isRunning = anyRunning, isError = anyError)
            Spacer(Modifier.width(8.dp))
            Text(
                text = headerLabel,
                color = c.textPrimary,
                style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.0),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (headerSummary.isNotEmpty()) {
                Spacer(Modifier.width(8.dp))
                Text(
                    text = headerSummary,
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, letterSpacing = 0.0),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
            } else {
                Spacer(Modifier.weight(1f))
            }
            if (totalDurationMs > 0) {
                Spacer(Modifier.width(8.dp))
                Text(
                    text = formatToolDuration(totalDurationMs),
                    color = c.textMuted,
                    style = filmlyTextStyle(10.5, letterSpacing = 0.0, tabularFigures = true)
                )
            }
            Spacer(Modifier.width(4.dp))
            Icon(
                imageVector = if (expanded) Icons.Rounded.KeyboardArrowUp else Icons.Rounded.KeyboardArrowDown,
                contentDescription = if (expanded) "收起工具轨迹" else "展开工具轨迹",
                tint = c.textMuted,
                modifier = Modifier.size(16.dp)
            )
        }

        AnimatedVisibility(
            visible = expanded,
            enter = fadeIn() + expandVertically(),
            exit = fadeOut() + shrinkVertically()
        ) {
            val dividerColor = c.divider
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyTag("agent_tool_trace_details_$groupId")
                    .drawBehind {
                        drawLine(
                            color = dividerColor,
                            start = Offset(0f, 0f),
                            end = Offset(size.width, 0f),
                            strokeWidth = 0.5.dp.toPx()
                        )
                    }
                    .padding(start = 11.dp, top = 8.dp, end = 11.dp, bottom = 9.dp)
            ) {
                traces.forEachIndexed { index, trace ->
                    if (index > 0) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 7.dp)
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
                    AgentToolTraceDetailItem(trace = trace)
                }
            }
        }
    }
}

@Composable
private fun AgentToolTraceDetailItem(trace: AgentToolTraceViewModel) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            AgentToolStatusDot(isRunning = trace.isRunning, isError = trace.isError)
            Spacer(Modifier.width(7.dp))
            Text(
                text = trace.displayName,
                color = c.textPrimary,
                style = filmlyTextStyle(12, FontWeight.SemiBold, letterSpacing = 0.0),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            val durationMs = trace.durationMs
            if (durationMs != null && durationMs > 0) {
                Text(
                    text = formatToolDuration(durationMs),
                    color = c.textMuted,
                    style = filmlyTextStyle(10.5, letterSpacing = 0.0, tabularFigures = true)
                )
            }
        }
        if (trace.argumentsJson.isNotEmpty()) {
            Text(
                text = trace.argumentsJson,
                color = c.textSecondary,
                style = filmlyTextStyle(
                    11,
                    lineHeight = 1.35,
                    letterSpacing = 0.0,
                    color = c.textSecondary,
                    fontFamily = FontFamily.Monospace
                ),
                maxLines = 4,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .fillMaxWidth()
                    .filmlyInsetDecoration(radius = 7.dp)
                    .padding(horizontal = 8.dp, vertical = 6.dp)
            )
        }
        if (trace.summary.isNotEmpty()) {
            Text(
                text = trace.summary,
                color = if (trace.isError) c.danger else c.textSecondary,
                style = filmlyTextStyle(11.5, lineHeight = 1.4, letterSpacing = 0.0),
                maxLines = 3,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun AgentToolStatusDot(isRunning: Boolean, isError: Boolean) {
    val c = FilmlyTheme.colors
    if (isRunning) {
        CircularProgressIndicator(
            modifier = Modifier.size(11.dp),
            color = c.accent,
            strokeWidth = 1.6.dp
        )
    } else {
        Box(
            modifier = Modifier
                .size(7.dp)
                .background(if (isError) c.danger else c.success, CircleShape)
        )
    }
}
