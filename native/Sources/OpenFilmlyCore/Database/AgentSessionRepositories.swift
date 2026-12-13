import Foundation

// MARK: - 审批计划运行仓储（移植自 Flutter `agent_run_repository.dart`）

/// `agent_plan_runs` 表：保存 Filmly Agent 生成的可审批计划及其执行回执。
/// 与旧的 `media_agent_runs`（快照回滚式重命名）互不干扰。
public actor AgentPlanRunRepository {
    private let db: SQLiteDatabase
    private var prepared = false

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    private func prepare() async throws {
        guard !prepared else { return }
        try await db.executeBatch(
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
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_agent_plan_runs_conversation
                ON agent_plan_runs(conversation_id, updated_at);
            """
        )
        prepared = true
    }

    @discardableResult
    public func create(_ plan: AgentPlan) async throws -> AgentPlanRun {
        try await prepare()
        let now = FilmlyDateCoding.string(from: plan.createdAt)
        try await db.execute(
            """
            INSERT INTO agent_plan_runs (
                id, conversation_id, operation, status, plan_json, preview_json, created_at, updated_at
            ) VALUES (?, NULL, ?, 'planned', ?, ?, ?, ?);
            """,
            arguments: [
                .text(plan.id),
                .text(plan.operation.rawValue),
                .text(Self.encode(plan)),
                .text(Self.encode(plan.preview)),
                .text(now),
                .text(now),
            ]
        )
        guard let run = try await getById(plan.id) else {
            throw AgentPlanError("找不到 Agent 计划")
        }
        return run
    }

    public func getById(_ id: String) async throws -> AgentPlanRun? {
        try await prepare()
        let rows = try await db.query(
            "SELECT * FROM agent_plan_runs WHERE id = ? LIMIT 1;",
            arguments: [.text(id)]
        )
        return rows.first.flatMap(Self.mapRow)
    }

    public func list(limit: Int = 50) async throws -> [AgentPlanRun] {
        try await prepare()
        let rows = try await db.query(
            "SELECT * FROM agent_plan_runs ORDER BY updated_at DESC LIMIT ?;",
            arguments: [.integer(Int64(max(1, limit)))]
        )
        return rows.compactMap(Self.mapRow)
    }

    /// 更新状态；`result` 为 nil 时保留已有回执，`error` 总是覆盖（与 Flutter 一致）。
    public func setStatus(
        _ id: String,
        _ status: AgentPlanRunStatus,
        result: [String: AnyCodableValue]? = nil,
        error: String? = nil
    ) async throws {
        try await prepare()
        let now = FilmlyDateCoding.string(from: Date())
        if let result {
            try await db.execute(
                "UPDATE agent_plan_runs SET status = ?, result_json = ?, error = ?, updated_at = ? WHERE id = ?;",
                arguments: [
                    .text(status.rawValue),
                    .text(AgentJson.encode(result)),
                    error.map(SQLiteValue.text) ?? .null,
                    .text(now),
                    .text(id),
                ]
            )
        } else {
            try await db.execute(
                "UPDATE agent_plan_runs SET status = ?, error = ?, updated_at = ? WHERE id = ?;",
                arguments: [
                    .text(status.rawValue),
                    error.map(SQLiteValue.text) ?? .null,
                    .text(now),
                    .text(id),
                ]
            )
        }
    }

    /// 为排除条目与指纹复核重写已保存的计划 / 预览；仅在计划仍处于 planned 状态时有效。
    public func replacePlan(_ plan: AgentPlan) async throws {
        guard let existing = try await getById(plan.id) else {
            throw AgentPlanError("找不到 Agent 计划")
        }
        guard existing.status == .planned else {
            throw AgentPlanError("只有计划中的条目可以更新预览范围")
        }
        try await db.execute(
            """
            UPDATE agent_plan_runs
            SET operation = ?, plan_json = ?, preview_json = ?, updated_at = ?
            WHERE id = ?;
            """,
            arguments: [
                .text(plan.operation.rawValue),
                .text(Self.encode(plan)),
                .text(Self.encode(plan.preview)),
                .text(FilmlyDateCoding.string(from: Date())),
                .text(plan.id),
            ]
        )
    }

    public func assignConversation(_ id: String, conversationId: String) async throws {
        try await prepare()
        try await db.execute(
            "UPDATE agent_plan_runs SET conversation_id = ?, updated_at = ? WHERE id = ?;",
            arguments: [
                .text(conversationId),
                .text(FilmlyDateCoding.string(from: Date())),
                .text(id),
            ]
        )
    }

    /// 应用异常退出时把卡在 running 的计划恢复为 confirmed，便于用户重新执行。
    public func recoverInterrupted() async throws {
        try await prepare()
        try await db.execute(
            "UPDATE agent_plan_runs SET status = 'confirmed', updated_at = ? WHERE status = 'running';",
            arguments: [.text(FilmlyDateCoding.string(from: Date()))]
        )
    }

    // MARK: 编解码

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? makeEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func mapRow(_ row: SQLiteRow) -> AgentPlanRun? {
        guard let planData = row.string("plan_json").data(using: .utf8),
              let plan = try? makeDecoder().decode(AgentPlan.self, from: planData) else {
            return nil
        }
        let preview: [AgentPlanPreviewItem]
        if let data = row.string("preview_json").data(using: .utf8),
           let decoded = try? makeDecoder().decode([AgentPlanPreviewItem].self, from: data) {
            preview = decoded
        } else {
            preview = plan.preview
        }
        return AgentPlanRun(
            id: row.string("id"),
            conversationId: row.optionalString("conversation_id"),
            operation: AgentPlanOperation(rawValue: row.string("operation")) ?? plan.operation,
            status: AgentPlanRunStatus(rawValue: row.string("status")) ?? .planned,
            plan: plan,
            preview: preview,
            result: AgentJson.decodeObject(row.optionalString("result_json")),
            error: row.optionalString("error"),
            createdAt: FilmlyDateCoding.date(from: row.optionalString("created_at")) ?? Date(timeIntervalSince1970: 0),
            updatedAt: FilmlyDateCoding.date(from: row.optionalString("updated_at")) ?? Date(timeIntervalSince1970: 0)
        )
    }
}

// MARK: - 会话仓储门面（对应 Flutter `AgentConversationRepository` 的调用形态）

/// 在既有 `agent_conversations` / `agent_conversation_messages` 表之上，
/// 提供 Agent 对话页需要的创建、列表、追加、重命名与删除操作。
public struct AgentConversationStore: Sendable {
    private let store: IntelligenceStore

    public init(store: IntelligenceStore) {
        self.store = store
    }

    @discardableResult
    public func create(id: String, title: String) async throws -> AgentConversation {
        try await store.conversations.createConversation(id: id, title: title)
    }

    /// 全部会话，最近更新的在前。
    public func list() async throws -> [AgentConversation] {
        try await store.conversations.fetchConversations(limit: 500)
    }

    public func listMessages(_ conversationId: String) async throws -> [AgentConversationMessage] {
        let rows = try await store.database.db.query(
            """
            SELECT id FROM agent_conversation_messages
            WHERE conversation_id = ?
            ORDER BY created_at ASC, rowid ASC;
            """,
            arguments: [.text(conversationId)]
        )
        let order = rows.map { $0.string("id") }
        let messages = try await store.conversations.fetchMessages(conversationId: conversationId)
        let byId = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { byId[$0] }
    }

    @discardableResult
    public func appendMessage(
        conversationId: String,
        id: String,
        role: AgentConversationRole,
        content: String,
        toolTraces: [AgentToolTrace] = [],
        resultItems: [AgentResultItem] = [],
        planId: String? = nil,
        status: AgentConversationMessageStatus = .completed
    ) async throws -> AgentConversationMessage {
        let message = AgentConversationMessage(
            id: id,
            conversationId: conversationId,
            role: role,
            content: content,
            status: status,
            runId: planId,
            items: resultItems,
            toolTraces: toolTraces
        )
        try await store.conversations.appendMessage(message)
        return message
    }

    public func rename(_ id: String, title: String) async throws {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        try await store.database.db.execute(
            "UPDATE agent_conversations SET title = ?, updated_at = ? WHERE id = ?;",
            arguments: [.text(value), .text(FilmlyDateCoding.string(from: Date())), .text(id)]
        )
    }

    /// 删除会话及其消息；不触碰审批计划、智能合集、字幕产物与核心媒体库数据。
    public func deleteById(_ id: String) async throws {
        try await store.database.db.inTransaction { tx in
            try tx.execute(
                "DELETE FROM agent_conversation_messages WHERE conversation_id = ?;",
                arguments: [.text(id)]
            )
            try tx.execute("DELETE FROM agent_conversations WHERE id = ?;", arguments: [.text(id)])
        }
    }

    /// 截断指定会话中从 `messageId`（含）起的所有后续消息，用于编辑重发与重新生成。
    public func truncateFrom(conversationId: String, messageId: String) async throws {
        let rows = try await store.database.db.query(
            """
            SELECT rowid, id FROM agent_conversation_messages
            WHERE conversation_id = ?
            ORDER BY created_at ASC, rowid ASC;
            """,
            arguments: [.text(conversationId)]
        )
        guard let targetIndex = rows.firstIndex(where: { $0.string("id") == messageId }) else { return }
        let idsToDelete = rows[targetIndex...].map { $0.string("id") }
        try await store.database.db.inTransaction { tx in
            for id in idsToDelete {
                try tx.execute(
                    "DELETE FROM agent_conversation_messages WHERE conversation_id = ? AND id = ?;",
                    arguments: [.text(conversationId), .text(id)]
                )
            }
        }
    }
}
