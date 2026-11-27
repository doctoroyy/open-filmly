package com.openfilmly.core.agent

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.intelligence.AgentPlaybackHeuristics
import com.openfilmly.core.intelligence.LibraryHealthCategory
import com.openfilmly.core.intelligence.LibraryHealthEvidence
import com.openfilmly.core.intelligence.LibraryHealthInspector
import com.openfilmly.core.intelligence.LibraryQuickSearchService
import com.openfilmly.core.intelligence.WatchMemorySummarizer
import com.openfilmly.core.media.LibraryEpisodeStats
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.models.AgentResultItem
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonObject
import kotlin.math.roundToInt

/** 单个正交工具的执行结果（对应 Flutter `AgentToolExecutionResult`）。 */
data class AgentToolOutcome(
    val success: Boolean,
    val summary: String,
    val output: JsonObject = AgentJson.emptyObject,
    val resultItems: List<AgentResultItem> = emptyList(),
    val plan: AgentPlan? = null,
)

/** 自描述的原子工具定义，直接导出为 LLM Function Calling Schema。 */
data class AgentToolDefinition(
    val name: String,
    val displayName: String,
    val description: String,
    val parametersSchema: JsonObject,
    val isWriteProposal: Boolean,
) {
    val modelDeclaration: AgentModelToolDeclaration
        get() = AgentModelToolDeclaration(name = name, description = description, parametersJsonSchema = parametersSchema)
}

/**
 * Filmly Agent 正交工具注册表（7 只读工具 + 3 写操作提案工具），移植自 Flutter `AgentToolRegistry` v2。
 * 复用底层媒体库与智能服务，绝不静默修改磁盘或数据库。
 */
class AgentToolbox(
    appDatabase: AppDatabase,
    val progressRepository: PlaybackProgressRepository,
    val intelligenceStore: IntelligenceStore,
    val planService: AgentPlanService,
) {
    val mediaRepository = MediaRepository(appDatabase)
    private val episodeStats = LibraryEpisodeStats(appDatabase)
    private val quickSearch = LibraryQuickSearchService(mediaRepository, intelligenceStore)

    val modelToolDeclarations: List<AgentModelToolDeclaration>
        get() = definitions.map { it.modelDeclaration }

    // MARK: 调度

    suspend fun invoke(name: String, arguments: JsonObject): AgentToolOutcome {
        val tool = find(name) ?: return AgentToolOutcome(
            success = false,
            summary = "未找到工具：$name",
            output = AgentJson.obj("error" to "unknown_tool", "tool" to name),
        )
        return try {
            when (name) {
                "search_library" -> searchLibrary(arguments)
                "get_media_detail" -> getMediaDetail(arguments)
                "library_overview" -> libraryOverview(arguments)
                "get_watch_memory" -> getWatchMemory()
                "recommend_media" -> recommendMedia(arguments)
                "search_dialogue" -> searchDialogue(arguments)
                "list_collections" -> listCollections()
                "propose_smart_collection" -> proposeSmartCollection(arguments)
                "propose_fix_metadata" -> proposeFixMetadata(arguments)
                else -> proposeLibraryMaintenance(arguments)
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            val detail = AgentPlanService.describe(error)
            AgentToolOutcome(
                success = false,
                summary = "${tool.displayName}失败：$detail",
                output = AgentJson.obj("error" to detail),
            )
        }
    }

    // MARK: 取数辅助

    private suspend fun rawMedia(): List<Media> = mediaRepository.fetchAllRaw()

    /** 同一 TMDB 剧集的多来源行合并为一张卡片（与首页 / 海报墙同口径）。 */
    private suspend fun deduplicated(raw: List<Media>): List<Media> {
        val counts = runCatching { episodeStats.distinctEpisodeCounts() }.getOrDefault(emptyMap())
        return MediaLibraryBrowser.deduplicateShows(raw, counts)
    }

    // MARK: 1. 检索媒体库

    private suspend fun searchLibrary(args: JsonObject): AgentToolOutcome {
        val query = trimmed(args["query"]).ifEmpty { trimmed(args["searchTerm"]) }
        val genre = trimmed(args["genre"])
        val minYear = args["minYear"].agentInt
        val maxYear = args["maxYear"].agentInt
        val minRating = args["minRating"].agentDouble
        val unwatchedOnly = args["unwatchedOnly"].agentBool == true
        val sortBy = trimmed(args["sortBy"]).ifEmpty { "relevance" }
        val limit = (args["limit"].agentInt ?: 12).coerceIn(1, 30)

        val raw = rawMedia()
        var candidates: List<Media>
        if (sortBy == "recent" && query.isEmpty() && genre.isEmpty() &&
            minYear == null && maxYear == null && minRating == null
        ) {
            candidates = MediaLibraryBrowser.recentlyAdded(deduplicated(raw), limit = limit * 2)
        } else {
            fun advanced(searchTerm: String, genres: List<String>): List<Media> =
                MediaLibraryBrowser.browse(raw, searchTerm = searchTerm, genreTerms = genres).filter { media ->
                    if (minYear != null) {
                        val year = media.year.toIntOrNull()
                        if (year == null || year < minYear) return@filter false
                    }
                    if (maxYear != null) {
                        val year = media.year.toIntOrNull()
                        if (year == null || year > maxYear) return@filter false
                    }
                    if (minRating != null) {
                        val value = media.rating?.toDoubleOrNull()
                        if (value == null || value < minRating) return@filter false
                    }
                    true
                }
            candidates = advanced(query, if (genre.isEmpty()) emptyList() else listOf(genre))
            if (candidates.isEmpty() && query.isNotEmpty() && genre.isEmpty()) {
                // 关键词未直接命中标题时，回退到类型匹配
                candidates = MediaLibraryBrowser.browse(raw, genreTerms = listOf(query))
            }
        }

        if (sortBy == "rating") {
            candidates = candidates.sortedByDescending { rating(it) }
        }

        val progressByMedia = progressRepository.getAll()
        val matched = ArrayList<Map<String, Any?>>()
        val resultItems = ArrayList<AgentResultItem>()
        for (media in candidates) {
            if (matched.size >= limit) break
            val hasWatched = (progressByMedia[media.id]?.positionMs ?: 0) > 0
            if (unwatchedOnly && hasWatched) continue
            matched += mapOf(
                "id" to media.id,
                "title" to media.title,
                "year" to media.year,
                "type" to media.type.rawValue,
                "rating" to media.rating.orEmpty(),
                "genres" to media.genres,
                "hasWatched" to hasWatched,
            )
            resultItems += resultItem(media, hasWatched)
        }

        val summary = if (matched.isEmpty()) {
            if (query.isEmpty()) "媒体库中未找到符合条件的影片" else "未找到与“$query”相关的影片"
        } else {
            "找到 ${matched.size} 部影片"
        }
        return AgentToolOutcome(
            success = true,
            summary = summary,
            output = AgentJson.obj("count" to matched.size, "items" to matched),
            resultItems = resultItems,
        )
    }

    // MARK: 2. 影片详情与技术规格

    private suspend fun getMediaDetail(args: JsonObject): AgentToolOutcome {
        val mediaId = trimmed(args["mediaId"])
        val query = trimmed(args["query"])
        val checkPlayback = args["checkPlayback"].agentBool == true

        var media: Media? = null
        if (mediaId.isNotEmpty()) media = mediaRepository.findById(mediaId)
        if (media == null && query.isNotEmpty()) {
            media = MediaLibraryBrowser.browse(
                deduplicated(rawMedia()),
                searchTerm = query,
                sort = MediaSort.RECENTLY_ADDED,
                limit = 5,
            ).firstOrNull()
        }
        if (media == null) {
            return AgentToolOutcome(
                success = false,
                summary = "未在媒体库中找到对应影片",
                output = AgentJson.obj("error" to "not_found", "query" to query),
            )
        }

        val progress = progressRepository.get(media.id)
        val payload = LinkedHashMap<String, Any?>()
        payload["id"] = media.id
        payload["title"] = media.title
        payload["year"] = media.year
        payload["type"] = media.type.rawValue
        payload["rating"] = media.rating.orEmpty()
        payload["genres"] = media.genres
        payload["overview"] = media.overview.orEmpty()
        payload["isFavorite"] = media.isFavorite
        if (progress != null) {
            payload["progressLabel"] = progress.progressLabel
            payload["progressPercent"] = (progress.fractionWatched * 100).roundToInt()
        }

        var summary = "已读取《${media.title}》详情"
        if (checkPlayback) {
            // 原生端没有 ffprobe：依据容器 / 文件名编码标识做启发式判断，并明确标注依据。
            val profile = AgentPlaybackHeuristics.analyze(media)
            val targetLabel = "Android"
            val notes = ArrayList<String>()
            if (profile.compatibilityLevel != "direct_play") profile.notes?.let { notes += it }
            if (profile.isHdr) notes += "${profile.hdrFormat ?: "HDR"} 片源在非 HDR 屏幕上可能发灰，需要色调映射"
            payload["technical"] = mapOf(
                "status" to "heuristic",
                "basis" to "文件名与容器启发式判断（未读取真实码流）",
                "container" to profile.container,
                "videoCodec" to profile.videoCodec,
                "audioCodec" to profile.audioCodec,
                "resolution" to profile.resolutionLabel,
                "isHdr" to profile.isHdr,
            )
            payload["playbackDiagnosis"] = mapOf(
                "targetLabel" to targetLabel,
                "attentionCount" to notes.size,
                "compatibilityLevel" to profile.compatibilityLevel,
                "notes" to notes,
            )
            summary = "已完成《${media.title}》技术画像与 $targetLabel 播放诊断（${notes.size} 条提示）"
        }

        val hasWatched = (progress?.positionMs ?: 0) > 0
        return AgentToolOutcome(
            success = true,
            summary = summary,
            output = AgentJson.wrap(payload) as JsonObject,
            resultItems = listOf(
                resultItem(media, hasWatched, subtitleOverride = progress?.let { "进度 ${it.progressLabel}" })
            ),
        )
    }

    // MARK: 3. 媒体库体检与统计

    private suspend fun libraryOverview(args: JsonObject): AgentToolOutcome {
        val scope = trimmed(args["scope"]).ifEmpty { "health" }
        val all = rawMedia()
        val counts = MediaLibraryBrowser.countByType(deduplicated(all))
        val movieCount = counts[MediaType.MOVIE] ?: 0
        val tvCount = counts[MediaType.TV] ?: 0
        val favoriteCount = all.count { it.isFavorite }
        val progressByMedia = progressRepository.getAll()
        val watchedCount = all.count { (progressByMedia[it.id]?.positionMs ?: 0) > 0 }
        val mediaById = HashMap<String, Media>()
        for (item in all) mediaById.getOrPut(item.id) { item }

        val stats = mapOf(
            "totalCount" to all.size,
            "movieCount" to movieCount,
            "tvCount" to tvCount,
            "favoriteCount" to favoriteCount,
            "watchedCount" to watchedCount,
            "unwatchedCount" to (all.size - watchedCount).coerceIn(0, all.size),
        )

        if (scope == "stats") {
            return AgentToolOutcome(
                success = true,
                summary = "媒体库共 ${all.size} 项（电影 $movieCount · 剧集 $tvCount）",
                output = AgentJson.obj("scope" to "stats", "stats" to stats),
            )
        }

        val report = LibraryHealthInspector(mediaRepository, intelligenceStore).inspect()
        val filtered = when (scope) {
            "duplicates" -> report.findings.filter { it.category == LibraryHealthCategory.DUPLICATES }
            "lowQuality" -> report.findings.filter { it.category == LibraryHealthCategory.QUALITY }
            "subtitles" -> report.findings.filter { it.category == LibraryHealthCategory.SUBTITLES }
            else -> report.featuredFindings
        }

        val seenIds = HashSet<String>()
        val resultItems = ArrayList<AgentResultItem>()
        for (finding in filtered.take(12)) {
            if (!seenIds.add(finding.mediaId)) continue
            resultItems += agentResultItem(
                action = AgentResultItemAction.OPEN_MEDIA,
                mediaId = finding.mediaId,
                title = finding.title,
                subtitle = finding.detail,
                category = finding.category.label,
                evidence = when (finding.evidence) {
                    LibraryHealthEvidence.CONFIRMED -> AgentResultItemEvidence.CONFIRMED
                    LibraryHealthEvidence.CANDIDATE -> AgentResultItemEvidence.CANDIDATE
                    LibraryHealthEvidence.UNAVAILABLE -> AgentResultItemEvidence.UNAVAILABLE
                },
                posterPath = mediaById[finding.mediaId]?.posterPath,
            )
        }

        val output = LinkedHashMap(report.toPayload())
        output["scope"] = scope
        output["stats"] = stats
        return AgentToolOutcome(
            success = true,
            summary = "体检 ${report.totalChecked} 项：确定问题 ${report.confirmedIssueCount} · 候选 ${report.candidateCount}",
            output = AgentJson.wrap(output) as JsonObject,
            resultItems = resultItems,
        )
    }

    // MARK: 4. 观看记忆

    private suspend fun getWatchMemory(): AgentToolOutcome {
        val continueList = progressRepository.listContinueWatching(mediaRepository, limit = 8)
        val resultItems = ArrayList<AgentResultItem>()
        val continuePayload = ArrayList<Map<String, Any?>>()
        for (entry in continueList) {
            continuePayload += mapOf(
                "id" to entry.media.id,
                "title" to entry.media.title,
                "progressLabel" to entry.progress.progressLabel,
                "progressPercent" to (entry.progress.fractionWatched * 100).roundToInt(),
            )
            resultItems += agentResultItem(
                action = AgentResultItemAction.PLAY_AT,
                mediaId = entry.media.id,
                title = entry.media.title,
                subtitle = "继续播放 · ${entry.progress.progressLabel}",
                category = "继续观看",
                posterPath = entry.media.posterPath,
                startMs = entry.progress.positionMs,
            )
        }

        val memory = WatchMemorySummarizer.summarize(mediaRepository, intelligenceStore)
        var topGenres = memory.topics.take(5).map { it.name }
        val memoryPayload = mapOf(
            "totalEvents" to memory.totalEvents,
            "watchedAssets" to memory.watchedAssets,
            "completedAssets" to memory.completedAssets,
            "repeatAssets" to memory.repeatAssets,
            "topGenres" to topGenres,
            "recent" to memory.recent.take(8).map { item ->
                mapOf(
                    "title" to item.title,
                    "kind" to item.kind.rawValue,
                    "occurredAt" to FilmlyDateCoding.stringFromEpochMs(item.occurredAtEpochMs),
                )
            },
        )

        if (topGenres.isEmpty()) {
            val genreCounts = LinkedHashMap<String, Int>()
            for (item in rawMedia()) {
                for (genre in item.genres) {
                    val key = genre.trim()
                    if (key.isEmpty()) continue
                    genreCounts[key] = (genreCounts[key] ?: 0) + 1
                }
            }
            topGenres = genreCounts.entries.sortedByDescending { it.value }.take(5).map { it.key }
        }

        val summaryText = if (continuePayload.isNotEmpty()) {
            "读取到 ${continuePayload.size} 部继续观看记录，常看类型：" +
                if (topGenres.isEmpty()) "暂无" else topGenres.take(3).joinToString("、")
        } else {
            "已读取观看记忆（累计观看 ${memory.watchedAssets} 部，看完 ${memory.completedAssets} 部）"
        }

        return AgentToolOutcome(
            success = true,
            summary = summaryText,
            output = AgentJson.obj(
                "continueWatchingCount" to continuePayload.size,
                "continueWatching" to continuePayload,
                "topGenres" to topGenres,
                "memory" to memoryPayload,
            ),
            resultItems = resultItems,
        )
    }

    // MARK: 5. 观影推荐

    private data class ScoredPick(val media: Media, val score: Double, val watched: Boolean, val reason: String)

    private suspend fun recommendMedia(args: JsonObject): AgentToolOutcome {
        val preference = trimmed(args["preference"])
        val limit = (args["limit"].agentInt ?: 6).coerceIn(1, 12)

        val memory = WatchMemorySummarizer.summarize(mediaRepository, intelligenceStore)
        val favoriteGenres = memory.topics.take(4).map { it.name }.toSet()
        val all = deduplicated(rawMedia())
        val progressByMedia = progressRepository.getAll()
        val lowerPreference = preference.lowercase()

        val scored = ArrayList<ScoredPick>()
        for (media in all) {
            val progress = progressByMedia[media.id]
            val watched = (progress?.positionMs ?: 0) > 0
            if (progress != null && progress.fractionWatched >= 0.9) continue

            var score = rating(media)
            val reasons = ArrayList<String>()
            if (preference.isNotEmpty()) {
                val matches = media.title.lowercase().contains(lowerPreference) ||
                    media.genres.any { it.lowercase().contains(lowerPreference) } ||
                    media.overview.orEmpty().lowercase().contains(lowerPreference)
                if (matches) {
                    score += 6.0
                    reasons += "贴合“$preference”"
                }
            }
            media.genres.firstOrNull { it in favoriteGenres }?.let { favoriteGenre ->
                score += 3.0
                reasons += "常看类型 $favoriteGenre"
            }
            if (!watched) {
                score += 1.5
                reasons += "尚未观看"
            } else {
                reasons += "可继续观看"
            }
            if (media.isFavorite) score += 1.0
            scored += ScoredPick(media, score, watched, reasons.take(2).joinToString(" · "))
        }

        val picks = scored.sortedByDescending { it.score }.take(limit)
        val items = picks.map { entry ->
            val parts = ArrayList<String>()
            if (entry.media.year.isNotEmpty()) parts += entry.media.year
            entry.media.rating?.takeIf { it.isNotEmpty() }?.let { parts += "★ $it" }
            if (entry.reason.isNotEmpty()) parts += entry.reason
            resultItem(entry.media, entry.watched, subtitleOverride = parts.joinToString(" · "))
        }

        return AgentToolOutcome(
            success = true,
            summary = if (picks.isEmpty()) "当前媒体库暂无可推荐的未看影片" else "为你挑选了 ${picks.size} 部推荐影片",
            output = AgentJson.obj(
                "count" to picks.size,
                "preference" to preference,
                "recommendations" to picks.map { entry ->
                    mapOf(
                        "id" to entry.media.id,
                        "title" to entry.media.title,
                        "year" to entry.media.year,
                        "rating" to entry.media.rating.orEmpty(),
                        "genres" to entry.media.genres,
                        "reason" to entry.reason,
                    )
                },
            ),
            resultItems = items,
        )
    }

    // MARK: 6. 对白与场景检索

    private suspend fun searchDialogue(args: JsonObject): AgentToolOutcome {
        val query = trimmed(args["query"])
        val limit = (args["limit"].agentInt ?: 10).coerceIn(1, 20)
        if (query.isEmpty()) {
            return AgentToolOutcome(
                success = false,
                summary = "请提供要检索的台词或场景描述",
                output = AgentJson.obj("error" to "empty_query"),
            )
        }

        // 与 Flutter `SemanticSearchService.search(query, limit)` 同口径：片名命中 + 对白 + 场景 + 语义近似。
        val mediaMatches = MediaLibraryBrowser.browse(
            deduplicated(rawMedia()),
            searchTerm = query,
            sort = MediaSort.RECENTLY_ADDED,
            limit = limit,
        )
        quickSearch.resetSession()
        val hits = quickSearch.search(query, mediaMatches = mediaMatches, limit = limit)

        val resultItems = ArrayList<AgentResultItem>()
        val scenes = ArrayList<Map<String, Any?>>()
        val posterCache = HashMap<String, String?>()
        for (hit in hits) {
            val mediaId = hit.mediaId.orEmpty()
            scenes += mapOf(
                "mediaId" to mediaId,
                "title" to hit.title,
                "snippet" to hit.snippet,
                "reason" to hit.reason,
                "startMs" to hit.startMs,
                "endMs" to hit.endMs,
            )
            if (mediaId.isEmpty()) continue
            val posterPath = if (posterCache.containsKey(mediaId)) {
                posterCache[mediaId]
            } else {
                mediaRepository.findById(mediaId)?.posterPath.also { posterCache[mediaId] = it }
            }
            val isScene = hit.startMs != null
            resultItems += agentResultItem(
                action = if (isScene) AgentResultItemAction.PLAY_AT else AgentResultItemAction.OPEN_MEDIA,
                mediaId = mediaId,
                title = hit.title,
                subtitle = hit.snippet.ifEmpty { hit.reason },
                category = if (isScene) "对白场景" else "匹配影片",
                posterPath = posterPath,
                startMs = hit.startMs,
                endMs = hit.endMs,
            )
        }

        return AgentToolOutcome(
            success = true,
            summary = if (hits.isEmpty()) "未匹配到“$query”相关对白或场景" else "匹配到 ${hits.size} 条对白/场景记录",
            output = AgentJson.obj("count" to scenes.size, "scenes" to scenes),
            resultItems = resultItems,
        )
    }

    // MARK: 7. 智能合集

    private suspend fun listCollections(): AgentToolOutcome {
        val list = planService.collections.fetchAll()
        val resultItems = ArrayList<AgentResultItem>()
        val seenIds = HashSet<String>()
        for (collection in list) {
            for (mediaId in collection.mediaIds.take(4)) {
                if (!seenIds.add(mediaId)) continue
                val media = mediaRepository.findById(mediaId) ?: continue
                resultItems += resultItem(media, hasWatched = false, categoryOverride = collection.name)
            }
        }
        return AgentToolOutcome(
            success = true,
            summary = if (list.isEmpty()) "暂无已创建的智能合集" else "共有 ${list.size} 个智能合集",
            output = AgentJson.obj(
                "count" to list.size,
                "collections" to list.map { item ->
                    mapOf(
                        "id" to item.id,
                        "name" to item.name,
                        "query" to item.query,
                        "itemCount" to item.mediaIds.size,
                    )
                },
            ),
            resultItems = resultItems.take(12),
        )
    }

    // MARK: 8–10. 写操作提案

    private suspend fun proposeSmartCollection(args: JsonObject): AgentToolOutcome {
        val collectionName = trimmed(args["collectionName"])
        val query = if (args["query"] == null) collectionName else trimmed(args["query"])
        val plan = planService.plan(
            AgentPlanOperation.SMART_COLLECTION,
            query = query,
            collectionName = collectionName.ifEmpty { null },
        )
        return AgentToolOutcome(
            success = true,
            summary = "已生成「${plan.title}」审批计划（${plan.preview.size} 项）",
            output = proposalOutput(plan),
            plan = plan,
        )
    }

    private suspend fun proposeFixMetadata(args: JsonObject): AgentToolOutcome {
        val plan = planService.plan(AgentPlanOperation.REMATCH_METADATA, query = trimmed(args["query"]))
        return AgentToolOutcome(
            success = true,
            summary = "已生成元数据修正审批计划（${plan.preview.size} 项）",
            output = proposalOutput(plan),
            plan = plan,
        )
    }

    private suspend fun proposeLibraryMaintenance(args: JsonObject): AgentToolOutcome {
        val operation = when (trimmed(args["action"]).lowercase()) {
            "subtitles" -> AgentPlanOperation.BATCH_SUBTITLES
            "reindex" -> AgentPlanOperation.REBUILD_INTELLIGENCE_INDEX
            else -> AgentPlanOperation.NAMING_DRY_RUN
        }
        val plan = planService.plan(operation, query = trimmed(args["query"]))
        return AgentToolOutcome(
            success = true,
            summary = "已生成「${plan.title}」审批计划（${plan.preview.size} 项）",
            output = proposalOutput(plan),
            plan = plan,
        )
    }

    companion object {
        private fun schema(
            properties: Map<String, Any?> = emptyMap(),
            required: List<String> = emptyList(),
        ): JsonObject {
            val schema = LinkedHashMap<String, Any?>()
            schema["type"] = "object"
            schema["properties"] = properties
            if (required.isNotEmpty()) schema["required"] = required
            return AgentJson.wrap(schema) as JsonObject
        }

        private fun property(
            type: String,
            description: String,
            enumValues: List<String> = emptyList(),
        ): Map<String, Any?> {
            val fields = LinkedHashMap<String, Any?>()
            fields["type"] = type
            fields["description"] = description
            if (enumValues.isNotEmpty()) fields["enum"] = enumValues
            return fields
        }

        val definitions: List<AgentToolDefinition> = listOf(
            AgentToolDefinition(
                name = "search_library",
                displayName = "检索媒体库",
                description = "按关键词、类型、年份区间、最低评分或未观看状态在本地/网络媒体库中检索影片与剧集",
                parametersSchema = schema(
                    linkedMapOf(
                        "query" to property("string", "片名或关键词"),
                        "genre" to property("string", "类型风格，如 科幻、悬疑、动作、动画"),
                        "minYear" to property("integer", "最早上映年份"),
                        "maxYear" to property("integer", "最晚上映年份"),
                        "minRating" to property("number", "最低评分（1-10）"),
                        "unwatchedOnly" to property("boolean", "仅返回未观看内容"),
                        "sortBy" to property(
                            "string",
                            "排序方式：relevance / recent / rating",
                            enumValues = listOf("relevance", "recent", "rating"),
                        ),
                        "limit" to property("integer", "最多返回条目数，默认 12"),
                    )
                ),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "get_media_detail",
                displayName = "查看影片详情",
                description = "查询指定影片或剧集的元数据详情、观看进度，并可选诊断编码与播放兼容性",
                parametersSchema = schema(
                    linkedMapOf(
                        "mediaId" to property("string", "影片 ID（可选）"),
                        "query" to property("string", "影片或剧集标题"),
                        "checkPlayback" to property("boolean", "是否检查技术规格与播放兼容性"),
                        "targetPlatform" to property(
                            "string",
                            "播放端平台，默认 ios",
                            enumValues = listOf("ios", "macos", "windows", "android"),
                        ),
                        "symptom" to property(
                            "string",
                            "可选播放症状（卡顿/发灰/无声/字幕渲染）",
                            enumValues = listOf("stutter", "washedOut", "noAudio", "subtitleRendering"),
                        ),
                    )
                ),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "library_overview",
                displayName = "媒体库体检与统计",
                description = "只读统计影视库数量并执行健康度体检，排查缺失元数据、重复候选、缺字幕与低画质问题",
                parametersSchema = schema(
                    linkedMapOf(
                        "scope" to property(
                            "string",
                            "检查范围，默认 health",
                            enumValues = listOf("health", "stats", "duplicates", "lowQuality", "subtitles"),
                        ),
                    )
                ),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "get_watch_memory",
                displayName = "读取观看记忆",
                description = "读取用户最近观看历史、继续播放进度、常看类型偏好与重看统计",
                parametersSchema = schema(),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "recommend_media",
                displayName = "生成观影推荐",
                description = "结合用户的观看偏好、评分与未观看状态，从本地媒体库中挑选推荐片单",
                parametersSchema = schema(
                    linkedMapOf(
                        "preference" to property("string", "可选偏好关键词，如 科幻、轻松、悬疑、高分"),
                        "limit" to property("integer", "推荐数量，默认 6"),
                    )
                ),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "search_dialogue",
                displayName = "检索对白与场景",
                description = "在本地已索引的字幕对白与场景片段中搜索台词或情节，返回可跳转时间点",
                parametersSchema = schema(
                    linkedMapOf(
                        "query" to property("string", "台词、人物、场景或主题描述"),
                        "limit" to property("integer", "最多返回结果数，默认 10"),
                    ),
                    required = listOf("query"),
                ),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "list_collections",
                displayName = "查看智能合集",
                description = "列出当前已创建的智能影视合集及其包含的影片条目",
                parametersSchema = schema(),
                isWriteProposal = false,
            ),
            AgentToolDefinition(
                name = "propose_smart_collection",
                displayName = "生成智能合集方案",
                description = "根据主题或筛选词生成可审批的智能合集创建计划，等待用户确认后再落库",
                parametersSchema = schema(
                    linkedMapOf(
                        "collectionName" to property("string", "合集名称"),
                        "query" to property("string", "合集筛选关键词"),
                    ),
                    required = listOf("collectionName"),
                ),
                isWriteProposal = true,
            ),
            AgentToolDefinition(
                name = "propose_fix_metadata",
                displayName = "生成元数据修复方案",
                description = "为指定影片或剧集生成可审批的 TMDB 元数据重新匹配计划，绝不静默覆盖",
                parametersSchema = schema(
                    linkedMapOf("query" to property("string", "要重新匹配的影片或剧集标题")),
                    required = listOf("query"),
                ),
                isWriteProposal = true,
            ),
            AgentToolDefinition(
                name = "propose_library_maintenance",
                displayName = "生成媒体库维护方案",
                description = "生成可审批的媒体库维护计划：naming（文件名规范化 dry-run）、subtitles（批量补字幕）、reindex（重建 AI 索引）",
                parametersSchema = schema(
                    linkedMapOf(
                        "action" to property(
                            "string",
                            "维护动作类型",
                            enumValues = listOf("naming", "subtitles", "reindex"),
                        ),
                        "query" to property("string", "可选标题或筛选词，缩小影响范围"),
                    ),
                    required = listOf("action"),
                ),
                isWriteProposal = true,
            ),
        )

        fun find(name: String): AgentToolDefinition? = definitions.firstOrNull { it.name == name }

        /** 工具的中文显示名：优先注册表，其次兼容旧版工具名（对应 Flutter `friendlyToolName`）。 */
        fun displayName(toolName: String): String {
            val raw = toolName.trim()
            find(raw)?.let { return it.displayName }
            return when (raw) {
                "get_library_overview", "library_audit", "audit_library" -> "媒体库体检"
                "media_search" -> "检索影视库"
                "find_duplicates" -> "排查重复媒体"
                "list_unwatched" -> "筛选未看影片"
                "naming_dry_run", "propose_rename", "metadata_cleanup_preview" -> "命名规范预检"
                "check_compatibility" -> "播放兼容性巡检"
                "build_smart_collection", "smart_collections" -> "规划智能合集"
                "index_library" -> "重建 AI 索引"
                "refresh_memory", "memory_recall" -> "读取观看记忆"
                else -> raw.replace("_", " ")
            }
        }

        private fun trimmed(value: kotlinx.serialization.json.JsonElement?): String =
            value.agentString?.trim().orEmpty()

        private fun rating(media: Media): Double = media.rating?.trim()?.toDoubleOrNull() ?: 0.0

        private fun resultItem(
            media: Media,
            hasWatched: Boolean,
            subtitleOverride: String? = null,
            categoryOverride: String? = null,
        ): AgentResultItem {
            val parts = ArrayList<String>()
            if (media.year.isNotEmpty()) parts += media.year
            media.rating?.takeIf { it.isNotEmpty() }?.let { parts += "★ $it" }
            if (media.genres.isNotEmpty()) parts += media.genres.take(2).joinToString("/")
            if (hasWatched) parts += "已看"
            return agentResultItem(
                action = AgentResultItemAction.OPEN_MEDIA,
                mediaId = media.id,
                title = media.title,
                subtitle = subtitleOverride ?: parts.joinToString(" · "),
                category = categoryOverride ?: if (media.type == MediaType.TV) "剧集" else "电影",
                posterPath = media.posterPath,
            )
        }

        private fun proposalOutput(plan: AgentPlan): JsonObject = AgentJson.obj(
            "planId" to plan.id,
            "operation" to plan.operation.rawValue,
            "itemCount" to plan.preview.size,
            "requiresApproval" to true,
        )
    }
}
