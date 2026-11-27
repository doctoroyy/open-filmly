package com.openfilmly.open_filmly

import com.openfilmly.open_filmly.ui.screens.AgentMarkdownBlock
import com.openfilmly.open_filmly.ui.screens.AgentMarkdownParser
import com.openfilmly.open_filmly.ui.screens.agentDateGroupLabel
import com.openfilmly.open_filmly.ui.screens.agentSanitizeStreamingMarkdown
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentMarkdownAndStateUnitTest {

    @Test
    fun `streaming markdown closes unclosed code fence only while streaming`() {
        val raw = "结论如下：\n```kotlin\nval x = 1"
        val streaming = agentSanitizeStreamingMarkdown(raw, isStreaming = true)
        assertTrue(streaming.endsWith("\n```"))
        assertEquals(raw, agentSanitizeStreamingMarkdown(raw, isStreaming = false))
    }

    @Test
    fun `markdown parser handles headings lists quotes rules tables code and image placeholders`() {
        val md = """
            # 一级标题
            普通段落，含 ![海报](https://example.com/a.jpg) 占位。

            > 引用说明
            > 第二行

            - 项目一
              - 子项目
            - 项目二

            | 片名 | 评分 |
            | --- | --- |
            | 星际穿越 | 9.4 |

            ---

            ```json
            {"ok":true}
            ```
        """.trimIndent()

        val blocks = AgentMarkdownParser.parse(md)
        assertEquals(7, blocks.size)
        assertEquals(AgentMarkdownBlock.Heading(1, "一级标题"), blocks[0])
        val paragraph = blocks[1] as AgentMarkdownBlock.Paragraph
        assertTrue(paragraph.text.contains("[图片：海报]"))
        assertEquals(AgentMarkdownBlock.Quote("引用说明\n第二行"), blocks[2])
        val listBlock = blocks[3] as AgentMarkdownBlock.ListBlock
        assertEquals(3, listBlock.items.size)
        assertEquals(0, listBlock.items[0].level)
        assertEquals(1, listBlock.items[1].level)
        val table = blocks[4] as AgentMarkdownBlock.Table
        assertEquals(listOf("片名", "评分"), table.header)
        assertEquals(listOf(listOf("星际穿越", "9.4")), table.rows)
        assertEquals(AgentMarkdownBlock.Rule, blocks[5])
        assertEquals(AgentMarkdownBlock.Code("{\"ok\":true}"), blocks[6])
    }

    @Test
    fun `date group labels bucket today yesterday recent and older`() {
        val now = 1_700_000_000_000L
        assertEquals("今天", agentDateGroupLabel(now - 1_000L, nowMs = now))
        assertEquals("昨天", agentDateGroupLabel(now - 24 * 3_600_000L, nowMs = now))
        assertEquals("最近 7 天", agentDateGroupLabel(now - 3 * 86_400_000L, nowMs = now))
        assertEquals("更早", agentDateGroupLabel(now - 14 * 86_400_000L, nowMs = now))
    }
}
