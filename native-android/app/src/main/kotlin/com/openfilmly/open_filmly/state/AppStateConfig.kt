package com.openfilmly.open_filmly.state

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import com.openfilmly.core.database.DatabaseTransferException
import com.openfilmly.core.database.DatabaseTransferResult
import com.openfilmly.core.database.DatabaseTransferService
import com.openfilmly.core.diagnostics.FilmlySentryClient
import com.openfilmly.core.database.exportSnapshot
import com.openfilmly.core.database.mergeImport
import com.openfilmly.core.intelligence.AskFilmlySearch
import com.openfilmly.core.intelligence.LibraryQuickSearchResult
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.open_filmly.platform.AndroidSqlDriver
import com.openfilmly.open_filmly.ui.design.FilmlyThemePreference
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

// ─────────────────────────────────────────────────────────────────────────────
// AppState 拓展：设置页（`config_page.dart`）与「问 Filmly」页（`ask_filmly_page.dart`）用到的动作。
// 对应 Flutter `ConfigNotifier.save` / `setFilmlyThemePreference` / `DatabaseTransferService` /
// `aiAccessProvider` / `askFilmlyProvider`；Swift 对照：`State/AppState+Config.swift`。
// 会失败的动作都直接抛出，由页面按 Flutter 版文案拼出 Snackbar。android-search-me 维护。
// ─────────────────────────────────────────────────────────────────────────────

/** 统一 AI 能力访问状态：就绪 / 未配置模型 / 未解锁 AI Pro（对应 Flutter `AiAccess`）。 */
enum class ConfigAiAccess { READY, NOT_CONFIGURED, LOCKED }

/** 对应 Flutter `aiAccessProvider`：先看买断权益，再看当前激活的模型服务商是否配置可用。 */
fun configAiAccess(ui: AppUiSnapshot): ConfigAiAccess {
    if (!ui.proState.isUnlocked) return ConfigAiAccess.LOCKED
    val llm = ui.config.effectiveLlmSettings
    val activeId = llm.activeProviderId.trim()
    return if (activeId.isNotEmpty() && llm.isProviderConfigured(activeId)) {
        ConfigAiAccess.READY
    } else {
        ConfigAiAccess.NOT_CONFIGURED
    }
}

/** 面向用户的错误说明（Flutter 里是 `'$e'`）。 */
internal fun configErrorText(error: Throwable): String =
    error.message?.trim()?.takeIf { it.isNotEmpty() } ?: error.toString()

// ───────────────────────────── 保存 / 主题 ─────────────────────────────

/**
 * 持久化配置（对应 `ConfigNotifier.save`）：先让新配置在界面上即时生效，再落盘。
 * 写库失败会抛出，供设置页显示「保存失败：…」。落盘不随页面离开而取消。
 */
suspend fun AppState.configSave(updated: AppConfig) {
    configApplyInMemory(updated)
    FilmlySentryClient.shared.configure(updated.sentryDsn, updated.crashReportingEnabled)
    withContext(NonCancellable) { configRepository.saveConfig(updated) }
}

/** 切换并持久化主题偏好（对应 `setFilmlyThemePreference`）：先即时换肤，再落盘。 */
suspend fun AppState.configSetTheme(preference: FilmlyThemePreference) {
    val current = ui.value.config
    if (current.themeMode == preference.storageValue) return
    configSave(current.copy(themeMode = preference.storageValue))
}

// ───────────────────────────── 缓存 ─────────────────────────────

/** 清除海报磁盘缓存（对应 `FilmlyImageCache.emptyCache()`）；下次显示时重新下载。 */
suspend fun AppState.configClearImageCache() {
    withContext(Dispatchers.IO) { imageCache.clear() }
}

// ───────────────────────────── 数据迁移 ─────────────────────────────

/** 待确认的导入：系统文件选择器选中的文件（已拷到缓存目录），或文档目录里预先放好的迁移库。 */
data class ConfigPendingImport(
    /** 可直接读取的本地路径。 */
    val path: String,
    /** 显示给用户的文件名。 */
    val displayName: String,
    /** 是否来自 App 文档目录里的 `open_filmly-macos.sqlite`（导入成功后删除）。 */
    val isStaged: Boolean,
)

private const val CONFIG_STAGED_FILE_NAME = "open_filmly-macos.sqlite"
private const val CONFIG_EXPORT_FILE_NAME = "open_filmly-backup.sqlite"

/** 系统「创建文档」对话框里建议的导出文件名。 */
const val CONFIG_EXPORT_SUGGESTED_NAME: String = CONFIG_EXPORT_FILE_NAME

/**
 * App 文档目录（对应 Flutter `getApplicationDocumentsDirectory()`）：
 * `Android/data/<包名>/files/Documents`，电脑通过 USB 可以直接读写；外部存储不可用时退回应用私有目录。
 */
fun configDocumentsDirectory(context: Context): File {
    val external = runCatching { context.getExternalFilesDir(Environment.DIRECTORY_DOCUMENTS) }.getOrNull()
    val dir = external ?: File(context.filesDir, "documents")
    dir.mkdirs()
    return dir
}

/**
 * 从电脑放入 App 文档目录的迁移库（对应 `_stagedMigrationPath`）：存在则导入时直接使用，无需再选文件。
 * 同时兼容旧版 Flutter Android 的 documents 目录（`<数据目录>/app_flutter`）。
 */
suspend fun configStagedMigration(context: Context): ConfigPendingImport? = withContext(Dispatchers.IO) {
    val candidates = listOf(
        File(configDocumentsDirectory(context), CONFIG_STAGED_FILE_NAME),
        File(File(context.dataDir, "app_flutter"), CONFIG_STAGED_FILE_NAME),
    )
    candidates.firstOrNull { it.isFile && it.length() > 0 }?.let {
        ConfigPendingImport(path = it.absolutePath, displayName = it.name, isStaged = true)
    }
}

/** 清理上次异常退出时留在缓存目录里的导入 / 导出临时文件。 */
suspend fun configPurgeTransferTemporaries(context: Context) = withContext(Dispatchers.IO) {
    context.cacheDir.listFiles()?.forEach { file ->
        val name = file.name
        if (name.startsWith("filmly_import_") || name.startsWith("filmly_export_") ||
            name.startsWith("filmly_merge_import_")
        ) {
            runCatching { file.deleteRecursively() }
        }
    }
}

private fun configDisplayName(context: Context, uri: Uri): String? = runCatching {
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
        if (cursor.moveToFirst()) cursor.getString(0)?.trim()?.takeIf { it.isNotEmpty() } else null
    }
}.getOrNull()

/**
 * 把系统文件选择器（SAF）选中的文件拷到缓存目录：选中的内容只能通过 ContentResolver 读取，
 * SQLite 需要一个真实的本地文件才能打开。
 */
suspend fun configStageImportFromUri(context: Context, uri: Uri): ConfigPendingImport =
    withContext(Dispatchers.IO) {
        val displayName = configDisplayName(context, uri)
            ?: uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotEmpty() }
            ?: "所选文件"
        val directory = File(context.cacheDir, "filmly_import_${UUID.randomUUID()}")
        try {
            directory.mkdirs()
            val copy = File(directory, "import.sqlite")
            val input = context.contentResolver.openInputStream(uri)
                ?: throw DatabaseTransferException("无法读取所选文件")
            input.use { source -> copy.outputStream().use { target -> source.copyTo(target) } }
            ConfigPendingImport(path = copy.absolutePath, displayName = displayName, isStaged = false)
        } catch (error: Throwable) {
            directory.deleteRecursively()
            throw error
        }
    }

/** 丢弃一次未执行或已执行完的导入的临时副本（预先放好的迁移库不动）。 */
suspend fun configDiscardPendingImport(pending: ConfigPendingImport) {
    if (pending.isStaged) return
    withContext(NonCancellable + Dispatchers.IO) {
        runCatching { File(pending.path).parentFile?.deleteRecursively() }
    }
}

/**
 * 合并导入（对应 `_importDatabase` 确认之后的部分）：先把当前数据备份到 App 文档目录，
 * 再合并 [pending] 指向的数据库，最后刷新全部视图（媒体库、配置、主题、播放器偏好）。
 * 一旦开始就不随页面离开而中断。
 */
suspend fun AppState.configImportDatabase(context: Context, pending: ConfigPendingImport): DatabaseTransferResult =
    withContext(NonCancellable) {
        val appContext = context.applicationContext
        val transfer = DatabaseTransferService(appDatabase)

        val backup = File(
            configDocumentsDirectory(appContext),
            "open_filmly-before-import-${System.currentTimeMillis()}.sqlite"
        )
        // 本机备份保持库内的脱敏形态（凭据留在 SecretStore）；导回本机时会自动沿用。
        transfer.exportSnapshot(backup.absolutePath)

        val result = transfer.mergeImport(
            fromPath = pending.path,
            openSource = { path -> AndroidSqlDriver(appContext, path) },
            configRepository = configRepository,
            tempDirectory = appContext.cacheDir,
        )
        if (pending.isStaged) {
            withContext(Dispatchers.IO) { runCatching { File(pending.path).delete() } }
        }

        // 导入会带来对方设备的配置：重新读取配置与播放器偏好，并重建媒体库快照。
        refreshState(
            config = configRepository.loadConfig(),
            preferredPlayer = PlaybackEngineKind.fromRaw(configRepository.getPreferredPlayer()),
        )
        result
    }

/**
 * 导出完整数据库快照到系统「创建文档」对话框返回的 [destination]（对应 `_exportDatabase`），返回写出的文件名。
 *
 * 导出的文件与 Flutter / Apple 版导出的数据库同一口径：`app_config` 里带完整配置（含文件源密码与 API Key），
 * 在另一台设备导入后可以直接使用。
 */
suspend fun AppState.configExportDatabase(context: Context, destination: Uri): String =
    withContext(NonCancellable) {
        val appContext = context.applicationContext
        val workDir = File(appContext.cacheDir, "filmly_export_${UUID.randomUUID()}")
        try {
            val snapshot = File(workDir, CONFIG_EXPORT_FILE_NAME)
            DatabaseTransferService(appDatabase).exportSnapshot(
                toPath = snapshot.absolutePath,
                fullConfig = configRepository.loadConfig(),
                openSnapshot = { path -> AndroidSqlDriver(appContext, path) },
            )
            withContext(Dispatchers.IO) {
                val resolver = appContext.contentResolver
                // "wt"：覆盖已有内容；个别文档提供方不支持截断模式时退回普通写入。
                val output = runCatching { resolver.openOutputStream(destination, "wt") }.getOrNull()
                    ?: resolver.openOutputStream(destination)
                    ?: throw DatabaseTransferException("无法写入所选位置")
                output.use { target -> snapshot.inputStream().use { source -> source.copyTo(target) } }
            }
            configDisplayName(appContext, destination) ?: CONFIG_EXPORT_FILE_NAME
        } catch (error: Throwable) {
            // 写出失败：把系统已经创建的空文档删掉，不留半截文件。
            withContext(Dispatchers.IO) {
                runCatching { DocumentsContract.deleteDocument(appContext.contentResolver, destination) }
            }
            throw error
        } finally {
            withContext(Dispatchers.IO) { workDir.deleteRecursively() }
        }
    }

// ───────────────────────────── 问 Filmly ─────────────────────────────

/**
 * 本地语义检索（对应 `askFilmlyProvider` → `SemanticSearchService.search`）：
 * 片名 / 元数据 + 对白时间轴 + 场景分段 + 字幕向量，最多 24 条。
 */
suspend fun AppState.configAskFilmlySearch(query: String): List<LibraryQuickSearchResult> {
    val term = query.trim()
    if (term.isEmpty()) return emptyList()
    val snapshot = librarySnapshot
    return withContext(Dispatchers.Default) {
        val mediaMatches = snapshot.browse(searchTerm = term, sort = MediaSort.RECENTLY_ADDED, limit = 24)
        AskFilmlySearch.search(
            query = term,
            mediaMatches = mediaMatches,
            mediaRepository = mediaRepository,
            intelligenceStore = intelStore,
            limit = 24,
        )
    }
}

/** 打开一条检索结果（对应 `_openResult`）：片段命中直接从对应时间点播放，作品命中进入详情页。 */
fun AppState.configOpenAskResult(result: LibraryQuickSearchResult) {
    val mediaId = result.mediaId ?: return
    val startMs = result.startMs
    if (result.isScene && startMs != null) {
        openPlayer(mediaId, episodeId = result.episodeId, offsetMs = startMs.toLong())
    } else {
        shellPush(AppDestination.MediaDetail(mediaId))
    }
}

/** 协程取消要原样向上传递，其余异常交给 [handler]。 */
internal inline fun configRethrowCancellation(error: Throwable, handler: (Throwable) -> Unit) {
    if (error is CancellationException) throw error
    handler(error)
}
