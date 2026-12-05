package com.openfilmly.open_filmly.state

import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.media.LibraryAutoScanResult
import com.openfilmly.core.media.LibraryAutoScanService
import com.openfilmly.core.media.LibraryEnrichmentPlan
import com.openfilmly.core.media.LibraryMetadataSyncResult
import com.openfilmly.core.media.LibraryMetadataSyncService
import com.openfilmly.core.media.LibraryScannerService
import com.openfilmly.core.media.MetadataEnrichProgress
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.models.AppConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * 媒体库增量刷新的结果（对应 Flutter `LibraryAutoScanResult` / Swift `LibraryAutoScanOutcome`）。
 */
data class LibraryAutoScanOutcome(
    /** 本地目录重扫后真正新入库的条目数。 */
    val importedItems: Int = 0,
    /** 成功补全 TMDB 元数据的条目数（分阶段刷新时为 0，由后台任务分批通知刷新）。 */
    val enrichedItems: Int = 0,
    /** 清理垃圾行、重新推导脏标题等「整理」动作涉及的条目数。 */
    val retitledItems: Int = 0,
    /** 刷新中途失败时的原因；成功为 null。失败前已完成的计数仍然保留。 */
    val failureMessage: String? = null,
    /** 已交给后台去匹配元数据的条目数；联网补全不阻塞本次刷新返回。 */
    val pendingEnrichItems: Int = 0,
) {
    val hasChanges: Boolean
        get() = importedItems > 0 || enrichedItems > 0 || retitledItems > 0
}

/** 谁发起的媒体库刷新，决定后台补全结束时的提示文案。 */
enum class LibraryRefreshOrigin {
    /** 启动时的自动扫描：尽量不打扰。 */
    STARTUP,

    /** 用户点了首页刷新 / 下拉刷新。 */
    MANUAL,
}

/** 后台元数据补全任务的状态（对应 Swift `LibraryEnrichmentState`）。 */
internal class LibraryEnrichmentState {
    var job: Job? = null

    /** 每开始或取消一轮自增；过期任务的回调据此被忽略。 */
    var generation: Int = 0
    var origin: LibraryRefreshOrigin = LibraryRefreshOrigin.STARTUP

    /** 最近一次刷新界面时已补全的条目数。 */
    var reloadedUpdatedCount: Int = 0

    /** 这一轮用的 TMDB 配置（Key / 接口地址 / 图片地址）；配置变了就要换一轮。 */
    var tmdbSettings: List<String> = emptyList()
}

/**
 * 媒体库增量刷新（对应 Flutter `LibraryAutoScanService.run` 与 Swift `AppState+Library.swift`）。
 *
 * 实际工作由 Core 的 [LibraryAutoScanService] 分两个阶段完成：
 * 1. 第一阶段（本方法等待完成）：库内整理（清垃圾行、清占位分集、修分集号、去重、重推脏标题、
 *    合并拆散剧集、拆分下载目录伪剧集）+ 可选本地目录重扫；只读写本机数据，秒级完成，不阻塞主线程。
 * 2. 第二阶段（后台异步分批执行）：为仍缺海报的条目补全 TMDB 元数据；每补全一批且有变化时刷新界面，
 *    结束时按发起方展示提示文案；之前匹配失败、还在退避期内的条目不会重复请求。
 *
 * 并发防重入：同一时间只跑一轮本地整理，重叠调用直接复用当前在途的本地阶段任务。
 */
suspend fun AppState.runLibraryAutoScan(): LibraryAutoScanOutcome =
    runLibraryAutoScan(LibraryRefreshOrigin.STARTUP)

suspend fun AppState.runLibraryAutoScan(origin: LibraryRefreshOrigin): LibraryAutoScanOutcome {
    val cfg = ui.value.config
    val service = buildAutoScanService()

    val local: LibraryAutoScanResult = try {
        val inFlight = libraryAutoScanTask
        if (inFlight != null && inFlight.isActive) {
            inFlight.await()
        } else {
            val deferred = appScope.async(Dispatchers.IO) {
                service.runLocalPhase(config = cfg)
            }
            libraryAutoScanTask = deferred
            try {
                deferred.await()
            } finally {
                if (libraryAutoScanTask === deferred) {
                    libraryAutoScanTask = null
                }
            }
        }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Throwable) {
        LibraryAutoScanResult(failureMessage = error.message?.takeIf { it.isNotBlank() } ?: error.toString())
    }

    if (local.failureMessage != null || !currentCoroutineContext().isActive) {
        return LibraryAutoScanOutcome(
            importedItems = local.importedItems,
            retitledItems = local.retitledItems,
            failureMessage = local.failureMessage,
        )
    }

    // 挑出该去匹配的条目（不联网）。挑选失败不影响整理结果，下次刷新再试。
    val plan = runCatching {
        withContext(Dispatchers.IO) { service.planEnrichment(config = cfg) }
    }.getOrNull()

    val pendingCount = if (plan != null && plan.dueIds.isNotEmpty()) {
        startLibraryEnrichment(plan = plan, service = service, config = cfg, origin = origin)
        plan.dueIds.size
    } else {
        0
    }

    return LibraryAutoScanOutcome(
        importedItems = local.importedItems,
        enrichedItems = 0,
        retitledItems = local.retitledItems,
        failureMessage = null,
        pendingEnrichItems = pendingCount,
    )
}

/** 后台是否正在匹配元数据。 */
val AppState.isLibraryEnrichmentRunning: Boolean
    get() = libraryEnrichment.job?.isActive == true

/** 取消后台的元数据匹配（已经匹配上的条目保留）。 */
fun AppState.cancelLibraryEnrichment() {
    val job = libraryEnrichment.job ?: return
    job.cancel()
    libraryEnrichment.job = null
    libraryEnrichment.generation += 1
}

private fun AppState.buildAutoScanService(): LibraryAutoScanService =
    LibraryAutoScanService(
        appDatabase = appDatabase,
        mediaRepository = mediaRepository,
        episodeRepository = episodeRepository,
        scanner = LibraryScannerService(mediaRepository, episodeRepository),
        llmClientProvider = { config ->
            runCatching {
                LlmClientFactory.createActive(config.effectiveLlmSettings, appHttp)
            }.getOrNull()
        },
        http = appHttp,
        metadataSyncProvider = { config ->
            LibraryMetadataSyncService(
                mediaRepository = mediaRepository,
                episodeRepository = episodeRepository,
                tmdbService = TmdbMetadataService.configured(
                    http = appHttp,
                    apiBaseUrl = config.tmdbApiBaseUrl,
                    imageBaseUrl = config.tmdbImageBaseUrl,
                ),
                http = appHttp,
                offlineCatalog = offlineCatalog,
            )
        },
        mutationLock = libraryMutationLock,
    )

private fun AppState.startLibraryEnrichment(
    plan: LibraryEnrichmentPlan,
    service: LibraryAutoScanService,
    config: AppConfig,
    origin: LibraryRefreshOrigin,
) {
    val tmdbSettings = listOf(plan.apiKey, config.tmdbApiBaseUrl, config.tmdbImageBaseUrl)
    var effectiveOrigin = origin
    if (libraryEnrichment.job?.isActive == true) {
        if (libraryEnrichment.tmdbSettings == tmdbSettings) {
            if (origin == LibraryRefreshOrigin.MANUAL) {
                libraryEnrichment.origin = LibraryRefreshOrigin.MANUAL
            }
            return
        }
        if (libraryEnrichment.origin == LibraryRefreshOrigin.MANUAL) {
            effectiveOrigin = LibraryRefreshOrigin.MANUAL
        }
        cancelLibraryEnrichment()
    }

    libraryEnrichment.generation += 1
    libraryEnrichment.origin = effectiveOrigin
    libraryEnrichment.reloadedUpdatedCount = 0
    libraryEnrichment.tmdbSettings = tmdbSettings

    val generation = libraryEnrichment.generation
    val aiEntitled = proStore.isProUnlocked

    libraryEnrichment.job = appScope.launch {
        val result: LibraryMetadataSyncResult? = try {
            withContext(Dispatchers.IO) {
                service.enrich(
                    plan = plan,
                    config = config,
                    aiEntitled = aiEntitled,
                    posterPrefetcher = { url -> imageCache.getOrFetch(url) },
                    onBatch = { progress ->
                        withContext(Dispatchers.Main.immediate) {
                            libraryEnrichmentDidProgress(progress, generation)
                        }
                    },
                )
            }
        } catch (_: CancellationException) {
            null
        } catch (_: Throwable) {
            null
        }
        libraryEnrichmentDidFinish(result, generation)
    }
}

private suspend fun AppState.libraryEnrichmentDidProgress(
    progress: MetadataEnrichProgress,
    generation: Int,
) {
    if (generation != libraryEnrichment.generation) return
    if (progress.updated <= libraryEnrichment.reloadedUpdatedCount) return
    libraryEnrichment.reloadedUpdatedCount = progress.updated
    reloadLibraryMedia()
}

private suspend fun AppState.libraryEnrichmentDidFinish(
    result: LibraryMetadataSyncResult?,
    generation: Int,
) {
    if (generation != libraryEnrichment.generation) return
    libraryEnrichment.job = null
    if (result == null) return
    if (result.updatedItems > 0) {
        // 收尾时还会按 TMDB id 合并一次被拆散的剧集，所以结束后总要再刷新一次。
        reloadLibraryMedia()
    }
    when (libraryEnrichment.origin) {
        LibraryRefreshOrigin.MANUAL -> {
            val reason = result.abortReason
            when {
                reason != null && result.updatedItems > 0 ->
                    showToast("元数据匹配中断（已匹配 ${result.updatedItems} 项）：$reason")
                reason != null ->
                    showToast("元数据匹配中断：$reason")
                result.updatedItems > 0 ->
                    showToast("刷新完成：匹配 ${result.updatedItems}")
                else ->
                    showToast("已刷新，暂无可匹配的条目")
            }
        }
        LibraryRefreshOrigin.STARTUP -> {
            if (result.updatedItems > 0) {
                showToast("已自动更新媒体库：补全元数据 ${result.updatedItems} 项")
            }
        }
    }
}
