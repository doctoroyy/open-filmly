import Foundation

// MARK: - MediaRepository：扫描入库与剧集合并（对齐 Flutter `MediaRepository`）

public extension MediaRepository {
    /// 写入一条文件系统 / 网络扫描结果，但不抹掉此前 TMDB 匹配已经附加到同一逻辑条目的元数据。
    func upsertScanned(_ media: Media) async throws {
        guard let existing = try await findById(media.id) else {
            try await upsertMedia(media)
            return
        }
        let hasCuratedMetadata = existing.tmdbId != nil
        let merged = Media.fromStored(
            id: media.id,
            title: hasCuratedMetadata ? existing.title : media.title,
            year: (hasCuratedMetadata && !existing.year.isEmpty) ? existing.year : media.year,
            type: media.type.rawValue,
            path: media.path,
            fullPath: media.fullPath,
            posterPath: existing.posterPath,
            rating: existing.rating,
            details: existing.detailsJson ?? media.detailsJson,
            fileHash: existing.fileHash,
            dateAdded: existing.dateAdded,
            lastUpdated: "",
            isFavorite: existing.isFavorite
        )
        try await upsertMedia(merged)
    }

    /// 把同一来源下按路径拆散的剧集行合并到 [canonical]。分集保留各自的物理路径，
    /// 只是统一指向同一个逻辑剧集。返回被移除的冗余剧集行数。
    ///
    /// 判重依据：同来源作用域 + 归一化标题相同（扫描期），或同来源作用域 + TMDB id 相同（元数据补全后）。
    @discardableResult
    func consolidateTvShow(_ canonical: Media, episodeRepository: EpisodeRepository?) async throws -> Int {
        guard canonical.type == .tv else { return 0 }
        let allShows = try await fetchAllMedia().filter { $0.type == .tv }
        return try await consolidate(canonical, among: allShows, episodeRepository: episodeRepository).removedIds.count
    }

    /// 合并同一来源内共享 TMDB id（或归一化标题相同）的全部剧集。元数据补全后调用是安全的。
    @discardableResult
    func consolidateAllTvShows(episodeRepository: EpisodeRepository?) async throws -> Int {
        // 只读一次全量剧集，之后在内存里跟随每次合并的结果更新，避免 O(n²) 次全表读取。
        var current: [String: Media] = [:]
        for show in try await fetchAllMedia() where show.type == .tv {
            current[show.id] = show
        }
        var removed = 0
        // 强条目优先，让只剩季标记的弱 id 被吸收进去。
        for id in current.values.sorted(by: LibraryConsolidation.isStrongerShow).map(\.id) {
            // 前面的合并可能已经删掉这一行。
            guard let show = current[id] else { continue }
            let outcome = try await consolidate(show, among: Array(current.values), episodeRepository: episodeRepository)
            for removedId in outcome.removedIds {
                current[removedId] = nil
            }
            if let merged = outcome.merged {
                current[merged.id] = merged
            }
            removed += outcome.removedIds.count
        }
        return removed
    }

    /// 在给定的剧集集合里找出 [canonical] 的重复行并合并，返回合并后的条目与被删除的 id。
    private func consolidate(
        _ canonical: Media,
        among allShows: [Media],
        episodeRepository: EpisodeRepository?
    ) async throws -> (merged: Media?, removedIds: [String]) {
        guard canonical.type == .tv else { return (nil, []) }
        let canonicalScope = LibraryConsolidation.sourceScope(canonical)
        let canonicalTitle = LibraryConsolidation.normalizedShowTitle(canonical.title)
        let canonicalTmdb = canonical.tmdbId

        let duplicates = allShows.filter { item in
            if item.id == canonical.id { return false }
            if LibraryConsolidation.sourceScope(item) != canonicalScope { return false }
            if !canonicalTitle.isEmpty,
               LibraryConsolidation.normalizedShowTitle(item.title) == canonicalTitle {
                return true
            }
            if let canonicalTmdb, item.tmdbId == canonicalTmdb { return true }
            return false
        }
        if duplicates.isEmpty { return (nil, []) }

        // [canonical].id 作为存活身份（调用方持有该 id），元数据取自组内质量最高的一行。
        let candidates = ([canonical] + duplicates).sorted(by: LibraryConsolidation.isStrongerShow)
        let donor = candidates[0]
        let merged = Media.fromStored(
            id: canonical.id,
            title: LibraryConsolidation.isWeakShowTitle(donor.title) ? canonical.title : donor.title,
            year: !donor.year.isEmpty ? donor.year : canonical.year,
            type: canonical.type.rawValue,
            path: canonical.path,
            fullPath: canonical.fullPath,
            posterPath: donor.posterPath ?? canonical.posterPath,
            rating: donor.rating ?? canonical.rating,
            details: LibraryConsolidation.mergeDetails(donor: donor.detailsJson, canonicalSource: canonical.detailsJson),
            fileHash: donor.fileHash ?? canonical.fileHash,
            dateAdded: !donor.dateAdded.isEmpty ? donor.dateAdded : canonical.dateAdded,
            lastUpdated: "",
            isFavorite: canonical.isFavorite || duplicates.contains(where: \.isFavorite)
        )
        try await upsertMedia(merged)

        for duplicate in duplicates {
            if let episodeRepository {
                let episodes = try await episodeRepository.fetchEpisodes(showId: duplicate.id)
                if !episodes.isEmpty {
                    try await episodeRepository.upsertEpisodes(
                        episodes.map { episode in
                            var moved = episode
                            moved.showId = canonical.id
                            return moved
                        }
                    )
                }
            }
            try await deleteMedia(id: duplicate.id)
        }
        return (merged, duplicates.map(\.id))
    }

    /// 没有海报（即需要补全元数据）的条目 id。
    func idsWithoutPoster() async throws -> [String] {
        try await fetchAllMedia()
            .filter { ($0.posterPath ?? "").isEmpty }
            .map(\.id)
    }

    /// 媒体库内全部条目 id。
    func allIds() async throws -> [String] {
        try await fetchAllMedia().map(\.id)
    }
}

/// 剧集合并用到的判定与合并规则（对齐 Flutter `MediaRepository` 私有方法）。
enum LibraryConsolidation {
    private static let trailingSeasonTokenPattern = try! NSRegularExpression(
        pattern: #"[\s._\-]*(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)\s*$"#,
        options: [.caseInsensitive]
    )
    private static let nonWordPattern = try! NSRegularExpression(
        pattern: #"[^\u4e00-\u9fff\u3400-\u4dbfa-z0-9]+"#
    )
    private static let bareSeasonPattern = try! NSRegularExpression(
        pattern: #"^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$"#,
        options: [.caseInsensitive]
    )
    private static let leftoverSeasonPattern = try! NSRegularExpression(
        pattern: #"(?:^|[\s._\-])(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$"#,
        options: [.caseInsensitive]
    )

    /// 归一化剧名：去掉末尾季标记，让 "Game Of Thrones S01" 与 "Game Of Thrones S05" 合并。
    static func normalizedShowTitle(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        t = replace(trailingSeasonTokenPattern, in: t)
        return replace(nonWordPattern, in: t)
    }

    static func sourceScope(_ media: Media) -> String {
        guard let raw = media.detailsJson, !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = decoded["source"] as? [String: Any] else {
            return "local"
        }
        let kind = string(source["kind"]) ?? "local"
        switch kind {
        case "smb":
            return "smb|\((string(source["host"]) ?? "").lowercased())|\((string(source["share"]) ?? "").lowercased())"
        case "webdav":
            return "webdav|\((string(source["base"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        case "openlist":
            return "openlist|\((string(source["base"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        case "emby":
            return "emby|\((string(source["base"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        default:
            return kind
        }
    }

    static func metadataQuality(_ media: Media) -> Int {
        var score = 0
        if media.tmdbId != nil { score += 100 }
        if !(media.posterPath ?? "").isEmpty { score += 30 }
        if !(media.rating ?? "").isEmpty { score += 10 }
        if !(media.detailsJson ?? "").isEmpty { score += 5 }
        if media.isFavorite { score += 2 }
        return score
    }

    static func isWeakShowTitle(_ title: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        let range = NSRange(location: 0, length: (t as NSString).length)
        if bareSeasonPattern.firstMatch(in: t, range: range) != nil { return true }
        return leftoverSeasonPattern.firstMatch(in: t, range: range) != nil
    }

    /// 排序谓词：元数据质量高者在前，其次标题不弱者在前，最后按 id 升序。
    static func isStrongerShow(_ a: Media, _ b: Media) -> Bool {
        let qa = metadataQuality(a)
        let qb = metadataQuality(b)
        if qa != qb { return qa > qb }
        let aWeak = isWeakShowTitle(a.title)
        let bWeak = isWeakShowTitle(b.title)
        if aWeak != bWeak { return !aWeak }
        return a.id < b.id
    }

    /// 以 donor 的元数据为底，保留 canonical 的播放来源 `source`。
    static func mergeDetails(donor: String?, canonicalSource: String?) -> String? {
        let donorMap = jsonObject(donor)
        let sourceMap = jsonObject(canonicalSource)
        if donorMap == nil, sourceMap == nil { return donor ?? canonicalSource }
        var merged = donorMap ?? [:]
        if let source = sourceMap?["source"], !(source is NSNull) {
            merged["source"] = source
        }
        return encode(merged) ?? donor ?? canonicalSource
    }

    /// 把 [previous] 里的播放来源 `source` 保留到新抓取的 TMDB 详情 [fresh] 中。
    static func preservingSource(from previous: String?, into fresh: String) -> String {
        guard let source = jsonObject(previous)?["source"], !(source is NSNull),
              var freshMap = jsonObject(fresh) else {
            return fresh
        }
        freshMap["source"] = source
        return encode(freshMap) ?? fresh
    }

    static func jsonObject(_ raw: String?) -> [String: Any]? {
        guard let raw, !raw.isEmpty, let data = raw.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func encode(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    private static func replace(_ regex: NSRegularExpression, in text: String) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: ""
        )
    }
}

// MARK: - 网络源导入结果

/// SMB / WebDAV 目录导入完成后的统计（对齐 Flutter `SmbLibraryImportResult` / `WebDavLibraryImportResult`）。
///
/// `importedItems`、`tvCount` 都是按「视频文件」计数的，与 Flutter 的提示文案口径一致。
public struct NetworkLibraryImportResult: Equatable, Sendable {
    public let scannedFiles: Int
    public let importedItems: Int
    public let movieCount: Int
    public let tvCount: Int
    public let episodeCount: Int
    public let rootPath: String
    public let mediaIds: [String]

    public init(
        scannedFiles: Int,
        importedItems: Int,
        movieCount: Int,
        tvCount: Int,
        episodeCount: Int,
        rootPath: String,
        mediaIds: [String]
    ) {
        self.scannedFiles = scannedFiles
        self.importedItems = importedItems
        self.movieCount = movieCount
        self.tvCount = tvCount
        self.episodeCount = episodeCount
        self.rootPath = rootPath
        self.mediaIds = mediaIds
    }
}

public enum LibraryImportError: Error, LocalizedError, Sendable {
    case smbNotConnected
    case webDavNotConnected
    case openListNotConnected
    case embyNotConnected

    public var errorDescription: String? {
        switch self {
        case .smbNotConnected: return "SMB 连接尚未建立"
        case .webDavNotConnected: return "WebDAV 连接尚未建立"
        case .openListNotConnected: return "OpenList 连接尚未建立"
        case .embyNotConnected: return "Emby 未连接"
        }
    }
}

/// 导入过程里累积统计并落库的共用逻辑。
private struct ImportAccumulator {
    var scannedFiles = 0
    var importedItems = 0
    var movieCount = 0
    var tvCount = 0
    var episodeCount = 0
    var mediaIds: [String] = []
    var scannedShows: [String: Media] = [:]

    mutating func record(
        _ entry: LibraryEntry,
        mediaRepository: MediaRepository,
        episodeRepository: EpisodeRepository?
    ) async throws {
        scannedFiles += 1
        try await mediaRepository.upsertScanned(entry.media)
        importedItems += 1
        mediaIds.append(entry.media.id)

        if let episode = entry.episode, let episodeRepository {
            try await episodeRepository.upsertEpisode(episode)
            episodeCount += 1
        }

        switch entry.media.type {
        case .movie:
            movieCount += 1
        case .tv:
            tvCount += 1
            scannedShows[entry.media.id] = entry.media
        case .unknown:
            break
        }
    }

    func consolidate(mediaRepository: MediaRepository, episodeRepository: EpisodeRepository?) async throws {
        for show in scannedShows.values {
            try await mediaRepository.consolidateTvShow(show, episodeRepository: episodeRepository)
        }
    }
}

// MARK: - SMB 目录导入

/// 递归把当前 SMB 会话下的视频文件导入媒体库（对齐 Flutter `SmbLibraryImportService`）。
public final class SmbLibraryImportService: Sendable {
    private let smb: SmbService
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository?

    public init(smb: SmbService, mediaRepository: MediaRepository, episodeRepository: EpisodeRepository? = nil) {
        self.smb = smb
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
    }

    /// [rootPath] 是包含共享名的服务器路径（`/share` 或 `/share/dir`）。
    public func importFolder(_ rootPath: String) async throws -> NetworkLibraryImportResult {
        guard await smb.isConnected, let config = await smb.config else {
            throw LibraryImportError.smbNotConnected
        }

        var accumulator = ImportAccumulator()
        var visited = Set<String>()
        // 显式栈做深度优先遍历，目录顺序与 Flutter 的递归 walk 一致。
        var stack: [String] = [rootPath]
        while let folder = stack.popLast() {
            if !visited.insert(folder).inserted { continue }
            let entries = try await smb.listDirectory(path: folder)
            var subfolders: [String] = []
            for entry in entries {
                if entry.isDirectory {
                    subfolders.append(entry.path)
                    continue
                }
                if !MediaLibraryEntryFactory.isImportableVideo(entry.path) { continue }
                let libraryEntry = MediaLibraryEntryFactory.fromSmbFile(config: config, file: entry)
                try await accumulator.record(
                    libraryEntry,
                    mediaRepository: mediaRepository,
                    episodeRepository: episodeRepository
                )
            }
            stack.append(contentsOf: subfolders.reversed())
        }

        try await accumulator.consolidate(mediaRepository: mediaRepository, episodeRepository: episodeRepository)
        return NetworkLibraryImportResult(
            scannedFiles: accumulator.scannedFiles,
            importedItems: accumulator.importedItems,
            movieCount: accumulator.movieCount,
            tvCount: accumulator.tvCount,
            episodeCount: accumulator.episodeCount,
            rootPath: rootPath,
            mediaIds: accumulator.mediaIds
        )
    }
}

// MARK: - WebDAV 目录导入

/// 递归把 WebDAV 目录下的视频文件导入媒体库（对齐 Flutter `WebDavLibraryImportService`）。
public final class WebDavLibraryImportService: Sendable {
    private let dav: WebDavService
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository?

    public init(dav: WebDavService, mediaRepository: MediaRepository, episodeRepository: EpisodeRepository? = nil) {
        self.dav = dav
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
    }

    /// [rootPath] 是相对 WebDAV 根地址的目录路径（`/` 或 `/Movies/`）。
    public func importFolder(_ rootPath: String) async throws -> NetworkLibraryImportResult {
        // 条目 id 与 `source.base` 都用用户填写的原始地址，和 Flutter 保持一致。
        let baseUrl = dav.config.baseUrl

        var accumulator = ImportAccumulator()
        var visited = Set<String>()
        var stack: [String] = [rootPath]
        while let dirPath = stack.popLast() {
            if !visited.insert(dirPath).inserted { continue }
            let entries = try await dav.listDir(dirPath)
            var subfolders: [String] = []
            for entry in entries {
                if entry.isDirectory {
                    subfolders.append(entry.path)
                    continue
                }
                if !MediaLibraryEntryFactory.isImportableVideo(entry.path) { continue }
                let libraryEntry = MediaLibraryEntryFactory.fromWebDavFile(
                    baseUrl: baseUrl,
                    relativePath: entry.path
                )
                try await accumulator.record(
                    libraryEntry,
                    mediaRepository: mediaRepository,
                    episodeRepository: episodeRepository
                )
            }
            stack.append(contentsOf: subfolders.reversed())
        }

        try await accumulator.consolidate(mediaRepository: mediaRepository, episodeRepository: episodeRepository)
        return NetworkLibraryImportResult(
            scannedFiles: accumulator.scannedFiles,
            importedItems: accumulator.importedItems,
            movieCount: accumulator.movieCount,
            tvCount: accumulator.tvCount,
            episodeCount: accumulator.episodeCount,
            rootPath: rootPath,
            mediaIds: accumulator.mediaIds
        )
    }
}

// MARK: - OpenList 目录导入

/// 递归把 OpenList 目录下的视频文件导入媒体库。
public final class OpenListLibraryImportService: Sendable {
    private let openList: OpenListService
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository?

    public init(openList: OpenListService, mediaRepository: MediaRepository, episodeRepository: EpisodeRepository? = nil) {
        self.openList = openList
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
    }

    /// [rootPath] 是相对 OpenList 根地址的目录路径（`/` 或 `/Movies/`）。
    public func importFolder(_ rootPath: String) async throws -> NetworkLibraryImportResult {
        let baseUrl = openList.config.normalizedBaseUrl
        guard !baseUrl.isEmpty else {
            throw LibraryImportError.openListNotConnected
        }

        var accumulator = ImportAccumulator()
        var visited = Set<String>()
        var stack: [String] = [OpenListService.normalizeDirPath(rootPath)]
        while let dirPath = stack.popLast() {
            if !visited.insert(dirPath).inserted { continue }
            let entries = try await openList.listDir(dirPath)
            var subfolders: [String] = []
            for entry in entries {
                if entry.isDirectory {
                    subfolders.append(OpenListService.normalizeDirPath(entry.path))
                    continue
                }
                if !MediaLibraryEntryFactory.isImportableVideo(entry.path) { continue }
                let libraryEntry = MediaLibraryEntryFactory.fromOpenListFile(
                    baseUrl: baseUrl,
                    relativePath: entry.path
                )
                try await accumulator.record(
                    libraryEntry,
                    mediaRepository: mediaRepository,
                    episodeRepository: episodeRepository
                )
            }
            stack.append(contentsOf: subfolders.reversed())
        }

        try await accumulator.consolidate(mediaRepository: mediaRepository, episodeRepository: episodeRepository)
        return NetworkLibraryImportResult(
            scannedFiles: accumulator.scannedFiles,
            importedItems: accumulator.importedItems,
            movieCount: accumulator.movieCount,
            tvCount: accumulator.tvCount,
            episodeCount: accumulator.episodeCount,
            rootPath: rootPath,
            mediaIds: accumulator.mediaIds
        )
    }
}

// MARK: - Emby / Jellyfin 媒体库导入

/// Emby / Jellyfin 媒体库导入统计（对齐 Flutter `EmbyImportResult`）。
public struct EmbyImportResult: Equatable, Sendable {
    public let movieCount: Int
    public let tvCount: Int
    public let episodeCount: Int
    public let mediaIds: [String]

    public init(movieCount: Int, tvCount: Int, episodeCount: Int, mediaIds: [String]) {
        self.movieCount = movieCount
        self.tvCount = tvCount
        self.episodeCount = episodeCount
        self.mediaIds = mediaIds
    }

    public var importedItems: Int { movieCount + tvCount }
}

/// 把 Emby / Jellyfin 服务器的电影与剧集（含分集）导入本地媒体库。
/// 条目保留 `emby` 来源，播放时再用有效令牌拼出串流地址。
public final class EmbyLibraryImportService: Sendable {
    private let emby: EmbyService
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository?

    public init(emby: EmbyService, mediaRepository: MediaRepository, episodeRepository: EpisodeRepository? = nil) {
        self.emby = emby
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
    }

    /// [baseUrl] 是用户填写的原始服务器地址（写入条目 id 与 `source.base`）。
    public func importLibrary(session: EmbySession, baseUrl: String) async throws -> EmbyImportResult {
        var movieCount = 0
        var tvCount = 0
        var episodeCount = 0
        var mediaIds: [String] = []

        let items = try await emby.fetchLibrary(session: session)
        for item in items {
            if item.id.isEmpty { continue }
            let isSeries = item.type == "Series"
            let media = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
                baseUrl: baseUrl,
                itemId: item.id,
                title: item.name,
                year: item.productionYear.map(String.init) ?? "",
                isSeries: isSeries,
                posterUrl: item.hasPrimaryImage ? emby.primaryImageUrl(session: session, itemId: item.id) : nil,
                overview: item.overview
            )
            try await mediaRepository.upsertMedia(media)
            mediaIds.append(media.id)

            if isSeries {
                tvCount += 1
                if let episodeRepository {
                    episodeCount += try await importEpisodes(
                        session: session,
                        seriesId: item.id,
                        showMediaId: media.id,
                        episodeRepository: episodeRepository
                    )
                }
            } else {
                movieCount += 1
            }
        }

        return EmbyImportResult(
            movieCount: movieCount,
            tvCount: tvCount,
            episodeCount: episodeCount,
            mediaIds: mediaIds
        )
    }

    private func importEpisodes(
        session: EmbySession,
        seriesId: String,
        showMediaId: String,
        episodeRepository: EpisodeRepository
    ) async throws -> Int {
        let episodes = try await emby.fetchEpisodes(session: session, seriesId: seriesId)
        let mapped = episodes
            .filter { !$0.id.isEmpty }
            .map { ep in
                MediaLibraryEntryFactory.fromEmbyEpisode(
                    showId: showMediaId,
                    itemId: ep.id,
                    seasonNumber: ep.seasonNumber ?? 0,
                    episodeNumber: ep.episodeNumber ?? 0,
                    title: ep.name
                )
            }
        try await episodeRepository.upsertEpisodes(mapped)
        return mapped.count
    }
}

// MARK: - TMDB 元数据补全

/// 元数据补全统计（对齐 Flutter `LibraryMetadataSyncResult`）。
public struct LibraryMetadataSyncResult: Equatable, Sendable {
    public let requestedItems: Int
    public let updatedItems: Int
    public let failedItems: Int
    /// 因为还在「匹配失败」的退避期内而没有请求 TMDB 的条目数（见 `MetadataMatchMemory`）。
    public let skippedItems: Int
    /// 这一轮被提前终止的原因（API Key 无效、连续网络错误）；正常跑完为 `nil`。
    /// 提前终止时没来得及处理的条目计入 `failedItems`，但不会记成「匹配失败」。
    public let abortReason: String?

    public init(
        requestedItems: Int,
        updatedItems: Int,
        failedItems: Int,
        skippedItems: Int = 0,
        abortReason: String? = nil
    ) {
        self.requestedItems = requestedItems
        self.updatedItems = updatedItems
        self.failedItems = failedItems
        self.skippedItems = skippedItems
        self.abortReason = abortReason
    }
}

/// 用 TMDB 元数据补全媒体库条目（对齐 Flutter `LibraryMetadataSyncService.enrichByIds`）：
/// 1. 已解锁且配置了模型时，先让 AI 从文件名 / 路径识别更准确的搜索片名；
/// 2. 用 AI 片名搜索 TMDB，搜不到再回退到原始标题；
/// 3. 写回时保留条目原有的播放来源 `source`。
public final class LibraryMetadataSyncService: Sendable {
    /// 抓到海报后预热磁盘缓存用的回调（测试里换成空实现，避免真的去下载图片）。
    public typealias PosterPrefetcher = @Sendable (URL) async -> Void

    let mediaRepository: MediaRepository
    let episodeRepository: EpisodeRepository?
    let tmdb: TmdbMetadataService
    let offlineCatalog: OfflineMetadataCatalog?
    let freeFallbackProvider: FreePublicMetadataProvider?
    let posterPrefetcher: PosterPrefetcher

    public init(
        mediaRepository: MediaRepository,
        episodeRepository: EpisodeRepository? = nil,
        tmdb: TmdbMetadataService,
        offlineCatalog: OfflineMetadataCatalog? = nil,
        freeFallbackProvider: FreePublicMetadataProvider? = nil,
        posterPrefetcher: PosterPrefetcher? = nil
    ) {
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
        self.tmdb = tmdb
        self.offlineCatalog = offlineCatalog
        self.freeFallbackProvider = freeFallbackProvider
        self.posterPrefetcher = posterPrefetcher ?? { url in
            await FilmlyImageCache.shared.prefetch(urls: [url])
        }
    }

    /// 为指定条目逐个补全元数据，不看也不写「匹配失败」记忆。
    /// 需要失败记忆、分批进度回调或与库内整理互斥时，用 `enrich(mediaIds:apiKey:llmClient:aiEntitled:options:)`。
    public func enrichByIds(
        mediaIds: [String],
        apiKey: String,
        llmClient: LlmClient? = nil,
        aiEntitled: Bool = true
    ) async throws -> LibraryMetadataSyncResult {
        try await enrich(
            mediaIds: mediaIds,
            apiKey: apiKey,
            llmClient: llmClient,
            aiEntitled: aiEntitled,
            options: MetadataEnrichOptions()
        )
    }

    // MARK: AI 片名识别（对齐 Flutter `IntelligentNameRecognizer`）

    struct NameRecognition {
        let cleanTitle: String
        let year: String?
        let confidence: Double
    }

    /// 从文件名与路径中识别干净的影视标题；任何异常都静默返回 nil，回退到本地正则解析。
    static func recognizeName(
        filename: String,
        filePath: String?,
        llmClient: LlmClient
    ) async -> NameRecognition? {
        let pathLine = filePath.map { "文件路径：\($0)" } ?? ""
        let prompt = """
        你是一个专业的电影和电视剧识别专家。请分析以下信息并识别真实的媒体内容：

        原始文件名：\(filename)
        \(pathLine)

        任务：
        1. 识别文件名/路径中的真实电影或电视剧名称
        2. 判断是电影（movie）还是电视剧（tv）
        3. 提取发行年份（如果有）
        4. 提供用于 TMDB 搜索的最佳标题（优先英文原名）

        判断规则：
        - 包含 S01E01、Season、Episode、季、集 等格式通常是电视剧
        - 只有年份但无季集信息通常是电影
        - 如果能识别出这是某部知名影视作品，直接给出其官方标题

        请以JSON格式回复（不要包含markdown代码块标记）：
        {
          "cleanTitle": "用于TMDB搜索的标题（优先英文原名，如 Stranger Things）",
          "mediaType": "movie|tv|unknown",
          "year": "首播/上映年份（可选，字符串）",
          "confidence": 0.85
        }

        重要：
        - 移除技术信息：720p、1080p、4K、x264、x265、HEVC、DTS、AAC、BluRay、WEB-DL等
        - 移除发布组信息
        - "怪奇物语" = "Stranger Things"，优先返回英文原名以提高 TMDB 搜索准确度
        - 保持标题完整性，不要截断
        """

        do {
            let response = try await llmClient.complete(
                LlmRequest(
                    messages: [LlmMessage(role: .user, text: prompt)],
                    temperature: 0.1,
                    maxOutputTokens: 256,
                    jsonMode: true
                )
            )
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return nil }

            // 兼容清理可能出现的 Markdown 代码块包裹。
            let cleanText = text
                .replacingOccurrences(of: #"```json\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"```\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = cleanText.data(using: .utf8),
                  let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }

            let title = (parsed["cleanTitle"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? filename
            let year: String?
            if let s = parsed["year"] as? String {
                year = s
            } else if let n = parsed["year"] as? NSNumber {
                year = n.stringValue
            } else {
                year = nil
            }
            return NameRecognition(
                cleanTitle: title,
                year: year,
                confidence: (parsed["confidence"] as? NSNumber)?.doubleValue ?? 0.5
            )
        } catch {
            return nil
        }
    }
}
