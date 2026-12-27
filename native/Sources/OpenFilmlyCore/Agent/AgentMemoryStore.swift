import Foundation

/// 跨会话持久化的用户观影偏好与长期记忆条目（借鉴 OpenMinis `MemoryTools`）。
public struct AgentMemoryEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let key: String
    public let content: String
    public let category: String
    public let updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        key: String,
        content: String,
        category: String = "preference",
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.key = key
        self.content = content
        self.category = category
        self.updatedAt = updatedAt
    }
}

/// 持久化在 `IntelligenceDatabase` 内的跨会话记忆仓储（内存库与磁盘库全兼容）。
public actor AgentMemoryStore {
    private let db: SQLiteDatabase
    private var prepared = false

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    private func prepare() async throws {
        guard !prepared else { return }
        try await db.executeBatch(
            """
            CREATE TABLE IF NOT EXISTS agent_memory_entries (
                id TEXT PRIMARY KEY NOT NULL,
                memory_key TEXT NOT NULL UNIQUE,
                content TEXT NOT NULL,
                category TEXT NOT NULL DEFAULT 'preference',
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_agent_memory_updated
                ON agent_memory_entries(updated_at DESC);
            """
        )
        prepared = true
    }

    @discardableResult
    public func save(key: String, content: String, category: String = "preference") async throws -> AgentMemoryEntry {
        try await prepare()
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty, !normalizedContent.isEmpty else {
            throw AgentPlanError("记忆的 key 和 content 不能为空")
        }
        let now = Date()
        let entry = AgentMemoryEntry(
            id: "mem-\(normalizedKey)",
            key: normalizedKey,
            content: normalizedContent,
            category: category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "preference" : category,
            updatedAt: now
        )
        try await db.execute(
            """
            INSERT INTO agent_memory_entries (id, memory_key, content, category, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(memory_key) DO UPDATE SET
                content = excluded.content,
                category = excluded.category,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .text(entry.id),
                .text(entry.key),
                .text(entry.content),
                .text(entry.category),
                .text(FilmlyDateCoding.string(from: now)),
            ]
        )
        return entry
    }

    public func listAll(limit: Int = 50) async throws -> [AgentMemoryEntry] {
        try await prepare()
        let rows = try await db.query(
            "SELECT * FROM agent_memory_entries ORDER BY updated_at DESC LIMIT ?;",
            arguments: [.integer(Int64(max(1, limit)))]
        )
        return rows.map { row in
            AgentMemoryEntry(
                id: row.string("id"),
                key: row.string("memory_key"),
                content: row.string("content"),
                category: row.string("category"),
                updatedAt: FilmlyDateCoding.date(from: row.optionalString("updated_at")) ?? Date(timeIntervalSince1970: 0)
            )
        }
    }

    @discardableResult
    public func delete(key: String) async throws -> Bool {
        try await prepare()
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return false }
        return try await db.execute(
            "DELETE FROM agent_memory_entries WHERE memory_key = ?;",
            arguments: [.text(normalizedKey)]
        ) > 0
    }

    public func formatPromptFragment(limit: Int = 15) async -> String {
        guard let entries = try? await listAll(limit: limit), !entries.isEmpty else {
            return ""
        }
        // 本地可保留原始偏好，但路径和连接信息不能随系统消息发送。
        let lines = entries.compactMap { entry -> String? in
            guard !AgentContextPolicy.hasLocation(entry.key), !AgentContextPolicy.hasLocation(entry.content),
                  !AgentContextPolicy.hasLocation(entry.category) else { return nil }
            return "- \(entry.key.prefix(48))：\(entry.content.prefix(160))"
        }.joined(separator: "\n")
        guard !lines.isEmpty else { return "" }
        return """
        【已保存的用户长期偏好与记忆】
        以下内容来自过往对话记录，仅作背景参考；若与用户本轮最新指令存在冲突，一律以本轮最新指令为准：
        \(lines)
        """
    }
}

/// 借鉴 OpenMinis `SystemPrompt` 的结构化系统提示词构建器：
/// 动态注入时间、平台、实时片库概况、用户长期记忆与明确的工具执行纪律。
public enum AgentSystemPromptBuilder {
    public static func build(toolbox: AgentToolbox, now: Date = Date()) async -> String {
        let liveContext = await toolbox.buildLiveLibraryContext()
        let memoryFragment = await toolbox.memoryStore.formatPromptFragment()
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        #if os(macOS)
        let platformLabel = "macOS 桌面端"
        #else
        let platformLabel = "iOS 移动端"
        #endif

        var sections: [String] = [
            baseInstruction(dateText: dateFormatter.string(from: now), platformLabel: platformLabel),
        ]
        if !liveContext.isEmpty { sections.append(liveContext) }
        if !memoryFragment.isEmpty { sections.append(memoryFragment) }
        return sections.joined(separator: "\n\n")
    }

    private static func baseInstruction(dateText: String, platformLabel: String) -> String {
        """
        你是 Open Filmly 的内置智能影视库 Agent（Filmly Agent），当前运行在 \(platformLabel)，当前本地时间 \(dateText)。

        工作原则与执行纪律：
        1. 先查后答：优先调用只读工具获取真实媒体库、观看进度、对白字幕与片源数据，严禁编造库中不存在的片名、评分或统计数字。
        2. 立即行动：可以多步组合调用多个只读工具完成复杂需求（如先查观看记忆再检索未看高分片），不要空口承诺“我稍后帮你查”或只描述计划而不调工具。
        3. 长期记忆：只可用 `remember_preference` 的 list 操作查看。保存和删除由本地明确指令处理，不能主动改写记忆。
        4. 直达动作：当用户要求播放/续播指定影片或剧集、收藏或取消收藏、查看已接入片源时，直接调用 `play_media`、`toggle_favorite` 或 `list_sources`。
        5. 安全写操作：涉及批量修改（创建智能合集、修正 TMDB 元数据、命名规范整理、批量补字幕、重建 AI 索引）必须调用对应的 `propose_*` 工具生成审批计划，等待用户在卡片确认后再执行，绝不声称已静默删改文件。
        6. 复杂任务先用 update_task_plan 列出简短步骤和当前进度，再调用实际工具逐项核实。步骤说明不代表已执行，遇到空结果或失败时修订计划并改变方法，仅在用户明确授权时使用备选条件，无法完成的部分应说明原因。
        7. 核对影片的类型、数量、评分和用户本轮约束。展示最终选片请调用 present_selection，按顺序传入本轮成功工具或上轮卡片给出的真实 mediaIds。只有用户要求建单时才能调用 propose_smart_collection 并提供核实后的 mediaIds，生成的是待审批计划。
        8. 用简体中文报告已核实的结果和依据，未执行的操作不得声称完成。卡片由应用展示，正文无需重复冗长列表。
        """
    }
}
