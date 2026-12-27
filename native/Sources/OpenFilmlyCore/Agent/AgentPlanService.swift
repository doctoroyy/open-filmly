import Foundation

/// TMDB 元数据重新匹配时的明确候选。
public struct AgentMetadataMatchCandidate: Hashable, Sendable {
    public let tmdbId: Int
    public let type: MediaType
    public let title: String
    public let year: String
    public let confidence: String

    public init(tmdbId: Int, type: MediaType, title: String, year: String, confidence: String) {
        self.tmdbId = tmdbId
        self.type = type
        self.title = title
        self.year = year
        self.confidence = confidence
    }

    /// 只接受「标题完全一致且唯一」或「标题 + 年份一致且唯一」的候选，模糊候选一律不进入计划。
    /// 对应 Flutter `_selectAgentMetadataCandidate`。
    public static func select(
        for media: Media,
        query: String,
        from results: [TmdbSearchResult]
    ) -> AgentMetadataMatchCandidate? {
        let normalizedQuery = normalizeTitle(query)
        guard !normalizedQuery.isEmpty else { return nil }
        let exact = results.filter { normalizeTitle($0.title) == normalizedQuery }
        guard !exact.isEmpty else { return nil }

        var selected: TmdbSearchResult?
        var confidence = "标题唯一匹配"
        if exact.count == 1 {
            selected = exact[0]
        } else {
            let sourceYear = media.year.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sourceYear.isEmpty {
                let sameYear = exact.filter { $0.releaseDate.hasPrefix(sourceYear) }
                if sameYear.count == 1 {
                    selected = sameYear[0]
                    confidence = "标题和年份一致"
                }
            }
        }
        guard let selected else { return nil }
        return AgentMetadataMatchCandidate(
            tmdbId: selected.id,
            type: selected.type,
            title: selected.title,
            year: selected.releaseDate.count >= 4 ? String(selected.releaseDate.prefix(4)) : "",
            confidence: confidence
        )
    }

    private static let titleNoise = AgentRegex.make(#"[\s\-_.:：·/\\()（）\[\]【】]"#)

    static func normalizeTitle(_ value: String) -> String {
        AgentRegex.replacing(
            titleNoise,
            in: value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }
}

public typealias AgentSubtitleGenerator = @Sendable (Media) async throws -> [String]
public typealias AgentMetadataCandidateFinder = @Sendable (Media, String) async -> AgentMetadataMatchCandidate?
public typealias AgentMetadataMatcher = @Sendable (String, Int, MediaType) async throws -> Bool

/// 执行一组刻意精简、安全的本地媒体库自动化（移植自 Flutter `MediaAgentService`）。
/// 每个操作都先落库为预览计划，必须经过显式确认才会执行；破坏性的文件操作不在本服务范围内。
public final class AgentPlanService: Sendable {
    public static let longUnwatchedDays = 90
    public static let intelligenceRepairBatchLimit = 50
    public static let metadataRematchBatchLimit = 10

    public let mediaRepository: MediaRepository
    public let progressRepository: PlaybackProgressRepository
    public let runs: AgentPlanRunRepository
    public let intelligenceStore: IntelligenceStore
    private let subtitleGenerator: AgentSubtitleGenerator?
    private let metadataCandidateFinder: AgentMetadataCandidateFinder?
    private let metadataMatcher: AgentMetadataMatcher?
    private let subtitleTargetLanguage: String

    public init(
        mediaRepository: MediaRepository,
        progressRepository: PlaybackProgressRepository,
        runs: AgentPlanRunRepository,
        intelligenceStore: IntelligenceStore,
        subtitleGenerator: AgentSubtitleGenerator? = nil,
        metadataCandidateFinder: AgentMetadataCandidateFinder? = nil,
        metadataMatcher: AgentMetadataMatcher? = nil,
        subtitleTargetLanguage: String = "zh-CN"
    ) {
        self.mediaRepository = mediaRepository
        self.progressRepository = progressRepository
        self.runs = runs
        self.intelligenceStore = intelligenceStore
        self.subtitleGenerator = subtitleGenerator
        self.metadataCandidateFinder = metadataCandidateFinder
        self.metadataMatcher = metadataMatcher
        let language = subtitleTargetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subtitleTargetLanguage = language.isEmpty ? "zh-CN" : language
    }

    // MARK: 规划

    public func plan(
        _ operation: AgentPlanOperation,
        query: String = "",
        collectionName: String? = nil,
        selectedIds: [String]? = nil
    ) async throws -> AgentPlan {
        let media = try await mediaRepository.fetchAllMedia()
        var metadataMatches: [[String: Any]] = []
        var namingProposals: [[String: Any]] = []
        let candidates: [Media]

        switch operation {
        case .batchSubtitles:
            candidates = subtitleCandidates(media, query: query)
        case .findDuplicates:
            candidates = duplicateCandidates(media)
        case .inspectLowQuality:
            candidates = media.filter(Self.isLowQuality)
        case .smartCollection, .customFilter:
            if let selectedIds {
                guard (1...50).contains(selectedIds.count), Set(selectedIds).count == selectedIds.count else {
                    throw AgentPlanError("请选择 1 至 50 部不重复的影片")
                }
                let byId = Dictionary(media.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                candidates = try selectedIds.map { id in
                    guard let item = byId[id] else { throw AgentPlanError("影片已失效，请重新选片") }
                    return item
                }
            } else {
                candidates = try await collectionCandidates(media, query: query)
            }
        case .rematchMetadata:
            candidates = try await metadataRematchCandidates(media, query: query, matches: &metadataMatches)
        case .rebuildIntelligenceIndex:
            candidates = await intelligenceRepairCandidates(media, query: query)
        case .listUnwatched:
            candidates = try await unwatchedCandidates(media)
        case .libraryReport:
            candidates = media
        case .namingDryRun:
            candidates = namingCandidates(media, query: query, proposalsOut: &namingProposals)
        }

        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = collectionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = !trimmedName.isEmpty ? trimmedName : (trimmedQuery.isEmpty ? "智能合集" : trimmedQuery)
        let createdAt = Date()
        let planId = "\(Int64(createdAt.timeIntervalSince1970 * 1_000_000))-\(operation.rawValue)"

        var metadataByMediaId: [String: [String: Any]] = [:]
        for match in metadataMatches {
            metadataByMediaId[(match["mediaId"] as? String) ?? ""] = match
        }
        var namingByMediaId: [String: [String: Any]] = [:]
        for proposal in namingProposals {
            namingByMediaId[(proposal["mediaId"] as? String) ?? ""] = proposal
        }

        let preview = candidates.prefix(50).map { item -> AgentPlanPreviewItem in
            let detail: String
            switch operation {
            case .rematchMetadata:
                detail = Self.metadataPreviewDetail(item, metadataByMediaId[item.id])
            case .namingDryRun:
                detail = Self.namingPreviewDetail(namingByMediaId[item.id])
            default:
                detail = Self.previewDetail(operation, item)
            }
            return AgentPlanPreviewItem(title: item.title, detail: detail, mediaId: item.id)
        }

        var parameters: [String: Any] = [
            "mediaIds": candidates.map(\.id),
            "excludedMediaIds": [String](),
            "snapshotCreatedAt": FilmlyDateCoding.string(from: createdAt),
            "snapshotCount": candidates.count,
        ]
        switch operation {
        case .smartCollection:
            parameters["query"] = trimmedQuery
            parameters["name"] = name
        case .batchSubtitles:
            parameters["query"] = trimmedQuery
            parameters["targetLanguage"] = subtitleTargetLanguage
        case .rematchMetadata:
            parameters["metadataMatches"] = metadataMatches
        case .namingDryRun:
            parameters["query"] = trimmedQuery
            parameters["writeEnabled"] = false
            parameters["namingProposals"] = namingProposals
        default:
            break
        }

        let plan = AgentPlan(
            id: planId,
            operation: operation,
            title: operation.label,
            description: description(operation, count: candidates.count, query: query, collectionName: name),
            preview: Array(preview),
            parameters: AnyCodableValue.wrappingObject(parameters),
            createdAt: createdAt
        )
        try await runs.create(plan)
        return plan
    }

    /// 在确认前把某一预览行从计划中移除。
    public func excludeFromPlan(_ planId: String, mediaId: String) async throws -> AgentPlanRun {
        guard let run = try await runs.getById(planId) else { throw AgentPlanError("找不到 Agent 计划") }
        guard run.status == .planned else { throw AgentPlanError("只有计划中的条目可以排除") }
        guard run.operation.supportsPreviewExclusion else { throw AgentPlanError("这个计划不支持逐条排除") }
        let target = mediaId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw AgentPlanError("缺少要排除的媒体 ID") }

        let remainingIds = (run.plan.parameters["mediaIds"]?.stringListValue ?? []).filter { $0 != target }
        var excluded = run.plan.parameters["excludedMediaIds"]?.stringListValue ?? []
        if !excluded.contains(target) { excluded.append(target) }
        let preview = run.plan.preview.filter { $0.mediaId != target }

        var parameters = run.plan.parameters
        parameters["mediaIds"] = .array(remainingIds.map(AnyCodableValue.string))
        parameters["excludedMediaIds"] = .array(excluded.map(AnyCodableValue.string))
        parameters["snapshotCount"] = .int(remainingIds.count)

        if run.operation == .namingDryRun {
            let proposals = (run.plan.parameters["namingProposals"]?.objectListValue ?? [])
                .filter { $0["mediaId"]?.stringValue != target }
            parameters["namingProposals"] = .array(proposals.map(AnyCodableValue.object))
        }
        if run.operation == .rematchMetadata {
            let matches = (run.plan.parameters["metadataMatches"]?.objectListValue ?? [])
                .filter { $0["mediaId"]?.stringValue != target }
            parameters["metadataMatches"] = .array(matches.map(AnyCodableValue.object))
        }

        let updated = AgentPlan(
            id: run.plan.id,
            operation: run.plan.operation,
            title: run.plan.title,
            description: description(
                run.plan.operation,
                count: remainingIds.count,
                query: run.plan.parameters["query"]?.stringValue ?? "",
                collectionName: run.plan.parameters["name"]?.stringValue ?? "智能合集"
            ),
            preview: preview,
            parameters: parameters,
            createdAt: run.plan.createdAt
        )
        try await runs.replacePlan(updated)
        return try await requireRun(planId)
    }

    public func confirm(_ planId: String) async throws -> AgentPlanRun {
        guard let run = try await runs.getById(planId) else { throw AgentPlanError("找不到 Agent 计划") }
        guard run.status == .planned else {
            throw AgentPlanError("这个计划当前不能确认：\(run.status.rawValue)")
        }
        if run.operation == .namingDryRun {
            let refreshed = try await reobserveNamingPlan(run)
            if refreshed.preview.isEmpty {
                throw AgentPlanError("复核后没有仍然有效的命名建议；源文件可能已改名或移走，请重新生成计划")
            }
            try await runs.replacePlan(refreshed)
        }
        try await runs.setStatus(planId, .confirmed)
        return try await requireRun(planId)
    }

    public func cancel(_ planId: String) async throws -> AgentPlanRun {
        guard let run = try await runs.getById(planId) else { throw AgentPlanError("找不到 Agent 计划") }
        guard run.status == .planned || run.status == .confirmed else {
            throw AgentPlanError("这个计划当前不能取消：\(run.status.rawValue)")
        }
        try await runs.setStatus(
            planId,
            .cancelled,
            result: [
                "outcome": .string("cancelled"),
                "summary": .string("计划已取消，未执行任何操作。"),
                "cancelledAt": .string(FilmlyDateCoding.string(from: Date())),
            ]
        )
        return try await requireRun(planId)
    }

    public func execute(_ planId: String) async throws -> AgentPlanRun {
        guard let run = try await runs.getById(planId) else { throw AgentPlanError("找不到 Agent 计划") }
        guard run.status == .confirmed else { throw AgentPlanError("必须先确认计划才能执行") }
        try await runs.setStatus(planId, .running)
        do {
            let result = AnyCodableValue.wrappingObject(try await performExecution(run))
            let status: AgentPlanRunStatus
            switch result["outcome"]?.stringValue {
            case "failed": status = .failed
            case "partial": status = .partial
            default: status = .succeeded
            }
            try await runs.setStatus(
                planId,
                status,
                result: result,
                error: status == .failed ? result["summary"]?.stringValue : nil
            )
        } catch {
            try await runs.setStatus(planId, .failed, error: Self.describe(error))
        }
        return try await requireRun(planId)
    }

    public func undo(_ runId: String) async throws -> AgentPlanRun {
        guard let run = try await runs.getById(runId) else { throw AgentPlanError("找不到 Agent 执行记录") }
        guard run.status == .succeeded || run.status == .partial else {
            throw AgentPlanError("只有成功执行的记录可以撤销")
        }
        guard run.operation.canUndo else {
            throw AgentPlanError("这个操作不能完整撤销，因此不会显示虚假的撤销状态")
        }
        guard let collectionId = run.result["collectionId"]?.stringValue, !collectionId.isEmpty else {
            throw AgentPlanError("找不到可撤销的合集记录")
        }
        try await intelligenceStore.smartCollections.delete(id: collectionId)
        let remaining = try await intelligenceStore.smartCollections.fetchAll()
        if remaining.contains(where: { $0.id == collectionId }) {
            throw AgentPlanError("撤销后验证失败：合集仍然存在")
        }
        try await runs.setStatus(runId, .undone)
        return try await requireRun(runId)
    }

    public func history(limit: Int = 50) async throws -> [AgentPlanRun] {
        try await runs.list(limit: limit)
    }

    public func recoverInterrupted() async throws {
        try await runs.recoverInterrupted()
    }

    private func requireRun(_ id: String) async throws -> AgentPlanRun {
        guard let run = try await runs.getById(id) else { throw AgentPlanError("找不到 Agent 计划") }
        return run
    }

    static func describe(_ error: Error) -> String {
        if let planError = error as? AgentPlanError { return planError.message }
        return error.localizedDescription
    }

    // MARK: 执行

    private func performExecution(_ run: AgentPlanRun) async throws -> [String: Any] {
        var seen: Set<String> = []
        let ids = (run.plan.parameters["mediaIds"]?.stringListValue ?? []).filter { seen.insert($0).inserted }
        let verifiedAt = FilmlyDateCoding.string(from: Date())

        switch run.operation {
        case .batchSubtitles:
            return try await executeBatchSubtitles(run, ids: ids, verifiedAt: verifiedAt)

        case .findDuplicates, .inspectLowQuality, .listUnwatched, .customFilter, .libraryReport:
            var existing: [String] = []
            var missing: [String] = []
            for id in ids {
                if try await mediaRepository.findById(id) == nil {
                    missing.append(Self.planTitle(run, id))
                } else {
                    existing.append(id)
                }
            }
            return [
                "outcome": missing.isEmpty ? "succeeded" : "partial",
                "summary": "重新验证 \(ids.count) 项，仍存在 \(existing.count) 项，已失效 \(missing.count) 项。本操作只生成报告。",
                "mediaIds": existing,
                "count": existing.count,
                "missingTitles": missing,
                "readOnly": true,
                "verified": true,
                "verifiedAt": verifiedAt,
            ]

        case .namingDryRun:
            return try await executeNamingDryRun(run, ids: ids, verifiedAt: verifiedAt)

        case .smartCollection:
            let name = run.plan.parameters["name"]?.stringValue ?? "智能合集"
            let query = run.plan.parameters["query"]?.stringValue ?? ""
            var existing: [String] = []
            var missing: [String] = []
            for id in ids {
                if try await mediaRepository.findById(id) == nil {
                    missing.append(Self.planTitle(run, id))
                } else {
                    existing.append(id)
                }
            }
            if existing.isEmpty {
                return [
                    "outcome": "failed",
                    "summary": "执行前复核后没有仍然存在的媒体，未创建合集。",
                    "planned": ids.count,
                    "missingTitles": missing,
                    "verified": false,
                    "verifiedAt": verifiedAt,
                ]
            }
            let collection = SmartCollection(
                name: name,
                description: "由 Filmly Agent 创建，共 \(existing.count) 项",
                query: query,
                mediaIds: existing
            )
            try await intelligenceStore.smartCollections.upsert(collection)
            let persisted = try await intelligenceStore.smartCollections.fetchAll().first { $0.id == collection.id }
            let verified = persisted.map { Set($0.mediaIds) == Set(existing) } ?? false
            return [
                "outcome": verified ? (missing.isEmpty ? "succeeded" : "partial") : "failed",
                "summary": verified
                    ? "已创建并验证“\(name)”，包含 \(existing.count) 项；执行前失效 \(missing.count) 项。"
                    : "合集写入后验证失败。",
                "collectionId": collection.id,
                "mediaIds": existing,
                "planned": ids.count,
                "missingTitles": missing,
                "verified": verified,
                "verifiedAt": verifiedAt,
            ]

        case .rematchMetadata:
            return try await executeMetadataRematch(run, ids: ids, verifiedAt: verifiedAt)

        case .rebuildIntelligenceIndex:
            return try await executeIndexRepair(run, ids: ids, verifiedAt: verifiedAt)
        }
    }

    private func executeBatchSubtitles(
        _ run: AgentPlanRun,
        ids: [String],
        verifiedAt: String
    ) async throws -> [String: Any] {
        guard let generator = subtitleGenerator else {
            throw AgentPlanError("本地 AI Worker 未配置，无法批量生成字幕")
        }
        var artifacts: [String] = []
        var errors: [[String: String]] = []
        var skipped: [[String: String]] = []
        var processed = 0, eligible = 0, alreadySatisfied = 0, unavailable = 0
        let fileManager = FileManager.default

        for id in ids {
            guard let media = try await mediaRepository.findById(id) else {
                unavailable += 1
                skipped.append(["title": Self.planTitle(run, id), "reason": "媒体记录已不存在"])
                continue
            }
            guard let path = AgentMediaPath.localPath(media), fileManager.fileExists(atPath: path) else {
                unavailable += 1
                skipped.append(["title": media.title, "reason": "本地文件当前不可访问"])
                continue
            }
            if !ExternalSubtitleFinder.findForLocalVideo(path).isEmpty {
                alreadySatisfied += 1
                skipped.append(["title": media.title, "reason": "已有可搜索的文本字幕旁车"])
                continue
            }

            eligible += 1
            do {
                let generated = try await generator(media)
                let verified = generated.filter {
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && fileManager.fileExists(atPath: $0)
                }
                if verified.isEmpty {
                    errors.append(["title": media.title, "reason": "生成器没有留下可验证的字幕文件"])
                    continue
                }
                artifacts.append(contentsOf: verified)
                processed += 1
            } catch {
                errors.append(["title": media.title, "reason": Self.describe(error)])
            }
        }

        let outcome = errors.isEmpty && unavailable == 0 && processed == eligible
            ? "succeeded"
            : (processed > 0 || alreadySatisfied > 0 ? "partial" : "failed")
        return [
            "outcome": outcome,
            "summary": "计划 \(ids.count) 项；生成 \(processed) 项，已有可搜索文本字幕 \(alreadySatisfied) 项，"
                + "不可用 \(unavailable) 项，失败 \(errors.count) 项；验证到 \(artifacts.count) 个字幕文件。",
            "planned": ids.count,
            "eligible": eligible,
            "processed": processed,
            "alreadySatisfied": alreadySatisfied,
            "unavailable": unavailable,
            "failed": errors.count,
            "errors": errors,
            "skipped": skipped,
            "artifacts": artifacts,
            "verifiedArtifactCount": artifacts.count,
            "verified": outcome == "succeeded",
            "verifiedAt": verifiedAt,
        ]
    }

    private func executeMetadataRematch(
        _ run: AgentPlanRun,
        ids: [String],
        verifiedAt: String
    ) async throws -> [String: Any] {
        guard let matcher = metadataMatcher else { throw AgentPlanError("TMDB 元数据匹配服务不可用") }
        let matches = run.plan.parameters["metadataMatches"]?.objectListValue ?? []
        var applied = 0, alreadyMatched = 0, stale = 0, unavailable = 0
        var errors: [[String: String]] = []
        var skipped: [[String: String]] = []

        for match in matches {
            let id = match["mediaId"]?.stringValue ?? ""
            let type = MediaType.fromRaw(match["type"]?.stringValue)
            guard let tmdbId = match["tmdbId"]?.intValue, !id.isEmpty, ids.contains(id) else {
                errors.append(["title": "无效候选", "reason": "计划中的 TMDB 候选不完整"])
                continue
            }
            guard let media = try await mediaRepository.findById(id) else {
                unavailable += 1
                skipped.append(["title": Self.planTitle(run, id), "reason": "媒体记录已不存在"])
                continue
            }
            if Self.matchesTmdb(media, tmdbId, type) {
                alreadyMatched += 1
                skipped.append(["title": media.title, "reason": "执行前复核时已匹配到该 TMDB 条目"])
                continue
            }
            let sourceTitle = match["sourceTitle"]?.stringValue ?? ""
            let sourceYear = match["sourceYear"]?.stringValue ?? ""
            if media.title != sourceTitle || media.year != sourceYear {
                stale += 1
                skipped.append(["title": media.title, "reason": "计划生成后元数据已经变化，未覆盖"])
                continue
            }

            do {
                guard try await matcher(id, tmdbId, type) else {
                    errors.append(["title": media.title, "reason": "TMDB 详情获取或写入失败"])
                    continue
                }
                guard try await verifyMetadataMatch(
                    mediaId: id,
                    tmdbId: tmdbId,
                    type: type,
                    candidateTitle: match["title"]?.stringValue ?? ""
                ) else {
                    errors.append(["title": media.title, "reason": "写入后未能验证 TMDB 身份"])
                    continue
                }
                applied += 1
            } catch {
                errors.append(["title": media.title, "reason": "元数据匹配执行失败"])
            }
        }

        let outcome = errors.isEmpty && unavailable == 0 && stale == 0 && applied + alreadyMatched == matches.count
            ? "succeeded"
            : (applied > 0 || alreadyMatched > 0 ? "partial" : "failed")
        return [
            "outcome": outcome,
            "summary": "计划 \(matches.count) 项；应用并验证 \(applied) 项，执行前已匹配 \(alreadyMatched) 项，"
                + "计划后变化 \(stale) 项，不可用 \(unavailable) 项，失败 \(errors.count) 项。",
            "planned": matches.count,
            "applied": applied,
            "alreadyMatched": alreadyMatched,
            "stale": stale,
            "unavailable": unavailable,
            "failed": errors.count,
            "errors": errors,
            "skipped": skipped,
            "verified": outcome == "succeeded",
            "verifiedAt": verifiedAt,
        ]
    }

    private func executeIndexRepair(
        _ run: AgentPlanRun,
        ids: [String],
        verifiedAt: String
    ) async throws -> [String: Any] {
        let indexer = LibraryIntelligenceIndexer(mediaRepository: mediaRepository, intelligenceStore: intelligenceStore)
        var repaired = 0, alreadyCurrent = 0, unavailable = 0
        var errors: [[String: String]] = []
        var skipped: [[String: String]] = []

        for id in ids {
            guard let media = try await mediaRepository.findById(id) else {
                unavailable += 1
                skipped.append(["title": Self.planTitle(run, id), "reason": "媒体记录已不存在"])
                continue
            }
            let before = await LibraryIntelligenceIndexer.assess(media, intelligenceStore: intelligenceStore)
            if before.state == .current {
                alreadyCurrent += 1
                skipped.append(["title": media.title, "reason": "执行前复核时索引已经完整"])
                continue
            }
            if before.state == .unsupported || before.state == .unavailable {
                unavailable += 1
                skipped.append(["title": media.title, "reason": before.reason])
                continue
            }
            do {
                try await indexer.indexMedia(media)
                let after = await LibraryIntelligenceIndexer.assess(media, intelligenceStore: intelligenceStore)
                if after.state != .current {
                    errors.append(["title": media.title, "reason": after.reason])
                    continue
                }
                repaired += 1
            } catch {
                errors.append(["title": media.title, "reason": "索引重建失败"])
            }
        }

        let outcome = errors.isEmpty && unavailable == 0 && repaired + alreadyCurrent == ids.count
            ? "succeeded"
            : (repaired > 0 || alreadyCurrent > 0 ? "partial" : "failed")
        return [
            "outcome": outcome,
            "summary": "计划 \(ids.count) 项；修复并验证 \(repaired) 项，执行前已恢复 \(alreadyCurrent) 项，"
                + "不可用 \(unavailable) 项，失败 \(errors.count) 项。",
            "planned": ids.count,
            "repaired": repaired,
            "alreadyCurrent": alreadyCurrent,
            "unavailable": unavailable,
            "failed": errors.count,
            "errors": errors,
            "skipped": skipped,
            "verified": outcome == "succeeded",
            "verifiedAt": verifiedAt,
        ]
    }

    private func executeNamingDryRun(
        _ run: AgentPlanRun,
        ids: [String],
        verifiedAt: String
    ) async throws -> [String: Any] {
        let proposals = run.plan.parameters["namingProposals"]?.objectListValue ?? []
        var byId: [String: [String: AnyCodableValue]] = [:]
        for proposal in proposals {
            let mediaId = proposal["mediaId"]?.stringValue ?? ""
            if !mediaId.isEmpty { byId[mediaId] = proposal }
        }
        var journal: [[String: Any]] = []
        var wouldRename = 0, stale = 0, missing = 0, blocked = 0

        for id in ids {
            guard let media = try await mediaRepository.findById(id) else {
                missing += 1
                journal.append([
                    "mediaId": id, "title": Self.planTitle(run, id), "status": "missing",
                    "action": "skip", "reason": "媒体记录已不存在",
                ])
                continue
            }
            let live = MediaNamingAdvisor.propose(media)
            let expected = byId[id]?["fingerprint"]?.stringValue ?? ""
            let actual = MediaNamingAdvisor.fingerprint(media, live)
            if !expected.isEmpty && expected != actual {
                stale += 1
                journal.append([
                    "mediaId": id, "title": media.title, "status": "stale", "action": "skip",
                    "reason": "指纹变化（路径/大小/修改时间）",
                    "currentName": live.currentName, "proposedName": live.proposedName,
                    "fingerprint": actual, "sidecars": live.sidecars,
                ])
                continue
            }
            if live.blocked || !live.needsRename {
                blocked += 1
                journal.append([
                    "mediaId": id, "title": media.title, "status": live.blocked ? "blocked" : "alreadyOk",
                    "action": "skip", "reason": live.evidence,
                    "currentName": live.currentName, "proposedName": live.proposedName,
                    "fingerprint": actual, "sidecars": live.sidecars,
                ])
                continue
            }
            wouldRename += 1
            journal.append([
                "mediaId": id, "title": media.title, "status": "wouldRename", "action": "stage",
                "reason": "dry-run 通过；写入仍禁用",
                "currentName": live.currentName, "proposedName": live.proposedName,
                "ruleId": live.ruleId, "confidence": live.confidence,
                "fingerprint": actual, "sidecars": live.sidecars, "collisionRisk": live.collisionRisk,
            ])
        }

        let excluded = run.plan.parameters["excludedMediaIds"]?.stringListValue ?? []
        let outcome: String
        if wouldRename == 0 && (stale > 0 || missing > 0) {
            outcome = "failed"
        } else if stale > 0 || missing > 0 || blocked > 0 {
            outcome = "partial"
        } else {
            outcome = "succeeded"
        }
        return [
            "outcome": outcome,
            "summary": "命名 dry-run 完成：将改名 \(wouldRename) 项，指纹失效 \(stale) 项，"
                + "已排除 \(excluded.count) 项，缺失 \(missing) 项，拦截 \(blocked) 项。未执行任何文件改名或移动。",
            "writeEnabled": false,
            "readOnly": true,
            "planned": ids.count,
            "wouldRename": wouldRename,
            "stale": stale,
            "missing": missing,
            "blocked": blocked,
            "excludedCount": excluded.count,
            "excludedMediaIds": excluded,
            "journal": journal,
            "verified": true,
            "verifiedAt": verifiedAt,
        ]
    }

    // MARK: 候选筛选

    private func unwatchedCandidates(_ media: [Media]) async throws -> [Media] {
        let progressByMedia = try await progressRepository.getAllProgress()
        let cutoff = Date().addingTimeInterval(-Double(Self.longUnwatchedDays) * 86_400)
        return media.filter { item in
            let progress = progressByMedia[item.id]
            let addedAt = FilmlyDateCoding.date(from: item.dateAdded)
            let oldEnough = addedAt.map { $0 < cutoff } ?? true
            let watchedLongAgo = progress.map { $0.updatedAt < cutoff } ?? true
            guard oldEnough else { return false }
            guard let progress else { return true }
            return (progress.positionMs <= 0 && watchedLongAgo) || (!progress.completed && watchedLongAgo)
        }
    }

    private func duplicateCandidates(_ media: [Media]) -> [Media] {
        var order: [String] = []
        var groups: [String: [Media]] = [:]
        for item in media {
            let hash = item.fileHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if hash.isEmpty { continue }
            if groups[hash] == nil { order.append(hash) }
            groups[hash, default: []].append(item)
        }
        return order.compactMap { groups[$0] }.filter { $0.count > 1 }.flatMap { $0 }
    }

    private static let unwatchedToken = AgentRegex.make(#"未观看|未看|没看|unwatched(?:\s*:\s*true)?"#)
    private static let collectionJoiners = AgentRegex.make(#"\b(?:and|or)\b|且|以及|并且|genre\s*:"#)

    private func collectionCandidates(_ media: [Media], query: String) async throws -> [Media] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { return media }

        let requiresUnwatched = AgentRegex.matches(Self.unwatchedToken, normalized)
        var stripped = AgentRegex.replacing(Self.unwatchedToken, in: normalized, with: " ")
        stripped = AgentRegex.replacing(Self.collectionJoiners, in: stripped, with: " ")
        let terms = stripped.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        let progressByMedia = requiresUnwatched ? try await progressRepository.getAllProgress() : [:]

        return media.filter { item in
            let haystack = [item.title, item.overview ?? "", item.genres.joined(separator: " "), item.path]
                .joined(separator: " ")
                .lowercased()
            guard terms.allSatisfy(haystack.contains) else { return false }
            if requiresUnwatched, let progress = progressByMedia[item.id], progress.positionMs > 0 {
                return false
            }
            return true
        }
    }

    private static let supportedVideoExtensions: Set<String> = [
        ".mp4", ".mkv", ".mov", ".m4v", ".avi", ".webm", ".ts", ".m2ts",
    ]

    private func subtitleCandidates(_ media: [Media], query: String) -> [Media] {
        let fileManager = FileManager.default
        return media.filter { item in
            guard Self.matchesMediaQuery(item, query),
                  let path = AgentMediaPath.localPath(item),
                  Self.supportedVideoExtensions.contains(AgentMediaPath.dottedExtension(path)),
                  fileManager.fileExists(atPath: path) else {
                return false
            }
            return ExternalSubtitleFinder.findForLocalVideo(path).isEmpty
        }
    }

    private func metadataRematchCandidates(
        _ media: [Media],
        query: String,
        matches: inout [[String: Any]]
    ) async throws -> [Media] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { throw AgentPlanError("修正元数据前，请明确提供影片或剧集名称") }
        guard let finder = metadataCandidateFinder else { throw AgentPlanError("TMDB 元数据候选服务不可用") }

        let terms = normalizedQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        var candidates: [Media] = []
        for item in media {
            let haystack = [item.title, item.year, item.path, item.fullPath ?? ""].joined(separator: " ").lowercased()
            guard terms.allSatisfy(haystack.contains) else { continue }
            guard let candidate = await finder(item, normalizedQuery) else { continue }
            candidates.append(item)
            matches.append([
                "mediaId": item.id,
                "sourceTitle": item.title,
                "sourceYear": item.year,
                "tmdbId": candidate.tmdbId,
                "type": candidate.type.rawValue,
                "title": candidate.title,
                "year": candidate.year,
                "confidence": candidate.confidence,
            ])
            if candidates.count >= Self.metadataRematchBatchLimit { break }
        }
        return candidates
    }

    private func intelligenceRepairCandidates(_ media: [Media], query: String) async -> [Media] {
        var candidates: [Media] = []
        for item in media where Self.matchesMediaQuery(item, query) {
            let assessment = await LibraryIntelligenceIndexer.assess(item, intelligenceStore: intelligenceStore)
            guard assessment.needsRepair else { continue }
            candidates.append(item)
            if candidates.count >= Self.intelligenceRepairBatchLimit { break }
        }
        return candidates
    }

    private func namingCandidates(
        _ media: [Media],
        query: String,
        proposalsOut: inout [[String: Any]]
    ) -> [Media] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scoped = needle.isEmpty ? media : media.filter { $0.title.lowercased().contains(needle) }
        let proposals = MediaNamingAdvisor.scan(scoped, limit: 50)
        let byId = Dictionary(scoped.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var candidates: [Media] = []
        for proposal in proposals {
            // 计划只携带可执行的改名建议；被拦截的条目仅供体检查看。
            guard let item = byId[proposal.mediaId], proposal.needsRename else { continue }
            candidates.append(item)
            var json = proposal.toJson()
            json["mediaId"] = proposal.mediaId
            json["fingerprint"] = MediaNamingAdvisor.fingerprint(item, proposal)
            proposalsOut.append(json)
        }
        return candidates
    }

    private func reobserveNamingPlan(_ run: AgentPlanRun) async throws -> AgentPlan {
        let proposals = run.plan.parameters["namingProposals"]?.objectListValue ?? []
        let excluded = Set(run.plan.parameters["excludedMediaIds"]?.stringListValue ?? [])
        var kept: [[String: Any]] = []
        var stale: [[String: Any]] = []
        var preview: [AgentPlanPreviewItem] = []

        for snapshot in proposals {
            let mediaId = snapshot["mediaId"]?.stringValue ?? ""
            if mediaId.isEmpty || excluded.contains(mediaId) { continue }
            guard let media = try await mediaRepository.findById(mediaId) else {
                stale.append([
                    "mediaId": mediaId,
                    "title": snapshot["title"]?.stringValue ?? mediaId,
                    "reason": "媒体记录已不存在",
                ])
                continue
            }
            let live = MediaNamingAdvisor.propose(media)
            if !live.needsRename {
                stale.append(["mediaId": mediaId, "title": media.title, "reason": "当前文件名已符合建议或身份不足"])
                continue
            }
            let expected = snapshot["fingerprint"]?.stringValue ?? ""
            let actual = MediaNamingAdvisor.fingerprint(media, live)
            if !expected.isEmpty && expected != actual {
                stale.append([
                    "mediaId": mediaId, "title": media.title, "reason": "路径、大小或修改时间已变化，需重新观察",
                    "currentName": live.currentName, "proposedName": live.proposedName,
                ])
                continue
            }
            var refreshed = live.toJson()
            refreshed["mediaId"] = mediaId
            refreshed["fingerprint"] = actual
            kept.append(refreshed)
            preview.append(
                AgentPlanPreviewItem(title: media.title, detail: Self.namingPreviewDetail(refreshed), mediaId: mediaId)
            )
        }

        var parameters = run.plan.parameters
        let keptIds = kept.compactMap { $0["mediaId"] as? String }.filter { !$0.isEmpty }
        parameters["mediaIds"] = .array(keptIds.map(AnyCodableValue.string))
        parameters["namingProposals"] = AnyCodableValue.wrapping(kept)
        parameters["staleOnConfirm"] = AnyCodableValue.wrapping(stale)
        parameters["snapshotCount"] = .int(kept.count)
        parameters["writeEnabled"] = .bool(false)
        parameters["lastReobservedAt"] = .string(FilmlyDateCoding.string(from: Date()))

        return AgentPlan(
            id: run.plan.id,
            operation: run.plan.operation,
            title: run.plan.title,
            description: description(
                .namingDryRun,
                count: kept.count,
                query: run.plan.parameters["query"]?.stringValue ?? "",
                collectionName: ""
            ),
            preview: preview,
            parameters: parameters,
            createdAt: run.plan.createdAt
        )
    }

    // MARK: 文案与判定

    private static func matchesMediaQuery(_ item: Media, _ query: String) -> Bool {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty { return true }
        let terms = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        let haystack = ([item.title, item.year, item.type.rawValue, item.path, item.fullPath ?? ""] + item.genres)
            .joined(separator: " ")
            .lowercased()
        return terms.allSatisfy(haystack.contains)
    }

    private static let lowQualityMarker = AgentRegex.make(
        #"(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])"#,
        caseInsensitive: true
    )

    private static func isLowQuality(_ item: Media) -> Bool {
        let value = "\(item.title) \(item.path) \(item.fullPath ?? "")"
        return AgentRegex.matches(lowQualityMarker, value) || value.lowercased().contains("sd")
    }

    private static func previewDetail(_ operation: AgentPlanOperation, _ item: Media) -> String {
        switch operation {
        case .batchSubtitles: return "本地文件 · 缺少已确认的目标语言文本字幕 · 执行前复核"
        case .findDuplicates: return "文件指纹：\(item.fileHash ?? "未记录")"
        case .inspectLowQuality: return "文件名/路径包含低分辨率标记"
        case .smartCollection:
            return ([item.year] + item.genres).filter { !$0.isEmpty }.joined(separator: " · ")
        case .rematchMetadata: return "等待明确的 TMDB 候选"
        case .rebuildIntelligenceIndex: return "当前文件的 AI 索引缺失或不完整"
        case .listUnwatched: return "没有发现观看进度"
        case .customFilter:
            var parts = [item.year]
            if let rating = item.rating { parts.append("⭐ \(rating)") }
            parts.append(contentsOf: item.genres)
            return parts.filter { !$0.isEmpty }.joined(separator: " · ")
        case .libraryReport: return "媒体类型: \(item.type.rawValue) · 年份: \(item.year)"
        case .namingDryRun: return "命名 dry-run · 确认前可排除"
        }
    }

    private static func metadataPreviewDetail(_ media: Media, _ match: [String: Any]?) -> String {
        guard let match else { return "没有可安全确认的 TMDB 候选" }
        let candidateTitle = (match["title"] as? String) ?? ""
        let candidateYear = (match["year"] as? String) ?? ""
        let tmdbId = (match["tmdbId"] as? Int).map(String.init) ?? ""
        let confidence = (match["confidence"] as? String) ?? ""
        let before = media.year.isEmpty ? media.title : "\(media.title) (\(media.year))"
        let after = candidateYear.isEmpty ? candidateTitle : "\(candidateTitle) (\(candidateYear))"
        return "\(before) → \(after) · TMDB #\(tmdbId)" + (confidence.isEmpty ? "" : " · \(confidence)")
    }

    private static func namingPreviewDetail(_ proposal: [String: Any]?) -> String {
        guard let proposal else { return "命名建议" }
        let current = (proposal["currentName"] as? String) ?? ""
        let proposed = (proposal["proposedName"] as? String) ?? ""
        let rule = (proposal["ruleId"] as? String) ?? ""
        var parts: [String] = []
        if !current.isEmpty { parts.append(current) }
        if !proposed.isEmpty { parts.append("→ \(proposed)") }
        if !rule.isEmpty { parts.append(rule) }
        if (proposal["collisionRisk"] as? Bool) == true { parts.append("冲突风险") }
        return parts.joined(separator: " · ")
    }

    private static func matchesTmdb(_ media: Media, _ tmdbId: Int, _ type: MediaType) -> Bool {
        media.tmdbId == tmdbId && media.type == type
    }

    private func verifyMetadataMatch(
        mediaId: String,
        tmdbId: Int,
        type: MediaType,
        candidateTitle: String
    ) async throws -> Bool {
        if let direct = try await mediaRepository.findById(mediaId), Self.matchesTmdb(direct, tmdbId, type) {
            return true
        }
        // 剧集重新匹配可能合并旧的分季行，原始行会消失，此时改为验证合并后的规范剧集行。
        let normalizedCandidate = AgentMetadataMatchCandidate.normalizeTitle(candidateTitle)
        let all = try await mediaRepository.fetchAllMedia()
        return all.contains { item in
            Self.matchesTmdb(item, tmdbId, type)
                && (normalizedCandidate.isEmpty
                    || AgentMetadataMatchCandidate.normalizeTitle(item.title) == normalizedCandidate)
        }
    }

    private static func planTitle(_ run: AgentPlanRun, _ mediaId: String) -> String {
        for item in run.preview
        where item.mediaId == mediaId && !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return item.title
        }
        return "已失效媒体"
    }

    private func description(
        _ operation: AgentPlanOperation,
        count: Int,
        query: String,
        collectionName: String
    ) -> String {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch operation {
        case .batchSubtitles:
            return "将为 \(count) 个缺少 \(subtitleTargetLanguage) 可搜索文本字幕的本地视频生成字幕缓存，不改写原视频文件。"
        case .findDuplicates:
            return "发现 \(count) 个可能重复的媒体条目，只生成报告，不删除文件。"
        case .inspectLowQuality:
            return "发现 \(count) 个疑似低画质媒体，只生成报告，不移动文件。"
        case .smartCollection:
            return "将创建“\(collectionName)”，包含 \(count) 个媒体条目，规则：\(trimmedQuery.isEmpty ? "当前筛选结果" : trimmedQuery)。"
        case .rematchMetadata:
            return "将把 \(count) 个明确选中的本地条目匹配到预览中的 TMDB 候选；"
                + "每批最多 \(Self.metadataRematchBatchLimit) 项，模糊候选不会进入计划。"
        case .rebuildIntelligenceIndex:
            return "将重新建立并验证 \(count) 个本地媒体的 AI 索引；每批最多 "
                + "\(Self.intelligenceRepairBatchLimit) 项，不修改核心媒体库。"
        case .listUnwatched:
            return "发现 \(count) 个没有观看记录的媒体，只生成清单。"
        case .customFilter:
            return "符合筛选条件的媒体共有 \(count) 项，查询规则：\(trimmedQuery.isEmpty ? "默认全库" : trimmedQuery)。"
        case .libraryReport:
            return "媒体库全盘扫描完成，共统计 \(count) 项媒体数据。"
        case .namingDryRun:
            return "将审核 \(count) 条命名建议（Title (Year) / Show - SxxEyy）。"
                + "确认前可逐条排除；确认与执行都会按路径/大小/修改时间复核指纹。"
                + "当前为 dry-run：不会改名、移动文件或重写旁车。"
        }
    }
}
