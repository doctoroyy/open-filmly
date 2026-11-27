package com.openfilmly.core.intelligence

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.Media

/**
 * 「问 Filmly」页的本地检索入口（对应 Flutter `askFilmlyProvider` →
 * `SemanticSearchService.search(query, limit: 24)`；Swift 对照：`AskFilmlySearch.swift`）。
 *
 * 在 [LibraryQuickSearchService]（片名 / 元数据 + 对白时间轴 + 字幕向量）之上补齐 Flutter 版
 * `ContentSegmentService.search` 的完整召回规则——整句命中、多词全部命中、中文短语按字序命中——
 * 并区分「场景分段」与「结构标记」，再统一按分数稳定排序、去重并截断。
 */
object AskFilmlySearch {
    private val structuralKinds = setOf("intro", "recap", "credits")

    /**
     * @param mediaMatches 调用方已按媒体库口径（去重、多词 AND、按最近入库排序）算好的片名命中，
     *   即 Flutter `MediaRepository.search(query, limit)` 的结果
     *   （App 里是 `librarySnapshot.browse(searchTerm, MediaSort.RECENTLY_ADDED, limit)`）。
     */
    suspend fun search(
        query: String,
        mediaMatches: List<Media>,
        mediaRepository: MediaRepository,
        intelligenceStore: IntelligenceStore,
        limit: Int = 24,
    ): List<LibraryQuickSearchResult> {
        val normalized = query.trim()
        if (normalized.isEmpty()) return emptyList()

        val output = ArrayList<LibraryQuickSearchResult>()
        output += LibraryQuickSearchService(mediaRepository, intelligenceStore)
            .search(normalized, mediaMatches = mediaMatches, limit = limit)

        val segmentHits = runCatching {
            searchContentSegments(normalized, limit, intelligenceStore)
        }.getOrDefault(emptyList())
        val mediaCache = HashMap<String, Media?>()
        for (item in mediaMatches) mediaCache[item.id] = item
        for (hit in segmentHits) {
            val owner = if (mediaCache.containsKey(hit.mediaId)) {
                mediaCache[hit.mediaId]
            } else {
                mediaRepository.findById(hit.mediaId).also { mediaCache[hit.mediaId] = it }
            }
            output += LibraryQuickSearchResult(
                title = owner?.title ?: hit.mediaId,
                snippet = hit.summary.ifEmpty { hit.title },
                reason = if (isScene(hit)) "场景分段匹配" else "结构标记 · ${hit.title}",
                score = if (isStructural(hit)) 3.5 else 3.2,
                mediaId = owner?.id,
                episodeId = hit.episodeId,
                startMs = hit.startMs,
                endMs = hit.endMs,
                year = owner?.year,
            )
        }

        // 稳定排序：分数相同保持召回顺序（与 Dart `List.sort` 在小列表上的表现一致）。
        // 同一片段被两路召回时，分数高的那条（结构标记）排在前面，去重后保留它。
        output.sortByDescending { it.score }
        return dedupe(output).take(limit)
    }

    /**
     * Flutter 按标题前缀（`Scene …` / `Intro` / `End`）区分；原生索引器把类型写在 `kind` 里
     *（scene / intro / recap / credits）、标题是中文，所以两种写法都认。
     */
    internal fun isScene(segment: ContentSegment): Boolean =
        segment.kind == "scene" || segment.title.startsWith("Scene")

    internal fun isStructural(segment: ContentSegment): Boolean =
        !isScene(segment) && (
            segment.kind in structuralKinds ||
                segment.title.contains("Intro") || segment.title.contains("End")
            )

    /** 场景分段检索（Flutter `ContentSegmentService.search`）：按起始时间升序，最多 [limit] 条。 */
    suspend fun searchContentSegments(
        query: String,
        limit: Int,
        intelligenceStore: IntelligenceStore,
    ): List<ContentSegment> {
        val normalized = query.trim().lowercase()
        if (normalized.isEmpty()) return emptyList()
        val tokens = normalized.split(Regex("\\s+")).filter { it.isNotEmpty() }
        val isCjk = normalized.any { it.code in 0x3400..0x9FFF }

        return intelligenceStore.listContentSegments()
            .filter { segment ->
                val haystack = "${segment.title} ${segment.summary}".lowercase()
                haystack.contains(normalized) ||
                    (tokens.isNotEmpty() && tokens.all { haystack.contains(it) }) ||
                    (isCjk && containsInOrder(haystack, normalized))
            }
            .sortedBy { it.startMs }
            .take(limit)
    }

    /** [query] 的每个非空白字符是否按顺序出现在 [content] 中（中文短语的宽松匹配）。 */
    internal fun containsInOrder(content: String, query: String): Boolean {
        var searchFrom = 0
        for (character in query) {
            if (character.isWhitespace()) continue
            val index = content.indexOf(character, searchFrom)
            if (index < 0) return false
            searchFrom = index + 1
        }
        return true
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

    /** 结果行的时间戳 `HH:mm:ss`（小时不封顶；Flutter `_formatTimestamp`）。 */
    fun formatTimestamp(milliseconds: Int): String {
        val totalSeconds = maxOf(0, milliseconds) / 1000
        fun two(value: Int) = value.toString().padStart(2, '0')
        return "${two(totalSeconds / 3600)}:${two((totalSeconds / 60) % 60)}:${two(totalSeconds % 60)}"
    }
}
