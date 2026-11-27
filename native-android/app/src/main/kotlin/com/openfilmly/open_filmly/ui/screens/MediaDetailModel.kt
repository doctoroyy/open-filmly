package com.openfilmly.open_filmly.ui.screens

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.MediaDetailSeason
import com.openfilmly.core.media.TmdbCastMember
import com.openfilmly.core.media.TmdbCreditsErrorKind
import com.openfilmly.core.media.TmdbCreditsFetchException
import com.openfilmly.core.media.TmdbEpisodeDetails
import com.openfilmly.core.media.fetchEpisodeDetailsIfAvailable
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.detailMakeCreditsCache
import com.openfilmly.open_filmly.state.detailMakeSeasonCache
import com.openfilmly.open_filmly.state.detailMakeTmdbService
import com.openfilmly.open_filmly.state.detailRelatedMedia
import com.openfilmly.open_filmly.state.detailSetFavorite
import com.openfilmly.open_filmly.state.detailTmdbApiKey
import com.openfilmly.open_filmly.state.detailTmdbImageBaseUrl
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/** 详情页主体的加载阶段（对应 Flutter `mediaByIdProvider` 的 loading / error / data）。 */
internal sealed interface MediaDetailPhase {
    data object Loading : MediaDetailPhase
    data object Missing : MediaDetailPhase
    data class Failed(val message: String) : MediaDetailPhase
    data object Loaded : MediaDetailPhase
}

/** 剧集列表的加载状态（对应 `episodesByShowProvider`）。 */
internal sealed interface MediaDetailSeasonsState {
    data object Loading : MediaDetailSeasonsState
    data class Failed(val message: String) : MediaDetailSeasonsState
    data class Loaded(val seasons: List<MediaDetailSeason>) : MediaDetailSeasonsState
}

/** 演员表的加载状态（对应 `castProvider`）。 */
internal sealed interface MediaDetailCastState {
    data object Loading : MediaDetailCastState
    data class Loaded(val cast: List<TmdbCastMember>) : MediaDetailCastState
    data class Failed(val kind: TmdbCreditsErrorKind) : MediaDetailCastState
}

internal data class MediaDetailEpisodeKey(val season: Int, val episode: Int)

/**
 * 作品详情页的状态与取数逻辑。
 *
 * 一个实例对应一次详情页访问，等价于 Flutter 侧这组 provider 的合集：
 * `mediaByIdProvider` / `playbackProgressByMediaIdProvider` / `episodesByShowProvider` /
 * `seasonEpisodesProvider` / `episodeDetailsProvider` / `castProvider` / `relatedMediaProvider`，
 * 以及页面里的 `_playMedia` / `_playTvShow` / `_playEpisode` / `_toggleFavorite`
 *（Swift 侧对应 `MediaDetailModel.swift`）。
 *
 * 只在主线程访问；[scope] 随页面离开组合而取消。
 */
@Stable
internal class MediaDetailModel(
    val mediaId: String,
    private val state: AppState,
    private val scope: CoroutineScope
) {
    // 媒体库快照里已有这部作品时首帧直接出内容，不闪加载圈。
    var media: Media? by mutableStateOf(state.librarySnapshot.mediaById(mediaId))
        private set
    var phase: MediaDetailPhase by mutableStateOf(
        if (media != null) MediaDetailPhase.Loaded else MediaDetailPhase.Loading
    )
        private set
    var progress: PlaybackProgress? by mutableStateOf(null)
        private set
    var seasonsState: MediaDetailSeasonsState by mutableStateOf(MediaDetailSeasonsState.Loading)
        private set
    var castState: MediaDetailCastState by mutableStateOf(MediaDetailCastState.Loading)
        private set
    var related: List<Media> by mutableStateOf(emptyList())
        private set

    /** 分集 id → 已观看比例（0…1，仅包含大于 0 的）。 */
    private val episodeFractions = mutableStateMapOf<String, Double>()

    /** 已解析完成的整季元数据（空 Map 表示本次访问没取到）。 */
    private val seasonMeta = mutableStateMapOf<Int, Map<Int, TmdbEpisodeDetails>>()

    /** 整季里缺这一集时回退的单集请求结果。 */
    private val episodeMeta = mutableStateMapOf<MediaDetailEpisodeKey, TmdbEpisodeDetails>()
    private val resolvedEpisodes = mutableStateMapOf<MediaDetailEpisodeKey, Boolean>()

    private val seasonJobs = HashMap<Int, Deferred<Map<Int, TmdbEpisodeDetails>>>()
    private val loadingEpisodes = HashSet<MediaDetailEpisodeKey>()
    private var metadataGeneration = 0
    private var didStart = false
    private var lastConfigKey: Pair<String, String>? = null
    private var lastLibraryRevision: Int? = null

    val seasons: List<MediaDetailSeason>
        get() = (seasonsState as? MediaDetailSeasonsState.Loaded)?.seasons ?: emptyList()

    /** 有可续播断点时的进度（已看完或不足 30 秒时为 `null`）。 */
    val resumeProgress: PlaybackProgress?
        get() = progress?.takeIf { it.hasResumePoint }

    fun episodeFraction(episodeId: String): Double = episodeFractions[episodeId] ?: 0.0

    // ───────────────────────────── 首次加载与外部状态同步 ─────────────────────────────

    /** 进入详情页或 `isReady` 就绪后触发首次完整取数（幂等）。 */
    suspend fun start() {
        if (!state.ui.value.isReady) return
        reloadMedia()
        if (media == null) return
        if (didStart) return
        didStart = true
        lastConfigKey = state.detailTmdbApiKey to state.detailTmdbImageBaseUrl.trim()
        lastLibraryRevision = state.libraryData.revision

        coroutineScope {
            launch { refreshProgress() }
            launch { reloadSeasons() }
            launch { loadCast() }
            launch { loadRelated() }
        }
    }

    /** TMDB API Key 或图片镜像基址在设置页变更后，丢弃旧分集缓存并重拉演员表。 */
    suspend fun onConfigChanged(apiKey: String, imageBaseUrl: String) {
        if (!didStart) return
        val next = apiKey.trim() to imageBaseUrl.trim()
        if (next == lastConfigKey) return
        lastConfigKey = next
        resetEpisodeMetadata()
        loadCast()
    }

    /** 媒体库后台扫描 / 收藏状态等全局快照变化后，同步刷新本页作品与相关推荐。 */
    suspend fun onLibraryRevisionChanged(revision: Int) {
        if (!didStart || revision == lastLibraryRevision) return
        lastLibraryRevision = revision
        val previousTmdbId = media?.tmdbId
        reloadMedia()
        loadRelated()
        if (media?.type == MediaType.TV) {
            reloadSeasons()
        }
        if (media?.tmdbId != previousTmdbId) {
            resetEpisodeMetadata()
            loadCast()
        }
    }

    // ───────────────────────────── 作品本体 ─────────────────────────────

    /** 从数据库重新读取作品（进入页面、媒体库快照更新、收藏 / 修正匹配之后）。 */
    suspend fun reloadMedia() {
        try {
            val fetched = state.mediaRepository.findById(mediaId) ?: state.librarySnapshot.mediaById(mediaId)
            media = fetched
            phase = if (fetched == null) MediaDetailPhase.Missing else MediaDetailPhase.Loaded
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (media == null) phase = MediaDetailPhase.Failed(error.message ?: error.toString())
        }
    }

    /** 错误态「重试」。 */
    fun retry() {
        phase = MediaDetailPhase.Loading
        didStart = false
        scope.launch { start() }
    }

    // ───────────────────────────── 播放进度 ─────────────────────────────

    /** 刷新作品自身与各分集的播放进度（进入页面、播放器关闭后调用）。 */
    suspend fun refreshProgress() {
        try {
            progress = state.progressRepository.get(mediaId)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // 读取失败时保留上一次的进度。
        }
        refreshEpisodeFractions()
    }

    private suspend fun refreshEpisodeFractions() {
        val episodes = seasons.flatMap { it.episodes }
        if (episodes.isEmpty()) {
            episodeFractions.clear()
            return
        }
        val all = try {
            state.progressRepository.getAll()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return
        }
        val fractions = MediaDetailLibrary.episodeFractions(episodes, all)
        episodeFractions.keys.retainAll(fractions.keys)
        episodeFractions.putAll(fractions)
    }

    // ───────────────────────────── 剧集列表 ─────────────────────────────

    suspend fun reloadSeasons() {
        val current = media
        if (current == null || current.type != MediaType.TV) {
            seasonsState = MediaDetailSeasonsState.Loaded(emptyList())
            return
        }
        try {
            val rows = state.episodeRepository.listByShowId(current.id)
            seasonsState = MediaDetailSeasonsState.Loaded(MediaDetailLibrary.groupedSeasons(rows))
            refreshEpisodeFractions()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            seasonsState = MediaDetailSeasonsState.Failed(error.message ?: error.toString())
        }
    }

    fun retrySeasons() {
        seasonsState = MediaDetailSeasonsState.Loading
        scope.launch { reloadSeasons() }
    }

    // ───────────────────────────── 分集元数据（整季批量 + 单集回退） ─────────────────────────────

    fun episodeDetails(season: Int, episode: Int): TmdbEpisodeDetails? =
        seasonMeta[season]?.get(episode) ?: episodeMeta[MediaDetailEpisodeKey(season, episode)]

    /** 元数据仍在解析中（此时卡片显示集号占位，而不是先闪一下剧集主图）。 */
    fun isEpisodeLoading(season: Int, episode: Int): Boolean =
        resolvedEpisodes[MediaDetailEpisodeKey(season, episode)] != true && episodeDetails(season, episode) == null

    /** 某一季的分集列表重新可见时调用：上次没取到数据（网络异常等）的季在这里重新尝试。 */
    fun prepareSeason(season: Int) {
        if (seasonMeta[season]?.isEmpty() != true || seasonJobs[season] != null) return
        seasonMeta.remove(season)
        resolvedEpisodes.keys.removeAll { it.season == season && episodeMeta[it] == null }
    }

    /** 确保某一集的元数据已解析：优先读整季批量缓存；整季为空或缺这一集时回退请求单集。 */
    suspend fun ensureEpisodeDetails(season: Int, episode: Int) {
        val key = MediaDetailEpisodeKey(season, episode)
        if (resolvedEpisodes[key] == true) return
        val generation = metadataGeneration

        val seasonEpisodes = loadSeasonEpisodes(season)
        if (generation != metadataGeneration) return
        if (seasonEpisodes[episode] != null) {
            resolvedEpisodes[key] = true
            return
        }
        if (!loadingEpisodes.add(key)) return
        try {
            val tmdbId = media?.tmdbId
            val apiKey = state.detailTmdbApiKey
            if (tmdbId != null && apiKey.isNotEmpty()) {
                val single = try {
                    state.detailMakeTmdbService().fetchEpisodeDetailsIfAvailable(
                        tvId = tmdbId,
                        seasonNumber = season,
                        episodeNumber = episode,
                        apiKey = apiKey
                    )
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    null
                }
                if (generation != metadataGeneration) return
                if (single != null) episodeMeta[key] = single
            }
            resolvedEpisodes[key] = true
        } finally {
            loadingEpisodes.remove(key)
        }
    }

    private suspend fun loadSeasonEpisodes(season: Int): Map<Int, TmdbEpisodeDetails> {
        seasonMeta[season]?.let { return it }
        val generation = metadataGeneration
        // 共享的整季请求挂在页面作用域上：某张卡片滑出屏幕不会取消其他卡片也在等的请求。
        val job = seasonJobs.getOrPut(season) {
            scope.async {
                try {
                    fetchSeasonEpisodes(season)
                } finally {
                    if (generation == metadataGeneration) seasonJobs.remove(season)
                }
            }
        }
        val value = job.await()
        if (generation != metadataGeneration) return emptyMap()
        if (seasonMeta[season] == null) seasonMeta[season] = value
        return seasonMeta[season] ?: value
    }

    /** 先用本地缓存，缓存过期时后台静默刷新；没有缓存才直接走网络。 */
    private suspend fun fetchSeasonEpisodes(season: Int): Map<Int, TmdbEpisodeDetails> {
        val tmdbId = media?.tmdbId ?: return emptyMap()
        val generation = metadataGeneration
        val cache = state.detailMakeSeasonCache()
        val apiKey = state.detailTmdbApiKey
        val cached = cache.readCache(tmdbId, season)

        if (cached != null && cached.episodes.isNotEmpty()) {
            if (cache.isExpired(cached) && apiKey.isNotEmpty()) {
                scope.launch {
                    val fresh = try {
                        cache.fetchAndCache(tmdbId, season, apiKey)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // 后台刷新失败时保留已展示的本地缓存。
                        emptyMap()
                    }
                    if (fresh.isNotEmpty() && generation == metadataGeneration) seasonMeta[season] = fresh
                }
            }
            return cached.episodes
        }

        if (apiKey.isEmpty()) return emptyMap()
        return try {
            cache.fetchAndCache(tmdbId, season, apiKey)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // 单季网络异常时降级为空：卡片平滑回退展示剧集封面，下次进入这一季时重试。
            emptyMap()
        }
    }

    /** TMDB 匹配、API Key 或镜像地址变化后丢弃已取到的分集元数据（之后按需重新解析）。 */
    fun resetEpisodeMetadata() {
        metadataGeneration++
        seasonJobs.values.forEach { it.cancel() }
        seasonJobs.clear()
        loadingEpisodes.clear()
        seasonMeta.clear()
        episodeMeta.clear()
        resolvedEpisodes.clear()
    }

    // ───────────────────────────── 演员 ─────────────────────────────

    /**
     * 先读本地缓存秒出；缓存过期则后台刷新；无缓存且请求失败时进入带原因分类的失败态；
     * 无缓存且未配置 API Key 时为空列表。
     */
    suspend fun loadCast() {
        val current = media
        val tmdbId = current?.tmdbId
        if (current == null || tmdbId == null) {
            castState = MediaDetailCastState.Loaded(emptyList())
            return
        }
        val cache = state.detailMakeCreditsCache()
        val apiKey = state.detailTmdbApiKey
        val cached = cache.readCache(tmdbId, current.type)

        if (cached != null && cached.cast.isNotEmpty()) {
            castState = MediaDetailCastState.Loaded(cached.cast)
            if (cache.isExpired(cached) && apiKey.isNotEmpty()) {
                scope.launch {
                    val fresh = try {
                        cache.fetchAndCache(tmdbId, current.type, apiKey)
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // 后台刷新失败时保留已展示的本地缓存，不打断浏览。
                        emptyList()
                    }
                    if (fresh.isNotEmpty() && media?.tmdbId == tmdbId) castState = MediaDetailCastState.Loaded(fresh)
                }
            }
            return
        }

        if (apiKey.isEmpty()) {
            castState = MediaDetailCastState.Loaded(emptyList())
            return
        }
        castState = try {
            MediaDetailCastState.Loaded(cache.fetchAndCache(tmdbId, current.type, apiKey))
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: TmdbCreditsFetchException) {
            MediaDetailCastState.Failed(error.kind)
        } catch (_: Exception) {
            MediaDetailCastState.Failed(TmdbCreditsErrorKind.HTTP_ERROR)
        }
    }

    /** 失败占位上的「重试」：请求期间占位保持不变，拿到结果后再切换。 */
    fun retryCast() {
        scope.launch { loadCast() }
    }

    // ───────────────────────────── 相关推荐 ─────────────────────────────

    suspend fun loadRelated() {
        val current = media ?: return
        related = state.detailRelatedMedia(current)
    }

    // ───────────────────────────── 收藏 ─────────────────────────────

    fun toggleFavorite() {
        val current = media ?: return
        val next = !current.isFavorite
        // 先行更新界面；落库并刷新全局列表后再以数据库为准。
        media = current.copy(isFavorite = next)
        scope.launch {
            state.detailSetFavorite(current, next)
            reloadMedia()
        }
    }

    // ───────────────────────────── 播放 ─────────────────────────────

    /**
     * 主播放按钮。
     *
     * - 电影：有断点则续播，[restart] 时从头播放。
     * - 剧集：剧集行指向目录而不是可播放文件，这里解析成「最近看过的那一集，否则第一集」。
     */
    fun play(restart: Boolean) {
        val current = media ?: return
        if (current.type == MediaType.TV) {
            scope.launch { playShow(current, restart) }
            return
        }
        val offset = if (restart) 0L else resumeProgress?.positionMs?.toLong() ?: 0L
        state.openPlayer(current.id, null, offset)
    }

    private suspend fun playShow(show: Media, restart: Boolean) {
        try {
            var episodes = seasons.flatMap { it.episodes }
            if (episodes.isEmpty()) {
                episodes = MediaDetailLibrary.deduplicatedEpisodes(state.episodeRepository.listByShowId(show.id))
            }
            val target = MediaDetailLibrary.tvPlaybackTarget(episodes, state.progressRepository.getAll())
            if (target == null) {
                state.showToast("播放失败：该剧暂无剧集，请先扫描片源或手动匹配元数据")
                return
            }
            // Flutter 版的「从头播放」在剧集上仍会带着断点续播；这里让它名副其实地从该集开头播放。
            val offset = if (restart) 0L else target.resumeAtMs?.toLong() ?: 0L
            state.openPlayer(show.id, target.episode.id, offset)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            state.showToast("播放失败：${error.message ?: error}")
        }
    }

    /** 点击分集卡片 / 单集详情里的「播放本集」：有断点则续播。 */
    fun playEpisode(episode: Episode) {
        val show = media ?: return
        scope.launch {
            try {
                val episodeProgress = state.progressRepository.get(episode.id)
                val startAt = episodeProgress?.takeIf { it.hasResumePoint }?.positionMs?.toLong() ?: 0L
                state.openPlayer(show.id, episode.id, startAt)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                state.showToast("播放失败：${error.message ?: error}")
            }
        }
    }

    // ───────────────────────────── 修正匹配之后 ─────────────────────────────

    /** 手动修正匹配成功后重新拉取本页全部数据，并刷新全局列表（首页货架、海报墙、计数）。 */
    suspend fun reloadAfterRematch() {
        resetEpisodeMetadata()
        reloadMedia()
        try {
            state.refreshState()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // 全局列表刷新失败不影响本页。
        }
        reloadSeasons()
        loadCast()
        loadRelated()
        lastLibraryRevision = state.libraryData.revision
    }
}
