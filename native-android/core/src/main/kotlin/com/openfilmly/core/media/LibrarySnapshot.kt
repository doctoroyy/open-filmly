package com.openfilmly.core.media

import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress

/**
 * 媒体库只读快照：一次全量加载后算好的去重列表、互斥货架归类与各类计数。
 *
 * 对应 Flutter 侧 `libraryCountsProvider` / `libraryShelfCountsProvider` /
 * `featuredMoviesProvider` / `featuredTvProvider` / `recentMediaProvider` /
 * `favoritesProvider` / `episodeCountProvider` / `mediaBrowseProvider` 这组 provider 的合集，
 * 保证首页、分类海报墙、侧边栏与「我的」页用的是同一份口径。不可变，可跨线程读取。
 */
class LibrarySnapshot private constructor(
    /** 首次构建完成前为 `false`（界面据此显示加载态，而不是误闪空库引导）。 */
    val isLoaded: Boolean,
    /** 未去重的原始行（入库顺序）。 */
    val rawMedia: List<Media>,
    /** 同剧去重后的列表（所有浏览 / 计数的基础集合）。 */
    val deduplicated: List<Media>,
    /** 条目 id → 互斥货架。 */
    val shelfByMediaId: Map<String, LibraryShelf>,
    /** 按 `MediaType` 统计（type 列口径）。 */
    val countsByType: Map<MediaType, Int>,
    /** 按互斥货架统计。 */
    val countsByShelf: Map<LibraryShelf, Int>,
    /** 每部剧去重后的集数（海报角标「共 N 集」）。 */
    val episodeCounts: Map<String, Int>,
    /** 全部收藏，最近入库在前。 */
    val favorites: List<Media>,
    /** 首页「电影」货架：互斥电影货架按入库时间倒序取前 8。 */
    val featuredMovies: List<Media>,
    /** 首页「电视剧」货架：互斥电视剧货架按入库时间倒序取前 8。 */
    val featuredTv: List<Media>,
    /** 首页兜底「最近添加」货架：全库按入库时间倒序取前 12。 */
    val recentlyAdded: List<Media>,
) {
    private val mediaById: Map<String, Media> by lazy(LazyThreadSafetyMode.PUBLICATION) {
        rawMedia.associateBy { it.id }
    }

    /** 首页标题下方「已整理 N 部影音」的 N（去重后的总条目数）。 */
    val totalCount: Int get() = deduplicated.size

    fun count(shelf: LibraryShelf): Int = countsByShelf[shelf] ?: 0

    fun shelfOf(media: Media): LibraryShelf =
        shelfByMediaId[media.id] ?: LibraryShelfClassifier.classify(media)

    fun episodeCount(showId: String): Int = episodeCounts[showId] ?: 0

    /** 按 id 查原始行（未去重）。 */
    fun mediaById(id: String): Media? = mediaById[id]

    /** 在去重列表上做筛选 / 搜索 / 排序（等价于 Flutter `MediaRepository.browse`）。 */
    fun browse(
        type: MediaType? = null,
        shelf: LibraryShelf? = null,
        searchTerm: String = "",
        sort: MediaSort = MediaSort.TITLE,
        limit: Int? = null,
        genreTerms: List<String> = emptyList(),
    ): List<Media> = MediaLibraryBrowser.browse(
        deduplicated,
        type = type,
        shelf = shelf,
        searchTerm = searchTerm,
        sort = sort,
        limit = limit,
        genreTerms = genreTerms,
        shelfOf = ::shelfOf,
    )

    companion object {
        /** 尚未加载的空快照。 */
        val EMPTY = LibrarySnapshot(
            isLoaded = false,
            rawMedia = emptyList(),
            deduplicated = emptyList(),
            shelfByMediaId = emptyMap(),
            countsByType = emptyMap(),
            countsByShelf = emptyMap(),
            episodeCounts = emptyMap(),
            favorites = emptyList(),
            featuredMovies = emptyList(),
            featuredTv = emptyList(),
            recentlyAdded = emptyList(),
        )

        /**
         * 由原始行（入库顺序，见 [MediaRepository.fetchAllRaw]）与每部剧的去重集数构建完整快照。
         * 计算量与库大小成正比，应在后台线程调用。
         */
        fun build(rawMedia: List<Media>, distinctEpisodeCounts: Map<String, Int>): LibrarySnapshot {
            val deduplicated = MediaLibraryBrowser.deduplicateShows(rawMedia, distinctEpisodeCounts)
            val shelfByMediaId = HashMap<String, LibraryShelf>(rawMedia.size * 2)
            for (media in rawMedia) {
                shelfByMediaId[media.id] = LibraryShelfClassifier.classify(media)
            }
            val shelfOf: (Media) -> LibraryShelf = { shelfByMediaId[it.id] ?: LibraryShelfClassifier.classify(it) }
            return LibrarySnapshot(
                isLoaded = true,
                rawMedia = rawMedia,
                deduplicated = deduplicated,
                shelfByMediaId = shelfByMediaId,
                countsByType = MediaLibraryBrowser.countByType(deduplicated),
                countsByShelf = MediaLibraryBrowser.countByShelf(deduplicated, shelfOf),
                episodeCounts = distinctEpisodeCounts,
                favorites = MediaLibraryBrowser.favorites(rawMedia),
                featuredMovies = MediaLibraryBrowser.browse(
                    deduplicated, shelf = LibraryShelf.MOVIE, sort = MediaSort.RECENTLY_ADDED, limit = 8, shelfOf = shelfOf
                ),
                featuredTv = MediaLibraryBrowser.browse(
                    deduplicated, shelf = LibraryShelf.TV, sort = MediaSort.RECENTLY_ADDED, limit = 8, shelfOf = shelfOf
                ),
                recentlyAdded = MediaLibraryBrowser.recentlyAdded(deduplicated, limit = 12),
            )
        }
    }
}

// ── 首页「最近播放」取数 ──

/**
 * 首页「最近播放」货架与最近播放页共用的列表，逐条对应 Flutter 的
 * `PlaybackProgressRepository.getContinueWatching(limit: 12)` + `continueWatchingProvider`：
 * 先取「未看完且进度 ≥ 30 秒」的记录按最近观看倒序截取前 [limit] 条，
 * 再丢弃在媒体库里找不到条目的记录（例如按分集文件路径记的进度）。
 *
 * @param lookup 可选的内存查表（通常传 [LibrarySnapshot.mediaById]）；缺省逐条查库。
 */
suspend fun PlaybackProgressRepository.fetchResumeShelf(
    mediaRepository: MediaRepository,
    limit: Int = 12,
    lookup: ((String) -> Media?)? = null,
): List<ContinueWatchingItem> {
    val surfaced = getAll().values
        .filter { it.shouldSurface }
        .sortedWith(compareByDescending<PlaybackProgress> { it.updatedAtEpochMs }.thenBy { it.mediaId })
        .take(maxOf(0, limit))
    val items = ArrayList<ContinueWatchingItem>(surfaced.size)
    for (progress in surfaced) {
        val media = lookup?.invoke(progress.mediaId) ?: mediaRepository.findById(progress.mediaId) ?: continue
        items += ContinueWatchingItem(media = media, progress = progress)
    }
    return items
}
