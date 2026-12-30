package com.openfilmly.core.agent

import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.SqlRow
import com.openfilmly.core.database.SqlValue

/**
 * 持久化跨会话观影偏好记忆条目（对应 Swift `AgentMemoryEntry`）。
 */
data class AgentMemoryEntry(
    val key: String,
    val content: String,
    val category: String = "preference",
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
)

/**
 * 跨会话长期记忆存储（存储在 `IntelligenceDatabase` 的 `agent_memory_entries` 表中）。
 */
class AgentMemoryStore(
    private val database: IntelligenceDatabase,
) {
    @Volatile
    private var tableReady = false

    private suspend fun ensureTable() {
        database.ensureInitialized()
        if (tableReady) return
        database.driver.execute(
            """
            CREATE TABLE IF NOT EXISTS agent_memory_entries (
                key TEXT PRIMARY KEY NOT NULL,
                content TEXT NOT NULL,
                category TEXT NOT NULL,
                updated_at INTEGER NOT NULL
            );
            """.trimIndent()
        )
        tableReady = true
    }

    suspend fun upsert(
        key: String,
        content: String,
        category: String = "preference",
    ): AgentMemoryEntry {
        ensureTable()
        val normalizedKey = key.trim()
        val normalizedContent = content.trim()
        val normalizedCategory = category.trim().ifEmpty { "preference" }
        val now = System.currentTimeMillis()
        database.driver.execute(
            """
            INSERT INTO agent_memory_entries(key, content, category, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET
                content = excluded.content,
                category = excluded.category,
                updated_at = excluded.updated_at;
            """.trimIndent(),
            listOf(
                SqlValue.of(normalizedKey),
                SqlValue.of(normalizedContent),
                SqlValue.of(normalizedCategory),
                SqlValue.of(now),
            )
        )
        return AgentMemoryEntry(
            key = normalizedKey,
            content = normalizedContent,
            category = normalizedCategory,
            updatedAtEpochMs = now,
        )
    }

    suspend fun get(key: String): AgentMemoryEntry? {
        ensureTable()
        val normalizedKey = key.trim()
        if (normalizedKey.isEmpty()) return null
        val rows = database.driver.query(
            "SELECT key, content, category, updated_at FROM agent_memory_entries WHERE key = ? LIMIT 1;",
            listOf(SqlValue.of(normalizedKey))
        )
        return rows.firstOrNull()?.toEntry()
    }

    suspend fun delete(key: String): Boolean {
        ensureTable()
        val normalizedKey = key.trim()
        if (normalizedKey.isEmpty()) return false
        val existing = get(normalizedKey) ?: return false
        database.driver.execute(
            "DELETE FROM agent_memory_entries WHERE key = ?;",
            listOf(SqlValue.of(existing.key))
        )
        return true
    }

    suspend fun listAll(limit: Int = 30): List<AgentMemoryEntry> {
        ensureTable()
        val bounded = limit.coerceIn(1, 200)
        val rows = database.driver.query(
            """
            SELECT key, content, category, updated_at
            FROM agent_memory_entries
            ORDER BY updated_at DESC
            LIMIT ?;
            """.trimIndent(),
            listOf(SqlValue.of(bounded.toLong()))
        )
        return rows.map { it.toEntry() }
    }

    suspend fun renderPromptBlock(limit: Int = 12): String? {
        val entries = listAll(limit = limit)
        // 本地可保留原始偏好，但路径和连接信息不能随系统消息发送。
        val lines = entries.mapNotNull { entry ->
            if (listOf(entry.key, entry.content, entry.category).any(AgentContextPolicy.hasLocation::containsMatchIn)) return@mapNotNull null
            "- [${entry.category.take(24)}] ${entry.key.take(48)}: ${entry.content.take(160)}"
        }
        if (lines.isEmpty()) return null
        return "【用户长期观影偏好记忆】\n" + lines.joinToString("\n")
    }

    private fun SqlRow.toEntry(): AgentMemoryEntry = AgentMemoryEntry(
        key = requiredString("key"),
        content = requiredString("content"),
        category = string("category")?.takeIf { it.isNotBlank() } ?: "preference",
        updatedAtEpochMs = requiredLong("updated_at"),
    )
}

/**
 * 动态系统提示词组装器：
 * 合并基础行为准则 + 实时媒体库摘要上下文 + 持久化长期观影偏好记忆。
 */
object AgentSystemPromptBuilder {
    const val BASE_INSTRUCTION: String =
        "你是 Open Filmly 的内置影视库 Agent（Filmly Agent）。\n" +
            "你拥有一组精简正交的本地媒体库工具，请遵循以下原则：\n" +
            "1. 回答简洁、克制、专业，使用简体中文。\n" +
            "2. 优先调用只读工具获取真实媒体库数据后再回答，绝不编造库中不存在的影片或统计数字。\n" +
            "3. 当用户明确要求播放某部影片/剧集、切换收藏状态或查看数据源时，优先调用 `play_media`、`toggle_favorite` 或 `list_sources` 直接响应。\n" +
            "4. 只可用 `remember_preference` 的 list 操作查看长期记忆。保存和删除由本地明确指令处理，不能主动改写记忆。\n" +
            "5. 应用会把工具返回的影片结果渲染成可点击海报卡片，不要在正文中重复罗列冗长的影片列表。\n" +
            "6. 涉及批量写操作（创建智能合集、修正元数据、命名规范整理、批量补字幕、重建索引）必须调用对应的 propose_* 工具生成可审批计划，绝不声称已静默执行或删除任何文件。"

    suspend fun build(toolbox: AgentToolbox): String {
        val sections = ArrayList<String>(3)
        sections += BASE_INSTRUCTION

        val liveContext = runCatching { toolbox.buildLiveLibraryContext() }.getOrNull()?.trim().orEmpty()
        if (liveContext.isNotEmpty()) {
            sections += liveContext
        }

        val memoryBlock = runCatching { toolbox.memoryStore.renderPromptBlock() }.getOrNull()?.trim().orEmpty()
        if (memoryBlock.isNotEmpty()) {
            sections += memoryBlock
        }

        return sections.joinToString("\n\n")
    }
}
