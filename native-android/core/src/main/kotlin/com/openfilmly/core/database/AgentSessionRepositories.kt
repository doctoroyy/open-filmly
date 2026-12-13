package com.openfilmly.core.database

import com.openfilmly.core.agent.AgentJson
import com.openfilmly.core.agent.AgentPlan
import com.openfilmly.core.agent.AgentPlanError
import com.openfilmly.core.agent.AgentPlanOperation
import com.openfilmly.core.agent.AgentPlanPreviewItem
import com.openfilmly.core.agent.AgentPlanRun
import com.openfilmly.core.agent.AgentPlanRunStatus
import com.openfilmly.core.agent.agentObjectList
import com.openfilmly.core.models.AgentConversation
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.core.models.SmartCollection
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject

private val agentSessionJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
}

// MARK: - 审批计划运行仓储（移植自 Flutter `agent_run_repository.dart`）

/**
 * `agent_plan_runs` 表：保存 Filmly Agent 生成的可审批计划及其执行回执。
 * 与旧的 `media_agent_runs`（快照回滚式重命名）互不干扰。
 */
class AgentPlanRunRepository(private val database: IntelligenceDatabase) {
    @Volatile
    private var prepared = false

    private suspend fun prepare() {
        if (prepared) return
        database.ensureInitialized()
        database.driver.execute(
            """
            CREATE TABLE IF NOT EXISTS agent_plan_runs (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT,
                operation TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'planned',
                plan_json TEXT NOT NULL,
                preview_json TEXT NOT NULL DEFAULT '[]',
                result_json TEXT,
                error TEXT,
                created_at_ms INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            """.trimIndent()
        )
        database.driver.execute(
            "CREATE INDEX IF NOT EXISTS idx_agent_plan_runs_conversation ON agent_plan_runs(conversation_id, updated_at_ms);"
        )
        prepared = true
    }

    suspend fun create(plan: AgentPlan): AgentPlanRun {
        prepare()
        database.driver.execute(
            """
            INSERT INTO agent_plan_runs (
                id, conversation_id, operation, status, plan_json, preview_json, created_at_ms, updated_at_ms
            ) VALUES (?, NULL, ?, 'planned', ?, ?, ?, ?);
            """.trimIndent(),
            listOf(
                SqlValue.of(plan.id),
                SqlValue.of(plan.operation.rawValue),
                SqlValue.of(AgentJson.encode(plan.toJson())),
                SqlValue.of(encodePreview(plan.preview)),
                SqlValue.of(plan.createdAtEpochMs),
                SqlValue.of(plan.createdAtEpochMs),
            )
        )
        return getById(plan.id) ?: throw AgentPlanError("找不到 Agent 计划")
    }

    suspend fun getById(id: String): AgentPlanRun? {
        prepare()
        return database.driver.query(
            "SELECT * FROM agent_plan_runs WHERE id = ? LIMIT 1;",
            listOf(SqlValue.of(id))
        ).firstOrNull()?.let(::mapRow)
    }

    suspend fun list(limit: Int = 50): List<AgentPlanRun> {
        prepare()
        return database.driver.query(
            "SELECT * FROM agent_plan_runs ORDER BY updated_at_ms DESC LIMIT ?;",
            listOf(SqlValue.of(maxOf(1, limit)))
        ).mapNotNull(::mapRow)
    }

    /** 更新状态；`result` 为 null 时保留已有回执，`error` 总是覆盖（与 Flutter 一致）。 */
    suspend fun setStatus(
        id: String,
        status: AgentPlanRunStatus,
        result: JsonObject? = null,
        error: String? = null,
    ) {
        prepare()
        val now = System.currentTimeMillis()
        if (result != null) {
            database.driver.execute(
                "UPDATE agent_plan_runs SET status = ?, result_json = ?, error = ?, updated_at_ms = ? WHERE id = ?;",
                listOf(
                    SqlValue.of(status.rawValue),
                    SqlValue.of(AgentJson.encode(result)),
                    SqlValue.of(error),
                    SqlValue.of(now),
                    SqlValue.of(id),
                )
            )
        } else {
            database.driver.execute(
                "UPDATE agent_plan_runs SET status = ?, error = ?, updated_at_ms = ? WHERE id = ?;",
                listOf(
                    SqlValue.of(status.rawValue),
                    SqlValue.of(error),
                    SqlValue.of(now),
                    SqlValue.of(id),
                )
            )
        }
    }

    /** 为排除条目与指纹复核重写已保存的计划 / 预览；仅在计划仍处于 planned 状态时有效。 */
    suspend fun replacePlan(plan: AgentPlan) {
        val existing = getById(plan.id) ?: throw AgentPlanError("找不到 Agent 计划")
        if (existing.status != AgentPlanRunStatus.PLANNED) {
            throw AgentPlanError("只有计划中的条目可以更新预览范围")
        }
        database.driver.execute(
            """
            UPDATE agent_plan_runs
            SET operation = ?, plan_json = ?, preview_json = ?, updated_at_ms = ?
            WHERE id = ?;
            """.trimIndent(),
            listOf(
                SqlValue.of(plan.operation.rawValue),
                SqlValue.of(AgentJson.encode(plan.toJson())),
                SqlValue.of(encodePreview(plan.preview)),
                SqlValue.of(System.currentTimeMillis()),
                SqlValue.of(plan.id),
            )
        )
    }

    suspend fun assignConversation(id: String, conversationId: String) {
        prepare()
        database.driver.execute(
            "UPDATE agent_plan_runs SET conversation_id = ?, updated_at_ms = ? WHERE id = ?;",
            listOf(SqlValue.of(conversationId), SqlValue.of(System.currentTimeMillis()), SqlValue.of(id))
        )
    }

    /** 应用异常退出时把卡在 running 的计划恢复为 confirmed，便于用户重新执行。 */
    suspend fun recoverInterrupted() {
        prepare()
        database.driver.execute(
            "UPDATE agent_plan_runs SET status = 'confirmed', updated_at_ms = ? WHERE status = 'running';",
            listOf(SqlValue.of(System.currentTimeMillis()))
        )
    }

    private fun encodePreview(preview: List<AgentPlanPreviewItem>): String =
        AgentJson.encodeElement(JsonArray(preview.map { it.toJson() }))

    private fun mapRow(row: SqlRow): AgentPlanRun? {
        val plan = AgentPlan.fromJson(AgentJson.decodeObject(row.string("plan_json"))) ?: return null
        val preview = AgentJson.decodeElement(row.string("preview_json"))
            ?.agentObjectList
            ?.map(AgentPlanPreviewItem::fromJson)
            ?: plan.preview
        return AgentPlanRun(
            id = row.requiredString("id"),
            conversationId = row.string("conversation_id"),
            operation = AgentPlanOperation.fromRaw(row.string("operation")) ?: plan.operation,
            status = AgentPlanRunStatus.fromRaw(row.string("status")),
            plan = plan,
            preview = preview,
            result = AgentJson.decodeObject(row.string("result_json")),
            error = row.string("error"),
            createdAtEpochMs = row.requiredLong("created_at_ms"),
            updatedAtEpochMs = row.requiredLong("updated_at_ms"),
        )
    }
}

// MARK: - 会话仓储门面（对应 Flutter `AgentConversationRepository` 的调用形态）

/**
 * 在既有 `agent_conversations` / `agent_conversation_messages` 表之上，
 * 提供 Agent 对话页需要的创建、列表、追加、重命名与删除操作。
 */
class AgentConversationStore(private val database: IntelligenceDatabase) {

    suspend fun create(
        id: String,
        title: String,
        createdAtEpochMs: Long = System.currentTimeMillis(),
    ): AgentConversation {
        database.ensureInitialized()
        val conversation = AgentConversation(
            id = id,
            title = title.trim().ifEmpty { "新对话" },
            createdAtEpochMs = createdAtEpochMs,
            updatedAtEpochMs = createdAtEpochMs,
        )
        database.driver.execute(
            """
            INSERT INTO agent_conversations (
                id, title, pinned_media_id, last_message_preview, message_count, created_at_ms, updated_at_ms
            ) VALUES (?, ?, NULL, '', 0, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, updated_at_ms = excluded.updated_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(conversation.id),
                SqlValue.of(conversation.title),
                SqlValue.of(createdAtEpochMs),
                SqlValue.of(createdAtEpochMs),
            )
        )
        return conversation
    }

    /** 全部会话，最近更新的在前。 */
    suspend fun list(limit: Int = 500): List<AgentConversation> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM agent_conversations ORDER BY updated_at_ms DESC, rowid DESC LIMIT ?;",
            listOf(SqlValue.of(maxOf(1, limit)))
        ).map { row ->
            AgentConversation(
                id = row.requiredString("id"),
                title = row.requiredString("title"),
                pinnedMediaId = row.string("pinned_media_id"),
                lastMessagePreview = row.requiredString("last_message_preview"),
                messageCount = row.requiredInt("message_count"),
                createdAtEpochMs = row.requiredLong("created_at_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms"),
            )
        }
    }

    suspend fun listMessages(conversationId: String): List<AgentConversationMessage> {
        database.ensureInitialized()
        return database.driver.query(
            """
            SELECT * FROM agent_conversation_messages
            WHERE conversation_id = ?
            ORDER BY created_at_ms ASC, rowid ASC;
            """.trimIndent(),
            listOf(SqlValue.of(conversationId))
        ).map { row ->
            AgentConversationMessage(
                id = row.requiredString("id"),
                conversationId = row.requiredString("conversation_id"),
                role = AgentConversationRole.fromRaw(row.string("role")),
                content = row.requiredString("content"),
                status = AgentConversationMessageStatus.fromRaw(row.string("status")),
                runId = row.string("run_id"),
                items = runCatching {
                    agentSessionJson.decodeFromString<List<AgentResultItem>>(row.requiredString("items_json", "[]"))
                }.getOrDefault(emptyList()),
                toolTraces = runCatching {
                    agentSessionJson.decodeFromString<List<AgentToolTrace>>(row.requiredString("tool_traces_json", "[]"))
                }.getOrDefault(emptyList()),
                createdAtEpochMs = row.requiredLong("created_at_ms"),
            )
        }
    }

    suspend fun appendMessage(
        conversationId: String,
        id: String,
        role: AgentConversationRole,
        content: String,
        toolTraces: List<AgentToolTrace> = emptyList(),
        resultItems: List<AgentResultItem> = emptyList(),
        planId: String? = null,
        status: AgentConversationMessageStatus = AgentConversationMessageStatus.COMPLETED,
        createdAtEpochMs: Long = System.currentTimeMillis(),
    ): AgentConversationMessage {
        database.ensureInitialized()
        val message = AgentConversationMessage(
            id = id,
            conversationId = conversationId,
            role = role,
            content = content,
            status = status,
            runId = planId,
            items = resultItems,
            toolTraces = toolTraces,
            createdAtEpochMs = createdAtEpochMs,
        )
        database.driver.withTransaction { tx ->
            tx.execute(
                """
                INSERT INTO agent_conversation_messages (
                    id, conversation_id, role, content, status, run_id,
                    items_json, evidences_json, actions_json, tool_traces_json, created_at_ms
                ) VALUES (?, ?, ?, ?, ?, ?, ?, '[]', '[]', ?, ?);
                """.trimIndent(),
                listOf(
                    SqlValue.of(message.id),
                    SqlValue.of(message.conversationId),
                    SqlValue.of(message.role.rawValue),
                    SqlValue.of(message.content),
                    SqlValue.of(message.status.rawValue),
                    SqlValue.of(message.runId),
                    SqlValue.of(agentSessionJson.encodeToString(message.items)),
                    SqlValue.of(agentSessionJson.encodeToString(message.toolTraces)),
                    SqlValue.of(message.createdAtEpochMs),
                )
            )
            tx.execute(
                """
                UPDATE agent_conversations
                SET last_message_preview = ?, message_count = message_count + 1, updated_at_ms = ?
                WHERE id = ?;
                """.trimIndent(),
                listOf(
                    SqlValue.of(previewFor(content)),
                    SqlValue.of(createdAtEpochMs),
                    SqlValue.of(conversationId),
                )
            )
        }
        return message
    }

    suspend fun rename(id: String, title: String) {
        val value = title.trim()
        if (value.isEmpty()) return
        database.ensureInitialized()
        database.driver.execute(
            "UPDATE agent_conversations SET title = ?, updated_at_ms = ? WHERE id = ?;",
            listOf(SqlValue.of(value), SqlValue.of(System.currentTimeMillis()), SqlValue.of(id))
        )
    }

    /** 删除会话及其消息；不触碰审批计划、智能合集、字幕产物与核心媒体库数据。 */
    suspend fun deleteById(id: String) {
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            tx.execute(
                "DELETE FROM agent_conversation_messages WHERE conversation_id = ?;",
                listOf(SqlValue.of(id))
            )
            tx.execute("DELETE FROM agent_conversations WHERE id = ?;", listOf(SqlValue.of(id)))
        }
    }

    /** 截断指定会话中从 `messageId`（含）起的所有后续消息，用于编辑重发与重新生成。 */
    suspend fun truncateFrom(conversationId: String, messageId: String) {
        database.ensureInitialized()
        val rows = database.driver.query(
            """
            SELECT id, content, created_at_ms
            FROM agent_conversation_messages
            WHERE conversation_id = ?
            ORDER BY created_at_ms ASC, rowid ASC;
            """.trimIndent(),
            listOf(SqlValue.of(conversationId))
        )
        val targetIndex = rows.indexOfFirst { it.requiredString("id") == messageId }
        if (targetIndex < 0) return
        val idsToDelete = rows.subList(targetIndex, rows.size).map { it.requiredString("id") }
        val remaining = rows.subList(0, targetIndex)
        val lastRemaining = remaining.lastOrNull()
        val nextPreview = lastRemaining?.let { previewFor(it.requiredString("content")) } ?: ""
        val nextUpdated = lastRemaining?.requiredLong("created_at_ms") ?: System.currentTimeMillis()
        database.driver.withTransaction { tx ->
            for (id in idsToDelete) {
                tx.execute(
                    "DELETE FROM agent_conversation_messages WHERE conversation_id = ? AND id = ?;",
                    listOf(SqlValue.of(conversationId), SqlValue.of(id))
                )
            }
            tx.execute(
                """
                UPDATE agent_conversations
                SET last_message_preview = ?, message_count = ?, updated_at_ms = ?
                WHERE id = ?;
                """.trimIndent(),
                listOf(
                    SqlValue.of(nextPreview),
                    SqlValue.of(remaining.size.toLong()),
                    SqlValue.of(nextUpdated),
                    SqlValue.of(conversationId),
                )
            )
        }
    }

    private fun previewFor(content: String): String {
        val normalized = content.replace(Regex("""\s+"""), " ").trim()
        return if (normalized.length <= 96) normalized else normalized.take(96)
    }
}

// MARK: - 智能合集单条读写（Agent 审批计划的创建 / 撤销需要按 ID 操作）

class AgentSmartCollectionStore(private val database: IntelligenceDatabase) {

    suspend fun upsert(collection: SmartCollection) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO smart_collections (
                id, name, description, query, rule_json, media_ids_json,
                is_pinned, created_at_ms, updated_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                description = excluded.description,
                query = excluded.query,
                rule_json = excluded.rule_json,
                media_ids_json = excluded.media_ids_json,
                is_pinned = excluded.is_pinned,
                updated_at_ms = excluded.updated_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(collection.id),
                SqlValue.of(collection.name),
                SqlValue.of(collection.description),
                SqlValue.of(collection.query),
                SqlValue.of(collection.ruleJson),
                SqlValue.of(agentSessionJson.encodeToString(collection.mediaIds)),
                SqlValue.of(collection.isPinned),
                SqlValue.of(collection.createdAtEpochMs),
                SqlValue.of(collection.updatedAtEpochMs),
            )
        )
    }

    suspend fun delete(id: String) {
        database.ensureInitialized()
        database.driver.execute("DELETE FROM smart_collections WHERE id = ?;", listOf(SqlValue.of(id)))
    }

    /** 全部合集，最近更新的在前。 */
    suspend fun fetchAll(): List<SmartCollection> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM smart_collections ORDER BY updated_at_ms DESC, rowid DESC;"
        ).map { row ->
            SmartCollection(
                id = row.requiredString("id"),
                name = row.requiredString("name"),
                description = row.requiredString("description"),
                query = row.requiredString("query"),
                ruleJson = row.string("rule_json"),
                mediaIds = runCatching {
                    agentSessionJson.decodeFromString<List<String>>(row.requiredString("media_ids_json", "[]"))
                }.getOrDefault(emptyList()),
                isPinned = row.bool("is_pinned"),
                createdAtEpochMs = row.requiredLong("created_at_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms"),
            )
        }
    }
}
