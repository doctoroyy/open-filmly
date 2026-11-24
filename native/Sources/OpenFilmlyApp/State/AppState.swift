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
    case embyBrowser(ResourceSource)
    case localFolders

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
        case .embyBrowser(let src): return "emby_\(src.id)"
        case .localFolders: return "local_folders"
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

    // 响应式数据快照
    public var allMedia: [Media] = []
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
        let args = ProcessInfo.processInfo.arguments
        let uiTesting = args.contains("--ui-testing")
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
        do {
            let appDb: AppDatabase
            let intelDb: IntelligenceStore
            var migrationBanner: String?
            if useInMemoryDatabase {
                appDb = try await AppDatabase.open(path: ":memory:")
                intelDb = try await IntelligenceStore.open(path: ":memory:")
            } else {
                let dir = Self.applicationSupportDirectory()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                appDb = try await AppDatabase.open(path: dir.appendingPathComponent("open_filmly.db").path)
                let migration = try await LegacyDatabaseMigrator.migrateIfNeeded(into: appDb)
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

            if isUITesting {
                try await seedDemoLibrary()
            }

            try await reloadAllData()
            if let migrationBanner {
                statusBanner = migrationBanner
            }
            self.entitlementStore.startObservingTransactions()
            await self.entitlementStore.refresh()

            if isUITesting && ProcessInfo.processInfo.arguments.contains("--theme-light") {
                await setTheme(.light)
            }
            isReady = true
        } catch {
            statusBanner = "初始化失败：\(error.localizedDescription)"
            isReady = true
        }
    }

    /// 刷新 UI 所有数据快照。
    public func reloadAllData() async throws {
        guard let mediaRepo, let configRepo, let progressRepo, let intelligenceStore else { return }
        config = try await configRepo.loadAppConfig()
        themePreference = FilmlyThemePreference.fromStorage(config.themeMode)
        allMedia = try await mediaRepo.fetchAllMedia()
        continueWatching = try await progressRepo.fetchContinueWatching(mediaRepository: mediaRepo)
        recentPlayed = try await progressRepo.fetchRecentPlayed(mediaRepository: mediaRepo)
        smartCollections = try await intelligenceStore.smartCollections.fetchAll()
        let profiles = try await intelligenceStore.technicalProfiles.fetchAll()
        technicalProfiles = Dictionary(uniqueKeysWithValues: profiles.map { ($0.mediaId, $0) })
        conversations = try await intelligenceStore.conversations.fetchConversations()
        if activeConversationId == nil {
            activeConversationId = conversations.first?.id
        }
        if let cid = activeConversationId {
            activeMessages = try await intelligenceStore.conversations.fetchMessages(conversationId: cid)
        }
        pendingAgentRuns = try await intelligenceStore.agentRuns.fetchRecent(limit: 20)
        aiJobs = try await intelligenceStore.jobs.fetchRecent(limit: 20)
        imageCacheBytes = await FilmlyImageCache.shared.diskUsageBytes()
    }

    // MARK: - 导航辅助

    public func selectMacSidebar(_ item: MacSidebarItem) {
        homeNavPath.removeAll()
        selectedMacItem = item
        switch item {
        case .home:
            selectedShelfFilter = nil
        case .shelf(let shelf):
            selectedShelfFilter = shelf
        default:
            break
        }
    }

    public func pushDestination(_ destination: AppDestination) {
        #if os(iOS)
        switch selectedDockTab {
        case .home: homeNavPath.append(destination)
        case .sources: sourcesNavPath.append(destination)
        case .search: searchNavPath.append(destination)
        case .me: meNavPath.append(destination)
        }
        #else
        switch destination {
        case .agentWorkbench:
            homeNavPath.removeAll()
            selectedMacItem = .agent
        case .askFilmly:
            homeNavPath.removeAll()
            selectedMacItem = .askFilmly
        case .intelligenceHub:
            homeNavPath.removeAll()
            selectedMacItem = .intelligence
        case .config:
            homeNavPath.removeAll()
            selectedMacItem = .settings
        case .aiSettings:
            homeNavPath.removeAll()
            selectedMacItem = .aiSettings
        case .paywall:
            homeNavPath.removeAll()
            selectedMacItem = .paywall
        case .favorites:
            homeNavPath.removeAll()
            selectedMacItem = .favorites
        case .recentPlayed:
            homeNavPath.removeAll()
            selectedMacItem = .recent
        case .shelfGrid(let shelf):
            homeNavPath.removeAll()
            selectedMacItem = .shelf(shelf)
            selectedShelfFilter = shelf
        case .mediaDetail, .smbBrowser, .webDavBrowser, .embyBrowser, .localFolders:
            homeNavPath.append(destination)
        }
        #endif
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
        let key = config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            statusBanner = "请先在设置中配置 TMDB API Key"
            return
        }
        guard let mediaRepo else { return }
        isBusy = true
        defer { isBusy = false }
        let service = TmdbMetadataService(
            baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        var synced = 0
        for item in allMedia where item.tmdbId == nil || (item.posterPath ?? "").isEmpty {
            if let enriched = try? await service.enrichMedia(item, apiKey: key), enriched.tmdbId != nil {
                try? await mediaRepo.upsertMedia(enriched)
                synced += 1
            }
        }
        try? await reloadAllData()
        statusBanner = "TMDB 元数据同步完成，共补全 \(synced) 部作品"
    }

    public func addLocalFolderAndSave(_ path: String) async {
        var cfg = config
        if !cfg.selectedFolders.contains(path) {
            cfg.selectedFolders.append(path)
        }
        cfg.resourceSources.append(
            ResourceSource(name: URL(fileURLWithPath: path).lastPathComponent, type: .local, path: path)
        )
        await saveConfig(cfg)
    }

    // MARK: - 网络源导入

    public func saveSmbSource(_ smb: SmbConfig, displayName: String) async -> String {
        do {
            try await smbService.connect(smb)
            var cfg = config
            cfg.smbHost = smb.host
            cfg.smbUsername = smb.username
            cfg.smbPassword = smb.password
            cfg.smbDomain = smb.domain
            cfg.smbShare = smb.share
            cfg.resourceSources.append(
                ResourceSource(
                    name: displayName.isEmpty ? "SMB · \(smb.host)" : displayName,
                    type: .smb,
                    endpoint: smb.host,
                    protocolScheme: "smb",
                    username: smb.username,
                    path: smb.share
                )
            )
            await saveConfig(cfg)
            try await reloadAllData()
            return "已成功连接 SMB 服务器 \(smb.host)"
        } catch {
            return "SMB 连接失败：\(error.localizedDescription)"
        }
    }

    public func saveWebDavAndImport(_ davConfig: WebDavConfig, displayName: String) async -> String {
        let service = WebDavService(config: davConfig)
        do {
            try await service.testConnection()
            let videos = try await service.scanVideosRecursively(maxDepth: 2)
            var cfg = config
            cfg.webdavUrl = davConfig.baseUrl
            cfg.webdavUsername = davConfig.username
            cfg.webdavPassword = davConfig.password
            cfg.resourceSources.append(
                ResourceSource(
                    name: displayName.isEmpty ? "WebDAV" : displayName,
                    type: .webdav,
                    endpoint: davConfig.baseUrl,
                    username: davConfig.username
                )
            )
            await saveConfig(cfg)
            if let mediaRepo {
                let imported = videos.prefix(50).map { entry -> Media in
                    let parsed = TitleCleanup.parseLocalPath(entry.path, fullPathOverride: "webdav://\(entry.path)")
                    return parsed.media
                }
                try await mediaRepo.upsertAllMedia(imported)
            }
            try await reloadAllData()
            return "WebDAV 连接成功，已发现 \(videos.count) 个可播视频"
        } catch {
            return "WebDAV 连接失败：\(error.localizedDescription)"
        }
    }

    public func saveEmbyAndImport(_ embyConfig: EmbyConfig, displayName: String) async -> String {
        do {
            let session = try await embyService.authenticate(embyConfig)
            let items = try await embyService.fetchItems(session: session, limit: 100)
            var cfg = config
            cfg.embyUrl = embyConfig.baseUrl
            cfg.embyUsername = embyConfig.username
            cfg.embyPassword = embyConfig.password
            cfg.resourceSources.append(
                ResourceSource(
                    name: displayName.isEmpty ? "Emby · \(session.serverName)" : displayName,
                    type: .emby,
                    endpoint: embyConfig.baseUrl,
                    username: embyConfig.username
                )
            )
            await saveConfig(cfg)
            if let mediaRepo {
                let converted = items.map { item -> Media in
                    let isTv = item.type.lowercased() == "series"
                    let poster = item.hasPrimaryImage ? embyService.primaryImageUrl(session: session, itemId: item.id) : nil
                    return Media(
                        id: "emby-\(item.id)",
                        title: item.name,
                        year: item.productionYear.map(String.init) ?? "",
                        type: isTv ? .tv : .movie,
                        path: "emby://\(item.id)",
                        fullPath: "emby://\(item.id)",
                        posterPath: poster,
                        rating: item.communityRating.map { String(format: "%.1f", $0) },
                        overview: item.overview,
                        genres: item.genres
                    )
                }
                try await mediaRepo.upsertAllMedia(converted)
            }
            try await reloadAllData()
            return "已连接 Emby，成功导入 \(items.count) 条媒体记录"
        } catch {
            return "Emby 登录失败：\(error.localizedDescription)"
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
        let llmClient = entitlementStore.isEntitled
            ? (try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings))
            : nil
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
        let llmClient = entitlementStore.isEntitled
            ? (try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings))
            : nil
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

        let llmClient = entitlementStore.isEntitled
            ? (try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings))
            : nil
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
            }
        )
        return PlaybackCoordinator(
            progressRepository: progressRepo,
            watchEventRepository: intelligenceStore?.watchEvents,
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
                overview: "二战期间，理论物理学家罗伯特·奥本海默临危受命主持曼哈顿计划。",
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
            Episode(id: "ep-fri-1", showId: "demo-frieren", seasonNumber: 1, episodeNumber: 1, title: "冒险的终点", path: "/NAS/Anime/Frieren/S01E01.mkv"),
        ])

        _ = try await progressRepo.saveProgress(mediaId: "demo-dune2", positionMs: 2_340_000, durationMs: 9_960_000)
        _ = try await progressRepo.saveProgress(mediaId: "demo-severance", positionMs: 1_120_000, durationMs: 3_120_000)

        var seededCfg = AppConfig(
            smbHost: "nas.home.local",
            smbUsername: "xiaoyu",
            smbShare: "Media",
            selectedFolders: ["/Users/xiaoyu/Movies"],
            resourceSources: [
                ResourceSource(name: "家庭 NAS · SMB2", type: .smb, endpoint: "nas.home.local", protocolScheme: "smb", username: "xiaoyu", path: "/Media"),
                ResourceSource(name: "客厅 WebDAV 影音库", type: .webdav, endpoint: "https://nas.home.local:5006", username: "xiaoyu"),
                ResourceSource(name: "Emby 主机库", type: .emby, endpoint: "http://192.168.31.252:8096", protocolScheme: "http", username: "xiaoyu"),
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

    private static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("OpenFilmlyNative", isDirectory: true)
    }
}
