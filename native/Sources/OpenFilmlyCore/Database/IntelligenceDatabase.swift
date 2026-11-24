import Foundation

/// AI 智能功能与 Agent 专属数据库（独立维护 11+ 张分析、索引、向量与多轮对话表）。
public final class IntelligenceDatabase: Sendable {
    public static let currentSchemaVersion = 1
    public let db: SQLiteDatabase

    public init(db: SQLiteDatabase) {
        self.db = db
    }

    public static func open(path: String = ":memory:") async throws -> IntelligenceDatabase {
        let sqlite = try SQLiteDatabase(path: path)
        let instance = IntelligenceDatabase(db: sqlite)
        try await instance.migrate()
        return instance
    }

    public func close() async {
        await db.close()
    }

    /// 幂等建表与索引初始化。
    public func migrate() async throws {
        let version = try await db.scalarInt("PRAGMA user_version;")
        if version >= Self.currentSchemaVersion {
            return
        }

        try await db.inTransaction { tx in
            try tx.executeBatch("""
            CREATE TABLE IF NOT EXISTS intelligence_assets (
                id TEXT PRIMARY KEY NOT NULL,
                media_id TEXT NOT NULL,
                episode_id TEXT,
                source_type TEXT NOT NULL DEFAULT 'subtitle',
                language TEXT NOT NULL DEFAULT 'zh-CN',
                transcript_count INTEGER NOT NULL DEFAULT 0,
                segment_count INTEGER NOT NULL DEFAULT 0,
                embedding_count INTEGER NOT NULL DEFAULT 0,
                status TEXT NOT NULL DEFAULT 'ready',
                checksum TEXT,
                indexed_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_intelligence_assets_media ON intelligence_assets(media_id);

            CREATE TABLE IF NOT EXISTS ai_jobs (
                id TEXT PRIMARY KEY NOT NULL,
                task_type TEXT NOT NULL,
                media_id TEXT,
                target_id TEXT,
                status TEXT NOT NULL,
                progress REAL NOT NULL DEFAULT 0,
                message TEXT,
                error_message TEXT,
                payload_json TEXT,
                result_json TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_ai_jobs_status ON ai_jobs(status, created_at);

            CREATE TABLE IF NOT EXISTS transcript_segments (
                id TEXT PRIMARY KEY NOT NULL,
                media_id TEXT NOT NULL,
                episode_id TEXT,
                sequence INTEGER NOT NULL,
                start_ms INTEGER NOT NULL,
                end_ms INTEGER NOT NULL,
                text TEXT NOT NULL,
                language TEXT NOT NULL DEFAULT 'und',
                speaker TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_transcripts_media ON transcript_segments(media_id, start_ms);

            CREATE VIRTUAL TABLE IF NOT EXISTS transcript_fts USING fts5(
                id UNINDEXED,
                media_id UNINDEXED,
                text,
                tokenize = 'unicode61'
            );

            CREATE TABLE IF NOT EXISTS content_segments (
                id TEXT PRIMARY KEY NOT NULL,
                media_id TEXT NOT NULL,
                episode_id TEXT,
                kind TEXT NOT NULL,
                start_ms INTEGER NOT NULL,
                end_ms INTEGER NOT NULL,
                confidence REAL NOT NULL DEFAULT 0.8,
                title TEXT NOT NULL,
                summary TEXT NOT NULL DEFAULT '',
                spoiler_level INTEGER NOT NULL DEFAULT 0,
                source TEXT NOT NULL DEFAULT 'heuristic'
            );
            CREATE INDEX IF NOT EXISTS idx_content_segments_media ON content_segments(media_id, start_ms);

            CREATE TABLE IF NOT EXISTS embedding_items (
                id TEXT PRIMARY KEY NOT NULL,
                media_id TEXT NOT NULL,
                segment_id TEXT,
                text TEXT NOT NULL,
                vector_json TEXT NOT NULL,
                model TEXT NOT NULL,
                created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_embeddings_media ON embedding_items(media_id);

            CREATE TABLE IF NOT EXISTS media_technical_profiles (
                media_id TEXT PRIMARY KEY NOT NULL,
                container TEXT NOT NULL,
                video_codec TEXT NOT NULL,
                audio_codec TEXT NOT NULL,
                width INTEGER NOT NULL DEFAULT 0,
                height INTEGER NOT NULL DEFAULT 0,
                bit_depth INTEGER NOT NULL DEFAULT 8,
                is_hdr INTEGER NOT NULL DEFAULT 0,
                hdr_format TEXT,
                audio_channels INTEGER NOT NULL DEFAULT 2,
                file_size_bytes INTEGER NOT NULL DEFAULT 0,
                duration_ms INTEGER NOT NULL DEFAULT 0,
                subtitle_streams_json TEXT NOT NULL DEFAULT '[]',
                compatibility_level TEXT NOT NULL DEFAULT 'direct_play',
                notes TEXT,
                analyzed_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS watch_events (
                id TEXT PRIMARY KEY NOT NULL,
                media_id TEXT NOT NULL,
                episode_id TEXT,
                kind TEXT NOT NULL,
                position_ms INTEGER NOT NULL DEFAULT 0,
                duration_ms INTEGER NOT NULL DEFAULT 0,
                metadata_json TEXT,
                created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_watch_events_media ON watch_events(media_id, created_at);

            CREATE TABLE IF NOT EXISTS media_agent_runs (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT,
                operation TEXT NOT NULL,
                status TEXT NOT NULL,
                prompt TEXT NOT NULL,
                plan_json TEXT,
                backup_path TEXT,
                applied_count INTEGER NOT NULL DEFAULT 0,
                error_message TEXT,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_agent_runs_conversation ON media_agent_runs(conversation_id, updated_at);

            CREATE TABLE IF NOT EXISTS agent_conversations (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                pinned_media_id TEXT,
                last_message_preview TEXT NOT NULL DEFAULT '',
                message_count INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS agent_conversation_messages (
                id TEXT PRIMARY KEY NOT NULL,
                conversation_id TEXT NOT NULL REFERENCES agent_conversations(id) ON DELETE CASCADE,
                role TEXT NOT NULL,
                content TEXT NOT NULL,
                status TEXT NOT NULL,
                run_id TEXT,
                items_json TEXT NOT NULL DEFAULT '[]',
                evidences_json TEXT NOT NULL DEFAULT '[]',
                actions_json TEXT NOT NULL DEFAULT '[]',
                tool_traces_json TEXT NOT NULL DEFAULT '[]',
                created_at TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_agent_messages_conv ON agent_conversation_messages(conversation_id, created_at);

            CREATE TABLE IF NOT EXISTS smart_collections (
                id TEXT PRIMARY KEY NOT NULL,
                name TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                query TEXT NOT NULL,
                rule_json TEXT,
                media_ids_json TEXT NOT NULL DEFAULT '[]',
                is_pinned INTEGER NOT NULL DEFAULT 0,
                created_at TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            CREATE TABLE IF NOT EXISTS personal_memory_notes (
                key TEXT PRIMARY KEY NOT NULL,
                summary TEXT NOT NULL,
                updated_at TEXT NOT NULL
            );

            PRAGMA user_version = \(Self.currentSchemaVersion);
            """)
        }
    }
}
