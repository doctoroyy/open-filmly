import Foundation
import OpenFilmlyCore
import SwiftUI

/// 导航详情或弹出页面路由描述。
public enum AppDestination: Hashable, Identifiable {
    case mediaDetail(String)
    case agentWorkbench
    case askFilmly
    case intelligenceHub
    case config
    case aiSettings
    case paywall
    case favorites
    case recentPlayed
    case shelfGrid(LibraryShelf)
    case smbBrowser(ResourceSource)
    case webDavBrowser(ResourceSource)
    case openListBrowser(ResourceSource)
    case embyBrowser(ResourceSource)
    case localFolders
    /// 「添加新文件源」类型选择页（Flutter `/sources/add`）。
    case addResourceSource
    /// 文件源连接信息编辑页（Flutter `/sources/edit?type=&sourceId=`）。
    case editResourceSource(type: ResourceSourceType, sourceId: String?)

    public var id: String {
        switch self {
        case .mediaDetail(let mid): return "detail_\(mid)"
        case .agentWorkbench: return "agent"
        case .askFilmly: return "ask"
        case .intelligenceHub: return "intel"
        case .config: return "config"
        case .aiSettings: return "ai_settings"
        case .paywall: return "paywall"
        case .favorites: return "favorites"
        case .recentPlayed: return "recent"
        case .shelfGrid(let s): return "shelf_\(s.rawValue)"
        case .smbBrowser(let src): return "smb_\(src.id)"
        case .webDavBrowser(let src): return "webdav_\(src.id)"
        case .openListBrowser(let src): return "openlist_\(src.id)"
        case .embyBrowser(let src): return "emby_\(src.id)"
        case .localFolders: return "local_folders"
        case .addResourceSource: return "sources_add"
        case .editResourceSource(let type, let sourceId): return "sources_edit_\(type.rawValue)_\(sourceId ?? "new")"
        }
    }
}

/// 播放器展示上下文载体。
public struct ActivePlaybackContext: Identifiable {
    public let id = UUID()
    public let media: Media
    public let episode: Episode?
    public let startOffsetMs: Int?

    public init(media: Media, episode: Episode? = nil, startOffsetMs: Int? = nil) {
        self.media = media
        self.episode = episode
        self.startOffsetMs = startOffsetMs
    }
}

/// macOS 侧边栏路由。
public enum MacSidebarItem: Hashable, Identifiable {
    case home
    case shelf(LibraryShelf)
    case sources
    case search
    case askFilmly
    case agent
    case intelligence
    case favorites
    case recent
    case settings
    case aiSettings
    case paywall

    public var id: String {
        switch self {
        case .home: return "home"
        case .shelf(let s): return "shelf_\(s.rawValue)"
        case .sources: return "sources"
        case .search: return "search"
        case .askFilmly: return "ask"
        case .agent: return "agent"
        case .intelligence: return "intel"
        case .favorites: return "favorites"
        case .recent: return "recent"
        case .settings: return "settings"
        case .aiSettings: return "ai_settings"
        case .paywall: return "paywall"
        }
    }
}

/// Open Filmly 纯原生全局可观察状态容器，统管数据库、播放协调、网络源、AI 与付费权益。
@MainActor
@Observable
public final class AppState {
    // 核心存储与服务
    public private(set) var appDatabase: AppDatabase?
    public private(set) var intelligenceStore: IntelligenceStore?
    public private(set) var mediaRepo: MediaRepository?
    public private(set) var episodeRepo: EpisodeRepository?
    public private(set) var configRepo: ConfigRepository?
    public private(set) var progressRepo: PlaybackProgressRepository?

    public private(set) var agentService: AgentConversationService?
    public private(set) var searchService: SemanticSearchService?
    public private(set) var spoilerGuard: SpoilerGuardService?
    public private(set) var smartCollectionService: SmartCollectionService?
    public private(set) var healthService: LibraryHealthService?
    public private(set) var memoryService: PersonalMemoryService?
    public private(set) var indexer: LibraryIntelligenceIndexer?

    public let smbService = SmbService()
    public private(set) var proxyServer: LocalHttpRangeProxyServer?
    public let embyService = EmbyService()
    public let entitlementStore: ProEntitlementStore

    // UI 状态
    public var config: AppConfig = AppConfig()
    public var themePreference: FilmlyThemePreference = .dark
    public var selectedDockTab: FilmlyDockTab = .home
    public var selectedMacItem: MacSidebarItem? = .home
    public var selectedShelfFilter: LibraryShelf? = nil
    public var searchQuery: String = ""

    public var homeNavPath: [AppDestination] = []
    public var sourcesNavPath: [AppDestination] = []
    public var searchNavPath: [AppDestination] = []
    public var meNavPath: [AppDestination] = []

    public var activePlayback: ActivePlaybackContext?
    public var showCommandPalette: Bool = false
    #if DEBUG
    public var debugClosePlayerRequest: Int = 0
    #endif

    // 壳层状态（shell 任务维护，方法实现见 `AppState+Shell.swift`）
    /// Agent 页的初始提示词 / 斜杠指令（对应 Flutter `/agent?prompt=`），由 Agent 页读取后置 nil。
    public var pendingAgentPrompt: String?
    /// 每次带 prompt 打开 Agent 时自增，用于让已显示的 Agent 根页重新读取 `pendingAgentPrompt`。
    public var shellAgentEpoch: Int = 0
    /// Filmly Agent 会话控制器（agent 任务维护，惰性创建，见 `AppState+Agent.swift`）。
    @ObservationIgnored var agentSessionStorage: AgentSessionController?
    /// 当前是否为桌面侧边栏布局（macOS 恒为 true；iPad 宽度 ≥ 840 且非手机时为 true）。
    public var usesSidebarLayout: Bool = AppState.shellDefaultUsesSidebarLayout
    /// ⌘F 全局搜索浮层。
    public var showGlobalSearch: Bool = false
    /// AI Pro 付费墙弹层。
    public var showAiProPaywall: Bool = false
    /// 从空库引导页一键跳转设置页并自动唤起旧版数据库导入选择器。
    public var pendingOpenDatabaseImport: Bool = false
    /// 付费墙关闭后，若已解锁则继续执行的动作。
    public var shellPendingProAction: (@MainActor () -> Void)?
    /// Snackbar 序号：同一文案重复出现时也能重新计时。
    public var shellToastSerial: Int = 0
    /// 启动自动扫描只跑一次。
    public var shellStartupScanStarted: Bool = false
    /// 正在进行的媒体库整理阶段（见 `runLibraryAutoScan()`），用来避免启动扫描与手动刷新并发整理同一个库。
    @ObservationIgnored var libraryAutoScanTask: Task<LibraryAutoScanResult, Never>?
    /// 后台元数据补全的状态（见 `AppState+Library.swift`）。
    @ObservationIgnored var libraryEnrichment = LibraryEnrichmentState()
    /// 媒体库写锁：库内整理与后台元数据补全共用，保证两边的读改写不交错。
    @ObservationIgnored let libraryMutationLock = LibraryMutationLock()
    /// 「正在打开…」播放启动加载层的嵌套计数（见 `withPlayerLaunchLoading`）。
    public var shellPlayerLaunchDepth: Int = 0

    // 响应式数据快照
    public var allMedia: [Media] = []
    /// `allMedia` 的 O(1) 主键索引，避免在 SwiftUI `body` 中对数千条媒体反复线性扫描。
    @ObservationIgnored public private(set) var mediaById: [String: Media] = [:]
    /// 媒体库视图数据（去重列表 / 互斥货架计数 / 首页货架），home 任务维护，见 `AppState+Library.swift`。
    public var libraryData = LibraryViewData()
    public var continueWatching: [ContinueWatchingItem] = []
    public var recentPlayed: [ContinueWatchingItem] = []
    public var smartCollections: [SmartCollection] = []
    public var technicalProfiles: [String: MediaTechnicalProfile] = [:]
    public var conversations: [AgentConversation] = []
    public var activeConversationId: String?
    public var activeMessages: [AgentConversationMessage] = []
    public var pendingAgentRuns: [MediaAgentRun] = []
    public var healthReport: LibraryHealthReport?
    public var memoryProfile: PersonalMemoryProfile?
    public var aiJobs: [AiJob] = []

    public var isReady: Bool = false
    public var isBusy: Bool = false
    public var statusBanner: String?
    public var imageCacheBytes: Int64 = 0
    public let isUITesting: Bool
    private let useInMemoryDatabase: Bool

    public init(entitlementStore: ProEntitlementStore? = nil, inMemory: Bool? = nil) {
        #if DEBUG
        let uiTesting = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        let uiTesting = false
        #endif
        self.isUITesting = uiTesting
        self.useInMemoryDatabase = inMemory ?? uiTesting
        self.entitlementStore = entitlementStore ?? ProEntitlementStore(
            defaultDebugUnlock: true
        )
    }

    public var resolvedColorScheme: ColorScheme? {
        themePreference.preferredColorScheme
    }

    public var filteredHomeMedia: [Media] {
        guard let shelf = selectedShelfFilter else { return allMedia }
        return allMedia.filter { LibraryShelfClassifier.classify($0) == shelf }
    }

    public var favoriteMedia: [Media] {
        allMedia.filter(\.isFavorite)
    }

    public func bootstrap() async {
        guard !isReady else { return }
        let bootStart = ProcessInfo.processInfo.systemUptime
        FilmlyLog.info(.app, "AppState.bootstrap 开始")
        do {
            let appDb: AppDatabase
            let intelDb: IntelligenceStore
            var migrationBanner: String?
            var uiTestStoreAlreadySeeded = false
            let uiTestStoreDir: URL?
            #if DEBUG
            uiTestStoreDir = isUITesting ? Self.uiTestingStoreDirectory() : nil
            #else
            uiTestStoreDir = nil
            #endif
            if let storeDir = uiTestStoreDir {
                #if DEBUG
                // UI 测试专用的落盘库（`--ui-testing-store <名称>`）：放在临时目录里，用来验证
                // “重启后设置仍保持”这类场景；与用户真实数据目录完全隔离。
                if ProcessInfo.processInfo.arguments.contains("--ui-testing-reset-store") {
                    try? FileManager.default.removeItem(at: storeDir)
                }
                #endif
                try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
                appDb = try await AppDatabase.open(path: storeDir.appendingPathComponent("open_filmly.db").path)
                intelDb = try await IntelligenceStore.open(path: storeDir.appendingPathComponent("intelligence.db").path)
                uiTestStoreAlreadySeeded = !(try await MediaRepository(appDatabase: appDb).fetchAllMedia()).isEmpty
            } else if useInMemoryDatabase {
                appDb = try await AppDatabase.open(path: ":memory:")
                intelDb = try await IntelligenceStore.open(path: ":memory:")
            } else {
                let dir = Self.applicationSupportDirectory()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                appDb = try await AppDatabase.open(path: dir.appendingPathComponent("open_filmly.db").path)
                let migration = try await LegacyDatabaseMigrator.migrateIfNeeded(into: appDb)
                // 原生版早期写入的 UTC `Z` 时间戳统一改回与 Flutter 一致的本地时间格式（幂等，通常一行都不用改）。
                _ = try? await LibraryTimestampNormalizer.normalize(appDb)
                if migration.migrated {
                    migrationBanner = "已自动恢复旧版媒体库：\(migration.mediaCount) 部影片、\(migration.episodeCount) 集剧集与播放记录"
                    if migration.replacedDemoData {
                        let intelBase = dir.appendingPathComponent("intelligence.db").path
                        for suffix in ["", "-wal", "-shm"] {
                            try? FileManager.default.removeItem(atPath: intelBase + suffix)
                        }
                    }
                }
                intelDb = try await IntelligenceStore.open(path: dir.appendingPathComponent("intelligence.db").path)
            }

            let mRepo = MediaRepository(appDatabase: appDb)
            let eRepo = EpisodeRepository(appDatabase: appDb)
            let cRepo = ConfigRepository(appDatabase: appDb)
            let pRepo = PlaybackProgressRepository(appDatabase: appDb)
            let proxy = LocalHttpRangeProxyServer(source: smbService)

            self.appDatabase = appDb
            self.intelligenceStore = intelDb
            self.mediaRepo = mRepo
            self.episodeRepo = eRepo
            self.configRepo = cRepo
            self.progressRepo = pRepo
            self.proxyServer = proxy

            self.agentService = AgentConversationService(appDatabase: appDb, intelligenceStore: intelDb)
            self.searchService = SemanticSearchService(mediaRepository: mRepo, intelligenceStore: intelDb)
            self.spoilerGuard = SpoilerGuardService(intelligenceStore: intelDb)
            self.smartCollectionService = SmartCollectionService(mediaRepository: mRepo, intelligenceStore: intelDb)
            self.healthService = LibraryHealthService(mediaRepository: mRepo)
            self.memoryService = PersonalMemoryService(mediaRepository: mRepo, intelligenceStore: intelDb)
            self.indexer = LibraryIntelligenceIndexer(mediaRepository: mRepo, intelligenceStore: intelDb)

            if isUITesting, !uiTestStoreAlreadySeeded {
                try await seedDemoLibrary()
            }

            try await reloadAllData()
            FilmlySentryClient.shared.configure(dsn: config.sentryDsn, enabled: config.crashReportingEnabled)
            // 恢复本地文件夹访问权限（macOS security-scoped 书签 / iOS 容器路径），实现见 `AppState+Sources.swift`。
            await sourcesRestoreLocalFolderAccess()
            if let migrationBanner {
                statusBanner = migrationBanner
            }
            if !isUITesting {
                self.entitlementStore.startObservingTransactions()
                await self.entitlementStore.refresh()
            }

            #if DEBUG
            if isUITesting && ProcessInfo.processInfo.arguments.contains("--theme-light") {
                await setTheme(.light)
            }
            #endif
            isReady = true
            let elapsedMs = Int(((ProcessInfo.processInfo.systemUptime - bootStart) * 1000).rounded())
            FilmlyLog.info(.app, "AppState.bootstrap 完成", [
                "elapsedMs": "\(elapsedMs)",
                "mediaCount": "\(allMedia.count)",
            ])
            applyDebugLaunchRouteIfNeeded()
            // 若当前激活内置端侧模型且已下载，启动后后台静默预热以消除首次提问冷启动耗时
            if config.effectiveLlmSettings.activeProviderId == LlmProviderPresets.llamacpp.id,
               EmbeddedModelManager.isDownloaded(.qwen35_0_8b) {
                Task.detached(priority: .utility) {
                    await EmbeddedLlamaRuntime.shared.preloadIfReady()
                }
            }
        } catch {
            let elapsedMs = Int(((ProcessInfo.processInfo.systemUptime - bootStart) * 1000).rounded())
            FilmlyLog.error(.app, "AppState.bootstrap 失败", [
                "elapsedMs": "\(elapsedMs)",
                "error": error.localizedDescription,
            ])
            statusBanner = "初始化失败：\(error.localizedDescription)"
            isReady = true
        }
    }

    /// 按媒体主键做 O(1) 查询，避免在视图 `body` 内线性扫描 `allMedia`。
    public func media(byId id: String) -> Media? {
        mediaById[id]
    }

    func updateAllMedia(_ media: [Media], index: [String: Media]? = nil) {
        mediaById = index ?? Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        allMedia = media
    }

    /// 刷新 UI 所有数据快照：并发读取各表并在主线程一次性提交，减少视图级联重绘。
    public func reloadAllData() async throws {
        guard let mediaRepo, let configRepo, let progressRepo, let intelligenceStore else { return }
        let db = appDatabase
        try await FilmlyLog.measure(.data, "reloadAllData") {
            async let loadedConfigTask = configRepo.loadAppConfig()
            async let loadedMediaTask = mediaRepo.fetchAllMedia()
            async let continueTask = progressRepo.fetchContinueWatching(mediaRepository: mediaRepo)
            async let recentTask = progressRepo.fetchRecentPlayed(mediaRepository: mediaRepo)
            async let smartCollectionsTask = intelligenceStore.smartCollections.fetchAll()
            async let profilesTask = intelligenceStore.technicalProfiles.fetchAll()
            async let conversationsTask = intelligenceStore.conversations.fetchConversations()
            async let runsTask = intelligenceStore.agentRuns.fetchRecent(limit: 20)
            async let jobsTask = intelligenceStore.jobs.fetchRecent(limit: 20)
            async let cacheBytesTask = FilmlyImageCache.shared.diskUsageBytes()
            async let resumeShelfTask = progressRepo.fetchResumeShelf(mediaRepository: mediaRepo, limit: 12)
            async let episodeCountsTask: [String: Int] = {
                guard let db else { return [:] }
                return (try? await LibraryEpisodeStats(appDatabase: db).distinctEpisodeCounts()) ?? [:]
            }()

            let loadedConfig = try await loadedConfigTask
            let loadedMedia = try await loadedMediaTask
            let loadedContinue = try await continueTask
            let loadedRecent = try await recentTask
            let loadedSmart = try await smartCollectionsTask
            let loadedProfiles = try await profilesTask
            let loadedConversations = try await conversationsTask
            let loadedRuns = try await runsTask
            let loadedJobs = try await jobsTask
            let loadedCacheBytes = await cacheBytesTask
            let loadedResume = (try? await resumeShelfTask) ?? []
            let episodeCounts = await episodeCountsTask

            let (builtSnapshot, builtIndex, builtProfiles) = await Task.detached(priority: .userInitiated) {
                let snapshot = LibrarySnapshot.build(rawMedia: loadedMedia, distinctEpisodeCounts: episodeCounts)
                let index = Dictionary(loadedMedia.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let profileMap = Dictionary(loadedProfiles.map { ($0.mediaId, $0) }, uniquingKeysWith: { _, latest in latest })
                return (snapshot, index, profileMap)
            }.value

            let targetCid = activeConversationId ?? loadedConversations.first?.id
            let loadedMessages: [AgentConversationMessage]? = if let targetCid {
                try await intelligenceStore.conversations.fetchMessages(conversationId: targetCid)
            } else {
                nil
            }

            // 单次主线程提交所有快照字段，避免 10+ 次连续 @Observable 视图失效
            config = loadedConfig
            themePreference = FilmlyThemePreference.fromStorage(loadedConfig.themeMode)
            updateAllMedia(loadedMedia, index: builtIndex)
            libraryData.rebuildToken += 1
            libraryData.snapshot = builtSnapshot
            libraryData.continueWatching = loadedResume
            libraryData.revision += 1
            libraryData.loadError = nil
            continueWatching = loadedContinue
            recentPlayed = loadedRecent
            smartCollections = loadedSmart
            technicalProfiles = builtProfiles
            conversations = loadedConversations
            if activeConversationId == nil {
                activeConversationId = targetCid
            }
            if let loadedMessages {
                activeMessages = loadedMessages
            }
            pendingAgentRuns = loadedRuns
            aiJobs = loadedJobs
            imageCacheBytes = loadedCacheBytes
        }
    }

    // MARK: - 导航辅助

    /// 等价 Flutter `context.go(...)`：清空内容栈并切换根页面（实现见 `AppState+Shell.swift`）。
    public func selectMacSidebar(_ item: MacSidebarItem) {
        shellGo(item)
    }

    /// 等价 Flutter `context.push(...)`：在当前内容栈上压入页面（实现见 `AppState+Shell.swift`）。
    public func pushDestination(_ destination: AppDestination) {
        shellPush(destination)
    }

    // MARK: - 主题与配置

    public func setTheme(_ preference: FilmlyThemePreference) async {
        themePreference = preference
        guard let configRepo else { return }
        if let updated = try? await configRepo.updateAppConfig({ cfg in
            cfg.themeMode = preference.rawValue
        }) {
            config = updated
        }
    }

    public func saveConfig(_ updated: AppConfig) async {
        config = updated
        themePreference = FilmlyThemePreference.fromStorage(updated.themeMode)
        FilmlySentryClient.shared.configure(dsn: updated.sentryDsn, enabled: updated.crashReportingEnabled)
        try? await configRepo?.saveAppConfig(updated)
    }

    public func updateLlmProvider(providerId: String, providerConfig: LlmProviderConfig, activate: Bool = true) async {
        guard let configRepo else { return }
        if let updated = try? await configRepo.updateAppConfig({ cfg in
            var llm = cfg.effectiveLlmSettings
            llm.providers[providerId] = providerConfig
            if activate { llm.activeProviderId = providerId }
            cfg.llm = llm
        }) {
            config = updated
            statusBanner = "已保存「\(LlmProviderPresets.byIdOrCustom(providerId).displayName)」模型配置"
        }
    }

    public func testLlmConnection(providerId: String) async -> (ok: Bool, message: String) {
        let settings = config.effectiveLlmSettings
        do {
            let client = try LlmClientFactory.buildClient(providerId: providerId, settings: settings)
            let response = try await client.testConnection()
            return (true, "连接成功（\(response.model)）：\(response.text.prefix(40))")
        } catch {
            return (false, LlmSecretRedactor.sanitize(error.localizedDescription))
        }
    }

    // MARK: - 媒体操作与本地扫描 / TMDB

    public func toggleFavorite(mediaId: String) async {
        guard let mediaRepo,
              let target = allMedia.first(where: { $0.id == mediaId }) else { return }
        try? await mediaRepo.setFavorite(id: mediaId, isFavorite: !target.isFavorite)
        try? await reloadAllData()
    }

    public func fetchEpisodes(showId: String) async -> [Episode] {
        guard let episodeRepo else { return [] }
        return (try? await episodeRepo.fetchEpisodes(showId: showId)) ?? []
    }

    public func scanLocalFolders() async {
        guard let mediaRepo, let episodeRepo else { return }
        isBusy = true
        defer { isBusy = false }
        let scanner = LibraryScannerService(mediaRepository: mediaRepo, episodeRepository: episodeRepo)
        do {
            let res = try await scanner.scanFolders(config.selectedFolders)
            statusBanner = "扫描完成：共发现 \(res.scannedFiles) 个视频，导入 \(res.movieCount) 部电影与 \(res.tvShowCount) 部剧集"
            try await reloadAllData()
        } catch {
            statusBanner = "扫描失败：\(error.localizedDescription)"
        }
    }

    public func syncTmdbMetadata() async {
        guard let mediaRepo else { return }
        let endpoint = effectiveTmdbEndpoint
        isBusy = true
        defer { isBusy = false }
        let service = TmdbMetadataService(
            baseUri: endpoint.baseUri,
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        var synced = 0
        for item in allMedia where item.tmdbId == nil || (item.posterPath ?? "").isEmpty {
            if let enriched = try? await service.enrichMedia(item, apiKey: endpoint.apiKey), enriched.tmdbId != nil {
                try? await mediaRepo.upsertMedia(enriched)
                synced += 1
            }
        }
        try? await reloadAllData()
        statusBanner = "TMDB 元数据同步完成，共补全 \(synced) 部作品"
    }

    public func addLocalFolderAndSave(_ path: String) async {
        // 与 Flutter 一致：本地目录只登记在 `selectedFolders` 里，不额外生成 local 类型的资源源。
        guard !config.selectedFolders.contains(path) else { return }
        var cfg = config
        cfg.selectedFolders.append(path)
        await saveConfig(cfg)
    }

    // MARK: - 网络源导入
    //
    // 以下三个方法是旧版「添加文件源弹窗」的入口，现已改为委托给与 Flutter 一致的保存 / 入库流程
    //（实现见 `AppState+Sources.swift` 与 Core 的 `LibraryImportServices.swift`）。
    // 资源库页面本身不再调用它们，保留签名仅为兼容。

    public func saveSmbSource(_ smb: SmbConfig, displayName: String) async -> String {
        do {
            // 浏览 / 入库路径一律写成 `/共享名/子路径`，连接时不设默认共享。
            try await smbService.connect(
                SmbConfig(host: smb.host, port: smb.port, username: smb.username, password: smb.password, domain: smb.domain)
            )
            let existing = sourcesResolve(sourceId: nil, fallbackTypes: [.smb])
            let source = ResourceSource(
                id: existing?.id ?? Self.sourcesNewId(.smb),
                name: displayName.isEmpty ? (existing?.name ?? "我的 SMB") : displayName,
                type: .smb,
                endpoint: smb.host,
                port: "445",
                username: smb.username.isEmpty ? "guest" : smb.username,
                password: smb.password,
                domain: smb.domain,
                path: smb.share.isEmpty ? "/" : smb.share,
                importedPaths: existing?.importedPaths ?? []
            )
            await sourcesSave(source) { cfg in
                cfg.smbHost = source.endpoint
                cfg.smbUsername = source.username
                cfg.smbPassword = source.password
                cfg.smbDomain = source.domain
                cfg.smbShare = source.path == "/" ? "" : source.path
            }
            return "已成功连接 SMB 服务器 \(smb.host)"
        } catch {
            return "SMB 连接失败：\(sourcesDescribe(error))"
        }
    }

    public func saveWebDavAndImport(_ davConfig: WebDavConfig, displayName: String) async -> String {
        let service = WebDavService(config: davConfig)
        do {
            try await service.testConnection()
            let existing = sourcesResolve(sourceId: nil, fallbackTypes: [.webdav])
            var paths = existing?.importedPaths ?? []
            if !paths.contains("/") { paths.append("/") }
            let source = ResourceSource(
                id: existing?.id ?? Self.sourcesNewId(.webdav),
                name: displayName.isEmpty ? (existing?.name ?? "我的 WebDAV") : displayName,
                type: .webdav,
                endpoint: davConfig.baseUrl,
                protocolScheme: davConfig.baseUrl.hasPrefix("http://") ? "http" : "https",
                username: davConfig.username,
                password: davConfig.password,
                importedPaths: paths
            )
            await sourcesSave(source) { cfg in
                cfg.webdavUrl = davConfig.baseUrl
                cfg.webdavUsername = davConfig.username
                cfg.webdavPassword = davConfig.password
            }
            let result = try await sourcesImportWebDavFolder("/", service: service)
            _ = try await sourcesEnrichMetadata(mediaIds: result.mediaIds)
            try await reloadAllData()
            return "导入完成：\(result.importedItems) 项（电影 \(result.movieCount) / 剧集 \(result.tvCount)）"
        } catch {
            return "WebDAV 连接失败：\(sourcesDescribe(error))"
        }
    }

    public func saveEmbyAndImport(_ embyConfig: EmbyConfig, displayName: String) async -> String {
        do {
            let session = try await embyService.authenticate(embyConfig)
            let existing = sourcesResolve(sourceId: nil, fallbackTypes: [.emby, .jellyfin])
            let source = ResourceSource(
                id: existing?.id ?? Self.sourcesNewId(.emby),
                name: displayName.isEmpty ? (existing?.name ?? "我的 Emby") : displayName,
                type: existing?.type ?? .emby,
                endpoint: embyConfig.baseUrl,
                username: embyConfig.username,
                password: embyConfig.password,
                importedPaths: existing?.importedPaths ?? []
            )
            await sourcesSave(source) { cfg in
                cfg.embyUrl = embyConfig.baseUrl
                cfg.embyUsername = embyConfig.username
                cfg.embyPassword = embyConfig.password
            }
            let result = try await sourcesImportEmbyLibrary(session: session, baseUrl: embyConfig.baseUrl)
            try await reloadAllData()
            return "导入完成：电影 \(result.movieCount) / 剧集 \(result.tvCount)（\(result.episodeCount) 集）"
        } catch {
            return "Emby 登录失败：\(sourcesDescribe(error))"
        }
    }

    // MARK: - AI 服务与 Agent 操作

    public func rebuildIntelligenceIndex() async {
        guard let indexer else { return }
        isBusy = true
        defer { isBusy = false }
        if let summary = try? await indexer.indexAllMedia() {
            statusBanner = "AI 索引完成：\(summary.indexedMediaCount) 部作品，\(summary.totalEmbeddings) 条向量"
            try? await reloadAllData()
        }
    }

    public func runHealthAudit() async {
        guard let healthService else { return }
        healthReport = try? await healthService.audit()
    }

    public func refreshPersonalMemory() async {
        guard let memoryService else { return }
        memoryProfile = try? await memoryService.refreshProfile()
    }

    public func buildSmartCollection(name: String, query: String) async {
        guard let smartCollectionService else { return }
        _ = try? await smartCollectionService.createOrUpdateCollection(name: name, query: query, isPinned: true)
        try? await reloadAllData()
    }

    public func askFilmly(query: String) async -> AskFilmlyResult {
        guard let searchService else {
            return AskFilmlyResult(query: query, answer: "引擎尚未就绪")
        }
        let llmClient = contentAccess.client
        return (try? await searchService.ask(query: query, llmClient: llmClient, isEntitled: entitlementStore.isEntitled))
            ?? AskFilmlyResult(query: query, answer: "检索遇到异常")
    }

    public func askCompanion(
        media: Media,
        question: String,
        positionMs: Int,
        durationMs: Int,
        spoilerFree: Bool
    ) async -> CompanionResponse {
        guard let spoilerGuard else {
            return CompanionResponse(mediaId: media.id, question: question, answer: "伴看引擎未初始化")
        }
        let llmClient = contentAccess.client
        return (try? await spoilerGuard.askCompanion(
            media: media,
            question: question,
            currentPositionMs: positionMs,
            durationMs: durationMs,
            spoilerFreeEnabled: spoilerFree,
            llmClient: llmClient
        )) ?? CompanionResponse(mediaId: media.id, question: question, answer: "伴看生成失败")
    }

    public func createNewConversation() async {
        guard let intelligenceStore else { return }
        if let conv = try? await intelligenceStore.conversations.createConversation(title: "新对话 \(conversations.count + 1)") {
            activeConversationId = conv.id
            activeMessages = []
            try? await reloadAllData()
        }
    }

    public func selectConversation(_ id: String) async {
        activeConversationId = id
        activeMessages = (try? await intelligenceStore?.conversations.fetchMessages(conversationId: id)) ?? []
    }

    public func sendAgentMessage(_ prompt: String) async {
        guard let agentService, let intelligenceStore else { return }
        let convId: String
        if let existing = activeConversationId {
            convId = existing
        } else {
            let conv = try? await intelligenceStore.conversations.createConversation(title: String(prompt.prefix(20)))
            convId = conv?.id ?? UUID().uuidString
            activeConversationId = convId
        }

        let llmClient = contentAccess.client
        _ = try? await agentService.sendMessage(
            conversationId: convId,
            prompt: prompt,
            llmClient: llmClient,
            isEntitled: entitlementStore.isEntitled
        )
        try? await reloadAllData()
    }

    public func approveAgentRun(runId: String) async {
        guard let agentService else { return }
        _ = try? await agentService.coordinator.approveAndExecute(runId: runId)
        try? await reloadAllData()
        statusBanner = "方案已安全执行（支持一键回滚）"
    }

    public func rollbackAgentRun(runId: String) async {
        guard let agentService else { return }
        _ = try? await agentService.coordinator.rollback(runId: runId)
        try? await reloadAllData()
        statusBanner = "已回滚至变更前片库状态"
    }

    // MARK: - 播放与缓存

    public func makePlaybackCoordinator() -> PlaybackCoordinator? {
        guard let progressRepo else { return nil }
        let capturedConfig = config
        let resolver = PlaybackSourceResolver(
            smbService: smbService,
            proxyServer: proxyServer,
            smbConfigProvider: {
                if let smbSrc = capturedConfig.resourceSources.first(where: { $0.type == .smb && $0.enabled && !$0.endpoint.isEmpty }) {
                    let cleanShare = smbSrc.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    return SmbConfig(
                        host: smbSrc.endpoint.replacingOccurrences(of: #"^smb://"#, with: "", options: [.regularExpression, .caseInsensitive]),
                        port: UInt16(smbSrc.port) ?? 445,
                        username: smbSrc.username.isEmpty ? (capturedConfig.smbUsername.isEmpty ? "guest" : capturedConfig.smbUsername) : smbSrc.username,
                        password: smbSrc.password.isEmpty ? capturedConfig.smbPassword : smbSrc.password,
                        domain: smbSrc.domain.isEmpty ? capturedConfig.smbDomain : smbSrc.domain,
                        share: cleanShare.isEmpty ? capturedConfig.smbShare : cleanShare
                    )
                }
                guard !capturedConfig.smbHost.isEmpty else { return nil }
                return SmbConfig(
                    host: capturedConfig.smbHost,
                    username: capturedConfig.smbUsername.isEmpty ? "guest" : capturedConfig.smbUsername,
                    password: capturedConfig.smbPassword,
                    domain: capturedConfig.smbDomain,
                    share: capturedConfig.smbShare
                )
            },
            webDavConfigProvider: {
                capturedConfig.webdavUrl.isEmpty ? nil : WebDavConfig(baseUrl: capturedConfig.webdavUrl, username: capturedConfig.webdavUsername, password: capturedConfig.webdavPassword)
            },
            embyService: embyService,
            embySessionProvider: { [embyService] in
                guard !capturedConfig.embyUrl.isEmpty else { return nil }
                return try await embyService.authenticate(
                    EmbyConfig(baseUrl: capturedConfig.embyUrl, username: capturedConfig.embyUsername, password: capturedConfig.embyPassword)
                )
            },
            openListConfigForBase: { base in Self.playerOpenListConfig(in: capturedConfig, targetBaseUrl: base) }
        )
        return PlaybackCoordinator(
            progressRepository: progressRepo,
            // 设置页「记录本地观看记忆」关闭后不再写入观看事件（对应 Flutter player_page `aiMemoryEnabled == false` 分支）。
            watchEventRepository: capturedConfig.aiMemoryEnabled ? intelligenceStore?.watchEvents : nil,
            resolver: resolver
        )
    }

    public func openPlayer(media: Media, episode: Episode? = nil, offsetMs: Int? = nil) {
        activePlayback = ActivePlaybackContext(media: media, episode: episode, startOffsetMs: offsetMs)
    }

    public func clearImageCache() async {
        await FilmlyImageCache.shared.clearAll()
        imageCacheBytes = 0
        statusBanner = "已清理图片与缩略图缓存"
    }

    // MARK: - 演示种子数据（--ui-testing 与一键体验）

    public func loadDemoLibraryManually() async {
        try? await seedDemoLibrary()
        try? await reloadAllData()
        statusBanner = "已载入演示影音库与智能索引"
    }

    private func seedDemoLibrary() async throws {
        guard let mediaRepo, let episodeRepo, let progressRepo, let configRepo, let intelligenceStore else { return }

        let now = FilmlyDateCoding.string(from: Date())
        let demoMedia: [Media] = [
            Media(
                id: "demo-dune2",
                title: "沙丘2",
                year: "2024",
                type: .movie,
                path: "/NAS/Movies/Dune.Part.Two.2024.2160p.HEVC.HDR.mkv",
                posterPath: "demo://dune2",
                rating: "8.6",
                overview: "保罗·厄崔迪与弗雷曼人并肩踏上复仇之路，同时必须抉择眼前的挚爱与宇宙的命运。",
                genres: ["科幻", "冒险", "剧情"],
                tmdbId: 693134,
                dateAdded: now,
                lastUpdated: now,
                isFavorite: true
            ),
            Media(
                id: "demo-opp",
                title: "奥本海默",
                year: "2023",
                type: .movie,
                path: "/NAS/Movies/Oppenheimer.2023.2160p.IMAX.TrueHD.mkv",
                posterPath: "demo://oppenheimer",
                rating: "8.8",
                overview: "二战期间，理论物理学家罗伯特·奥本海默临危受命主持曼哈顿计划。他在洛斯阿拉莫斯集结了一代最杰出的科学家，与时间赛跑研制出人类第一颗原子弹；三位一体试验的强光之后，胜利的欢呼与随之而来的道德拷问、政治清算交织在一起，彻底改变了他的一生，也改变了整个世界的走向。",
                genres: ["剧情", "历史", "传记"],
                tmdbId: 872585,
                dateAdded: now,
                lastUpdated: now,
                isFavorite: true
            ),
            Media(
                id: "demo-severance",
                title: "人生切割术",
                year: "2022",
                type: .tv,
                path: "/NAS/TV/Severance",
                posterPath: "demo://severance",
                rating: "8.9",
                overview: "卢蒙工业员工接受记忆分离手术，工作记忆与个人生活彻底割裂。",
                genres: ["悬疑", "科幻", "剧情"],
                tmdbId: 95396,
                dateAdded: now,
                lastUpdated: now,
                isFavorite: true
            ),
            Media(
                id: "demo-frieren",
                title: "葬送的芙莉莲",
                year: "2023",
                type: .tv,
                path: "/NAS/Anime/Frieren",
                posterPath: "demo://frieren",
                rating: "9.1",
                overview: "打倒魔王之后的百年旅途，长生种精灵逐步理解人类的短暂与温柔。",
                genres: ["动画", "奇幻", "冒险"],
                tmdbId: 209867,
                dateAdded: now,
                lastUpdated: now
            ),
            Media(
                id: "demo-planet",
                title: "地球脉动 III",
                year: "2023",
                type: .tv,
                path: "/NAS/Documentary/PlanetEarth3",
                posterPath: "demo://planet3",
                rating: "9.4",
                overview: "穿梭荒野、海洋与城市边缘，见证地球万物适应巨变的震撼图景。",
                genres: ["纪录片", "自然"],
                tmdbId: 221912,
                dateAdded: now,
                lastUpdated: now
            ),
            Media(
                id: "demo-eras",
                title: "泰勒·斯威夫特：时代巡回演唱会",
                year: "2023",
                type: .movie,
                path: "/NAS/Concert/Eras.Tour.Live.2023.4K.mp4",
                posterPath: "demo://eras",
                rating: "8.7",
                overview: "横跨十余个音乐时代的宏大现场视听记录。",
                genres: ["音乐", "演唱会"],
                tmdbId: 1160164,
                dateAdded: now,
                lastUpdated: now
            ),
            Media(
                id: "demo-dirty",
                title: "Interstellar.2014.2160p.UHD.BluRay.x265-WiKi",
                year: "2014",
                type: .movie,
                path: "/NAS/Movies/Interstellar.2014.2160p.UHD.BluRay.x265-WiKi.mkv",
                posterPath: nil,
                rating: "9.0",
                overview: "人类在沙尘暴时代寻找星际宜居新家园。",
                genres: ["科幻", "冒险"],
                tmdbId: 157336,
                dateAdded: now,
                lastUpdated: now
            ),
        ]
        try await mediaRepo.upsertAllMedia(demoMedia)

        try await episodeRepo.upsertEpisodes([
            Episode(id: "ep-sev-1", showId: "demo-severance", seasonNumber: 1, episodeNumber: 1, title: "善意地狱的好消息", path: "/NAS/TV/Severance/S01E01.mkv"),
            Episode(id: "ep-sev-2", showId: "demo-severance", seasonNumber: 1, episodeNumber: 2, title: "半环路", path: "/NAS/TV/Severance/S01E02.mkv"),
            Episode(id: "ep-sev-3", showId: "demo-severance", seasonNumber: 1, episodeNumber: 3, title: "永存之道", path: "/NAS/TV/Severance/S01E03.mkv"),
            Episode(id: "ep-sev-s2-1", showId: "demo-severance", seasonNumber: 2, episodeNumber: 1, title: "你好，科贝尔女士", path: "/NAS/TV/Severance/S02E01.mkv"),
            Episode(id: "ep-sev-s2-2", showId: "demo-severance", seasonNumber: 2, episodeNumber: 2, title: "再见，塞尔维格太太", path: "/NAS/TV/Severance/S02E02.mkv"),
            Episode(id: "ep-fri-1", showId: "demo-frieren", seasonNumber: 1, episodeNumber: 1, title: "冒险的终点", path: "/NAS/Anime/Frieren/S01E01.mkv"),
        ])

        _ = try await progressRepo.saveProgress(mediaId: "demo-dune2", positionMs: 2_340_000, durationMs: 9_960_000)
        _ = try await progressRepo.saveProgress(mediaId: "demo-severance", positionMs: 1_120_000, durationMs: 3_120_000)
        // 分集进度（按分集 id 记录）：用于详情页分集卡片的进度条。仅 UI 测试注入——
        // 旧库迁移器只把 `demo-` 前缀的进度视为演示数据，这条记录不能落进用户手动载入的演示库。
        if isUITesting {
            _ = try await progressRepo.saveProgress(mediaId: "ep-sev-2", positionMs: 1_120_000, durationMs: 3_120_000)
        }

        var seededCfg = AppConfig(
            smbHost: "nas.home.local",
            smbUsername: "xiaoyu",
            smbShare: "Media",
            // 不存在的演示根目录：UI 测试里的刷新 / 扫描不会碰到真实磁盘目录；演示条目都在它下面，
            // 「扫描全部」会把它当作暂时不可访问的目录而保留这些条目。
            selectedFolders: ["/NAS"],
            resourceSources: [
                ResourceSource(name: "家庭 NAS · SMB2", type: .smb, endpoint: "nas.home.local", protocolScheme: "smb", username: "xiaoyu", path: "/Media"),
                ResourceSource(name: "客厅 WebDAV 影音库", type: .webdav, endpoint: "https://nas.home.local:5006", username: "xiaoyu"),
                ResourceSource(name: "Emby 主机库", type: .emby, endpoint: "http://emby.home.local:8096", protocolScheme: "http", username: "xiaoyu"),
            ],
            themeMode: "dark"
        )
        seededCfg.llm.activeProviderId = "gemini"
        try await configRepo.saveAppConfig(seededCfg)

        // 注入防剧透字幕演示数据与智能索引
        try await intelligenceStore.transcripts.replaceSegments(mediaId: "demo-dune2", segments: [
            TranscriptSegment(id: "d2-0", mediaId: "demo-dune2", sequence: 0, startMs: 180_000, endMs: 185_000, text: "谁控制香料谁就控制宇宙，这是厄拉科斯的永恒法则。"),
            TranscriptSegment(id: "d2-1", mediaId: "demo-dune2", sequence: 1, startMs: 420_000, endMs: 426_000, text: "沙漠的节奏必须学会弗雷曼步法，避免惊动沙虫。"),
            TranscriptSegment(id: "d2-2", mediaId: "demo-dune2", sequence: 2, startMs: 8_400_000, endMs: 8_405_000, text: "大结局终极决战：保罗击败菲德罗萨并夺得皇位继承权。"),
        ])
        if let indexer {
            _ = try await indexer.indexAllMedia()
        }
        if let smartCollectionService {
            _ = try await smartCollectionService.createOrUpdateCollection(name: "4K HDR 科幻甄选", query: "4k hdr 科幻", isPinned: true)
            _ = try await smartCollectionService.createOrUpdateCollection(name: "豆瓣/TMDB 高分榜", query: "高分", isPinned: false)
        }
        try await intelligenceStore.watchEvents.record(WatchEvent(mediaId: "demo-dune2", kind: .resumed, positionMs: 2_340_000, durationMs: 9_960_000))
        try await intelligenceStore.watchEvents.record(WatchEvent(mediaId: "demo-severance", kind: .skippedIntro, positionMs: 85_000, durationMs: 3_120_000))
        if let memoryService {
            memoryProfile = try await memoryService.refreshProfile()
        }
        if let healthService {
            healthReport = try await healthService.audit()
        }
    }

    #if DEBUG
    /// `--ui-testing-store <名称>` 指定的 UI 测试落盘库目录（仅字母数字与 `-_`，位于系统临时目录）。
    private static func uiTestingStoreDirectory() -> URL? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "--ui-testing-store"), idx + 1 < args.count else { return nil }
        let name = args[idx + 1].filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !name.isEmpty else { return nil }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenFilmlyUITestStore-\(name)", isDirectory: true)
    }
    #endif

    private static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenFilmlyNative", isDirectory: true)
    }
}
