package com.openfilmly.open_filmly.state

import com.openfilmly.core.intelligence.PlaybackMemoryService
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.MediaDetailMetadataSync
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.media.TmdbCreditsCacheService
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.TmdbSeasonCacheService
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.WatchEventKind
import com.openfilmly.core.network.JdkHttpTransport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// ─────────────────────────────────────────────────────────────────────────────
// AppState 拓展：作品详情页用到的服务装配与库操作（android-detail 维护）。
// 对应 Flutter `tmdbMetadataProvider` / `tmdbCreditsCacheProvider` / `tmdbSeasonCacheProvider` /
// `libraryMetadataSyncProvider` / `relatedMediaProvider` 以及详情页的 `_toggleFavorite`；
// Swift 侧对应 `State/AppState+Detail.swift`。
// ─────────────────────────────────────────────────────────────────────────────

/** TMDB 请求共用的传输层（无状态，进程内复用）。 */
private val detailHttpTransport = JdkHttpTransport()

/** 当前生效的 TMDB API Key（已去首尾空白）。 */
val AppState.detailTmdbApiKey: String
    get() = ui.value.config.tmdbApiKey.trim()

/** 当前配置的 TMDB 图片镜像基址（未配置为空串）。 */
val AppState.detailTmdbImageBaseUrl: String
    get() = ui.value.config.tmdbImageBaseUrl

/** 按当前配置（自定义 API 反代基址、图片镜像基址）构建 TMDB 客户端。 */
fun AppState.detailMakeTmdbService(): TmdbMetadataService {
    val config = ui.value.config
    return TmdbMetadataService.configured(
        http = detailHttpTransport,
        apiBaseUrl = config.tmdbApiBaseUrl,
        imageBaseUrl = config.tmdbImageBaseUrl
    )
}

fun AppState.detailMakeCreditsCache(): TmdbCreditsCacheService =
    TmdbCreditsCacheService(configRepository = configRepository, tmdbService = detailMakeTmdbService())

fun AppState.detailMakeSeasonCache(): TmdbSeasonCacheService =
    TmdbSeasonCacheService(configRepository = configRepository, tmdbService = detailMakeTmdbService())

fun AppState.detailMakeMetadataSync(): MediaDetailMetadataSync =
    MediaDetailMetadataSync(
        appDatabase = appDatabase,
        tmdbService = detailMakeTmdbService(),
        mediaRepository = mediaRepository,
        episodeRepository = episodeRepository
    )

/**
 * 设置收藏状态；新收藏且开启了「AI 记忆」时同步写入一条收藏行为事件，
 * 随后刷新全局列表（首页货架 / 「我的」/ 收藏页都读同一份媒体库快照）。
 */
suspend fun AppState.detailSetFavorite(media: Media, isFavorite: Boolean) {
    try {
        mediaRepository.setFavorite(media.id, isFavorite)
        if (isFavorite && ui.value.config.aiMemoryEnabled) {
            runCatching {
                PlaybackMemoryService(intelStore).recordEvent(
                    mediaId = media.id,
                    kind = WatchEventKind.FAVORITED,
                    positionMs = 0,
                    metadataJson = JsonObject(mapOf("title" to JsonPrimitive(media.title))).toString()
                )
            }.onFailure { if (it is CancellationException) throw it }
        }
        refreshState()
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (error: Exception) {
        showToast("收藏失败：${error.message ?: error}")
    }
}

/**
 * 详情页「相关推荐」：同类型、同剧去重、按评分倒序的候选里按题材重合度挑最多 10 部
 *（候选集 = Flutter `MediaRepository.browse(type: current.type, sort: MediaSort.rating)`）。
 */
suspend fun AppState.detailRelatedMedia(current: Media): List<Media> {
    val snapshot = librarySnapshot
    return withContext(Dispatchers.Default) {
        val candidates = snapshot.browse(type = current.type, sort = MediaSort.RATING)
        MediaDetailLibrary.relatedMedia(current, candidates)
    }
}
