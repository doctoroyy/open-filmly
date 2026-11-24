package com.openfilmly.core.intelligence

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.media.SubtitleParser
import com.openfilmly.core.models.AiJob
import com.openfilmly.core.models.AiJobStatus
import com.openfilmly.core.models.AiTaskType
import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.EmbeddingItem
import com.openfilmly.core.models.IntelligenceAsset
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.TranscriptSegment
import com.openfilmly.core.models.WatchEvent
import com.openfilmly.core.models.WatchEventKind
import kotlin.math.sqrt

/**
 * 字幕索引与向量化服务：
 * 解析外挂字幕 -> 写入时间轴分句表 -> 生成剧情段落切片 -> 写入本地向量索引。
 */
class SubtitleIndexingService(
    private val store: IntelligenceStore,
    private val llmProvider: (() -> LlmClient?)? = null
) {
    suspend fun indexSubtitleText(
        media: Media,
        subtitleContent: String,
        extensionHint: String = "srt",
        sourcePath: String? = null,
        episodeId: String? = null,
        language: String = "zh-CN"
    ): Int {
        val jobId = "job-sub-${media.id}-${System.currentTimeMillis()}"
        store.upsertJob(
            AiJob(
                id = jobId,
                taskType = AiTaskType.TRANSCRIPT_INGEST,
                mediaId = media.id,
                targetId = episodeId,
                status = AiJobStatus.RUNNING,
                progress = 0.2,
                message = "正在解析 ${media.title} 的字幕时间轴"
            )
        )

        val cues = SubtitleParser.parse(subtitleContent, extensionHint)
        val transcriptSegments = cues.mapIndexed { idx, cue ->
            TranscriptSegment(
                id = "tr-${media.id}-$idx",
                mediaId = media.id,
                episodeId = episodeId,
                sequence = idx,
                startMs = cue.startMs,
                endMs = cue.endMs,
                text = cue.text,
                language = language
            )
        }
        store.replaceTranscriptSegments(media.id, transcriptSegments, episodeId)

        val windowMs = 180_000
        val grouped = transcriptSegments.groupBy { it.startMs / windowMs }
        val contentSegments = grouped.entries.sortedBy { it.key }.mapIndexed { idx, (_, chunk) ->
            val joined = chunk.joinToString(" ") { it.text.replace('\n', ' ') }
            val preview = if (joined.length > 220) joined.take(220) + "…" else joined
            val keywords = extractKeywords(joined)
            ContentSegment(
                id = "seg-${media.id}-$idx",
                mediaId = media.id,
                episodeId = episodeId,
                kind = if (keywords.isNotEmpty()) keywords.first() else "scene",
                startMs = chunk.first().startMs,
                endMs = chunk.last().endMs,
                title = "剧情片段 #${idx + 1}",
                summary = preview,
                spoilerLevel = 0,
                source = if (sourcePath != null) "subtitle:$sourcePath" else "subtitle"
            )
        }
        store.replaceContentSegments(media.id, contentSegments)

        val client = runCatching { llmProvider?.invoke() }.getOrNull()
        val mediaProfileText = buildString {
            append(media.title).append(' ')
            append(media.genres.joinToString(" ")).append(' ')
            append(media.overview.orEmpty())
        }
        val mediaVector = (runCatching { client?.embed(mediaProfileText) }.getOrNull()
            ?: LlmClientFactory.fallbackDeterministicEmbedding(mediaProfileText)).map { it.toDouble() }
        store.upsertEmbedding(
            EmbeddingItem(
                id = "emb-media-${media.id}",
                mediaId = media.id,
                segmentId = null,
                text = mediaProfileText.trim(),
                vector = mediaVector,
                model = client?.providerId ?: "local-hashing-v1"
            )
        )

        contentSegments.forEach { seg ->
            val vec = (runCatching { client?.embed(seg.summary) }.getOrNull()
                ?: LlmClientFactory.fallbackDeterministicEmbedding(seg.summary)).map { it.toDouble() }
            store.upsertEmbedding(
                EmbeddingItem(
                    id = "emb-seg-${seg.id}",
                    mediaId = media.id,
                    segmentId = seg.id,
                    text = seg.summary,
                    vector = vec,
                    model = client?.providerId ?: "local-hashing-v1"
                )
            )
        }

        store.upsertAsset(
            IntelligenceAsset(
                id = "asset-${media.id}-${episodeId ?: "main"}",
                mediaId = media.id,
                episodeId = episodeId,
                sourceType = "subtitle",
                language = language,
                transcriptCount = transcriptSegments.size,
                segmentCount = contentSegments.size,
                embeddingCount = contentSegments.size + 1,
                status = "ready",
                checksum = sourcePath
            )
        )

        store.upsertJob(
            AiJob(
                id = jobId,
                taskType = AiTaskType.TRANSCRIPT_INGEST,
                mediaId = media.id,
                targetId = episodeId,
                status = AiJobStatus.COMPLETED,
                progress = 1.0,
                message = "已完成 ${transcriptSegments.size} 条台词与向量索引"
            )
        )

        return transcriptSegments.size
    }

    private fun extractKeywords(text: String): List<String> =
        text.lowercase()
            .replace(Regex("""[^\p{L}\p{N}\u4e00-\u9fff]+"""), " ")
            .trim()
            .split(Regex("""\s+"""))
            .filter { it.length >= 2 }
            .groupingBy { it }
            .eachCount()
            .entries
            .sortedByDescending { it.value }
            .take(4)
            .map { it.key }
}

/**
 * 向量余弦相似度数学辅助。
 */
object VectorSimilarity {
    fun cosine(a: List<Double>, b: List<Double>): Double {
        if (a.isEmpty() || b.isEmpty() || a.size != b.size) return 0.0
        var dot = 0.0
        var normA = 0.0
        var normB = 0.0
        for (i in a.indices) {
            val av = a[i]
            val bv = b[i]
            dot += av * bv
            normA += av * av
            normB += bv * bv
        }
        val denom = sqrt(normA) * sqrt(normB)
        return if (denom > 1e-9) dot / denom else 0.0
    }
}

/**
 * 个人观影记忆记录服务：管理观影事件流，支持统计最常重温作品与清空个人记忆。
 */
class PlaybackMemoryService(private val store: IntelligenceStore) {

    suspend fun recordEvent(
        mediaId: String,
        kind: WatchEventKind,
        positionMs: Int = 0,
        durationMs: Int = 0,
        episodeId: String? = null,
        metadataJson: String? = null
    ) {
        store.recordWatchEvent(
            WatchEvent(
                id = "evt-${System.currentTimeMillis()}-${mediaId.take(6)}",
                mediaId = mediaId,
                episodeId = episodeId,
                kind = kind,
                positionMs = positionMs,
                durationMs = durationMs,
                metadataJson = metadataJson
            )
        )
    }

    suspend fun summarizeRecentMemory(limit: Int = 30): String {
        val events = store.listWatchEvents(limit)
        if (events.isEmpty()) return "暂无个人观影记忆记录。"
        val distinctMedia = events.map { it.mediaId }.distinct().size
        val completes = events.count { it.kind == WatchEventKind.COMPLETED }
        val seeks = events.count { it.kind == WatchEventKind.SEEKED }
        return "最近记录 ${events.size} 条观影足迹，涉及 $distinctMedia 部作品（完播 $completes 次，快进/回看 $seeks 次）。"
    }

    suspend fun clearAllMemory() {
        store.clearWatchEvents()
    }
}
