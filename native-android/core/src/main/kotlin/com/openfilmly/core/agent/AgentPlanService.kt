package com.openfilmly.core.agent

import com.openfilmly.core.database.AgentPlanRunRepository
import com.openfilmly.core.database.AgentSmartCollectionStore
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.intelligence.AgentIntelligenceIndexer
import com.openfilmly.core.intelligence.AgentMediaPath
import com.openfilmly.core.intelligence.AgentSidecarSubtitles
import com.openfilmly.core.intelligence.IntelligenceIndexState
import com.openfilmly.core.intelligence.MediaNamingAdvisor
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.TmdbSearchResult
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.SmartCollection
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import java.io.File

/** TMDB 元数据重新匹配时的明确候选。 */
data class AgentMetadataMatchCandidate(
    val tmdbId: Int,
    val type: MediaType,
    val title: String,
    val year: String,
    val confidence: String,
) {
    companion object {
        private val titleNoise = Regex("""[\s\-_.:：·/\\()（）\[\]【】]""")

        fun normalizeTitle(value: String): String = titleNoise.replace(value.trim().lowercase(), "")

        /**
         * 只接受「标题完全一致且唯一」或「标题 + 年份一致且唯一」的候选，模糊候选一律不进入计划。
         * 对应 Flutter `_selectAgentMetadataCandidate`。
         */
        fun select(media: Media, query: String, results: List<TmdbSearchResult>): AgentMetadataMatchCandidate? {
            val normalizedQuery = normalizeTitle(query)
            if (normalizedQuery.isEmpty()) return null
            val exact = results.filter { normalizeTitle(it.title) == normalizedQuery }
            if (exact.isEmpty()) return null

            var selected: TmdbSearchResult? = null
            var confidence = "标题唯一匹配"
            if (exact.size == 1) {
                selected = exact[0]
            } else {
                val sourceYear = media.year.trim()
                if (sourceYear.isNotEmpty()) {
                    val sameYear = exact.filter { it.releaseDate.startsWith(sourceYear) }
                    if (sameYear.size == 1) {
                        selected = sameYear[0]
                        confidence = "标题和年份一致"
                    }
                }
            }
            val chosen = selected ?: return null
            return AgentMetadataMatchCandidate(
                tmdbId = chosen.id,
                type = chosen.type,
                title = chosen.title,
                year = if (chosen.releaseDate.length >= 4) chosen.releaseDate.take(4) else "",
                confidence = confidence,
            )
        }
    }
}

/** 为单个本地视频生成字幕，返回生成的字幕文件路径。 */
typealias AgentSubtitleGenerator = suspend (Media) -> List<String>
typealias AgentMetadataCandidateFinder = suspend (Media, String) -> AgentMetadataMatchCandidate?
typealias AgentMetadataMatcher = suspend (mediaId: String, tmdbId: Int, type: MediaType) -> Boolean

/**
 * 执行一组刻意精简、安全的本地媒体库自动化（移植自 Flutter `MediaAgentService`）。
 * 每个操作都先落库为预览计划，必须经过显式确认才会执行；破坏性的文件操作不在本服务范围内。
 */
class AgentPlanService(
    val mediaRepository: MediaRepository,
    val progressRepository: PlaybackProgressRepository,
    val runs: AgentPlanRunRepository,
    val intelligenceStore: IntelligenceStore,
    intelligenceDatabase: IntelligenceDatabase,
    private val subtitleGenerator: AgentSubtitleGenerator? = null,
    private val metadataCandidateFinder: AgentMetadataCandidateFinder? = null,
    private val metadataMatcher: AgentMetadataMatcher? = null,
    subtitleTargetLanguage: String = "zh-CN",
) {
    val collections = AgentSmartCollectionStore(intelligenceDatabase)
    private val indexer = AgentIntelligenceIndexer(intelligenceStore)
    private val subtitleTargetLanguage: String = subtitleTargetLanguage.trim().ifEmpty { "zh-CN" }

    // MARK: 规划

    suspend fun plan(
        operation: AgentPlanOperation,
        query: String = "",
        collectionName: String? = null,
        selectedIds: List<String>? = null,
    ): AgentPlan {
        val media = mediaRepository.fetchAllRaw()
        val metadataMatches = ArrayList<JsonObject>()
        val namingProposals = ArrayList<JsonObject>()

        val candidates: List<Media> = when (operation) {
            AgentPlanOperation.BATCH_SUBTITLES -> subtitleCandidates(media, query)
            AgentPlanOperation.FIND_DUPLICATES -> duplicateCandidates(media)
            AgentPlanOperation.INSPECT_LOW_QUALITY -> media.filter(::isLowQuality)
            AgentPlanOperation.SMART_COLLECTION, AgentPlanOperation.CUSTOM_FILTER -> {
                if (selectedIds == null) collectionCandidates(media, query)
                else {
                    if (selectedIds.size !in 1..50 || selectedIds.distinct().size != selectedIds.size) {
                        throw AgentPlanError("请选择 1 至 50 部不重复的影片")
                    }
                    val byId = media.associateBy { it.id }
                    selectedIds.map { byId[it] ?: throw AgentPlanError("影片已失效，请重新选片") }
                }
            }
            AgentPlanOperation.REMATCH_METADATA -> metadataRematchCandidates(media, query, metadataMatches)
            AgentPlanOperation.REBUILD_INTELLIGENCE_INDEX -> intelligenceRepairCandidates(media, query)
            AgentPlanOperation.LIST_UNWATCHED -> unwatchedCandidates(media)
            AgentPlanOperation.LIBRARY_REPORT -> media
            AgentPlanOperation.NAMING_DRY_RUN -> namingCandidates(media, query, namingProposals)
        }

        val trimmedQuery = query.trim()
        val trimmedName = collectionName?.trim().orEmpty()
        val name = trimmedName.ifEmpty { trimmedQuery.ifEmpty { "智能合集" } }
        val createdAt = System.currentTimeMillis()
        val planId = "${nextPlanSequence(createdAt)}-${operation.rawValue}"

        val metadataByMediaId = metadataMatches.associateBy { it["mediaId"].agentString.orEmpty() }
        val namingByMediaId = namingProposals.associateBy { it["mediaId"].agentString.orEmpty() }

        val preview = candidates.take(50).map { item ->
            val detail = when (operation) {
                AgentPlanOperation.REMATCH_METADATA -> metadataPreviewDetail(item, metadataByMediaId[item.id])
                AgentPlanOperation.NAMING_DRY_RUN -> namingPreviewDetail(namingByMediaId[item.id])
                else -> previewDetail(operation, item)
            }
            AgentPlanPreviewItem(title = item.title, detail = detail, mediaId = item.id)
        }

        val parameters = LinkedHashMap<String, Any?>()
        parameters["mediaIds"] = candidates.map { it.id }
        parameters["excludedMediaIds"] = emptyList<String>()
        parameters["snapshotCreatedAt"] = FilmlyDateCoding.stringFromEpochMs(createdAt)
        parameters["snapshotCount"] = candidates.size
        when (operation) {
            AgentPlanOperation.SMART_COLLECTION -> {
                parameters["query"] = trimmedQuery
                parameters["name"] = name
            }

            AgentPlanOperation.BATCH_SUBTITLES -> {
                parameters["query"] = trimmedQuery
                parameters["targetLanguage"] = subtitleTargetLanguage
            }

            AgentPlanOperation.REMATCH_METADATA -> parameters["metadataMatches"] = metadataMatches
            AgentPlanOperation.NAMING_DRY_RUN -> {
                parameters["query"] = trimmedQuery
                parameters["writeEnabled"] = false
                parameters["namingProposals"] = namingProposals
            }

            else -> Unit
        }

        val plan = AgentPlan(
            id = planId,
            operation = operation,
            title = operation.label,
            description = description(operation, candidates.size, query, name),
            preview = preview,
            parameters = AgentJson.wrap(parameters) as JsonObject,
            createdAtEpochMs = createdAt,
        )
        runs.create(plan)
        return plan
    }

    /** 在确认前把某一预览行从计划中移除。 */
    suspend fun excludeFromPlan(planId: String, mediaId: String): AgentPlanRun {
        val run = runs.getById(planId) ?: throw AgentPlanError("找不到 Agent 计划")
        if (run.status != AgentPlanRunStatus.PLANNED) throw AgentPlanError("只有计划中的条目可以排除")
        if (!run.operation.supportsPreviewExclusion) throw AgentPlanError("这个计划不支持逐条排除")
        val target = mediaId.trim()
        if (target.isEmpty()) throw AgentPlanError("缺少要排除的媒体 ID")

        val params = run.plan.parameters
        val remainingIds = params["mediaIds"].agentStringList.filter { it != target }
        val excluded = params["excludedMediaIds"].agentStringList.toMutableList()
        if (target !in excluded) excluded += target
        val preview = run.plan.preview.filter { it.mediaId != target }

        val updates = ArrayList<Pair<String, Any?>>()
        updates += "mediaIds" to remainingIds
        updates += "excludedMediaIds" to excluded
        updates += "snapshotCount" to remainingIds.size
        if (run.operation == AgentPlanOperation.NAMING_DRY_RUN) {
            updates += "namingProposals" to params["namingProposals"].agentObjectList
                .filter { it["mediaId"].agentString != target }
        }
        if (run.operation == AgentPlanOperation.REMATCH_METADATA) {
            updates += "metadataMatches" to params["metadataMatches"].agentObjectList
                .filter { it["mediaId"].agentString != target }
        }

        val updated = run.plan.copy(
            description = description(
                run.plan.operation,
                remainingIds.size,
                params["query"].agentString.orEmpty(),
                params["name"].agentString ?: "智能合集",
            ),
            preview = preview,
            parameters = params.agentWith(*updates.toTypedArray()),
        )
        runs.replacePlan(updated)
        return requireRun(planId)
    }

    suspend fun confirm(planId: String): AgentPlanRun {
        val run = runs.getById(planId) ?: throw AgentPlanError("找不到 Agent 计划")
        if (run.status != AgentPlanRunStatus.PLANNED) {
            throw AgentPlanError("这个计划当前不能确认：${run.status.rawValue}")
        }
        if (run.operation == AgentPlanOperation.NAMING_DRY_RUN) {
            val refreshed = reobserveNamingPlan(run)
            if (refreshed.preview.isEmpty()) {
                throw AgentPlanError("复核后没有仍然有效的命名建议；源文件可能已改名或移走，请重新生成计划")
            }
            runs.replacePlan(refreshed)
        }
        runs.setStatus(planId, AgentPlanRunStatus.CONFIRMED)
        return requireRun(planId)
    }

    suspend fun cancel(planId: String): AgentPlanRun {
        val run = runs.getById(planId) ?: throw AgentPlanError("找不到 Agent 计划")
        if (run.status != AgentPlanRunStatus.PLANNED && run.status != AgentPlanRunStatus.CONFIRMED) {
            throw AgentPlanError("这个计划当前不能取消：${run.status.rawValue}")
        }
        runs.setStatus(
            planId,
            AgentPlanRunStatus.CANCELLED,
            result = AgentJson.obj(
                "outcome" to "cancelled",
                "summary" to "计划已取消，未执行任何操作。",
                "cancelledAt" to FilmlyDateCoding.nowString(),
            )
        )
        return requireRun(planId)
    }

    suspend fun execute(planId: String): AgentPlanRun {
        val run = runs.getById(planId) ?: throw AgentPlanError("找不到 Agent 计划")
        if (run.status != AgentPlanRunStatus.CONFIRMED) throw AgentPlanError("必须先确认计划才能执行")
        runs.setStatus(planId, AgentPlanRunStatus.RUNNING)
        try {
            val result = AgentJson.wrap(performExecution(run)) as JsonObject
            val status = when (result["outcome"].agentString) {
                "failed" -> AgentPlanRunStatus.FAILED
                "partial" -> AgentPlanRunStatus.PARTIAL
                else -> AgentPlanRunStatus.SUCCEEDED
            }
            runs.setStatus(
                planId,
                status,
                result = result,
                error = if (status == AgentPlanRunStatus.FAILED) result["summary"].agentString else null,
            )
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            runs.setStatus(planId, AgentPlanRunStatus.FAILED, error = describe(error))
        }
        return requireRun(planId)
    }

    suspend fun undo(runId: String): AgentPlanRun {
        val run = runs.getById(runId) ?: throw AgentPlanError("找不到 Agent 执行记录")
        if (run.status != AgentPlanRunStatus.SUCCEEDED && run.status != AgentPlanRunStatus.PARTIAL) {
            throw AgentPlanError("只有成功执行的记录可以撤销")
        }
        if (!run.operation.canUndo) throw AgentPlanError("这个操作不能完整撤销，因此不会显示虚假的撤销状态")
        val collectionId = run.result["collectionId"].agentString?.takeIf { it.isNotEmpty() }
            ?: throw AgentPlanError("找不到可撤销的合集记录")
        collections.delete(collectionId)
        if (collections.fetchAll().any { it.id == collectionId }) {
            throw AgentPlanError("撤销后验证失败：合集仍然存在")
        }
        runs.setStatus(runId, AgentPlanRunStatus.UNDONE)
        return requireRun(runId)
    }

    suspend fun history(limit: Int = 50): List<AgentPlanRun> = runs.list(limit)

    suspend fun recoverInterrupted() = runs.recoverInterrupted()

    private suspend fun requireRun(id: String): AgentPlanRun =
        runs.getById(id) ?: throw AgentPlanError("找不到 Agent 计划")

    // MARK: 执行

    private suspend fun performExecution(run: AgentPlanRun): Map<String, Any?> {
        val ids = run.plan.parameters["mediaIds"].agentStringList.distinct()
        val verifiedAt = FilmlyDateCoding.nowString()

        return when (run.operation) {
            AgentPlanOperation.BATCH_SUBTITLES -> executeBatchSubtitles(run, ids, verifiedAt)

            AgentPlanOperation.FIND_DUPLICATES,
            AgentPlanOperation.INSPECT_LOW_QUALITY,
            AgentPlanOperation.LIST_UNWATCHED,
            AgentPlanOperation.CUSTOM_FILTER,
            AgentPlanOperation.LIBRARY_REPORT -> {
                val existing = ArrayList<String>()
                val missing = ArrayList<String>()
                for (id in ids) {
                    if (mediaRepository.findById(id) == null) missing += planTitle(run, id) else existing += id
                }
                linkedMapOf(
                    "outcome" to if (missing.isEmpty()) "succeeded" else "partial",
                    "summary" to "重新验证 ${ids.size} 项，仍存在 ${existing.size} 项，已失效 ${missing.size} 项。本操作只生成报告。",
                    "mediaIds" to existing,
                    "count" to existing.size,
                    "missingTitles" to missing,
                    "readOnly" to true,
                    "verified" to true,
                    "verifiedAt" to verifiedAt,
                )
            }

            AgentPlanOperation.NAMING_DRY_RUN -> executeNamingDryRun(run, ids, verifiedAt)

            AgentPlanOperation.SMART_COLLECTION -> {
                val name = run.plan.parameters["name"].agentString ?: "智能合集"
                val query = run.plan.parameters["query"].agentString.orEmpty()
                val existing = ArrayList<String>()
                val missing = ArrayList<String>()
                for (id in ids) {
                    if (mediaRepository.findById(id) == null) missing += planTitle(run, id) else existing += id
                }
                if (existing.isEmpty()) {
                    return linkedMapOf(
                        "outcome" to "failed",
                        "summary" to "执行前复核后没有仍然存在的媒体，未创建合集。",
                        "planned" to ids.size,
                        "missingTitles" to missing,
                        "verified" to false,
                        "verifiedAt" to verifiedAt,
                    )
                }
                val collection = SmartCollection(
                    name = name,
                    description = "由 Filmly Agent 创建，共 ${existing.size} 项",
                    query = query,
                    mediaIds = existing,
                )
                collections.upsert(collection)
                val persisted = collections.fetchAll().firstOrNull { it.id == collection.id }
                val verified = persisted != null && persisted.mediaIds.toSet() == existing.toSet()
                linkedMapOf(
                    "outcome" to if (verified) (if (missing.isEmpty()) "succeeded" else "partial") else "failed",
                    "summary" to if (verified) {
                        "已创建并验证“$name”，包含 ${existing.size} 项；执行前失效 ${missing.size} 项。"
                    } else {
                        "合集写入后验证失败。"
                    },
                    "collectionId" to collection.id,
                    "mediaIds" to existing,
                    "planned" to ids.size,
                    "missingTitles" to missing,
                    "verified" to verified,
                    "verifiedAt" to verifiedAt,
                )
            }

            AgentPlanOperation.REMATCH_METADATA -> executeMetadataRematch(run, ids, verifiedAt)
            AgentPlanOperation.REBUILD_INTELLIGENCE_INDEX -> executeIndexRepair(run, ids, verifiedAt)
        }
    }

    private suspend fun executeBatchSubtitles(
        run: AgentPlanRun,
        ids: List<String>,
        verifiedAt: String,
    ): Map<String, Any?> {
        val generator = subtitleGenerator ?: throw AgentPlanError("本地 AI Worker 未配置，无法批量生成字幕")
        val artifacts = ArrayList<String>()
        val errors = ArrayList<Map<String, String>>()
        val skipped = ArrayList<Map<String, String>>()
        var processed = 0
        var eligible = 0
        var alreadySatisfied = 0
        var unavailable = 0

        for (id in ids) {
            val media = mediaRepository.findById(id)
            if (media == null) {
                unavailable += 1
                skipped += mapOf("title" to planTitle(run, id), "reason" to "媒体记录已不存在")
                continue
            }
            val path = AgentMediaPath.localPath(media)
            if (path == null || !File(path).exists()) {
                unavailable += 1
                skipped += mapOf("title" to media.title, "reason" to "本地文件当前不可访问")
                continue
            }
            if (AgentSidecarSubtitles.findForLocalVideo(path).isNotEmpty()) {
                alreadySatisfied += 1
                skipped += mapOf("title" to media.title, "reason" to "已有可搜索的文本字幕旁车")
                continue
            }

            eligible += 1
            try {
                val verified = generator(media).filter { it.isNotBlank() && File(it).exists() }
                if (verified.isEmpty()) {
                    errors += mapOf("title" to media.title, "reason" to "生成器没有留下可验证的字幕文件")
                    continue
                }
                artifacts += verified
                processed += 1
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                errors += mapOf("title" to media.title, "reason" to describe(error))
            }
        }

        val outcome = if (errors.isEmpty() && unavailable == 0 && processed == eligible) {
            "succeeded"
        } else if (processed > 0 || alreadySatisfied > 0) {
            "partial"
        } else {
            "failed"
        }
        return linkedMapOf(
            "outcome" to outcome,
            "summary" to "计划 ${ids.size} 项；生成 $processed 项，已有可搜索文本字幕 $alreadySatisfied 项，" +
                "不可用 $unavailable 项，失败 ${errors.size} 项；验证到 ${artifacts.size} 个字幕文件。",
            "planned" to ids.size,
            "eligible" to eligible,
            "processed" to processed,
            "alreadySatisfied" to alreadySatisfied,
            "unavailable" to unavailable,
            "failed" to errors.size,
            "errors" to errors,
            "skipped" to skipped,
            "artifacts" to artifacts,
            "verifiedArtifactCount" to artifacts.size,
            "verified" to (outcome == "succeeded"),
            "verifiedAt" to verifiedAt,
        )
    }

    private suspend fun executeMetadataRematch(
        run: AgentPlanRun,
        ids: List<String>,
        verifiedAt: String,
    ): Map<String, Any?> {
        val matcher = metadataMatcher ?: throw AgentPlanError("TMDB 元数据匹配服务不可用")
        val matches = run.plan.parameters["metadataMatches"].agentObjectList
        var applied = 0
        var alreadyMatched = 0
        var stale = 0
        var unavailable = 0
        val errors = ArrayList<Map<String, String>>()
        val skipped = ArrayList<Map<String, String>>()

        for (match in matches) {
            val id = match["mediaId"].agentString.orEmpty()
            val type = MediaType.fromRaw(match["type"].agentString)
            val tmdbId = match["tmdbId"].agentInt
            if (tmdbId == null || id.isEmpty() || id !in ids) {
                errors += mapOf("title" to "无效候选", "reason" to "计划中的 TMDB 候选不完整")
                continue
            }
            val media = mediaRepository.findById(id)
            if (media == null) {
                unavailable += 1
                skipped += mapOf("title" to planTitle(run, id), "reason" to "媒体记录已不存在")
                continue
            }
            if (matchesTmdb(media, tmdbId, type)) {
                alreadyMatched += 1
                skipped += mapOf("title" to media.title, "reason" to "执行前复核时已匹配到该 TMDB 条目")
                continue
            }
            val sourceTitle = match["sourceTitle"].agentString.orEmpty()
            val sourceYear = match["sourceYear"].agentString.orEmpty()
            if (media.title != sourceTitle || media.year != sourceYear) {
                stale += 1
                skipped += mapOf("title" to media.title, "reason" to "计划生成后元数据已经变化，未覆盖")
                continue
            }

            try {
                if (!matcher(id, tmdbId, type)) {
                    errors += mapOf("title" to media.title, "reason" to "TMDB 详情获取或写入失败")
                    continue
                }
                if (!verifyMetadataMatch(id, tmdbId, type, match["title"].agentString.orEmpty())) {
                    errors += mapOf("title" to media.title, "reason" to "写入后未能验证 TMDB 身份")
                    continue
                }
                applied += 1
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                errors += mapOf("title" to media.title, "reason" to "元数据匹配执行失败")
            }
        }

        val outcome = if (errors.isEmpty() && unavailable == 0 && stale == 0 &&
            applied + alreadyMatched == matches.size
        ) {
            "succeeded"
        } else if (applied > 0 || alreadyMatched > 0) {
            "partial"
        } else {
            "failed"
        }
        return linkedMapOf(
            "outcome" to outcome,
            "summary" to "计划 ${matches.size} 项；应用并验证 $applied 项，执行前已匹配 $alreadyMatched 项，" +
                "计划后变化 $stale 项，不可用 $unavailable 项，失败 ${errors.size} 项。",
            "planned" to matches.size,
            "applied" to applied,
            "alreadyMatched" to alreadyMatched,
            "stale" to stale,
            "unavailable" to unavailable,
            "failed" to errors.size,
            "errors" to errors,
            "skipped" to skipped,
            "verified" to (outcome == "succeeded"),
            "verifiedAt" to verifiedAt,
        )
    }

    private suspend fun executeIndexRepair(
        run: AgentPlanRun,
        ids: List<String>,
        verifiedAt: String,
    ): Map<String, Any?> {
        var repaired = 0
        var alreadyCurrent = 0
        var unavailable = 0
        val errors = ArrayList<Map<String, String>>()
        val skipped = ArrayList<Map<String, String>>()

        for (id in ids) {
            val media = mediaRepository.findById(id)
            if (media == null) {
                unavailable += 1
                skipped += mapOf("title" to planTitle(run, id), "reason" to "媒体记录已不存在")
                continue
            }
            val before = indexer.assess(media)
            if (before.state == IntelligenceIndexState.CURRENT) {
                alreadyCurrent += 1
                skipped += mapOf("title" to media.title, "reason" to "执行前复核时索引已经完整")
                continue
            }
            if (before.state == IntelligenceIndexState.UNSUPPORTED || before.state == IntelligenceIndexState.UNAVAILABLE) {
                unavailable += 1
                skipped += mapOf("title" to media.title, "reason" to before.reason)
                continue
            }
            try {
                indexer.indexMedia(media)
                val after = indexer.assess(media)
                if (after.state != IntelligenceIndexState.CURRENT) {
                    errors += mapOf("title" to media.title, "reason" to after.reason)
                    continue
                }
                repaired += 1
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                errors += mapOf("title" to media.title, "reason" to "索引重建失败")
            }
        }

        val outcome = if (errors.isEmpty() && unavailable == 0 && repaired + alreadyCurrent == ids.size) {
            "succeeded"
        } else if (repaired > 0 || alreadyCurrent > 0) {
            "partial"
        } else {
            "failed"
        }
        return linkedMapOf(
            "outcome" to outcome,
            "summary" to "计划 ${ids.size} 项；修复并验证 $repaired 项，执行前已恢复 $alreadyCurrent 项，" +
                "不可用 $unavailable 项，失败 ${errors.size} 项。",
            "planned" to ids.size,
            "repaired" to repaired,
            "alreadyCurrent" to alreadyCurrent,
            "unavailable" to unavailable,
            "failed" to errors.size,
            "errors" to errors,
            "skipped" to skipped,
            "verified" to (outcome == "succeeded"),
            "verifiedAt" to verifiedAt,
        )
    }

    private suspend fun executeNamingDryRun(
        run: AgentPlanRun,
        ids: List<String>,
        verifiedAt: String,
    ): Map<String, Any?> {
        val byId = HashMap<String, JsonObject>()
        for (proposal in run.plan.parameters["namingProposals"].agentObjectList) {
            val mediaId = proposal["mediaId"].agentString.orEmpty()
            if (mediaId.isNotEmpty()) byId[mediaId] = proposal
        }
        val journal = ArrayList<Map<String, Any?>>()
        var wouldRename = 0
        var stale = 0
        var missing = 0
        var blocked = 0

        for (id in ids) {
            val media = mediaRepository.findById(id)
            if (media == null) {
                missing += 1
                journal += mapOf(
                    "mediaId" to id, "title" to planTitle(run, id), "status" to "missing",
                    "action" to "skip", "reason" to "媒体记录已不存在",
                )
                continue
            }
            val live = MediaNamingAdvisor.propose(media)
            val expected = byId[id]?.get("fingerprint").agentString.orEmpty()
            val actual = MediaNamingAdvisor.fingerprint(media, live)
            if (expected.isNotEmpty() && expected != actual) {
                stale += 1
                journal += mapOf(
                    "mediaId" to id, "title" to media.title, "status" to "stale", "action" to "skip",
                    "reason" to "指纹变化（路径/大小/修改时间）",
                    "currentName" to live.currentName, "proposedName" to live.proposedName,
                    "fingerprint" to actual, "sidecars" to live.sidecars,
                )
                continue
            }
            if (live.blocked || !live.needsRename) {
                blocked += 1
                journal += mapOf(
                    "mediaId" to id, "title" to media.title,
                    "status" to if (live.blocked) "blocked" else "alreadyOk",
                    "action" to "skip", "reason" to live.evidence,
                    "currentName" to live.currentName, "proposedName" to live.proposedName,
                    "fingerprint" to actual, "sidecars" to live.sidecars,
                )
                continue
            }
            wouldRename += 1
            journal += mapOf(
                "mediaId" to id, "title" to media.title, "status" to "wouldRename", "action" to "stage",
                "reason" to "dry-run 通过；写入仍禁用",
                "currentName" to live.currentName, "proposedName" to live.proposedName,
                "ruleId" to live.ruleId, "confidence" to live.confidence,
                "fingerprint" to actual, "sidecars" to live.sidecars, "collisionRisk" to live.collisionRisk,
            )
        }

        val excluded = run.plan.parameters["excludedMediaIds"].agentStringList
        val outcome = if (wouldRename == 0 && (stale > 0 || missing > 0)) {
            "failed"
        } else if (stale > 0 || missing > 0 || blocked > 0) {
            "partial"
        } else {
            "succeeded"
        }
        return linkedMapOf(
            "outcome" to outcome,
            "summary" to "命名 dry-run 完成：将改名 $wouldRename 项，指纹失效 $stale 项，" +
                "已排除 ${excluded.size} 项，缺失 $missing 项，拦截 $blocked 项。未执行任何文件改名或移动。",
            "writeEnabled" to false,
            "readOnly" to true,
            "planned" to ids.size,
            "wouldRename" to wouldRename,
            "stale" to stale,
            "missing" to missing,
            "blocked" to blocked,
            "excludedCount" to excluded.size,
            "excludedMediaIds" to excluded,
            "journal" to journal,
            "verified" to true,
            "verifiedAt" to verifiedAt,
        )
    }

    // MARK: 候选筛选

    private suspend fun unwatchedCandidates(media: List<Media>): List<Media> {
        val progressByMedia = progressRepository.getAll()
        val cutoff = System.currentTimeMillis() - LONG_UNWATCHED_DAYS * 86_400_000L
        return media.filter { item ->
            val progress = progressByMedia[item.id]
            val addedAt = MediaLibraryBrowser.parseDateMillis(item.dateAdded)
            val oldEnough = if (addedAt > 0L) addedAt < cutoff else true
            val watchedLongAgo = progress?.let { it.updatedAtEpochMs < cutoff } ?: true
            if (!oldEnough) return@filter false
            if (progress == null) return@filter true
            (progress.positionMs <= 0 && watchedLongAgo) || (!progress.completed && watchedLongAgo)
        }
    }

    private fun duplicateCandidates(media: List<Media>): List<Media> {
        val groups = LinkedHashMap<String, MutableList<Media>>()
        for (item in media) {
            val hash = item.fileHash?.trim()?.lowercase().orEmpty()
            if (hash.isEmpty()) continue
            groups.getOrPut(hash) { mutableListOf() } += item
        }
        return groups.values.filter { it.size > 1 }.flatten()
    }

    private suspend fun collectionCandidates(media: List<Media>, query: String): List<Media> {
        val normalized = query.trim().lowercase()
        if (normalized.isEmpty()) return media

        val requiresUnwatched = unwatchedToken.containsMatchIn(normalized)
        var stripped = unwatchedToken.replace(normalized, " ")
        stripped = collectionJoiners.replace(stripped, " ")
        val terms = stripped.split(whitespace).filter { it.isNotEmpty() }
        val progressByMedia = if (requiresUnwatched) progressRepository.getAll() else emptyMap()

        return media.filter { item ->
            val haystack = listOf(item.title, item.overview.orEmpty(), item.genres.joinToString(" "), item.path)
                .joinToString(" ")
                .lowercase()
            if (!terms.all { haystack.contains(it) }) return@filter false
            if (requiresUnwatched) {
                val progress = progressByMedia[item.id]
                if (progress != null && progress.positionMs > 0) return@filter false
            }
            true
        }
    }

    private fun subtitleCandidates(media: List<Media>, query: String): List<Media> = media.filter { item ->
        if (!matchesMediaQuery(item, query)) return@filter false
        val path = AgentMediaPath.localPath(item) ?: return@filter false
        if (AgentMediaPath.dottedExtension(path) !in supportedVideoExtensions) return@filter false
        if (!File(path).exists()) return@filter false
        AgentSidecarSubtitles.findForLocalVideo(path).isEmpty()
    }

    private suspend fun metadataRematchCandidates(
        media: List<Media>,
        query: String,
        matches: MutableList<JsonObject>,
    ): List<Media> {
        val normalizedQuery = query.trim()
        if (normalizedQuery.isEmpty()) throw AgentPlanError("修正元数据前，请明确提供影片或剧集名称")
        val finder = metadataCandidateFinder ?: throw AgentPlanError("TMDB 元数据候选服务不可用")

        val terms = normalizedQuery.lowercase().split(whitespace).filter { it.isNotEmpty() }
        val candidates = ArrayList<Media>()
        for (item in media) {
            val haystack = listOf(item.title, item.year, item.path, item.fullPath.orEmpty())
                .joinToString(" ")
                .lowercase()
            if (!terms.all { haystack.contains(it) }) continue
            val candidate = finder(item, normalizedQuery) ?: continue
            candidates += item
            matches += AgentJson.obj(
                "mediaId" to item.id,
                "sourceTitle" to item.title,
                "sourceYear" to item.year,
                "tmdbId" to candidate.tmdbId,
                "type" to candidate.type.rawValue,
                "title" to candidate.title,
                "year" to candidate.year,
                "confidence" to candidate.confidence,
            )
            if (candidates.size >= METADATA_REMATCH_BATCH_LIMIT) break
        }
        return candidates
    }

    private suspend fun intelligenceRepairCandidates(media: List<Media>, query: String): List<Media> {
        val candidates = ArrayList<Media>()
        for (item in media) {
            if (!matchesMediaQuery(item, query)) continue
            if (!indexer.assess(item).needsRepair) continue
            candidates += item
            if (candidates.size >= INTELLIGENCE_REPAIR_BATCH_LIMIT) break
        }
        return candidates
    }

    private fun namingCandidates(
        media: List<Media>,
        query: String,
        proposalsOut: MutableList<JsonObject>,
    ): List<Media> {
        val needle = query.trim().lowercase()
        val scoped = if (needle.isEmpty()) media else media.filter { it.title.lowercase().contains(needle) }
        val proposals = MediaNamingAdvisor.scan(scoped, limit = 50)
        val byId = HashMap<String, Media>()
        for (item in scoped) byId.getOrPut(item.id) { item }
        val candidates = ArrayList<Media>()
        for (proposal in proposals) {
            // 计划只携带可执行的改名建议；被拦截的条目仅供体检查看。
            val item = byId[proposal.mediaId] ?: continue
            if (!proposal.needsRename) continue
            candidates += item
            proposalsOut += proposal.toJson().agentWith(
                "mediaId" to proposal.mediaId,
                "fingerprint" to MediaNamingAdvisor.fingerprint(item, proposal),
            )
        }
        return candidates
    }

    private suspend fun reobserveNamingPlan(run: AgentPlanRun): AgentPlan {
        val params = run.plan.parameters
        val excluded = params["excludedMediaIds"].agentStringList.toSet()
        val kept = ArrayList<JsonObject>()
        val stale = ArrayList<Map<String, Any?>>()
        val preview = ArrayList<AgentPlanPreviewItem>()

        for (snapshot in params["namingProposals"].agentObjectList) {
            val mediaId = snapshot["mediaId"].agentString.orEmpty()
            if (mediaId.isEmpty() || mediaId in excluded) continue
            val media = mediaRepository.findById(mediaId)
            if (media == null) {
                stale += mapOf(
                    "mediaId" to mediaId,
                    "title" to (snapshot["title"].agentString ?: mediaId),
                    "reason" to "媒体记录已不存在",
                )
                continue
            }
            val live = MediaNamingAdvisor.propose(media)
            if (!live.needsRename) {
                stale += mapOf("mediaId" to mediaId, "title" to media.title, "reason" to "当前文件名已符合建议或身份不足")
                continue
            }
            val expected = snapshot["fingerprint"].agentString.orEmpty()
            val actual = MediaNamingAdvisor.fingerprint(media, live)
            if (expected.isNotEmpty() && expected != actual) {
                stale += mapOf(
                    "mediaId" to mediaId, "title" to media.title, "reason" to "路径、大小或修改时间已变化，需重新观察",
                    "currentName" to live.currentName, "proposedName" to live.proposedName,
                )
                continue
            }
            val refreshed = live.toJson().agentWith("mediaId" to mediaId, "fingerprint" to actual)
            kept += refreshed
            preview += AgentPlanPreviewItem(
                title = media.title,
                detail = namingPreviewDetail(refreshed),
                mediaId = mediaId,
            )
        }

        val keptIds = kept.mapNotNull { it["mediaId"].agentString }.filter { it.isNotEmpty() }
        return run.plan.copy(
            description = description(
                AgentPlanOperation.NAMING_DRY_RUN,
                kept.size,
                params["query"].agentString.orEmpty(),
                "",
            ),
            preview = preview,
            parameters = params.agentWith(
                "mediaIds" to keptIds,
                "namingProposals" to JsonArray(kept),
                "staleOnConfirm" to stale,
                "snapshotCount" to kept.size,
                "writeEnabled" to false,
                "lastReobservedAt" to FilmlyDateCoding.nowString(),
            ),
        )
    }

    // MARK: 文案与判定

    private suspend fun verifyMetadataMatch(
        mediaId: String,
        tmdbId: Int,
        type: MediaType,
        candidateTitle: String,
    ): Boolean {
        val direct = mediaRepository.findById(mediaId)
        if (direct != null && matchesTmdb(direct, tmdbId, type)) return true
        // 剧集重新匹配可能合并旧的分季行，原始行会消失，此时改为验证合并后的规范剧集行。
        val normalizedCandidate = AgentMetadataMatchCandidate.normalizeTitle(candidateTitle)
        return mediaRepository.fetchAllRaw().any { item ->
            matchesTmdb(item, tmdbId, type) &&
                (normalizedCandidate.isEmpty() ||
                    AgentMetadataMatchCandidate.normalizeTitle(item.title) == normalizedCandidate)
        }
    }

    private fun description(
        operation: AgentPlanOperation,
        count: Int,
        query: String,
        collectionName: String,
    ): String {
        val trimmedQuery = query.trim()
        return when (operation) {
            AgentPlanOperation.BATCH_SUBTITLES ->
                "将为 $count 个缺少 $subtitleTargetLanguage 可搜索文本字幕的本地视频生成字幕缓存，不改写原视频文件。"

            AgentPlanOperation.FIND_DUPLICATES -> "发现 $count 个可能重复的媒体条目，只生成报告，不删除文件。"
            AgentPlanOperation.INSPECT_LOW_QUALITY -> "发现 $count 个疑似低画质媒体，只生成报告，不移动文件。"
            AgentPlanOperation.SMART_COLLECTION ->
                "将创建“$collectionName”，包含 $count 个媒体条目，规则：${trimmedQuery.ifEmpty { "当前筛选结果" }}。"

            AgentPlanOperation.REMATCH_METADATA ->
                "将把 $count 个明确选中的本地条目匹配到预览中的 TMDB 候选；" +
                    "每批最多 $METADATA_REMATCH_BATCH_LIMIT 项，模糊候选不会进入计划。"

            AgentPlanOperation.REBUILD_INTELLIGENCE_INDEX ->
                "将重新建立并验证 $count 个本地媒体的 AI 索引；每批最多 " +
                    "$INTELLIGENCE_REPAIR_BATCH_LIMIT 项，不修改核心媒体库。"

            AgentPlanOperation.LIST_UNWATCHED -> "发现 $count 个没有观看记录的媒体，只生成清单。"
            AgentPlanOperation.CUSTOM_FILTER ->
                "符合筛选条件的媒体共有 $count 项，查询规则：${trimmedQuery.ifEmpty { "默认全库" }}。"

            AgentPlanOperation.LIBRARY_REPORT -> "媒体库全盘扫描完成，共统计 $count 项媒体数据。"
            AgentPlanOperation.NAMING_DRY_RUN ->
                "将审核 $count 条命名建议（Title (Year) / Show - SxxEyy）。" +
                    "确认前可逐条排除；确认与执行都会按路径/大小/修改时间复核指纹。" +
                    "当前为 dry-run：不会改名、移动文件或重写旁车。"
        }
    }

    companion object {
        const val LONG_UNWATCHED_DAYS = 90
        const val INTELLIGENCE_REPAIR_BATCH_LIMIT = 50
        const val METADATA_REMATCH_BATCH_LIMIT = 10

        private val planSequence = java.util.concurrent.atomic.AtomicLong(0)

        /** 单调递增的微秒级计划序号（同一毫秒内连续生成的计划也不会撞 ID）。 */
        private fun nextPlanSequence(nowEpochMs: Long): Long =
            planSequence.updateAndGet { previous -> maxOf(previous + 1, nowEpochMs * 1000) }

        private val whitespace = Regex("""\s+""")
        private val unwatchedToken = Regex("""未观看|未看|没看|unwatched(?:\s*:\s*true)?""")
        private val collectionJoiners = Regex("""\b(?:and|or)\b|且|以及|并且|genre\s*:""")
        private val supportedVideoExtensions = setOf(".mp4", ".mkv", ".mov", ".m4v", ".avi", ".webm", ".ts", ".m2ts")
        private val lowQualityMarker = Regex(
            """(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])""",
            RegexOption.IGNORE_CASE
        )

        fun describe(error: Throwable): String =
            if (error is AgentPlanError) error.message else AgentModelErrors.describe(error)

        private fun matchesMediaQuery(item: Media, query: String): Boolean {
            val normalized = query.trim().lowercase()
            if (normalized.isEmpty()) return true
            val terms = normalized.split(whitespace).filter { it.isNotEmpty() }
            val haystack = (listOf(item.title, item.year, item.type.rawValue, item.path, item.fullPath.orEmpty()) + item.genres)
                .joinToString(" ")
                .lowercase()
            return terms.all { haystack.contains(it) }
        }

        private fun isLowQuality(item: Media): Boolean {
            val value = "${item.title} ${item.path} ${item.fullPath.orEmpty()}"
            return lowQualityMarker.containsMatchIn(value) || value.lowercase().contains("sd")
        }

        private fun previewDetail(operation: AgentPlanOperation, item: Media): String = when (operation) {
            AgentPlanOperation.BATCH_SUBTITLES -> "本地文件 · 缺少已确认的目标语言文本字幕 · 执行前复核"
            AgentPlanOperation.FIND_DUPLICATES -> "文件指纹：${item.fileHash ?: "未记录"}"
            AgentPlanOperation.INSPECT_LOW_QUALITY -> "文件名/路径包含低分辨率标记"
            AgentPlanOperation.SMART_COLLECTION ->
                (listOf(item.year) + item.genres).filter { it.isNotEmpty() }.joinToString(" · ")

            AgentPlanOperation.REMATCH_METADATA -> "等待明确的 TMDB 候选"
            AgentPlanOperation.REBUILD_INTELLIGENCE_INDEX -> "当前文件的 AI 索引缺失或不完整"
            AgentPlanOperation.LIST_UNWATCHED -> "没有发现观看进度"
            AgentPlanOperation.CUSTOM_FILTER -> buildList {
                add(item.year)
                item.rating?.let { add("⭐ $it") }
                addAll(item.genres)
            }.filter { it.isNotEmpty() }.joinToString(" · ")

            AgentPlanOperation.LIBRARY_REPORT -> "媒体类型: ${item.type.rawValue} · 年份: ${item.year}"
            AgentPlanOperation.NAMING_DRY_RUN -> "命名 dry-run · 确认前可排除"
        }

        private fun metadataPreviewDetail(media: Media, match: JsonObject?): String {
            match ?: return "没有可安全确认的 TMDB 候选"
            val candidateTitle = match["title"].agentString.orEmpty()
            val candidateYear = match["year"].agentString.orEmpty()
            val tmdbId = match["tmdbId"].agentInt?.toString().orEmpty()
            val confidence = match["confidence"].agentString.orEmpty()
            val before = if (media.year.isEmpty()) media.title else "${media.title} (${media.year})"
            val after = if (candidateYear.isEmpty()) candidateTitle else "$candidateTitle ($candidateYear)"
            return "$before → $after · TMDB #$tmdbId" + if (confidence.isEmpty()) "" else " · $confidence"
        }

        private fun namingPreviewDetail(proposal: JsonObject?): String {
            proposal ?: return "命名建议"
            val current = proposal["currentName"].agentString.orEmpty()
            val proposed = proposal["proposedName"].agentString.orEmpty()
            val rule = proposal["ruleId"].agentString.orEmpty()
            val parts = ArrayList<String>()
            if (current.isNotEmpty()) parts += current
            if (proposed.isNotEmpty()) parts += "→ $proposed"
            if (rule.isNotEmpty()) parts += rule
            if (proposal["collisionRisk"].agentBool == true) parts += "冲突风险"
            return parts.joinToString(" · ")
        }

        private fun matchesTmdb(media: Media, tmdbId: Int, type: MediaType): Boolean =
            media.tmdbId == tmdbId && media.type == type

        private fun planTitle(run: AgentPlanRun, mediaId: String): String =
            run.preview.firstOrNull { it.mediaId == mediaId && it.title.isNotBlank() }?.title ?: "已失效媒体"
    }
}
