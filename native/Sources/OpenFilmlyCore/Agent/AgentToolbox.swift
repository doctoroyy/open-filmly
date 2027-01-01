import Foundation

/// 单个正交工具的执行结果（对应 Flutter `AgentToolExecutionResult`）。
public struct AgentToolOutcome: Sendable {
    public let success: Bool
    public let summary: String
    public let output: [String: AnyCodableValue]
    public let resultItems: [AgentResultItem]
    public let plan: AgentPlan?

    public init(
        success: Bool,
        summary: String,
        output: [String: AnyCodableValue] = [:],
        resultItems: [AgentResultItem] = [],
        plan: AgentPlan? = nil
    ) {
        self.success = success
        self.summary = summary
        self.output = output
        self.resultItems = resultItems
        self.plan = plan
    }
}

/// 自描述的原子工具定义，直接导出为 LLM Function Calling Schema。
public struct AgentToolDefinition: Sendable {
    public let name: String
    public let displayName: String
    public let description: String
    public let parametersSchema: [String: AnyCodableValue]
    public let isWriteProposal: Bool
    public let isConcurrencySafe: Bool

    public init(
        name: String,
        displayName: String,
        description: String,
        parametersSchema: [String: AnyCodableValue],
        isWriteProposal: Bool,
        isConcurrencySafe: Bool = false
    ) {
        self.name = name
        self.displayName = displayName
        self.description = description
        self.parametersSchema = parametersSchema
        self.isWriteProposal = isWriteProposal
        self.isConcurrencySafe = isConcurrencySafe
    }

    public var llmDeclaration: LlmToolDeclaration {
        LlmToolDeclaration(name: name, description: description, parametersJsonSchema: parametersSchema)
    }
}

/// Filmly Agent 正交工具注册表（只读检索/体检 + 持久化记忆 + 播放/收藏动作 + 写操作审批提案）。
/// 复用底层媒体库与智能服务，绝不静默修改磁盘或数据库。
public final class AgentToolbox: Sendable {
    public let mediaRepository: MediaRepository
    public let progressRepository: PlaybackProgressRepository
    public let intelligenceStore: IntelligenceStore
    public let planService: AgentPlanService
    public let episodeRepository: EpisodeRepository?
    public let memoryStore: AgentMemoryStore
    let learning: AgentSemanticPreferences
    private let configProvider: (@Sendable () -> AppConfig)?
    private let episodeStats: LibraryEpisodeStats
    private let semanticSearch: SemanticSearchService

    public init(
        appDatabase: AppDatabase,
        progressRepository: PlaybackProgressRepository,
        intelligenceStore: IntelligenceStore,
        planService: AgentPlanService,
        episodeRepository: EpisodeRepository? = nil,
        configProvider: (@Sendable () -> AppConfig)? = nil
    ) {
        let mediaRepository = MediaRepository(appDatabase: appDatabase)
        self.mediaRepository = mediaRepository
        self.progressRepository = progressRepository
        self.intelligenceStore = intelligenceStore
        self.planService = planService
        self.episodeRepository = episodeRepository
        self.memoryStore = AgentMemoryStore(database: intelligenceStore.database)
        self.learning = AgentSemanticPreferences(database: intelligenceStore.database)
        self.configProvider = configProvider
        self.episodeStats = LibraryEpisodeStats(appDatabase: appDatabase)
        self.semanticSearch = SemanticSearchService(
            mediaRepository: mediaRepository,
            intelligenceStore: intelligenceStore
        )
    }

    // MARK: 工具目录

    private static func schema(
        _ properties: [String: AnyCodableValue] = [:],
        required: [String] = []
    ) -> [String: AnyCodableValue] {
        var schema: [String: AnyCodableValue] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map(AnyCodableValue.string))
        }
        return schema
    }

    private static func property(
        _ type: String,
        _ description: String,
        enumValues: [String] = []
    ) -> AnyCodableValue {
        var fields: [String: AnyCodableValue] = [
            "type": .string(type),
            "description": .string(description),
        ]
        if !enumValues.isEmpty {
            fields["enum"] = .array(enumValues.map(AnyCodableValue.string))
        }
        return .object(fields)
    }

    public static let definitions: [AgentToolDefinition] = [
        AgentToolDefinition(
            name: "search_library",
            displayName: "检索媒体库",
            description: "按关键词、类型、年份区间、最低评分或未观看状态在本地/网络媒体库中检索影片与剧集",
            parametersSchema: schema([
                "query": property("string", "片名、演员、简介或文件名关键词"),
                "genre": property("string", "类型风格，如 科幻、悬疑、动作、动画"),
                "excludeGenre": property("string", "用户明确要求排除的类型"),
                "mediaType": property("string", "作品类型过滤：movie / tv", enumValues: ["movie", "tv"]),
                "favoritesOnly": property("boolean", "仅返回已收藏内容"),
                "sourceKind": property(
                    "string",
                    "片源类型过滤：smb / webdav / openlist / emby / local",
                    enumValues: ["smb", "webdav", "openlist", "emby", "local"]
                ),
                "minYear": property("integer", "最早上映年份"),
                "maxYear": property("integer", "最晚上映年份"),
                "minRating": property("number", "最低评分（1-10）"),
                "unwatchedOnly": property("boolean", "仅返回未观看内容"),
                "sortBy": property(
                    "string",
                    "排序方式：relevance / recent / rating",
                    enumValues: ["relevance", "recent", "rating"]
                ),
                "limit": property("integer", "最多返回条目数，默认 12"),
            ]),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "get_media_detail",
            displayName: "查看影片详情",
            description: "查询指定影片或剧集的元数据详情、观看进度，并可选诊断编码与播放兼容性",
            parametersSchema: schema([
                "mediaId": property("string", "影片 ID（可选）"),
                "query": property("string", "影片或剧集标题"),
                "checkPlayback": property("boolean", "是否检查技术规格与播放兼容性"),
                "targetPlatform": property(
                    "string",
                    "播放端平台，默认 ios",
                    enumValues: ["ios", "macos", "windows", "android"]
                ),
                "symptom": property(
                    "string",
                    "可选播放症状（卡顿/发灰/无声/字幕渲染）",
                    enumValues: ["stutter", "washedOut", "noAudio", "subtitleRendering"]
                ),
            ]),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "library_overview",
            displayName: "媒体库体检与统计",
            description: "只读统计影视库数量并执行健康度体检，排查缺失元数据、重复候选、缺字幕与低画质问题",
            parametersSchema: schema([
                "scope": property(
                    "string",
                    "检查范围，默认 health",
                    enumValues: ["health", "stats", "duplicates", "lowQuality", "subtitles"]
                ),
            ]),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "recall_conversations",
            displayName: "回顾历史对话中的影片",
            description: "从过去对话展示过的卡片中查找当前仍在库的影片，不读取聊天原文",
            parametersSchema: schema([
                "query": property("string", "可选片名、年份或类型关键词"),
                "limit": property("integer", "最多返回 12 部，默认 6 部"),
            ]),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "get_watch_memory",
            displayName: "读取观看记忆",
            description: "读取用户最近观看历史、继续播放进度、常看类型偏好、重看统计以及已保存的长期观影偏好",
            parametersSchema: schema(),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "recommend_media",
            displayName: "生成观影推荐",
            description: "结合用户的观看偏好、评分与未观看状态，从本地媒体库中挑选推荐片单",
            parametersSchema: schema([
                "preference": property("string", "可选偏好关键词，如 科幻、轻松、悬疑、高分"),
                "genre": property("string", "类型风格，如 科幻、悬疑、动作、动画"),
                "excludeGenre": property("string", "用户明确要求排除的类型"),
                "mediaType": property("string", "作品类型过滤：movie / tv", enumValues: ["movie", "tv"]),
                "minYear": property("integer", "最早上映年份"),
                "maxYear": property("integer", "最晚上映年份"),
                "minRating": property("number", "最低评分（1-10）"),
                "unwatchedOnly": property("boolean", "仅返回未观看内容"),
                "limit": property("integer", "推荐数量，默认 6"),
            ]),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "search_dialogue",
            displayName: "检索对白与场景",
            description: "在本地已索引的字幕对白与场景片段中搜索台词或情节，返回可跳转时间点",
            parametersSchema: schema(
                [
                    "query": property("string", "台词、人物、场景或主题描述"),
                    "limit": property("integer", "最多返回结果数，默认 10"),
                ],
                required: ["query"]
            ),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "list_collections",
            displayName: "查看智能合集",
            description: "列出当前已创建的智能影视合集及其包含的影片条目",
            parametersSchema: schema(),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "remember_preference",
            displayName: "管理观影记忆",
            description: "跨会话保存、查看或删除用户的长期观影偏好、排除类型、设备或整理习惯（不修改任何媒体文件）",
            parametersSchema: schema(
                [
                    "action": property("string", "操作类型：save / list / delete", enumValues: ["save", "list", "delete"]),
                    "key": property("string", "偏好键名，如 偏好类型、排除类型、字幕语言、设备习惯"),
                    "content": property("string", "要保存的具体偏好描述（action 为 save 时必填）"),
                    "category": property("string", "可选分类，如 preference / device / rule"),
                ],
                required: ["action"]
            ),
            isWriteProposal: false,
            isConcurrencySafe: false
        ),
        AgentToolDefinition(
            name: "play_media",
            displayName: "直接起播影片",
            description: "定位用户指定的电影或剧集（支持指定第几季第几集；未指定片名时自动续播最近观看），准备并拉起播放器",
            parametersSchema: schema([
                "mediaId": property("string", "可选影片 ID"),
                "query": property("string", "要播放的电影或剧集名称（留空则续播最近观看）"),
                "seasonNumber": property("integer", "剧集季号（可选）"),
                "episodeNumber": property("integer", "剧集集号（可选）"),
                "fromStart": property("boolean", "是否从头播放（默认 false 按上次进度续播）"),
            ]),
            isWriteProposal: false
        ),
        AgentToolDefinition(
            name: "toggle_favorite",
            displayName: "切换收藏状态",
            description: "将指定影片或剧集加入收藏或取消收藏",
            parametersSchema: schema([
                "mediaId": property("string", "可选影片 ID"),
                "query": property("string", "要收藏或取消收藏的影片标题"),
                "favorite": property("boolean", "目标收藏状态（true 收藏 / false 取消收藏；省略则取反）"),
            ]),
            isWriteProposal: false
        ),
        AgentToolDefinition(
            name: "list_sources",
            displayName: "查看已接入片源",
            description: "列出已配置的 SMB / WebDAV / OpenList / Emby / Jellyfin / 本地文件夹等数据源（已脱敏，不含任何密码或 Token）",
            parametersSchema: schema(),
            isWriteProposal: false,
            isConcurrencySafe: true
        ),
        AgentToolDefinition(
            name: "propose_smart_collection",
            displayName: "生成智能合集方案",
            description: "根据主题或筛选词生成可审批的智能合集创建计划，等待用户确认后再落库",
            parametersSchema: schema(
                [
                    "collectionName": property("string", "合集名称"),
                    "query": property("string", "合集筛选关键词"),
                ],
                required: ["collectionName"]
            ),
            isWriteProposal: true
        ),
        AgentToolDefinition(
            name: "propose_fix_metadata",
            displayName: "生成元数据修复方案",
            description: "为指定影片或剧集生成可审批的 TMDB 元数据重新匹配计划，绝不静默覆盖",
            parametersSchema: schema(
                ["query": property("string", "要重新匹配的影片或剧集标题")],
                required: ["query"]
            ),
            isWriteProposal: true
        ),
        AgentToolDefinition(
            name: "propose_library_maintenance",
            displayName: "生成媒体库维护方案",
            description: "生成可审批的媒体库维护计划：naming（文件名规范化 dry-run）、subtitles（批量补字幕）、reindex（重建 AI 索引）",
            parametersSchema: schema(
                [
                    "action": property("string", "维护动作类型", enumValues: ["naming", "subtitles", "reindex"]),
                    "query": property("string", "可选标题或筛选词，缩小影响范围"),
                ],
                required: ["action"]
            ),
            isWriteProposal: true
        ),
    ]

    public var llmToolDeclarations: [LlmToolDeclaration] {
        AgentTurnTools.definitions.map { definition in
            guard definition.name == "remember_preference" else { return definition.llmDeclaration }
            return LlmToolDeclaration(
                name: definition.name, description: "只读查看长期观影偏好。修改由用户在客户端直接发起。",
                parametersJsonSchema: Self.schema(
                    ["action": Self.property("string", "查看已保存的偏好", enumValues: ["list"])], required: ["action"]
                )
            )
        }
    }

    public static func find(_ name: String) -> AgentToolDefinition? {
        definitions.first { $0.name == name }
    }

    /// 工具的中文显示名：优先注册表，其次兼容旧版工具名（对应 Flutter `friendlyToolName`）。
    public static func displayName(for toolName: String) -> String {
        let raw = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let definition = find(raw) { return definition.displayName }
        switch raw {
        case "get_library_overview", "library_audit", "audit_library": return "媒体库体检"
        case "media_search": return "检索影视库"
        case "find_duplicates": return "排查重复媒体"
        case "list_unwatched": return "筛选未看影片"
        case "naming_dry_run", "propose_rename": return "命名规范预检"
        case "check_compatibility": return "播放兼容性巡检"
        case "build_smart_collection": return "规划智能合集"
        case "index_library": return "重建 AI 索引"
        case "refresh_memory": return "读取观看记忆"
        default: return raw.replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: 调度

    public func invoke(_ name: String, arguments: [String: AnyCodableValue]) async -> AgentToolOutcome {
        guard let tool = Self.find(name) else {
            return AgentToolOutcome(
                success: false,
                summary: "未找到工具：\(name)",
                output: ["error": .string("unknown_tool"), "tool": .string(name)]
            )
        }
        do {
            switch name {
            case "search_library": return try await searchLibrary(arguments)
            case "get_media_detail": return try await getMediaDetail(arguments)
            case "library_overview": return try await libraryOverview(arguments)
            case "get_watch_memory": return try await getWatchMemory()
            case "recall_conversations": return try await recallConversations(arguments)
            case "recommend_media": return try await recommendMedia(arguments)
            case "search_dialogue": return try await searchDialogue(arguments)
            case "list_collections": return try await listCollections()
            case "remember_preference": return try await rememberPreference(arguments)
            case "play_media": return try await playMedia(arguments)
            case "toggle_favorite": return try await toggleFavorite(arguments)
            case "list_sources": return await listSources()
            case "propose_smart_collection": return try await proposeSmartCollection(arguments)
            case "propose_fix_metadata": return try await proposeFixMetadata(arguments)
            default: return try await proposeLibraryMaintenance(arguments)
            }
        } catch {
            let detail = AgentPlanService.describe(error)
            return AgentToolOutcome(
                success: false,
                summary: "\(tool.displayName)失败：\(detail)",
                output: ["error": .string(detail)]
            )
        }
    }

    // MARK: 取数辅助

    private func rawMedia() async throws -> [Media] {
        try await mediaRepository.fetchAllMedia()
    }

    /// 同一 TMDB 剧集的多来源行合并为一张卡片（与首页 / 海报墙同口径）。
    private func deduplicated(_ raw: [Media]) async -> [Media] {
        let counts = (try? await episodeStats.distinctEpisodeCounts()) ?? [:]
        return MediaLibraryBrowser.deduplicateShows(raw, distinctEpisodeCounts: counts)
    }

    private static func trimmed(_ value: AnyCodableValue?) -> String {
        value?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func double(_ value: AnyCodableValue?) -> Double? {
        switch value {
        case .double(let value): return value
        case .int(let value): return Double(value)
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    private static func rating(_ media: Media) -> Double {
        Double(media.rating?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    }

    private static func resultItem(
        _ media: Media,
        hasWatched: Bool,
        subtitleOverride: String? = nil,
        categoryOverride: String? = nil
    ) -> AgentResultItem {
        var parts: [String] = []
        if !media.year.isEmpty { parts.append(media.year) }
        if let rating = media.rating, !rating.isEmpty { parts.append("★ \(rating)") }
        if !media.genres.isEmpty { parts.append(media.genres.prefix(2).joined(separator: "/")) }
        if hasWatched { parts.append("已看") }
        var item = AgentResultItem(
            action: .openMedia,
            mediaId: media.id,
            title: media.title,
            subtitle: subtitleOverride ?? parts.joined(separator: " · "),
            category: categoryOverride ?? (media.type == .tv ? "剧集" : "电影"),
            posterPath: media.posterPath
        )
        item.metadata["isFavorite"] = String(media.isFavorite)
        return item
    }

    // MARK: 1. 检索媒体库

    /// 搜索与推荐先按真实元数据和进度筛选，再排序、截断。简介中提到某类型并不等于属于该类型。
    private func discoveryCandidates(
        _ args: [String: AnyCodableValue], started: Set<String>, raw: [Media]
    ) async -> [Media] {
        let scope = args["mediaIds"].map { Set($0.stringListValue) }
        let genre = Self.trimmed(args["genre"])
        let excluded = Self.trimmed(args["excludeGenre"])
        let type = Self.parseMediaTypeFilter(Self.trimmed(args["mediaType"]))
        let favoritesOnly = args["favoritesOnly"]?.boolValue == true
        let source = Self.trimmed(args["sourceKind"]).lowercased()
        let minYear = args["minYear"]?.intValue
        let maxYear = args["maxYear"]?.intValue
        let minRating = Self.double(args["minRating"])
        let unwatched = args["unwatchedOnly"]?.boolValue == true
        let startedShows = Set(raw.compactMap { $0.type == .tv && started.contains($0.id) ? $0.tmdbId : nil })
        let all = await deduplicated(raw)
        return all.filter { media in
            if let scope, !scope.contains(media.id) { return false }
            if let type, media.type != type { return false }
            if !genre.isEmpty, !media.genres.contains(where: { $0.localizedCaseInsensitiveContains(genre) }) { return false }
            if !excluded.isEmpty, media.genres.contains(where: { $0.localizedCaseInsensitiveContains(excluded) }) { return false }
            if favoritesOnly && !media.isFavorite { return false }
            if !source.isEmpty, Self.detectSourceKind(media) != source { return false }
            if let minYear, (Int(media.year) ?? Int.min) < minYear { return false }
            if let maxYear, (Int(media.year) ?? Int.max) > maxYear { return false }
            if let minRating, !(Self.rating(media) >= minRating) { return false }
            if unwatched {
                if started.contains(media.id) { return false }
                if media.type == .tv, let id = media.tmdbId, startedShows.contains(id) { return false }
            }
            return true
        }
    }

    private func searchLibrary(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        var query = Self.trimmed(args["query"])
        if query.isEmpty { query = Self.trimmed(args["searchTerm"]) }
        let requestedSort = Self.trimmed(args["sortBy"])
        let sort: MediaSort = switch requestedSort {
        case "recent": .recentlyAdded
        case "rating": .rating
        default: .title
        }
        let limit = min(args["mediaIds"] == nil ? 30 : 50, max(1, args["limit"]?.intValue ?? 12))
        let progressByMedia = try await progressRepository.getAllProgress()
        let started = try await progressRepository.startedMediaIDs(progressByMedia)
        let raw = try await rawMedia()
        let eligible = await discoveryCandidates(args, started: started, raw: raw)
        let entries: [AgentMemoryEntry]
        let profile: AgentViewingProfile
        let inferred: [String: Double]
        let scenes: [AgentSemanticPreferences.SceneSignal]
        if query.isEmpty, args["mediaIds"] == nil, requestedSort.isEmpty || requestedSort == "relevance" {
            entries = (try? await memoryStore.listAll(limit: 200)) ?? []
            profile = await viewingProfile(media: raw, progress: progressByMedia)
            inferred = await learning.scores()
            scenes = await learning.scenes()
        } else {
            entries = []
            profile = AgentViewingProfile()
            inferred = [:]
            scenes = []
        }
        let personalized = !entries.isEmpty || !profile.isEmpty || !inferred.isEmpty || !scenes.isEmpty
        var candidates = MediaLibraryBrowser.browse(eligible, searchTerm: query, sort: sort, limit: personalized ? nil : limit)
        if personalized {
            let preferences = AgentPreferenceIntent.genres(entries, requested: Self.trimmed(args["genre"]))
            let taste = AgentTasteEvidence(entries)
            let explicit = preferences.liked.union(preferences.excluded)
            let requested = Self.trimmed(args["genre"])
            var ranked: [(media: Media, score: Double)] = []
            ranked.reserveCapacity(candidates.count)
            for media in candidates {
                let learned = Self.inferredScore(media, scores: inferred, explicit: explicit, requested: requested)
                var score = taste.match(media.overview).score + profile.score(media) + learned
                    + AgentSemanticPreferences.sceneScore(media.overview, signals: scenes)
                if media.genres.contains(where: { label in preferences.liked.contains(where: { label.contains($0) }) }) { score += 5 }
                if media.genres.contains(where: { label in preferences.excluded.contains(where: { label.contains($0) }) }) { score -= 10 }
                ranked.append((media, score))
            }
            // Swift's stable sort preserves the library order for ties.
            ranked.sort { $0.score > $1.score }
            candidates = ranked.prefix(limit).map { $0.media }
        }
        var matched: [[String: Any]] = []
        var resultItems: [AgentResultItem] = []
        for media in candidates {
            let hasWatched = started.contains(media.id)
            matched.append([
                "id": media.id,
                "title": media.title,
                "year": media.year,
                "type": media.type.rawValue,
                "rating": media.rating ?? "",
                "genres": media.genres,
                "hasWatched": hasWatched,
            ])
            resultItems.append(Self.resultItem(media, hasWatched: hasWatched))
        }

        let summary = matched.isEmpty
            ? (query.isEmpty ? "媒体库中未找到符合条件的影片" : "未找到与“\(query)”相关的影片")
            : "找到 \(matched.count) 部影片"
        var output = AnyCodableValue.wrappingObject(["count": matched.count, "items": matched])
        if personalized { output["personalized"] = .bool(true) }
        return AgentToolOutcome(
            success: true,
            summary: summary,
            output: output,
            resultItems: resultItems
        )
    }

    // MARK: 2. 影片详情与技术规格

    private func getMediaDetail(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let mediaId = Self.trimmed(args["mediaId"])
        let query = Self.trimmed(args["query"])
        let checkPlayback = args["checkPlayback"]?.boolValue == true

        var media: Media?
        if !mediaId.isEmpty {
            media = try await mediaRepository.findById(mediaId)
        }
        if media == nil, !query.isEmpty {
            let raw = try await rawMedia()
            media = MediaLibraryBrowser.browse(
                await deduplicated(raw),
                searchTerm: query,
                sort: .recentlyAdded,
                limit: 5
            ).first
        }
        guard let media else {
            return AgentToolOutcome(
                success: false,
                summary: "未在媒体库中找到对应影片",
                output: ["error": .string("not_found"), "query": .string(query)]
            )
        }

        let progress = try await progressRepository.getProgress(mediaId: media.id)
        var payload: [String: Any] = [
            "id": media.id,
            "title": media.title,
            "year": media.year,
            "type": media.type.rawValue,
            "rating": media.rating ?? "",
            "genres": media.genres,
            "overview": media.overview ?? "",
            "isFavorite": media.isFavorite,
        ]
        if let progress {
            payload["progressLabel"] = progress.progressLabel
            payload["progressPercent"] = Int((progress.fractionWatched * 100).rounded())
        }
        if media.type == .tv, let episodeRepository {
            let episodes = (try? await episodeRepository.fetchEpisodes(showId: media.id)) ?? []
            if !episodes.isEmpty {
                let seasons = Set(episodes.map(\.seasonNumber))
                payload["seasonCount"] = seasons.count
                payload["episodeCount"] = episodes.count
            }
        }

        var summary = "已读取《\(media.title)》详情"
        if checkPlayback {
            // 原生端没有 ffprobe：依据容器 / 文件名编码标识做启发式判断，并明确标注依据。
            let profile = PlaybackCompatibilityService.analyze(media: media)
            #if os(macOS)
            let targetLabel = "macOS"
            #else
            let targetLabel = "iOS"
            #endif
            var notes: [String] = []
            if profile.compatibilityLevel != "direct_play", let note = profile.notes { notes.append(note) }
            if profile.isHdr { notes.append("\(profile.hdrFormat ?? "HDR") 片源在非 HDR 屏幕上可能发灰，需要色调映射") }
            payload["technical"] = [
                "status": "heuristic",
                "basis": "文件名与容器启发式判断（未读取真实码流）",
                "container": profile.container,
                "videoCodec": profile.videoCodec,
                "audioCodec": profile.audioCodec,
                "resolution": profile.resolutionLabel,
                "isHdr": profile.isHdr,
            ] as [String: Any]
            payload["playbackDiagnosis"] = [
                "targetLabel": targetLabel,
                "attentionCount": notes.count,
                "compatibilityLevel": profile.compatibilityLevel,
                "notes": notes,
            ] as [String: Any]
            summary = "已完成《\(media.title)》技术画像与 \(targetLabel) 播放诊断（\(notes.count) 条提示）"
        }

        let hasWatched = (progress?.positionMs ?? 0) > 0
        return AgentToolOutcome(
            success: true,
            summary: summary,
            output: AnyCodableValue.wrappingObject(payload),
            resultItems: [
                Self.resultItem(
                    media,
                    hasWatched: hasWatched,
                    subtitleOverride: progress.map { "进度 \($0.progressLabel)" }
                ),
            ]
        )
    }

    // MARK: 3. 媒体库体检与统计

    private func libraryOverview(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let scopeRaw = Self.trimmed(args["scope"])
        let scope = scopeRaw.isEmpty ? "health" : scopeRaw
        let all = try await rawMedia()
        let counts = MediaLibraryBrowser.countByType(await deduplicated(all))
        let favoriteCount = all.filter(\.isFavorite).count
        let progressByMedia = try await progressRepository.getAllProgress()
        let watchedCount = all.filter { (progressByMedia[$0.id]?.positionMs ?? 0) > 0 }.count
        let mediaById = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let stats: [String: Any] = [
            "totalCount": all.count,
            "movieCount": counts[.movie] ?? 0,
            "tvCount": counts[.tv] ?? 0,
            "favoriteCount": favoriteCount,
            "watchedCount": watchedCount,
            "unwatchedCount": min(all.count, max(0, all.count - watchedCount)),
        ]

        if scope == "stats" {
            return AgentToolOutcome(
                success: true,
                summary: "媒体库共 \(all.count) 项（电影 \(counts[.movie] ?? 0) · 剧集 \(counts[.tv] ?? 0)）",
                output: AnyCodableValue.wrappingObject(["scope": "stats", "stats": stats])
            )
        }

        let report = try await LibraryHealthInspector(
            mediaRepository: mediaRepository,
            intelligenceStore: intelligenceStore
        ).inspect()

        let filtered: [LibraryHealthFinding]
        switch scope {
        case "duplicates": filtered = report.findings.filter { $0.category == .duplicates }
        case "lowQuality": filtered = report.findings.filter { $0.category == .quality }
        case "subtitles": filtered = report.findings.filter { $0.category == .subtitles }
        default: filtered = report.featuredFindings
        }

        var seenIds: Set<String> = []
        var resultItems: [AgentResultItem] = []
        for finding in filtered.prefix(12) {
            guard seenIds.insert(finding.mediaId).inserted else { continue }
            let evidence: AgentResultItemEvidence
            switch finding.evidence {
            case .confirmed: evidence = .confirmed
            case .candidate: evidence = .candidate
            case .unavailable: evidence = .unavailable
            }
            resultItems.append(
                AgentResultItem(
                    action: .openMedia,
                    mediaId: finding.mediaId,
                    title: finding.title,
                    subtitle: finding.detail,
                    category: finding.category.label,
                    evidence: evidence,
                    posterPath: mediaById[finding.mediaId]?.posterPath
                )
            )
        }

        var output = report.toPayload()
        output["scope"] = scope
        output["stats"] = stats
        return AgentToolOutcome(
            success: true,
            summary: "体检 \(report.totalChecked) 项：确定问题 \(report.confirmedIssueCount) · 候选 \(report.candidateCount)",
            output: AnyCodableValue.wrappingObject(output),
            resultItems: resultItems
        )
    }

    // MARK: 4. 观看记忆

    private func getWatchMemory() async throws -> AgentToolOutcome {
        let continueList = try await progressRepository.fetchContinueWatching(
            mediaRepository: mediaRepository,
            limit: 8
        )
        var resultItems: [AgentResultItem] = []
        var continuePayload: [[String: Any]] = []
        for entry in continueList {
            continuePayload.append([
                "id": entry.media.id,
                "title": entry.media.title,
                "progressLabel": entry.progress.progressLabel,
                "progressPercent": Int((entry.progress.fractionWatched * 100).rounded()),
            ])
            resultItems.append(
                AgentResultItem(
                    action: .playAt,
                    mediaId: entry.media.id,
                    title: entry.media.title,
                    subtitle: "继续播放 · \(entry.progress.progressLabel)",
                    category: "继续观看",
                    posterPath: entry.media.posterPath,
                    startMs: entry.progress.positionMs
                )
            )
        }

        let memory = try await PersonalMemoryService.summarize(
            mediaRepository: mediaRepository,
            intelligenceStore: intelligenceStore
        )
        var topGenres = Array(memory.topics.prefix(5).map(\.name))
        let isoFormatter = ISO8601DateFormatter()
        let memoryPayload: [String: Any] = [
            "totalEvents": memory.totalEvents,
            "watchedAssets": memory.watchedAssets,
            "completedAssets": memory.completedAssets,
            "repeatAssets": memory.repeatAssets,
            "topGenres": topGenres,
            "recent": memory.recent.prefix(8).map { item -> [String: Any] in
                [
                    "title": item.title,
                    "kind": item.kind.rawValue,
                    "occurredAt": isoFormatter.string(from: item.occurredAt),
                ]
            },
        ]

        if topGenres.isEmpty {
            var order: [String] = []
            var genreCounts: [String: Int] = [:]
            for item in try await rawMedia() {
                for genre in item.genres {
                    let key = genre.trimmingCharacters(in: .whitespacesAndNewlines)
                    if key.isEmpty { continue }
                    if genreCounts[key] == nil { order.append(key) }
                    genreCounts[key, default: 0] += 1
                }
            }
            topGenres = order.enumerated()
                .sorted {
                    let lhs = genreCounts[$0.element] ?? 0, rhs = genreCounts[$1.element] ?? 0
                    return lhs != rhs ? lhs > rhs : $0.offset < $1.offset
                }
                .prefix(5)
                .map(\.element)
        }

        let savedEntries = (try? await memoryStore.listAll(limit: 20)) ?? []
        let savedPayload: [[String: Any]] = savedEntries.map { entry in
            [
                "key": entry.key,
                "content": entry.content,
                "category": entry.category,
            ]
        }

        let summaryText = !continuePayload.isEmpty
            ? "读取到 \(continuePayload.count) 部继续观看记录，常看类型：\(topGenres.isEmpty ? "暂无" : topGenres.prefix(3).joined(separator: "、"))"
            : "已读取观看记忆（累计观看 \(memory.watchedAssets) 部，看完 \(memory.completedAssets) 部，长期偏好 \(savedEntries.count) 条）"

        return AgentToolOutcome(
            success: true,
            summary: summaryText,
            output: AnyCodableValue.wrappingObject([
                "continueWatchingCount": continuePayload.count,
                "continueWatching": continuePayload,
                "topGenres": topGenres,
                "memory": memoryPayload,
                "savedPreferences": savedPayload,
            ]),
            resultItems: resultItems
        )
    }

    private func recallConversations(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let query = Self.trimmed(args["query"])
        guard !AgentContextPolicy.hasLocation(query) else {
            return AgentToolOutcome(success: false, summary: "请使用片名、年份或类型搜索", output: ["error": .string("invalid_query")])
        }
        func normalized(_ text: String) -> String {
            String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        }
        guard query.count <= 120, query.isEmpty || query.rangeOfCharacter(from: .alphanumerics) != nil else {
            return AgentToolOutcome(success: false, summary: "请使用有效的片名、年份或类型", output: ["error": .string("invalid_query")])
        }
        let parsed = AgentDiscovery.parse(query, stripIntent: false)
        let supported = Set(["query", "minYear", "maxYear", "genre", "mediaType", "excludeGenre"])
        let filters = parsed.keys.allSatisfy { supported.contains($0) } ? parsed : ["query": .string(query)]
        let keywords = Self.trimmed(filters["query"]).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let limit = min(12, max(1, args["limit"]?.intValue ?? 6))
        var items: [AgentResultItem] = []
        var payload: [AnyCodableValue] = []
        for id in try await intelligenceStore.conversations.recalledMediaIDs() {
            try Task.checkCancellation()
            guard let media = try await mediaRepository.findById(id),
                  !media.title.isEmpty, !AgentContextPolicy.hasLocation(media.title) else { continue }
            let year = media.year.range(of: #"^[12][0-9]{3}$"#, options: .regularExpression) != nil ? media.year : ""
            let types = media.type == .movie ? ["movie", "电影"] : ["tv", "剧集", "电视剧"]
            if let lower = filters["minYear"]?.intValue, (Int(year) ?? Int.min) < lower { continue }
            if let upper = filters["maxYear"]?.intValue, (Int(year) ?? Int.max) > upper { continue }
            if let type = filters["mediaType"]?.stringValue, type != media.type.rawValue { continue }
            let labels = media.genres.filter { !AgentContextPolicy.hasLocation($0) }
            if let genre = filters["genre"]?.stringValue, !labels.contains(where: { $0.contains(genre) }) { continue }
            if let excluded = filters["excludeGenre"]?.stringValue, labels.contains(where: { $0.contains(excluded) }) { continue }
            let searchable = ([media.title, year] + types + labels).map(normalized)
            guard keywords.allSatisfy({ keyword in searchable.contains(where: { $0.contains(keyword) }) }) else { continue }
            let title = String(media.title.prefix(120))
            items.append(AgentResultItem(id: id, title: title, subtitle: year, mediaId: id))
            payload.append(.object(["id": .string(id), "title": .string(title), "year": .string(year)]))
            if items.count == limit { break }
        }
        return AgentToolOutcome(success: true, summary: "找到 \(items.count) 部过去展示过的影片",
                                output: ["count": .int(items.count), "items": .array(payload)], resultItems: items)
    }

    // MARK: 5. 观影推荐

    private func recommendMedia(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        var args = args
        if let input = args.removeValue(forKey: "preference")?.stringValue {
            args.merge(AgentDiscovery.parse(input, recommendation: true)) { explicit, _ in explicit }
        }
        let preference = Self.trimmed(args["preference"])
        let limit = min(12, max(1, args["limit"]?.intValue ?? 6))

        let progressByMedia = try await progressRepository.getAllProgress()
        let started = try await progressRepository.startedMediaIDs(progressByMedia)
        let raw = try await rawMedia()
        let profile = await viewingProfile(media: raw, progress: progressByMedia)
        let all = await discoveryCandidates(args, started: started, raw: raw)

        struct Scored {
            let media: Media
            let score: Double
            let watched: Bool
            let reason: String
        }
        var scored: [Scored] = []
        let lowerPreference = preference.lowercased()
        let entries = try await memoryStore.listAll(limit: 200)
        let saved = AgentPreferenceIntent.genres(entries, requested: Self.trimmed(args["genre"]))
        let taste = AgentTasteEvidence(entries)
        let inferred = await learning.scores()
        let scenes = await learning.scenes()
        let explicit = saved.liked.union(saved.excluded)
        let requested = Self.trimmed(args["genre"])

        for media in all {
            let progress = progressByMedia[media.id]
            let watched = started.contains(media.id)
            if let progress, progress.completed || progress.fractionWatched >= 0.9 { continue }

            if media.genres.contains(where: { label in saved.excluded.contains(where: { label.contains($0) }) }) { continue }
            let evidence = taste.match(media.overview)
            var score = Self.rating(media) + evidence.score
            var reasons: [String] = []
            if evidence.supported { reasons.append("简介匹配：\(evidence.explanation)") }
            if let genre = args["genre"]?.stringValue { reasons.append(genre) }
            if !preference.isEmpty {
                let matches = media.title.lowercased().contains(lowerPreference)
                    || media.genres.contains { $0.lowercased().contains(lowerPreference) }
                    || (media.overview ?? "").lowercased().contains(lowerPreference)
                if matches {
                    score += 6.0
                    reasons.append("贴合“\(preference)”")
                }
            }
            if let liked = media.genres.first(where: { label in saved.liked.contains(where: { label.contains($0) }) }) {
                score += 5.0
                reasons.append("已保存偏好 \(liked)")
            }
            let viewingScore = profile.score(media)
            let learned = Self.inferredScore(media, scores: inferred, explicit: explicit, requested: requested)
            score += viewingScore + learned + AgentSemanticPreferences.sceneScore(media.overview, signals: scenes)
            if viewingScore >= 1 { reasons.append("符合近期观影习惯") }
            if !watched {
                score += 1.5
                reasons.append("尚未观看")
            } else {
                reasons.append("可继续观看")
            }
            if media.isFavorite { score += 1.0 }
            scored.append(
                Scored(media: media, score: score, watched: watched, reason: reasons.prefix(2).joined(separator: " · "))
            )
        }

        let picks = scored.enumerated()
            .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
            .prefix(limit)
            .map(\.element)

        let items = picks.map { entry -> AgentResultItem in
            var parts: [String] = []
            if !entry.media.year.isEmpty { parts.append(entry.media.year) }
            if let rating = entry.media.rating, !rating.isEmpty { parts.append("★ \(rating)") }
            if !entry.reason.isEmpty { parts.append(entry.reason) }
            return Self.resultItem(
                entry.media,
                hasWatched: entry.watched,
                subtitleOverride: parts.joined(separator: " · ")
            )
        }

        return AgentToolOutcome(
            success: true,
            summary: picks.isEmpty ? "媒体库中没有符合这些条件的推荐，试试放宽类型或评分要求" : "为你挑选了 \(picks.count) 部推荐影片",
            output: AnyCodableValue.wrappingObject([
                "count": picks.count,
                "preference": preference,
                "recommendations": picks.map { entry -> [String: Any] in
                    [
                        "id": entry.media.id,
                        "title": entry.media.title,
                        "year": entry.media.year,
                        "rating": entry.media.rating ?? "",
                        "genres": entry.media.genres,
                        "reason": entry.reason,
                    ]
                },
            ]),
            resultItems: items
        )
    }

    // MARK: 6. 对白与场景检索

    private func searchDialogue(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let query = Self.trimmed(args["query"])
        let limit = min(20, max(1, args["limit"]?.intValue ?? 10))
        guard !query.isEmpty else {
            return AgentToolOutcome(
                success: false,
                summary: "请提供要检索的台词或场景描述",
                output: ["error": .string("empty_query")]
            )
        }

        let answer = try await semanticSearch.ask(query: query, llmClient: nil, isEntitled: false, limit: limit)
        var resultItems: [AgentResultItem] = []
        var scenes: [[String: Any]] = []
        var posterCache: [String: String?] = [:]

        for hit in answer.citations {
            let isScene = hit.timestampMs != nil
            var scene: [String: Any] = [
                "mediaId": hit.mediaId,
                "title": hit.title,
                "snippet": hit.excerpt,
                "reason": isScene ? "字幕对白匹配" : "媒体库元数据匹配",
            ]
            if let startMs = hit.timestampMs { scene["startMs"] = startMs }
            scenes.append(scene)
            guard !hit.mediaId.isEmpty else { continue }

            let posterPath: String?
            if let cached = posterCache[hit.mediaId] {
                posterPath = cached
            } else {
                posterPath = try await mediaRepository.findById(hit.mediaId)?.posterPath
                posterCache[hit.mediaId] = posterPath
            }
            resultItems.append(
                AgentResultItem(
                    action: isScene ? .playAt : .openMedia,
                    mediaId: hit.mediaId,
                    title: hit.title,
                    subtitle: hit.excerpt.isEmpty ? (isScene ? "字幕对白匹配" : "媒体库元数据匹配") : hit.excerpt,
                    category: isScene ? "对白场景" : "匹配影片",
                    posterPath: posterPath,
                    startMs: hit.timestampMs
                )
            )
        }

        return AgentToolOutcome(
            success: true,
            summary: scenes.isEmpty ? "未匹配到“\(query)”相关对白或场景" : "匹配到 \(scenes.count) 条对白/场景记录",
            output: AnyCodableValue.wrappingObject(["count": scenes.count, "scenes": scenes]),
            resultItems: resultItems
        )
    }

    // MARK: 7. 智能合集

    private func listCollections() async throws -> AgentToolOutcome {
        let list = try await intelligenceStore.smartCollections.fetchAll()
        var resultItems: [AgentResultItem] = []
        var seenIds: Set<String> = []
        for collection in list {
            for mediaId in collection.mediaIds.prefix(4) {
                guard seenIds.insert(mediaId).inserted,
                      let media = try await mediaRepository.findById(mediaId) else {
                    continue
                }
                resultItems.append(Self.resultItem(media, hasWatched: false, categoryOverride: collection.name))
            }
        }
        return AgentToolOutcome(
            success: true,
            summary: list.isEmpty ? "暂无已创建的智能合集" : "共有 \(list.count) 个智能合集",
            output: AnyCodableValue.wrappingObject([
                "count": list.count,
                "collections": list.map { item -> [String: Any] in
                    ["id": item.id, "name": item.name, "query": item.query, "itemCount": item.mediaIds.count]
                },
            ]),
            resultItems: Array(resultItems.prefix(12))
        )
    }

    // MARK: 7.5. 持久化观影记忆

    private func rememberPreference(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let action = Self.trimmed(args["action"]).lowercased()
        let key = Self.trimmed(args["key"])
        let content = Self.trimmed(args["content"])
        let category = Self.trimmed(args["category"])

        switch action {
        case "save":
            let resolvedKey = key.isEmpty ? "观影偏好" : key
            guard !content.isEmpty else {
                return AgentToolOutcome(
                    success: false,
                    summary: "请提供要记住的偏好内容（content）",
                    output: ["error": .string("missing_content")]
                )
            }
            let saved = try await memoryStore.saveLocal(
                key: resolvedKey,
                content: content,
                category: category.isEmpty ? "preference" : category,
                mode: Self.trimmed(args["mode"])
            )
            return AgentToolOutcome(
                success: true,
                summary: "已记住「\(saved.key)」：\(saved.content)",
                output: AnyCodableValue.wrappingObject([
                    "action": "save",
                    "key": saved.key,
                    "content": saved.content,
                    "category": saved.category,
                ])
            )

        case "delete":
            guard !key.isEmpty else {
                return AgentToolOutcome(
                    success: false,
                    summary: "请指定要删除的记忆键名（key）",
                    output: ["error": .string("missing_key")]
                )
            }
            let deleted = try await memoryStore.deleteLocal(key: key)
            return AgentToolOutcome(
                success: deleted,
                summary: deleted ? "已忘记记忆「\(key)」" : "未找到名为「\(key)」的已保存记忆",
                output: AnyCodableValue.wrappingObject(["action": "delete", "key": key, "deleted": deleted])
            )

        case "list":
            let entries = try await memoryStore.listAll(limit: 30)
            let payload: [[String: Any]] = entries.map {
                ["key": $0.key, "content": $0.content, "category": $0.category]
            }
            return AgentToolOutcome(
                success: true,
                summary: entries.isEmpty ? "当前还没有手动保存的长期观影偏好" : "已保存的长期观影偏好：\n" + entries.map { "· \($0.key)：\($0.content)" }.joined(separator: "\n"),
                output: AnyCodableValue.wrappingObject(["action": "list", "count": entries.count, "entries": payload])
            )
        default:
            return AgentToolOutcome(success: false, summary: "请选择保存、查看或忘记偏好。", output: ["error": .string("invalid_action")])
        }
    }

    // MARK: 8–10. 写操作提案

    private static func proposalOutput(_ plan: AgentPlan) -> [String: AnyCodableValue] {
        [
            "planId": .string(plan.id),
            "operation": .string(plan.operation.rawValue),
            "itemCount": .int(plan.preview.count),
            "requiresApproval": .bool(true),
        ]
    }

    private func proposeSmartCollection(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let collectionName = Self.trimmed(args["collectionName"])
        let query = args["query"] == nil ? collectionName : Self.trimmed(args["query"])
        let plan = try await planService.plan(
            .smartCollection,
            query: query,
            collectionName: collectionName.isEmpty ? nil : collectionName,
            selectedIds: args["mediaIds"]?.stringListValue
        )
        return AgentToolOutcome(
            success: true,
            summary: "已生成「\(plan.title)」审批计划（\(plan.preview.count) 项）",
            output: Self.proposalOutput(plan),
            plan: plan
        )
    }

    private func proposeFixMetadata(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let plan = try await planService.plan(.rematchMetadata, query: Self.trimmed(args["query"]))
        return AgentToolOutcome(
            success: true,
            summary: "已生成元数据修正审批计划（\(plan.preview.count) 项）",
            output: Self.proposalOutput(plan),
            plan: plan
        )
    }

    private func proposeLibraryMaintenance(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let action = Self.trimmed(args["action"]).lowercased()
        let operation: AgentPlanOperation
        switch action {
        case "subtitles": operation = .batchSubtitles
        case "reindex": operation = .rebuildIntelligenceIndex
        default: operation = .namingDryRun
        }
        let plan = try await planService.plan(operation, query: Self.trimmed(args["query"]))
        return AgentToolOutcome(
            success: true,
            summary: "已生成「\(plan.title)」审批计划（\(plan.preview.count) 项）",
            output: Self.proposalOutput(plan),
            plan: plan
        )
    }

    // MARK: 11–13. 可执行动作与来源工具

    private func playMedia(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let mediaId = Self.trimmed(args["mediaId"])
        let query = Self.trimmed(args["query"])
        let seasonNumber = args["seasonNumber"]?.intValue
        let episodeNumber = args["episodeNumber"]?.intValue
        let fromStart = args["fromStart"]?.boolValue == true

        let targets = try await resolveTargets(mediaId: mediaId, query: query, fallbackToRecent: true)
        if targets.count > 1 { return Self.requestSelection(targets, action: "播放", args: args) }
        guard let media = targets.first else {
            return AgentToolOutcome(
                success: false,
                summary: Self.missingMedia(mediaId, query, fallback: "当前没有找到可续播或可播放的影片"),
                output: ["error": .string("not_found"), "query": .string(query)]
            )
        }

        let allProgress = try await progressRepository.getAllProgress()
        var chosenEpisode: Episode?
        var resumeMs: Int?

        let episodeId = Self.trimmed(args["episodeId"])
        let episodes = media.type == .tv ? try await episodeRepository?.fetchEpisodes(showId: media.id) ?? [] : []
        if !episodeId.isEmpty || seasonNumber != nil || episodeNumber != nil {
            let matches = episodes.filter { ep in
                (episodeId.isEmpty || ep.id == episodeId)
                    && (seasonNumber == nil || ep.seasonNumber == seasonNumber)
                    && (episodeNumber == nil || ep.episodeNumber == episodeNumber)
            }
            guard let episode = matches.first else {
                return AgentToolOutcome(
                    success: false, summary: "《\(media.title)》没有找到指定的季或集，请核对后再试。",
                    output: ["error": .string("episode_not_found")]
                )
            }
            if seasonNumber == nil, Set(matches.map(\.seasonNumber)).count > 1 {
                return AgentToolOutcome(
                    success: false, summary: "《\(media.title)》有多季包含这一集，请同时指定季和集。",
                    output: ["error": .string("ambiguous_episode")]
                )
            }
            chosenEpisode = episode
            if !fromStart, let progress = allProgress[episode.id], progress.hasResumePoint {
                resumeMs = progress.positionMs
            }
        } else if let pick = PlayerEpisodeSelection.episodeToOpen(episodes: episodes, progressByMediaId: allProgress) {
            chosenEpisode = pick.episode
            if !fromStart { resumeMs = pick.resumeMs }
        }
        if chosenEpisode == nil && !fromStart, let prog = allProgress[media.id], prog.hasResumePoint {
            resumeMs = prog.positionMs
        }

        if !fromStart, let startMs = args["startMs"]?.intValue, startMs >= 0 { resumeMs = startMs }

        var subtitleParts: [String] = []
        if let ep = chosenEpisode {
            subtitleParts.append(String(format: "S%02dE%02d", ep.seasonNumber, ep.episodeNumber))
        }
        if let resumeMs, resumeMs > 0 {
            subtitleParts.append("续播 \(PlayerFormatting.formatDuration(milliseconds: resumeMs))")
        } else {
            subtitleParts.append("立即播放")
        }

        var item = AgentResultItem(
            action: .playAt,
            mediaId: media.id,
            title: media.title,
            subtitle: subtitleParts.joined(separator: " · "),
            category: media.type == .tv ? "剧集" : "电影",
            posterPath: media.posterPath,
            startMs: fromStart ? 0 : (resumeMs ?? 0)
        )
        var meta = item.metadata
        meta["autoPlay"] = "true"
        meta["isFavorite"] = String(media.isFavorite)
        if let ep = chosenEpisode {
            meta["episodeId"] = ep.id
            meta["seasonNumber"] = String(ep.seasonNumber)
            meta["episodeNumber"] = String(ep.episodeNumber)
        }
        item.metadata = meta

        var payload: [String: Any] = [
            "action": "play_media",
            "mediaId": media.id,
            "title": media.title,
            "type": media.type.rawValue,
            "startMs": fromStart ? 0 : (resumeMs ?? 0),
        ]
        if let ep = chosenEpisode {
            payload["episodeId"] = ep.id
            payload["seasonNumber"] = ep.seasonNumber
            payload["episodeNumber"] = ep.episodeNumber
        }
        let summaryLabel = chosenEpisode.map { "\(media.title) \(String(format: "S%02dE%02d", $0.seasonNumber, $0.episodeNumber))" } ?? media.title
        return AgentToolOutcome(
            success: true,
            summary: "正在为你播放《\(summaryLabel)》",
            output: AnyCodableValue.wrappingObject(payload),
            resultItems: [item]
        )
    }

    private func toggleFavorite(_ args: [String: AnyCodableValue]) async throws -> AgentToolOutcome {
        let mediaId = Self.trimmed(args["mediaId"])
        let query = Self.trimmed(args["query"])
        let targets = try await resolveTargets(mediaId: mediaId, query: query, fallbackToRecent: false)
        if targets.count > 1 {
            return Self.requestSelection(targets, action: args["favorite"]?.boolValue == false ? "取消收藏" : "收藏", args: args)
        }
        guard let media = targets.first else {
            return AgentToolOutcome(
                success: false,
                summary: Self.missingMedia(mediaId, query, fallback: "请告诉我要收藏或取消收藏哪部影片"),
                output: ["error": .string("not_found"), "query": .string(query)]
            )
        }

        let targetState = args["favorite"]?.boolValue ?? !media.isFavorite
        try await mediaRepository.setFavorite(id: media.id, isFavorite: targetState)
        var item = Self.resultItem(
            media,
            hasWatched: false,
            subtitleOverride: targetState ? "已加入收藏" : "已取消收藏"
        )
        var meta = item.metadata
        meta["didToggleFavorite"] = "true"
        meta["isFavorite"] = targetState ? "true" : "false"
        item.metadata = meta

        return AgentToolOutcome(
            success: true,
            summary: targetState ? "已将《\(media.title)》加入收藏" : "已取消收藏《\(media.title)》",
            output: AnyCodableValue.wrappingObject([
                "action": "toggle_favorite",
                "mediaId": media.id,
                "title": media.title,
                "isFavorite": targetState,
            ]),
            resultItems: [item]
        )
    }

    private func listSources() async -> AgentToolOutcome {
        guard let config = configProvider?() else {
            return AgentToolOutcome(
                success: true,
                summary: "当前未传入片源配置上下文",
                output: AnyCodableValue.wrappingObject(["count": 0, "sources": []])
            )
        }

        var items: [[String: Any]] = []
        var seenTypes: Set<String> = []

        for source in config.resourceSources where source.enabled {
            seenTypes.insert(source.type.rawValue)
            items.append([
                "id": source.id,
                "name": source.name.isEmpty ? source.type.label : source.name,
                "type": source.type.rawValue,
                "typeLabel": source.type.label,
                "endpoint": Self.sanitizeEndpoint(source.endpoint),
                "importedCount": source.importedPaths.count,
                "importedPaths": Array(source.importedPaths.prefix(5)),
            ])
        }

        if !config.smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !seenTypes.contains("smb") {
            items.append([
                "name": "默认 SMB",
                "type": "smb",
                "typeLabel": "SMB",
                "endpoint": Self.sanitizeEndpoint(config.smbHost),
                "importedCount": config.smbShare.isEmpty ? 0 : 1,
            ])
        }
        if !config.webdavUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !seenTypes.contains("webdav") {
            items.append([
                "name": "默认 WebDAV",
                "type": "webdav",
                "typeLabel": "WebDAV",
                "endpoint": Self.sanitizeEndpoint(config.webdavUrl),
            ])
        }
        if !config.openlistUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !seenTypes.contains("openlist") {
            items.append([
                "name": "默认 OpenList",
                "type": "openlist",
                "typeLabel": "OpenList",
                "endpoint": Self.sanitizeEndpoint(config.openlistUrl),
            ])
        }
        if !config.embyUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !seenTypes.contains("emby") {
            items.append([
                "name": "默认 Emby",
                "type": "emby",
                "typeLabel": "Emby",
                "endpoint": Self.sanitizeEndpoint(config.embyUrl),
            ])
        }
        if !config.selectedFolders.isEmpty {
            items.append([
                "name": "本地文件夹",
                "type": "local",
                "typeLabel": "本地目录",
                "endpoint": "\(config.selectedFolders.count) 个目录",
                "importedCount": config.selectedFolders.count,
                "importedPaths": config.selectedFolders.prefix(5).map { ($0 as NSString).lastPathComponent },
            ])
        }

        return AgentToolOutcome(
            success: true,
            summary: items.isEmpty ? "尚未配置任何片源" : "已接入 \(items.count) 个数据源",
            output: AnyCodableValue.wrappingObject(["count": items.count, "sources": items])
        )
    }

    /// 为大模型生成紧凑的实时媒体库概况快照（仅摘要计数、最近续播与已接入源类型，不含敏感信息）。
    private static func inferredScore(_ media: Media, scores: [String: Double], explicit: Set<String>, requested: String) -> Double {
        let score = scores.reduce(0.0) { total, pair in
            let (genre, weight) = pair
            guard !explicit.contains(genre), genre != requested,
                  media.genres.contains(where: { $0.contains(genre) }) else { return total }
            return total + weight
        }
        return min(4, max(-4, score))
    }

    private func viewingProfile(media: [Media], progress: [String: PlaybackProgress]) async -> AgentViewingProfile {
        guard await learning.enabled() else { return AgentViewingProfile() }
        let parents = (try? await progressRepository.progressEpisodeParents()) ?? [:]
        return AgentViewingProfile(media: media, progress: progress, episodeParents: parents)
    }

    func viewingProfileSummary() async -> String {
        guard let media = try? await rawMedia(), let progress = try? await progressRepository.getAllProgress() else { return "" }
        let profile = await viewingProfile(media: media, progress: progress)
        return profile.summary()
    }

    public func buildLiveLibraryContext() async -> String {
        guard let raw = try? await rawMedia() else { return "" }
        let dedup = await deduplicated(raw)
        let counts = MediaLibraryBrowser.countByType(dedup)
        let movies = counts[.movie] ?? 0
        let tvShows = counts[.tv] ?? 0
        let favorites = dedup.filter(\.isFavorite).count
        let progressMap = (try? await progressRepository.getAllProgress()) ?? [:]
        let recent = dedup
            .compactMap { media -> (String, Date)? in
                guard let prog = progressMap[media.id], prog.positionMs > 0 else { return nil }
                return (media.title, prog.updatedAt)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(3)
            .map(\.0)

        var sourceLabels: [String] = []
        if let config = configProvider?() {
            var seen: Set<String> = []
            for s in config.resourceSources where s.enabled {
                if seen.insert(s.type.label).inserted { sourceLabels.append(s.type.label) }
            }
            if !config.selectedFolders.isEmpty, seen.insert("本地目录").inserted {
                sourceLabels.append("本地目录")
            }
        }
        var lines: [String] = [
            "【当前媒体库实时概况】共 \(dedup.count) 部作品（电影 \(movies) · 剧集 \(tvShows) · 收藏 \(favorites)）。",
        ]
        if !recent.isEmpty {
            lines.append("最近观看：\(recent.joined(separator: "、"))。")
        }
        if !sourceLabels.isEmpty {
            lines.append("已接入片源：\(sourceLabels.joined(separator: "、"))。")
        }
        return lines.joined(separator: "\n")
    }

    private static func missingMedia(_ id: String, _ query: String, fallback: String) -> String {
        guard id.isEmpty else { return "这部影片已不在片库中，请重新搜索。" }
        return query.isEmpty ? fallback : "未在媒体库中找到《\(query)》"
    }

    /// 播放和收藏只按标题匹配，简介、路径等检索命中不足以确定操作对象。
    private func resolveTargets(mediaId: String, query: String, fallbackToRecent: Bool) async throws -> [Media] {
        if !mediaId.isEmpty {
            guard let item = try await mediaRepository.findById(mediaId) else { return [] }
            return [item]
        }
        let dedup = await deduplicated(try await rawMedia())
        if !query.isEmpty {
            let exact = dedup.filter { $0.title.caseInsensitiveCompare(query) == .orderedSame }
            if !exact.isEmpty { return exact }
            return dedup.filter { $0.title.localizedCaseInsensitiveContains(query) }
        }
        guard fallbackToRecent else { return [] }
        let progressById = try await progressRepository.getAllProgress()
        if let latest = dedup
            .compactMap({ m -> (Media, PlaybackProgress)? in
                guard let p = progressById[m.id], p.hasResumePoint else { return nil }
                return (m, p)
            })
            .max(by: { $0.1.updatedAt < $1.1.updatedAt })?.0 {
            return [latest]
        }
        return MediaLibraryBrowser.recentlyAdded(dedup, limit: 1)
    }

    private static func requestSelection(
        _ matches: [Media], action: String, args: [String: AnyCodableValue]
    ) -> AgentToolOutcome {
        let cards = matches.prefix(10).map { media in
            var item = resultItem(media, hasWatched: false)
            if action == "播放" {
                for key in ["seasonNumber", "episodeNumber"] {
                    if let value = args[key]?.intValue { item.metadata[key] = String(value) }
                }
                if args["fromStart"]?.boolValue == true { item.metadata["fromStart"] = "true" }
            }
            return item
        }
        let limit = cards.count < matches.count ? "，先列出前 \(cards.count) 部" : ""
        return AgentToolOutcome(
            success: false,
            summary: "找到 \(matches.count) 部相符的作品\(limit)。请按下方顺序选择，例如「\(action)第二部」，或给出更完整的片名。",
            output: ["error": .string("ambiguous_media"), "count": .int(matches.count)],
            resultItems: cards
        )
    }

    private static func parseMediaTypeFilter(_ raw: String) -> MediaType? {
        switch raw.lowercased() {
        case "movie", "movies", "电影": return .movie
        case "tv", "show", "shows", "剧集", "电视剧": return .tv
        default: return nil
        }
    }

    private static func detectSourceKind(_ media: Media) -> String {
        let lowerPath = (media.fullPath ?? media.path).lowercased()
        let lowerDetails = (media.detailsJson ?? "").lowercased()
        if lowerPath.hasPrefix("openlist|") || lowerDetails.contains("\"openlist\"") { return "openlist" }
        if lowerPath.hasPrefix("emby://") || lowerDetails.contains("\"emby\"") { return "emby" }
        if lowerPath.hasPrefix("smb://") { return "smb" }
        if lowerPath.hasPrefix("webdav://") || lowerPath.hasPrefix("webdavs://") || lowerPath.hasPrefix("http") { return "webdav" }
        return "local"
    }

    private static func sanitizeEndpoint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if var comp = URLComponents(string: trimmed) {
            comp.user = nil
            comp.password = nil
            comp.query = nil
            comp.fragment = nil
            return comp.string ?? trimmed
        }
        return trimmed
    }
}
