package com.openfilmly.open_filmly.state

import android.app.Activity
import android.content.Context
import com.openfilmly.core.agent.AgentLoop
import com.openfilmly.core.cache.FilmlyImageCache
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.IntelligenceSummaryCounts
import com.openfilmly.core.database.LibraryTimestampNormalizer
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.diagnostics.FilmlyLog
import com.openfilmly.core.diagnostics.FilmlyLogCategory
import com.openfilmly.core.diagnostics.FilmlySentryClient
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.intelligence.AskFilmlyService
import com.openfilmly.core.intelligence.PlaybackMemoryService
import com.openfilmly.core.intelligence.SmartCollectionGenerator
import com.openfilmly.core.intelligence.SpoilerFreeCompanionService
import com.openfilmly.core.intelligence.SubtitleIndexingService
import com.openfilmly.core.intelligence.TechnicalAuditService
import com.openfilmly.core.llm.EmbeddedModelManager
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.OnDeviceLlamaRuntimeRegistry
import com.openfilmly.core.media.DiscoveredVideoEntry
import com.openfilmly.core.media.LibraryAutoScanResult
import com.openfilmly.core.media.LibraryMutationLock
import com.openfilmly.core.media.LibraryScannerService
import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.media.LibrarySnapshot
import com.openfilmly.core.media.OfflineMetadataCatalog
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.models.AgentConversationMessage
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.AskFilmlyResult
import com.openfilmly.core.models.CompanionResponse
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaLibraryQuery
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.models.SmartCollection
import com.openfilmly.core.models.WatchEventKind
import com.openfilmly.core.network.JdkHttpTransport
import com.openfilmly.core.network.LocalHttpRangeProxyServer
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.WebDavService
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackEngineRouter
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackSourceResolver
import com.openfilmly.core.purchase.ProEntitlementState
import com.openfilmly.core.purchase.ProEntitlementStore
import com.openfilmly.open_filmly.BuildConfig
import com.openfilmly.open_filmly.platform.AndroidSecretStore
import com.openfilmly.open_filmly.platform.AndroidSqlDriver
import com.openfilmly.open_filmly.platform.LlamatikOnDeviceRuntime
import com.openfilmly.open_filmly.platform.PlayBillingGatewayImpl
import com.openfilmly.open_filmly.playback.LibVlcPlaybackEngine
import com.openfilmly.open_filmly.playback.Media3ExoPlayerEngine
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.File

enum class OverlayRoute {
    NONE,
    CONFIG,
    AI_PROVIDER_SETTINGS,
    AGENT_CHAT,
    PAYWALL
}

data class PlayerTarget(
    val mediaId: String,
    val episodeId: String? = null,
    val startOffsetMs: Long? = null,
    val sessionId: Long = 0L,
    val ephemeralMedia: Media? = null
)

data class AppUiSnapshot(
    val isReady: Boolean = false,
    val themeMode: String = "dark",
    val activeTab: FilmlyDockTab = FilmlyDockTab.HOME,
    val selectedShelf: LibraryShelf? = null,
    val detailMediaId: String? = null,
    val playerTarget: PlayerTarget? = null,
    val overlayRoute: OverlayRoute = OverlayRoute.NONE,
    val allMedia: List<Media> = emptyList(),
    val continueWatching: List<ContinueWatchingItem> = emptyList(),
    val smartCollections: List<SmartCollection> = emptyList(),
    val detailEpisodes: List<Episode> = emptyList(),
    val config: AppConfig = AppConfig(),
    val preferredPlayer: PlaybackEngineKind = PlaybackEngineKind.EXOPLAYER,
    val proState: ProEntitlementState = ProEntitlementState(),
    val intelCounts: IntelligenceSummaryCounts = IntelligenceSummaryCounts(0, 0, 0, 0, 0, 0, 0, 0, 0),
    val searchQuery: String = "",
    val ftsResults: List<Media> = emptyList(),
    val askResult: AskFilmlyResult? = null,
    val askLoading: Boolean = false,
    val companionResponse: CompanionResponse? = null,
    val companionLoading: Boolean = false,
    val agentMessages: List<AgentConversationMessage> = emptyList(),
    val agentBusy: Boolean = false,
    val llmTestMessage: String = "",
    val sourceStatusMessage: String = "",
    val bannerMessage: String = ""
)

/**
 * Android 端全局响应式状态容器（单向数据流 + Core 持久化联动）。
 */
class AppState(
    context: Context,
    private val uiTestingSeed: Boolean = false
) {
    /** 是否由 UI 测试以内存演示库启动（`ui_testing` intent extra）。 */
    val isUiTesting: Boolean get() = uiTestingSeed

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private val http = JdkHttpTransport()

    internal val appScope: CoroutineScope get() = scope
    internal val appHttp: JdkHttpTransport get() = http
    internal var agentSessionStorage: AgentSessionController? = null
    private val secretStore = AndroidSecretStore(appContext)
    val billingGateway = PlayBillingGatewayImpl(appContext)

    private val dbDir = File(appContext.filesDir, "filmly_db").apply { mkdirs() }
    val modelsDir = File(appContext.filesDir, "filmly_models").apply { mkdirs() }
    val appDatabase = AppDatabase(AndroidSqlDriver(appContext, File(dbDir, "open_filmly.db").absolutePath))
    val intelDatabase = IntelligenceDatabase(AndroidSqlDriver(appContext, File(dbDir, "open_filmly_intel.db").absolutePath))
    val offlineCatalog = OfflineMetadataCatalog(AndroidSqlDriver(appContext, File(dbDir, "offline_catalog.db").absolutePath))
    val onDeviceLlamaRuntime = LlamatikOnDeviceRuntime()

    val mediaRepository = MediaRepository(appDatabase)
    val episodeRepository = EpisodeRepository(appDatabase)
    val configRepository = ConfigRepository(appDatabase, secretStore)
    val progressRepository = PlaybackProgressRepository(appDatabase)
    val intelStore = IntelligenceStore(intelDatabase)
    val proStore = ProEntitlementStore(
        secretStore = secretStore,
        billingGateway = billingGateway,
        defaultDebugUnlock = BuildConfig.DEBUG,
    )
    val imageCache = FilmlyImageCache(File(appContext.cacheDir, "posters"), http)
    val smbService = SmbService()
    val rangeProxy = LocalHttpRangeProxyServer()
    val sourceResolver = PlaybackSourceResolver(smbService, rangeProxy)

    private val tmdbService = TmdbMetadataService(http)
    private val scannerService = LibraryScannerService(mediaRepository, episodeRepository, tmdbService)
    private val subtitleIndexing = SubtitleIndexingService(intelStore) { currentLlmClientOrNull() }
    private val auditService = TechnicalAuditService(mediaRepository, intelStore)
    private val collectionGenerator = SmartCollectionGenerator(mediaRepository, intelStore)
    private val memoryService = PlaybackMemoryService(intelStore)
    private val askService = AskFilmlyService(mediaRepository, intelStore) { currentLlmClientOrNull() }
    private val companionService = SpoilerFreeCompanionService(intelStore) { currentLlmClientOrNull() }
    private val agentLoop = AgentLoop(mediaRepository, intelStore) { currentLlmClientOrNull() }

    val playbackRouter = PlaybackEngineRouter(
        factories = mapOf(
            PlaybackEngineKind.EXOPLAYER to { Media3ExoPlayerEngine(appContext) },
            PlaybackEngineKind.LIBVLC to { LibVlcPlaybackEngine(appContext) }
        )
    )

    private val _ui = MutableStateFlow(AppUiSnapshot())
    val ui: StateFlow<AppUiSnapshot> = _ui.asStateFlow()

    private val defaultConversationId = "default-filmly-agent"

    /** 壳层导航栈、全局浮层、Snackbar、付费墙宿主等状态（Compose 快照状态，可在 Composable 中直接读取）。 */
    val shell = ShellController(isProUnlocked = { proStore.isProUnlocked })

    /**
     * 媒体库视图数据（去重列表 / 互斥货架计数 / 首页货架 / 最近播放；Compose 快照状态）。
     * 实现与其余成员（`refreshLibrary()`、`resumePlayback()` 等）见 `AppStateLibrary.kt`。android-home 维护。
     */
    val libraryData = LibraryViewData()

    /**
     * 媒体库只读快照：显示任何分类数量 / 货架内容都从这里取，口径与 Flutter 一致。
     * 每次 [refreshState] 之后重建。
     */
    val librarySnapshot: LibrarySnapshot get() = libraryData.snapshot

    /** 媒体库整理与后台元数据补全共用的写锁与并发控制状态（`AppStateLibraryAutoScan.kt` 使用）。 */
    internal val libraryMutationLock = LibraryMutationLock()
    internal var libraryAutoScanTask: Deferred<LibraryAutoScanResult>? = null
    internal var libraryEnrichment = LibraryEnrichmentState()

    init {
        OnDeviceLlamaRuntimeRegistry.register(onDeviceLlamaRuntime) {
            EmbeddedModelManager.modelFile(modelsDir).absolutePath
        }
        scope.launch {
            initialize()
        }
    }

    fun attachActivity(activity: Activity?) {
        billingGateway.attachActivity(activity)
    }

    private suspend fun initialize() {
        val startMs = System.currentTimeMillis()
        FilmlyLog.info(FilmlyLogCategory.APP, "Android AppState.initialize 开始")
        appDatabase.ensureInitialized()
        // 旧版 Flutter 媒体库自动迁移（见 `AppStateLibrary.kt`）：必须在打开智能库、写入任何数据之前。
        val legacyMigration = if (uiTestingSeed) {
            null
        } else {
            libraryMigrateLegacyDatabaseIfNeeded(appContext.dataDir, appContext.cacheDir)
        }
        runCatching { LibraryTimestampNormalizer.normalize(appDatabase) }
        intelDatabase.ensureInitialized()
        runCatching { rangeProxy.start() }

        // 演示片库只在 UI 测试模式写入；正式启动时空库显示「开始构建你的影视库」引导（与 Flutter / Apple 原生版一致）。
        if (uiTestingSeed && mediaRepository.count() == 0) {
            seedShowcaseLibrary()
        }

        val cfg = configRepository.loadConfig()
        FilmlySentryClient.shared.configure(cfg.sentryDsn, cfg.crashReportingEnabled)
        val playerPref = PlaybackEngineKind.fromRaw(configRepository.getPreferredPlayer())
        proStore.startObservingTransactions(scope)
        val pro = proStore.load()
        scope.launch {
            proStore.state.collect { latestPro ->
                _ui.value = _ui.value.copy(proState = latestPro)
            }
        }

        refreshState(
            config = cfg,
            preferredPlayer = playerPref,
            proState = pro,
            isReady = true
        )
        FilmlyLog.info(
            FilmlyLogCategory.APP,
            "Android AppState.initialize 完成",
            mapOf("elapsedMs" to (System.currentTimeMillis() - startMs).toString())
        )
        legacyMigration?.bannerMessage?.let { shell.showToast(it) }
    }

    private fun currentLlmClientOrNull() =
        runCatching { LlmClientFactory.createActive(_ui.value.config.effectiveLlmSettings, http) }.getOrNull()

    suspend fun refreshState(
        config: AppConfig? = null,
        preferredPlayer: PlaybackEngineKind? = null,
        proState: ProEntitlementState? = null,
        isReady: Boolean = _ui.value.isReady
    ) {
        val allMedia = mediaRepository.all()
        val cw = progressRepository.listContinueWatching(mediaRepository)
        val collections = intelStore.listSmartCollections()
        val counts = intelStore.summaryCounts()
        val msgs = intelStore.listConversationMessages(defaultConversationId)
        val cfg = config ?: _ui.value.config

        _ui.value = _ui.value.copy(
            isReady = isReady,
            themeMode = cfg.themeMode,
            config = cfg,
            preferredPlayer = preferredPlayer ?: _ui.value.preferredPlayer,
            proState = proState ?: _ui.value.proState,
            allMedia = allMedia,
            continueWatching = cw,
            smartCollections = collections,
            intelCounts = counts,
            agentMessages = msgs
        )
        rebuildLibrarySnapshot()
    }

    /**
     * 只重新读取媒体条目并重建媒体库快照（不碰配置、Agent 对话等无关状态）。
     * 供后台元数据补全分批回调刷新界面使用。
     */
    internal suspend fun reloadLibraryMedia() {
        val allMedia = runCatching { mediaRepository.all() }.getOrNull() ?: return
        val cw = runCatching { progressRepository.listContinueWatching(mediaRepository) }
            .getOrDefault(_ui.value.continueWatching)
        _ui.value = _ui.value.copy(
            allMedia = allMedia,
            continueWatching = cw,
        )
        rebuildLibrarySnapshot()
    }

    // ───────────────────────── 壳层导航（android-shell 维护）─────────────────────────
    // 实现见 `AppStateShell.kt` 的 [ShellController]；契约与 Swift `AppState+Shell.swift` 同名同语义。

    /** 当前是否为宽屏侧边栏布局（最短边 ≥ 600 且宽 ≥ 840）。 */
    val usesSidebarLayout: Boolean get() = shell.usesSidebarLayout

    /** 是否存在可返回的上一页（等价 `context.canPop()`）。 */
    val shellCanPop: Boolean get() = shell.canPop

    /** Agent 页的初始提示词 / 斜杠指令（对应 Flutter `/agent?prompt=`），由 Agent 页读取后置 null。 */
    var pendingAgentPrompt: String?
        get() = shell.pendingAgentPrompt
        set(value) {
            shell.pendingAgentPrompt = value
        }

    /** 等价 Flutter `context.push(...)`。 */
    fun shellPush(destination: AppDestination) = shell.push(destination)

    /** 等价 Flutter `context.go(...)`：清栈换根。 */
    fun shellGo(item: ShellRootItem) = shell.go(item)

    /** 等价 `context.go('/' | '/sources' | '/search' | '/me')`。 */
    fun shellSelectDockTab(tab: FilmlyDockTab) = shell.selectDockTab(tab)

    /** 等价 Flutter `context.canPop() ? context.pop() : context.go('/')`。 */
    fun shellGoBack() = shell.goBack()

    /** 打开 Filmly Agent，可附带初始提示词或斜杠指令（未解锁时壳层显示整页买断门控）。 */
    fun openAgent(prompt: String? = null) = shell.openAgent(prompt)

    /** 等价 Flutter `/ask?q=...` → `/agent?prompt=/find ...`。 */
    fun openAskFilmly(query: String? = null) = shell.openAskFilmly(query)

    /** 已解锁则立即执行 [action]；否则先弹付费墙，买断或恢复成功后再执行。 */
    fun requireAiPro(action: () -> Unit) = shell.requireAiPro(action)

    /** 弹出 AI Pro 付费墙；[onUnlocked] 在弹层关闭且权益已解锁时执行。 */
    fun presentAiProPaywall(onUnlocked: (() -> Unit)? = null) = shell.presentAiProPaywall(onUnlocked)

    /** 显示一条 Snackbar（Flutter SnackBar 样式，4 秒后自动消失）。 */
    fun showToast(message: String) = shell.showToast(message)

    /** 弹出全局搜索浮层（首页搜索按钮 / 侧边栏搜索占位框 / ⌘F）。 */
    fun presentGlobalSearch() = shell.presentGlobalSearch()

    /** 弹出或收起命令面板（⌘K）。 */
    fun toggleCommandPalette() = shell.toggleCommandPalette()

    /** 在「正在打开…」加载层下执行 [action]（对应 Flutter `withPlayerLaunchLoading`）。 */
    suspend fun <T> withPlayerLaunchLoading(action: suspend () -> T): T =
        shell.withPlayerLaunchLoading(action)

    // ── 旧入口：保留为到新壳层 API 的薄委托，页面任务迁移完成后删除 ──

    fun selectTab(tab: FilmlyDockTab) = shell.selectDockTab(tab)

    fun selectShelf(shelf: LibraryShelf?) {
        _ui.value = _ui.value.copy(selectedShelf = shelf)
    }

    fun openDetail(mediaId: String) {
        shell.push(AppDestination.MediaDetail(mediaId))
        scope.launch {
            val eps = episodeRepository.listByShowId(mediaId)
            _ui.value = _ui.value.copy(detailEpisodes = eps)
        }
    }

    fun closeDetail() = shell.goBack()

    fun openOverlay(route: OverlayRoute) {
        when (route) {
            OverlayRoute.NONE -> Unit
            OverlayRoute.CONFIG -> shell.push(AppDestination.Config)
            OverlayRoute.AI_PROVIDER_SETTINGS -> shell.push(AppDestination.AiSettings())
            OverlayRoute.AGENT_CHAT -> shell.openAgent()
            OverlayRoute.PAYWALL -> shell.presentAiProPaywall()
        }
    }

    fun closeOverlay() {
        _ui.value = _ui.value.copy(llmTestMessage = "")
        if (shell.showAiProPaywall) shell.dismissAiProPaywall() else shell.goBack()
    }

    fun openAgentUnchecked() = shell.openAgent()

    fun setThemeMode(mode: String) {
        val normalized = if (mode.equals("light", true)) "light" else "dark"
        _ui.value = _ui.value.copy(
            themeMode = normalized,
            config = _ui.value.config.copy(themeMode = normalized)
        )
        scope.launch {
            configRepository.saveThemeMode(normalized)
        }
    }

    fun setPreferredPlayer(kind: PlaybackEngineKind) {
        _ui.value = _ui.value.copy(preferredPlayer = kind)
        scope.launch {
            configRepository.savePreferredPlayer(kind.rawValue)
        }
    }

    fun toggleFavorite(mediaId: String) {
        scope.launch {
            val current = mediaRepository.findById(mediaId) ?: return@launch
            mediaRepository.setFavorite(mediaId, !current.isFavorite)
            memoryService.recordEvent(mediaId, WatchEventKind.FAVORITED)
            refreshState()
        }
    }

    /** 当前活动播放器会话的关闭钩子与进度读取钩子（由 `PlayerSessionModel` 绑定，android-player 维护）。 */
    internal var activePlayerCloseHandler: (() -> Unit)? = null
    internal var activePlayerPositionProvider: (() -> Long?)? = null
    private var playerSessionSeq: Long = 0L

    fun openPlayer(mediaId: String, episodeId: String? = null, offsetMs: Long? = null) {
        playerSessionSeq += 1L
        _ui.value = _ui.value.copy(
            playerTarget = PlayerTarget(
                mediaId = mediaId,
                episodeId = episodeId,
                startOffsetMs = offsetMs,
                sessionId = playerSessionSeq
            ),
            companionResponse = null
        )
    }

    /** 直接播放浏览器内的未入库媒体条目（SMB / WebDAV 临时条目）。 */
    fun openPlayer(media: Media, episodeId: String? = null, offsetMs: Long? = null) {
        playerSessionSeq += 1L
        _ui.value = _ui.value.copy(
            playerTarget = PlayerTarget(
                mediaId = media.id,
                episodeId = episodeId,
                startOffsetMs = offsetMs,
                sessionId = playerSessionSeq,
                ephemeralMedia = media
            ),
            companionResponse = null
        )
    }

    internal fun clearPlayerTargetAndRefresh() {
        _ui.value = _ui.value.copy(playerTarget = null, companionResponse = null)
        scope.launch { refreshState() }
    }

    fun closePlayer() {
        val handler = activePlayerCloseHandler
        if (handler != null) {
            handler.invoke()
            return
        }
        val target = _ui.value.playerTarget ?: return
        scope.launch {
            val snap = playbackRouter.currentEngine?.snapshotFlow?.value
            if (snap != null && snap.positionMs > 0L && snap.durationMs > 0L) {
                PlaybackProgress.capture(
                    mediaId = target.episodeId ?: target.mediaId,
                    positionMs = snap.positionMs.toInt(),
                    durationMs = snap.durationMs.toInt()
                )?.let { progress ->
                    progressRepository.upsert(progress)
                }
            }
            playbackRouter.release()
            _ui.value = _ui.value.copy(playerTarget = null, companionResponse = null)
            refreshState()
        }
    }

    fun switchPlayerEngineInSession(kind: PlaybackEngineKind) {
        scope.launch {
            playbackRouter.switchEngineKeepingPosition(kind)
            setPreferredPlayer(kind)
        }
    }

    fun updateSearchQuery(q: String) {
        _ui.value = _ui.value.copy(searchQuery = q)
        scope.launch {
            val hits = if (q.isBlank()) emptyList() else mediaRepository.query(MediaLibraryQuery(searchQuery = q))
            _ui.value = _ui.value.copy(ftsResults = hits)
        }
    }

    fun askFilmly(query: String) {
        if (!proStore.isProUnlocked) {
            shell.presentAiProPaywall()
            return
        }
        _ui.value = _ui.value.copy(askLoading = true)
        scope.launch {
            val res = askService.ask(query)
            _ui.value = _ui.value.copy(askResult = res, askLoading = false)
        }
    }

    fun askCompanionAtPosition(question: String, simulatedPositionMs: Int? = null) {
        if (!proStore.isProUnlocked) {
            shell.presentAiProPaywall()
            return
        }
        val mediaId = _ui.value.playerTarget?.mediaId ?: return
        _ui.value = _ui.value.copy(companionLoading = true)
        scope.launch {
            val media = mediaRepository.findById(mediaId) ?: return@launch
            val snap = playbackRouter.currentEngine?.snapshotFlow?.value
            val posMs = simulatedPositionMs ?: snap?.positionMs?.toInt() ?: 300_000
            val durMs = snap?.durationMs?.toInt()?.takeIf { it > 0 } ?: 7_200_000
            val reply = companionService.askAtPosition(media, posMs, durMs, question)
            _ui.value = _ui.value.copy(companionResponse = reply, companionLoading = false)
        }
    }

    fun sendAgentMessage(input: String) {
        if (input.isBlank()) return
        if (!proStore.isProUnlocked) {
            shell.presentAiProPaywall()
            return
        }
        _ui.value = _ui.value.copy(agentBusy = true)
        scope.launch {
            agentLoop.sendMessage(defaultConversationId, input)
            refreshState()
            _ui.value = _ui.value.copy(agentBusy = false)
        }
    }

    fun applyAgentRun(runId: String) {
        _ui.value = _ui.value.copy(agentBusy = true)
        scope.launch {
            agentLoop.confirmAndApplyRun(defaultConversationId, runId)
            refreshState()
            _ui.value = _ui.value.copy(agentBusy = false)
        }
    }

    fun rollbackAgentRun(runId: String) {
        _ui.value = _ui.value.copy(agentBusy = true)
        scope.launch {
            agentLoop.rollbackRun(defaultConversationId, runId)
            refreshState()
            _ui.value = _ui.value.copy(agentBusy = false)
        }
    }

    fun addSource(source: ResourceSource) {
        scope.launch {
            val updated = _ui.value.config.copy(
                resourceSources = _ui.value.config.resourceSources + source
            )
            configRepository.saveConfig(updated)
            refreshState(config = updated)
        }
    }

    fun removeSource(sourceId: String) {
        scope.launch {
            val updated = _ui.value.config.copy(
                resourceSources = _ui.value.config.resourceSources.filterNot { it.id == sourceId }
            )
            configRepository.saveConfig(updated)
            refreshState(config = updated)
        }
    }

    fun testSourceConnection(source: ResourceSource) {
        _ui.value = _ui.value.copy(sourceStatusMessage = "正在测试「${source.name}」连通性…")
        scope.launch {
            val ok = when (source.type) {
                ResourceSourceType.WEBDAV -> runCatching { WebDavService(http).testConnection(source) }.getOrDefault(false)
                ResourceSourceType.SMB -> SmbService().testTcpReachability(
                    source.endpoint.substringBefore(':'),
                    source.port.toIntOrNull() ?: 445
                )
                ResourceSourceType.LOCAL -> File(source.path).exists()
                else -> false
            }
            _ui.value = _ui.value.copy(
                sourceStatusMessage = if (ok) "「${source.name}」连接正常 ✓" else "「${source.name}」在当前离线网络下不可达"
            )
        }
    }

    fun runManualRescanDemo() {
        scope.launch {
            scannerService.ingestEntries(
                entries = listOf(
                    DiscoveredVideoEntry("/NAS/Movies/银翼杀手2049.2017.2160p.HDR.x265.mkv")
                )
            )
            collectionGenerator.generateAndSave()
            refreshState()
            shell.showToast("扫描完成，已刷新片库与智能片单")
        }
    }

    fun saveLlmProvider(providerId: String, apiKey: String, baseUrl: String, model: String) {
        scope.launch {
            val currentLlm = _ui.value.config.effectiveLlmSettings
            val newMap = currentLlm.providers.toMutableMap()
            newMap[providerId] = LlmProviderConfig(apiKey = apiKey, baseUrl = baseUrl, model = model)
            val newLlm = currentLlm.copy(activeProviderId = providerId, providers = newMap)
            val updated = _ui.value.config.copy(llm = newLlm)
            configRepository.saveConfig(updated)
            refreshState(config = updated)
            _ui.value = _ui.value.copy(llmTestMessage = "已安全加密保存「$providerId」模型配置")
        }
    }

    fun testLlmConnection(providerId: String, apiKey: String, baseUrl: String, model: String) {
        _ui.value = _ui.value.copy(llmTestMessage = "正在连通校验 $providerId …")
        scope.launch {
            val startedAt = System.currentTimeMillis()
            val result = runCatching {
                val client = LlmClientFactory.create(
                    providerId,
                    LlmProviderConfig(apiKey = apiKey, baseUrl = baseUrl, model = model),
                    http
                )
                client.testConnection()
            }
            val elapsedMs = (System.currentTimeMillis() - startedAt).coerceAtLeast(0L)
            val msg = result.fold(
                onSuccess = {
                    val usedModel = it.model.ifBlank { model }
                    "✓ 连通成功 ($usedModel · ${elapsedMs}ms): ${it.text}"
                },
                onFailure = { "✗ ${it.message ?: "连接失败"}" }
            )
            _ui.value = _ui.value.copy(llmTestMessage = msg)
        }
    }

    fun setDeveloperBypass(enabled: Boolean) {
        scope.launch {
            val updated = proStore.setDeveloperBypass(enabled)
            _ui.value = _ui.value.copy(proState = updated)
        }
    }

    /** 仅内存保存的「模拟未购买」开关，用于开发者在 Debug 构建预览付费墙。 */
    fun setProSimulateLocked(locked: Boolean) {
        val updated = proStore.setSimulateLocked(locked)
        _ui.value = _ui.value.copy(proState = updated)
    }

    /** 重新向 Google Play 查询商品价格与可用性。 */
    fun refreshProProduct() {
        scope.launch {
            val updated = proStore.refreshProduct()
            _ui.value = _ui.value.copy(proState = updated)
        }
    }

    fun purchaseProLifetime() {
        scope.launch {
            proStore.purchaseLifetime()
            _ui.value = _ui.value.copy(proState = proStore.state.value)
        }
    }

    fun restoreProPurchases() {
        scope.launch {
            proStore.restorePurchases()
            _ui.value = _ui.value.copy(proState = proStore.state.value)
        }
    }

    fun clearWatchMemory() {
        scope.launch {
            memoryService.clearAllMemory()
            refreshState()
        }
    }

    /**
     * 立即把新配置应用到界面状态（主题、TMDB 镜像地址等即时生效）；不落盘、不重读媒体库。
     * 对应 Flutter `ConfigNotifier.save` 里先行的 `state = AsyncData(config)`。
     * 持久化见 `AppStateConfig.kt` 的 `configSave`。android-search-me 维护。
     */
    internal fun configApplyInMemory(config: AppConfig) {
        _ui.value = _ui.value.copy(config = config, themeMode = config.themeMode)
    }

    fun filteredMedia(): List<Media> {
        val shelf = _ui.value.selectedShelf ?: return _ui.value.allMedia
        return _ui.value.allMedia.filter { LibraryShelfClassifier.matches(it, shelf) }
    }

    private suspend fun seedShowcaseLibrary() {
        val sampleMedia = listOf(
            Media(
                id = "m-interstellar",
                tmdbId = 157336,
                title = "星际穿越",
                year = "2014",
                type = MediaType.MOVIE,
                path = "/NAS/4K/Interstellar.2014.2160p.HDR10.x265.Atmos.mkv",
                posterPath = "poster://interstellar",
                rating = "9.4",
                overview = "在地球沙尘暴肆虐的未来，前宇航员库珀告别家人穿越土星虫洞，跨越五维时空寻找人类延续的微光。",
                genres = listOf("科幻", "冒险", "剧情"),
                isFavorite = true
            ),
            Media(
                id = "tv-severance",
                tmdbId = 95396,
                title = "人生切割术",
                year = "2022",
                type = MediaType.TV,
                path = "/NAS/TV/Severance",
                posterPath = "poster://severance",
                rating = "9.1",
                overview = "卢蒙工业员工接受记忆分离手术，工作记忆与私人记忆被彻底切开，真相藏在冷峻走廊深处。",
                genres = listOf("悬疑", "科幻", "惊悚"),
                isFavorite = true
            ),
            Media(
                id = "m-dune2",
                tmdbId = 693134,
                title = "沙丘2",
                year = "2024",
                type = MediaType.MOVIE,
                path = "/NAS/4K/Dune.Part.Two.2024.2160p.DV.TrueHD.mkv",
                posterPath = "poster://dune2",
                rating = "8.3",
                overview = "保罗·厄崔迪与弗雷曼人结盟，驾驭沙虫向宿命中的星际秩序发起反击。",
                genres = listOf("科幻", "动作", "冒险")
            ),
            Media(
                id = "m-chihiro",
                tmdbId = 129,
                title = "千与千寻",
                year = "2001",
                type = MediaType.MOVIE,
                path = "/NAS/Anime/Spirited.Away.2001.1080p.FLAC.mkv",
                posterPath = "poster://chihiro",
                rating = "9.4",
                overview = "误入神明汤屋的小女孩千寻，在失去名字后凭勇敢与善意找回归途。",
                genres = listOf("动画", "奇幻", "冒险"),
                isFavorite = true
            ),
            Media(
                id = "m-oppenheimer",
                tmdbId = 872585,
                title = "奥本海默",
                year = "2023",
                type = MediaType.MOVIE,
                path = "/NAS/Movies/Oppenheimer.2023.2160p.IMAX.HDR.mkv",
                posterPath = "poster://oppenheimer",
                rating = "8.8",
                overview = "洛斯阿拉莫斯的倒计时改变人类文明进程，理想与良知在历史听证会中剧烈碰撞。",
                genres = listOf("剧情", "传记", "历史")
            ),
            Media(
                id = "m-planet-earth",
                tmdbId = 225634,
                title = "行星地球 III",
                year = "2023",
                type = MediaType.TV,
                path = "/NAS/Documentary/PlanetEarth3.S01E01.2160p.mkv",
                posterPath = "poster://planet",
                rating = "9.5",
                overview = "横跨五大洲荒野与深海，记录生命在人类纪的顽强适应与奇观。",
                genres = listOf("纪录片", "自然")
            )
        )
        mediaRepository.upsertAll(sampleMedia)

        episodeRepository.upsertAll(
            listOf(
                Episode("ep-sev-1", "tv-severance", 1, 1, "关于地狱的良苦用心", "/NAS/TV/Severance/S01E01.mkv"),
                Episode("ep-sev-2", "tv-severance", 1, 2, "半环路记忆隔离", "/NAS/TV/Severance/S01E02.mkv"),
                Episode("ep-sev-3", "tv-severance", 1, 3, "永恒之翼部门巡礼", "/NAS/TV/Severance/S01E03.mkv")
            )
        )

        PlaybackProgress.capture("m-interstellar", 2_640_000, 10_140_000)?.let {
            progressRepository.upsert(it)
        }
        PlaybackProgress.capture("tv-severance", 1_420_000, 3_300_000)?.let {
            progressRepository.upsert(it)
        }

        // 构建部分字幕与技术画像，以便离线即可展示 Ask Filmly / 无剧透伴看 / Agent /audit
        subtitleIndexing.indexSubtitleText(
            sampleMedia.first(),
            """
                1
                00:02:10,000 --> 00:02:18,000
                不要温和地走进那个良夜，墨菲，留给我们的引力方程时间不多了。

                2
                01:58:00,000 --> 01:58:10,000
                原来五维超立方体里的“幽灵”，一直是库珀自己用引力波传递的二进制坐标！
            """.trimIndent()
        )
        sampleMedia.forEach { m -> auditService.inferAndSaveTechnicalProfile(m, 16_400_000_000L) }
        collectionGenerator.generateAndSave()
        memoryService.recordEvent("m-interstellar", WatchEventKind.STARTED, positionMs = 2_640_000)

        val defaultConfig = AppConfig(
            tmdbApiKey = "",
            themeMode = "dark",
            resourceSources = listOf(
                ResourceSource(
                    id = "demo-smb",
                    name = "客厅 10G NAS (SMB)",
                    type = ResourceSourceType.SMB,
                    endpoint = "192.168.31.252",
                    port = "445",
                    username = "xiaoyu",
                    path = "Movies/4K"
                ),
                ResourceSource(
                    id = "demo-webdav",
                    name = "树莓派影音 WebDAV",
                    type = ResourceSourceType.WEBDAV,
                    endpoint = "192.168.31.252",
                    protocolScheme = "http",
                    port = "8080",
                    username = "xiaoyu",
                    path = "dav"
                )
            )
        )
        configRepository.saveConfig(defaultConfig)
        if (uiTestingSeed) {
            proStore.setDeveloperBypass(false)
        }
        agentLoop.ensureConversation(defaultConversationId, "媒体库智能管家")
    }
}
