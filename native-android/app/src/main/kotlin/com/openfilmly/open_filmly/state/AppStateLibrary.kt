package com.openfilmly.open_filmly.state

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.openfilmly.core.database.LegacyDatabaseMigrator
import com.openfilmly.core.database.LegacyMigrationResult
import com.openfilmly.core.media.LibraryEpisodeStats
import com.openfilmly.core.media.LibrarySnapshot
import com.openfilmly.core.media.fetchResumeShelf
import com.openfilmly.core.models.ContinueWatchingItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

/**
 * 首页 / 分类海报墙 / 收藏 / 最近播放共用的媒体库视图数据（对应 Swift `LibraryViewData`）。
 * 每次 `AppState.refreshState()` 之后重建一次（见 [rebuildLibrarySnapshot]）。
 *
 * 字段都是 Compose 快照状态：Composable 里直接读取即可在数据变化时重组。
 */
@Stable
class LibraryViewData internal constructor() {
    /** 去重列表、互斥货架计数、首页货架取数等（对应 Flutter 的一组 library provider）。 */
    var snapshot: LibrarySnapshot by mutableStateOf(LibrarySnapshot.EMPTY)
        internal set

    /** 首页「最近播放」货架与最近播放页的列表（对应 Flutter `continueWatchingProvider`，最多 12 条）。 */
    var continueWatching: List<ContinueWatchingItem> by mutableStateOf(emptyList())
        internal set

    /** 每次重建成功自增，页面据此判断是否需要重新筛选 / 排序。 */
    var revision: Int by mutableIntStateOf(0)
        internal set

    /** 最近一次重建失败的原因；成功后清空。 */
    var loadError: String? by mutableStateOf(null)
        internal set

    /** 重建序号：并发触发多次重建时只采纳最新一次的结果。 */
    internal val rebuildToken = AtomicInteger(0)
}

// ─────────────────────────────────────────────────────────────────────────────
// AppState 拓展：媒体库视图数据（去重 / 计数 / 货架）、续播、首页刷新与旧库迁移。
// 对应 Flutter `lib/providers/data_providers.dart` 中的 library provider、`home_page.dart` 的 `_refresh`，
// 以及 Swift `State/AppState+Library.swift`。
//
// `AppState.libraryData` 与 `AppState.librarySnapshot` 是 AppState 的成员（见 AppState.kt）。
// ─────────────────────────────────────────────────────────────────────────────

/** 首页「最近播放」货架列表（最多 12 条；先取前 12 条进度再过滤掉库里找不到的条目）。 */
val AppState.libraryContinueWatching: List<ContinueWatchingItem>
    get() = libraryData.continueWatching

/** 首屏数据尚未返回（对应 Flutter `libraryCountsProvider` 的 loading 且无值状态）。 */
val AppState.libraryIsInitialLoading: Boolean
    get() = !libraryData.snapshot.isLoaded && libraryData.loadError == null

/** 重新读库并重建媒体库快照。由 `refreshState()` 调用；失败不抛出，原因记在 `libraryData.loadError`。 */
suspend fun AppState.rebuildLibrarySnapshot() {
    val data = libraryData
    val token = data.rebuildToken.incrementAndGet()
    try {
        val (snapshot, resume) = withContext(Dispatchers.Default) {
            val raw = mediaRepository.fetchAllRaw()
            val episodeCounts = LibraryEpisodeStats(appDatabase).distinctEpisodeCounts()
            val built = LibrarySnapshot.build(raw, episodeCounts)
            val resume = progressRepository.fetchResumeShelf(mediaRepository, limit = 12, lookup = built::mediaById)
            built to resume
        }
        if (data.rebuildToken.get() != token) return
        data.snapshot = snapshot
        data.continueWatching = resume
        data.revision += 1
        data.loadError = null
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        if (data.rebuildToken.get() != token) return
        data.loadError = libraryErrorText(error)
    }
}

/** 重新从数据库加载媒体库（各页错误态的「重试」按钮）。 */
suspend fun AppState.retryLibraryLoad() {
    try {
        refreshState()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        libraryData.loadError = libraryErrorText(error)
    }
}

/** 续播（首页「最近播放」卡片 / 最近播放页卡片）：从上次进度继续播放。 */
fun AppState.resumePlayback(item: ContinueWatchingItem) {
    openPlayer(item.media.id, offsetMs = item.progress.positionMs.toLong())
}

/**
 * 首页刷新按钮 / 下拉刷新：跑一遍增量刷新并返回要提示给用户的文案
 *（文案与 Flutter `home_page.dart` 的 `_refresh` 完全一致）。
 */
suspend fun AppState.refreshLibrary(): String {
    val outcome = try {
        runLibraryAutoScan(LibraryRefreshOrigin.MANUAL)
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        LibraryAutoScanOutcome(failureMessage = libraryErrorText(error))
    }
    try {
        refreshState()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        return "刷新失败：${libraryErrorText(error)}"
    }
    outcome.failureMessage?.let { return "刷新失败：$it" }

    val parts = buildList {
        if (outcome.importedItems > 0) add("新增 ${outcome.importedItems}")
        if (outcome.enrichedItems > 0) add("匹配 ${outcome.enrichedItems}")
        if (outcome.retitledItems > 0) add("整理 ${outcome.retitledItems}")
    }
    val pending = outcome.pendingEnrichItems
    if (parts.isEmpty()) {
        if (pending > 0) return "已刷新，正在后台匹配 $pending 个条目的元数据"
        return if (ui.value.config.tmdbApiKey.isBlank()) {
            "已刷新（未配置 TMDB Key，无法自动匹配海报）"
        } else {
            "已刷新，暂无需要匹配的条目"
        }
    }
    val summary = "刷新完成：${parts.joinToString(" · ")}"
    return if (pending > 0) "$summary，正在后台匹配 $pending 个条目" else summary
}

/**
 * 旧版 Flutter 媒体库自动迁移（对应 Swift `AppState.bootstrap` 里的 `LegacyDatabaseMigrator.migrateIfNeeded`）。
 *
 * Flutter Android 版与原生版共用 applicationId，升级后旧库留在 `<dataDir>/app_flutter/open_filmly.sqlite`。
 * 仅当原生库为空（或只有演示数据）时整体迁入；旧文件只读不改，重复启动不会再次覆盖。
 * 必须在打开智能库、写入任何数据之前调用。迁移失败不影响启动。
 *
 * @param dataDir `Context.getDataDir()`
 * @param cacheDir `Context.getCacheDir()`（存放用完即删的临时副本）
 */
internal suspend fun AppState.libraryMigrateLegacyDatabaseIfNeeded(
    dataDir: File,
    cacheDir: File
): LegacyMigrationResult {
    val result = try {
        LegacyDatabaseMigrator.migrateIfNeeded(
            into = appDatabase,
            candidatePaths = LegacyDatabaseMigrator.defaultCandidatePaths(dataDir),
            configRepository = configRepository,
            tempDirectory = cacheDir
        )
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        LegacyMigrationResult(migrated = false)
    }
    if (result.migrated && result.replacedDemoData) {
        // 演示数据对应的智能索引（字幕切片、片单、对话）与真实媒体库无关，一并丢弃后重新建立。
        withContext(Dispatchers.IO) {
            val intelPath = intelDatabase.driver.path
            for (suffix in listOf("", "-wal", "-shm", "-journal")) {
                runCatching { File(intelPath + suffix).delete() }
            }
        }
    }
    return result
}

private fun libraryErrorText(error: Throwable): String =
    error.message?.takeIf { it.isNotBlank() } ?: error.toString()
