package com.openfilmly.desktop.state

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import com.openfilmly.core.agent.AgentLoop
import com.openfilmly.core.cache.FilmlyImageCache
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.DatabaseTransferService
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.LibraryTimestampNormalizer
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.diagnostics.FilmlyCrashHandler
import com.openfilmly.core.diagnostics.FilmlyLog
import com.openfilmly.core.diagnostics.FilmlyLogCategory
import com.openfilmly.core.diagnostics.FilmlySentryClient
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.database.SqlDriver
import com.openfilmly.core.intelligence.AskFilmlyService
import com.openfilmly.core.intelligence.LibraryQuickSearchResult
import com.openfilmly.core.intelligence.LibraryQuickSearchService
import com.openfilmly.core.intelligence.PlayerCompanionAnswer
import com.openfilmly.core.intelligence.PlayerCompanionService
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.media.EmbyLibraryImportService
import com.openfilmly.core.media.LibraryScanResult
import com.openfilmly.core.media.LibraryScannerService
import com.openfilmly.core.media.LibrarySnapshot
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.LibraryMetadataSyncService
import com.openfilmly.core.media.OpenListLibraryImportService
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.WebDavLibraryImportService
import com.openfilmly.core.media.fetchResumeShelf
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.EmbyConfig
import com.openfilmly.core.network.EmbyService
import com.openfilmly.core.network.JdkHttpTransport
import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.OpenListConfig
import com.openfilmly.core.network.OpenListService
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.WebDavConfig
import com.openfilmly.core.network.WebDavService
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackSourceResolver
import com.openfilmly.core.purchase.ProEntitlementState
import com.openfilmly.core.purchase.ProEntitlementStore
import com.openfilmly.core.media.OfflineMetadataCatalog
import com.openfilmly.desktop.platform.DesktopBillingGateway
import com.openfilmly.desktop.platform.DesktopSecretStore
import com.openfilmly.desktop.platform.DesktopSqlDriver
import com.openfilmly.desktop.platform.LocalLlamaServerConfig
import com.openfilmly.desktop.platform.LocalLlamaServerManager
import com.openfilmly.desktop.platform.LocalLlamaServerStatus
import com.openfilmly.desktop.player.LibVlcJnaPlayer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.jetbrains.skia.Image
import java.io.File
import java.util.prefs.Preferences

/** 桌面端导航目标。 */
sealed interface DesktopRoute {
    data object Home : DesktopRoute
    data object Recent : DesktopRoute
    data class Shelf(val shelf: LibraryShelf) : DesktopRoute
    data class Detail(val mediaId: String) : DesktopRoute
    data object Sources : DesktopRoute
    data class EditSource(val type: ResourceSourceType, val sourceId: String? = null) : DesktopRoute
    data object LocalFolders : DesktopRoute
    data object Search : DesktopRoute
    data object Agent : DesktopRoute
    data object Favorites : DesktopRoute
    data object Config : DesktopRoute
    data object AiSettings : DesktopRoute
}

/** 正在播放的桌面会话。 */
data class DesktopPlaybackSession(
    val media: Media,
    val episode: Episode? = null,
    val episodes: List<Episode> = emptyList(),
    val displayTitle: String = media.title,
    val isNetworkSource: Boolean = false,
    val knownDurationMs: Long = 0L
)

/** 桌面端不可变 UI 状态快照。 */
data class DesktopUiState(
    val isReady: Boolean = false,
    val routeStack: List<DesktopRoute> = listOf(DesktopRoute.Home),
    val config: AppConfig = AppConfig(),
    val proState: ProEntitlementState = ProEntitlementState(),
    val library: LibrarySnapshot = LibrarySnapshot.EMPTY,
    val continueWatching: List<ContinueWatchingItem> = emptyList(),
    val allProgress: Map<String, PlaybackProgress> = emptyMap(),
    val searchQuery: String = "",
    val quickSearch: List<LibraryQuickSearchResult> = emptyList(),
    val detailEpisodes: List<Episode> = emptyList(),
    val agentMessages: List<AgentConversationMessage> = emptyList(),
    val agentBusy: Boolean = false,
    val showGlobalSearch: Boolean = false,
    val showCommandPalette: Boolean = false,
    val scanningLibrary: Boolean = false,
    val toastMessage: String? = null,
    val playback: DesktopPlaybackSession? = null,
    val aiConsentGranted: Boolean = false,
    val llamaServerStatusText: String = "未启动"
) {
    val currentRoute: DesktopRoute get() = routeStack.lastOrNull() ?: DesktopRoute.Home
    val canGoBack: Boolean get() = routeStack.size > 1
}

/**
 * Open Filmly 桌面端全局状态与业务逻辑容器（共享 `:core` 全量业务/数据库/代理层）。
 */
class DesktopAppState(
    appDataDir: File = DesktopSqlDriver.defaultAppDataDirectory(),
    mainDriver: SqlDriver = DesktopSqlDriver(File(appDataDir, "open_filmly.db").absolutePath),
    intelDriver: SqlDriver = DesktopSqlDriver(File(appDataDir, "open_filmly_intel.db").absolutePath),
    val secretStore: DesktopSecretStore = DesktopSecretStore(File(appDataDir, "secrets.vault.json")),
    autoInitialize: Boolean = true,
    private val prefs: Preferences = Preferences.userNodeForPackage(DesktopAppState::class.java),
    val player: LibVlcJnaPlayer = LibVlcJnaPlayer()
) {
    companion object {
        const val APP_VERSION = "1.1.0"
        private const val PREF_AI_CONSENT = "desktop_ai_privacy_consent_v1"
        private const val DEFAULT_AGENT_CONV = "desktop-default-agent"
    }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val http = JdkHttpTransport()

    val appDatabase = AppDatabase(mainDriver)
    val intelDatabase = IntelligenceDatabase(intelDriver)
    val mediaRepository = MediaRepository(appDatabase)
    val episodeRepository = EpisodeRepository(appDatabase)
    val configRepository = ConfigRepository(appDatabase, secretStore)
    val progressRepository = PlaybackProgressRepository(appDatabase)
    val transferService = DatabaseTransferService(appDatabase)
    val intelStore = IntelligenceStore(intelDatabase)
    val proStore = ProEntitlementStore(
        secretStore = secretStore,
        billingGateway = DesktopBillingGateway(),
        defaultDebugUnlock = true
    )

    val imageCache = FilmlyImageCache(File(appDataDir, "poster_cache"), http)
    val smbService = SmbService()
    val webDavService = WebDavService(http)
    val openListService = OpenListService(http)
    val embyService = EmbyService(http)
    val rangeProxy = LocalHttpRangeProxyServer()
    val sourceResolver = PlaybackSourceResolver.forConfig(smbService, rangeProxy, http, { _ui.value.config })
    val tmdbService = TmdbMetadataService(http)
    val offlineCatalog = OfflineMetadataCatalog(DesktopSqlDriver(File(appDataDir, "offline_catalog.db").absolutePath))
    val llamaServerManager = LocalLlamaServerManager(http)
    val scannerService = LibraryScannerService(mediaRepository, episodeRepository, tmdbService)
    val metadataSyncService = LibraryMetadataSyncService(mediaRepository, episodeRepository, tmdbService, http, offlineCatalog)
    val quickSearchService = LibraryQuickSearchService(mediaRepository, intelStore)
    val companionService = PlayerCompanionService(intelStore)
    val agentLoop = AgentLoop(mediaRepository, intelStore) { currentLlmClientOrNull() }

    private val _ui = MutableStateFlow(
        DesktopUiState(
            aiConsentGranted = runCatching { prefs.getBoolean(PREF_AI_CONSENT, false) }.getOrDefault(false)
        )
    )
    val ui: StateFlow<DesktopUiState> = _ui.asStateFlow()

    init {
        FilmlyLog.bootstrap(File(appDataDir, "Diagnostics"), platformTag = "windows")
        FilmlyCrashHandler.install()
        FilmlySentryClient.shared.configure(dsn = "", enabled = true)
        if (autoInitialize) {
            scope.launch { initialize() }
        }
    }

    suspend fun initialize() {
        val startMs = System.currentTimeMillis()
        FilmlyLog.info(FilmlyLogCategory.APP, "DesktopAppState.initialize 开始")
        appDatabase.ensureInitialized()
        runCatching { LibraryTimestampNormalizer.normalize(appDatabase) }
        intelDatabase.ensureInitialized()
        runCatching { rangeProxy.start() }

        val cfg = configRepository.loadConfig()
        FilmlySentryClient.shared.configure(cfg.sentryDsn, cfg.crashReportingEnabled)
        val pro = proStore.load()
        refreshLibrarySnapshot(cfg, pro, isReady = true)
        FilmlyLog.info(
            FilmlyLogCategory.APP,
            "DesktopAppState.initialize 完成",
            mapOf("elapsedMs" to (System.currentTimeMillis() - startMs).toString())
        )

        if (cfg.autoScanOnStartup && cfg.selectedFolders.isNotEmpty()) {
            scope.launch { scanLocalFolders(cfg.selectedFolders, silent = true) }
        }
    }

    fun currentLlmClientOrNull() =
        runCatching { LlmClientFactory.createActive(_ui.value.config.effectiveLlmSettings, http) }.getOrNull()

    suspend fun refreshLibrarySnapshot(
        configOverride: AppConfig? = null,
        proOverride: ProEntitlementState? = null,
        isReady: Boolean = _ui.value.isReady
    ) {
        val cfg = configOverride ?: _ui.value.config
        val pro = proOverride ?: _ui.value.proState
        val rawMedia = mediaRepository.fetchAllRaw()
        val episodeCounts = computeEpisodeCounts(rawMedia)
        val snapshot = LibrarySnapshot.build(rawMedia, episodeCounts)
        val progressMap = progressRepository.getAll()
        val cw = progressRepository.fetchResumeShelf(mediaRepository, limit = 12, lookup = snapshot::mediaById)
        val agentMsgs = intelStore.listConversationMessages(DEFAULT_AGENT_CONV)

        val currentDetail = (_ui.value.currentRoute as? DesktopRoute.Detail)?.mediaId
        val detailEps = if (currentDetail != null) {
            MediaDetailLibrary.deduplicatedEpisodes(episodeRepository.listByShowId(currentDetail))
        } else {
            _ui.value.detailEpisodes
        }

        _ui.value = _ui.value.copy(
            isReady = isReady,
            config = cfg,
            proState = pro,
            library = snapshot,
            continueWatching = cw,
            allProgress = progressMap,
            detailEpisodes = detailEps,
            agentMessages = agentMsgs
        )
    }

    private suspend fun computeEpisodeCounts(rawMedia: List<Media>): Map<String, Int> {
        val result = HashMap<String, Int>()
        for (media in rawMedia) {
            if (media.type == MediaType.TV) {
                val count = MediaDetailLibrary.deduplicatedEpisodes(episodeRepository.listByShowId(media.id)).size
                result[media.id] = count
            }
        }
        return result
    }

    // ───────────────────────── 导航与浮层控制 ─────────────────────────

    fun selectRoot(route: DesktopRoute) {
        FilmlyLog.info(FilmlyLogCategory.NAVIGATION, "Desktop selectRoot", mapOf("route" to route.toString()))
        _ui.value = _ui.value.copy(
            routeStack = listOf(route),
            showGlobalSearch = false,
            showCommandPalette = false
        )
    }

    fun pushRoute(route: DesktopRoute) {
        val current = _ui.value.routeStack
        if (current.lastOrNull() == route) return
        FilmlyLog.info(FilmlyLogCategory.NAVIGATION, "Desktop pushRoute", mapOf("route" to route.toString()))
        _ui.value = _ui.value.copy(
            routeStack = current + route,
            showGlobalSearch = false,
            showCommandPalette = false
        )
        if (route is DesktopRoute.Detail) {
            scope.launch {
                val eps = MediaDetailLibrary.deduplicatedEpisodes(episodeRepository.listByShowId(route.mediaId))
                _ui.value = _ui.value.copy(detailEpisodes = eps)
            }
        }
    }

    fun goBack() {
        val stack = _ui.value.routeStack
        if (stack.size > 1) {
            _ui.value = _ui.value.copy(routeStack = stack.dropLast(1))
        }
    }

    fun setGlobalSearchVisible(visible: Boolean) {
        _ui.value = _ui.value.copy(
            showGlobalSearch = visible,
            showCommandPalette = if (visible) false else _ui.value.showCommandPalette
        )
    }

    fun toggleCommandPalette() {
        val next = !_ui.value.showCommandPalette
        _ui.value = _ui.value.copy(
            showCommandPalette = next,
            showGlobalSearch = if (next) false else _ui.value.showGlobalSearch
        )
    }

    fun updateSearchQuery(query: String) {
        _ui.value = _ui.value.copy(searchQuery = query)
        scope.launch {
            val result = if (query.isBlank()) {
                emptyList()
            } else {
                val matches = _ui.value.library.browse(searchTerm = query, limit = 24)
                quickSearchService.search(query = query, mediaMatches = matches, limit = 24)
            }
            _ui.value = _ui.value.copy(quickSearch = result)
        }
    }

    fun showToast(message: String) {
        _ui.value = _ui.value.copy(toastMessage = message)
        scope.launch {
            delay(2800)
            if (_ui.value.toastMessage == message) {
                _ui.value = _ui.value.copy(toastMessage = null)
            }
        }
    }

    // ───────────────────────── 配置、主题与本地库 ─────────────────────────

    fun setThemeMode(mode: String) {
        val nextCfg = _ui.value.config.copy(themeMode = mode)
        _ui.value = _ui.value.copy(config = nextCfg)
        scope.launch { configRepository.saveConfig(nextCfg) }
    }

    fun toggleThemeMode() {
        val next = if (_ui.value.config.themeMode.equals("light", ignoreCase = true)) "dark" else "light"
        setThemeMode(next)
    }

    suspend fun saveConfig(updated: AppConfig) {
        _ui.value = _ui.value.copy(config = updated)
        FilmlySentryClient.shared.configure(updated.sentryDsn, updated.crashReportingEnabled)
        configRepository.saveConfig(updated)
    }

    fun addLocalFolder(path: String) {
        val cleaned = path.trim()
        if (cleaned.isEmpty()) return
        val existing = _ui.value.config.selectedFolders
        if (cleaned in existing) {
            showToast("该目录已在列表中")
            return
        }
        val nextCfg = _ui.value.config.copy(selectedFolders = existing + cleaned)
        scope.launch {
            saveConfig(nextCfg)
            showToast("已添加本地目录，开始扫描…")
            scanLocalFolders(listOf(cleaned), silent = false)
        }
    }

    fun removeLocalFolder(path: String) {
        val nextCfg = _ui.value.config.copy(
            selectedFolders = _ui.value.config.selectedFolders.filterNot { it == path }
        )
        scope.launch {
            saveConfig(nextCfg)
            showToast("已移除目录")
        }
    }

    suspend fun scanLocalFolders(
        folders: List<String> = _ui.value.config.selectedFolders,
        silent: Boolean = false
    ): LibraryScanResult? {
        if (folders.isEmpty()) {
            if (!silent) showToast("请先添加本地扫描目录")
            return null
        }
        _ui.value = _ui.value.copy(scanningLibrary = true)
        return try {
            val res = withContext(Dispatchers.IO) { scannerService.scanFolders(folders) }
            val key = _ui.value.config.tmdbApiKey.trim()
            if (key.isNotEmpty() && res.importedMediaIds.isNotEmpty()) {
                withContext(Dispatchers.IO) {
                    metadataSyncService.enrichByIds(
                        mediaIds = res.importedMediaIds,
                        tmdbApiKey = key,
                        llmSettings = _ui.value.config.effectiveLlmSettings
                    )
                }
            }
            refreshLibrarySnapshot()
            if (!silent) {
                showToast("扫描完成：共 ${res.totalFiles} 个视频文件")
            }
            res
        } catch (t: Throwable) {
            if (!silent) showToast("扫描失败：${t.message ?: t.toString()}")
            null
        } finally {
            _ui.value = _ui.value.copy(scanningLibrary = false)
        }
    }

    fun refreshAll() {
        scope.launch {
            val res = scanLocalFolders(_ui.value.config.selectedFolders, silent = true)
            refreshLibrarySnapshot()
            showToast(
                if (res != null) "媒体库已刷新（发现 ${res.totalFiles} 个视频）"
                else "媒体库视图已刷新"
            )
        }
    }

    fun toggleFavorite(mediaId: String) {
        val current = _ui.value.library.mediaById(mediaId) ?: return
        scope.launch {
            mediaRepository.setFavorite(mediaId, !current.isFavorite)
            refreshLibrarySnapshot()
            showToast(if (!current.isFavorite) "已加入收藏" else "已取消收藏")
        }
    }

    fun saveResourceSource(source: ResourceSource) {
        val existing = _ui.value.config.resourceSources
        val replaced = if (existing.any { it.id == source.id }) {
            existing.map { if (it.id == source.id) source else it }
        } else {
            existing + source
        }
        scope.launch {
            saveConfig(_ui.value.config.copy(resourceSources = replaced))
            showToast("已保存来源「${source.name}」")
            goBack()
        }
    }

    fun deleteResourceSource(sourceId: String) {
        val next = _ui.value.config.resourceSources.filterNot { it.id == sourceId }
        scope.launch {
            saveConfig(_ui.value.config.copy(resourceSources = next))
            showToast("已删除文件源")
        }
    }

    suspend fun testSourceConnection(source: ResourceSource): String = withContext(Dispatchers.IO) {
        runCatching {
            when (source.type) {
                ResourceSourceType.WEBDAV -> {
                    val cfg = WebDavConfig(
                        baseUrl = source.endpoint,
                        username = source.username,
                        password = source.password
                    )
                    webDavService.testConnectionOrThrow(cfg)
                    "WebDAV 连接成功"
                }
                ResourceSourceType.OPENLIST -> {
                    val cfg = OpenListConfig.fromResourceSource(source)
                    openListService.testConnectionOrThrow(cfg)
                    "OpenList 连接成功"
                }
                ResourceSourceType.SMB -> {
                    val host = source.endpoint.trim()
                    val ok = smbService.testTcpReachability(host, source.port.toIntOrNull() ?: 445)
                    if (ok) "SMB 端口连通正常" else error("无法连接 SMB 主机 $host")
                }
                ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> {
                    embyService.authenticate(source)
                    "${source.type.label} 登录验证成功"
                }
                else -> "本地来源已就绪"
            }
        }.getOrElse { "连接失败：${it.message ?: it.toString()}" }
    }

    /** 从已配置的网络源（OpenList / WebDAV / Emby / Jellyfin）一键导入媒体库并补全 TMDB 元数据。 */
    fun importResourceSource(source: ResourceSource) {
        if (_ui.value.scanningLibrary) return
        _ui.value = _ui.value.copy(scanningLibrary = true)
        scope.launch {
            try {
                val startPath = source.path.trim().ifBlank { "/" }
                val importedIds: List<String>
                val summary: String
                when (source.type) {
                    ResourceSourceType.OPENLIST -> {
                        val cfg = OpenListConfig.fromResourceSource(source)
                        val res = withContext(Dispatchers.IO) {
                            OpenListLibraryImportService(openListService, mediaRepository, episodeRepository)
                                .importSelectedPaths(cfg, listOf(startPath))
                        }
                        importedIds = res.importedMediaIds
                        summary = "OpenList 导入完成：${res.importedMovies} 部电影，${res.importedEpisodes} 集剧集"
                    }
                    ResourceSourceType.WEBDAV -> {
                        val cfg = WebDavConfig(baseUrl = source.endpoint, username = source.username, password = source.password)
                        val res = withContext(Dispatchers.IO) {
                            WebDavLibraryImportService(webDavService, mediaRepository, episodeRepository)
                                .importSelectedPaths(cfg, listOf(startPath))
                        }
                        importedIds = res.importedMediaIds
                        summary = "WebDAV 导入完成：${res.importedMovies} 部电影，${res.importedEpisodes} 集剧集"
                    }
                    ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> {
                        val cfg = EmbyConfig(serverUrl = source.endpoint, username = source.username, password = source.password)
                        val res = withContext(Dispatchers.IO) {
                            EmbyLibraryImportService(embyService, mediaRepository, episodeRepository).importLibrary(cfg)
                        }
                        importedIds = res.importedMediaIds
                        summary = "${source.type.label} 同步完成：${res.importedMovies} 部电影，${res.importedShows} 部剧集"
                    }
                    else -> {
                        showToast("该类型暂不支持一键导入")
                        return@launch
                    }
                }
                val key = _ui.value.config.tmdbApiKey.trim()
                if (key.isNotEmpty() && importedIds.isNotEmpty()) {
                    withContext(Dispatchers.IO) {
                        metadataSyncService.enrichByIds(
                            mediaIds = importedIds,
                            tmdbApiKey = key,
                            llmSettings = _ui.value.config.effectiveLlmSettings
                        )
                    }
                }
                refreshLibrarySnapshot()
                showToast(summary)
            } catch (t: Throwable) {
                FilmlyLog.error(FilmlyLogCategory.MEDIA, "Desktop 导入网络源失败", mapOf("source" to source.name, "error" to (t.message ?: t.toString())))
                showToast("导入失败：${t.message ?: t.toString()}")
            } finally {
                _ui.value = _ui.value.copy(scanningLibrary = false)
            }
        }
    }

    fun clearImageCache() {
        scope.launch(Dispatchers.IO) {
            imageCache.clear()
            showToast("海报缓存已清除")
        }
    }

    fun exportDatabase(file: File) {
        scope.launch {
            runCatching { transferService.exportDatabase(file.absolutePath) }
                .onSuccess { showToast("已导出数据库至 ${file.name}") }
                .onFailure { showToast("导出失败：${it.message}") }
        }
    }

    fun exportDiagnostics(targetFile: File) {
        scope.launch(Dispatchers.IO) {
            runCatching { FilmlyLog.exportArchive(targetFile) }
                .onSuccess {
                    FilmlyLog.info(FilmlyLogCategory.APP, "Desktop 用户已导出诊断日志包", mapOf("file" to targetFile.name))
                    showToast("诊断日志已导出至 ${targetFile.name}")
                }
                .onFailure {
                    FilmlyLog.warning(FilmlyLogCategory.APP, "Desktop 导出诊断日志失败", mapOf("error" to (it.message ?: it.toString())))
                    showToast("导出诊断日志失败：${it.message}")
                }
        }
    }

    fun importDatabase(file: File) {
        scope.launch {
            runCatching { transferService.importDatabase(file.absolutePath) }
                .onSuccess {
                    refreshLibrarySnapshot()
                    showToast("数据库导入完成")
                }
                .onFailure { showToast("导入失败：${it.message}") }
        }
    }

    // ───────────────────────── 图片解码与缓存 ─────────────────────────

    suspend fun loadArtworkBitmap(pathOrUrl: String?, imageBaseUrl: String = TmdbMetadataService.DEFAULT_IMAGE_BASE_URL): ImageBitmap? {
        val raw = pathOrUrl?.trim().orEmpty()
        if (raw.isEmpty() || raw.startsWith("demo://")) return null
        return withContext(Dispatchers.IO) {
            val resolvedUrl = when {
                raw.startsWith("http://") || raw.startsWith("https://") -> raw
                // 单段 `/abc.jpg` 是 TMDB 相对路径；多段路径才当本地文件判断存在性。
                raw.startsWith("/") && raw.length > 1 && raw.indexOf('/', 1) < 0 ->
                    "${imageBaseUrl.trimEnd('/')}/w500$raw"
                raw.startsWith("/") && !File(raw).exists() ->
                    "${imageBaseUrl.trimEnd('/')}/w500$raw"
                else -> raw
            }
            val bytes = imageCache.getOrFetch(resolvedUrl) ?: return@withContext null
            runCatching { Image.makeFromEncoded(bytes).toComposeImageBitmap() }.getOrNull()
        }
    }

    fun shutdown() {
        scope.launch(Dispatchers.IO) {
            runCatching { llamaServerManager.stop() }
            runCatching { rangeProxy.stop() }
            runCatching { player.release() }
        }
    }

    fun startLocalLlamaServer(modelPath: String, loraPath: String = "", serverPath: String = "") {
        _ui.value = _ui.value.copy(llamaServerStatusText = "正在启动 llama-server…")
        scope.launch {
            val nextCfg = _ui.value.config.copy(
                llamaModelPath = modelPath.trim(),
                llamaLoraPath = loraPath.trim(),
                llamaServerPath = serverPath.trim()
            )
            saveConfig(nextCfg)
            val res = llamaServerManager.start(
                LocalLlamaServerConfig(
                    serverBinaryPath = serverPath.trim(),
                    modelPath = modelPath.trim(),
                    loraPath = loraPath.trim()
                )
            )
            val statusText = when (res) {
                is LocalLlamaServerStatus.Running -> "运行中 · ${res.baseUrl}"
                is LocalLlamaServerStatus.Failed -> "启动失败：${res.message}"
                LocalLlamaServerStatus.Starting -> "启动中…"
                LocalLlamaServerStatus.Stopped -> "未启动"
            }
            _ui.value = _ui.value.copy(llamaServerStatusText = statusText)
            showToast(statusText)
        }
    }

    fun stopLocalLlamaServer() {
        llamaServerManager.stop()
        _ui.value = _ui.value.copy(llamaServerStatusText = "已停止")
        showToast("已停止本地 llama-server")
    }

    // ───────────────────────── AI 服务同意流与 Agent ─────────────────────────

    fun needsCloudAiConsent(): Boolean {
        val llm = _ui.value.config.effectiveLlmSettings
        val activeId = llm.activeProviderId
        if (!llm.isProviderConfigured(activeId)) return false
        if (LlmProviderPresets.isLocalProvider(activeId)) return false
        return !_ui.value.aiConsentGranted
    }

    fun activeProviderDisplayName(): String =
        LlmProviderPresets.byIdOrCustom(_ui.value.config.effectiveLlmSettings.activeProviderId).displayName

    fun markAiConsentGranted() {
        runCatching { prefs.putBoolean(PREF_AI_CONSENT, true) }
        _ui.value = _ui.value.copy(aiConsentGranted = true)
    }

    suspend fun testLlmConnection(providerId: String, config: LlmProviderConfig): String = withContext(Dispatchers.IO) {
        val client = LlmClientFactory.createFromCredential(providerId, config, http)
            ?: return@withContext "请填写完整的 API Key、接口地址与模型名称"
        runCatching {
            val resp = client.testConnection()
            if (resp.text.isNotBlank()) "模型连通测试通过：${resp.text}" else "模型已响应（空文本）"
        }.getOrElse { "测试失败：${it.message ?: it.toString()}" }
    }

    fun sendAgentMessage(text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || _ui.value.agentBusy) return
        _ui.value = _ui.value.copy(agentBusy = true)
        scope.launch {
            try {
                agentLoop.sendMessage(DEFAULT_AGENT_CONV, trimmed)
                val updatedMsgs = intelStore.listConversationMessages(DEFAULT_AGENT_CONV)
                _ui.value = _ui.value.copy(agentMessages = updatedMsgs)
            } catch (t: Throwable) {
                showToast("Agent 调用失败：${t.message ?: t.toString()}")
            } finally {
                _ui.value = _ui.value.copy(agentBusy = false)
            }
        }
    }

    // ───────────────────────── 播放控制 ─────────────────────────

    fun playMedia(media: Media, episode: Episode? = null, startOffsetMs: Long? = null) {
        scope.launch {
            val eps = if (media.type == MediaType.TV) {
                MediaDetailLibrary.deduplicatedEpisodes(episodeRepository.listByShowId(media.id))
            } else emptyList()
            val targetEp = episode ?: eps.firstOrNull()
            val progressKey = targetEp?.id ?: media.id
            val savedProgress = progressRepository.get(progressKey)
            val resumeMs = startOffsetMs ?: savedProgress?.positionMs?.toLong()?.takeIf { it > 0 } ?: 0L
            val knownDurMs = savedProgress?.durationMs?.toLong()?.takeIf { it > 0 } ?: 0L
            val session = DesktopPlaybackSession(
                media = media,
                episode = targetEp,
                episodes = eps,
                displayTitle = if (targetEp != null) "${media.title} · 第${targetEp.episodeNumber}集" else media.title,
                isNetworkSource = media.path.startsWith("http") || media.path.startsWith("smb://") || media.path.startsWith("webdav"),
                knownDurationMs = knownDurMs
            )
            _ui.value = _ui.value.copy(playback = session)

            val playStartMs = System.currentTimeMillis()
            FilmlyLog.info(FilmlyLogCategory.PLAYBACK, "Desktop 开始打开媒体", mapOf("mediaId" to media.id, "title" to session.displayTitle))
            runCatching {
                val cfg = _ui.value.config
                val desc = sourceResolver.resolve(media, targetEp, cfg, resumeMs)
                player.load(desc)
                FilmlyLog.info(
                    FilmlyLogCategory.PLAYBACK,
                    "Desktop 媒体加载完成",
                    mapOf("mediaId" to media.id, "elapsedMs" to (System.currentTimeMillis() - playStartMs).toString())
                )
            }.onFailure { err ->
                FilmlyLog.error(
                    FilmlyLogCategory.PLAYBACK,
                    "Desktop 片源解析失败",
                    mapOf("mediaId" to media.id, "error" to (err.message ?: err.toString()))
                )
                // 若文件无法打开，保持播放器覆层打开以向用户显示准确错误状态与返回按钮
                val rawPath = targetEp?.fullPath ?: targetEp?.path ?: media.fullPath ?: media.path
                player.load(PlaybackSourceDescriptor(urlOrPath = rawPath, title = session.displayTitle, startPositionMs = resumeMs))
                showToast(err.message ?: "片源解析失败")
            }
        }
    }

    fun closePlayer() {
        val current = _ui.value.playback
        if (current != null) {
            FilmlyLog.info(FilmlyLogCategory.PLAYBACK, "Desktop 关闭播放器", mapOf("mediaId" to current.media.id))
        }
        val snap = player.snapshotFlow.value
        scope.launch {
            if (current != null && snap.positionMs > 0L) {
                val id = current.episode?.id ?: current.media.id
                progressRepository.upsert(
                    PlaybackProgress(
                        mediaId = id,
                        positionMs = snap.positionMs.toInt(),
                        durationMs = snap.durationMs.toInt().coerceAtLeast(snap.positionMs.toInt()),
                        updatedAtEpochMs = System.currentTimeMillis(),
                        completed = snap.durationMs > 0 && snap.positionMs >= (snap.durationMs * 0.92).toLong()
                    )
                )
                refreshLibrarySnapshot()
            }
            player.stop()
        }
        _ui.value = _ui.value.copy(playback = null)
    }

    /** 仅用于无头视觉冒烟测试：填充示例数据确保离屏截图展示完整布局。 */
    suspend fun seedSmokeRenderState() {
        appDatabase.ensureInitialized()
        intelDatabase.ensureInitialized()
        val demo = listOf(
            Media(id = "demo-1", title = "沙丘2 (2024) 2160p WEB-DL", year = "2024", type = MediaType.MOVIE, path = "demo://dune2", rating = "8.6", overview = "保罗·厄崔迪与弗雷曼人联手踏上复仇之路。", genres = listOf("科幻", "冒险"), tmdbId = 693134, isFavorite = true),
            Media(id = "demo-2", title = "星际穿越 Interstellar 1080p", year = "2014", type = MediaType.MOVIE, path = "demo://interstellar", rating = "9.4", overview = "穿越虫洞寻找人类新家园的星际远征。", genres = listOf("科幻", "剧情"), tmdbId = 157336),
            Media(id = "demo-3", title = "人生切割术 Severance", year = "2022", type = MediaType.TV, path = "demo://severance", rating = "8.9", overview = "卢蒙工业员工的记忆被工作与生活手术分割。", genres = listOf("悬疑", "科幻"), tmdbId = 95396, isFavorite = true),
            Media(id = "demo-4", title = "葬送的芙莉莲", year = "2023", type = MediaType.TV, path = "demo://frieren", rating = "9.2", overview = "打倒魔王之后的漫长旅途。", genres = listOf("动画", "奇幻"), tmdbId = 209867)
        )
        mediaRepository.upsertAll(demo)
        episodeRepository.upsertAll(
            listOf(
                Episode(id = "ep-1", showId = "demo-3", seasonNumber = 1, episodeNumber = 1, title = "关于我们的好消息", path = "demo://severance/s01e01.mkv"),
                Episode(id = "ep-2", showId = "demo-3", seasonNumber = 1, episodeNumber = 2, title = "半循环", path = "demo://severance/s01e02.mkv")
            )
        )
        progressRepository.upsert(
            PlaybackProgress(
                mediaId = "demo-1",
                positionMs = 1_540_000,
                durationMs = 9_960_000,
                updatedAtEpochMs = System.currentTimeMillis()
            )
        )
        saveConfig(
            AppConfig(
                selectedFolders = listOf("D:\\Movies", "E:\\NAS\\Series"),
                autoScanOnStartup = true,
                themeMode = "dark"
            )
        )
        refreshLibrarySnapshot(isReady = true)
    }
}
