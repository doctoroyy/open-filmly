import Foundation

// MARK: - 选项与进度

/// 一轮元数据补全的进度（每处理完一批回调一次，结束时再回调一次）。
public struct MetadataEnrichProgress: Sendable, Equatable {
    /// 已经处理（真正请求过 TMDB）的条目数。
    public let processed: Int
    /// 这一轮收到的条目总数（含会被退避跳过的）。
    public let total: Int
    public let updated: Int
    public let failed: Int
    public let skipped: Int

    public init(processed: Int, total: Int, updated: Int, failed: Int, skipped: Int) {
        self.processed = processed
        self.total = total
        self.updated = updated
        self.failed = failed
        self.skipped = skipped
    }
}

public struct MetadataEnrichOptions: Sendable {
    /// 「匹配失败」记忆；为 `nil` 时既不跳过也不记录。
    public var memory: MetadataMatchMemory?
    public var retryPolicy: MetadataMatchRetryPolicy
    /// 与库内整理共用的写锁：只在落库时短暂持有，联网期间不占用。
    public var mutationLock: LibraryMutationLock?
    /// 每处理多少个条目回调一次 `onBatch`。
    public var batchSize: Int
    public var onBatch: (@Sendable (MetadataEnrichProgress) async -> Void)?
    /// 相邻两个条目之间的间隔，避开 TMDB 频控与 iOS 套接字抖动。
    public var throttleNanoseconds: UInt64
    /// 连续这么多个条目都因为网络 / 服务端错误失败，就认为当前连不上 TMDB，提前结束这一轮。
    public var maxConsecutiveTransientFailures: Int

    public init(
        memory: MetadataMatchMemory? = nil,
        retryPolicy: MetadataMatchRetryPolicy = .respectBackoff,
        mutationLock: LibraryMutationLock? = nil,
        batchSize: Int = 10,
        onBatch: (@Sendable (MetadataEnrichProgress) async -> Void)? = nil,
        throttleNanoseconds: UInt64 = 80_000_000,
        maxConsecutiveTransientFailures: Int = 5
    ) {
        self.memory = memory
        self.retryPolicy = retryPolicy
        self.mutationLock = mutationLock
        self.batchSize = batchSize
        self.onBatch = onBatch
        self.throttleNanoseconds = throttleNanoseconds
        self.maxConsecutiveTransientFailures = maxConsecutiveTransientFailures
    }
}

// MARK: - 带失败记忆的补全

public extension LibraryMetadataSyncService {
    /// 条目 + 当前 TMDB 配置的指纹（见 `MetadataMatchMemory.fingerprint`）。
    func matchFingerprint(for media: Media, apiKey: String) -> String {
        MetadataMatchMemory.fingerprint(
            media: media,
            apiKey: apiKey,
            apiBaseUrl: tmdb.baseUri.absoluteString,
            imageBaseUrl: tmdb.imageBaseUrl
        )
    }

    /// 从 [mediaIds] 里挑出现在该去匹配的条目；还在退避期内的计入 `skipped`。不联网。
    func mediaIdsDueForMatching(
        _ mediaIds: [String],
        apiKey: String,
        memory: MetadataMatchMemory?,
        retryPolicy: MetadataMatchRetryPolicy
    ) async throws -> (due: [String], skipped: Int) {
        guard let memory, retryPolicy == .respectBackoff else { return (mediaIds, 0) }
        let remembered = try await memory.loadAll()
        if remembered.isEmpty { return (mediaIds, 0) }
        let byId = Dictionary(
            try await mediaRepository.fetchAllMedia().map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var due: [String] = []
        var skipped = 0
        for id in mediaIds {
            guard let media = byId[id] else {
                due.append(id)
                continue
            }
            if memory.isDue(remembered[id], fingerprint: matchFingerprint(for: media, apiKey: apiKey)) {
                due.append(id)
            } else {
                skipped += 1
            }
        }
        return (due, skipped)
    }

    /// 为指定条目逐个补全 TMDB 元数据（对齐 Flutter `enrichByIds`，另加失败记忆、分批回调与提前终止）。
    ///
    /// - 「搜不到」会记进 [options.memory]，自动刷新时按退避间隔重试；网络错误、限流、Key 无效不记。
    /// - 抛出的只有取消（`CancellationError`）和数据库错误；TMDB 侧的问题都反映在返回值里。
    func enrich(
        mediaIds: [String],
        apiKey: String,
        llmClient: LlmClient? = nil,
        aiEntitled: Bool = true,
        options: MetadataEnrichOptions
    ) async throws -> LibraryMetadataSyncResult {
        var seen = Set<String>()
        let ids = mediaIds.filter { seen.insert($0).inserted }

        let memory = options.memory
        var remembered: [String: MetadataMatchAttempt] = [:]
        if let memory {
            // 记忆只是优化：读写失败时退化成「没有记忆」，不影响补全本身。
            _ = try? await memory.pruneOrphans()
            remembered = (try? await memory.loadAll()) ?? [:]
        }

        var updated = 0
        var failed = 0
        var skipped = 0
        var processed = 0
        var reportedProcessed = 0
        var consecutiveTransient = 0
        var abortReason: String?
        var didRequest = false

        func progress() -> MetadataEnrichProgress {
            MetadataEnrichProgress(
                processed: processed, total: ids.count, updated: updated, failed: failed, skipped: skipped
            )
        }

        itemLoop: for (index, id) in ids.enumerated() {
            try Task.checkCancellation()
            guard let media = try await mediaRepository.findById(id) else {
                failed += 1
                continue
            }

            let fingerprint = matchFingerprint(for: media, apiKey: apiKey)
            if let memory, options.retryPolicy == .respectBackoff,
               !memory.isDue(remembered[id], fingerprint: fingerprint) {
                skipped += 1
                continue
            }

            if didRequest, options.throttleNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: options.throttleNanoseconds)
                try Task.checkCancellation()
            }
            didRequest = true

            // 第一步：已解锁且配置了模型时，先让 AI 识别更准确的搜索片名。
            var aiTitle: String?
            var aiYear: String?
            if aiEntitled, let llmClient,
               let recognition = await Self.recognizeName(
                   filename: media.title,
                   filePath: media.fullPath ?? media.path,
                   llmClient: llmClient
               ),
               recognition.confidence > 0.6 {
                aiTitle = recognition.cleanTitle
                aiYear = recognition.year
            }

            // 第二步：搜索 TMDB（有 AI 片名就先用它，搜不到再回退到原始标题）。
            let outcome = await matchOutcome(media: media, apiKey: apiKey, searchTitle: aiTitle, searchYear: aiYear)
            // 取消会让进行中的请求以网络错误结束，不能把它当成任何一种匹配结果。
            try Task.checkCancellation()

            switch outcome {
            case .matched(let payload):
                consecutiveTransient = 0
                let written = try await withMutationLock(options.mutationLock) {
                    try await self.apply(payload, toMediaId: id)
                }
                guard let written else {
                    // 联网期间这一行被整理步骤删掉 / 合并掉了。
                    failed += 1
                    break
                }
                updated += 1
                if let memory {
                    if (written.posterPath ?? "").isEmpty {
                        // 匹配上了但 TMDB 没有海报：条目仍然「缺海报」，同样按退避重试，免得每次启动都重抓。
                        _ = try? await memory.recordFailure(
                            mediaId: id,
                            fingerprint: matchFingerprint(for: written, apiKey: apiKey)
                        )
                    } else if remembered[id] != nil {
                        try? await memory.clear(mediaId: id)
                    }
                }
                // 抓取后顺序预热磁盘缓存，避免 iOS 上一次性打开几十个并发连接。
                if let poster = payload.posterPath, let url = URL(string: poster) {
                    await posterPrefetcher(url)
                }

            case .noMatch:
                consecutiveTransient = 0
                failed += 1
                _ = try? await memory?.recordFailure(mediaId: id, fingerprint: fingerprint)

            case .transient(let message):
                // 单次 TMDB / 网络抖动不中断整轮，也不记成「匹配失败」。
                failed += 1
                consecutiveTransient += 1
                if consecutiveTransient >= max(1, options.maxConsecutiveTransientFailures) {
                    abortReason = message
                    failed += ids.count - index - 1
                    processed += 1
                    break itemLoop
                }

            case .invalidKey(let message):
                abortReason = message
                failed += ids.count - index
                processed += 1
                break itemLoop
            }

            processed += 1
            if let onBatch = options.onBatch, processed - reportedProcessed >= max(1, options.batchSize) {
                reportedProcessed = processed
                await onBatch(progress())
            }
        }

        // 元数据就绪后，把扫描期被拆散、但共享同一 TMDB id 的各季重新合并。
        try Task.checkCancellation()
        try await withMutationLock(options.mutationLock) {
            _ = try await self.mediaRepository.consolidateAllTvShows(episodeRepository: self.episodeRepository)
        }

        if let onBatch = options.onBatch, processed != reportedProcessed || processed == 0 {
            await onBatch(progress())
        }

        return LibraryMetadataSyncResult(
            requestedItems: ids.count,
            updatedItems: updated,
            failedItems: failed,
            skippedItems: skipped,
            abortReason: abortReason
        )
    }
}

// MARK: - 内部

private func withMutationLock<T: Sendable>(
    _ lock: LibraryMutationLock?,
    _ body: @Sendable () async throws -> T
) async rethrows -> T {
    if let lock {
        return try await lock.withLock(body)
    }
    return try await body()
}

extension LibraryMetadataSyncService {
    enum MatchOutcome: Sendable {
        case matched(TmdbMetadataPayload)
        /// TMDB 正常应答，但所有候选片名都搜不到。
        case noMatch
        /// 网络错误、超时、限流、服务端错误：这次没能问出结果。
        case transient(String)
        /// API Key 缺失或无效：继续请求没有意义。
        case invalidKey(String)
    }

    /// 把 TMDB 详情写回条目。落库前重新读一次这一行：联网期间它可能已被整理步骤改写或删除。
    /// 写回时保留条目原有的播放来源 `source`、路径、收藏标记与入库时间。
    func apply(_ payload: TmdbMetadataPayload, toMediaId id: String) async throws -> Media? {
        guard let current = try await mediaRepository.findById(id) else { return nil }
        let next = Media.fromStored(
            id: current.id,
            title: payload.title,
            year: payload.year.isEmpty ? current.year : payload.year,
            type: payload.type.rawValue,
            path: current.path,
            fullPath: current.fullPath,
            posterPath: payload.posterPath ?? current.posterPath,
            rating: payload.rating ?? current.rating,
            details: LibraryConsolidation.preservingSource(from: current.detailsJson, into: payload.detailsJson),
            fileHash: current.fileHash,
            dateAdded: current.dateAdded,
            lastUpdated: "",
            isFavorite: current.isFavorite
        )
        try await mediaRepository.upsertMedia(next)
        return next
    }

    /// 对齐 Flutter `TmdbMetadataService.fetchMetadata`：按类型与候选片名逐一搜索，取首个命中再拉详情；
    /// 同时区分「确实搜不到」与「这次没问成」。
    func matchOutcome(
        media: Media,
        apiKey: String,
        searchTitle: String?,
        searchYear: String?
    ) async -> MatchOutcome {
        let searchTypes: [MediaType]
        switch media.type {
        case .movie: searchTypes = [.movie]
        case .tv: searchTypes = [.tv]
        case .unknown: searchTypes = [.movie, .tv]
        }

        var searchTitles: [String] = []
        for title in [searchTitle, media.title] {
            let normalized = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized.isEmpty { continue }
            if !searchTitles.contains(where: { $0.lowercased() == normalized.lowercased() }) {
                searchTitles.append(normalized)
            }
        }

        let year = searchYear ?? media.year
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        // 0. 优先检索本地离线 SQLite 元数据库（0 费用、毫秒级、断网可用）。
        if let offlineCatalog {
            for type in searchTypes {
                for title in searchTitles {
                    if let hits = try? await offlineCatalog.search(
                        query: title,
                        type: type,
                        year: year.isEmpty ? nil : year,
                        imageBaseUrl: tmdb.imageBaseUrl,
                        limit: 1
                    ), let first = hits.first,
                       let payload = try? await offlineCatalog.fetchDetails(
                           tmdbId: first.id,
                           type: first.type,
                           imageBaseUrl: tmdb.imageBaseUrl
                       ) {
                        return .matched(payload)
                    }
                }
            }
        }

        // 1. 未配置 TMDB Key 时，自动降级到免 Key 免费公开源（电影走 iTunes CN，剧集走 TVMaze）。
        if trimmedKey.isEmpty, let freeFallbackProvider {
            for type in searchTypes {
                for title in searchTitles {
                    if let payload = await freeFallbackProvider.lookup(
                        title: title,
                        type: type,
                        year: year.isEmpty ? nil : year
                    ) {
                        return .matched(payload)
                    }
                }
            }
            return .noMatch
        }

        var transientMessage: String?

        /// 返回 `.invalidKey` 表示应立即终止；否则记录瞬时错误（如果是）并继续下一个候选。
        func classify(_ error: Error, notFoundIsDefinitive: Bool) -> MatchOutcome? {
            guard let tmdbError = error as? TmdbCreditsFetchException else {
                transientMessage = error.localizedDescription
                return nil
            }
            switch tmdbError.kind {
            case .invalidApiKey, .missingApiKey:
                return .invalidKey(tmdbError.message)
            case .timeout, .network:
                transientMessage = tmdbError.message
            case .httpError:
                // 400 / 422 是这一条查询本身不被接受（例如年份非法），重试也一样；
                // 详情接口的 404 表示搜索结果里的 id 已经不存在。这些都按「没结果」处理。
                let definitive: Set<Int> = notFoundIsDefinitive ? [400, 404, 422] : [400, 422]
                if let code = tmdbError.statusCode, definitive.contains(code) { return nil }
                transientMessage = tmdbError.message
            }
            return nil
        }

        for type in searchTypes {
            for title in searchTitles {
                // 含非 ASCII（多为中文）先搜 zh-CN；纯 ASCII（多为英文）先搜 en-US 再搜 zh-CN。
                let hasNonAscii = title.unicodeScalars.contains { $0.value > 127 }
                let languages = hasNonAscii ? ["zh-CN"] : ["en-US", "zh-CN"]
                var hit: TmdbSearchResult?
                for language in languages {
                    do {
                        let results = try await tmdb.search(
                            query: title,
                            type: type,
                            year: year.isEmpty ? nil : year,
                            language: language,
                            apiKey: trimmedKey
                        )
                        if let first = results.first {
                            hit = first
                            break
                        }
                    } catch {
                        if let fatal = classify(error, notFoundIsDefinitive: false) { return fatal }
                    }
                }
                guard let hit else { continue }
                do {
                    let payload = try await tmdb.fetchDetails(tmdbId: hit.id, type: type, apiKey: trimmedKey)
                    // 在线命中后自动回写到本地离线目录，越用越全。
                    if let offlineCatalog {
                        let parsedDetails = LibraryConsolidation.jsonObject(payload.detailsJson)
                        let overview = parsedDetails?["overview"] as? String ?? ""
                        let backdrop = parsedDetails?["backdropPath"] as? String
                        let genres = parsedDetails?["genres"] as? [String] ?? []
                        try? await offlineCatalog.upsert(
                            OfflineCatalogEntry(
                                tmdbId: hit.id,
                                mediaType: payload.type,
                                title: payload.title,
                                originalTitle: title,
                                year: payload.year,
                                overview: overview,
                                posterPath: payload.posterPath,
                                backdropPath: backdrop,
                                rating: payload.rating,
                                genres: genres
                            )
                        )
                    }
                    return .matched(payload)
                } catch {
                    if let fatal = classify(error, notFoundIsDefinitive: true) { return fatal }
                }
            }
        }
        if let transientMessage { return .transient(transientMessage) }
        return .noMatch
    }
}
