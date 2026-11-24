package com.openfilmly.core.intelligence

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.llm.LlmChatRequest
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.models.AskFilmlyResult
import com.openfilmly.core.models.Citation
import com.openfilmly.core.models.CompanionResponse
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.PlaybackProgress

/**
 * Ask Filmly 自然语言媒体库问答检索服务：
 * 结合字幕关键词命中、剧情段落与向量余弦相似度召回作品，并可选经 LLM 整理可验证引用答复。
 */
class AskFilmlyService(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore,
    private val llmProvider: (() -> LlmClient?)? = null
) {
    suspend fun ask(query: String, limit: Int = 6): AskFilmlyResult {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) {
            return AskFilmlyResult(
                query = trimmed,
                answer = "请输入想找的台词、角色、剧情主题或片名。",
                citations = emptyList()
            )
        }

        val allMedia = mediaRepository.all().associateBy { it.id }
        val scoredMap = linkedMapOf<String, MutableList<Pair<Double, Citation>>>()

        // 1. 检索字幕原句
        val transcriptHits = intelligenceStore.searchTranscriptSegments(trimmed, limit = 20)
        for (hit in transcriptHits) {
            val media = allMedia[hit.mediaId] ?: continue
            val clock = PlaybackProgress.formatClock(hit.startMs)
            scoredMap.getOrPut(media.id) { mutableListOf() }.add(
                3.0 to Citation(
                    mediaId = media.id,
                    title = media.title,
                    episodeId = hit.episodeId,
                    timestampMs = hit.startMs,
                    excerpt = "[$clock] ${hit.text}",
                    score = 3.0
                )
            )
        }

        // 2. 检索剧情分段与向量相似度
        val queryVec = LlmClientFactory.fallbackDeterministicEmbedding(trimmed).map { it.toDouble() }
        val segmentList = intelligenceStore.listContentSegments()
        val embBySegment = intelligenceStore.listEmbeddings().filter { it.segmentId != null }.associateBy { it.segmentId!! }

        for (seg in segmentList) {
            val media = allMedia[seg.mediaId] ?: continue
            val textHit = seg.summary.contains(trimmed, ignoreCase = true) ||
                seg.kind.contains(trimmed, ignoreCase = true)
            val vecSim = embBySegment[seg.id]?.let { VectorSimilarity.cosine(queryVec, it.vector) } ?: 0.0
            if (textHit || vecSim >= 0.18) {
                val score = (if (textHit) 2.2 else 0.0) + vecSim * 2.0
                val clock = PlaybackProgress.formatClock(seg.startMs)
                scoredMap.getOrPut(media.id) { mutableListOf() }.add(
                    score to Citation(
                        mediaId = media.id,
                        title = media.title,
                        episodeId = seg.episodeId,
                        timestampMs = seg.startMs,
                        excerpt = "[$clock] ${seg.summary}",
                        score = score
                    )
                )
            }
        }

        // 3. 检索片名与简介包含匹配
        val tokens = trimmed.lowercase().split(Regex("""\s+""")).filter { it.isNotBlank() }
        for (media in allMedia.values) {
            val hay = "${media.title} ${media.overview.orEmpty()} ${media.genres.joinToString(" ")}".lowercase()
            val matchCount = tokens.count { hay.contains(it) }
            val fullMatch = hay.contains(trimmed.lowercase())
            if (fullMatch || matchCount > 0) {
                val score = if (fullMatch) 2.5 else 0.9 * matchCount
                scoredMap.getOrPut(media.id) { mutableListOf() }.add(
                    score to Citation(
                        mediaId = media.id,
                        title = media.title,
                        excerpt = media.overview?.take(120) ?: "${media.year} · ${media.genres.joinToString(" / ")}",
                        score = score
                    )
                )
            }
        }

        val rankedCitations = scoredMap.values
            .map { candidates -> candidates.maxBy { it.first } }
            .sortedByDescending { it.first }
            .take(limit)
            .map { it.second }

        val matchedMediaIds = rankedCitations.map { it.mediaId }.distinct()
        val client = runCatching { llmProvider?.invoke() }.getOrNull()
        val llmAnswer = if (client != null && rankedCitations.isNotEmpty()) {
            val contextBlock = rankedCitations.joinToString("\n") { c ->
                "- 《${c.title}》${c.timestampMs?.let { "@${PlaybackProgress.formatClock(it)}" } ?: ""}: ${c.excerpt}"
            }
            runCatching {
                client.chat(
                    LlmChatRequest(
                        systemPrompt = "你是 Open Filmly 的专业影库助手。仅依据提供的检索证据用简洁中文回答，严禁编造片单或台词。",
                        messages = listOf(
                            LlmMessage("user", "用户问题：$trimmed\n\n检索到的本地线索：\n$contextBlock")
                        ),
                        maxTokens = 450,
                        temperature = 0.2
                    )
                ).text
            }.getOrNull()
        } else {
            null
        }

        val finalAnswer = llmAnswer ?: buildFallbackAnswer(trimmed, rankedCitations)
        return AskFilmlyResult(
            query = trimmed,
            answer = finalAnswer,
            citations = rankedCitations,
            matchedMediaIds = matchedMediaIds,
            usedRemoteLlm = llmAnswer != null
        )
    }

    private fun buildFallbackAnswer(query: String, citations: List<Citation>): String {
        if (citations.isEmpty()) {
            return "在当前媒体库与字幕索引中未找到与「$query」直接匹配的记录。可以先为影片建立字幕索引，或配置 AI 服务商开启语义问答。"
        }
        return buildString {
            append("共检索到 ${citations.size} 条与「$query」相关的本地线索：\n")
            citations.forEachIndexed { idx, c ->
                val ts = c.timestampMs?.let { " · ${PlaybackProgress.formatClock(it)}" } ?: ""
                append("${idx + 1}. 《${c.title}》$ts：${c.excerpt}\n")
            }
        }.trim()
    }
}

/**
 * 零剧透伴看助手（Spoiler-Free Companion）：
 * 强制以当前播放毫秒位置 `currentPositionMs` 作为时间上限拦截未来字幕与剧情分段，绝不提前剧透。
 */
class SpoilerFreeCompanionService(
    private val intelligenceStore: IntelligenceStore,
    private val llmProvider: (() -> LlmClient?)? = null
) {
    suspend fun askAtPosition(
        media: Media,
        currentPositionMs: Int,
        durationMs: Int = 0,
        question: String
    ): CompanionResponse {
        val safePosition = currentPositionMs.coerceAtLeast(0)
        val allTranscripts = intelligenceStore.listTranscriptSegments(media.id)
        val allSegments = intelligenceStore.listContentSegments(media.id)

        val watchedTranscripts = allTranscripts.filter { it.startMs <= safePosition }.takeLast(14)
        val watchedSegments = allSegments.filter { it.startMs <= safePosition }.takeLast(4)
        val filteredCount = (allTranscripts.size - watchedTranscripts.size).coerceAtLeast(0) +
            (allSegments.size - watchedSegments.size).coerceAtLeast(0)

        val clock = PlaybackProgress.formatClock(safePosition)
        val citations = watchedTranscripts.takeLast(4).map { tr ->
            Citation(
                mediaId = media.id,
                title = media.title,
                episodeId = tr.episodeId,
                timestampMs = tr.startMs,
                excerpt = tr.text,
                score = 1.0
            )
        }

        val evidenceLines = buildList {
            watchedSegments.forEach { seg ->
                add("[${PlaybackProgress.formatClock(seg.startMs)} 已播剧情] ${seg.summary}")
            }
            watchedTranscripts.takeLast(6).forEach { tr ->
                add("[${PlaybackProgress.formatClock(tr.startMs)} 台词] ${tr.text}")
            }
        }

        val client = runCatching { llmProvider?.invoke() }.getOrNull()
        val llmReply = if (client != null) {
            val evidenceText = if (evidenceLines.isEmpty()) {
                "暂无已播字幕缓存，仅允许结合公开设定或当前进度前内容谨慎提示。"
            } else {
                evidenceLines.joinToString("\n")
            }
            runCatching {
                client.chat(
                    LlmChatRequest(
                        systemPrompt = "你是严格遵守无剧透原则的观影伴侣。当前观众正看到《${media.title}》的 $clock 处。" +
                            "只能基于 $clock 及之前已发生的剧情和台词回答，严禁提及任何发生在 $clock 之后的反转、结局或角色命运！",
                        messages = listOf(
                            LlmMessage(
                                "user",
                                "已观看范围内的剧情与台词：\n$evidenceText\n\n观众提问：$question"
                            )
                        ),
                        maxTokens = 380,
                        temperature = 0.2
                    )
                ).text
            }.getOrNull()
        } else {
            null
        }

        val finalAnswer = llmReply ?: buildLocalSafeAnswer(media, clock, watchedTranscripts, watchedSegments)
        val fraction = if (durationMs > 0) safePosition.toDouble() / durationMs.toDouble() else 0.0

        return CompanionResponse(
            mediaId = media.id,
            question = question,
            answer = finalAnswer,
            spoilerSafe = true,
            maxSafeProgressFraction = fraction.coerceIn(0.0, 1.0),
            citations = citations,
            filteredSegmentCount = filteredCount
        )
    }

    private fun buildLocalSafeAnswer(
        media: Media,
        clock: String,
        transcripts: List<com.openfilmly.core.models.TranscriptSegment>,
        segments: List<com.openfilmly.core.models.ContentSegment>
    ): String {
        if (transcripts.isEmpty() && segments.isEmpty()) {
            return "已锁定无剧透保护边界（当前进度 $clock）。《${media.title}》尚未载入该时间点前的字幕索引，建议先生成字幕索引或开启在线 AI 服务商后继续提问。"
        }
        val latest = transcripts.takeLast(3).joinToString(" / ") { "[${PlaybackProgress.formatClock(it.startMs)}] ${it.text}" }
        val segSummary = segments.lastOrNull()?.summary.orEmpty()
        return buildString {
            append("【无剧透模式 · 截至 $clock】\n")
            if (segSummary.isNotBlank()) {
                append("截至目前的关键脉络：$segSummary\n")
            }
            if (latest.isNotBlank()) {
                append("邻近台词参考：$latest\n")
            }
            append("（已屏蔽 $clock 之后的所有台词与剧情片段，可放心继续观看。）")
        }.trim()
    }
}
