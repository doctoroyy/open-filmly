package com.openfilmly.core.agent

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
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
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.playback.PlayerEpisodeSelection
import com.openfilmly.core.playback.PlayerFormatting
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonObject
import java.net.URI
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
    val isConcurrencySafe: Boolean = false,
) {
    val modelDeclaration: AgentModelToolDeclaration
        get() = AgentModelToolDeclaration(name = name, description = description, parametersJsonSchema = parametersSchema)
}

/**
 * Filmly Agent 正交工具注册表（只读检索/体检 + 持久化记忆 + 播放/收藏动作 + 写操作审批提案）。
 * 复用底层媒体库与智能服务，绝不静默修改磁盘或数据库。
 */
class AgentToolbox(
    appDatabase: AppDatabase,
    val progressRepository: PlaybackProgressRepository,
    val intelligenceStore: IntelligenceStore,
    val planService: AgentPlanService,
    val episodeRepository: EpisodeRepository? = null,
    private val configProvider: (() -> AppConfig)? = null,
    val memoryStore: AgentMemoryStore = AgentMemoryStore(intelligenceStore.database),
) {
    val mediaRepository = MediaRepository(appDatabase)
    internal val learning = AgentTasteLearning(intelligenceStore.database)

    internal suspend fun learnedTaste(): AgentLearnedTaste {
        if (learning.revision() == null) return AgentLearnedTaste(emptyMap(), null)
        return AgentLearnedTaste(learning.scores(), AgentViewingProfile.load(mediaRepository, progressRepository), learning.scenes())
    }

    private val episodeStats = LibraryEpisodeStats(appDatabase)
    private val quickSearch = LibraryQuickSearchService(mediaRepository, intelligenceStore)

    val modelToolDeclarations: List<AgentModelToolDeclaration>
        get() = definitions.map {
            if (it.name != "remember_preference") it.modelDeclaration else AgentModelToolDeclaration(
                name = it.name, description = "只读查看长期观影偏好。修改由用户在客户端直接发起。",
                parametersJsonSchema = schema(
                    mapOf("action" to property("string", "查看已保存的偏好", enumValues = listOf("list"))),
                    required = listOf("action"),
                ),
            )
        }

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
                "recall_conversations" -> AgentConversationRecall.search(intelligenceStore.database, mediaRepository, arguments)
                "recommend_media" -> recommendMedia(arguments)
                "search_dialogue" -> searchDialogue(arguments)
                "list_collections" -> listCollections()
                "remember_preference" -> rememberPreference(arguments)
                "play_media" -> playMedia(arguments)
                "toggle_favorite" -> toggleFavorite(arguments)
                "list_sources" -> listSources()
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

    /** 搜索与推荐先按真实元数据和进度筛选，再排序、截断。简介中提到某类型并不等于属于该类型。 */
    private suspend fun discoveryCandidates(args: JsonObject, started: Set<String>): List<Media> {
        val scope = args["mediaIds"]?.agentStringList?.toSet()
        val genre = trimmed(args["genre"])
        val excluded = trimmed(args["excludeGenre"])
        val type = parseMediaTypeFilter(trimmed(args["mediaType"]))
        val favoritesOnly = args["favoritesOnly"].agentBool == true
        val source = trimmed(args["sourceKind"]).lowercase()
        val minYear = args["minYear"].agentInt
        val maxYear = args["maxYear"].agentInt
        val minRating = args["minRating"].agentDouble
        val unwatched = args["unwatchedOnly"].agentBool == true
        val raw = rawMedia()
        val startedShows = raw.filter { it.type == MediaType.TV && it.id in started }.mapNotNull { it.tmdbId }.toSet()
        return deduplicated(raw).filter { media ->
            if (scope != null && media.id !in scope) return@filter false
            if (type != null && media.type != type) return@filter false
            if (genre.isNotEmpty() && media.genres.none { it.contains(genre, ignoreCase = true) }) return@filter false
            if (excluded.isNotEmpty() && media.genres.any { it.contains(excluded, ignoreCase = true) }) return@filter false
            if (favoritesOnly && !media.isFavorite) return@filter false
            if (source.isNotEmpty() && detectSourceKind(media) != source) return@filter false
            if (minYear != null && (media.year.toIntOrNull() ?: Int.MIN_VALUE) < minYear) return@filter false
            if (maxYear != null && (media.year.toIntOrNull() ?: Int.MAX_VALUE) > maxYear) return@filter false
            if (minRating != null && !(rating(media) >= minRating)) return@filter false
            if (unwatched && media.id in started) return@filter false
            if (unwatched && media.type == MediaType.TV && media.tmdbId in startedShows) return@filter false
            true
        }
    }

    private suspend fun searchLibrary(args: JsonObject): AgentToolOutcome {
        val query = trimmed(args["query"]).ifEmpty { trimmed(args["searchTerm"]) }
        val sort = when (trimmed(args["sortBy"])) {
            "recent" -> MediaSort.RECENTLY_ADDED
            "rating" -> MediaSort.RATING
            else -> MediaSort.TITLE
        }
        val limit = (args["limit"].agentInt ?: 12).coerceIn(1, if ("mediaIds" in args) 50 else 30)
        val progressByMedia = progressRepository.getAll()
        val started = progressRepository.startedMediaIds(progressByMedia)
        val eligible = discoveryCandidates(args, started)
        // Without a search term, "relevance" otherwise falls back to alphabetical
        // order. Rank the eligible pool before cutting it down to the tool budget.
        val relevance = query.isEmpty() && "mediaIds" !in args && trimmed(args["sortBy"]) in setOf("", "relevance")
        val entries = if (relevance) memoryStore.listAll(200) else emptyList()
        val learned = if (relevance) learnedTaste() else null
        val personalized = entries.isNotEmpty() || !learned?.summary().isNullOrEmpty()
        val pool = MediaLibraryBrowser.browse(eligible, searchTerm = query, sort = sort,
            limit = if (personalized) null else limit)
        val candidates = if (!personalized) pool else {
            val genres = AgentPreferenceIntent.genres(entries, trimmed(args["genre"]))
            val taste = AgentTasteEvidence(entries)
            // Compute synopsis evidence once per film. Sorting is stable on ties.
            pool.map { media ->
                val liked = media.genres.any { label -> genres.liked.any { it in label } }
                val excluded = media.genres.any { label -> genres.excluded.any { it in label } }
                val score = (if (liked) 5 else 0) - (if (excluded) 10 else 0) + taste.match(media.overview).score
                media to (score + (learned?.score(media, genres, trimmed(args["genre"])) ?: 0.0))
            }.sortedByDescending { it.second }.take(limit).map { it.first }
        }
        val matched = ArrayList<Map<String, Any?>>()
        val resultItems = ArrayList<AgentResultItem>()
        for (media in candidates) {
            val hasWatched = media.id in started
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
            output = AgentJson.obj("count" to matched.size, "items" to matched).let {
                if (personalized) it.agentWith("personalized" to true) else it
            },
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
        val epRepo = episodeRepository
        if (media.type == MediaType.TV && epRepo != null) {
            val episodes = runCatching { epRepo.listByShowId(media.id) }.getOrDefault(emptyList())
            if (episodes.isNotEmpty()) {
                payload["seasonCount"] = episodes.map { it.seasonNumber }.distinct().size
                payload["episodeCount"] = episodes.size
            }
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

        val saved = memoryStore.listAll(limit = 20).map {
            mapOf("key" to it.key, "content" to it.content, "category" to it.category)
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
                "savedPreferences" to saved,
            ),
            resultItems = resultItems,
        )
    }

    // MARK: 5. 观影推荐

    private data class ScoredPick(val media: Media, val score: Double, val watched: Boolean, val reason: String)

    private suspend fun recommendMedia(input: JsonObject): AgentToolOutcome {
        val parsed = AgentDiscovery.parse(trimmed(input["preference"]), recommendation = true)
        val args = JsonObject(parsed + (input - "preference"))
        val preference = trimmed(args["preference"])
        val limit = (args["limit"].agentInt ?: 6).coerceIn(1, 12)

        val learned = learnedTaste()
        val progressByMedia = progressRepository.getAll()
        val started = progressRepository.startedMediaIds(progressByMedia)
        val all = discoveryCandidates(args, started)
        val lowerPreference = preference.lowercase()
        val entries = memoryStore.listAll(limit = 200)
        val saved = AgentPreferenceIntent.genres(entries, trimmed(args["genre"]))
        val taste = AgentTasteEvidence(entries)

        val scored = ArrayList<ScoredPick>()
        for (media in all) {
            val progress = progressByMedia[media.id]
            val watched = media.id in started
            if (progress != null && (progress.completed || progress.fractionWatched >= 0.9)) continue

            if (media.genres.any { label -> saved.excluded.any { it in label } }) continue
            var score = rating(media) + taste.match(media.overview).score
            val reasons = ArrayList<String>()
            args["genre"].agentString?.let { reasons += it }
            if (preference.isNotEmpty()) {
                val matches = media.title.lowercase().contains(lowerPreference) ||
                    media.genres.any { it.lowercase().contains(lowerPreference) } ||
                    media.overview.orEmpty().lowercase().contains(lowerPreference)
                if (matches) {
                    score += 6.0
                    reasons += "贴合“$preference”"
                }
            }
            media.genres.firstOrNull { label -> saved.liked.any { it in label } }?.let { liked ->
                score += 5.0
                reasons += "已保存偏好 $liked"
            }
            val inferred = learned.score(media, saved, trimmed(args["genre"]))
            score += inferred
            if (inferred >= 1.0) reasons += "结合近期口味推断"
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
            summary = if (picks.isEmpty()) "媒体库中没有符合这些条件的推荐，试试放宽类型或评分要求" else "为你挑选了 ${picks.size} 部推荐影片",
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
            selectedIds = args["mediaIds"]?.agentStringList,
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

    // MARK: 11–13. 可执行动作与来源工具

    private suspend fun playMedia(args: JsonObject): AgentToolOutcome {
        val mediaId = trimmed(args["mediaId"])
        val query = trimmed(args["query"])
        val seasonNumber = args["seasonNumber"].agentInt
        val episodeNumber = args["episodeNumber"].agentInt
        val fromStart = args["fromStart"].agentBool == true

        val targets = resolveTargets(mediaId, query, fallbackToRecent = true)
        if (targets.size > 1) return requestSelection(targets, "播放", args)
        val media = targets.firstOrNull()
            ?: return AgentToolOutcome(
                success = false,
                summary = if (query.isEmpty()) "当前没有找到可续播或可播放的影片" else "未在媒体库中找到《$query》",
                output = AgentJson.obj("error" to "not_found", "query" to query),
            )

        val allProgress = progressRepository.getAll()
        var chosenEpisode: Episode? = null
        var resumeMs: Int? = null

        val episodeId = trimmed(args["episodeId"])
        val episodes = if (media.type == MediaType.TV) episodeRepository?.listByShowId(media.id).orEmpty() else emptyList()
        if (episodeId.isNotEmpty() || seasonNumber != null || episodeNumber != null) {
            val matches = episodes.filter { ep ->
                (episodeId.isEmpty() || ep.id == episodeId) &&
                    (seasonNumber == null || ep.seasonNumber == seasonNumber) &&
                    (episodeNumber == null || ep.episodeNumber == episodeNumber)
            }
            val episode = matches.firstOrNull() ?: return AgentToolOutcome(
                success = false, summary = "《${media.title}》没有找到指定的季或集，请核对后再试。",
                output = AgentJson.obj("error" to "episode_not_found"),
            )
            if (seasonNumber == null && matches.any { it.seasonNumber != episode.seasonNumber }) {
                return AgentToolOutcome(
                    success = false, summary = "《${media.title}》有多季包含这一集，请同时指定季和集。",
                    output = AgentJson.obj("error" to "ambiguous_episode"),
                )
            }
            chosenEpisode = episode
            if (!fromStart) resumeMs = allProgress[episode.id]?.takeIf { it.hasResumePoint }?.positionMs
        } else if (episodes.isNotEmpty()) {
            val pick = PlayerEpisodeSelection.episodeToOpen(episodes, allProgress)
            chosenEpisode = pick?.episode
            if (!fromStart) resumeMs = pick?.resumeMs
        }
        if (chosenEpisode == null && !fromStart) {
            val prog = allProgress[media.id]
            if (prog != null && prog.hasResumePoint) resumeMs = prog.positionMs
        }
        if (!fromStart) resumeMs = args["startMs"].agentInt?.takeIf { it >= 0 } ?: resumeMs

        val subtitleParts = ArrayList<String>()
        chosenEpisode?.let {
            subtitleParts += "S%02dE%02d".format(it.seasonNumber, it.episodeNumber)
        }
        val effectiveStartMs = if (fromStart) 0 else (resumeMs ?: 0)
        if (!fromStart && resumeMs != null && resumeMs > 0) {
            subtitleParts += "续播 ${PlayerFormatting.formatDuration(resumeMs.toLong())}"
        } else {
            subtitleParts += "立即播放"
        }

        val baseItem = agentResultItem(
            action = AgentResultItemAction.PLAY_AT,
            mediaId = media.id,
            title = media.title,
            subtitle = subtitleParts.joinToString(" · "),
            category = if (media.type == MediaType.TV) "剧集" else "电影",
            posterPath = media.posterPath,
            startMs = effectiveStartMs,
        )
        val extraMeta = LinkedHashMap<String, String>(baseItem.metadata)
        extraMeta["autoPlay"] = "true"
        chosenEpisode?.let {
            extraMeta["episodeId"] = it.id
            extraMeta["seasonNumber"] = it.seasonNumber.toString()
            extraMeta["episodeNumber"] = it.episodeNumber.toString()
        }
        val item = baseItem.copy(metadata = extraMeta)

        val payload = LinkedHashMap<String, Any?>()
        payload["action"] = "play_media"
        payload["mediaId"] = media.id
        payload["title"] = media.title
        payload["type"] = media.type.rawValue
        payload["startMs"] = effectiveStartMs
        chosenEpisode?.let {
            payload["episodeId"] = it.id
            payload["seasonNumber"] = it.seasonNumber
            payload["episodeNumber"] = it.episodeNumber
        }
        val summaryLabel = chosenEpisode?.let {
            "${media.title} S%02dE%02d".format(it.seasonNumber, it.episodeNumber)
        } ?: media.title
        return AgentToolOutcome(
            success = true,
            summary = "正在为你播放《$summaryLabel》",
            output = AgentJson.wrap(payload) as JsonObject,
            resultItems = listOf(item),
        )
    }

    private suspend fun toggleFavorite(args: JsonObject): AgentToolOutcome {
        val mediaId = trimmed(args["mediaId"])
        val query = trimmed(args["query"])
        val targets = resolveTargets(mediaId, query, fallbackToRecent = false)
        if (targets.size > 1) {
            return requestSelection(targets, if (args["favorite"].agentBool == false) "取消收藏" else "收藏", args)
        }
        val media = targets.firstOrNull()
            ?: return AgentToolOutcome(
                success = false,
                summary = if (query.isEmpty()) "请告诉我要收藏或取消收藏哪部影片" else "未在媒体库中找到《$query》",
                output = AgentJson.obj("error" to "not_found", "query" to query),
            )

        val targetState = args["favorite"].agentBool ?: !media.isFavorite
        mediaRepository.setFavorite(media.id, targetState)
        val baseItem = resultItem(
            media,
            hasWatched = false,
            subtitleOverride = if (targetState) "已加入收藏" else "已取消收藏",
        )
        val extraMeta = LinkedHashMap<String, String>(baseItem.metadata)
        extraMeta["didToggleFavorite"] = "true"
        extraMeta["isFavorite"] = targetState.toString()
        val item = baseItem.copy(metadata = extraMeta)

        return AgentToolOutcome(
            success = true,
            summary = if (targetState) "已将《${media.title}》加入收藏" else "已取消收藏《${media.title}》",
            output = AgentJson.obj(
                "action" to "toggle_favorite",
                "mediaId" to media.id,
                "title" to media.title,
                "isFavorite" to targetState,
            ),
            resultItems = listOf(item),
        )
    }

    private fun listSources(): AgentToolOutcome {
        val config = configProvider?.invoke()
            ?: return AgentToolOutcome(
                success = true,
                summary = "当前未传入片源配置上下文",
                output = AgentJson.obj("count" to 0, "sources" to emptyList<Any>()),
            )

        val items = ArrayList<Map<String, Any?>>()
        val seenTypes = HashSet<String>()

        for (source in config.resourceSources) {
            if (!source.enabled) continue
            seenTypes += source.type.rawValue
            items += linkedMapOf(
                "id" to source.id,
                "name" to source.name.ifEmpty { source.type.label },
                "type" to source.type.rawValue,
                "typeLabel" to source.type.label,
                "endpoint" to sanitizeEndpoint(source.endpoint),
                "importedCount" to source.importedPaths.size,
                "importedPaths" to source.importedPaths.take(5),
            )
        }
        if (config.smbHost.trim().isNotEmpty() && "smb" !in seenTypes) {
            items += linkedMapOf(
                "name" to "默认 SMB",
                "type" to "smb",
                "typeLabel" to "SMB",
                "endpoint" to sanitizeEndpoint(config.smbHost),
                "importedCount" to if (config.smbShare.isEmpty()) 0 else 1,
            )
        }
        if (config.webdavUrl.trim().isNotEmpty() && "webdav" !in seenTypes) {
            items += linkedMapOf(
                "name" to "默认 WebDAV",
                "type" to "webdav",
                "typeLabel" to "WebDAV",
                "endpoint" to sanitizeEndpoint(config.webdavUrl),
            )
        }
        if (config.openlistUrl.trim().isNotEmpty() && "openlist" !in seenTypes) {
            items += linkedMapOf(
                "name" to "默认 OpenList",
                "type" to "openlist",
                "typeLabel" to "OpenList",
                "endpoint" to sanitizeEndpoint(config.openlistUrl),
            )
        }
        if (config.embyUrl.trim().isNotEmpty() && "emby" !in seenTypes) {
            items += linkedMapOf(
                "name" to "默认 Emby",
                "type" to "emby",
                "typeLabel" to "Emby",
                "endpoint" to sanitizeEndpoint(config.embyUrl),
            )
        }
        if (config.selectedFolders.isNotEmpty()) {
            items += linkedMapOf(
                "name" to "本地文件夹",
                "type" to "local",
                "typeLabel" to "本地目录",
                "endpoint" to "${config.selectedFolders.size} 个目录",
                "importedCount" to config.selectedFolders.size,
                "importedPaths" to config.selectedFolders.take(5).map { path ->
                    path.substringAfterLast('/').substringAfterLast('\\').ifEmpty { path }
                },
            )
        }

        return AgentToolOutcome(
            success = true,
            summary = if (items.isEmpty()) "尚未配置任何片源" else "已接入 ${items.size} 个数据源",
            output = AgentJson.obj("count" to items.size, "sources" to items),
        )
    }

    /** 为大模型生成紧凑的实时媒体库概况快照（仅摘要计数、最近续播与已接入源类型，不含敏感信息）。 */
    suspend fun buildLiveLibraryContext(): String {
        val raw = runCatching { rawMedia() }.getOrNull() ?: return ""
        val dedup = deduplicated(raw)
        val counts = MediaLibraryBrowser.countByType(dedup)
        val movies = counts[MediaType.MOVIE] ?: 0
        val tvShows = counts[MediaType.TV] ?: 0
        val favorites = dedup.count { it.isFavorite }
        val progressMap = runCatching { progressRepository.getAll() }.getOrDefault(emptyMap())
        val recent = dedup.mapNotNull { media ->
            val p = progressMap[media.id] ?: return@mapNotNull null
            if (p.positionMs <= 0) return@mapNotNull null
            media.title to p.updatedAtEpochMs
        }.sortedByDescending { it.second }.take(3).map { it.first }

        val sourceLabels = ArrayList<String>()
        val config = configProvider?.invoke()
        if (config != null) {
            val seen = HashSet<String>()
            for (s in config.resourceSources) {
                if (s.enabled && seen.add(s.type.label)) sourceLabels += s.type.label
            }
            if (config.selectedFolders.isNotEmpty() && seen.add("本地目录")) {
                sourceLabels += "本地目录"
            }
        }
        val lines = ArrayList<String>()
        lines += "【当前媒体库实时概况】共 ${dedup.size} 部作品（电影 $movies · 剧集 $tvShows · 收藏 $favorites）。"
        if (recent.isNotEmpty()) lines += "最近观看：${recent.joinToString("、")}。"
        if (sourceLabels.isNotEmpty()) lines += "已接入片源：${sourceLabels.joinToString("、")}。"
        return lines.joinToString("\n")
    }

    // 播放和收藏只按标题匹配，简介、路径等检索命中不足以确定操作对象。
    private suspend fun resolveTargets(mediaId: String, query: String, fallbackToRecent: Boolean): List<Media> {
        if (mediaId.isNotEmpty()) return listOfNotNull(mediaRepository.findById(mediaId))
        val dedup = deduplicated(rawMedia())
        if (query.isNotEmpty()) {
            return dedup.filter { it.title.equals(query, ignoreCase = true) }
                .ifEmpty { dedup.filter { it.title.contains(query, ignoreCase = true) } }
        }
        if (!fallbackToRecent) return emptyList()
        val progressById = progressRepository.getAll()
        val latest = dedup.mapNotNull { m ->
            val p = progressById[m.id] ?: return@mapNotNull null
            if (!p.hasResumePoint) return@mapNotNull null
            m to p
        }.maxByOrNull { it.second.updatedAtEpochMs }?.first
        return if (latest != null) listOf(latest) else MediaLibraryBrowser.recentlyAdded(dedup, limit = 1)
    }

    private fun requestSelection(matches: List<Media>, action: String, args: JsonObject): AgentToolOutcome {
        val cards = matches.take(10).map { media ->
            val item = resultItem(media, hasWatched = false)
            if (action != "播放") return@map item
            val metadata = item.metadata.toMutableMap()
            for (key in listOf("seasonNumber", "episodeNumber")) {
                args[key].agentInt?.let { metadata[key] = it.toString() }
            }
            if (args["fromStart"].agentBool == true) metadata["fromStart"] = "true"
            item.copy(metadata = metadata)
        }
        val limit = if (cards.size < matches.size) "，先列出前 ${cards.size} 部" else ""
        return AgentToolOutcome(
            success = false,
            summary = "找到 ${matches.size} 部相符的作品$limit。请按下方顺序选择，例如「${action}第二部」，或给出更完整的片名。",
            output = AgentJson.obj("error" to "ambiguous_media", "count" to matches.size),
            resultItems = cards,
        )
    }

    // MARK: 7b. 长期观影偏好记忆

    private suspend fun rememberPreference(args: JsonObject): AgentToolOutcome {
        val action = trimmed(args["action"]).lowercase().ifEmpty { "save" }
        return when (action) {
            "save" -> {
                val key = trimmed(args["key"])
                val content = trimmed(args["content"])
                if (key.isEmpty() || content.isEmpty()) {
                    return AgentToolOutcome(
                        success = false,
                        summary = "保存长期偏好需要同时提供 key 与 content。",
                        output = AgentJson.obj("error" to "invalid_arguments"),
                    )
                }
                val category = trimmed(args["category"]).ifEmpty { "preference" }
                val saved = memoryStore.savePreference(key, content, category, trimmed(args["mode"]))
                AgentToolOutcome(
                    success = true,
                    summary = "已记住你的长期偏好「${saved.key}」：${saved.content}",
                    output = AgentJson.obj(
                        "action" to "save",
                        "key" to saved.key,
                        "content" to saved.content,
                        "category" to saved.category,
                    ),
                )
            }

            "delete" -> {
                val key = trimmed(args["key"])
                if (key.isEmpty()) {
                    return AgentToolOutcome(
                        success = false,
                        summary = "删除偏好记忆需要提供 key。",
                        output = AgentJson.obj("error" to "invalid_arguments"),
                    )
                }
                val deleted = memoryStore.forgetPreference(key)
                AgentToolOutcome(
                    success = deleted,
                    summary = if (deleted) "已删除偏好记忆「$key」" else "未找到名为「$key」的已保存记忆",
                    output = AgentJson.obj("action" to "delete", "key" to key, "deleted" to deleted),
                )
            }

            "list" -> {
                val entries = memoryStore.listAll(limit = 30)
                val payload = entries.map {
                    mapOf("key" to it.key, "content" to it.content, "category" to it.category)
                }
                AgentToolOutcome(
                    success = true,
                    summary = if (entries.isEmpty()) "当前还没有手动保存的长期观影偏好"
                        else entries.joinToString("\n", prefix = "已保存的长期观影偏好：\n") { "· ${it.key}：${it.content}" },
                    output = AgentJson.wrap(
                        mapOf("action" to "list", "count" to entries.size, "entries" to payload)
                    ) as JsonObject,
                )
            }
            else -> AgentToolOutcome(false, "请选择保存、查看或忘记偏好。", AgentJson.obj("error" to "invalid_action"))
        }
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
                        "query" to property("string", "片名、演员、简介或文件名关键词"),
                        "genre" to property("string", "类型风格，如 科幻、悬疑、动作、动画"),
                        "excludeGenre" to property("string", "用户明确要求排除的类型"),
                        "mediaType" to property("string", "作品类型过滤：movie / tv", enumValues = listOf("movie", "tv")),
                        "favoritesOnly" to property("boolean", "仅返回已收藏内容"),
                        "sourceKind" to property(
                            "string",
                            "片源类型过滤：smb / webdav / openlist / emby / local",
                            enumValues = listOf("smb", "webdav", "openlist", "emby", "local"),
                        ),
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
                isConcurrencySafe = true,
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
                isConcurrencySafe = true,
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
                isConcurrencySafe = true,
            ),
            AgentToolDefinition(
                name = "recall_conversations",
                displayName = "查找历史选片",
                description = "用户明确要求回顾此前对话展示过的影片时使用。跨会话按片名、年份或类型查找仍在库的影片，不能检索聊天原文或偏好。",
                parametersSchema = schema(
                    linkedMapOf(
                        "query" to property("string", "可选片名、年份或类型关键词，空值返回最近展示的影片"),
                        "limit" to property("integer", "最多返回条目数，默认 6，最大 12"),
                    )
                ),
                isWriteProposal = false,
                isConcurrencySafe = true,
            ),
            AgentToolDefinition(
                name = "get_watch_memory",
                displayName = "读取观看记忆",
                description = "读取用户最近观看历史、继续播放进度、常看类型偏好与重看统计",
                parametersSchema = schema(),
                isWriteProposal = false,
                isConcurrencySafe = true,
            ),
            AgentToolDefinition(
                name = "recommend_media",
                displayName = "生成观影推荐",
                description = "结合用户的观看偏好、评分与未观看状态，从本地媒体库中挑选推荐片单",
                parametersSchema = schema(
                    linkedMapOf(
                        "preference" to property("string", "可选偏好关键词，如 科幻、轻松、悬疑、高分"),
                        "genre" to property("string", "类型风格，如 科幻、悬疑、动作、动画"),
                        "excludeGenre" to property("string", "用户明确要求排除的类型"),
                        "mediaType" to property("string", "作品类型过滤：movie / tv", enumValues = listOf("movie", "tv")),
                        "minYear" to property("integer", "最早上映年份"),
                        "maxYear" to property("integer", "最晚上映年份"),
                        "minRating" to property("number", "最低评分（1-10）"),
                        "unwatchedOnly" to property("boolean", "仅返回未观看内容"),
                        "limit" to property("integer", "推荐数量，默认 6"),
                    )
                ),
                isWriteProposal = false,
                isConcurrencySafe = true,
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
                isConcurrencySafe = true,
            ),
            AgentToolDefinition(
                name = "list_collections",
                displayName = "查看智能合集",
                description = "列出当前已创建的智能影视合集及其包含的影片条目",
                parametersSchema = schema(),
                isWriteProposal = false,
                isConcurrencySafe = true,
            ),
            AgentToolDefinition(
                name = "remember_preference",
                displayName = "管理观影偏好记忆",
                description = "保存、查看或删除用户的长期观影偏好（如喜欢的导演/题材、音轨字幕习惯、避雷类型），供后续跨会话复用",
                parametersSchema = schema(
                    linkedMapOf(
                        "action" to property(
                            "string",
                            "操作类型：save（保存）/ list（查看全部）/ delete（删除）",
                            enumValues = listOf("save", "list", "delete"),
                        ),
                        "key" to property("string", "偏好键名，如 preferred_genre / subtitle_lang / avoid_horror"),
                        "content" to property("string", "偏好具体描述（action=save 时必填）"),
                        "category" to property(
                            "string",
                            "偏好分类",
                            enumValues = listOf("preference", "subtitle", "quality", "avoid", "other"),
                        ),
                    ),
                ),
                isWriteProposal = false,
                isConcurrencySafe = false,
            ),
            AgentToolDefinition(
                name = "play_media",
                displayName = "直接起播影片",
                description = "定位用户指定的电影或剧集（支持指定第几季第几集；未指定片名时自动续播最近观看），准备并拉起播放器",
                parametersSchema = schema(
                    linkedMapOf(
                        "mediaId" to property("string", "可选影片 ID"),
                        "query" to property("string", "要播放的电影或剧集名称（留空则续播最近观看）"),
                        "seasonNumber" to property("integer", "剧集季号（可选）"),
                        "episodeNumber" to property("integer", "剧集集号（可选）"),
                        "fromStart" to property("boolean", "是否从头播放（默认 false 按上次进度续播）"),
                    ),
                ),
                isWriteProposal = false,
                isConcurrencySafe = false,
            ),
            AgentToolDefinition(
                name = "toggle_favorite",
                displayName = "切换收藏状态",
                description = "将指定影片或剧集加入收藏或取消收藏",
                parametersSchema = schema(
                    linkedMapOf(
                        "mediaId" to property("string", "可选影片 ID"),
                        "query" to property("string", "要收藏或取消收藏的影片标题"),
                        "favorite" to property("boolean", "目标收藏状态（true 收藏 / false 取消收藏；省略则取反）"),
                    ),
                ),
                isWriteProposal = false,
                isConcurrencySafe = false,
            ),
            AgentToolDefinition(
                name = "list_sources",
                displayName = "查看已接入片源",
                description = "列出已配置的 SMB / WebDAV / OpenList / Emby / Jellyfin / 本地文件夹等数据源（已脱敏，不含任何密码或 Token）",
                parametersSchema = schema(),
                isWriteProposal = false,
                isConcurrencySafe = true,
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

        private fun parseMediaTypeFilter(raw: String): MediaType? = when (raw.lowercase()) {
            "movie", "movies", "电影" -> MediaType.MOVIE
            "tv", "show", "shows", "剧集", "电视剧" -> MediaType.TV
            else -> null
        }

        private fun detectSourceKind(media: Media): String {
            val lowerPath = (media.fullPath ?: media.path).lowercase()
            val lowerDetails = media.detailsJson.orEmpty().lowercase()
            return when {
                lowerPath.startsWith("openlist|") || lowerDetails.contains("\"openlist\"") -> "openlist"
                lowerPath.startsWith("emby://") || lowerDetails.contains("\"emby\"") -> "emby"
                lowerPath.startsWith("smb://") -> "smb"
                lowerPath.startsWith("webdav://") || lowerPath.startsWith("webdavs://") || lowerPath.startsWith("http") -> "webdav"
                else -> "local"
            }
        }

        private fun sanitizeEndpoint(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return ""
            return runCatching {
                val uri = URI(trimmed)
                URI(uri.scheme, null, uri.host, uri.port, uri.path, null, null).toString()
            }.getOrDefault(trimmed)
        }

        private fun proposalOutput(plan: AgentPlan): JsonObject = AgentJson.obj(
            "planId" to plan.id,
            "operation" to plan.operation.rawValue,
            "itemCount" to plan.preview.size,
            "requiresApproval" to true,
        )
    }
}
