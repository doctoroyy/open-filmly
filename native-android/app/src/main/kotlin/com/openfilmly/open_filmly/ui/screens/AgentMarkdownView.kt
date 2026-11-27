package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

// ─────────────────────────────────────────────────────────────────────────────
// Filmly Agent 专用块级 + 行内 Markdown 渲染与流式指示条
// 移植自 Flutter `agent_markdown_view.dart` / Swift `AgentMarkdownView.swift`
// ─────────────────────────────────────────────────────────────────────────────

/**
 * 对流式输出中的 Markdown 文本做轻量容错归一化，防止未闭合围栏造成排版抖动。
 * 对应 Flutter `sanitizeStreamingMarkdown`。
 */
internal fun agentSanitizeStreamingMarkdown(raw: String, isStreaming: Boolean = false): String {
    var text = raw.replace("\r\n", "\n").trimEnd()
    if (text.isEmpty() || !isStreaming) return text

    // 若流式输出过程中遇到尚未闭合的三反引号代码块，临时补齐结尾围栏
    val fenceCount = text.split('\n').count { it.trimStart(' ', '\t').startsWith("```") }
    if (fenceCount % 2 == 1) {
        text += "\n```"
    }
    return text
}

internal sealed interface AgentMarkdownBlock {
    data class Heading(val level: Int, val text: String) : AgentMarkdownBlock
    data class Paragraph(val text: String) : AgentMarkdownBlock
    data class Code(val code: String) : AgentMarkdownBlock
    data class Quote(val text: String) : AgentMarkdownBlock
    data class ListBlock(val items: List<AgentMarkdownListItem>) : AgentMarkdownBlock
    data object Rule : AgentMarkdownBlock
    data class Table(val header: List<String>, val rows: List<List<String>>) : AgentMarkdownBlock
}

internal data class AgentMarkdownListItem(
    val marker: String,
    val level: Int,
    val text: String
)

internal object AgentMarkdownParser {
    private val headingRegex = Regex("""^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$""")
    private val ruleRegex = Regex("""^\s{0,3}([-*_])(\s*\1){2,}\s*$""")
    private val listRegex = Regex("""^(\s*)([-*+]|\d{1,9}[.)])\s+(.*)$""")
    private val tableDividerRegex = Regex("""^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$""")
    private val imageRegex = Regex("""!\[([^\]]*)\]\([^)]*\)""")

    private fun isFence(line: String): Boolean = line.trim().startsWith("```")
    private fun isQuote(line: String): Boolean = line.trim().startsWith(">")

    private fun splitTableRow(line: String): List<String> {
        var trimmed = line.trim()
        if (trimmed.startsWith("|")) trimmed = trimmed.drop(1)
        if (trimmed.endsWith("|")) trimmed = trimmed.dropLast(1)
        return trimmed.split('|').map { it.trim() }
    }

    /** 防止大模型输出虚构图片链接发起无效网络图片请求：图片一律替换为文字占位。 */
    private fun replaceImages(text: String): String =
        imageRegex.replace(text) { match ->
            val alt = match.groupValues[1].trim()
            if (alt.isEmpty()) "[图片]" else "[图片：$alt]"
        }

    fun parse(source: String): List<AgentMarkdownBlock> {
        val lines = replaceImages(source).split('\n')
        val blocks = ArrayList<AgentMarkdownBlock>()
        val paragraph = ArrayList<String>()

        fun flushParagraph() {
            if (paragraph.isEmpty()) return
            blocks += AgentMarkdownBlock.Paragraph(paragraph.joinToString("\n"))
            paragraph.clear()
        }

        var index = 0
        while (index < lines.size) {
            val line = lines[index]
            val trimmed = line.trim()

            if (isFence(line)) {
                flushParagraph()
                val code = ArrayList<String>()
                index += 1
                while (index < lines.size && !isFence(lines[index])) {
                    code += lines[index]
                    index += 1
                }
                index += 1
                blocks += AgentMarkdownBlock.Code(code.joinToString("\n"))
                continue
            }
            if (trimmed.isEmpty()) {
                flushParagraph()
                index += 1
                continue
            }
            val headingMatch = headingRegex.matchEntire(line)
            if (headingMatch != null) {
                flushParagraph()
                blocks += AgentMarkdownBlock.Heading(
                    level = headingMatch.groupValues[1].length,
                    text = headingMatch.groupValues[2]
                )
                index += 1
                continue
            }
            if (ruleRegex.matches(line)) {
                flushParagraph()
                blocks += AgentMarkdownBlock.Rule
                index += 1
                continue
            }
            if (isQuote(line)) {
                flushParagraph()
                val quoted = ArrayList<String>()
                while (index < lines.size && isQuote(lines[index])) {
                    var content = lines[index].trim().drop(1)
                    if (content.startsWith(" ")) content = content.drop(1)
                    quoted += content
                    index += 1
                }
                blocks += AgentMarkdownBlock.Quote(quoted.joinToString("\n"))
                continue
            }
            if (trimmed.contains('|') && index + 1 < lines.size &&
                lines[index + 1].contains('-') && tableDividerRegex.matches(lines[index + 1])
            ) {
                flushParagraph()
                val header = splitTableRow(line)
                val rows = ArrayList<List<String>>()
                index += 2
                while (index < lines.size &&
                    lines[index].contains('|') &&
                    lines[index].trim().isNotEmpty()
                ) {
                    val row = splitTableRow(lines[index]).toMutableList()
                    while (row.size < header.size) row += ""
                    rows += row.take(header.size)
                    index += 1
                }
                blocks += AgentMarkdownBlock.Table(header = header, rows = rows)
                continue
            }
            if (listRegex.matches(line)) {
                flushParagraph()
                val items = ArrayList<AgentMarkdownListItem>()
                while (index < lines.size) {
                    val current = lines[index]
                    val match = listRegex.matchEntire(current)
                    if (match != null) {
                        val indent = match.groupValues[1].fold(0) { acc, ch -> acc + if (ch == '\t') 4 else 1 }
                        val rawMarker = match.groupValues[2]
                        val marker = if (rawMarker.firstOrNull()?.isDigit() == true) {
                            rawMarker.replace(')', '.')
                        } else {
                            "•"
                        }
                        items += AgentMarkdownListItem(
                            marker = marker,
                            level = minOf(4, indent / 2),
                            text = match.groupValues[3]
                        )
                        index += 1
                    } else if (current.trim().isEmpty()) {
                        if (index + 1 < lines.size && listRegex.matches(lines[index + 1])) {
                            index += 1
                        } else {
                            break
                        }
                    } else if ((current.startsWith(" ") || current.startsWith("\t")) &&
                        !isFence(current) && items.isNotEmpty()
                    ) {
                        val last = items.last()
                        items[items.lastIndex] = last.copy(text = "${last.text}\n${current.trim()}")
                        index += 1
                    } else {
                        break
                    }
                }
                val base = items.minOfOrNull { it.level } ?: 0
                blocks += AgentMarkdownBlock.ListBlock(
                    items.map { it.copy(level = it.level - base) }
                )
                continue
            }

            paragraph += trimmed
            index += 1
        }
        flushParagraph()
        return blocks
    }
}

/**
 * Filmly Agent 专用 Markdown 渲染组件（双主题语义适配）：
 * - 内联与代码块使用语义次级表面色 `surface2`；
 * - 链接、引用左边界与脉冲指示器使用品牌强调色；
 * - 支持选中复制与流式安全补全。
 */
@Composable
fun AgentMarkdownView(
    data: String,
    modifier: Modifier = Modifier,
    isStreaming: Boolean = false,
    textColor: Color? = null,
    selectable: Boolean = true
) {
    val c = FilmlyTheme.colors
    val normalized = remember(data, isStreaming) {
        agentSanitizeStreamingMarkdown(data, isStreaming = isStreaming)
    }
    if (normalized.isBlank()) return

    val blocks = remember(normalized) { AgentMarkdownParser.parse(normalized) }
    val foreground = textColor ?: c.textPrimary

    val content: @Composable () -> Unit = {
        Column(
            modifier = modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            blocks.forEach { block ->
                AgentMarkdownBlockView(block = block, foreground = foreground)
            }
        }
    }

    if (selectable) {
        SelectionContainer { content() }
    } else {
        content()
    }
}

@Composable
private fun AgentMarkdownBlockView(
    block: AgentMarkdownBlock,
    foreground: Color
) {
    val c = FilmlyTheme.colors
    when (block) {
        is AgentMarkdownBlock.Heading -> AgentMarkdownHeading(block.level, block.text, foreground)

        is AgentMarkdownBlock.Paragraph -> Text(
            text = buildInlineMarkdown(block.text, baseWeight = FontWeight.Normal, baseColor = foreground),
            style = filmlyTextStyle(14.5, lineHeight = 1.6, letterSpacing = 0.0, color = foreground)
        )

        is AgentMarkdownBlock.Code -> {
            val shape = RoundedCornerShape(12.dp)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(c.surface2, shape)
                    .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 14.dp, vertical = 12.dp)
            ) {
                Text(
                    text = block.code,
                    color = c.textPrimary,
                    style = filmlyTextStyle(
                        13,
                        lineHeight = 1.45,
                        letterSpacing = 0.0,
                        color = c.textPrimary,
                        fontFamily = FontFamily.Monospace
                    )
                )
            }
        }

        is AgentMarkdownBlock.Quote -> {
            val shape = RoundedCornerShape(8.dp)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(shape)
                    .background(c.surface1)
                    .height(IntrinsicSize.Min)
            ) {
                Box(
                    modifier = Modifier
                        .width(3.dp)
                        .fillMaxHeight()
                        .background(c.accent)
                )
                Text(
                    text = buildInlineMarkdown(block.text, baseWeight = FontWeight.Normal, baseColor = c.textSecondary),
                    style = filmlyTextStyle(14, lineHeight = 1.55, letterSpacing = 0.0, color = c.textSecondary),
                    modifier = Modifier
                        .weight(1f)
                        .padding(horizontal = 12.dp, vertical = 8.dp)
                )
            }
        }

        is AgentMarkdownBlock.ListBlock -> {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                block.items.forEach { item ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(start = (item.level * 22).dp),
                        verticalAlignment = Alignment.Top
                    ) {
                        Text(
                            text = item.marker,
                            color = foreground,
                            style = filmlyTextStyle(
                                14.5,
                                FontWeight.SemiBold,
                                lineHeight = 1.6,
                                letterSpacing = 0.0,
                                tabularFigures = true
                            ),
                            textAlign = TextAlign.End,
                            modifier = Modifier
                                .widthIn(min = 22.dp)
                                .padding(end = 6.dp)
                        )
                        Text(
                            text = buildInlineMarkdown(item.text, baseWeight = FontWeight.Normal, baseColor = foreground),
                            style = filmlyTextStyle(14.5, lineHeight = 1.6, letterSpacing = 0.0, color = foreground),
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
        }

        AgentMarkdownBlock.Rule -> {
            val dividerColor = c.divider
            Box(
                modifier = Modifier
                    .fillMaxWidth()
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

        is AgentMarkdownBlock.Table -> AgentMarkdownTable(header = block.header, rows = block.rows, foreground = foreground)
    }
}

@Composable
private fun AgentMarkdownHeading(level: Int, text: String, foreground: Color) {
    val c = FilmlyTheme.colors
    when (level) {
        1 -> Text(
            text = buildInlineMarkdown(text, FontWeight.Bold, foreground),
            style = filmlyTextStyle(20, FontWeight.Bold, lineHeight = 1.35, letterSpacing = -0.3, color = foreground),
            modifier = Modifier.padding(top = 6.dp, bottom = 2.dp)
        )
        2 -> Text(
            text = buildInlineMarkdown(text, FontWeight.Bold, foreground),
            style = filmlyTextStyle(17.5, FontWeight.Bold, lineHeight = 1.38, letterSpacing = -0.2, color = foreground),
            modifier = Modifier.padding(top = 5.dp, bottom = 2.dp)
        )
        3 -> Text(
            text = buildInlineMarkdown(text, FontWeight.Bold, foreground),
            style = filmlyTextStyle(15.5, FontWeight.Bold, lineHeight = 1.4, letterSpacing = 0.0, color = foreground),
            modifier = Modifier.padding(top = 4.dp, bottom = 2.dp)
        )
        4, 5 -> Text(
            text = buildInlineMarkdown(text, FontWeight.SemiBold, foreground),
            style = filmlyTextStyle(14.5, FontWeight.SemiBold, lineHeight = 1.45, letterSpacing = 0.0, color = foreground)
        )
        else -> Text(
            text = buildInlineMarkdown(text, FontWeight.SemiBold, c.textSecondary),
            style = filmlyTextStyle(13.5, FontWeight.SemiBold, lineHeight = 1.6, letterSpacing = 0.0, color = c.textSecondary)
        )
    }
}

@Composable
private fun AgentMarkdownTable(
    header: List<String>,
    rows: List<List<String>>,
    foreground: Color
) {
    val c = FilmlyTheme.colors
    val dividerColor = c.divider
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .border(0.8.dp, dividerColor)
    ) {
        AgentMarkdownTableRow(cells = header, isHeader = true, foreground = foreground)
        rows.forEach { row ->
            AgentMarkdownTableRow(cells = row, isHeader = false, foreground = foreground)
        }
    }
}

@Composable
private fun AgentMarkdownTableRow(
    cells: List<String>,
    isHeader: Boolean,
    foreground: Color
) {
    val dividerColor = FilmlyTheme.colors.divider
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(IntrinsicSize.Min)
    ) {
        cells.forEach { cell ->
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight()
                    .border(0.4.dp, dividerColor)
                    .padding(horizontal = 10.dp, vertical = 7.dp),
                contentAlignment = Alignment.TopStart
            ) {
                Text(
                    text = buildInlineMarkdown(
                        cell,
                        baseWeight = if (isHeader) FontWeight.Bold else FontWeight.Normal,
                        baseColor = foreground
                    ),
                    style = filmlyTextStyle(
                        13,
                        weight = if (isHeader) FontWeight.Bold else FontWeight.Normal,
                        lineHeight = if (isHeader) 1.6 else 1.45,
                        letterSpacing = 0.0,
                        color = foreground
                    )
                )
            }
        }
    }
}

@Composable
private fun buildInlineMarkdown(
    source: String,
    baseWeight: FontWeight,
    baseColor: Color
): AnnotatedString {
    val c = FilmlyTheme.colors
    return remember(source, baseWeight, baseColor, c) {
        buildAnnotatedString {
            appendInlineMarkdown(
                source = source,
                baseWeight = baseWeight,
                baseColor = baseColor,
                codeColor = c.textPrimary,
                codeBg = c.surface2,
                mutedColor = c.textMuted,
                accentColor = c.accent
            )
        }
    }
}

private val inlineTokenRegex = Regex(
    """`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*\*([^*]+)\*\*|__([^_]+)__|~~([^~]+)~~|\*([^*\n]+)\*|_([^_\n]+)_"""
)

private fun AnnotatedString.Builder.appendInlineMarkdown(
    source: String,
    baseWeight: FontWeight,
    baseColor: Color,
    codeColor: Color,
    codeBg: Color,
    mutedColor: Color,
    accentColor: Color
) {
    var cursor = 0
    for (match in inlineTokenRegex.findAll(source)) {
        val start = match.range.first
        if (start > cursor) {
            append(source.substring(cursor, start))
        }
        when {
            match.groups[1] != null -> {
                pushStyle(
                    SpanStyle(
                        color = codeColor,
                        background = codeBg,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 13.sp
                    )
                )
                append(match.groupValues[1])
                pop()
            }
            match.groups[2] != null -> {
                val label = match.groupValues[2]
                val url = match.groupValues[3]
                pushLink(
                    LinkAnnotation.Url(
                        url = url,
                        styles = TextLinkStyles(
                            style = SpanStyle(
                                color = accentColor,
                                textDecoration = TextDecoration.Underline
                            )
                        )
                    )
                )
                append(label)
                pop()
            }
            match.groups[4] != null || match.groups[5] != null -> {
                val inner = match.groups[4]?.value ?: match.groupValues[5]
                pushStyle(SpanStyle(fontWeight = FontWeight.Bold, color = baseColor))
                append(inner)
                pop()
            }
            match.groups[6] != null -> {
                pushStyle(SpanStyle(textDecoration = TextDecoration.LineThrough, color = mutedColor))
                append(match.groupValues[6])
                pop()
            }
            match.groups[7] != null || match.groups[8] != null -> {
                val inner = match.groups[7]?.value ?: match.groupValues[8]
                pushStyle(SpanStyle(fontStyle = FontStyle.Italic, fontWeight = baseWeight, color = baseColor))
                append(inner)
                pop()
            }
        }
        cursor = match.range.last + 1
    }
    if (cursor < source.length) {
        append(source.substring(cursor))
    }
}

/** 流式生成态脉冲指示与快速停止行：仅在生成进行中挂载。对应 Flutter `AgentStreamingPulseBar`。 */
@Composable
fun AgentStreamingPulseBar(
    onStop: () -> Unit,
    modifier: Modifier = Modifier,
    statusText: String = "正在生成…"
) {
    val c = FilmlyTheme.colors
    val transition = rememberInfiniteTransition(label = "agentStreamingPulse")
    val alpha by transition.animateFloat(
        initialValue = 0.35f,
        targetValue = 1.0f,
        animationSpec = infiniteRepeatable(
            animation = tween(900),
            repeatMode = RepeatMode.Reverse
        ),
        label = "pulseAlpha"
    )

    Row(
        modifier = modifier.filmlyTag("agent_streaming_indicator"),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(7.dp)
                .alpha(alpha)
                .background(c.accent, CircleShape)
        )
        Spacer(Modifier.width(7.dp))
        Text(
            text = statusText,
            color = c.textMuted,
            style = filmlyTextStyle(12, letterSpacing = 0.0),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false)
        )
        Spacer(Modifier.width(10.dp))
        val pillShape = RoundedCornerShape(999.dp)
        Row(
            modifier = Modifier
                .filmlyTag("agent_live_stop_button")
                .clip(pillShape)
                .filmlyClickable(onClick = onStop)
                .background(c.surface1, pillShape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, pillShape)
                .padding(horizontal = 9.dp, vertical = 3.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = Icons.Rounded.Stop,
                contentDescription = "停止生成",
                tint = c.textSecondary,
                modifier = Modifier.size(12.dp)
            )
            Spacer(Modifier.width(3.dp))
            Text(
                text = "停止生成",
                color = c.textSecondary,
                style = filmlyTextStyle(11, FontWeight.SemiBold, letterSpacing = 0.0)
            )
        }
    }
}
