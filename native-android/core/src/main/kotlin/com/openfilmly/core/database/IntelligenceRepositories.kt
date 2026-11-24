package com.openfilmly.core.database

import com.openfilmly.core.models.AgentConversation
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AgentConversationMessageStatus
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.AgentResultAction
import com.openfilmly.core.models.AgentResultEvidence
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.AgentToolTrace
import com.openfilmly.core.models.AiJob
import com.openfilmly.core.models.AiJobStatus
import com.openfilmly.core.models.AiTaskType
import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.EmbeddingItem
import com.openfilmly.core.models.IntelligenceAsset
import com.openfilmly.core.models.MediaAgentOperation
import com.openfilmly.core.models.MediaAgentPlan
import com.openfilmly.core.models.MediaAgentRun
import com.openfilmly.core.models.MediaAgentRunStatus
import com.openfilmly.core.models.MediaTechnicalProfile
import com.openfilmly.core.models.SmartCollection
import com.openfilmly.core.models.TranscriptSegment
import com.openfilmly.core.models.WatchEvent
import com.openfilmly.core.models.WatchEventKind
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private val intelJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
}

data class IntelligenceSummaryCounts(
    val jobCount: Int,
    val assetCount: Int,
    val transcriptCount: Int,
    val segmentCount: Int,
    val embeddingCount: Int,
    val profileCount: Int,
    val watchEventCount: Int,
    val smartCollectionCount: Int,
    val agentRunCount: Int
)

/**
 * AI 智能中枢数据仓库，封装 12 张表的统一增删改查接口。
 */
class IntelligenceStore(private val database: IntelligenceDatabase) {

    // 1. ai_jobs
    suspend fun upsertJob(job: AiJob) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO ai_jobs (
                id, task_type, media_id, target_id, status, progress,
                message, error_message, payload_json, result_json, created_at_ms, updated_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                progress = excluded.progress,
                message = excluded.message,
                error_message = excluded.error_message,
                result_json = excluded.result_json,
                updated_at_ms = excluded.updated_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(job.id),
                SqlValue.of(job.taskType.rawValue),
                SqlValue.of(job.mediaId),
                SqlValue.of(job.targetId),
                SqlValue.of(job.status.rawValue),
                SqlValue.of(job.progress),
                SqlValue.of(job.message),
                SqlValue.of(job.errorMessage),
                SqlValue.of(job.payloadJson),
                SqlValue.of(job.resultJson),
                SqlValue.of(job.createdAtEpochMs),
                SqlValue.of(job.updatedAtEpochMs)
            )
        )
    }

    suspend fun listJobs(limit: Int = 100): List<AiJob> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM ai_jobs ORDER BY updated_at_ms DESC LIMIT ?",
            listOf(SqlValue.of(limit))
        ).map { row ->
            AiJob(
                id = row.requiredString("id"),
                taskType = AiTaskType.fromRaw(row.string("task_type")),
                mediaId = row.string("media_id"),
                targetId = row.string("target_id"),
                status = AiJobStatus.fromRaw(row.string("status")),
                progress = row.requiredDouble("progress"),
                message = row.string("message"),
                errorMessage = row.string("error_message"),
                payloadJson = row.string("payload_json"),
                resultJson = row.string("result_json"),
                createdAtEpochMs = row.requiredLong("created_at_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms")
            )
        }
    }

    // 2. intelligence_assets
    suspend fun upsertAsset(asset: IntelligenceAsset) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO intelligence_assets (
                id, media_id, episode_id, source_type, language,
                transcript_count, segment_count, embedding_count, status,
                checksum, indexed_at_ms, updated_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                transcript_count = excluded.transcript_count,
                segment_count = excluded.segment_count,
                embedding_count = excluded.embedding_count,
                status = excluded.status,
                checksum = excluded.checksum,
                updated_at_ms = excluded.updated_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(asset.id),
                SqlValue.of(asset.mediaId),
                SqlValue.of(asset.episodeId),
                SqlValue.of(asset.sourceType),
                SqlValue.of(asset.language),
                SqlValue.of(asset.transcriptCount),
                SqlValue.of(asset.segmentCount),
                SqlValue.of(asset.embeddingCount),
                SqlValue.of(asset.status),
                SqlValue.of(asset.checksum),
                SqlValue.of(asset.indexedAtEpochMs),
                SqlValue.of(asset.updatedAtEpochMs)
            )
        )
    }

    suspend fun listAssets(mediaId: String? = null): List<IntelligenceAsset> {
        database.ensureInitialized()
        val rows = if (mediaId != null) {
            database.driver.query(
                "SELECT * FROM intelligence_assets WHERE media_id = ? ORDER BY updated_at_ms DESC",
                listOf(SqlValue.of(mediaId))
            )
        } else {
            database.driver.query("SELECT * FROM intelligence_assets ORDER BY updated_at_ms DESC")
        }
        return rows.map { row ->
            IntelligenceAsset(
                id = row.requiredString("id"),
                mediaId = row.requiredString("media_id"),
                episodeId = row.string("episode_id"),
                sourceType = row.requiredString("source_type", "subtitle"),
                language = row.requiredString("language", "zh-CN"),
                transcriptCount = row.requiredInt("transcript_count"),
                segmentCount = row.requiredInt("segment_count"),
                embeddingCount = row.requiredInt("embedding_count"),
                status = row.requiredString("status", "ready"),
                checksum = row.string("checksum"),
                indexedAtEpochMs = row.requiredLong("indexed_at_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms")
            )
        }
    }

    // 3. transcript_segments
    suspend fun replaceTranscriptSegments(
        mediaId: String,
        segments: List<TranscriptSegment>,
        episodeId: String? = null
    ) {
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            if (episodeId != null) {
                tx.execute(
                    "DELETE FROM transcript_segments WHERE media_id = ? AND episode_id = ?",
                    listOf(SqlValue.of(mediaId), SqlValue.of(episodeId))
                )
            } else {
                tx.execute(
                    "DELETE FROM transcript_segments WHERE media_id = ?",
                    listOf(SqlValue.of(mediaId))
                )
            }
            segments.forEach { seg ->
                tx.execute(
                    """
                    INSERT INTO transcript_segments (id, media_id, episode_id, sequence, start_ms, end_ms, text, language, speaker)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """.trimIndent(),
                    listOf(
                        SqlValue.of(seg.id),
                        SqlValue.of(seg.mediaId),
                        SqlValue.of(seg.episodeId),
                        SqlValue.of(seg.sequence),
                        SqlValue.of(seg.startMs),
                        SqlValue.of(seg.endMs),
                        SqlValue.of(seg.text),
                        SqlValue.of(seg.language),
                        SqlValue.of(seg.speaker)
                    )
                )
            }
        }
    }

    suspend fun listTranscriptSegments(mediaId: String, upToMs: Int? = null): List<TranscriptSegment> {
        database.ensureInitialized()
        val rows = if (upToMs != null) {
            database.driver.query(
                "SELECT * FROM transcript_segments WHERE media_id = ? AND start_ms <= ? ORDER BY start_ms ASC",
                listOf(SqlValue.of(mediaId), SqlValue.of(upToMs))
            )
        } else {
            database.driver.query(
                "SELECT * FROM transcript_segments WHERE media_id = ? ORDER BY start_ms ASC",
                listOf(SqlValue.of(mediaId))
            )
        }
        return rows.map(::rowToTranscript)
    }

    suspend fun searchTranscriptSegments(queryText: String, limit: Int = 30): List<TranscriptSegment> {
        database.ensureInitialized()
        val like = "%${queryText.trim().lowercase()}%"
        return database.driver.query(
            "SELECT * FROM transcript_segments WHERE LOWER(text) LIKE ? ORDER BY start_ms ASC LIMIT ?",
            listOf(SqlValue.of(like), SqlValue.of(limit))
        ).map(::rowToTranscript)
    }

    private fun rowToTranscript(row: SqlRow): TranscriptSegment = TranscriptSegment(
        id = row.requiredString("id"),
        mediaId = row.requiredString("media_id"),
        episodeId = row.string("episode_id"),
        sequence = row.requiredInt("sequence"),
        startMs = row.requiredInt("start_ms"),
        endMs = row.requiredInt("end_ms"),
        text = row.requiredString("text"),
        language = row.requiredString("language", "und"),
        speaker = row.string("speaker")
    )

    // 4. content_segments
    suspend fun replaceContentSegments(mediaId: String, segments: List<ContentSegment>) {
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            tx.execute("DELETE FROM content_segments WHERE media_id = ?", listOf(SqlValue.of(mediaId)))
            segments.forEach { seg ->
                tx.execute(
                    """
                    INSERT INTO content_segments (
                        id, media_id, episode_id, kind, start_ms, end_ms,
                        confidence, title, summary, spoiler_level, source
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """.trimIndent(),
                    listOf(
                        SqlValue.of(seg.id),
                        SqlValue.of(seg.mediaId),
                        SqlValue.of(seg.episodeId),
                        SqlValue.of(seg.kind),
                        SqlValue.of(seg.startMs),
                        SqlValue.of(seg.endMs),
                        SqlValue.of(seg.confidence),
                        SqlValue.of(seg.title),
                        SqlValue.of(seg.summary),
                        SqlValue.of(seg.spoilerLevel),
                        SqlValue.of(seg.source)
                    )
                )
            }
        }
    }

    suspend fun listContentSegments(mediaId: String? = null, upToMs: Int? = null): List<ContentSegment> {
        database.ensureInitialized()
        val rows = when {
            mediaId != null && upToMs != null -> database.driver.query(
                "SELECT * FROM content_segments WHERE media_id = ? AND start_ms <= ? ORDER BY start_ms ASC",
                listOf(SqlValue.of(mediaId), SqlValue.of(upToMs))
            )
            mediaId != null -> database.driver.query(
                "SELECT * FROM content_segments WHERE media_id = ? ORDER BY start_ms ASC",
                listOf(SqlValue.of(mediaId))
            )
            else -> database.driver.query("SELECT * FROM content_segments ORDER BY media_id ASC, start_ms ASC")
        }
        return rows.map { row ->
            ContentSegment(
                id = row.requiredString("id"),
                mediaId = row.requiredString("media_id"),
                episodeId = row.string("episode_id"),
                kind = row.requiredString("kind", "scene"),
                startMs = row.requiredInt("start_ms"),
                endMs = row.requiredInt("end_ms"),
                confidence = row.requiredDouble("confidence", 0.8),
                title = row.requiredString("title"),
                summary = row.requiredString("summary"),
                spoilerLevel = row.requiredInt("spoiler_level"),
                source = row.requiredString("source", "heuristic")
            )
        }
    }

    // 5. embeddings
    suspend fun upsertEmbedding(item: EmbeddingItem) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO embeddings (id, media_id, segment_id, text, vector_json, model, created_at_ms)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                text = excluded.text,
                vector_json = excluded.vector_json,
                model = excluded.model;
            """.trimIndent(),
            listOf(
                SqlValue.of(item.id),
                SqlValue.of(item.mediaId),
                SqlValue.of(item.segmentId),
                SqlValue.of(item.text),
                SqlValue.of(item.encodeVectorJson()),
                SqlValue.of(item.model),
                SqlValue.of(item.createdAtEpochMs)
            )
        )
    }

    suspend fun listEmbeddings(mediaId: String? = null): List<EmbeddingItem> {
        database.ensureInitialized()
        val rows = if (mediaId != null) {
            database.driver.query("SELECT * FROM embeddings WHERE media_id = ?", listOf(SqlValue.of(mediaId)))
        } else {
            database.driver.query("SELECT * FROM embeddings")
        }
        return rows.map { row ->
            EmbeddingItem(
                id = row.requiredString("id"),
                mediaId = row.requiredString("media_id"),
                segmentId = row.string("segment_id"),
                text = row.requiredString("text"),
                vector = EmbeddingItem.decodeVectorJson(row.requiredString("vector_json", "[]")),
                model = row.requiredString("model"),
                createdAtEpochMs = row.requiredLong("created_at_ms")
            )
        }
    }

    // 6. media_technical_profiles
    suspend fun upsertTechnicalProfile(profile: MediaTechnicalProfile) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO media_technical_profiles (
                media_id, container, video_codec, audio_codec, width, height,
                bit_depth, is_hdr, hdr_format, audio_channels, file_size_bytes,
                duration_ms, subtitle_streams_json, compatibility_level, notes, analyzed_at_ms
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
                analyzed_at_ms = excluded.analyzed_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(profile.mediaId),
                SqlValue.of(profile.container),
                SqlValue.of(profile.videoCodec),
                SqlValue.of(profile.audioCodec),
                SqlValue.of(profile.width),
                SqlValue.of(profile.height),
                SqlValue.of(profile.bitDepth),
                SqlValue.of(profile.isHdr),
                SqlValue.of(profile.hdrFormat),
                SqlValue.of(profile.audioChannels),
                SqlValue.of(profile.fileSizeBytes),
                SqlValue.of(profile.durationMs),
                SqlValue.of(intelJson.encodeToString(profile.subtitleStreams)),
                SqlValue.of(profile.compatibilityLevel),
                SqlValue.of(profile.notes),
                SqlValue.of(profile.analyzedAtEpochMs)
            )
        )
    }

    suspend fun getTechnicalProfile(mediaId: String): MediaTechnicalProfile? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM media_technical_profiles WHERE media_id = ? LIMIT 1",
            listOf(SqlValue.of(mediaId))
        ).firstOrNull()?.let(::rowToProfile)
    }

    suspend fun allTechnicalProfiles(): List<MediaTechnicalProfile> {
        database.ensureInitialized()
        return database.driver.query("SELECT * FROM media_technical_profiles").map(::rowToProfile)
    }

    private fun rowToProfile(row: SqlRow): MediaTechnicalProfile = MediaTechnicalProfile(
        mediaId = row.requiredString("media_id"),
        container = row.requiredString("container", "mp4"),
        videoCodec = row.requiredString("video_codec", "h264"),
        audioCodec = row.requiredString("audio_codec", "aac"),
        width = row.requiredInt("width", 1920),
        height = row.requiredInt("height", 1080),
        bitDepth = row.requiredInt("bit_depth", 8),
        isHdr = row.bool("is_hdr"),
        hdrFormat = row.string("hdr_format"),
        audioChannels = row.requiredInt("audio_channels", 2),
        fileSizeBytes = row.requiredLong("file_size_bytes"),
        durationMs = row.requiredInt("duration_ms"),
        subtitleStreams = runCatching {
            intelJson.decodeFromString<List<String>>(row.requiredString("subtitle_streams_json", "[]"))
        }.getOrDefault(emptyList()),
        compatibilityLevel = row.requiredString("compatibility_level", "direct_play"),
        notes = row.string("notes"),
        analyzedAtEpochMs = row.requiredLong("analyzed_at_ms")
    )

    // 7. watch_events
    suspend fun recordWatchEvent(event: WatchEvent) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO watch_events (id, media_id, episode_id, kind, position_ms, duration_ms, metadata_json, created_at_ms)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """.trimIndent(),
            listOf(
                SqlValue.of(event.id),
                SqlValue.of(event.mediaId),
                SqlValue.of(event.episodeId),
                SqlValue.of(event.kind.rawValue),
                SqlValue.of(event.positionMs),
                SqlValue.of(event.durationMs),
                SqlValue.of(event.metadataJson),
                SqlValue.of(event.createdAtEpochMs)
            )
        )
    }

    suspend fun listWatchEvents(limit: Int = 100): List<WatchEvent> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM watch_events ORDER BY created_at_ms DESC LIMIT ?",
            listOf(SqlValue.of(limit))
        ).map { row ->
            WatchEvent(
                id = row.requiredString("id"),
                mediaId = row.requiredString("media_id"),
                episodeId = row.string("episode_id"),
                kind = WatchEventKind.fromRaw(row.string("kind")),
                positionMs = row.requiredInt("position_ms"),
                durationMs = row.requiredInt("duration_ms"),
                metadataJson = row.string("metadata_json"),
                createdAtEpochMs = row.requiredLong("created_at_ms")
            )
        }
    }

    suspend fun clearWatchEvents() {
        database.ensureInitialized()
        database.driver.execute("DELETE FROM watch_events")
    }

    // 8 & 9. media_agent_runs & media_agent_snapshots
    suspend fun upsertAgentRun(run: MediaAgentRun) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO media_agent_runs (
                id, conversation_id, operation, status, prompt, plan_json,
                backup_path, applied_count, error_message, created_at_ms, updated_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                plan_json = excluded.plan_json,
                backup_path = excluded.backup_path,
                applied_count = excluded.applied_count,
                error_message = excluded.error_message,
                updated_at_ms = excluded.updated_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(run.id),
                SqlValue.of(run.conversationId),
                SqlValue.of(run.operation.rawValue),
                SqlValue.of(run.status.rawValue),
                SqlValue.of(run.prompt),
                SqlValue.of(run.plan?.let { intelJson.encodeToString(it) }),
                SqlValue.of(run.backupPath),
                SqlValue.of(run.appliedCount),
                SqlValue.of(run.errorMessage),
                SqlValue.of(run.createdAtEpochMs),
                SqlValue.of(run.updatedAtEpochMs)
            )
        )
    }

    suspend fun getAgentRun(runId: String): MediaAgentRun? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM media_agent_runs WHERE id = ? LIMIT 1",
            listOf(SqlValue.of(runId))
        ).firstOrNull()?.let(::rowToAgentRun)
    }

    suspend fun listAgentRuns(limit: Int = 50): List<MediaAgentRun> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM media_agent_runs ORDER BY updated_at_ms DESC LIMIT ?",
            listOf(SqlValue.of(limit))
        ).map(::rowToAgentRun)
    }

    private fun rowToAgentRun(row: SqlRow): MediaAgentRun {
        val planJsonStr = row.string("plan_json")
        val plan = planJsonStr?.let { runCatching { intelJson.decodeFromString<MediaAgentPlan>(it) }.getOrNull() }
        return MediaAgentRun(
            id = row.requiredString("id"),
            conversationId = row.string("conversation_id"),
            operation = MediaAgentOperation.fromRaw(row.string("operation")),
            status = MediaAgentRunStatus.fromRaw(row.string("status")),
            prompt = row.requiredString("prompt"),
            plan = plan,
            backupPath = row.string("backup_path"),
            appliedCount = row.requiredInt("applied_count"),
            errorMessage = row.string("error_message"),
            createdAtEpochMs = row.requiredLong("created_at_ms"),
            updatedAtEpochMs = row.requiredLong("updated_at_ms")
        )
    }

    suspend fun saveAgentSnapshot(runId: String, beforeJson: String, afterJson: String? = null) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO media_agent_snapshots (run_id, before_json, after_json, created_at_ms)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(run_id) DO UPDATE SET
                before_json = excluded.before_json,
                after_json = excluded.after_json;
            """.trimIndent(),
            listOf(
                SqlValue.of(runId),
                SqlValue.of(beforeJson),
                SqlValue.of(afterJson),
                SqlValue.of(System.currentTimeMillis())
            )
        )
    }

    suspend fun getAgentSnapshotBeforeJson(runId: String): String? {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT before_json FROM media_agent_snapshots WHERE run_id = ? LIMIT 1",
            listOf(SqlValue.of(runId))
        ).firstOrNull()?.string("before_json")
    }

    // 10. smart_collections
    suspend fun replaceSmartCollections(collections: List<SmartCollection>) {
        database.ensureInitialized()
        database.driver.withTransaction { tx ->
            tx.execute("DELETE FROM smart_collections")
            collections.forEach { col ->
                tx.execute(
                    """
                    INSERT INTO smart_collections (
                        id, name, description, query, rule_json, media_ids_json,
                        is_pinned, created_at_ms, updated_at_ms
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """.trimIndent(),
                    listOf(
                        SqlValue.of(col.id),
                        SqlValue.of(col.name),
                        SqlValue.of(col.description),
                        SqlValue.of(col.query),
                        SqlValue.of(col.ruleJson),
                        SqlValue.of(intelJson.encodeToString(col.mediaIds)),
                        SqlValue.of(col.isPinned),
                        SqlValue.of(col.createdAtEpochMs),
                        SqlValue.of(col.updatedAtEpochMs)
                    )
                )
            }
        }
    }

    suspend fun listSmartCollections(): List<SmartCollection> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM smart_collections ORDER BY is_pinned DESC, created_at_ms DESC"
        ).map { row ->
            SmartCollection(
                id = row.requiredString("id"),
                name = row.requiredString("name"),
                description = row.requiredString("description"),
                query = row.requiredString("query"),
                ruleJson = row.string("rule_json"),
                mediaIds = runCatching {
                    intelJson.decodeFromString<List<String>>(row.requiredString("media_ids_json", "[]"))
                }.getOrDefault(emptyList()),
                isPinned = row.bool("is_pinned"),
                createdAtEpochMs = row.requiredLong("created_at_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms")
            )
        }
    }

    // 11 & 12. agent_conversations & agent_conversation_messages
    suspend fun upsertConversation(conversation: AgentConversation) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO agent_conversations (
                id, title, pinned_media_id, last_message_preview, message_count, created_at_ms, updated_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                pinned_media_id = excluded.pinned_media_id,
                last_message_preview = excluded.last_message_preview,
                message_count = excluded.message_count,
                updated_at_ms = excluded.updated_at_ms;
            """.trimIndent(),
            listOf(
                SqlValue.of(conversation.id),
                SqlValue.of(conversation.title),
                SqlValue.of(conversation.pinnedMediaId),
                SqlValue.of(conversation.lastMessagePreview),
                SqlValue.of(conversation.messageCount),
                SqlValue.of(conversation.createdAtEpochMs),
                SqlValue.of(conversation.updatedAtEpochMs)
            )
        )
    }

    suspend fun listConversations(): List<AgentConversation> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM agent_conversations ORDER BY updated_at_ms DESC"
        ).map { row ->
            AgentConversation(
                id = row.requiredString("id"),
                title = row.requiredString("title"),
                pinnedMediaId = row.string("pinned_media_id"),
                lastMessagePreview = row.requiredString("last_message_preview"),
                messageCount = row.requiredInt("message_count"),
                createdAtEpochMs = row.requiredLong("created_at_ms"),
                updatedAtEpochMs = row.requiredLong("updated_at_ms")
            )
        }
    }

    suspend fun upsertConversationMessage(message: AgentConversationMessage) {
        database.ensureInitialized()
        database.driver.execute(
            """
            INSERT INTO agent_conversation_messages (
                id, conversation_id, role, content, status, run_id,
                items_json, evidences_json, actions_json, tool_traces_json, created_at_ms
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                content = excluded.content,
                status = excluded.status,
                run_id = excluded.run_id,
                items_json = excluded.items_json,
                evidences_json = excluded.evidences_json,
                actions_json = excluded.actions_json,
                tool_traces_json = excluded.tool_traces_json;
            """.trimIndent(),
            listOf(
                SqlValue.of(message.id),
                SqlValue.of(message.conversationId),
                SqlValue.of(message.role.rawValue),
                SqlValue.of(message.content),
                SqlValue.of(message.status.rawValue),
                SqlValue.of(message.runId),
                SqlValue.of(intelJson.encodeToString(message.items)),
                SqlValue.of(intelJson.encodeToString(message.evidences)),
                SqlValue.of(intelJson.encodeToString(message.actions)),
                SqlValue.of(intelJson.encodeToString(message.toolTraces)),
                SqlValue.of(message.createdAtEpochMs)
            )
        )
    }

    suspend fun listConversationMessages(conversationId: String): List<AgentConversationMessage> {
        database.ensureInitialized()
        return database.driver.query(
            "SELECT * FROM agent_conversation_messages WHERE conversation_id = ? ORDER BY created_at_ms ASC",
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
                    intelJson.decodeFromString<List<AgentResultItem>>(row.requiredString("items_json", "[]"))
                }.getOrDefault(emptyList()),
                evidences = runCatching {
                    intelJson.decodeFromString<List<AgentResultEvidence>>(row.requiredString("evidences_json", "[]"))
                }.getOrDefault(emptyList()),
                actions = runCatching {
                    intelJson.decodeFromString<List<AgentResultAction>>(row.requiredString("actions_json", "[]"))
                }.getOrDefault(emptyList()),
                toolTraces = runCatching {
                    intelJson.decodeFromString<List<AgentToolTrace>>(row.requiredString("tool_traces_json", "[]"))
                }.getOrDefault(emptyList()),
                createdAtEpochMs = row.requiredLong("created_at_ms")
            )
        }
    }

    suspend fun summaryCounts(): IntelligenceSummaryCounts {
        database.ensureInitialized()
        suspend fun countTable(table: String): Int =
            database.driver.query("SELECT COUNT(*) AS c FROM $table").firstOrNull()?.int("c") ?: 0

        return IntelligenceSummaryCounts(
            jobCount = countTable("ai_jobs"),
            assetCount = countTable("intelligence_assets"),
            transcriptCount = countTable("transcript_segments"),
            segmentCount = countTable("content_segments"),
            embeddingCount = countTable("embeddings"),
            profileCount = countTable("media_technical_profiles"),
            watchEventCount = countTable("watch_events"),
            smartCollectionCount = countTable("smart_collections"),
            agentRunCount = countTable("media_agent_runs")
        )
    }
}
