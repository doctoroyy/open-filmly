package com.openfilmly.open_filmly.state

import androidx.compose.runtime.snapshotFlow
import com.openfilmly.core.intelligence.SubtitleIndexingService
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.media.SubtitleDiscoveryService
import com.openfilmly.core.models.IntelligenceAsset
import com.openfilmly.core.models.Media
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URI

/**
 * 启动流程（对应 Flutter `_AppShellState._runStartupScan`）：
 * 预热权益 → 等首屏数据 → 自动扫描 → Snackbar → 静默为前 40 部作品建立智能索引。全程 best-effort，只跑一次。
 *
 * 由壳层在首帧之后调用。自动化测试（`ui_testing`）与调试直达路由启动不触碰真实磁盘与网络。
 */
suspend fun AppState.runStartupScanIfNeeded() {
    if (shell.startupScanStarted) return
    shell.startupScanStarted = true
    if (isUiTesting || shell.launchedWithDebugRoute) return

    // 内购状态在 AppState 初始化时已预热（`proStore.load()`）；这里等首屏数据就绪，
    // 再让出一小段时间给首屏渲染与用户初始滑动，避免启动清洗与字幕索引在首帧争抢 SQLite 与主线程。
    ui.first { it.isReady }
    snapshotFlow { librarySnapshot.isLoaded || libraryData.loadError != null }.first { it }
    delay(STARTUP_SETTLE_MILLIS)

    // 中途失败时已完成的计数仍会保留；启动扫描失败的原因不打扰用户。
    val outcome = runCatching { runLibraryAutoScan() }.getOrDefault(LibraryAutoScanOutcome())
    if (outcome.hasChanges) {
        runCatching { refreshState() }
        val enrichedNote =
            if (outcome.enrichedItems > 0) "，补全元数据 ${outcome.enrichedItems} 项" else ""
        showToast("已自动更新媒体库：新增 ${outcome.importedItems} 项$enrichedNote")
    }

    // 静默登记资产并摄取本地外挂字幕，让问 Filmly / 伴看在没有云端 ASR 时也能逐步变好。
    runCatching {
        // Flutter：`mediaRepository.browse(deduplicateShows: false)` 的前 40 条（未去重，按标题排序）。
        val library = MediaLibraryBrowser.sortMedia(librarySnapshot.rawMedia, MediaSort.TITLE)
        shellIndexLibrary(library.take(STARTUP_INDEX_LIMIT))
    }
}

private const val STARTUP_SETTLE_MILLIS = 800L
private const val STARTUP_INDEX_LIMIT = 40

/**
 * 对应 Flutter `LibraryIntelligenceIndexer.indexLibrary(limit: 40)`：
 * 只处理本机可访问的文件；已登记过资产的条目跳过，避免每次启动都重复解析字幕与计算向量。
 */
private suspend fun AppState.shellIndexLibrary(targets: List<Media>) {
    if (targets.isEmpty()) return
    val alreadyIndexed = intelStore.listAssets().mapTo(HashSet()) { it.mediaId }
    // 与 Flutter 一致只用本地向量（`LocalEmbeddingService`）：启动时的静默索引不向云端模型发请求。
    val indexer = SubtitleIndexingService(intelStore, llmProvider = null)
    for (media in targets) {
        if (!currentCoroutineContext().isActive) break
        if (media.id in alreadyIndexed) continue
        runCatching { shellIndexMedia(media, indexer) }
    }
}

private suspend fun AppState.shellIndexMedia(media: Media, indexer: SubtitleIndexingService) {
    val path = shellLocalPath(media) ?: return
    val sidecar = withContext(Dispatchers.IO) {
        val file = File(path)
        if (!file.isFile) return@withContext null
        val siblings = file.parentFile?.listFiles()?.map { it.absolutePath }.orEmpty()
        val best = SubtitleDiscoveryService.findSidecarSubtitles(path, siblings).firstOrNull()
        // 没有字幕旁车时也登记资产（Flutter 同样把这类条目标记为 indexed）。
        best?.let { Triple(it.path, it.format, runCatching { File(it.path).readText() }.getOrNull()) }
            ?: Triple(null, null, null)
    } ?: return

    val (subtitlePath, format, content) = sidecar
    if (subtitlePath != null && !content.isNullOrBlank()) {
        // 解析字幕 → 时间轴分句 → 剧情切片 → 本地向量，并由服务登记资产。
        indexer.indexSubtitleText(
            media = media,
            subtitleContent = content,
            extensionHint = format ?: "srt",
            sourcePath = subtitlePath
        )
        return
    }
    intelStore.upsertAsset(
        IntelligenceAsset(
            id = "asset-${media.id}-main",
            mediaId = media.id,
            sourceType = "file",
            status = "indexed",
            checksum = media.fileHash
        )
    )
}

/** Flutter `_localPath`：只有本机路径或 `file://` 才能做本机索引；网络来源返回 null。 */
private fun shellLocalPath(media: Media): String? {
    val raw = media.fullPath?.trim()?.takeIf { it.isNotEmpty() } ?: media.path.trim()
    if (raw.isEmpty()) return null
    if (raw.startsWith("/")) return raw
    val scheme = raw.substringBefore("://", "")
    if (scheme.isEmpty() || raw.length == scheme.length) return raw.takeIf { !it.contains("://") }
    if (!scheme.equals("file", ignoreCase = true)) return null
    return runCatching { File(URI(raw)).path }.getOrNull()
}
