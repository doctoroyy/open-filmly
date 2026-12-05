import Foundation

// MARK: - 结果与步骤

/// 自动整理的各个步骤，`allCases` 的顺序就是执行顺序（对应 Flutter `LibraryAutoScanService.run`）。
public enum LibraryAutoScanStep: String, Sendable, CaseIterable {
    /// 清理被误导入的系统垃圾行（`_purgeJunk`）。
    case purgeJunk
    /// 清理路径是媒体 id 而非真实视频的占位分集（`_purgeFakeEpisodes`）。
    case purgeFakeEpisodes
    /// 用当前文件名解析规则重算分集的季 / 集号（`_repairEpisodeNumbers`）。
    case repairEpisodeNumbers
    /// 删除指向同一物理文件的重复分集行（`_removeExactEpisodeDuplicates`）。
    case removeExactEpisodeDuplicates
    /// 重新推导带发布名噪音的脏标题（`_retitleDirtyTitles`）。
    case retitleDirtyTitles
    /// 把被旧解析器按季拆散的剧集重新命名并合并（`_repairSplitTvShows`）。
    case repairSplitTvShows
    /// 拆分把下载目录当成剧名的伪剧集（`_repairDumpRootShows`）。
    case repairDumpRootShows
    /// 本地目录增量重扫。
    case folderScan
    /// 为仍缺海报的条目补全 TMDB 元数据。
    case enrichMetadata
    /// 未配置 TMDB Key 且前面做过剧集修复时，再按标题合并一次。
    case consolidateAfterRepair
}

/// 每个步骤结束后的回调：步骤与该步骤这一遍的计数。主要给演练 / 诊断用，可在回调里对数据库做快照比对。
/// 整理步骤在有改动时会重复执行（见 `LibraryAutoScanService.Behavior.hardened`），同一步骤可能回调多次。
public typealias LibraryAutoScanStepObserver = @Sendable (LibraryAutoScanStep, Int) async -> Void

/// 一次增量自动整理的汇总（对应 Flutter `AutoScanResult`，另附各步骤的明细计数）。
public struct LibraryAutoScanResult: Sendable, Equatable {
    /// 本地目录重扫时遍历到的视频文件数。
    public var scannedFiles = 0
    /// 本地目录重扫后**真正新入库**的条目数。
    ///
    /// Flutter 把每次扫到的文件都算作新增，导致每次启动都提示「新增 N 项」；这里只统计此前不在库里的条目。
    public var importedItems = 0
    /// 成功补全 TMDB 元数据的条目数。
    public var enrichedItems = 0
    /// 没有执行本地目录重扫（整理与元数据补全仍可能执行）。
    public var skipped = true

    public var purgedJunkItems = 0
    public var purgedFakeEpisodes = 0
    public var repairedEpisodeNumbers = 0
    public var removedDuplicateEpisodes = 0
    public var retitledDirtyTitles = 0
    /// 重新命名的被拆分剧集数 + 合并掉的冗余剧集行数。
    public var repairedSplitShows = 0
    /// 下载目录伪剧集的修复动作数（迁移的分集数 + 删除的空壳剧集数）。
    public var repairedDumpShows = 0

    /// 中途失败的原因；成功为 `nil`。失败前已完成的计数仍然保留。
    public var failureMessage: String?

    public init() {}

    /// 全部「整理」动作的合计（对应 Flutter `AutoScanResult.retitledItems`）。
    public var retitledItems: Int {
        retitledDirtyTitles
            + purgedJunkItems
            + purgedFakeEpisodes
            + repairedEpisodeNumbers
            + removedDuplicateEpisodes
            + repairedSplitShows
            + repairedDumpShows
    }

    public var hasChanges: Bool { importedItems > 0 || enrichedItems > 0 || retitledItems > 0 }
}

/// 一轮元数据补全要处理哪些条目（`LibraryAutoScanService.planEnrichment` 的结果，不联网）。
public struct LibraryEnrichmentPlan: Sendable, Equatable {
    public let apiKey: String
    /// 缺海报、并且现在该去匹配的条目。
    public let dueIds: [String]
    /// 缺海报、但之前匹配失败过且还在退避期内，这一轮跳过的条目数。
    public let skippedByBackoff: Int

    public init(apiKey: String, dueIds: [String], skippedByBackoff: Int) {
        self.apiKey = apiKey
        self.dueIds = dueIds
        self.skippedByBackoff = skippedByBackoff
    }
}

// MARK: - 服务

/// 媒体库增量自动整理（逐步移植自 Flutter `LibraryAutoScanService`）。
///
/// 与手动「全量扫描」不同，这里**不会**先清空媒体库：先做一轮库内整理（清垃圾行、修分集、
/// 重推脏标题、重组被拆散的剧集），再可选地重扫本地目录（入库是幂等的 upsert），
/// 最后只为仍然缺海报的条目补全元数据，保证启动快、网络开销小。
///
/// 整理步骤在没有配置本地目录时同样执行，所以 SMB / WebDAV 导入的条目也会被清理。
///
/// 整个流程分两个阶段，可以分开调用：
/// 1. `runLocalPhase`：库内整理 + 本地目录重扫，只读写本机数据，秒级完成；
/// 2. `planEnrichment` + `enrich`：联网补全元数据，可能持续几分钟，适合放到后台并分批刷新界面。
///
/// `run` 把两个阶段串起来一次跑完（与 Flutter `run` 等价）。
public final class LibraryAutoScanService: Sendable {
    /// 与 Flutter 原实现的差异开关。
    public enum Behavior: Sendable {
        /// 默认：在 Flutter 逻辑之上修掉会误删数据、或每一轮都反复改写同一批条目的问题
        ///（见 `run` 与各步骤注释里的「加固」）。保证对同一个库连续整理两轮时第二轮是 no-op。
        case hardened
        /// 与 Flutter 原实现完全一致，包含其已知问题。仅用于与 Flutter 输出做对照验证，不要用于线上。
        case flutterExact
    }

    /// 元数据补全的注入点；返回值口径同 `LibraryMetadataSyncService.enrichByIds`。
    public typealias Enricher = @Sendable (
        _ mediaIds: [String],
        _ apiKey: String,
        _ llmClient: LlmClient?,
        _ aiEntitled: Bool
    ) async throws -> LibraryMetadataSyncResult

    /// 按当前配置构建激活的 LLM 客户端（对应 Flutter `LibraryMetadataSyncService.clientForConfig`）。
    public typealias LlmClientProvider = @Sendable (AppConfig) -> LlmClient?

    /// 按当前配置构建元数据补全服务（测试里用来注入假的 TMDB 传输层）。
    public typealias MetadataSyncProvider = @Sendable (AppConfig) -> LibraryMetadataSyncService

    private let db: SQLiteDatabase
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository
    private let scanner: LibraryScannerService
    private let enricher: Enricher?
    private let llmClientProvider: LlmClientProvider
    private let metadataSyncProvider: MetadataSyncProvider
    private let matchMemory: MetadataMatchMemory
    private let mutationLock: LibraryMutationLock
    private let behavior: Behavior

    /// - Parameters:
    ///   - scanner: 本地目录扫描器；缺省时用同一数据库构建。
    ///   - enricher: 整体替换元数据补全实现（测试 / 演练用，不经过失败记忆）；缺省时走 `metadataSyncProvider`，会联网访问 TMDB。
    ///   - llmClientProvider: 缺省时用 `LlmClientFactory.buildActiveClient`，未配置模型返回 `nil`。
    ///   - metadataSyncProvider: 缺省时按配置里的 TMDB 接口 / 图片地址构建。
    ///   - matchMemory: 「匹配失败」记忆；缺省时用同一数据库里的那一份。
    ///   - mutationLock: 与其它会写媒体库的后台任务共用的写锁；缺省时自己新建一把（只在本实例内互斥）。
    public init(
        appDatabase: AppDatabase,
        scanner: LibraryScannerService? = nil,
        enricher: Enricher? = nil,
        llmClientProvider: LlmClientProvider? = nil,
        metadataSyncProvider: MetadataSyncProvider? = nil,
        matchMemory: MetadataMatchMemory? = nil,
        mutationLock: LibraryMutationLock? = nil,
        behavior: Behavior = .hardened
    ) {
        let mediaRepository = MediaRepository(appDatabase: appDatabase)
        let episodeRepository = EpisodeRepository(appDatabase: appDatabase)
        self.db = appDatabase.db
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
        self.scanner = scanner
            ?? LibraryScannerService(mediaRepository: mediaRepository, episodeRepository: episodeRepository)
        self.enricher = enricher
        self.llmClientProvider = llmClientProvider
            ?? { config in try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings) }
        self.metadataSyncProvider = metadataSyncProvider ?? { config in
            LibraryMetadataSyncService(
                mediaRepository: mediaRepository,
                episodeRepository: episodeRepository,
                tmdb: TmdbMetadataService(
                    baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
                    imageBaseUrl: config.tmdbImageBaseUrl
                )
            )
        }
        self.matchMemory = matchMemory ?? MetadataMatchMemory(appDatabase: appDatabase)
        self.mutationLock = mutationLock ?? LibraryMutationLock()
        self.behavior = behavior
    }

    private var hardened: Bool { behavior == .hardened }

    /// 两个阶段一次跑完（对应 Flutter `run`）。不抛错：失败原因写进 `failureMessage`，失败前已完成的计数保留。
    ///
    /// 之前匹配失败、还在退避期内的条目不会再请求 TMDB（见 `MetadataMatchMemory`）。
    public func run(
        config: AppConfig,
        llmClient: LlmClient? = nil,
        aiEntitled: Bool = false,
        stepObserver: LibraryAutoScanStepObserver? = nil
    ) async -> LibraryAutoScanResult {
        var result = await runLocalPhase(config: config, stepObserver: stepObserver)
        guard result.failureMessage == nil else { return result }
        do {
            if let plan = try await planEnrichment(config: config) {
                if !plan.dueIds.isEmpty {
                    let syncResult = try await enrich(
                        plan, config: config, llmClient: llmClient, aiEntitled: aiEntitled
                    )
                    result.enrichedItems = syncResult.updatedItems
                }
                await stepObserver?(.enrichMetadata, result.enrichedItems)
            }
        } catch is CancellationError {
            result.failureMessage = "已取消"
        } catch {
            result.failureMessage = error.localizedDescription
        }
        return result
    }

    /// 第一阶段：库内整理 + 可选的本地目录重扫。只读写本机数据，不联网。
    /// 期间持有媒体库写锁，后台补全的落库会等这一阶段结束。
    public func runLocalPhase(
        config: AppConfig,
        stepObserver: LibraryAutoScanStepObserver? = nil
    ) async -> LibraryAutoScanResult {
        await mutationLock.withLock {
            var result = LibraryAutoScanResult()
            do {
                try await self.performLocalPhase(config: config, stepObserver: stepObserver, into: &result)
            } catch is CancellationError {
                result.failureMessage = "已取消"
            } catch {
                result.failureMessage = error.localizedDescription
            }
            return result
        }
    }

    /// 第二阶段的准备：找出缺海报、并且现在该去匹配的条目。不联网；未配置 TMDB Key 且无离线/免费源时返回 `nil`。
    public func planEnrichment(
        config: AppConfig,
        retryPolicy: MetadataMatchRetryPolicy = .respectBackoff
    ) async throws -> LibraryEnrichmentPlan? {
        let apiKey = config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let syncService = metadataSyncProvider(config)
        let hasFreeSource = syncService.offlineCatalog != nil || syncService.freeFallbackProvider != nil
        guard !apiKey.isEmpty || hasFreeSource else { return nil }
        let missing = try await mediaRepository.idsWithoutPoster()
        guard !missing.isEmpty else {
            return LibraryEnrichmentPlan(apiKey: apiKey, dueIds: [], skippedByBackoff: 0)
        }
        // 记忆只是优化：读不出来就当作没有记忆，全部去匹配。
        let filtered = try? await syncService.mediaIdsDueForMatching(
            missing, apiKey: apiKey, memory: matchMemory, retryPolicy: retryPolicy
        )
        return LibraryEnrichmentPlan(
            apiKey: apiKey,
            dueIds: filtered?.due ?? missing,
            skippedByBackoff: filtered?.skipped ?? 0
        )
    }

    /// 第二阶段：为 [plan] 里的条目联网补全元数据。每处理完一批回调一次 [onBatch]，可随时取消
    ///（取消时抛 `CancellationError`，已经补全的条目保留）。
    public func enrich(
        _ plan: LibraryEnrichmentPlan,
        config: AppConfig,
        llmClient: LlmClient? = nil,
        aiEntitled: Bool = false,
        retryPolicy: MetadataMatchRetryPolicy = .respectBackoff,
        batchSize: Int = 10,
        onBatch: (@Sendable (MetadataEnrichProgress) async -> Void)? = nil
    ) async throws -> LibraryMetadataSyncResult {
        guard !plan.dueIds.isEmpty else {
            return LibraryMetadataSyncResult(
                requestedItems: 0, updatedItems: 0, failedItems: 0, skippedItems: plan.skippedByBackoff
            )
        }
        let effectiveClient = aiEntitled ? (llmClient ?? llmClientProvider(config)) : nil
        if let enricher {
            return try await enricher(plan.dueIds, plan.apiKey, effectiveClient, aiEntitled)
        }
        return try await metadataSyncProvider(config).enrich(
            mediaIds: plan.dueIds,
            apiKey: plan.apiKey,
            llmClient: effectiveClient,
            aiEntitled: aiEntitled,
            options: MetadataEnrichOptions(
                memory: matchMemory,
                retryPolicy: retryPolicy,
                mutationLock: mutationLock,
                batchSize: batchSize,
                onBatch: onBatch
            )
        )
    }

    private func performLocalPhase(
        config: AppConfig,
        stepObserver: LibraryAutoScanStepObserver?,
        into result: inout LibraryAutoScanResult
    ) async throws {
        // 「新增」只统计这一轮开始时还不在库里的条目。
        var knownIds = Set(try await mediaRepository.allIds())

        // 先做库内整理：即使没有配置本地目录也执行，SMB / WebDAV 导入的条目同样受益。
        //
        // 加固：后面的步骤（合并、迁移分集）会改变分集归属，可能让前面的步骤又有事可做；
        // Flutter 把这些留到下一次启动。这里在同一轮里重复整理直到没有改动，保证紧接着的下一轮是 no-op。
        for _ in 0..<(hardened ? Self.maxHygienePasses : 1) {
            let changes = try await runHygienePass(into: &result, stepObserver: stepObserver)
            if changes == 0 { break }
        }

        // 本地目录重扫是可选的：SMB / WebDAV 库通常没有 selectedFolders，但仍需要海报补全与标题修复。
        let didFolderScan = config.autoScanOnStartup && !config.selectedFolders.isEmpty
        result.skipped = !didFolderScan
        if didFolderScan {
            knownIds.formUnion(try await mediaRepository.allIds())
            let scanResult = try await scanner.scanFolders(config.selectedFolders)
            result.scannedFiles = scanResult.scannedFiles
            result.importedItems = Set(scanResult.mediaIds).subtracting(knownIds).count
            await stepObserver?(.folderScan, result.importedItems)
            try Task.checkCancellation()
        }

        // 配置了 TMDB Key 时，合并留给补全阶段结束时做（与 Flutter 一致）；
        // 没有 TMDB 也要在修复后按标题再合并一次。
        let hasTmdbKey = !config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasTmdbKey, result.repairedSplitShows > 0 || result.repairedDumpShows > 0 {
            let merged = try await mediaRepository.consolidateAllTvShows(episodeRepository: episodeRepository)
            await stepObserver?(.consolidateAfterRepair, merged)
        }
    }

    /// 加固模式下一轮里最多重复整理的次数（正常情况下第二遍就没有改动了）。
    private static let maxHygienePasses = 4

    /// 按 Flutter 的顺序把七个整理步骤跑一遍，计数累加进 [result]，返回这一遍的改动总数。
    private func runHygienePass(
        into result: inout LibraryAutoScanResult,
        stepObserver: LibraryAutoScanStepObserver?
    ) async throws -> Int {
        let purged = try await purgeJunk()
        result.purgedJunkItems += purged
        await stepObserver?(.purgeJunk, purged)
        try Task.checkCancellation()

        let fakeEpisodes = try await purgeFakeEpisodes()
        result.purgedFakeEpisodes += fakeEpisodes
        await stepObserver?(.purgeFakeEpisodes, fakeEpisodes)
        try Task.checkCancellation()

        let repairedEpisodes = try await repairEpisodeNumbers()
        result.repairedEpisodeNumbers += repairedEpisodes
        await stepObserver?(.repairEpisodeNumbers, repairedEpisodes)
        try Task.checkCancellation()

        let duplicateEpisodes = try await removeExactEpisodeDuplicates()
        result.removedDuplicateEpisodes += duplicateEpisodes
        await stepObserver?(.removeExactEpisodeDuplicates, duplicateEpisodes)
        try Task.checkCancellation()

        let retitled = try await retitleDirtyTitles()
        result.retitledDirtyTitles += retitled
        await stepObserver?(.retitleDirtyTitles, retitled)
        try Task.checkCancellation()

        // 把旧解析器按「一季一部剧」拆散的剧集重新合并（如 `S01.第一季` → 标题 "S01"）。
        let repaired = try await repairSplitTvShows()
        result.repairedSplitShows += repaired
        await stepObserver?(.repairSplitTvShows, repaired)
        try Task.checkCancellation()

        // 拆分把下载目录当成剧名的伪剧集（如 "aria2 downloads" 里混着好几部剧）。
        let dumpFixed = try await repairDumpRootShows()
        result.repairedDumpShows += dumpFixed
        await stepObserver?(.repairDumpRootShows, dumpFixed)
        try Task.checkCancellation()

        return purged + fakeEpisodes + repairedEpisodes + duplicateEpisodes + retitled + repaired + dumpFixed
    }

    // MARK: 步骤 1：垃圾行

    /// 删除来源路径是系统垃圾的条目（如 macOS `._` AppleDouble 伴生文件），它们曾被早期扫描当成重复影片导入。
    func purgeJunk() async throws -> Int {
        var purged = 0
        for media in try await browseRaw() {
            let path = media.fullPath ?? media.path
            if !path.isEmpty, MediaLibraryEntryFactory.isJunkPath(path) {
                try await deleteMediaWithEpisodes(id: media.id)
                purged += 1
            }
        }
        return purged
    }

    // MARK: 步骤 2：占位分集

    /// 删除路径是媒体 id（`tv:smb:…`）而不是真实视频文件的占位分集——早期「默认分集注入」与剧集合并的遗留物。
    ///
    /// 加固：Emby / Jellyfin 的分集路径本来就是服务端条目 id（没有扩展名、不以 `/` 开头），
    /// Flutter 的判定会把它们全部当成占位分集删掉。这里跳过 Emby 来源的剧集与分集。
    func purgeFakeEpisodes() async throws -> Int {
        var removed = 0
        for show in try await browseRaw(type: .tv) {
            if hardened, Self.isEmbyBacked(show) { continue }
            for episode in try await rawEpisodes(showId: show.id) {
                if hardened, Self.isEmbyEpisode(episode) { continue }
                let path = episode.path.trimmingCharacters(in: .whitespacesAndNewlines)
                let full = (episode.fullPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let looksFake =
                    MediaLibraryEntryFactory.isJunkPath(path)
                    || (!full.isEmpty && MediaLibraryEntryFactory.isJunkPath(full))
                    || path.hasPrefix("tv:")
                    || full.hasPrefix("tv:")
                    || (!MediaLibraryEntryFactory.isVideoPath(path)
                        && !path.hasPrefix("smb://")
                        && !path.hasPrefix("/")
                        && !MediaLibraryEntryFactory.isVideoPath(full)
                        && !full.hasPrefix("smb://")
                        && !full.hasPrefix("/"))
                if !looksFake { continue }
                try await episodeRepository.deleteEpisode(id: episode.id)
                removed += 1
            }
        }
        return removed
    }

    // MARK: 步骤 3：分集号

    /// 文件名解析规则更新后重新解析旧的分集行。典型情况：国产剧合集用 `09.mkv` / `22.mkv` 而不是
    /// S01E09 / S01E22，旧版本把它们都存成了 S01E01，其中一条还被当成重复隐藏了。
    func repairEpisodeNumbers() async throws -> Int {
        var repaired = 0
        for show in try await browseRaw(type: .tv) {
            // 加固：Emby 的季 / 集号来自服务端接口，不从路径解析。
            if hardened, Self.isEmbyBacked(show) { continue }
            for episode in try await rawEpisodes(showId: show.id) {
                if hardened, Self.isEmbyEpisode(episode) { continue }
                let candidatePath = Self.logicalMediaPath(episode.fullPath ?? episode.path)
                if candidatePath.isEmpty { continue }
                let parsed = MediaLibraryEntryFactory.fromLocalPath(candidatePath)
                guard parsed.media.type == .tv, let parsedEpisode = parsed.episode else { continue }
                if parsedEpisode.seasonNumber == episode.seasonNumber,
                   parsedEpisode.episodeNumber == episode.episodeNumber {
                    continue
                }

                try await episodeRepository.upsertEpisode(
                    Episode(
                        id: episode.id,
                        showId: show.id,
                        seasonNumber: parsedEpisode.seasonNumber,
                        episodeNumber: parsedEpisode.episodeNumber,
                        title: !episode.title.isEmpty ? episode.title : parsedEpisode.title,
                        path: episode.path,
                        fullPath: episode.fullPath ?? parsedEpisode.fullPath,
                        dateAdded: episode.dateAdded
                    )
                )
                repaired += 1
            }
        }
        return repaired
    }

    // MARK: 步骤 4：重复分集

    /// 删除指向**同一个物理文件**的重复分集行。同一集可以合法地有两个不同文件
    ///（例如本地与 SMB 两份），所以路径是判重键的一部分。
    func removeExactEpisodeDuplicates() async throws -> Int {
        let rows = try await db.query("SELECT * FROM episodes ORDER BY date_added ASC, rowid ASC;")
        var kept: [String: Episode] = [:]
        var removed = 0
        for row in rows {
            let episode = Self.mapEpisode(row)
            let key = [
                episode.showId,
                String(episode.seasonNumber),
                String(episode.episodeNumber),
                episode.path,
                episode.fullPath ?? "",
            ].joined(separator: "\u{0}")
            guard let previous = kept[key] else {
                kept[key] = episode
                continue
            }

            let preferred = Self.episodeQuality(episode) > Self.episodeQuality(previous) ? episode : previous
            let duplicate = preferred.id == episode.id ? previous : episode
            try await episodeRepository.deleteEpisode(id: duplicate.id)
            kept[key] = preferred
            removed += 1
        }
        return removed
    }

    // MARK: 步骤 5：脏标题

    /// 为没有 TMDB 元数据的条目从文件名重新推导标题，让早于当前清洗规则导入的条目也能用上新规则。
    /// 剧集跳过（标题来自目录名）；已补全的条目带的是 TMDB 标题，也不动。
    func retitleDirtyTitles() async throws -> Int {
        var changed = 0
        for media in try await browseRaw() {
            if media.tmdbId != nil { continue }
            if media.type == .tv { continue }
            // 只动明显带发布名噪音的标题——手动改过或已经干净的标题保持用户留下的样子。
            if !MediaLibraryEntryFactory.titleLooksDirty(media.title) { continue }
            let path = media.fullPath ?? media.path
            if path.isEmpty { continue }

            let fresh = MediaLibraryEntryFactory.fromLocalPath(path).media
            if !fresh.title.isEmpty, fresh.title != media.title {
                var updated = media
                updated.title = fresh.title
                if updated.year.isEmpty { updated.year = fresh.year }
                updated.lastUpdated = ""
                try await mediaRepository.upsertMedia(updated)
                changed += 1
            }
        }
        return changed
    }

    // MARK: 步骤 6：被拆散的剧集

    /// 当存量标题只是季标记（`S05`），或存量 fullPath 仍指向季目录（`…/S01.第一季`）时，
    /// 用分集文件路径重建剧集标题，然后按标题 / TMDB id 合并。
    ///
    /// 加固：发布名风格的季包目录（`…/Genius.S01.1080p.WEBRip…`）在当前解析器下本身就是剧集目录。
    /// Flutter 每一轮都会把这种行判成「被拆散」并清掉海报 / 评分 / TMDB 匹配，随后补全再抓回来，
    /// 周而复始。这里只在修复确实会把 fullPath 换成另一个目录时才把它当成被拆散的行。
    ///
    /// 加固：存量标题与路径推导出的标题只差大小写 / 分隔符时（合并判定眼里是同一个标题）不再改写，
    /// 例如不会把 TMDB 的 "Severance" 改回文件名里的 "severance"。
    func repairSplitTvShows() async throws -> Int {
        var retitled = 0
        for show in try await browseRaw(type: .tv) {
            // 加固：Emby 剧集的标题来自服务端，不从路径重建。
            if hardened, Self.isEmbyBacked(show) { continue }
            let episodes = try await dedupedEpisodes(showId: show.id)
            if episodes.isEmpty { continue }

            var recoveredTitle: String?
            var recoveredFullPath: String?
            for episode in episodes {
                let candidatePath = Self.logicalMediaPath(episode.fullPath ?? episode.path)
                if candidatePath.isEmpty { continue }
                let parsed = MediaLibraryEntryFactory.fromLocalPath(candidatePath)
                if parsed.media.type != .tv { continue }
                if parsed.media.title.isEmpty { continue }
                if Self.isWeakSeasonTitle(parsed.media.title) { continue }
                recoveredTitle = parsed.media.title
                recoveredFullPath = parsed.media.fullPath ?? parsed.media.path
                break
            }
            guard let recoveredTitle else { continue }

            let titleIsWeak = Self.isWeakSeasonTitle(show.title)
            var pathLooksSplit = Self.looksLikeSeasonFullPath(show.fullPath ?? "")
            if hardened, pathLooksSplit,
               Self.isSameDirectory(recoveredFullPath ?? show.fullPath, show.fullPath) {
                pathLooksSplit = false
            }
            let titleMatches = recoveredTitle == show.title
                || (hardened && Self.isSameShowTitle(recoveredTitle, show.title))
            // 加固：已和 TMDB 匹配上的剧集（例如「人生切割术」「曼达洛人」），只要路径未被拆散且标题本身不是弱季标记，
            // 自动整理时保留已匹配的 TMDB/人工标题，不再退回目录名。
            let keepCuratedTmdbTitle = hardened && show.tmdbId != nil && !pathLooksSplit && !titleIsWeak
            if (titleMatches && !pathLooksSplit && !titleIsWeak) || keepCuratedTmdbTitle {
                continue
            }

            // 旧解析器把季 / 集目录留作剧集根目录（`…/S01.第一季`、`…/S01E10`）或标题只是弱标记时，
            // 以路径为准。这同时纠正了 "S01" 被错配到别的剧的 TMDB 匹配。
            let dropStaleMatch = pathLooksSplit || titleIsWeak
            try await mediaRepository.upsertMedia(
                Media.fromStored(
                    id: show.id,
                    title: recoveredTitle,
                    year: show.year,
                    type: show.type.rawValue,
                    path: show.path,
                    fullPath: recoveredFullPath ?? show.fullPath,
                    // 文件系统表明这一行是被拆错的季时，丢掉过期的海报 / 评分：
                    // 合并时会由带真实匹配的兄弟行补上，否则由元数据补全重新抓取。
                    posterPath: dropStaleMatch ? nil : show.posterPath,
                    rating: dropStaleMatch ? nil : show.rating,
                    details: dropStaleMatch ? Self.detailsWithoutTmdb(show.detailsJson) : show.detailsJson,
                    fileHash: show.fileHash,
                    dateAdded: show.dateAdded,
                    lastUpdated: "",
                    isFavorite: show.isFavorite
                )
            )
            retitled += 1
        }

        let merged = try await mediaRepository.consolidateAllTvShows(episodeRepository: episodeRepository)
        return retitled + merged
    }

    // MARK: 步骤 7：下载目录伪剧集

    /// 把被错误挂在「下载目录伪剧集」（aria2-downloads、btsync-data…）下面的分集迁回各自的剧集。
    ///
    /// 加固：
    /// - 解析结果就是当前这部剧（分集已经在正确的剧集下）时不再重写。Flutter 每一轮都会重写这种行并清掉海报，
    ///   随后补全再抓回来，导致每次启动都有「改动」。
    /// - 目标剧集已经存在时只迁移分集，不覆盖它已有的标题 / 海报 / 评分 / 详情 / 收藏标记。
    /// - 遍历全部分集行而不是按季集号去重后的分集。伪剧集里混着好几部剧，季集号必然相撞，
    ///   Flutter 一轮只能迁走相撞分集里的一条，要跑很多轮才能拆完。
    func repairDumpRootShows() async throws -> Int {
        var fixed = 0
        for show in try await browseRaw(type: .tv) {
            // 加固：Emby 剧集没有可解析的文件路径。
            if hardened, Self.isEmbyBacked(show) { continue }
            let pathLeaf = Self.lastPathComponent(show.fullPath ?? show.path)
            let isDump = MediaLibraryEntryFactory.isDumpOrInboxFolderName(show.title)
                || MediaLibraryEntryFactory.isDumpOrInboxFolderName(pathLeaf)
            if !isDump { continue }

            let episodes = try await dedupedEpisodes(showId: show.id)
            if episodes.isEmpty {
                try await deleteMediaWithEpisodes(id: show.id)
                fixed += 1
                continue
            }

            var rehomedTo = Set<String>()
            for episode in hardened ? try await rawEpisodes(showId: show.id) : episodes {
                let raw = episode.path.hasPrefix("smb://") ? episode.path : (episode.fullPath ?? episode.path)
                let candidatePath = Self.logicalMediaPath(raw)
                if candidatePath.isEmpty { continue }

                let parsed = MediaLibraryEntryFactory.fromLocalPath(candidatePath)
                guard parsed.media.type == .tv, let parsedEpisode = parsed.episode else { continue }
                if MediaLibraryEntryFactory.isDumpOrInboxFolderName(parsed.media.title) { continue }
                if Self.isWeakSeasonTitle(parsed.media.title) { continue }

                if hardened, parsed.media.id == show.id {
                    rehomedTo.insert(show.id)
                    continue
                }

                let existingTarget = try await mediaRepository.findById(parsed.media.id)
                if !(hardened && existingTarget != nil) {
                    // 沿用原条目的 SMB / WebDAV 来源信息，保证来源作用域与合并判定一致。
                    let newShow = Media.fromStored(
                        id: parsed.media.id,
                        title: parsed.media.title,
                        year: parsed.media.year,
                        type: parsed.media.type.rawValue,
                        // 优先用解析出的剧集路径，否则退回分集所在目录。
                        path: parsed.media.path,
                        fullPath: parsed.media.fullPath ?? parsed.media.path,
                        posterPath: nil,
                        rating: nil,
                        details: show.detailsJson ?? parsed.media.detailsJson,
                        fileHash: nil,
                        dateAdded: "",
                        lastUpdated: "",
                        // Flutter 的 upsert 不会改写收藏标记。
                        isFavorite: existingTarget?.isFavorite ?? false
                    )
                    try await mediaRepository.upsertMedia(newShow)
                }
                try await episodeRepository.upsertEpisode(
                    Episode(
                        id: episode.id,
                        showId: parsed.media.id,
                        seasonNumber: parsedEpisode.seasonNumber,
                        episodeNumber: parsedEpisode.episodeNumber,
                        title: !episode.title.isEmpty ? episode.title : parsedEpisode.title,
                        path: episode.path,
                        fullPath: episode.fullPath ?? parsedEpisode.fullPath,
                        dateAdded: episode.dateAdded
                    )
                )
                rehomedTo.insert(parsed.media.id)
                fixed += 1
            }

            if !rehomedTo.contains(show.id) {
                let remaining = try await dedupedEpisodes(showId: show.id)
                if remaining.isEmpty {
                    try await deleteMediaWithEpisodes(id: show.id)
                }
            }
        }

        if fixed > 0 {
            try await mediaRepository.consolidateAllTvShows(episodeRepository: episodeRepository)
        }
        return fixed
    }

    // MARK: - 仓库层补充（对齐 Flutter `MediaRepository` / `EpisodeRepository`）

    /// 对应 Flutter `browse(type:, deduplicateShows: false)`：全部原始行，按标题（小写）升序。
    private func browseRaw(type: MediaType? = nil) async throws -> [Media] {
        var items = try await mediaRepository.fetchAllMedia()
        if let type {
            items = items.filter { $0.type == type }
        }
        return items.sorted { lhs, rhs in
            let l = lhs.title.lowercased()
            let r = rhs.title.lowercased()
            if l != r { return l.utf16.lexicographicallyPrecedes(r.utf16) }
            return lhs.id < rhs.id
        }
    }

    /// 对应 Flutter `MediaRepository.deleteById`：先删分集再删条目。
    ///
    /// 从 Flutter 旧库迁移来的表里，`episodes.show_id` 的外键没有 `ON DELETE CASCADE`，
    /// 直接删条目会触发外键约束失败，所以必须显式先删分集。
    private func deleteMediaWithEpisodes(id: String) async throws {
        try await db.inTransaction { tx in
            try tx.execute("DELETE FROM episodes WHERE show_id = ?;", arguments: [.text(id)])
            try tx.execute("DELETE FROM media_fts WHERE id = ?;", arguments: [.text(id)])
            try tx.execute("DELETE FROM media WHERE id = ?;", arguments: [.text(id)])
        }
    }

    /// 对应 Flutter `EpisodeRepository.getRawByShow`：不合并重复季集号的全部分集行。
    private func rawEpisodes(showId: String) async throws -> [Episode] {
        let rows = try await db.query(
            """
            SELECT * FROM episodes
            WHERE show_id = ?
            ORDER BY season_number ASC, episode_number ASC, rowid ASC;
            """,
            arguments: [.text(showId)]
        )
        return rows.map(Self.mapEpisode)
    }

    /// 对应 Flutter `EpisodeRepository.getByShow`：同一季集号只保留质量最高的一行，按季、集升序。
    private func dedupedEpisodes(showId: String) async throws -> [Episode] {
        var order: [String] = []
        var unique: [String: Episode] = [:]
        for episode in try await rawEpisodes(showId: showId) {
            let key = "\(episode.seasonNumber):\(episode.episodeNumber)"
            if let current = unique[key] {
                if Self.episodeQuality(episode) > Self.episodeQuality(current) {
                    unique[key] = episode
                }
            } else {
                unique[key] = episode
                order.append(key)
            }
        }
        // 原始行已按季、集升序读取，首次出现的顺序就是排序后的顺序。
        return order.compactMap { unique[$0] }
    }

    private static func mapEpisode(_ row: SQLiteRow) -> Episode {
        Episode(
            id: row.string("id"),
            showId: row.string("show_id"),
            seasonNumber: row.int("season_number"),
            episodeNumber: row.int("episode_number"),
            title: row.string("title"),
            path: row.string("path"),
            fullPath: row.optionalString("full_path"),
            dateAdded: row.string("date_added")
        )
    }

    /// Flutter `EpisodeRepository._videoExtensions`（比入库用的扩展名集合更窄，保持原样）。
    private static let episodeQualityVideoExtensions: Set<String> = [
        ".mp4", ".mkv", ".avi", ".mov", ".m4v", ".wmv", ".flv", ".webm", ".ts", ".m2ts",
    ]

    /// 旧版本产生重复行时，优先保留真实可播放的文件，而不是过期的生成行或 macOS AppleDouble 伴生文件。
    static func episodeQuality(_ episode: Episode) -> Int {
        let path = episode.path
        let full = episode.fullPath ?? ""
        let source = !full.isEmpty ? full : path
        let name = PathUtil.basename(source)
        if name.hasPrefix("._") || name.hasPrefix(".") { return -100 }
        // 早期默认分集注入留下的合成 id。
        if path.hasPrefix("tv:") || full.hasPrefix("tv:") { return -50 }

        var score = 0
        if episodeQualityVideoExtensions.contains(PathUtil.extension(source).lowercased()) {
            score += 20
        }
        if path.hasPrefix("smb://") || path.hasPrefix("/") { score += 5 }
        if !full.isEmpty { score += 2 }
        return score
    }

    // MARK: - 判定规则（对齐 Flutter 私有静态方法）

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // 模式都是编译期常量，写错属于编程错误。
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// 只剩季标记或集标记的标题。
    private static let bareSeasonOrEpisodeTitlePattern = regex(
        #"^(?:s[0-9]{1,2}(?:e[0-9]{1,2})?|season\s*[0-9]+|第[一二三四五六七八九十百0-9]+季)$"#
    )
    /// "Game Of Thrones S05" 这类来自发布名季目录的残留。
    private static let leftoverSeasonTitlePattern = regex(
        #"(?:^|[\s._\-])(?:s[0-9]{1,2}|season\s*[0-9]+|第[一二三四五六七八九十百0-9]+季)$"#
    )
    /// 季包目录或被旧解析器当成剧集根目录的单集容器：`S01.第一季`、`S01E10`、`Season 1`、`第一季`。
    private static let seasonFolderNamePattern = regex(
        #"^(?:s[0-9]{1,2}e[0-9]{1,2}|s[0-9]{1,2}(?:[.\-_\s].*)?|season\s*[0-9]+|第[一二三四五六七八九十百0-9]+季)$"#
    )
    /// 发布名风格的季目录：`Game.Of.Thrones.S05.1080p.Bluray…`。
    private static let releaseStyleSeasonFolderPattern = regex(
        #"[\s._\-]s[0-9]{1,2}(?!\s*e\s*[0-9])[\s._\-].*(?:"#
            + #"[0-9]{3,4}p|4k|uhd|bluray|blu-ray|web-?dl|webrip|hdtv|remux|"#
            + #"x26[45]|h\.?26[45]|hevc|dts|ac3|10bit"#
            + ")"
    )

    static func isWeakSeasonTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        if MediaLibraryEntryFactory.isDumpOrInboxFolderName(t) { return true }
        if matches(bareSeasonOrEpisodeTitlePattern, t) { return true }
        return matches(leftoverSeasonTitlePattern, t)
    }

    static func looksLikeSeasonFullPath(_ path: String) -> Bool {
        let name = lastPathComponent(path)
        if matches(seasonFolderNamePattern, name) { return true }
        return matches(releaseStyleSeasonFolderPattern, name)
    }

    /// 两个剧名在剧集合并判定里是否算同一个标题（忽略大小写、空白与标点）。
    private static func isSameShowTitle(_ lhs: String, _ rhs: String) -> Bool {
        let normalized = LibraryConsolidation.normalizedShowTitle(lhs)
        return !normalized.isEmpty && normalized == LibraryConsolidation.normalizedShowTitle(rhs)
    }

    /// 两个目录路径是否指向同一处。SMB / WebDAV 入库时存的剧集目录没有前导斜杠
    ///（`wd/电视剧/绝命毒师`），从分集路径重新解析出来的有（`/wd/电视剧/绝命毒师`）。
    private static func isSameDirectory(_ lhs: String?, _ rhs: String?) -> Bool {
        func parts(_ path: String?) -> [Substring] {
            (path ?? "").split(separator: "/", omittingEmptySubsequences: true)
        }
        return parts(lhs) == parts(rhs)
    }

    private static func lastPathComponent(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
    }

    /// 把本地 / smb / webdav 路径规整成本地工厂能解析标题的斜杠路径。
    static func logicalMediaPath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { return "" }
        if path.hasPrefix("smb://") {
            let withoutScheme = String(path.dropFirst("smb://".count))
            if let slash = withoutScheme.firstIndex(of: "/") {
                path = String(withoutScheme[slash...])
            } else {
                path = withoutScheme
            }
        } else if path.hasPrefix("webdav://") || path.hasPrefix("https://") {
            if let components = URLComponents(string: path) {
                path = components.percentEncodedPath
            }
        }
        if !path.hasPrefix("/") { path = "/" + path }
        return path
    }

    /// 清掉属于错误匹配的 tmdbId / 简介 / 背景图等字段，保留播放用的 `source` 以及其它非 TMDB 字段。
    static func detailsWithoutTmdb(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return raw }
        guard let data = raw.data(using: .utf8),
              var map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return raw
        }
        for key in ["tmdbId", "overview", "backdrop_path", "release_date", "genres"] {
            map.removeValue(forKey: key)
        }
        guard let encoded = try? JSONSerialization.data(
            withJSONObject: map,
            options: [.withoutEscapingSlashes, .sortedKeys]
        ) else {
            return raw
        }
        return String(data: encoded, encoding: .utf8) ?? raw
    }

    /// Emby / Jellyfin 来源的剧集：条目与分集都来自服务端接口的结构化数据，不是文件路径。
    private static func isEmbyBacked(_ media: Media) -> Bool {
        media.id.hasPrefix("emby|") || LibraryConsolidation.sourceScope(media).hasPrefix("emby|")
    }

    private static func isEmbyEpisode(_ episode: Episode) -> Bool {
        episode.id.hasPrefix("emby-ep|")
    }
}
