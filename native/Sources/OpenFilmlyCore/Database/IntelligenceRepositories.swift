import Foundation

// MARK: - 编解码辅助

private enum IntelligenceJsonCoding {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func encode<T: Encodable>(_ value: T, fallback: String = "[]") -> String {
        guard let data = try? makeEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else {
            return fallback
        }
        return text
    }

    static func decode<T: Decodable>(_ type: T.Type, from raw: String?) -> T? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else {
            return nil
        }
        return try? makeDecoder().decode(type, from: data)
    }

    static func date(from raw: String?) -> Date {
        FilmlyDateCoding.date(from: raw) ?? Date(timeIntervalSince1970: 0)
    }
}

// MARK: - 智能资产仓储

public final class IntelligenceAssetRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func upsert(_ asset: IntelligenceAsset) async throws {
        try await db.execute(
            """
            INSERT INTO intelligence_assets (
                id, media_id, episode_id, source_type, language,
                transcript_count, segment_count, embedding_count,
                status, checksum, indexed_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                media_id = excluded.media_id,
                episode_id = excluded.episode_id,
                source_type = excluded.source_type,
                language = excluded.language,
                transcript_count = excluded.transcript_count,
                segment_count = excluded.segment_count,
                embedding_count = excluded.embedding_count,
                status = excluded.status,
                checksum = excluded.checksum,
                indexed_at = excluded.indexed_at,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .text(asset.id),
                .text(asset.mediaId),
                asset.episodeId.map(SQLiteValue.text) ?? .null,
                .text(asset.sourceType),
                .text(asset.language),
                .integer(Int64(asset.transcriptCount)),
                .integer(Int64(asset.segmentCount)),
                .integer(Int64(asset.embeddingCount)),
                .text(asset.status),
                asset.checksum.map(SQLiteValue.text) ?? .null,
                .text(FilmlyDateCoding.string(from: asset.indexedAt)),
                .text(FilmlyDateCoding.string(from: asset.updatedAt)),
            ]
        )
    }

    public func fetchForMedia(_ mediaId: String) async throws -> [IntelligenceAsset] {
        let rows = try await db.query(
            "SELECT * FROM intelligence_assets WHERE media_id = ? ORDER BY updated_at DESC;",
            arguments: [.text(mediaId)]
        )
        return rows.map(Self.mapRow)
    }

    public func fetchAll() async throws -> [IntelligenceAsset] {
        let rows = try await db.query("SELECT * FROM intelligence_assets ORDER BY updated_at DESC;")
        return rows.map(Self.mapRow)
    }

    public func deleteForMedia(_ mediaId: String) async throws {
        try await db.execute("DELETE FROM intelligence_assets WHERE media_id = ?;", arguments: [.text(mediaId)])
    }

    private static func mapRow(_ row: SQLiteRow) -> IntelligenceAsset {
        IntelligenceAsset(
            id: row.string("id"),
            mediaId: row.string("media_id"),
            episodeId: row.optionalString("episode_id"),
            sourceType: row.string("source_type", default: "subtitle"),
            language: row.string("language", default: "zh-CN"),
            transcriptCount: row.int("transcript_count"),
            segmentCount: row.int("segment_count"),
            embeddingCount: row.int("embedding_count"),
            status: row.string("status", default: "ready"),
            checksum: row.optionalString("checksum"),
            indexedAt: IntelligenceJsonCoding.date(from: row.optionalString("indexed_at")),
            updatedAt: IntelligenceJsonCoding.date(from: row.optionalString("updated_at"))
        )
    }
}

// MARK: - 后台作业仓储

public final class AiJobRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func upsert(_ job: AiJob) async throws {
        try await db.execute(
            """
            INSERT INTO ai_jobs (
                id, task_type, media_id, target_id, status, progress,
                message, error_message, payload_json, result_json, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                progress = excluded.progress,
                message = excluded.message,
                error_message = excluded.error_message,
                result_json = excluded.result_json,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .text(job.id),
                .text(job.taskType.rawValue),
                job.mediaId.map(SQLiteValue.text) ?? .null,
                job.targetId.map(SQLiteValue.text) ?? .null,
                .text(job.status.rawValue),
                .real(job.progress),
                job.message.map(SQLiteValue.text) ?? .null,
                job.errorMessage.map(SQLiteValue.text) ?? .null,
                job.payloadJson.map(SQLiteValue.text) ?? .null,
                job.resultJson.map(SQLiteValue.text) ?? .null,
                .text(FilmlyDateCoding.string(from: job.createdAt)),
                .text(FilmlyDateCoding.string(from: job.updatedAt)),
            ]
        )
    }

    public func fetchRecent(limit: Int = 50) async throws -> [AiJob] {
        let rows = try await db.query(
            "SELECT * FROM ai_jobs ORDER BY updated_at DESC LIMIT ?;",
            arguments: [.integer(Int64(max(1, limit)))]
        )
        return rows.map(Self.mapRow)
    }

    public func findById(_ id: String) async throws -> AiJob? {
        let rows = try await db.query("SELECT * FROM ai_jobs WHERE id = ? LIMIT 1;", arguments: [.text(id)])
        return rows.first.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> AiJob {
        AiJob(
            id: row.string("id"),
            taskType: AiTaskType(rawValue: row.string("task_type")) ?? .indexLibrary,
            mediaId: row.optionalString("media_id"),
            targetId: row.optionalString("target_id"),
            status: AiJobStatus(rawValue: row.string("status")) ?? .pending,
            progress: row.double("progress"),
            message: row.optionalString("message"),
            errorMessage: row.optionalString("error_message"),
            payloadJson: row.optionalString("payload_json"),
            resultJson: row.optionalString("result_json"),
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at")),
            updatedAt: IntelligenceJsonCoding.date(from: row.optionalString("updated_at"))
        )
    }
}

// MARK: - 字幕片段仓储

public final class TranscriptRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    /// 替换某部作品的字幕片段列表，并同步刷新 `transcript_fts`。
    public func replaceSegments(mediaId: String, segments: [TranscriptSegment]) async throws {
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM transcript_fts WHERE media_id = ?;", arguments: [.text(mediaId)])
            try tx.execute("DELETE FROM transcript_segments WHERE media_id = ?;", arguments: [.text(mediaId)])
            for seg in segments {
                try tx.execute(
                    """
                    INSERT INTO transcript_segments (
                        id, media_id, episode_id, sequence, start_ms, end_ms, text, language, speaker
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .text(seg.id),
                        .text(seg.mediaId),
                        seg.episodeId.map(SQLiteValue.text) ?? .null,
                        .integer(Int64(seg.sequence)),
                        .integer(Int64(seg.startMs)),
                        .integer(Int64(seg.endMs)),
                        .text(seg.text),
                        .text(seg.language),
                        seg.speaker.map(SQLiteValue.text) ?? .null,
                    ]
                )
                try tx.execute(
                    "INSERT INTO transcript_fts (id, media_id, text) VALUES (?, ?, ?);",
                    arguments: [.text(seg.id), .text(seg.mediaId), .text(seg.text)]
                )
            }
        }
    }

    public func fetchSegments(mediaId: String, upToMs: Int? = nil) async throws -> [TranscriptSegment] {
        let rows: [SQLiteRow]
        if let upToMs {
            rows = try await db.query(
                """
                SELECT * FROM transcript_segments
                WHERE media_id = ? AND start_ms <= ?
                ORDER BY sequence ASC, start_ms ASC;
                """,
                arguments: [.text(mediaId), .integer(Int64(upToMs))]
            )
        } else {
            rows = try await db.query(
                """
                SELECT * FROM transcript_segments
                WHERE media_id = ?
                ORDER BY sequence ASC, start_ms ASC;
                """,
                arguments: [.text(mediaId)]
            )
        }
        return rows.map(Self.mapRow)
    }

    public func searchText(_ query: String, mediaId: String? = nil, limit: Int = 30) async throws -> [TranscriptSegment] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let pattern = "%\(trimmed)%"
        let rows: [SQLiteRow]
        if let mediaId {
            rows = try await db.query(
                """
                SELECT * FROM transcript_segments
                WHERE media_id = ? AND text LIKE ? COLLATE NOCASE
                ORDER BY start_ms ASC LIMIT ?;
                """,
                arguments: [.text(mediaId), .text(pattern), .integer(Int64(max(1, limit)))]
            )
        } else {
            rows = try await db.query(
                """
                SELECT * FROM transcript_segments
                WHERE text LIKE ? COLLATE NOCASE
                ORDER BY start_ms ASC LIMIT ?;
                """,
                arguments: [.text(pattern), .integer(Int64(max(1, limit)))]
            )
        }
        return rows.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> TranscriptSegment {
        TranscriptSegment(
            id: row.string("id"),
            mediaId: row.string("media_id"),
            episodeId: row.optionalString("episode_id"),
            sequence: row.int("sequence"),
            startMs: row.int("start_ms"),
            endMs: row.int("end_ms"),
            text: row.string("text"),
            language: row.string("language", default: "und"),
            speaker: row.optionalString("speaker")
        )
    }
}

// MARK: - 结构片段仓储

public final class ContentSegmentRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func replaceSegments(mediaId: String, segments: [ContentSegment]) async throws {
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM content_segments WHERE media_id = ?;", arguments: [.text(mediaId)])
            for seg in segments {
                try tx.execute(
                    """
                    INSERT INTO content_segments (
                        id, media_id, episode_id, kind, start_ms, end_ms,
                        confidence, title, summary, spoiler_level, source
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .text(seg.id),
                        .text(seg.mediaId),
                        seg.episodeId.map(SQLiteValue.text) ?? .null,
                        .text(seg.kind),
                        .integer(Int64(seg.startMs)),
                        .integer(Int64(seg.endMs)),
                        .real(seg.confidence),
                        .text(seg.title),
                        .text(seg.summary),
                        .integer(Int64(seg.spoilerLevel)),
                        .text(seg.source),
                    ]
                )
            }
        }
    }

    public func fetchSegments(mediaId: String) async throws -> [ContentSegment] {
        let rows = try await db.query(
            "SELECT * FROM content_segments WHERE media_id = ? ORDER BY start_ms ASC;",
            arguments: [.text(mediaId)]
        )
        return rows.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> ContentSegment {
        ContentSegment(
            id: row.string("id"),
            mediaId: row.string("media_id"),
            episodeId: row.optionalString("episode_id"),
            kind: row.string("kind"),
            startMs: row.int("start_ms"),
            endMs: row.int("end_ms"),
            confidence: row.double("confidence", default: 0.8),
            title: row.string("title"),
            summary: row.string("summary"),
            spoilerLevel: row.int("spoiler_level"),
            source: row.string("source", default: "heuristic")
        )
    }
}

// MARK: - 向量索引仓储

public final class EmbeddingRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func replaceEmbeddings(mediaId: String, items: [EmbeddingItem]) async throws {
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM embedding_items WHERE media_id = ?;", arguments: [.text(mediaId)])
            for item in items {
                try tx.execute(
                    """
                    INSERT INTO embedding_items (
                        id, media_id, segment_id, text, vector_json, model, created_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .text(item.id),
                        .text(item.mediaId),
                        item.segmentId.map(SQLiteValue.text) ?? .null,
                        .text(item.text),
                        .text(item.encodeVectorJson()),
                        .text(item.model),
                        .text(FilmlyDateCoding.string(from: item.createdAt)),
                    ]
                )
            }
        }
    }

    public func fetchAll() async throws -> [EmbeddingItem] {
        let rows = try await db.query("SELECT * FROM embedding_items;")
        return rows.map(Self.mapRow)
    }

    public func fetchForMedia(_ mediaId: String) async throws -> [EmbeddingItem] {
        let rows = try await db.query(
            "SELECT * FROM embedding_items WHERE media_id = ?;",
            arguments: [.text(mediaId)]
        )
        return rows.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> EmbeddingItem {
        EmbeddingItem(
            id: row.string("id"),
            mediaId: row.string("media_id"),
            segmentId: row.optionalString("segment_id"),
            text: row.string("text"),
            vector: EmbeddingItem.decodeVectorJson(row.string("vector_json")),
            model: row.string("model", default: "local-hashing-v1"),
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at"))
        )
    }
}

// MARK: - 技术画像仓储

public final class MediaTechnicalProfileRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func upsert(_ profile: MediaTechnicalProfile) async throws {
        try await db.execute(
            """
            INSERT INTO media_technical_profiles (
                media_id, container, video_codec, audio_codec, width, height,
                bit_depth, is_hdr, hdr_format, audio_channels, file_size_bytes,
                duration_ms, subtitle_streams_json, compatibility_level, notes, analyzed_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(media_id) DO UPDATE SET
                container = excluded.container,
                video_codec = excluded.video_codec,
                audio_codec = excluded.audio_codec,
                width = excluded.width,
                height = excluded.height,
                bit_depth = excluded.bit_depth,
                is_hdr = excluded.is_hdr,
                hdr_format = excluded.hdr_format,
                audio_channels = excluded.audio_channels,
                file_size_bytes = excluded.file_size_bytes,
                duration_ms = excluded.duration_ms,
                subtitle_streams_json = excluded.subtitle_streams_json,
                compatibility_level = excluded.compatibility_level,
                notes = excluded.notes,
                analyzed_at = excluded.analyzed_at;
            """,
            arguments: [
                .text(profile.mediaId),
                .text(profile.container),
                .text(profile.videoCodec),
                .text(profile.audioCodec),
                .integer(Int64(profile.width)),
                .integer(Int64(profile.height)),
                .integer(Int64(profile.bitDepth)),
                .integer(profile.isHdr ? 1 : 0),
                profile.hdrFormat.map(SQLiteValue.text) ?? .null,
                .integer(Int64(profile.audioChannels)),
                .integer(profile.fileSizeBytes),
                .integer(Int64(profile.durationMs)),
                .text(IntelligenceJsonCoding.encode(profile.subtitleStreams)),
                .text(profile.compatibilityLevel),
                profile.notes.map(SQLiteValue.text) ?? .null,
                .text(FilmlyDateCoding.string(from: profile.analyzedAt)),
            ]
        )
    }

    public func find(mediaId: String) async throws -> MediaTechnicalProfile? {
        let rows = try await db.query(
            "SELECT * FROM media_technical_profiles WHERE media_id = ? LIMIT 1;",
            arguments: [.text(mediaId)]
        )
        return rows.first.map(Self.mapRow)
    }

    public func fetchAll() async throws -> [MediaTechnicalProfile] {
        let rows = try await db.query("SELECT * FROM media_technical_profiles ORDER BY analyzed_at DESC;")
        return rows.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> MediaTechnicalProfile {
        MediaTechnicalProfile(
            mediaId: row.string("media_id"),
            container: row.string("container"),
            videoCodec: row.string("video_codec"),
            audioCodec: row.string("audio_codec"),
            width: row.int("width"),
            height: row.int("height"),
            bitDepth: row.int("bit_depth", default: 8),
            isHdr: row.bool("is_hdr"),
            hdrFormat: row.optionalString("hdr_format"),
            audioChannels: row.int("audio_channels", default: 2),
            fileSizeBytes: row.int64("file_size_bytes"),
            durationMs: row.int("duration_ms"),
            subtitleStreams: IntelligenceJsonCoding.decode([String].self, from: row.optionalString("subtitle_streams_json")) ?? [],
            compatibilityLevel: row.string("compatibility_level", default: "direct_play"),
            notes: row.optionalString("notes"),
            analyzedAt: IntelligenceJsonCoding.date(from: row.optionalString("analyzed_at"))
        )
    }
}

// MARK: - 观影事件与记忆仓储

public final class WatchEventRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func record(_ event: WatchEvent) async throws {
        try await db.execute(
            """
            INSERT INTO watch_events (
                id, media_id, episode_id, kind, position_ms, duration_ms, metadata_json, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            arguments: [
                .text(event.id),
                .text(event.mediaId),
                event.episodeId.map(SQLiteValue.text) ?? .null,
                .text(event.kind.rawValue),
                .integer(Int64(event.positionMs)),
                .integer(Int64(event.durationMs)),
                event.metadataJson.map(SQLiteValue.text) ?? .null,
                .text(FilmlyDateCoding.string(from: event.createdAt)),
            ]
        )
    }

    public func fetchRecent(limit: Int = 100) async throws -> [WatchEvent] {
        let rows = try await db.query(
            "SELECT * FROM watch_events ORDER BY created_at DESC LIMIT ?;",
            arguments: [.integer(Int64(max(1, limit)))]
        )
        return rows.map(Self.mapRow)
    }

    public func fetchForMedia(_ mediaId: String, limit: Int = 50) async throws -> [WatchEvent] {
        let rows = try await db.query(
            "SELECT * FROM watch_events WHERE media_id = ? ORDER BY created_at DESC LIMIT ?;",
            arguments: [.text(mediaId), .integer(Int64(max(1, limit)))]
        )
        return rows.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> WatchEvent {
        WatchEvent(
            id: row.string("id"),
            mediaId: row.string("media_id"),
            episodeId: row.optionalString("episode_id"),
            kind: WatchEventKind(rawValue: row.string("kind")) ?? .started,
            positionMs: row.int("position_ms"),
            durationMs: row.int("duration_ms"),
            metadataJson: row.optionalString("metadata_json"),
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at"))
        )
    }
}

public final class PersonalMemoryRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func upsertNote(key: String, summary: String, updatedAt: Date = Date()) async throws {
        try await db.execute(
            """
            INSERT INTO personal_memory_notes (key, summary, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET summary = excluded.summary, updated_at = excluded.updated_at;
            """,
            arguments: [.text(key), .text(summary), .text(FilmlyDateCoding.string(from: updatedAt))]
        )
    }

    public func fetchNotes() async throws -> [(key: String, summary: String, updatedAt: Date)] {
        let rows = try await db.query("SELECT * FROM personal_memory_notes ORDER BY updated_at DESC;")
        return rows.map {
            (
                key: $0.string("key"),
                summary: $0.string("summary"),
                updatedAt: IntelligenceJsonCoding.date(from: $0.optionalString("updated_at"))
            )
        }
    }

    public func clearNotes() async throws {
        try await db.execute("DELETE FROM personal_memory_notes;")
    }
}

// MARK: - Agent 运行记录与回滚仓储

public final class AgentRunRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func upsert(_ run: MediaAgentRun) async throws {
        let planJson = run.plan.map { IntelligenceJsonCoding.encode($0, fallback: "{}") }
        try await db.execute(
            """
            INSERT INTO media_agent_runs (
                id, conversation_id, operation, status, prompt, plan_json,
                backup_path, applied_count, error_message, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                plan_json = excluded.plan_json,
                backup_path = excluded.backup_path,
                applied_count = excluded.applied_count,
                error_message = excluded.error_message,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .text(run.id),
                run.conversationId.map(SQLiteValue.text) ?? .null,
                .text(run.operation.rawValue),
                .text(run.status.rawValue),
                .text(run.prompt),
                planJson.map(SQLiteValue.text) ?? .null,
                run.backupPath.map(SQLiteValue.text) ?? .null,
                .integer(Int64(run.appliedCount)),
                run.errorMessage.map(SQLiteValue.text) ?? .null,
                .text(FilmlyDateCoding.string(from: run.createdAt)),
                .text(FilmlyDateCoding.string(from: run.updatedAt)),
            ]
        )
    }

    public func findById(_ id: String) async throws -> MediaAgentRun? {
        let rows = try await db.query("SELECT * FROM media_agent_runs WHERE id = ? LIMIT 1;", arguments: [.text(id)])
        return rows.first.map(Self.mapRow)
    }

    public func fetchRecent(limit: Int = 30) async throws -> [MediaAgentRun] {
        let rows = try await db.query(
            "SELECT * FROM media_agent_runs ORDER BY updated_at DESC LIMIT ?;",
            arguments: [.integer(Int64(max(1, limit)))]
        )
        return rows.map(Self.mapRow)
    }

    private static func mapRow(_ row: SQLiteRow) -> MediaAgentRun {
        MediaAgentRun(
            id: row.string("id"),
            conversationId: row.optionalString("conversation_id"),
            operation: MediaAgentOperation(rawValue: row.string("operation")) ?? .custom,
            status: MediaAgentRunStatus(rawValue: row.string("status")) ?? .planned,
            prompt: row.string("prompt"),
            plan: IntelligenceJsonCoding.decode(MediaAgentPlan.self, from: row.optionalString("plan_json")),
            backupPath: row.optionalString("backup_path"),
            appliedCount: row.int("applied_count"),
            errorMessage: row.optionalString("error_message"),
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at")),
            updatedAt: IntelligenceJsonCoding.date(from: row.optionalString("updated_at"))
        )
    }
}

// MARK: - 多轮对话仓储

public final class AgentConversationRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func createConversation(
        id: String = UUID().uuidString,
        title: String = "新对话",
        pinnedMediaId: String? = nil
    ) async throws -> AgentConversation {
        let now = Date()
        let conversation = AgentConversation(
            id: id,
            title: title,
            pinnedMediaId: pinnedMediaId,
            lastMessagePreview: "",
            messageCount: 0,
            createdAt: now,
            updatedAt: now
        )
        try await upsertConversation(conversation)
        return conversation
    }

    public func upsertConversation(_ conversation: AgentConversation) async throws {
        try await db.execute(
            """
            INSERT INTO agent_conversations (
                id, title, pinned_media_id, last_message_preview, message_count, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                pinned_media_id = excluded.pinned_media_id,
                last_message_preview = excluded.last_message_preview,
                message_count = excluded.message_count,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .text(conversation.id),
                .text(conversation.title),
                conversation.pinnedMediaId.map(SQLiteValue.text) ?? .null,
                .text(conversation.lastMessagePreview),
                .integer(Int64(conversation.messageCount)),
                .text(FilmlyDateCoding.string(from: conversation.createdAt)),
                .text(FilmlyDateCoding.string(from: conversation.updatedAt)),
            ]
        )
    }

    public func fetchConversations(limit: Int = 50) async throws -> [AgentConversation] {
        let rows = try await db.query(
            "SELECT * FROM agent_conversations ORDER BY updated_at DESC LIMIT ?;",
            arguments: [.integer(Int64(max(1, limit)))]
        )
        return rows.map(Self.mapConversation)
    }

    public func deleteConversation(id: String) async throws {
        try await db.execute("DELETE FROM agent_conversations WHERE id = ?;", arguments: [.text(id)])
    }

    public func appendMessage(_ message: AgentConversationMessage) async throws {
        let itemsJson = IntelligenceJsonCoding.encode(message.items)
        let evidencesJson = IntelligenceJsonCoding.encode(message.evidences)
        let actionsJson = IntelligenceJsonCoding.encode(message.actions)
        let tracesJson = IntelligenceJsonCoding.encode(message.toolTraces)
        let createdAt = FilmlyDateCoding.string(from: message.createdAt)
        let preview = String(message.content.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))

        try await db.inTransaction { tx in
            try tx.execute(
                """
                INSERT INTO agent_conversation_messages (
                    id, conversation_id, role, content, status, run_id,
                    items_json, evidences_json, actions_json, tool_traces_json, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    content = excluded.content,
                    status = excluded.status,
                    run_id = excluded.run_id,
                    items_json = excluded.items_json,
                    evidences_json = excluded.evidences_json,
                    actions_json = excluded.actions_json,
                    tool_traces_json = excluded.tool_traces_json;
                """,
                arguments: [
                    .text(message.id),
                    .text(message.conversationId),
                    .text(message.role.rawValue),
                    .text(message.content),
                    .text(message.status.rawValue),
                    message.runId.map(SQLiteValue.text) ?? .null,
                    .text(itemsJson),
                    .text(evidencesJson),
                    .text(actionsJson),
                    .text(tracesJson),
                    .text(createdAt),
                ]
            )

            try tx.execute(
                """
                UPDATE agent_conversations
                SET last_message_preview = ?,
                    message_count = (
                        SELECT COUNT(*) FROM agent_conversation_messages WHERE conversation_id = ?
                    ),
                    updated_at = ?
                WHERE id = ?;
                """,
                arguments: [
                    .text(preview),
                    .text(message.conversationId),
                    .text(createdAt),
                    .text(message.conversationId),
                ]
            )
        }
    }

    private struct RecalledCard: Decodable {
        let mediaId: String?
    }

    private struct RecalledTool: Decodable {
        let toolName: String
    }

    func recalledMediaIDs() async throws -> [String] {
        let rows = try await db.query("""
            SELECT m.items_json, m.tool_traces_json
            FROM agent_conversation_messages m
            JOIN agent_conversations c ON c.id = m.conversation_id
            WHERE m.role = 'assistant' AND m.status = 'completed'
                AND m.items_json IS NOT NULL AND m.items_json != '[]'
                AND LENGTH(CAST(m.items_json AS BLOB)) + COALESCE(LENGTH(CAST(m.tool_traces_json AS BLOB)), 0) <= 32768
            ORDER BY m.created_at DESC, m.rowid DESC LIMIT 128;
            """)
        var seen = Set<String>()
        let ids = rows.flatMap { row -> [String] in
            let rawTraces = row.optionalString("tool_traces_json")
            guard let traces = IntelligenceJsonCoding.decode([RecalledTool].self, from: rawTraces ?? "[]") else { return [] }
            guard !traces.contains(where: { ["remember_preference", "recall_conversations"].contains($0.toolName) }) else { return [] }
            let items = IntelligenceJsonCoding.decode([RecalledCard].self, from: row.optionalString("items_json")) ?? []
            return items.compactMap(\.mediaId).filter {
                $0.range(of: #"^[a-zA-Z0-9_-]{1,96}$"#, options: .regularExpression) != nil && seen.insert($0).inserted
            }
        }
        return Array(ids.prefix(500))
    }

    public func fetchMessages(conversationId: String) async throws -> [AgentConversationMessage] {
        let rows = try await db.query(
            """
            SELECT * FROM agent_conversation_messages
            WHERE conversation_id = ?
            ORDER BY created_at ASC;
            """,
            arguments: [.text(conversationId)]
        )
        return rows.map(Self.mapMessage)
    }

    private static func mapConversation(_ row: SQLiteRow) -> AgentConversation {
        AgentConversation(
            id: row.string("id"),
            title: row.string("title", default: "新对话"),
            pinnedMediaId: row.optionalString("pinned_media_id"),
            lastMessagePreview: row.string("last_message_preview"),
            messageCount: row.int("message_count"),
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at")),
            updatedAt: IntelligenceJsonCoding.date(from: row.optionalString("updated_at"))
        )
    }

    private static func mapMessage(_ row: SQLiteRow) -> AgentConversationMessage {
        AgentConversationMessage(
            id: row.string("id"),
            conversationId: row.string("conversation_id"),
            role: AgentConversationRole(rawValue: row.string("role")) ?? .assistant,
            content: row.string("content"),
            status: AgentConversationMessageStatus(rawValue: row.string("status")) ?? .completed,
            runId: row.optionalString("run_id"),
            items: IntelligenceJsonCoding.decode([AgentResultItem].self, from: row.optionalString("items_json")) ?? [],
            evidences: IntelligenceJsonCoding.decode([AgentResultEvidence].self, from: row.optionalString("evidences_json")) ?? [],
            actions: IntelligenceJsonCoding.decode([AgentResultAction].self, from: row.optionalString("actions_json")) ?? [],
            toolTraces: IntelligenceJsonCoding.decode([AgentToolTrace].self, from: row.optionalString("tool_traces_json")) ?? [],
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at"))
        )
    }
}

// MARK: - 智能合集仓储

public final class SmartCollectionRepository: Sendable {
    private let db: SQLiteDatabase

    public init(database: IntelligenceDatabase) {
        self.db = database.db
    }

    public func upsert(_ collection: SmartCollection) async throws {
        try await db.execute(
            """
            INSERT INTO smart_collections (
                id, name, description, query, rule_json, media_ids_json, is_pinned, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name = excluded.name,
                description = excluded.description,
                query = excluded.query,
                rule_json = excluded.rule_json,
                media_ids_json = excluded.media_ids_json,
                is_pinned = excluded.is_pinned,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .text(collection.id),
                .text(collection.name),
                .text(collection.description),
                .text(collection.query),
                collection.ruleJson.map(SQLiteValue.text) ?? .null,
                .text(IntelligenceJsonCoding.encode(collection.mediaIds)),
                .integer(collection.isPinned ? 1 : 0),
                .text(FilmlyDateCoding.string(from: collection.createdAt)),
                .text(FilmlyDateCoding.string(from: collection.updatedAt)),
            ]
        )
    }

    public func fetchAll() async throws -> [SmartCollection] {
        let rows = try await db.query(
            "SELECT * FROM smart_collections ORDER BY is_pinned DESC, updated_at DESC;"
        )
        return rows.map(Self.mapRow)
    }

    public func delete(id: String) async throws {
        try await db.execute("DELETE FROM smart_collections WHERE id = ?;", arguments: [.text(id)])
    }

    private static func mapRow(_ row: SQLiteRow) -> SmartCollection {
        SmartCollection(
            id: row.string("id"),
            name: row.string("name"),
            description: row.string("description"),
            query: row.string("query"),
            ruleJson: row.optionalString("rule_json"),
            mediaIds: IntelligenceJsonCoding.decode([String].self, from: row.optionalString("media_ids_json")) ?? [],
            isPinned: row.bool("is_pinned"),
            createdAt: IntelligenceJsonCoding.date(from: row.optionalString("created_at")),
            updatedAt: IntelligenceJsonCoding.date(from: row.optionalString("updated_at"))
        )
    }
}

// MARK: - 统一智能存储聚合入口

/// 聚合所有智能子仓储的便捷门面对象。
public final class IntelligenceStore: Sendable {
    public let database: IntelligenceDatabase
    public let assets: IntelligenceAssetRepository
    public let jobs: AiJobRepository
    public let transcripts: TranscriptRepository
    public let contentSegments: ContentSegmentRepository
    public let embeddings: EmbeddingRepository
    public let technicalProfiles: MediaTechnicalProfileRepository
    public let watchEvents: WatchEventRepository
    public let memoryNotes: PersonalMemoryRepository
    public let agentRuns: AgentRunRepository
    public let conversations: AgentConversationRepository
    public let smartCollections: SmartCollectionRepository

    public init(database: IntelligenceDatabase) {
        self.database = database
        self.assets = IntelligenceAssetRepository(database: database)
        self.jobs = AiJobRepository(database: database)
        self.transcripts = TranscriptRepository(database: database)
        self.contentSegments = ContentSegmentRepository(database: database)
        self.embeddings = EmbeddingRepository(database: database)
        self.technicalProfiles = MediaTechnicalProfileRepository(database: database)
        self.watchEvents = WatchEventRepository(database: database)
        self.memoryNotes = PersonalMemoryRepository(database: database)
        self.agentRuns = AgentRunRepository(database: database)
        self.conversations = AgentConversationRepository(database: database)
        self.smartCollections = SmartCollectionRepository(database: database)
    }

    public static func open(path: String = ":memory:") async throws -> IntelligenceStore {
        let db = try await IntelligenceDatabase.open(path: path)
        return IntelligenceStore(database: db)
    }
}
