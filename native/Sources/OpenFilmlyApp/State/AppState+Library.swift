import Foundation
import OpenFilmlyCore

/// 首页 / 分类海报墙 / 收藏 / 最近播放共用的媒体库视图数据。
/// 每次 `AppState.reloadAllData()` 之后重建一次（见 `rebuildLibrarySnapshot()`）。
public struct LibraryViewData: Sendable {
    /// 去重列表、互斥货架计数、首页货架取数等（对应 Flutter 的一组 library provider）。
    public var snapshot = LibrarySnapshot()
    /// 首页「最近播放」货架与最近播放页的列表（对应 Flutter `continueWatchingProvider`）。
    public var continueWatching: [ContinueWatchingItem] = []
    /// 每次重建成功自增，页面据此判断是否需要重新筛选 / 排序。
    public var revision = 0
    /// 最近一次重建失败的原因；成功后清空。
    public var loadError: String?
    /// 重建序号：并发触发多次重建时只采纳最新一次的结果。
    var rebuildToken = 0

    public init() {}
}

/// 一次媒体库增量刷新的结果（对应 Flutter `AutoScanResult`）。
public struct LibraryAutoScanOutcome: Sendable, Equatable {
    /// 本地目录重扫后真正新入库的条目数。
    public var importedItems: Int
    /// 成功补全 TMDB 元数据的条目数。
    public var enrichedItems: Int
    /// 清理垃圾行、重新推导脏标题等「整理」动作涉及的条目数。
    public var retitledItems: Int
    /// 刷新中途失败时的原因；成功为 `nil`。失败前已完成的计数仍然保留。
    public var failureMessage: String?
    /// 已交给后台去匹配元数据的条目数。联网补全不阻塞刷新：结果返回时这些条目还在匹配中，
    /// 匹配上的会陆续出现在界面上，结束时另有提示。
    public var pendingEnrichItems: Int

    public init(
        importedItems: Int = 0,
        enrichedItems: Int = 0,
        retitledItems: Int = 0,
        failureMessage: String? = nil,
        pendingEnrichItems: Int = 0
    ) {
        self.importedItems = importedItems
        self.enrichedItems = enrichedItems
        self.retitledItems = retitledItems
        self.failureMessage = failureMessage
        self.pendingEnrichItems = pendingEnrichItems
    }

    public var hasChanges: Bool { importedItems > 0 || enrichedItems > 0 || retitledItems > 0 }
}

/// 谁发起的媒体库刷新，决定后台补全结束时的提示文案。
public enum LibraryRefreshOrigin: Sendable {
    /// 启动时的自动扫描：尽量不打扰。
    case startup
    /// 用户点了首页刷新 / 下拉刷新。
    case manual
}

/// 后台元数据补全任务的状态。
struct LibraryEnrichmentState {
    var task: Task<Void, Never>?
    /// 每开始或取消一轮自增；过期任务的回调据此被忽略。
    var generation = 0
    var origin: LibraryRefreshOrigin = .startup
    /// 最近一次刷新界面时已补全的条目数。
    var reloadedUpdatedCount = 0
    /// 这一轮用的 TMDB 配置（Key / 接口地址 / 图片地址）；配置变了就要换一轮。
    var tmdbSettings: [String] = []
}

/// AppState 拓展：媒体库视图数据（去重 / 计数 / 货架）与首页刷新。
/// 对应 Flutter `lib/providers/data_providers.dart` 中的 library provider 以及
/// `home_page.dart` 的 `_refresh`。
@MainActor
public extension AppState {
    /// 媒体库只读快照。显示分类数量、货架内容的页面都应从这里取数，
    /// 才能与 Flutter 版的归类 / 去重 / 计数口径一致。
    var librarySnapshot: LibrarySnapshot { libraryData.snapshot }

    /// 首页「最近播放」货架列表（最多 12 条）。
    var libraryContinueWatching: [ContinueWatchingItem] { libraryData.continueWatching }

    /// 首屏数据尚未返回（对应 Flutter `libraryCountsProvider` 的 loading 且无值状态）。
    var libraryIsInitialLoading: Bool { !libraryData.snapshot.isLoaded && !isReady }

    /// 基于当前 `allMedia` 重建媒体库快照。由 `reloadAllData()` 调用，失败不抛出。
    func rebuildLibrarySnapshot() async {
        guard let appDatabase, let mediaRepo, let progressRepo else { return }
        libraryData.rebuildToken += 1
        let token = libraryData.rebuildToken
        let raw = allMedia
        do {
            let episodeCounts = try await LibraryEpisodeStats(appDatabase: appDatabase).distinctEpisodeCounts()
            let snapshot = await Task.detached(priority: .userInitiated) {
                LibrarySnapshot.build(rawMedia: raw, distinctEpisodeCounts: episodeCounts)
            }.value
            let resume = try await progressRepo.fetchResumeShelf(mediaRepository: mediaRepo, limit: 12)
            guard libraryData.rebuildToken == token else { return }
            libraryData.snapshot = snapshot
            libraryData.continueWatching = resume
            libraryData.revision += 1
            libraryData.loadError = nil
        } catch {
            guard libraryData.rebuildToken == token else { return }
            libraryData.loadError = error.localizedDescription
        }
    }

    /// 重新从数据库加载媒体库（各页错误态的「重试」按钮）。
    func retryLibraryLoad() async {
        do {
            try await reloadAllData()
        } catch {
            libraryData.loadError = error.localizedDescription
        }
    }

    /// 续播（首页「最近播放」卡片 / 最近播放页卡片）：从上次进度继续播放。
    func resumePlayback(_ item: ContinueWatchingItem) {
        openPlayer(media: item.media, offsetMs: item.progress.positionMs)
    }

    // MARK: - 首页刷新

    /// 首页刷新按钮 / 下拉刷新：跑一遍增量刷新并返回要提示给用户的文案
    ///（文案沿用 Flutter `home_page.dart` 的 `_refresh`；联网匹配改到后台后多了「正在后台匹配」一种）。
    ///
    /// 只等库内整理与本地目录重扫（秒级）；元数据匹配在后台继续，海报陆续出现，结束时另有提示。
    func refreshLibrary() async -> String {
        let outcome = await runLibraryAutoScan(origin: .manual)
        do {
            try await reloadAllData()
        } catch {
            return "刷新失败：\(error.localizedDescription)"
        }
        if let failure = outcome.failureMessage {
            return "刷新失败：\(failure)"
        }
        var parts: [String] = []
        if outcome.importedItems > 0 { parts.append("新增 \(outcome.importedItems)") }
        if outcome.enrichedItems > 0 { parts.append("匹配 \(outcome.enrichedItems)") }
        if outcome.retitledItems > 0 { parts.append("整理 \(outcome.retitledItems)") }
        let pending = outcome.pendingEnrichItems
        if parts.isEmpty {
            if pending > 0 { return "已刷新，正在后台匹配 \(pending) 个条目的元数据" }
            return "已刷新，暂无需要匹配的条目"
        }
        let summary = "刷新完成：\(parts.joined(separator: " · "))"
        return pending > 0 ? "\(summary)，正在后台匹配 \(pending) 个条目" : summary
    }

    /// 媒体库增量刷新（对应 Flutter `LibraryAutoScanService.run`）。不清空库、不抛错、不刷新界面快照——
    /// 调用方拿到结果后自行决定是否 `reloadAllData()` 与提示文案。
    ///
    /// 实际工作由 Core 的 `LibraryAutoScanService` 完成，分两个阶段：
    /// 1. 库内整理（清理垃圾行与占位分集、修复分集号、去掉重复分集、重新推导脏标题、重组被拆散的剧集、
    ///    拆分下载目录伪剧集）+ 可选的本地目录重扫。只读写本机数据，本方法等它跑完。
    /// 2. 为仍缺海报的条目联网补全 TMDB 元数据。可能持续几分钟，所以放到后台：本方法只把它启动起来，
    ///    返回值里的 `pendingEnrichItems` 是交给后台的条目数，`enrichedItems` 恒为 0。
    ///    后台每补全一批就刷新一次界面，结束时弹提示；之前匹配失败、还在退避期内的条目不会再请求。
    ///
    /// 整理步骤会删除 / 合并 / 改写记录，不能并发跑两轮：重叠的调用直接等同一轮整理的结果。
    func runLibraryAutoScan() async -> LibraryAutoScanOutcome {
        await runLibraryAutoScan(origin: .startup)
    }

    func runLibraryAutoScan(origin: LibraryRefreshOrigin) async -> LibraryAutoScanOutcome {
        guard let appDatabase, let mediaRepo else { return LibraryAutoScanOutcome() }
        let epRepo = episodeRepo
        let service = LibraryAutoScanService(
            appDatabase: appDatabase,
            metadataSyncProvider: { syncConfig in
                LibraryMetadataSyncService(
                    mediaRepository: mediaRepo,
                    episodeRepository: epRepo,
                    tmdb: TmdbMetadataService(
                        baseUri: TmdbMetadataService.normalizeApiBaseUri(syncConfig.tmdbApiBaseUrl),
                        imageBaseUrl: syncConfig.tmdbImageBaseUrl
                    ),
                    offlineCatalog: AppState.sourcesOpenOfflineCatalog(for: syncConfig),
                    freeFallbackProvider: FreePublicMetadataProvider()
                )
            },
            mutationLock: libraryMutationLock
        )
        // 仅在内存副本中解析默认 TMDB 代理端点，绝不将占位符写回持久化配置。
        var cfg = config
        let resolvedTmdb = effectiveTmdbEndpoint
        cfg.tmdbApiKey = resolvedTmdb.apiKey
        cfg.tmdbApiBaseUrl = resolvedTmdb.baseUri.absoluteString

        let local: LibraryAutoScanResult
        if let inFlight = libraryAutoScanTask {
            local = await inFlight.value
        } else {
            let task = Task { await service.runLocalPhase(config: cfg) }
            libraryAutoScanTask = task
            // 发起方被取消时这一轮也跟着取消（步骤之间检查取消，已完成的计数保留）。
            local = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            libraryAutoScanTask = nil
        }

        var outcome = LibraryAutoScanOutcome(
            importedItems: local.importedItems,
            retitledItems: local.retitledItems,
            failureMessage: local.failureMessage
        )
        guard local.failureMessage == nil, !Task.isCancelled else { return outcome }

        // 挑出该去匹配的条目（不联网）。挑选失败不影响整理结果，下次刷新再试。
        if let plan = try? await service.planEnrichment(config: cfg), !plan.dueIds.isEmpty {
            outcome.pendingEnrichItems = plan.dueIds.count
            startLibraryEnrichment(plan, service: service, config: cfg, origin: origin)
        }
        return outcome
    }

    /// 后台是否正在匹配元数据。
    var isLibraryEnrichmentRunning: Bool { libraryEnrichment.task != nil }

    /// 取消后台的元数据匹配（已经匹配上的条目保留）。
    func cancelLibraryEnrichment() {
        guard let task = libraryEnrichment.task else { return }
        task.cancel()
        libraryEnrichment.task = nil
        // 让这一轮剩下的回调全部失效。
        libraryEnrichment.generation += 1
    }

    private func startLibraryEnrichment(
        _ plan: LibraryEnrichmentPlan,
        service: LibraryAutoScanService,
        config cfg: AppConfig,
        origin: LibraryRefreshOrigin
    ) {
        let tmdbSettings = [plan.apiKey, cfg.tmdbApiBaseUrl, cfg.tmdbImageBaseUrl]
        var effectiveOrigin = origin
        if libraryEnrichment.task != nil {
            if libraryEnrichment.tmdbSettings == tmdbSettings {
                // 已经有一轮在跑：不重复请求。用户手动刷新过，结束提示就按手动刷新的口径给。
                if origin == .manual { libraryEnrichment.origin = .manual }
                return
            }
            // TMDB Key 或镜像地址改了：旧配置的那一轮没有意义了，换成新配置重新开始。
            if libraryEnrichment.origin == .manual { effectiveOrigin = .manual }
            cancelLibraryEnrichment()
        }
        libraryEnrichment.generation += 1
        libraryEnrichment.origin = effectiveOrigin
        libraryEnrichment.reloadedUpdatedCount = 0
        libraryEnrichment.tmdbSettings = tmdbSettings
        let generation = libraryEnrichment.generation
        let aiEntitled = contentAccess(for: cfg.effectiveLlmSettings).client != nil
        let onBatch: @Sendable (MetadataEnrichProgress) async -> Void = { [weak self] progress in
            await self?.libraryEnrichmentDidProgress(progress, generation: generation)
        }
        libraryEnrichment.task = Task { [weak self] in
            // 取消与数据库错误都只是让这一轮提前结束。
            let result = try? await service.enrich(plan, config: cfg, aiEntitled: aiEntitled, onBatch: onBatch)
            await self?.libraryEnrichmentDidFinish(result, generation: generation)
        }
    }

    /// 每补全一批回调一次：有新匹配上的条目就刷新界面，让海报陆续出现。
    private func libraryEnrichmentDidProgress(_ progress: MetadataEnrichProgress, generation: Int) async {
        guard generation == libraryEnrichment.generation,
              progress.updated > libraryEnrichment.reloadedUpdatedCount else { return }
        libraryEnrichment.reloadedUpdatedCount = progress.updated
        await reloadLibraryMedia()
    }

    /// 只重新读取媒体条目并重建媒体库快照。后台补全期间会被反复调用，所以不碰配置、Agent 会话、
    /// AI 任务等与媒体条目无关的状态（`reloadAllData()` 会把它们一并重读，可能打断正在进行的对话）。
    func reloadLibraryMedia() async {
        guard let mediaRepo, let progressRepo else { return }
        guard let media = try? await mediaRepo.fetchAllMedia() else { return }
        async let cwTask = try? progressRepo.fetchContinueWatching(mediaRepository: mediaRepo)
        async let recentTask = try? progressRepo.fetchRecentPlayed(mediaRepository: mediaRepo)
        updateAllMedia(media)
        await rebuildLibrarySnapshot()
        if let items = await cwTask {
            continueWatching = items
        }
        if let items = await recentTask {
            recentPlayed = items
        }
    }

    private func libraryEnrichmentDidFinish(_ result: LibraryMetadataSyncResult?, generation: Int) async {
        guard generation == libraryEnrichment.generation else { return }
        libraryEnrichment.task = nil
        guard let result else { return }
        if result.updatedItems > 0 {
            // 收尾时还会按 TMDB id 合并一次被拆散的剧集，所以结束后总要再刷新一次。
            await reloadLibraryMedia()
        }
        switch libraryEnrichment.origin {
        case .manual:
            if let reason = result.abortReason {
                showToast(
                    result.updatedItems > 0
                        ? "元数据匹配中断（已匹配 \(result.updatedItems) 项）：\(reason)"
                        : "元数据匹配中断：\(reason)"
                )
            } else if result.updatedItems > 0 {
                showToast("刷新完成：匹配 \(result.updatedItems)")
            } else {
                showToast("已刷新，暂无可匹配的条目")
            }
        case .startup:
            // 启动扫描是 best-effort：没有结果或中途失败都不打扰用户。
            if result.updatedItems > 0 {
                showToast("已自动更新媒体库：补全元数据 \(result.updatedItems) 项")
            }
        }
    }
}
