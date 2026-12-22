import Foundation
import OpenFilmlyCore

/// AppState 拓展：作品详情页用到的服务装配与库操作。
/// 对应 Flutter `tmdbMetadataProvider` / `tmdbCreditsCacheProvider` / `tmdbSeasonCacheProvider` /
/// `libraryMetadataSyncProvider` / `relatedMediaProvider` 以及详情页的 `_toggleFavorite`。
@MainActor
public extension AppState {
    /// 当前生效的 TMDB 访问端点与密钥（留空时自动路由至 Open Filmly 公共缓存代理）。
    var effectiveTmdbEndpoint: TmdbEndpointConfig {
        TmdbEndpointConfig.resolve(apiKey: config.tmdbApiKey, apiBaseUrl: config.tmdbApiBaseUrl)
    }

    /// 当前生效的 TMDB API Key（使用公共代理时为占位符，由服务端替换为真实密钥）。
    var detailTmdbApiKey: String {
        effectiveTmdbEndpoint.apiKey
    }

    /// 按当前配置（自定义 API 反代基址、公共缓存代理、图片镜像基址）构建 TMDB 客户端。
    func detailMakeTmdbService() -> TmdbMetadataService {
        TmdbMetadataService(
            baseUri: effectiveTmdbEndpoint.baseUri,
            imageBaseUrl: config.tmdbImageBaseUrl
        )
    }

    func detailMakeCreditsCache() -> TmdbCreditsCacheService? {
        guard let configRepo else { return nil }
        return TmdbCreditsCacheService(configRepository: configRepo, tmdbService: detailMakeTmdbService())
    }

    func detailMakeSeasonCache() -> TmdbSeasonCacheService? {
        guard let configRepo else { return nil }
        return TmdbSeasonCacheService(configRepository: configRepo, tmdbService: detailMakeTmdbService())
    }

    func detailMakeMetadataSync() -> MediaDetailMetadataSync? {
        guard let appDatabase else { return nil }
        return MediaDetailMetadataSync(appDatabase: appDatabase, tmdbService: detailMakeTmdbService())
    }

    /// 设置收藏状态；新收藏且开启了「AI 记忆」时同步写入一条收藏行为事件，随后刷新全局列表。
    func detailSetFavorite(_ media: Media, isFavorite: Bool) async {
        guard let mediaRepo else { return }
        try? await mediaRepo.setFavorite(id: media.id, isFavorite: isFavorite)
        if isFavorite, config.aiMemoryEnabled, let intelligenceStore {
            let payload = (try? JSONSerialization.data(withJSONObject: ["title": media.title]))
                .flatMap { String(data: $0, encoding: .utf8) }
            try? await intelligenceStore.watchEvents.record(
                WatchEvent(mediaId: media.id, kind: .favorited, positionMs: 0, metadataJson: payload)
            )
        }
        try? await reloadAllData()
    }

    /// 详情页「相关推荐」：同类型、同剧去重、按评分倒序的候选里按题材重合度挑最多 10 部，
    /// 同时返回各剧去重后的集数（海报角标「共 N 集」）。
    func detailRelatedMedia(for current: Media) async -> (items: [Media], episodeCounts: [String: Int]) {
        guard let appDatabase else { return ([], [:]) }
        var rawItems = allMedia
        if rawItems.isEmpty, let mediaRepo {
            rawItems = (try? await mediaRepo.fetchAllMedia()) ?? []
        }
        let counts = (try? await LibraryEpisodeStats(appDatabase: appDatabase).distinctEpisodeCounts()) ?? [:]
        let snapshot = rawItems
        let items = await Task.detached(priority: .userInitiated) {
            let deduplicated = MediaLibraryBrowser.deduplicateShows(snapshot, distinctEpisodeCounts: counts)
            let candidates = MediaLibraryBrowser.browse(deduplicated, type: current.type, sort: .rating)
            return MediaDetailLibrary.relatedMedia(for: current, candidates: candidates)
        }.value
        return (items, counts)
    }
}
