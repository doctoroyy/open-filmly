package com.openfilmly.core.database

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * AI 智能中枢独立数据库，承载 12 张核心分析与记忆表（字段与核心模型严格一致）。
 */
class IntelligenceDatabase(val driver: SqlDriver) {
    private val initMutex = Mutex()
    private var initialized = false

    suspend fun ensureInitialized() {
        if (initialized) return
        initMutex.withLock {
            if (initialized) return
            driver.open()
            migrate()
            initialized = true
        }
    }

    private suspend fun migrate() {
        driver.withTransaction { tx ->
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS ai_jobs (
                    id TEXT PRIMARY KEY,
                    task_type TEXT NOT NULL,
                    media_id TEXT,
                    target_id TEXT,
                    status TEXT NOT NULL,
                    progress REAL NOT NULL DEFAULT 0.0,
                    message TEXT,
                    error_message TEXT,
                    payload_json TEXT,
                    result_json TEXT,
                    created_at_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS intelligence_assets (
                    id TEXT PRIMARY KEY,
                    media_id TEXT NOT NULL,
                    episode_id TEXT,
                    source_type TEXT NOT NULL DEFAULT 'subtitle',
                    language TEXT NOT NULL DEFAULT 'zh-CN',
                    transcript_count INTEGER NOT NULL DEFAULT 0,
                    segment_count INTEGER NOT NULL DEFAULT 0,
                    embedding_count INTEGER NOT NULL DEFAULT 0,
                    status TEXT NOT NULL DEFAULT 'ready',
                    checksum TEXT,
                    indexed_at_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS transcript_segments (
                    id TEXT PRIMARY KEY,
                    media_id TEXT NOT NULL,
                    episode_id TEXT,
                    sequence INTEGER NOT NULL DEFAULT 0,
                    start_ms INTEGER NOT NULL,
                    end_ms INTEGER NOT NULL,
                    text TEXT NOT NULL,
                    language TEXT NOT NULL DEFAULT 'und',
                    speaker TEXT
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS content_segments (
                    id TEXT PRIMARY KEY,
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
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS embeddings (
                    id TEXT PRIMARY KEY,
                    media_id TEXT NOT NULL,
                    segment_id TEXT,
                    text TEXT NOT NULL,
                    vector_json TEXT NOT NULL,
                    model TEXT NOT NULL,
                    created_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS media_technical_profiles (
                    media_id TEXT PRIMARY KEY,
                    container TEXT NOT NULL DEFAULT 'mp4',
                    video_codec TEXT NOT NULL DEFAULT 'h264',
                    audio_codec TEXT NOT NULL DEFAULT 'aac',
                    width INTEGER NOT NULL DEFAULT 1920,
                    height INTEGER NOT NULL DEFAULT 1080,
                    bit_depth INTEGER NOT NULL DEFAULT 8,
                    is_hdr INTEGER NOT NULL DEFAULT 0,
                    hdr_format TEXT,
                    audio_channels INTEGER NOT NULL DEFAULT 2,
                    file_size_bytes INTEGER NOT NULL DEFAULT 0,
                    duration_ms INTEGER NOT NULL DEFAULT 0,
                    subtitle_streams_json TEXT NOT NULL DEFAULT '[]',
                    compatibility_level TEXT NOT NULL DEFAULT 'direct_play',
                    notes TEXT,
                    analyzed_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS watch_events (
                    id TEXT PRIMARY KEY,
                    media_id TEXT NOT NULL,
                    episode_id TEXT,
                    kind TEXT NOT NULL,
                    position_ms INTEGER NOT NULL DEFAULT 0,
                    duration_ms INTEGER NOT NULL DEFAULT 0,
                    metadata_json TEXT,
                    created_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS media_agent_runs (
                    id TEXT PRIMARY KEY,
                    conversation_id TEXT,
                    operation TEXT NOT NULL,
                    status TEXT NOT NULL,
                    prompt TEXT NOT NULL,
                    plan_json TEXT,
                    backup_path TEXT,
                    applied_count INTEGER NOT NULL DEFAULT 0,
                    error_message TEXT,
                    created_at_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS media_agent_snapshots (
                    run_id TEXT PRIMARY KEY,
                    before_json TEXT NOT NULL,
                    after_json TEXT,
                    created_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS smart_collections (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    description TEXT NOT NULL DEFAULT '',
                    query TEXT NOT NULL DEFAULT '',
                    rule_json TEXT,
                    media_ids_json TEXT NOT NULL DEFAULT '[]',
                    is_pinned INTEGER NOT NULL DEFAULT 0,
                    created_at_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS agent_conversations (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    pinned_media_id TEXT,
                    last_message_preview TEXT NOT NULL DEFAULT '',
                    message_count INTEGER NOT NULL DEFAULT 0,
                    created_at_ms INTEGER NOT NULL,
                    updated_at_ms INTEGER NOT NULL
                );
                """.trimIndent()
            )
            tx.execute(
                """
                CREATE TABLE IF NOT EXISTS agent_conversation_messages (
                    id TEXT PRIMARY KEY,
                    conversation_id TEXT NOT NULL,
                    role TEXT NOT NULL,
                    content TEXT NOT NULL,
                    status TEXT NOT NULL DEFAULT 'completed',
                    run_id TEXT,
                    items_json TEXT NOT NULL DEFAULT '[]',
                    evidences_json TEXT NOT NULL DEFAULT '[]',
                    actions_json TEXT NOT NULL DEFAULT '[]',
                    tool_traces_json TEXT NOT NULL DEFAULT '[]',
                    created_at_ms INTEGER NOT NULL,
                    FOREIGN KEY(conversation_id) REFERENCES agent_conversations(id) ON DELETE CASCADE
                );
                """.trimIndent()
            )

            tx.execute("CREATE INDEX IF NOT EXISTS idx_tr_media ON transcript_segments(media_id, start_ms);")
            tx.execute("CREATE INDEX IF NOT EXISTS idx_seg_media ON content_segments(media_id, start_ms);")
            tx.execute("CREATE INDEX IF NOT EXISTS idx_emb_media ON embeddings(media_id);")
            tx.execute("CREATE INDEX IF NOT EXISTS idx_evt_created ON watch_events(created_at_ms DESC);")
            tx.execute("CREATE INDEX IF NOT EXISTS idx_conv_msg ON agent_conversation_messages(conversation_id, created_at_ms ASC);")
        }
    }
}
