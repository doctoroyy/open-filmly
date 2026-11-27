package com.openfilmly.core.intelligence

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.models.EmbeddingItem
import com.openfilmly.core.models.Media
import java.util.UUID

/**
 * 命令面板（⌘/Ctrl+K）的本地检索结果：作品命中或带时间轴的片段命中。
 * 对应 Flutter `AskFilmlyResult`（`lib/services/intelligence/semantic_search_service.dart`）与
 * Swift `LibraryQuickSearchResult`。
 */
data class LibraryQuickSearchResult(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val snippet: String,
    val reason: String,
    val score: Double,
    val mediaId: String? = null,
    val episodeId: String? = null,
    val startMs: Int? = null,
    val endMs: Int? = null,
    val year: String? = null,
) {
    /** 带时间轴、可直接跳转播放的片段命中。 */
    val isScene: Boolean get() = mediaId != null && startMs != null
}

/**
 * 纯本地、无 LLM 的混合检索：片名 / 元数据匹配 + 对白时间轴匹配 + 场景分段匹配 + 字幕向量近似匹配。
 * 打分与去重规则对应 Flutter `SemanticSearchService.search(query, limit: 24)`。
 */
class LibraryQuickSearchService(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore,
) {
    /** 一次面板会话内复用的向量快照，避免每次按键都整表解码；面板打开时调用 [resetSession] 清空。 */
    @Volatile
    private var cachedEmbeddings: List<EmbeddingItem>? = null

    fun resetSession() {
        cachedEmbeddings = null
    }

    /**
     * @param mediaMatches 调用方已按媒体库口径（去重、按最近入库排序）算好的片名命中，
     *   即 Flutter `MediaRepository.search(query, limit)` 的结果。
     */
    suspend fun search(
        query: String,
        mediaMatches: List<Media>,
        limit: Int = 24,
    ): List<LibraryQuickSearchResult> {
        val normalized = query.trim()
        if (normalized.isEmpty()) return emptyList()

        val output = ArrayList<LibraryQuickSearchResult>()
        val mediaCache = HashMap<String, Media?>()
        suspend fun resolve(id: String): Media? {
            if (mediaCache.containsKey(id)) return mediaCache[id]
            return mediaRepository.findById(id).also { mediaCache[id] = it }
        }

        // 1. 媒体库元数据匹配
        for (item in mediaMatches.take(limit)) {
            mediaCache[item.id] = item
            output += LibraryQuickSearchResult(
                title = item.title,
                snippet = item.overview.orEmpty(),
                reason = "媒体库元数据匹配",
                score = mediaMatchScore(item, normalized),
                mediaId = item.id,
                year = item.year,
            )
        }

        // 2. 对白时间轴匹配
        val sceneHits = runCatching {
            intelligenceStore.searchTranscriptSegments(normalized, limit = limit)
        }.getOrDefault(emptyList())
        sceneHits.forEachIndexed { index, hit ->
            val owner = resolve(hit.mediaId)
            output += LibraryQuickSearchResult(
                title = owner?.title ?: hit.mediaId,
                snippet = hit.text,
                reason = "对白时间轴匹配",
                score = 2 + maxOf(0.0, 1 - index * 0.02),
                mediaId = owner?.id,
                episodeId = hit.episodeId,
                startMs = hit.startMs,
                endMs = hit.endMs,
                year = owner?.year,
            )
        }

        // 3. 场景分段匹配
        val segments = runCatching { intelligenceStore.listContentSegments() }.getOrDefault(emptyList())
        val needle = normalized.lowercase()
        segments.asSequence()
            .filter { it.summary.lowercase().contains(needle) || it.title.lowercase().contains(needle) }
            .take(limit)
            .forEach { seg ->
                val owner = resolve(seg.mediaId)
                output += LibraryQuickSearchResult(
                    title = owner?.title ?: seg.mediaId,
                    snippet = seg.summary.ifEmpty { seg.title },
                    reason = "场景分段匹配",
                    score = 3.2,
                    mediaId = owner?.id,
                    episodeId = seg.episodeId,
                    startMs = seg.startMs,
                    endMs = seg.endMs,
                    year = owner?.year,
                )
            }

        // 4. 语义近似匹配（仅字幕分段向量，元数据向量已由第 1 步覆盖）
        val embeddings = cachedEmbeddings
            ?: runCatching { intelligenceStore.listEmbeddings() }.getOrDefault(emptyList())
                .also { cachedEmbeddings = it }
        if (embeddings.isNotEmpty()) {
            val queryVector = LlmClientFactory.fallbackDeterministicEmbedding(normalized).map { it.toDouble() }
            val segmentById = segments.associateBy { it.id }
            embeddings.asSequence()
                .filter { it.segmentId != null }
                .map { it to VectorSimilarity.cosine(queryVector, it.vector) }
                .filter { it.second >= 0.15 }
                .sortedByDescending { it.second }
                .take(limit)
                .toList()
                .forEach { (item, similarity) ->
                    val segment = segmentById[item.segmentId] ?: return@forEach
                    val owner = resolve(item.mediaId)
                    output += LibraryQuickSearchResult(
                        title = owner?.title ?: item.mediaId,
                        snippet = segment.summary.ifEmpty { item.text },
                        reason = "语义近似匹配",
                        score = 1.5 + similarity * 4,
                        mediaId = owner?.id,
                        episodeId = segment.episodeId,
                        startMs = segment.startMs,
                        endMs = segment.endMs,
                        year = owner?.year,
                    )
                }
        }

        output.sortByDescending { it.score }
        return dedupe(output).take(limit)
    }

    private fun dedupe(items: List<LibraryQuickSearchResult>): List<LibraryQuickSearchResult> {
        val seen = HashSet<String>()
        val output = ArrayList<LibraryQuickSearchResult>()
        for (item in items) {
            val key = listOf(
                item.mediaId ?: item.title,
                item.startMs?.toString() ?: "title",
                item.snippet,
            ).joinToString("|")
            if (seen.add(key)) output += item
        }
        return output
    }

    private fun mediaMatchScore(item: Media, query: String): Double {
        val normalizedQuery = query.trim().lowercase()
        val title = item.title.trim().lowercase()
        if (title == normalizedQuery) return 10.0
        if (title.startsWith(normalizedQuery)) return 9.0
        if (title.contains(normalizedQuery)) return 8.0
        if (item.overview.orEmpty().lowercase().contains(normalizedQuery)) return 4.0
        return 1.0
    }
}
