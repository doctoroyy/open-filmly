package com.openfilmly.core.agent

import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.text.Normalizer

/** 历史卡片仅用于确定曾展示过的 ID 和顺序。检索和输出一律使用当前片库的公开字段。 */
internal object AgentConversationRecall {
    private val opaqueId = Regex("[a-zA-Z0-9_-]{1,96}")
    private val year = Regex("[12][0-9]{3}")
    private val separator = Regex("""[^\p{L}\p{N}]+""")

    private fun normalize(text: String) = Normalizer.normalize(text, Normalizer.Form.NFKC).lowercase()
    private fun safe(text: String) = !AgentContextPolicy.hasLocation.containsMatchIn(text) && text.none { it.isISOControl() }

    suspend fun search(database: IntelligenceDatabase, library: MediaRepository, args: JsonObject): AgentToolOutcome {
        val query = args["query"]
        val text = (query as? JsonPrimitive)?.takeIf { it.isString }?.content?.trim()
        val normalized = normalize(text.orEmpty())
        // Use the same title, genre, type and date parsing as ordinary library search.
        val parsed = AgentDiscovery.parse(normalized, stripIntent = false)
        val filters = parsed.takeIf { args ->
            args.keys.all { it in setOf("query", "minYear", "maxYear", "genre", "mediaType", "excludeGenre") }
        } ?: AgentJson.obj("query" to normalized)
        val words = filters["query"].agentString.orEmpty().split(separator).filter(String::isNotEmpty)
        if ((query != null && text == null) || normalized.length > 120 || !safe(normalized) ||
            (normalized.isNotEmpty() && normalized.none(Char::isLetterOrDigit))) {
            return AgentToolOutcome(false, "请提供简短的片名、年份或类型关键词。", AgentJson.obj("error" to "invalid_query"))
        }
        val limit = (args["limit"].agentInt ?: 6).coerceIn(1, 12)
        return try {
            val ids = historyIds(database)
            val cards = mutableListOf<AgentResultItem>()
            for (item in library.findByIds(ids)) {
                val title = item.title.trim()
                if (title.isEmpty() || !safe(normalize(title))) continue
                val date = item.year.takeIf(year::matches).orEmpty()
                val type = when (item.type) {
                    MediaType.MOVIE -> "movie 电影"
                    MediaType.TV -> "tv 剧集 电视剧"
                    MediaType.UNKNOWN -> ""
                }
                if (filters["minYear"].agentInt?.let { (date.toIntOrNull() ?: Int.MIN_VALUE) < it } == true) continue
                if (filters["maxYear"].agentInt?.let { (date.toIntOrNull() ?: Int.MAX_VALUE) > it } == true) continue
                if (filters["mediaType"].agentString?.let { it != item.type.rawValue } == true) continue
                val labels = item.genres.filter { safe(normalize(it)) }
                if (filters["genre"].agentString?.let { term -> labels.none { term in it } } == true) continue
                if (filters["excludeGenre"].agentString?.let { term -> labels.any { term in it } } == true) continue
                val fields = listOf(title, date, type) + labels
                val searchable = normalize(fields.joinToString(" "))
                if (!words.all { it in searchable }) continue
                cards += AgentResultItem(
                    id = item.id, mediaId = item.id, subtitle = date,
                    title = title.take(120).dropLastWhile { it.isHighSurrogate() },
                )
                if (cards.size == limit) break
            }
            val items = cards.map { mapOf("id" to it.mediaId, "title" to it.title, "year" to it.subtitle) }
            AgentToolOutcome(
                success = true,
                summary = if (cards.isEmpty()) "历史对话中没有找到匹配的在库影片" else "找到 " + cards.size + " 部历史对话展示过的影片",
                output = AgentJson.obj("count" to cards.size, "items" to items),
                resultItems = cards,
            )
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // 数据库错误可能包含路径或损坏记录，不能转交给模型。
            AgentToolOutcome(false, "暂时无法读取历史选片。", AgentJson.obj("error" to "recall_failed"))
        }
    }

    private suspend fun historyIds(database: IntelligenceDatabase): Set<String> {
        database.ensureInitialized()
        // 不读取会话标题、消息原文或记忆内容。排除回查产生的副本，避免删除原会话后依旧命中。
        // 不依赖 SQLite JSON 扩展，单次最多读取 128 × 32 KiB 的卡片数据。
        val rows = database.driver.query(
            """
            SELECT m.items_json FROM agent_conversation_messages AS m
            INNER JOIN agent_conversations AS c ON m.conversation_id = c.id
            WHERE m.role = 'assistant' AND m.status = 'completed'
              AND m.items_json <> '[]' AND length(CAST(m.items_json AS BLOB)) <= 32768
              AND instr(m.tool_traces_json, '"remember_preference"') = 0
              AND instr(m.tool_traces_json, '"recall_conversations"') = 0
            ORDER BY m.created_at_ms DESC, m.rowid DESC LIMIT 128
            """.trimIndent()
        )
        val ids = linkedSetOf<String>()
        for (row in rows) {
            for (card in AgentJson.decodeElement(row.string("items_json")).agentObjectList) {
                val id = card["mediaId"] as? JsonPrimitive ?: continue
                if (id.isString && opaqueId.matches(id.content)) ids += id.content
                if (ids.size == 500) return ids
            }
        }
        return ids
    }
}
