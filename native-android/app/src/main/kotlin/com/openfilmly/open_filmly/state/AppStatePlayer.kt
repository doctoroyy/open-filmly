package com.openfilmly.open_filmly.state

import android.os.Bundle
import com.openfilmly.core.intelligence.PlayerCompanionAnswer
import com.openfilmly.core.intelligence.PlayerCompanionResponder
import com.openfilmly.core.intelligence.PlayerCompanionService
import com.openfilmly.core.intelligence.SubtitleIndexingService
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmRole
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.TmdbEpisodeDetails
import com.openfilmly.core.media.fetchSeasonEpisodes
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.TranscriptSegment
import com.openfilmly.core.models.WatchEvent
import com.openfilmly.core.models.WatchEventKind
import com.openfilmly.core.network.EmbyService
import com.openfilmly.core.network.JdkHttpTransport
import com.openfilmly.core.network.PlaybackEmbySessionCache
import com.openfilmly.core.playback.ExternalSubtitleFinder
import com.openfilmly.core.playback.PlayerSmartSkipMarker
import com.openfilmly.core.playback.PlayerSourceCredentials
import com.openfilmly.core.playback.PlaybackSourceResolver
import com.openfilmly.core.playback.SubtitleTextNormalizer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

// ─────────────────────────────────────────────────────────────────────────────
// AppState 拓展：播放器页（`player_page.dart`）与伴看面板用到的取数与动作。
// 对应 Swift `State/AppState+Player.swift`。android-player 维护。
// ─────────────────────────────────────────────────────────────────────────────

private val playerHttpTransport = JdkHttpTransport()
private val playerEmbySessionCache = PlaybackEmbySessionCache(EmbyService(playerHttpTransport))

private const val KEY_PLAYER_MEDIA_ID = "player.media_id"
private const val KEY_PLAYER_EPISODE_ID = "player.episode_id"
private const val KEY_PLAYER_OFFSET_MS = "player.offset_ms"

/** 构造播放器用的片源解析器（对应 Flutter `playbackSourceResolverProvider`）。 */
fun AppState.playerMakeResolver(): PlaybackSourceResolver {
    val captured = ui.value.config
    return PlaybackSourceResolver.forConfig(
        smbService = smbService,
        proxyServer = rangeProxy,
        http = playerHttpTransport,
        config = { captured },
        embySessionProvider = {
            val embyConfig = PlayerSourceCredentials.embyConfig(captured) ?: return@forConfig null
            playerEmbySessionCache.session(embyConfig)
        }
    )
}

/** 某部剧的全部分集（去重 + 按季集升序，并确保当前正在播放的分集保留在列表内）。 */
suspend fun AppState.playerEpisodes(showId: String, keeping: Episode?): List<Episode> {
    val rows = runCatching { episodeRepository.listByShowId(showId) }.getOrDefault(emptyList())
    val episodes = MediaDetailLibrary.deduplicatedEpisodes(rows).toMutableList()
    if (keeping != null && episodes.none { it.id == keeping.id }) {
        val idx = episodes.indexOfFirst {
            it.seasonNumber == keeping.seasonNumber && it.episodeNumber == keeping.episodeNumber
        }
        if (idx >= 0) {
            episodes[idx] = keeping
        } else {
            episodes.add(keeping)
            episodes.sortWith(compareBy<Episode> { it.seasonNumber }.thenBy { it.episodeNumber })
        }
    }
    return episodes
}

/** 拉取某一季的 TMDB 分集元数据（中文标题、简介、剧照）。 */
suspend fun AppState.playerSeasonMeta(show: Media, seasonNumber: Int): Map<Int, TmdbEpisodeDetails> {
    val apiKey = detailTmdbApiKey
    if (apiKey.isEmpty()) return emptyMap()
    val tmdbId = show.tmdbId ?: runCatching { mediaRepository.findById(show.id)?.tmdbId }.getOrNull() ?: return emptyMap()
    return runCatching {
        detailMakeTmdbService().fetchSeasonEpisodes(
            tvId = tmdbId,
            seasonNumber = seasonNumber,
            apiKey = apiKey
        )
    }.getOrDefault(emptyMap())
}

/** 查询某个播放条目已索引的字幕片段。 */
suspend fun AppState.playerTranscripts(assetId: String): List<TranscriptSegment> =
    runCatching { intelStore.listTranscriptSegments(assetId) }.getOrDefault(emptyList())

/** 片头 / 片尾跳过区间。 */
suspend fun AppState.playerSmartSkipMarkers(assetId: String): List<PlayerSmartSkipMarker> {
    val segments = runCatching { intelStore.listContentSegments(assetId) }.getOrDefault(emptyList())
    return PlayerSmartSkipMarker.markers(segments)
}

/**
 * 为本地媒体按同目录外挂字幕建立轻量索引，使伴看在未运行语音识别时也可基于外挂字幕作答。
 * 返回是否成功写入至少一条字幕。
 */
suspend fun AppState.playerIndexLocalSidecar(
    assetId: String,
    title: String,
    localPath: String
): Boolean = withContext(Dispatchers.IO) {
    val sidecars = ExternalSubtitleFinder.findFor(localPath)
    val chosen = sidecars.firstOrNull { ExternalSubtitleFinder.isChineseHint(it.languageHint) }
        ?: sidecars.firstOrNull()
        ?: return@withContext false
    val file = File(chosen.path)
    if (!file.isFile || file.length() <= 0L || file.length() > PlaybackSourceResolver.MAX_SUBTITLE_BYTES) {
        return@withContext false
    }
    val text = runCatching { SubtitleTextNormalizer.decode(file.readBytes()) }.getOrNull()
        ?.takeIf { it.isNotBlank() } ?: return@withContext false
    val media = Media(
        id = assetId,
        title = title,
        type = MediaType.MOVIE,
        path = localPath,
        fullPath = localPath
    )
    val ext = file.extension.lowercase().ifEmpty { "srt" }
    val count = runCatching {
        SubtitleIndexingService(intelStore).indexSubtitleText(
            media = media,
            subtitleContent = text,
            extensionHint = ext,
            sourcePath = file.path,
            language = chosen.languageHint ?: "zh-CN"
        )
    }.getOrDefault(0)
    count > 0
}

/**
 * 播放器内防剧透伴看问答（1:1 对齐 Flutter `MediaContextService.answer` / Swift `playerCompanionAnswer`）。
 * 模型调用异常（鉴权/超时/网络）原样向上抛出，由伴看面板展示精准错误卡与修复入口。
 */
suspend fun AppState.playerCompanionAnswer(
    assetId: String,
    question: String,
    positionMs: Int
): PlayerCompanionAnswer {
    val activeUi = ui.value
    val responder: PlayerCompanionResponder? = if (configAiAccess(activeUi) == ConfigAiAccess.READY) {
        LlmClientFactory.createActive(activeUi.config.effectiveLlmSettings, playerHttpTransport)?.let { client ->
            { prompt ->
                val resp = client.complete(
                    LlmRequest(
                        messages = listOf(LlmMessage(role = LlmRole.USER, text = prompt)),
                        temperature = 0.2,
                        maxOutputTokens = 512
                    )
                )
                resp.text
            }
        }
    } else {
        null
    }
    return try {
        PlayerCompanionService(intelStore).answer(
            assetId = assetId,
            question = question,
            positionMs = positionMs,
            responder = responder
        )
    } catch (cancelled: CancellationException) {
        throw cancelled
    }
}

/** 记录一条观影事件（设置里关闭「AI 本地观看记忆」后不写入）。 */
suspend fun AppState.playerRecordWatchEvent(
    mediaId: String,
    episodeId: String?,
    kind: WatchEventKind,
    positionMs: Int,
    durationMs: Int
) {
    if (!ui.value.config.aiMemoryEnabled) return
    runCatching {
        intelStore.recordWatchEvent(
            WatchEvent(
                mediaId = mediaId,
                episodeId = episodeId,
                kind = kind,
                positionMs = positionMs,
                durationMs = durationMs
            )
        )
    }
}

/** 进程回收前保存当前激活播放器的目标与实时进度，供重建后从中断位置继续播放。 */
fun AppState.playerSaveInstanceState(): Bundle? {
    val target = ui.value.playerTarget ?: return null
    val livePos = activePlayerPositionProvider?.invoke()?.takeIf { it > 0L } ?: target.startOffsetMs
    return Bundle().apply {
        putString(KEY_PLAYER_MEDIA_ID, target.mediaId)
        target.episodeId?.let { putString(KEY_PLAYER_EPISODE_ID, it) }
        livePos?.let { putLong(KEY_PLAYER_OFFSET_MS, it) }
    }
}

/** 进程重建后恢复播放器目标与位置。 */
fun AppState.playerRestoreInstanceState(bundle: Bundle?) {
    bundle ?: return
    val mediaId = bundle.getString(KEY_PLAYER_MEDIA_ID)?.takeIf { it.isNotEmpty() } ?: return
    val episodeId = bundle.getString(KEY_PLAYER_EPISODE_ID)?.takeIf { it.isNotEmpty() }
    val offsetMs = if (bundle.containsKey(KEY_PLAYER_OFFSET_MS)) bundle.getLong(KEY_PLAYER_OFFSET_MS) else null
    openPlayer(mediaId = mediaId, episodeId = episodeId, offsetMs = offsetMs)
}
