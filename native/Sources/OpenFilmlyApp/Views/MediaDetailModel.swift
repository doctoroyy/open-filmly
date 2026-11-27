import Foundation
import Observation
import OpenFilmlyCore

/// 作品详情页的状态与取数逻辑。
///
/// 一个实例对应一次详情页访问，等价于 Flutter 侧这组 provider 的合集：
/// `mediaByIdProvider` / `playbackProgressByMediaIdProvider` / `episodesByShowProvider` /
/// `seasonEpisodesProvider` / `episodeDetailsProvider` / `castProvider` / `relatedMediaProvider`，
/// 以及页面里的 `_playMedia` / `_playTvShow` / `_playEpisode` / `_toggleFavorite`。
@MainActor
@Observable
final class MediaDetailModel {
    enum Phase: Equatable {
        case loading
        case missing
        case failed(String)
        case loaded
    }

    enum SeasonsState: Equatable {
        case loading
        case failed(String)
        case loaded([MediaDetailSeason])
    }

    enum CastState: Equatable {
        case loading
        case loaded([TmdbCastMember])
        case failed(TmdbCreditsErrorKind)
    }

    struct EpisodeKey: Hashable {
        let season: Int
        let episode: Int
    }

    let mediaId: String

    private(set) var phase: Phase = .loading
    private(set) var media: Media?
    private(set) var progress: PlaybackProgress?
    private(set) var seasonsState: SeasonsState = .loading
    /// 分集 id → 已观看比例（0...1）。
    private(set) var episodeFractions: [String: Double] = [:]
    private(set) var castState: CastState = .loading
    private(set) var related: [Media] = []
    private(set) var relatedEpisodeCounts: [String: Int] = [:]

    /// 已解析完成的整季元数据（空字典表示本次访问没取到）。
    private var seasonMeta: [Int: [Int: TmdbEpisodeDetails]] = [:]
    /// 整季里缺这一集时回退的单集请求结果。
    private var episodeMeta: [EpisodeKey: TmdbEpisodeDetails] = [:]
    private var resolvedEpisodes: Set<EpisodeKey> = []

    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var seasonTasks: [Int: Task<[Int: TmdbEpisodeDetails], Never>] = [:]
    @ObservationIgnored private var loadingEpisodes: Set<EpisodeKey> = []
    @ObservationIgnored private var didStart = false

    init(mediaId: String) {
        self.mediaId = mediaId
    }

    var seasons: [MediaDetailSeason] {
        if case .loaded(let seasons) = seasonsState { return seasons }
        return []
    }

    /// 有可续播断点时的进度（已看完或不足 30 秒时为 `nil`）。
    var resumeProgress: PlaybackProgress? {
        progress?.hasResumePoint == true ? progress : nil
    }

    // MARK: 首次加载

    func start(appState: AppState) async {
        self.appState = appState
        guard appState.isReady else { return }
        await reloadMedia()
        guard media != nil else { return }
        guard !didStart else { return }
        didStart = true

        async let progressLoad: Void = refreshProgress()
        async let seasonsLoad: Void = reloadSeasons()
        async let castLoad: Void = loadCast()
        async let relatedLoad: Void = loadRelated()
        _ = await (progressLoad, seasonsLoad, castLoad, relatedLoad)
    }

    /// 错误态「重试」。
    func retry() async {
        guard let appState else { return }
        phase = .loading
        didStart = false
        await start(appState: appState)
    }

    func reloadMedia() async {
        guard let appState else { return }
        guard let repository = appState.mediaRepo else {
            // 数据库尚未就绪时退回内存快照。
            media = appState.allMedia.first { $0.id == mediaId }
            phase = media == nil ? .loading : .loaded
            return
        }
        do {
            let fetched = try await repository.findById(mediaId)
            media = fetched ?? appState.allMedia.first { $0.id == mediaId }
            phase = media == nil ? .missing : .loaded
        } catch {
            if media == nil { phase = .failed(error.localizedDescription) }
        }
    }

    // MARK: 播放进度

    /// 刷新作品自身与各分集的播放进度（进入页面、播放器关闭后调用）。
    func refreshProgress() async {
        guard let repository = appState?.progressRepo else { return }
        progress = try? await repository.getProgress(mediaId: mediaId)
        await refreshEpisodeFractions()
    }

    private func refreshEpisodeFractions() async {
        guard let repository = appState?.progressRepo else { return }
        let episodes = seasons.flatMap(\.episodes)
        guard !episodes.isEmpty, let all = try? await repository.getAllProgress() else {
            episodeFractions = [:]
            return
        }
        var fractions: [String: Double] = [:]
        for episode in episodes {
            if let fraction = all[episode.id]?.fractionWatched, fraction > 0 {
                fractions[episode.id] = min(1, max(0, fraction))
            }
        }
        episodeFractions = fractions
    }

    // MARK: 剧集列表

    func reloadSeasons() async {
        guard let media, media.type == .tv else {
            seasonsState = .loaded([])
            return
        }
        guard let repository = appState?.episodeRepo else { return }
        do {
            let rows = try await repository.fetchEpisodes(showId: media.id)
            seasonsState = .loaded(MediaDetailLibrary.groupedSeasons(rows))
            await refreshEpisodeFractions()
        } catch {
            seasonsState = .failed(error.localizedDescription)
        }
    }

    func retrySeasons() async {
        seasonsState = .loading
        await reloadSeasons()
    }

    // MARK: 分集元数据（整季批量 + 单集回退）

    func episodeDetails(season: Int, episode: Int) -> TmdbEpisodeDetails? {
        seasonMeta[season]?[episode] ?? episodeMeta[EpisodeKey(season: season, episode: episode)]
    }

    /// 元数据仍在解析中（此时卡片显示集号占位，而不是先闪一下剧集主图）。
    func isEpisodeLoading(season: Int, episode: Int) -> Bool {
        let key = EpisodeKey(season: season, episode: episode)
        return !resolvedEpisodes.contains(key) && episodeDetails(season: season, episode: episode) == nil
    }

    /// 某一季的分集列表重新可见时调用：上次没取到数据（网络异常等）的季在这里重新尝试。
    func prepareSeason(_ season: Int) {
        guard seasonMeta[season]?.isEmpty == true, seasonTasks[season] == nil else { return }
        seasonMeta[season] = nil
        resolvedEpisodes = resolvedEpisodes.filter { $0.season != season || episodeMeta[$0] != nil }
    }

    /// 确保某一集的元数据已解析：优先读整季批量缓存；整季为空或缺这一集时回退请求单集。
    func ensureEpisodeDetails(season: Int, episode: Int) async {
        let key = EpisodeKey(season: season, episode: episode)
        if resolvedEpisodes.contains(key) { return }

        let seasonEpisodes = await loadSeasonEpisodes(season)
        if seasonEpisodes[episode] != nil {
            resolvedEpisodes.insert(key)
            return
        }
        if loadingEpisodes.contains(key) { return }
        loadingEpisodes.insert(key)
        defer { loadingEpisodes.remove(key) }

        guard let appState, let tmdbId = media?.tmdbId else {
            resolvedEpisodes.insert(key)
            return
        }
        let apiKey = appState.detailTmdbApiKey
        guard !apiKey.isEmpty else {
            resolvedEpisodes.insert(key)
            return
        }
        let service = appState.detailMakeTmdbService()
        if let single = try? await service.fetchEpisodeDetailsIfAvailable(
            tvId: tmdbId,
            seasonNumber: season,
            episodeNumber: episode,
            apiKey: apiKey
        ) {
            episodeMeta[key] = single
        }
        resolvedEpisodes.insert(key)
    }

    private func loadSeasonEpisodes(_ season: Int) async -> [Int: TmdbEpisodeDetails] {
        if let resolved = seasonMeta[season] { return resolved }
        if let running = seasonTasks[season] { return await running.value }
        let task = Task { [weak self] in
            await self?.fetchSeasonEpisodes(season) ?? [:]
        }
        seasonTasks[season] = task
        let value = await task.value
        seasonTasks[season] = nil
        if seasonMeta[season] == nil { seasonMeta[season] = value }
        return seasonMeta[season] ?? value
    }

    /// 先用本地缓存，缓存过期时后台静默刷新；没有缓存才直接走网络。
    private func fetchSeasonEpisodes(_ season: Int) async -> [Int: TmdbEpisodeDetails] {
        guard let appState, let tmdbId = media?.tmdbId,
              let cache = appState.detailMakeSeasonCache() else { return [:] }
        let apiKey = appState.detailTmdbApiKey
        let cached = await cache.readCache(tmdbId: tmdbId, seasonNumber: season)

        if let cached, !cached.episodes.isEmpty {
            if cache.isExpired(cached), !apiKey.isEmpty {
                Task { [weak self] in
                    guard let fresh = try? await cache.fetchAndCache(
                        tmdbId: tmdbId,
                        seasonNumber: season,
                        apiKey: apiKey
                    ), !fresh.isEmpty else { return }
                    self?.seasonMeta[season] = fresh
                }
            }
            return cached.episodes
        }

        if apiKey.isEmpty { return [:] }
        return (try? await cache.fetchAndCache(tmdbId: tmdbId, seasonNumber: season, apiKey: apiKey)) ?? [:]
    }

    // MARK: 演员

    /// 先读本地缓存秒出；缓存过期则后台刷新；无缓存且请求失败时进入带原因分类的失败态。
    func loadCast() async {
        guard let appState, let media, let tmdbId = media.tmdbId,
              let cache = appState.detailMakeCreditsCache() else {
            castState = .loaded([])
            return
        }
        let apiKey = appState.detailTmdbApiKey
        let cached = await cache.readCache(tmdbId: tmdbId, type: media.type)

        if let cached, !cached.cast.isEmpty {
            castState = .loaded(cached.cast)
            if cache.isExpired(cached), !apiKey.isEmpty {
                Task { [weak self] in
                    guard let fresh = try? await cache.fetchAndCache(
                        tmdbId: tmdbId,
                        type: media.type,
                        apiKey: apiKey
                    ), !fresh.isEmpty else { return }
                    self?.castState = .loaded(fresh)
                }
            }
            return
        }

        if apiKey.isEmpty {
            castState = .loaded([])
            return
        }
        do {
            castState = .loaded(try await cache.fetchAndCache(tmdbId: tmdbId, type: media.type, apiKey: apiKey))
        } catch let error as TmdbCreditsFetchException {
            castState = .failed(error.kind)
        } catch {
            castState = .failed(.httpError)
        }
    }

    // MARK: 相关推荐

    func loadRelated() async {
        guard let appState, let media else { return }
        let result = await appState.detailRelatedMedia(for: media)
        related = result.items
        relatedEpisodeCounts = result.episodeCounts
    }

    // MARK: 收藏

    func toggleFavorite() async {
        guard let appState, let current = media else { return }
        let next = !current.isFavorite
        media?.isFavorite = next
        await appState.detailSetFavorite(current, isFavorite: next)
        await reloadMedia()
    }

    // MARK: 播放

    /// 主播放按钮。
    ///
    /// - 电影：有断点则续播，`restart` 时从头播放。
    /// - 剧集：剧集行指向目录而不是可播放文件，这里解析成「最近看过的那一集，否则第一集」。
    func play(restart: Bool) async {
        guard let appState, let media else { return }
        if media.type == .tv {
            await playShow(media, restart: restart, appState: appState)
            return
        }
        let offset: Int? = restart ? 0 : resumeProgress?.positionMs
        appState.openPlayer(media: media, episode: nil, offsetMs: offset)
    }

    private func playShow(_ show: Media, restart: Bool, appState: AppState) async {
        var episodes = seasons.flatMap(\.episodes)
        if episodes.isEmpty, let repository = appState.episodeRepo,
           let rows = try? await repository.fetchEpisodes(showId: show.id) {
            episodes = MediaDetailLibrary.deduplicatedEpisodes(rows)
        }
        guard var target = episodes.first else {
            appState.showToast("播放失败：该剧暂无剧集，请先扫描片源或手动匹配元数据")
            return
        }

        var resumeAt: Int?
        var latest: Date?
        let allProgress = (try? await appState.progressRepo?.getAllProgress()) ?? [:]
        for episode in episodes {
            guard let episodeProgress = allProgress[episode.id] else { continue }
            if latest == nil || episodeProgress.updatedAt > (latest ?? .distantPast) {
                latest = episodeProgress.updatedAt
                target = episode
                resumeAt = episodeProgress.hasResumePoint ? episodeProgress.positionMs : nil
            }
        }
        // Flutter 版的「从头播放」在剧集上仍会带着断点续播；这里让它名副其实地从该集开头播放。
        appState.openPlayer(media: show, episode: target, offsetMs: restart ? 0 : resumeAt)
    }

    /// 点击分集卡片 / 单集详情里的「播放本集」：有断点则续播。
    func playEpisode(_ episode: Episode) async {
        guard let appState, let show = media else { return }
        let episodeProgress = try? await appState.progressRepo?.getProgress(mediaId: episode.id)
        let startAt = episodeProgress?.hasResumePoint == true ? episodeProgress?.positionMs : nil
        appState.openPlayer(media: show, episode: episode, offsetMs: startAt)
    }

    // MARK: 修正匹配之后

    /// 手动修正匹配成功后重新拉取本页全部数据，并刷新全局列表（首页货架、海报墙、计数）。
    func reloadAfterRematch() async {
        guard let appState else { return }
        seasonTasks.values.forEach { $0.cancel() }
        seasonTasks = [:]
        seasonMeta = [:]
        episodeMeta = [:]
        resolvedEpisodes = []
        await reloadMedia()
        try? await appState.reloadAllData()
        async let seasonsLoad: Void = reloadSeasons()
        async let castLoad: Void = loadCast()
        async let relatedLoad: Void = loadRelated()
        _ = await (seasonsLoad, castLoad, relatedLoad)
    }
}
