package com.openfilmly.core.media

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.SqlRow
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.JdkHttpTransport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.net.URI

// ─────────────────────────────────────────────────────────────────────────────
// 媒体库增量自动整理（对应 Flutter `LibraryAutoScanService` 与 Swift `LibraryAutoScanService.swift`）。
// ─────────────────────────────────────────────────────────────────────────────

/** 自动整理的各个步骤，枚举顺序即执行顺序。 */
enum class LibraryAutoScanStep(val rawValue: String) {
    PURGE_JUNK("purgeJunk"),
    PURGE_FAKE_EPISODES("purgeFakeEpisodes"),
    REPAIR_EPISODE_NUMBERS("repairEpisodeNumbers"),
    REMOVE_EXACT_EPISODE_DUPLICATES("removeExactEpisodeDuplicates"),
    RETITLE_DIRTY_TITLES("retitleDirtyTitles"),
    REPAIR_SPLIT_TV_SHOWS("repairSplitTvShows"),
    REPAIR_DUMP_ROOT_SHOWS("repairDumpRootShows"),
    FOLDER_SCAN("folderScan"),
    ENRICH_METADATA("enrichMetadata"),
    CONSOLIDATE_AFTER_REPAIR("consolidateAfterRepair"),
}

typealias LibraryAutoScanStepObserver = suspend (LibraryAutoScanStep, Int) -> Unit

/** 一次增量自动整理的汇总（对应 Flutter `AutoScanResult`）。 */
data class LibraryAutoScanResult(
    var scannedFiles: Int = 0,
    var importedItems: Int = 0,
    var enrichedItems: Int = 0,
    var skipped: Boolean = true,
    var purgedJunkItems: Int = 0,
    var purgedFakeEpisodes: Int = 0,
    var repairedEpisodeNumbers: Int = 0,
    var removedDuplicateEpisodes: Int = 0,
    var retitledDirtyTitles: Int = 0,
    var repairedSplitShows: Int = 0,
    var repairedDumpShows: Int = 0,
    var failureMessage: String? = null,
) {
    /** 全部「整理」动作的合计。 */
    val retitledItems: Int
        get() = retitledDirtyTitles +
            purgedJunkItems +
            purgedFakeEpisodes +
            repairedEpisodeNumbers +
            removedDuplicateEpisodes +
            repairedSplitShows +
            repairedDumpShows

    val hasChanges: Boolean
        get() = importedItems > 0 || enrichedItems > 0 || retitledItems > 0
}

/** 一轮元数据补全要处理哪些条目（[LibraryAutoScanService.planEnrichment] 的结果，不联网）。 */
data class LibraryEnrichmentPlan(
    val apiKey: String,
    /** 缺海报、并且现在该去匹配的条目。 */
    val dueIds: List<String>,
    /** 缺海报、但之前匹配失败过且还在退避期内，这一轮跳过的条目数。 */
    val skippedByBackoff: Int,
)

/**
 * 媒体库增量自动整理服务：
 * 1. `runLocalPhase`：库内整理 + 可选本地目录重扫，只读写本机数据，秒级完成；
 * 2. `planEnrichment` + `enrich`：联网补全元数据，适合放到后台并分批刷新界面。
 */
class LibraryAutoScanService(
    private val appDatabase: AppDatabase,
    private val mediaRepository: MediaRepository = MediaRepository(appDatabase),
    private val episodeRepository: EpisodeRepository = EpisodeRepository(appDatabase),
    private val scanner: LibraryScannerService = LibraryScannerService(mediaRepository, episodeRepository),
    private val enricher: (suspend (List<String>, String, LlmClient?, Boolean) -> LibraryMetadataSyncResult)? = null,
    private val llmClientProvider: (AppConfig) -> LlmClient? = { config ->
        runCatching { LlmClientFactory.createActive(config.effectiveLlmSettings, JdkHttpTransport()) }.getOrNull()
    },
    private val http: HttpTransport = JdkHttpTransport(),
    private val metadataSyncProvider: (AppConfig) -> LibraryMetadataSyncService = { config ->
        LibraryMetadataSyncService(
            mediaRepository = mediaRepository,
            episodeRepository = episodeRepository,
            tmdbService = TmdbMetadataService.configured(
                http = http,
                apiBaseUrl = config.tmdbApiBaseUrl,
                imageBaseUrl = config.tmdbImageBaseUrl,
            ),
            http = http,
        )
    },
    private val matchMemory: MetadataMatchMemory = MetadataMatchMemory(appDatabase),
    private val mutationLock: LibraryMutationLock = LibraryMutationLock(),
    private val behavior: Behavior = Behavior.HARDENED,
) {
    /** 与 Flutter 原实现的差异开关。 */
    enum class Behavior {
        /** 默认：修复会误删数据或每轮重复改写同一批条目的问题，保证连续两轮第二轮为 no-op。 */
        HARDENED,
        /** 与 Flutter 原实现完全一致，仅用于对照测试。 */
        FLUTTER_EXACT,
    }

    private val hardened: Boolean
        get() = behavior == Behavior.HARDENED

    /** 两个阶段一次跑完（对应 Flutter `run`）。不抛错：失败原因写进 `failureMessage`。 */
    suspend fun run(
        config: AppConfig,
        llmClient: LlmClient? = null,
        aiEntitled: Boolean = false,
        stepObserver: LibraryAutoScanStepObserver? = null,
    ): LibraryAutoScanResult {
        val result = runLocalPhase(config = config, stepObserver = stepObserver)
        if (result.failureMessage != null) return result
        try {
            val plan = planEnrichment(config = config)
            if (plan != null) {
                if (plan.dueIds.isNotEmpty()) {
                    val syncResult = enrich(
                        plan = plan,
                        config = config,
                        llmClient = llmClient,
                        aiEntitled = aiEntitled,
                    )
                    result.enrichedItems = syncResult.updatedItems
                }
                stepObserver?.invoke(LibraryAutoScanStep.ENRICH_METADATA, result.enrichedItems)
            }
        } catch (_: CancellationException) {
            result.failureMessage = "已取消"
        } catch (error: Throwable) {
            result.failureMessage = error.message?.takeIf { it.isNotBlank() } ?: error.toString()
        }
        return result
    }

    /** 第一阶段：库内整理 + 可选的本地目录重扫。只读写本机数据，不联网。 */
    suspend fun runLocalPhase(
        config: AppConfig,
        stepObserver: LibraryAutoScanStepObserver? = null,
    ): LibraryAutoScanResult = mutationLock.withLock {
        val result = LibraryAutoScanResult()
        try {
            performLocalPhase(config = config, stepObserver = stepObserver, result = result)
        } catch (_: CancellationException) {
            result.failureMessage = "已取消"
        } catch (error: Throwable) {
            result.failureMessage = error.message?.takeIf { it.isNotBlank() } ?: error.toString()
        }
        result
    }

    /** 第二阶段的准备：找出缺海报、并且现在该去匹配的条目。不联网；未配置 TMDB Key 且无离线目录时返回 `null`。 */
    suspend fun planEnrichment(
        config: AppConfig,
        retryPolicy: MetadataMatchRetryPolicy = MetadataMatchRetryPolicy.RESPECT_BACKOFF,
    ): LibraryEnrichmentPlan? {
        val apiKey = config.tmdbApiKey.trim()
        val syncService = metadataSyncProvider(config)
        if (apiKey.isEmpty() && syncService.offlineCatalog == null) return null
        val missing = mediaRepository.idsWithoutPoster()
        if (missing.isEmpty()) {
            return LibraryEnrichmentPlan(apiKey = apiKey, dueIds = emptyList(), skippedByBackoff = 0)
        }
        val filtered = runCatching {
            syncService.mediaIdsDueForMatching(
                mediaIds = missing,
                apiKey = apiKey,
                memory = matchMemory,
                retryPolicy = retryPolicy,
            )
        }.getOrNull()
        return LibraryEnrichmentPlan(
            apiKey = apiKey,
            dueIds = filtered?.first ?: missing,
            skippedByBackoff = filtered?.second ?: 0,
        )
    }

    /** 第二阶段：为 [plan] 里的条目联网补全元数据。 */
    suspend fun enrich(
        plan: LibraryEnrichmentPlan,
        config: AppConfig,
        llmClient: LlmClient? = null,
        aiEntitled: Boolean = false,
        retryPolicy: MetadataMatchRetryPolicy = MetadataMatchRetryPolicy.RESPECT_BACKOFF,
        batchSize: Int = 10,
        posterPrefetcher: (suspend (String) -> Unit)? = null,
        onBatch: (suspend (MetadataEnrichProgress) -> Unit)? = null,
    ): LibraryMetadataSyncResult {
        if (plan.dueIds.isEmpty()) {
            return LibraryMetadataSyncResult(
                total = 0,
                enriched = 0,
                failed = 0,
                skipped = plan.skippedByBackoff,
            )
        }
        val effectiveClient = if (aiEntitled) (llmClient ?: llmClientProvider(config)) else null
        enricher?.let { custom ->
            return custom(plan.dueIds, plan.apiKey, effectiveClient, aiEntitled)
        }
        return metadataSyncProvider(config).enrich(
            mediaIds = plan.dueIds,
            apiKey = plan.apiKey,
            llmClient = effectiveClient,
            aiEntitled = aiEntitled,
            options = MetadataEnrichOptions(
                memory = matchMemory,
                retryPolicy = retryPolicy,
                mutationLock = mutationLock,
                batchSize = batchSize,
                onBatch = onBatch,
                posterPrefetcher = posterPrefetcher,
            ),
        )
    }

    private suspend fun performLocalPhase(
        config: AppConfig,
        stepObserver: LibraryAutoScanStepObserver?,
        result: LibraryAutoScanResult,
    ) {
        appDatabase.ensureInitialized()
        // 「新增」只统计这一轮开始时还不在库里的条目。
        val knownIds = mediaRepository.allIds().toMutableSet()

        // 先做库内整理：即使没有配置本地目录也执行，SMB / WebDAV 导入的条目同样受益。
        val passes = if (hardened) MAX_HYGIENE_PASSES else 1
        for (pass in 0 until passes) {
            val changes = runHygienePass(result = result, stepObserver = stepObserver)
            if (changes == 0) break
        }

        // 本地目录重扫是可选的：SMB / WebDAV 库通常没有 selectedFolders。
        val didFolderScan = config.autoScanOnStartup && config.selectedFolders.isNotEmpty()
        result.skipped = !didFolderScan
        if (didFolderScan) {
            knownIds.addAll(mediaRepository.allIds())
            val scanResult = scanner.scanFolders(config.selectedFolders)
            result.scannedFiles = scanResult.totalFiles
            result.importedItems = (scanResult.importedMediaIds.toSet() - knownIds).size
            stepObserver?.invoke(LibraryAutoScanStep.FOLDER_SCAN, result.importedItems)
            currentCoroutineContext().ensureActive()
        }

        // 配置了 TMDB Key 时，合并留给补全阶段结束时做；没有 TMDB 也要在修复后按标题再合并一次。
        val hasTmdbKey = config.tmdbApiKey.trim().isNotEmpty()
        if (!hasTmdbKey && (result.repairedSplitShows > 0 || result.repairedDumpShows > 0)) {
            val merged = mediaRepository.consolidateAllTvShows(episodeRepository)
            stepObserver?.invoke(LibraryAutoScanStep.CONSOLIDATE_AFTER_REPAIR, merged)
        }
    }

    private suspend fun runHygienePass(
        result: LibraryAutoScanResult,
        stepObserver: LibraryAutoScanStepObserver?,
    ): Int {
        val purged = purgeJunk()
        result.purgedJunkItems += purged
        stepObserver?.invoke(LibraryAutoScanStep.PURGE_JUNK, purged)
        currentCoroutineContext().ensureActive()

        val fakeEpisodes = purgeFakeEpisodes()
        result.purgedFakeEpisodes += fakeEpisodes
        stepObserver?.invoke(LibraryAutoScanStep.PURGE_FAKE_EPISODES, fakeEpisodes)
        currentCoroutineContext().ensureActive()

        val repairedEpisodes = repairEpisodeNumbers()
        result.repairedEpisodeNumbers += repairedEpisodes
        stepObserver?.invoke(LibraryAutoScanStep.REPAIR_EPISODE_NUMBERS, repairedEpisodes)
        currentCoroutineContext().ensureActive()

        val duplicateEpisodes = removeExactEpisodeDuplicates()
        result.removedDuplicateEpisodes += duplicateEpisodes
        stepObserver?.invoke(LibraryAutoScanStep.REMOVE_EXACT_EPISODE_DUPLICATES, duplicateEpisodes)
        currentCoroutineContext().ensureActive()

        val retitled = retitleDirtyTitles()
        result.retitledDirtyTitles += retitled
        stepObserver?.invoke(LibraryAutoScanStep.RETITLE_DIRTY_TITLES, retitled)
        currentCoroutineContext().ensureActive()

        val repaired = repairSplitTvShows()
        result.repairedSplitShows += repaired
        stepObserver?.invoke(LibraryAutoScanStep.REPAIR_SPLIT_TV_SHOWS, repaired)
        currentCoroutineContext().ensureActive()

        val dumpFixed = repairDumpRootShows()
        result.repairedDumpShows += dumpFixed
        stepObserver?.invoke(LibraryAutoScanStep.REPAIR_DUMP_ROOT_SHOWS, dumpFixed)
        currentCoroutineContext().ensureActive()

        return purged + fakeEpisodes + repairedEpisodes + duplicateEpisodes + retitled + repaired + dumpFixed
    }

    // ── 步骤 1：垃圾行 ──

    /** 删除来源路径是系统垃圾的条目（如 macOS `._` AppleDouble 伴生文件、回收站、样片）。 */
    suspend fun purgeJunk(): Int {
        var purged = 0
        for (media in browseRaw()) {
            val path = media.fullPath ?: media.path
            if (path.isNotEmpty() && MediaLibraryEntryFactory.isJunkPath(path)) {
                mediaRepository.deleteById(media.id)
                purged += 1
            }
        }
        return purged
    }

    // ── 步骤 2：占位分集 ──

    /** 删除路径是媒体 id（`tv:smb:…`）而不是真实视频文件的占位分集；加固模式下跳过 Emby 剧集与分集。 */
    suspend fun purgeFakeEpisodes(): Int {
        var removed = 0
        for (show in browseRaw(MediaType.TV)) {
            if (hardened && isEmbyBacked(show)) continue
            for (episode in rawEpisodes(show.id)) {
                if (hardened && isEmbyEpisode(episode)) continue
                val path = episode.path.trim()
                val full = episode.fullPath.orEmpty().trim()
                val looksFake =
                    MediaLibraryEntryFactory.isJunkPath(path) ||
                        (full.isNotEmpty() && MediaLibraryEntryFactory.isJunkPath(full)) ||
                        path.startsWith("tv:") ||
                        full.startsWith("tv:") ||
                        (!MediaLibraryEntryFactory.isVideoPath(path) &&
                            !path.startsWith("smb://") &&
                            !path.startsWith("/") &&
                            !MediaLibraryEntryFactory.isVideoPath(full) &&
                            !full.startsWith("smb://") &&
                            !full.startsWith("/"))
                if (!looksFake) continue
                episodeRepository.deleteById(episode.id)
                removed += 1
            }
        }
        return removed
    }

    // ── 步骤 3：分集号 ──

    /** 文件名解析规则更新后重新解析旧的分集行。 */
    suspend fun repairEpisodeNumbers(): Int {
        var repaired = 0
        for (show in browseRaw(MediaType.TV)) {
            if (hardened && isEmbyBacked(show)) continue
            for (episode in rawEpisodes(show.id)) {
                if (hardened && isEmbyEpisode(episode)) continue
                val candidatePath = logicalMediaPath(episode.fullPath ?: episode.path)
                if (candidatePath.isEmpty()) continue
                val parsed = MediaLibraryEntryFactory.fromLocalPath(candidatePath)
                val parsedEpisode = parsed.episodes.firstOrNull()
                if (parsed.media.type != MediaType.TV || parsedEpisode == null) continue
                if (parsedEpisode.seasonNumber == episode.seasonNumber &&
                    parsedEpisode.episodeNumber == episode.episodeNumber
                ) {
                    continue
                }
                episodeRepository.upsert(
                    Episode(
                        id = episode.id,
                        showId = show.id,
                        seasonNumber = parsedEpisode.seasonNumber,
                        episodeNumber = parsedEpisode.episodeNumber,
                        title = episode.title.ifEmpty { parsedEpisode.title },
                        path = episode.path,
                        fullPath = episode.fullPath ?: parsedEpisode.fullPath,
                        dateAdded = episode.dateAdded,
                    )
                )
                repaired += 1
            }
        }
        return repaired
    }

    // ── 步骤 4：重复分集 ──

    /** 删除指向同一个物理文件的重复分集行。 */
    suspend fun removeExactEpisodeDuplicates(): Int {
        appDatabase.ensureInitialized()
        val rows = appDatabase.driver.query("SELECT * FROM episodes ORDER BY date_added ASC, rowid ASC;")
        val kept = LinkedHashMap<String, Episode>()
        var removed = 0
        for (row in rows) {
            val episode = mapEpisode(row)
            val key = listOf(
                episode.showId,
                episode.seasonNumber.toString(),
                episode.episodeNumber.toString(),
                episode.path,
                episode.fullPath.orEmpty(),
            ).joinToString("\u0000")
            val previous = kept[key]
            if (previous == null) {
                kept[key] = episode
                continue
            }
            val preferred = if (episodeQuality(episode) > episodeQuality(previous)) episode else previous
            val duplicate = if (preferred.id == episode.id) previous else episode
            episodeRepository.deleteById(duplicate.id)
            kept[key] = preferred
            removed += 1
        }
        return removed
    }

    // ── 步骤 5：脏标题 ──

    /** 为没有 TMDB 元数据的电影条目从文件名重新推导标题；剧集与已匹配 TMDB 的条目不改。 */
    suspend fun retitleDirtyTitles(): Int {
        var changed = 0
        for (media in browseRaw()) {
            if (media.tmdbId != null) continue
            if (media.type == MediaType.TV) continue
            if (!MediaLibraryEntryFactory.titleLooksDirty(media.title)) continue
            val path = media.fullPath ?: media.path
            if (path.isEmpty()) continue

            val fresh = MediaLibraryEntryFactory.fromLocalPath(path).media
            if (fresh.title.isNotEmpty() && fresh.title != media.title) {
                mediaRepository.upsert(
                    media.copy(
                        title = fresh.title,
                        year = media.year.ifEmpty { fresh.year },
                        lastUpdated = "",
                    )
                )
                changed += 1
            }
        }
        return changed
    }

    // ── 步骤 6：被拆散的剧集 ──

    /**
     * 当存量标题只是季标记（`S05`），或存量 fullPath 仍指向季目录（`…/S01.第一季`）时，
     * 用分集文件路径重建剧集标题，然后按标题 / TMDB id 合并。
     *
     * 加固模式重要业务规则：若条目已经匹配 TMDB（`show.tmdbId != null`）且路径未被拆散（`!pathLooksSplit`）
     * 且标题非弱季标记（`!titleIsWeak`），保留已匹配的 TMDB/人工标题（如「人生切割术」「曼达洛人」），不退回目录名。
     */
    suspend fun repairSplitTvShows(): Int {
        var retitled = 0
        for (show in browseRaw(MediaType.TV)) {
            if (hardened && isEmbyBacked(show)) continue
            val episodes = dedupedEpisodes(show.id)
            if (episodes.isEmpty()) continue

            var recoveredTitle: String? = null
            var recoveredFullPath: String? = null
            for (episode in episodes) {
                val candidatePath = logicalMediaPath(episode.fullPath ?: episode.path)
                if (candidatePath.isEmpty()) continue
                val parsed = MediaLibraryEntryFactory.fromLocalPath(candidatePath)
                if (parsed.media.type != MediaType.TV) continue
                if (parsed.media.title.isEmpty()) continue
                if (isWeakSeasonTitle(parsed.media.title)) continue
                recoveredTitle = parsed.media.title
                recoveredFullPath = parsed.media.fullPath ?: parsed.media.path
                break
            }
            if (recoveredTitle == null) continue

            val titleIsWeak = isWeakSeasonTitle(show.title)
            var pathLooksSplit = looksLikeSeasonFullPath(show.fullPath.orEmpty())
            if (hardened && pathLooksSplit && isSameDirectory(recoveredFullPath ?: show.fullPath, show.fullPath)) {
                pathLooksSplit = false
            }
            val titleMatches = recoveredTitle == show.title || (hardened && isSameShowTitle(recoveredTitle, show.title))
            // 加固：已和 TMDB 匹配上的剧集（例如「人生切割术」「曼达洛人」），只要路径未被拆散且标题本身不是弱季标记，
            // 自动整理时保留已匹配的 TMDB/人工标题，不再退回目录名。
            val keepCuratedTmdbTitle = hardened && show.tmdbId != null && !pathLooksSplit && !titleIsWeak
            if ((titleMatches && !pathLooksSplit && !titleIsWeak) || keepCuratedTmdbTitle) {
                continue
            }

            val dropStaleMatch = pathLooksSplit || titleIsWeak
            mediaRepository.upsert(
                Media.fromStored(
                    id = show.id,
                    title = recoveredTitle,
                    year = show.year,
                    type = show.type.rawValue,
                    path = show.path,
                    fullPath = recoveredFullPath ?: show.fullPath,
                    posterPath = if (dropStaleMatch) null else show.posterPath,
                    rating = if (dropStaleMatch) null else show.rating,
                    details = if (dropStaleMatch) detailsWithoutTmdb(show.detailsJson) else show.detailsJson,
                    fileHash = show.fileHash,
                    dateAdded = show.dateAdded,
                    lastUpdated = "",
                    isFavorite = show.isFavorite,
                )
            )
            retitled += 1
        }

        val merged = mediaRepository.consolidateAllTvShows(episodeRepository)
        return retitled + merged
    }

    // ── 步骤 7：下载目录伪剧集 ──

    /** 把被错误挂在「下载目录伪剧集」（aria2-downloads、btsync-data…）下面的分集迁回各自的剧集。 */
    suspend fun repairDumpRootShows(): Int {
        var fixed = 0
        for (show in browseRaw(MediaType.TV)) {
            if (hardened && isEmbyBacked(show)) continue
            val pathLeaf = lastPathComponent(show.fullPath ?: show.path)
            val isDump = MediaLibraryEntryFactory.isDumpOrInboxFolderName(show.title) ||
                MediaLibraryEntryFactory.isDumpOrInboxFolderName(pathLeaf)
            if (!isDump) continue

            val episodes = dedupedEpisodes(show.id)
            if (episodes.isEmpty()) {
                mediaRepository.deleteById(show.id)
                fixed += 1
                continue
            }

            val rehomedTo = LinkedHashSet<String>()
            val toProcess = if (hardened) rawEpisodes(show.id) else episodes
            for (episode in toProcess) {
                val raw = if (episode.path.startsWith("smb://")) episode.path else (episode.fullPath ?: episode.path)
                val candidatePath = logicalMediaPath(raw)
                if (candidatePath.isEmpty()) continue

                val parsed = MediaLibraryEntryFactory.fromLocalPath(candidatePath)
                val parsedEpisode = parsed.episodes.firstOrNull()
                if (parsed.media.type != MediaType.TV || parsedEpisode == null) continue
                if (MediaLibraryEntryFactory.isDumpOrInboxFolderName(parsed.media.title)) continue
                if (isWeakSeasonTitle(parsed.media.title)) continue

                if (hardened && parsed.media.id == show.id) {
                    rehomedTo += show.id
                    continue
                }

                val existingTarget = mediaRepository.findById(parsed.media.id)
                if (!(hardened && existingTarget != null)) {
                    val newShow = Media.fromStored(
                        id = parsed.media.id,
                        title = parsed.media.title,
                        year = parsed.media.year,
                        type = parsed.media.type.rawValue,
                        path = parsed.media.path,
                        fullPath = parsed.media.fullPath ?: parsed.media.path,
                        posterPath = null,
                        rating = null,
                        details = show.detailsJson ?: parsed.media.detailsJson,
                        fileHash = null,
                        dateAdded = "",
                        lastUpdated = "",
                        isFavorite = existingTarget?.isFavorite ?: false,
                    )
                    mediaRepository.upsert(newShow)
                }
                episodeRepository.upsert(
                    Episode(
                        id = episode.id,
                        showId = parsed.media.id,
                        seasonNumber = parsedEpisode.seasonNumber,
                        episodeNumber = parsedEpisode.episodeNumber,
                        title = episode.title.ifEmpty { parsedEpisode.title },
                        path = episode.path,
                        fullPath = episode.fullPath ?: parsedEpisode.fullPath,
                        dateAdded = episode.dateAdded,
                    )
                )
                rehomedTo += parsed.media.id
                fixed += 1
            }

            if (show.id !in rehomedTo) {
                if (dedupedEpisodes(show.id).isEmpty()) {
                    mediaRepository.deleteById(show.id)
                }
            }
        }

        if (fixed > 0) {
            mediaRepository.consolidateAllTvShows(episodeRepository)
        }
        return fixed
    }

    // ── 仓库查询辅助 ──

    private suspend fun browseRaw(type: MediaType? = null): List<Media> {
        val items = mediaRepository.fetchAllRaw().let { all ->
            if (type != null) all.filter { it.type == type } else all
        }
        return items.sortedWith { lhs, rhs ->
            val l = lhs.title.lowercase()
            val r = rhs.title.lowercase()
            val cmp = l.compareTo(r)
            if (cmp != 0) cmp else lhs.id.compareTo(rhs.id)
        }
    }

    private suspend fun rawEpisodes(showId: String): List<Episode> {
        appDatabase.ensureInitialized()
        val rows = appDatabase.driver.query(
            """
            SELECT * FROM episodes
            WHERE show_id = ?
            ORDER BY season_number ASC, episode_number ASC, rowid ASC;
            """.trimIndent(),
            listOf(SqlValue.of(showId)),
        )
        return rows.map(::mapEpisode)
    }

    private suspend fun dedupedEpisodes(showId: String): List<Episode> {
        val order = mutableListOf<String>()
        val unique = LinkedHashMap<String, Episode>()
        for (episode in rawEpisodes(showId)) {
            val key = "${episode.seasonNumber}:${episode.episodeNumber}"
            val current = unique[key]
            if (current != null) {
                if (episodeQuality(episode) > episodeQuality(current)) {
                    unique[key] = episode
                }
            } else {
                unique[key] = episode
                order += key
            }
        }
        return order.mapNotNull { unique[it] }
    }

    private fun mapEpisode(row: SqlRow): Episode = Episode(
        id = row.requiredString("id"),
        showId = row.requiredString("show_id"),
        seasonNumber = row.requiredInt("season_number", 1),
        episodeNumber = row.requiredInt("episode_number", 1),
        title = row.requiredString("title"),
        path = row.requiredString("path"),
        fullPath = row.string("full_path"),
        dateAdded = row.requiredString("date_added"),
    )

    companion object {
        private const val MAX_HYGIENE_PASSES = 4

        private val autoScanJson = Json { ignoreUnknownKeys = true; isLenient = true }

        private val episodeQualityVideoExtensions = setOf(
            ".mp4", ".mkv", ".avi", ".mov", ".m4v", ".wmv", ".flv", ".webm", ".ts", ".m2ts",
        )

        private val bareSeasonOrEpisodeTitlePattern = Regex(
            """^(?:s[0-9]{1,2}(?:e[0-9]{1,2})?|season\s*[0-9]+|第[一二三四五六七八九十百0-9]+季)$""",
            RegexOption.IGNORE_CASE,
        )
        private val leftoverSeasonTitlePattern = Regex(
            """(?:^|[\s._\-])(?:s[0-9]{1,2}|season\s*[0-9]+|第[一二三四五六七八九十百0-9]+季)$""",
            RegexOption.IGNORE_CASE,
        )
        private val seasonFolderNamePattern = Regex(
            """^(?:s[0-9]{1,2}e[0-9]{1,2}|s[0-9]{1,2}(?:[.\-_\s].*)?|season\s*[0-9]+|第[一二三四五六七八九十百0-9]+季)$""",
            RegexOption.IGNORE_CASE,
        )
        private val releaseStyleSeasonFolderPattern = Regex(
            """[\s._\-]s[0-9]{1,2}(?!\s*e\s*[0-9])[\s._\-].*(?:[0-9]{3,4}p|4k|uhd|bluray|blu-ray|web-?dl|webrip|hdtv|remux|x26[45]|h\.?26[45]|hevc|dts|ac3|10bit)""",
            RegexOption.IGNORE_CASE,
        )

        /** 旧版本产生重复行时，优先保留真实可播放的文件，而不是过期生成行或 AppleDouble 伴生文件。 */
        fun episodeQuality(episode: Episode): Int {
            val path = episode.path
            val full = episode.fullPath.orEmpty()
            val source = full.ifEmpty { path }
            val name = MediaLibraryEntryFactory.PosixPath.basename(source)
            if (name.startsWith("._") || name.startsWith(".")) return -100
            if (path.startsWith("tv:") || full.startsWith("tv:")) return -50

            var score = 0
            val ext = MediaLibraryEntryFactory.PosixPath.extension(source).lowercase()
            if (ext.isNotEmpty() && ".$ext" in episodeQualityVideoExtensions) {
                score += 20
            }
            if (path.startsWith("smb://") || path.startsWith("/")) score += 5
            if (full.isNotEmpty()) score += 2
            return score
        }

        fun isWeakSeasonTitle(title: String): Boolean {
            val t = title.trim()
            if (t.isEmpty()) return true
            if (MediaLibraryEntryFactory.isDumpOrInboxFolderName(t)) return true
            if (bareSeasonOrEpisodeTitlePattern.matches(t)) return true
            return leftoverSeasonTitlePattern.containsMatchIn(t)
        }

        fun looksLikeSeasonFullPath(path: String): Boolean {
            val name = lastPathComponent(path)
            if (seasonFolderNamePattern.matches(name)) return true
            return releaseStyleSeasonFolderPattern.containsMatchIn(name)
        }

        private fun isSameShowTitle(lhs: String, rhs: String): Boolean {
            val normalized = LibraryConsolidation.normalizedShowTitle(lhs)
            return normalized.isNotEmpty() && normalized == LibraryConsolidation.normalizedShowTitle(rhs)
        }

        private fun isSameDirectory(lhs: String?, rhs: String?): Boolean {
            fun parts(path: String?) = path.orEmpty().split('/').filter { it.isNotEmpty() }
            return parts(lhs) == parts(rhs)
        }

        private fun lastPathComponent(path: String): String =
            path.split('/').lastOrNull { it.isNotEmpty() }.orEmpty()

        /** 把本地 / smb / webdav 路径规整成本地工厂能解析标题的斜杠路径。 */
        fun logicalMediaPath(raw: String): String {
            var path = raw.trim()
            if (path.isEmpty()) return ""
            if (path.startsWith("smb://")) {
                val withoutScheme = path.removePrefix("smb://")
                val slash = withoutScheme.indexOf('/')
                path = if (slash >= 0) withoutScheme.substring(slash) else withoutScheme
            } else if (path.startsWith("webdav://") || path.startsWith("https://") || path.startsWith("http://")) {
                runCatching { URI(path).rawPath }.getOrNull()?.takeIf { it.isNotEmpty() }?.let { path = it }
            }
            if (!path.startsWith("/")) path = "/$path"
            return path
        }

        /** 清掉属于错误匹配的 tmdbId / 简介 / 背景图等字段，保留播放用的 `source` 以及其它非 TMDB 字段。 */
        fun detailsWithoutTmdb(raw: String?): String? {
            if (raw.isNullOrEmpty()) return raw
            val obj = runCatching { autoScanJson.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return raw
            val filtered = LinkedHashMap(obj)
            for (key in listOf("tmdbId", "overview", "backdrop_path", "backdropPath", "release_date", "releaseDate", "genres")) {
                filtered.remove(key)
            }
            return JsonObject(filtered).toString()
        }

        private fun isEmbyBacked(media: Media): Boolean =
            media.id.startsWith("emby|") || LibraryConsolidation.sourceScope(media).startsWith("emby:")

        private fun isEmbyEpisode(episode: Episode): Boolean =
            episode.id.startsWith("emby-ep|")
    }
}
