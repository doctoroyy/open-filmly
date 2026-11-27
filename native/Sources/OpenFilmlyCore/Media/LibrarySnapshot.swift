import Foundation

/// 媒体库只读快照：一次全量加载后算好的去重列表、互斥货架归类与各类计数。
///
/// 对应 Flutter 侧 `libraryCountsProvider` / `libraryShelfCountsProvider` /
/// `featuredMoviesProvider` / `featuredTvProvider` / `recentMediaProvider` /
/// `favoritesProvider` / `episodeCountProvider` / `mediaBrowseProvider` 这组 provider 的合集，
/// 保证首页、分类海报墙、侧边栏与「我的」页用的是同一份口径。
public struct LibrarySnapshot: Sendable {
    /// 首次构建完成前为 `false`（界面据此显示加载态，而不是误闪空库引导）。
    public private(set) var isLoaded = false
    /// 未去重的原始行。
    public private(set) var rawMedia: [Media] = []
    /// 同剧去重后的列表（所有浏览 / 计数的基础集合）。
    public private(set) var deduplicated: [Media] = []
    /// 条目 id → 互斥货架。
    public private(set) var shelfByMediaId: [String: LibraryShelf] = [:]
    /// 按 `MediaType` 统计（type 列口径）。
    public private(set) var countsByType: [MediaType: Int] = [:]
    /// 按互斥货架统计。
    public private(set) var countsByShelf: [LibraryShelf: Int] = [:]
    /// 每部剧去重后的集数（海报角标「共 N 集」）。
    public private(set) var episodeCounts: [String: Int] = [:]
    /// 全部收藏，最近入库在前。
    public private(set) var favorites: [Media] = []
    /// 首页「电影」货架：互斥电影货架按入库时间倒序取前 8。
    public private(set) var featuredMovies: [Media] = []
    /// 首页「电视剧」货架：互斥电视剧货架按入库时间倒序取前 8。
    public private(set) var featuredTv: [Media] = []
    /// 首页兜底「最近添加」货架：全库按入库时间倒序取前 12。
    public private(set) var recentlyAdded: [Media] = []

    public init() {}

    /// 首页标题下方「已整理 N 部影音」的 N（去重后的总条目数）。
    public var totalCount: Int { deduplicated.count }

    public func count(for shelf: LibraryShelf) -> Int { countsByShelf[shelf] ?? 0 }

    public func shelf(of media: Media) -> LibraryShelf {
        shelfByMediaId[media.id] ?? LibraryShelfClassifier.classify(media)
    }

    public func episodeCount(forShow showId: String) -> Int { episodeCounts[showId] ?? 0 }

    /// 在去重列表上做筛选 / 搜索 / 排序（等价于 Flutter `MediaRepository.browse`）。
    public func browse(
        type: MediaType? = nil,
        shelf: LibraryShelf? = nil,
        searchTerm: String = "",
        sort: MediaSort = .title,
        limit: Int? = nil,
        genreTerms: [String] = []
    ) -> [Media] {
        MediaLibraryBrowser.browse(
            deduplicated,
            type: type,
            shelf: shelf,
            searchTerm: searchTerm,
            sort: sort,
            limit: limit,
            genreTerms: genreTerms,
            shelfOf: { self.shelf(of: $0) }
        )
    }

    /// 由原始行与每部剧的去重集数构建完整快照。计算量与库大小成正比，应在后台线程调用。
    public static func build(rawMedia: [Media], distinctEpisodeCounts: [String: Int]) -> LibrarySnapshot {
        var snapshot = LibrarySnapshot()
        snapshot.rawMedia = rawMedia
        snapshot.episodeCounts = distinctEpisodeCounts

        let deduplicated = MediaLibraryBrowser.deduplicateShows(
            rawMedia,
            distinctEpisodeCounts: distinctEpisodeCounts
        )
        snapshot.deduplicated = deduplicated

        var shelfByMediaId: [String: LibraryShelf] = [:]
        shelfByMediaId.reserveCapacity(rawMedia.count)
        for media in rawMedia {
            shelfByMediaId[media.id] = LibraryShelfClassifier.classify(media)
        }
        snapshot.shelfByMediaId = shelfByMediaId

        let shelfOf: (Media) -> LibraryShelf = { shelfByMediaId[$0.id] ?? LibraryShelfClassifier.classify($0) }
        snapshot.countsByType = MediaLibraryBrowser.countByType(deduplicated)
        snapshot.countsByShelf = MediaLibraryBrowser.countByShelf(deduplicated, shelfOf: shelfOf)
        snapshot.favorites = MediaLibraryBrowser.favorites(rawMedia)
        snapshot.featuredMovies = MediaLibraryBrowser.browse(
            deduplicated, shelf: .movie, sort: .recentlyAdded, limit: 8, shelfOf: shelfOf
        )
        snapshot.featuredTv = MediaLibraryBrowser.browse(
            deduplicated, shelf: .tv, sort: .recentlyAdded, limit: 8, shelfOf: shelfOf
        )
        snapshot.recentlyAdded = MediaLibraryBrowser.recentlyAdded(deduplicated, limit: 12)
        snapshot.isLoaded = true
        return snapshot
    }
}

// MARK: - 首页「最近播放」取数

public extension PlaybackProgressRepository {
    /// 首页「最近播放」货架与最近播放页共用的列表，逐条对应 Flutter 的
    /// `PlaybackProgressRepository.getContinueWatching(limit: 12)` + `continueWatchingProvider`：
    /// 先取「未看完且进度 ≥ 30 秒」的记录按最近观看倒序截取前 `limit` 条，
    /// 再丢弃在媒体库里找不到条目的记录（例如按分集文件路径记的进度）。
    func fetchResumeShelf(
        mediaRepository: MediaRepository,
        limit: Int = 12
    ) async throws -> [ContinueWatchingItem] {
        let all = try await getAllProgress()
        let surfaced = all.values
            .filter(\.shouldSurface)
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.mediaId < rhs.mediaId
            }
            .prefix(max(0, limit))

        var items: [ContinueWatchingItem] = []
        items.reserveCapacity(surfaced.count)
        for progress in surfaced {
            if let media = try await mediaRepository.findById(progress.mediaId) {
                items.append(ContinueWatchingItem(media: media, progress: progress))
            }
        }
        return items
    }
}
