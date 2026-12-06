package com.openfilmly.open_filmly.ui.screens

import android.app.Activity
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.openfilmly.core.media.TmdbEpisodeDetails
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.WatchEventKind
import com.openfilmly.core.playback.MediaTrackInfo
import com.openfilmly.core.playback.PlaybackEngine
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackResolverException
import com.openfilmly.core.playback.PlaybackSnapshot
import com.openfilmly.core.playback.PlaybackSource
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
import com.openfilmly.core.playback.PlaybackSubtitleSource
import com.openfilmly.core.playback.PlaybackUriClassifier
import com.openfilmly.core.playback.PlayerEpisodePanelLayout
import com.openfilmly.core.playback.PlayerEpisodeSelection
import com.openfilmly.core.playback.PlayerFormatting
import com.openfilmly.core.playback.PlayerPlaylistLogic
import com.openfilmly.core.playback.PlayerSmartSkipMarker
import com.openfilmly.core.playback.PreferredSubtitleSelection
import com.openfilmly.core.playback.SubtitlePreference
import com.openfilmly.core.playback.TransferRateEstimator
import com.openfilmly.core.playback.playerShouldPersistProgress
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.playerEpisodes
import com.openfilmly.open_filmly.state.playerIndexLocalSidecar
import com.openfilmly.open_filmly.state.playerMakeResolver
import com.openfilmly.open_filmly.state.playerRecordWatchEvent
import com.openfilmly.open_filmly.state.playerSeasonMeta
import com.openfilmly.open_filmly.state.playerSmartSkipMarkers
import com.openfilmly.open_filmly.state.playerTranscripts
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 移动端垂直手势类型：左侧调节亮度，右侧调节音量。 */
enum class PlayerVerticalGestureMode { NONE, BRIGHTNESS, VOLUME }

/** 移动端左右双击快进 / 快退方向提示。 */
enum class PlayerDoubleTapHint { NONE, BACKWARD, FORWARD }

/** 右侧抽屉（同一时间只开一个）。 */
enum class PlayerSidePanel { EPISODES, AUDIO, SUBTITLE, SPEED }

/** 伴看面板入参。 */
data class PlayerCompanionRequest(
    val assetId: String,
    val positionMs: Int,
    val title: String
)

/**
 * 播放器页会话状态机（1:1 对齐 Flutter `_PlayerPageState` 与 Swift `PlayerSessionModel`）。
 * 管理双引擎生命周期、进度记忆、观影事件、外挂字幕优选、跳过片头片尾、自动连播、系统亮度与媒体音量。
 */
@Stable
class PlayerSessionModel(
    val appState: AppState,
    private val baseMedia: Media,
    initialEpisodeId: String?,
    private val initialOffsetMs: Long?,
    private val appContext: Context,
    private val activity: Activity?
) {
    companion object {
        const val PERSIST_INTERVAL_MS = 5_000L
        const val CONTROLS_HIDE_DELAY_MS = 3_000L
        const val SKIP_STEP_MS = 10_000L
        const val AUTO_NEXT_DELAY_SECONDS = PlayerPlaylistLogic.AUTO_NEXT_DELAY_SECONDS
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private val maxStreamVolume: Int =
        audioManager?.getStreamMaxVolume(AudioManager.STREAM_MUSIC)?.coerceAtLeast(1) ?: 15

    // 当前条目状态
    var currentEpisode by mutableStateOf<Episode?>(null)
        private set
    var title by mutableStateOf(baseMedia.title)
        private set
    private var currentSource: PlaybackSource? = null
    private var assetKey: String = initialEpisodeId ?: baseMedia.id

    // 播放引擎与状态
    var activeEngine by mutableStateOf<PlaybackEngine?>(null)
        private set
    var currentEngineKind by mutableStateOf(appState.ui.value.preferredPlayer)
        private set
    var positionMs by mutableLongStateOf(max(0L, initialOffsetMs ?: 0L))
    var durationMs by mutableLongStateOf(0L)
        private set
    var bufferMs by mutableLongStateOf(0L)
        private set
    var playing by mutableStateOf(false)
        private set
    var buffering by mutableStateOf(true)
        private set
    var opening by mutableStateOf(true)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    var completed by mutableStateOf(false)
        private set
    var volume by mutableFloatStateOf(readSystemVolumePercent())
    var muted by mutableStateOf(volume <= 0f)
        private set
    var rate by mutableDoubleStateOf(1.0)
        private set
    var transferBytesPerSecond by mutableDoubleStateOf(0.0)
        private set

    var audioTracks by mutableStateOf<List<MediaTrackInfo>>(emptyList())
        private set
    var subtitleTracks by mutableStateOf<List<MediaTrackInfo>>(emptyList())
        private set
    var selectedAudioId by mutableStateOf<String?>(null)
        private set
    var selectedSubtitleId by mutableStateOf<String?>(null)
        private set
    var selectedExternalSubtitleUri by mutableStateOf<String?>(null)
        private set
    var externalSubs by mutableStateOf<List<PlaybackSubtitleSource>>(emptyList())
        private set
    var externalSubsLoaded by mutableStateOf(false)
        private set

    // 控制层状态
    var controlsVisible by mutableStateOf(true)
        private set
    var sidePanel by mutableStateOf<PlayerSidePanel?>(null)
    var screenLocked by mutableStateOf(false)
        private set
    var toast by mutableStateOf<String?>(null)
        private set
    var autoNextSeconds by mutableIntStateOf(0)
        private set
    var activeSkipMarker by mutableStateOf<PlayerSmartSkipMarker?>(null)
        private set

    // 移动端手势 HUD 状态
    var dragSeekOriginMs by mutableStateOf<Long?>(null)
        private set
    var dragSeekTargetMs by mutableStateOf<Long?>(null)
        private set
    var screenBrightness by mutableFloatStateOf(readInitialBrightness())
        private set
    var verticalGestureMode by mutableStateOf(PlayerVerticalGestureMode.NONE)
        private set
    var verticalHudVisible by mutableStateOf(false)
        private set
    var doubleTapHint by mutableStateOf(PlayerDoubleTapHint.NONE)
        private set
    var doubleTapAccumSeconds by mutableIntStateOf(0)
        private set

    // 剧集列表
    var episodes by mutableStateOf<List<Episode>>(emptyList())
        private set
    var episodeIndex by mutableIntStateOf(-1)
        private set
    var panelSeason by mutableIntStateOf(1)
    var episodePageIndex by mutableIntStateOf(0)
    var tmdbEpisodeMeta by mutableStateOf<Map<String, TmdbEpisodeDetails>>(emptyMap())
        private set
    var loadingSeasonMeta by mutableStateOf(false)
        private set

    // 弹层
    var companionRequest by mutableStateOf<PlayerCompanionRequest?>(null)

    // 派生属性
    val isShowPlayback: Boolean get() = currentEpisode != null || baseMedia.type == MediaType.TV
    val anySidePanelOpen: Boolean get() = sidePanel != null
    val hasNextEpisode: Boolean get() = PlayerPlaylistLogic.hasNext(episodeIndex, episodes.size)
    val hasPrevEpisode: Boolean get() = PlayerPlaylistLogic.hasPrevious(episodeIndex)
    val nextEpisode: Episode? get() = if (hasNextEpisode) episodes[episodeIndex + 1] else null
    val showsBufferingOverlay: Boolean get() = (buffering || opening) && error == null
    val gesturesBlocked: Boolean get() = screenLocked || anySidePanelOpen
    val mediaIdForProgress: String get() = currentEpisode?.id ?: baseMedia.id

    val isNetworkSource: Boolean
        get() {
            val uri = currentSource?.uri ?: baseMedia.path
            return PlaybackUriClassifier.isNetworkUri(uri)
        }

    val transferRateLabel: String
        get() = PlayerFormatting.formatTransferRate(
            transferBytesPerSecond,
            showZero = buffering || opening || isNetworkSource || controlsVisible
        )

    val embeddedSubtitleTracks: List<MediaTrackInfo>
        get() = subtitleTracks.filter { !it.isExternal && it.id != "-1" && it.id.isNotEmpty() }

    val uniqueExternalSubs: List<PlaybackSubtitleSource>
        get() {
            val seen = LinkedHashSet<String>()
            return externalSubs.filter { seen.add(it.uri) }
        }

    val subtitlesOff: Boolean
        get() = selectedSubtitleId == null && selectedExternalSubtitleUri == null

    fun isEmbeddedSubtitleSelected(track: MediaTrackInfo): Boolean =
        selectedExternalSubtitleUri == null && selectedSubtitleId == track.id

    val episodePanelLayout: PlayerEpisodePanelLayout
        get() = PlayerEpisodePanelLayout(episodes, panelSeason, episodePageIndex)

    fun globalIndex(episode: Episode): Int = episodes.indexOfFirst { it.id == episode.id }

    // 内部状态
    private var started = false
    private var closed = false
    private var isSwitching = false
    private var openGeneration = 0
    private var fallbackAttemptedGeneration = -1
    private var tickerJob: Job? = null
    private var engineObserveJob: Job? = null
    private var dragging = false
    private var dragSeekAccumDx = 0f
    private var volumeBeforeMute = max(20f, volume)
    private var lastPersistedMs = max(0L, initialOffsetMs ?: 0L)
    private var lastMemoryPlaying: Boolean? = null
    private var completedHandled = false
    private var autoSubtitleKey: String? = null
    private var applyingSubtitlePreference = false
    private var subtitlePreferencePending = false
    private var smartSkipMarkers: List<PlayerSmartSkipMarker> = emptyList()
    private val rateEstimator = TransferRateEstimator()
    private var lastRateSampleAtMs = 0L
    private var hideDeadlineMs: Long? = null
    private var toastDeadlineMs: Long? = null
    private var verticalHudDeadlineMs: Long? = null
    private var doubleTapHintDeadlineMs: Long? = null
    private var autoNextTickAtMs: Long? = null
    private val requestedSeasonMeta = mutableSetOf<Int>()
    private var wasPlayingBeforeBackground = false
    private var backgroundPositionMs = 0L
    private var pausedByAudioFocus = false
    private var audioFocusRequest: AudioFocusRequest? = null

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        scope.launch {
            when (focusChange) {
                AudioManager.AUDIOFOCUS_LOSS,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                    if (playing) {
                        pausedByAudioFocus = true
                        activeEngine?.pause()
                    }
                }
                AudioManager.AUDIOFOCUS_GAIN -> {
                    if (pausedByAudioFocus && !closed && error == null) {
                        pausedByAudioFocus = false
                        activeEngine?.setVolume(100)
                        activeEngine?.play()
                    }
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                    activeEngine?.setVolume(30)
                }
            }
        }
    }

    private fun readSystemVolumePercent(): Float {
        val mgr = audioManager ?: return 100f
        val cur = mgr.getStreamVolume(AudioManager.STREAM_MUSIC)
        return (cur.toFloat() / maxStreamVolume.toFloat() * 100f).coerceIn(0f, 100f)
    }

    private fun applySystemVolumePercent(percent: Float) {
        val mgr = audioManager ?: return
        val targetIndex = (percent / 100f * maxStreamVolume).roundToInt().coerceIn(0, maxStreamVolume)
        runCatching { mgr.setStreamVolume(AudioManager.STREAM_MUSIC, targetIndex, 0) }
    }

    private fun readInitialBrightness(): Float {
        val attrs = activity?.window?.attributes
        if (attrs != null && attrs.screenBrightness >= 0f) {
            return attrs.screenBrightness.coerceIn(0.05f, 1.0f)
        }
        val sys = runCatching {
            Settings.System.getInt(appContext.contentResolver, Settings.System.SCREEN_BRIGHTNESS)
        }.getOrDefault(128)
        return (sys / 255f).coerceIn(0.15f, 1.0f)
    }

    private fun applyWindowBrightness(value: Float) {
        val window = activity?.window ?: return
        val attrs = window.attributes
        attrs.screenBrightness = value.coerceIn(0.01f, 1.0f)
        window.attributes = attrs
    }

    private fun restoreWindowBrightness() {
        val window = activity?.window ?: return
        val attrs = window.attributes
        if (attrs.screenBrightness != WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE) {
            attrs.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            window.attributes = attrs
        }
    }

    private fun requestAudioFocus() {
        val mgr = audioManager ?: return
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build()
            )
            .setOnAudioFocusChangeListener(audioFocusListener)
            .build()
        audioFocusRequest = req
        runCatching { mgr.requestAudioFocus(req) }
    }

    private fun abandonAudioFocus() {
        val mgr = audioManager ?: return
        audioFocusRequest?.let { req ->
            runCatching { mgr.abandonAudioFocusRequest(req) }
        }
        audioFocusRequest = null
    }

    // MARK: 生命周期

    fun start(initialEpisodeId: String?) {
        if (started) return
        started = true
        appState.activePlayerCloseHandler = { handleBack() }
        appState.activePlayerPositionProvider = { positionMs }
        requestAudioFocus()
        startTicker()
        scheduleHideControls()

        scope.launch {
            var startAt = initialOffsetMs
            if (initialEpisodeId != null) {
                val list = appState.playerEpisodes(baseMedia.id, keeping = null)
                currentEpisode = list.firstOrNull { it.id == initialEpisodeId }
                if (currentEpisode != null) {
                    title = makeTitle(baseMedia, currentEpisode)
                    assetKey = currentEpisode!!.id
                }
            } else if (baseMedia.type == MediaType.TV) {
                val list = appState.playerEpisodes(baseMedia.id, keeping = null)
                val allProgress = runCatching { appState.progressRepository.getAll() }.getOrDefault(emptyMap())
                PlayerEpisodeSelection.episodeToOpen(list, allProgress)?.let { pick ->
                    currentEpisode = pick.episode
                    title = makeTitle(baseMedia, pick.episode)
                    assetKey = pick.episode.id
                    val resumed = pick.resumeMs
                    if (startAt == null && resumed != null) {
                        val ms = resumed.toLong()
                        startAt = ms
                        positionMs = ms
                        lastPersistedMs = ms
                    }
                }
            }

            if (startAt == null && positionMs > 0L) {
                startAt = positionMs
            } else if (startAt == null) {
                val saved = runCatching { appState.progressRepository.get(mediaIdForProgress) }.getOrNull()
                if (saved != null && saved.hasResumePoint) {
                    val ms = saved.positionMs.toLong()
                    startAt = ms
                    positionMs = ms
                    lastPersistedMs = ms
                }
            }

            launch { loadEpisodePlaylist() }
            openCurrent(startAtMs = startAt)
        }
    }

    fun onAppPaused() {
        if (closed) return
        wasPlayingBeforeBackground = playing
        backgroundPositionMs = positionMs
        scope.launch {
            if (playing) activeEngine?.pause()
            persistProgress(force = true)
        }
    }

    fun onAppResumed() {
        if (closed) return
        val resumePos = backgroundPositionMs
        if (wasPlayingBeforeBackground && error == null) {
            wasPlayingBeforeBackground = false
            scope.launch {
                if (resumePos > 0L) {
                    activeEngine?.seekTo((resumePos - 500L).coerceAtLeast(0L))
                }
                activeEngine?.play()
            }
        }
    }

    fun handleBack() {
        if (closed) return
        closed = true
        cancelAutoNext()
        appState.activePlayerCloseHandler = null
        appState.activePlayerPositionProvider = null
        restoreWindowBrightness()
        abandonAudioFocus()
        tickerJob?.cancel()
        tickerJob = null
        engineObserveJob?.cancel()
        engineObserveJob = null
        openGeneration += 1

        scope.launch {
            if (!completed) {
                appState.playerRecordWatchEvent(
                    mediaId = baseMedia.id,
                    episodeId = currentEpisode?.id,
                    kind = WatchEventKind.PAUSED,
                    positionMs = positionMs.toInt(),
                    durationMs = durationMs.toInt()
                )
            }
            persistProgress(force = true)
            runCatching { appState.playbackRouter.release() }
            activeEngine = null
            appState.clearPlayerTargetAndRefresh()
            scope.cancel()
        }
    }

    fun disposeWithoutBack() {
        if (closed) return
        closed = true
        appState.activePlayerCloseHandler = null
        appState.activePlayerPositionProvider = null
        restoreWindowBrightness()
        abandonAudioFocus()
        tickerJob?.cancel()
        engineObserveJob?.cancel()
        openGeneration += 1
        kotlinx.coroutines.CoroutineScope(Dispatchers.Main.immediate).launch {
            persistProgress(force = true)
            runCatching { appState.playbackRouter.release() }
        }
        scope.cancel()
    }

    // MARK: 打开媒体与内核热切

    fun retry() {
        scope.launch { openCurrent(startAtMs = positionMs) }
    }

    fun switchEngine(targetKind: PlaybackEngineKind) {
        if (closed || currentEngineKind == targetKind) return
        scope.launch {
            isSwitching = true
            try {
                val engine = appState.playbackRouter.switchEngineKeepingPosition(targetKind)
                if (engine != null) {
                    appState.setPreferredPlayer(targetKind)
                    currentEngineKind = engine.kind
                    bindEngine(engine)
                    engine.setVolume(if (muted) 0 else 100)
                    engine.setSpeed(rate.toFloat())
                    showToast("已切换至 ${targetKind.displayName}")
                }
            } catch (e: Exception) {
                showToast("切换内核失败：${e.message ?: e.javaClass.simpleName}")
            } finally {
                isSwitching = false
            }
        }
    }

    private suspend fun openCurrent(startAtMs: Long?) {
        if (closed) return
        openGeneration += 1
        val generation = openGeneration
        opening = true
        buffering = true
        playing = false
        error = null
        completed = false
        completedHandled = false
        externalSubs = emptyList()
        externalSubsLoaded = false
        autoSubtitleKey = null
        audioTracks = emptyList()
        subtitleTracks = emptyList()
        selectedAudioId = null
        selectedSubtitleId = null
        selectedExternalSubtitleUri = null
        smartSkipMarkers = emptyList()
        activeSkipMarker = null
        rateEstimator.reset()
        transferBytesPerSecond = 0.0
        cancelAutoNext()
        isSwitching = true

        try {
            if (baseMedia.type == MediaType.TV && currentEpisode == null) {
                throw PlaybackResolverException.NoEpisodes()
            }
            val source = appState.playerMakeResolver().resolve(baseMedia, currentEpisode)
            if (generation != openGeneration || closed) return
            currentSource = source

            scope.launch { loadSmartSkipMarkers(generation) }

            val descriptor = source.toDescriptor(
                title = title,
                startPositionMs = max(0L, startAtMs ?: 0L)
            )
            val preferred = appState.ui.value.preferredPlayer
            val hasAssSidecar = source.subtitles.any {
                val ext = it.uri.substringBefore('?').substringAfterLast('.', "").lowercase()
                ext == "ass" || ext == "ssa"
            }
            val effectivePreferred = if (hasAssSidecar) PlaybackEngineKind.LIBVLC else preferred
            val engine = appState.playbackRouter.open(descriptor, preferred = effectivePreferred)
            if (generation != openGeneration || closed) return
            currentEngineKind = engine.kind
            bindEngine(engine)
            engine.setVolume(if (muted) 0 else 100)
            engine.setSpeed(rate.toFloat())
            engine.play()
            isSwitching = false
            loadExternalSubtitles(source, generation)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (e: Exception) {
            if (generation != openGeneration || closed) return
            isSwitching = false
            opening = false
            buffering = false
            error = "无法打开媒体：${e.message ?: e.javaClass.simpleName}"
        }
    }

    private fun bindEngine(engine: PlaybackEngine) {
        activeEngine = engine
        engineObserveJob?.cancel()
        engineObserveJob = scope.launch {
            engine.snapshotFlow.collectLatest { snap ->
                if (!closed && !isSwitching) {
                    applyEngineSnapshot(snap)
                }
            }
        }
    }

    private fun applyEngineSnapshot(snap: PlaybackSnapshot) {
        if (!dragging && dragSeekTargetMs == null && snap.positionMs != positionMs) {
            positionMs = snap.positionMs
            val active = PlayerSmartSkipMarker.active(smartSkipMarkers, positionMs)
            if (active != activeSkipMarker) activeSkipMarker = active
            if (playerShouldPersistProgress(positionMs, lastPersistedMs, PERSIST_INTERVAL_MS)) {
                scope.launch { persistProgress(force = false) }
            }
        }
        if (snap.durationMs != durationMs) durationMs = snap.durationMs
        if (snap.bufferMs != bufferMs) bufferMs = snap.bufferMs

        val isPlayingNow = snap.isPlaying
        if (isPlayingNow != playing) {
            val previous = lastMemoryPlaying
            lastMemoryPlaying = isPlayingNow
            scope.launch {
                if (previous == null && isPlayingNow) {
                    appState.playerRecordWatchEvent(
                        baseMedia.id,
                        currentEpisode?.id,
                        if (positionMs > 1_000L) WatchEventKind.RESUMED else WatchEventKind.STARTED,
                        positionMs.toInt(),
                        durationMs.toInt()
                    )
                } else if (previous != null && previous != isPlayingNow && !snap.isCompleted) {
                    appState.playerRecordWatchEvent(
                        baseMedia.id,
                        currentEpisode?.id,
                        if (isPlayingNow) WatchEventKind.RESUMED else WatchEventKind.PAUSED,
                        positionMs.toInt(),
                        durationMs.toInt()
                    )
                }
            }
            playing = isPlayingNow
            if (playing) {
                markMediaReady()
                scheduleHideControls()
            }
        }
        if (snap.isBuffering != buffering) buffering = snap.isBuffering
        if (!buffering && (playing || durationMs > 0L)) markMediaReady()

        val err = snap.errorMessage?.trim()
        if (!err.isNullOrEmpty() && error != err) {
            if (snap.fallbackToLibVlcRecommended &&
                currentEngineKind == PlaybackEngineKind.EXOPLAYER &&
                fallbackAttemptedGeneration != openGeneration
            ) {
                fallbackAttemptedGeneration = openGeneration
                autoFallbackToLibVlc(openGeneration)
                return
            }
            error = err
            opening = false
            buffering = false
        }

        if (snap.audioTracks != audioTracks) audioTracks = snap.audioTracks
        if (snap.selectedAudioId != selectedAudioId) selectedAudioId = snap.selectedAudioId
        if (snap.selectedSubtitleId != selectedSubtitleId) selectedSubtitleId = snap.selectedSubtitleId
        if (snap.selectedExternalSubtitleUri != selectedExternalSubtitleUri) {
            selectedExternalSubtitleUri = snap.selectedExternalSubtitleUri
        }
        if (snap.subtitleTracks != subtitleTracks) {
            subtitleTracks = snap.subtitleTracks
            scope.launch { applyPreferredSubtitle() }
        }

        if (snap.isCompleted) {
            if (!completedHandled) {
                completedHandled = true
                completed = true
                scope.launch {
                    appState.playerRecordWatchEvent(
                        baseMedia.id, currentEpisode?.id, WatchEventKind.COMPLETED,
                        positionMs.toInt(), durationMs.toInt()
                    )
                    persistProgress(force = true)
                }
                when (PlayerPlaylistLogic.onCompleted(episodeIndex, episodes.size)) {
                    PlayerPlaylistLogic.CompletionAction.START_AUTO_NEXT_COUNTDOWN -> startAutoNextCountdown()
                    PlayerPlaylistLogic.CompletionAction.SHOW_FINISHED_TOAST -> {
                        showToast("播放完毕")
                        showControls()
                    }
                }
            }
        } else if (completedHandled) {
            completedHandled = false
            completed = false
        }
    }

    private fun autoFallbackToLibVlc(generation: Int) {
        if (closed || generation != openGeneration) return
        scope.launch {
            if (closed || generation != openGeneration) return@launch
            isSwitching = true
            error = null
            opening = true
            buffering = true
            playing = false
            autoSubtitleKey = null
            lastMemoryPlaying = null
            try {
                val engine = appState.playbackRouter.switchEngineKeepingPosition(PlaybackEngineKind.LIBVLC)
                if (generation != openGeneration || closed) return@launch
                if (engine != null) {
                    // 仅当前片源临时切换至 LibVLC 软解兜底，不修改用户全局 preferredPlayer 偏好。
                    currentEngineKind = engine.kind
                    bindEngine(engine)
                    engine.setVolume(if (muted) 0 else 100)
                    engine.setSpeed(rate.toFloat())
                    engine.play()
                    showToast("硬件解码不支持此格式，已自动切换至 LibVLC")
                } else {
                    opening = false
                    buffering = false
                    error = "自动切换 LibVLC 失败：未找到可用片源"
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (generation != openGeneration || closed) return@launch
                opening = false
                buffering = false
                error = "自动切换 LibVLC 失败：${e.message ?: e.javaClass.simpleName}"
            } finally {
                isSwitching = false
            }
        }
    }

    private fun markMediaReady() {
        if (opening) opening = false
    }

    // MARK: 定时循环与速率采样

    private fun startTicker() {
        tickerJob?.cancel()
        tickerJob = scope.launch {
            while (isActive && !closed) {
                val nowMs = System.currentTimeMillis()
                advanceTimers(nowMs)
                if (nowMs - lastRateSampleAtMs >= 800L) {
                    lastRateSampleAtMs = nowMs
                    rateEstimator.sample(
                        nowMs = nowMs,
                        bufferMs = bufferMs,
                        positionMs = positionMs,
                        isPlaying = playing,
                        isBuffering = buffering,
                        isOpening = opening
                    )
                    if (rateEstimator.bytesPerSecond != transferBytesPerSecond) {
                        transferBytesPerSecond = rateEstimator.bytesPerSecond
                    }
                }
                delay(200L)
            }
        }
    }

    private fun advanceTimers(nowMs: Long) {
        hideDeadlineMs?.let { deadline ->
            if (nowMs >= deadline) {
                hideDeadlineMs = null
                if (!dragging && error == null && !anySidePanelOpen && !opening &&
                    companionRequest == null && controlsVisible
                ) {
                    controlsVisible = false
                }
            }
        }
        toastDeadlineMs?.let { deadline ->
            if (nowMs >= deadline) {
                toastDeadlineMs = null
                toast = null
            }
        }
        verticalHudDeadlineMs?.let { deadline ->
            if (nowMs >= deadline) {
                verticalHudDeadlineMs = null
                verticalHudVisible = false
                verticalGestureMode = PlayerVerticalGestureMode.NONE
            }
        }
        doubleTapHintDeadlineMs?.let { deadline ->
            if (nowMs >= deadline) {
                doubleTapHintDeadlineMs = null
                doubleTapHint = PlayerDoubleTapHint.NONE
                doubleTapAccumSeconds = 0
            }
        }
        autoNextTickAtMs?.let { nextTick ->
            if (nowMs >= nextTick) {
                val remaining = PlayerPlaylistLogic.tickCountdown(autoNextSeconds)
                if (remaining == 0) {
                    autoNextTickAtMs = null
                    autoNextSeconds = 0
                    playAdjacentEpisode(1)
                } else {
                    autoNextSeconds = remaining
                    autoNextTickAtMs = nextTick + 1_000L
                }
            }
        }
    }

    // MARK: 字幕与跳过片头片尾

    private suspend fun loadExternalSubtitles(source: PlaybackSource, generation: Int) {
        val found = source.subtitles.toMutableList()
        val localPath = PlaybackUriClassifier.localFilePath(source.uri)
        if (localPath != null && found.isEmpty()) {
            val segments = appState.playerTranscripts(assetKey)
            if (segments.isNotEmpty()) {
                val lang = segments.map { it.language.trim() }.firstOrNull { it.isNotEmpty() && it != "und" } ?: "source"
                val dir = File(appContext.cacheDir, "ai_subtitles")
                val file = runCatching {
                    com.openfilmly.core.intelligence.PlayerTranscriptSubtitleExporter.writeSrt(segments, assetKey, dir)
                }.getOrNull()
                if (file != null) {
                    found += PlaybackSubtitleSource(
                        uri = com.openfilmly.core.playback.PlaybackUrlBuilder.fileUri(file.path),
                        title = "AI 转录 · $lang",
                        language = lang
                    )
                }
            }
        }
        if (generation != openGeneration || closed) return
        externalSubs = found
        externalSubsLoaded = true
        applyPreferredSubtitle()
    }

    private suspend fun applyPreferredSubtitle() {
        if (closed) return
        if (applyingSubtitlePreference) {
            subtitlePreferencePending = true
            return
        }
        applyingSubtitlePreference = true
        try {
            do {
                subtitlePreferencePending = false
                val selected = SubtitlePreference.choose(subtitleTracks, externalSubs)
                if (selected == null || selected.key == autoSubtitleKey) continue
                when (selected) {
                    is PreferredSubtitleSelection.External ->
                        activeEngine?.addExternalSubtitle(selected.source.uri, selected.source.title)
                    is PreferredSubtitleSelection.Embedded ->
                        activeEngine?.selectSubtitleTrack(selected.track.id)
                }
                autoSubtitleKey = selected.key
            } while (subtitlePreferencePending && !closed)
        } finally {
            applyingSubtitlePreference = false
        }
    }

    private suspend fun loadSmartSkipMarkers(generation: Int) {
        val markers = appState.playerSmartSkipMarkers(assetKey)
        if (generation != openGeneration || closed) return
        smartSkipMarkers = markers
        activeSkipMarker = PlayerSmartSkipMarker.active(markers, positionMs)
    }

    // MARK: 进度保存

    private suspend fun persistProgress(force: Boolean) {
        if (durationMs <= 0L) return
        val targetId = mediaIdForProgress
        val snapshot = PlaybackProgress.capture(
            mediaId = targetId,
            positionMs = positionMs.toInt(),
            durationMs = durationMs.toInt(),
            completed = completed
        )
        if (snapshot == null) {
            if (force) runCatching { appState.progressRepository.delete(targetId) }
            return
        }
        lastPersistedMs = snapshot.positionMs.toLong()
        runCatching { appState.progressRepository.upsert(snapshot) }
    }

    // MARK: 控制层交互

    fun scheduleHideControls() {
        if (anySidePanelOpen || companionRequest != null) {
            hideDeadlineMs = null
            return
        }
        hideDeadlineMs = System.currentTimeMillis() + CONTROLS_HIDE_DELAY_MS
    }

    fun showControls() {
        if (!controlsVisible) controlsVisible = true
        scheduleHideControls()
    }

    fun toggleControls() {
        if (controlsVisible) {
            hideDeadlineMs = null
            controlsVisible = false
        } else {
            showControls()
        }
    }

    fun surfaceTapped() {
        if (anySidePanelOpen) {
            closeAllSidePanels()
        } else {
            toggleControls()
        }
    }

    fun showToast(message: String) {
        toast = message
        toastDeadlineMs = System.currentTimeMillis() + 1_000L
    }

    fun togglePlay() {
        cancelAutoNext()
        val wasPlaying = playing
        scope.launch {
            if (wasPlaying) activeEngine?.pause() else activeEngine?.play()
        }
        showControls()
    }

    fun skip(deltaMs: Long, showsToast: Boolean = true) {
        cancelAutoNext()
        val clamped = PlayerPlaylistLogic.skipTarget(positionMs, deltaMs, durationMs)
        positionMs = clamped
        scope.launch {
            activeEngine?.seekTo(clamped)
            appState.playerRecordWatchEvent(
                baseMedia.id, currentEpisode?.id, WatchEventKind.SEEKED,
                clamped.toInt(), durationMs.toInt()
            )
        }
        if (showsToast) {
            val sec = abs(deltaMs) / 1000L
            showToast(if (deltaMs < 0) "−${sec}s" else "+${sec}s")
        }
        showControls()
    }

    fun seekToMs(targetMs: Long) {
        val clamped = targetMs.coerceIn(0L, if (durationMs > 0L) durationMs else Long.MAX_VALUE)
        positionMs = clamped
        scope.launch { activeEngine?.seekTo(clamped) }
    }

    fun updateRate(value: Double) {
        val clamped = PlayerFormatting.clampRate(value)
        rate = clamped
        scope.launch { activeEngine?.setSpeed(clamped.toFloat()) }
        showToast(PlayerFormatting.formatRate(clamped))
    }

    fun toggleMute() {
        if (muted || volume <= 0f) {
            val restore = if (volumeBeforeMute > 5f) volumeBeforeMute else 60f
            volume = restore
            muted = false
            applySystemVolumePercent(restore)
            scope.launch { activeEngine?.setVolume(100) }
            showToast("取消静音")
        } else {
            volumeBeforeMute = volume
            volume = 0f
            muted = true
            applySystemVolumePercent(0f)
            scope.launch { activeEngine?.setVolume(0) }
            showToast("静音")
        }
        showControls()
    }

    fun skipActiveMarker() {
        val marker = activeSkipMarker ?: return
        activeSkipMarker = null
        positionMs = marker.endMs.toLong()
        scope.launch {
            activeEngine?.seekTo(marker.endMs.toLong())
            appState.playerRecordWatchEvent(
                baseMedia.id,
                currentEpisode?.id,
                if (marker.kind == "outro") WatchEventKind.SKIPPED_CREDITS else WatchEventKind.SKIPPED_INTRO,
                marker.endMs,
                durationMs.toInt()
            )
        }
        showToast(marker.label)
    }

    // MARK: 进度条拖动

    fun sliderDragBegan() {
        dragging = true
        cancelAutoNext()
        hideDeadlineMs = null
    }

    fun sliderDragChanged(valueMs: Long) {
        positionMs = valueMs.coerceIn(0L, max(0L, durationMs))
    }

    fun sliderDragEnded(valueMs: Long) {
        val target = valueMs.coerceIn(0L, max(0L, durationMs))
        positionMs = target
        scope.launch {
            activeEngine?.seekTo(target)
            delay(350L)
            dragging = false
        }
        scheduleHideControls()
    }

    // MARK: 音轨 / 字幕

    fun selectAudioTrack(track: MediaTrackInfo) {
        selectedAudioId = track.id
        scope.launch { activeEngine?.selectAudioTrack(track.id) }
    }

    fun selectEmbeddedSubtitle(track: MediaTrackInfo) {
        selectedSubtitleId = track.id
        selectedExternalSubtitleUri = null
        scope.launch { activeEngine?.selectSubtitleTrack(track.id) }
    }

    fun disableSubtitles() {
        selectedSubtitleId = null
        selectedExternalSubtitleUri = null
        scope.launch { activeEngine?.selectSubtitleTrack(null) }
    }

    fun selectExternalSubtitle(subtitle: PlaybackSubtitleSource) {
        selectedExternalSubtitleUri = subtitle.uri
        scope.launch { activeEngine?.addExternalSubtitle(subtitle.uri, subtitle.title) }
    }

    fun importSubtitleFromContentUri(uri: Uri) {
        scope.launch {
            val imported = withContext(Dispatchers.IO) {
                val dir = File(appContext.cacheDir, "picked_subtitles").apply { mkdirs() }
                val displayName = resolveOpenableDisplayName(uri) ?: "external_${UUID.randomUUID().toString().take(8)}.srt"
                val dest = File(dir, "${UUID.randomUUID().toString().take(8)}-$displayName")
                appContext.contentResolver.openInputStream(uri)?.use { input ->
                    dest.outputStream().use { output -> input.copyTo(output) }
                } ?: return@withContext null
                PlaybackSubtitleSource(
                    uri = com.openfilmly.core.playback.PlaybackUrlBuilder.fileUri(dest.path),
                    title = displayName
                )
            }
            if (imported == null) {
                showToast("无法读取所选字幕文件")
                scheduleHideControls()
                return@launch
            }
            if (externalSubs.none { it.title == imported.title }) {
                externalSubs = externalSubs + imported
            }
            selectedExternalSubtitleUri = imported.uri
            autoSubtitleKey = PreferredSubtitleSelection.External(imported).key
            activeEngine?.addExternalSubtitle(imported.uri, imported.title)
            showToast("已加载字幕：${imported.title}")
            scheduleHideControls()
        }
    }

    private fun resolveOpenableDisplayName(uri: Uri): String? = runCatching {
        appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0)?.trim()?.takeIf { it.isNotEmpty() } else null
        }
    }.getOrNull()

    // MARK: 右侧抽屉

    fun closeAllSidePanels() {
        if (!anySidePanelOpen) return
        sidePanel = null
        scheduleHideControls()
    }

    private fun openPanel(panel: PlayerSidePanel) {
        sidePanel = panel
        controlsVisible = true
        hideDeadlineMs = null
    }

    fun openEpisodePanel() {
        if (episodes.isEmpty()) return
        syncPanelToPlayingEpisode()
        openPanel(PlayerSidePanel.EPISODES)
        ensureSeasonMeta(panelSeason)
    }

    fun openAudioPanel() = openPanel(PlayerSidePanel.AUDIO)
    fun openSubtitlePanel() = openPanel(PlayerSidePanel.SUBTITLE)
    fun openMobileSpeedPanel() = openPanel(PlayerSidePanel.SPEED)

    fun selectPanelSeason(season: Int, keepPlayingPage: Boolean) {
        panelSeason = season
        if (keepPlayingPage && episodeIndex >= 0 && episodes[episodeIndex].seasonNumber == season) {
            syncPanelToPlayingEpisode()
        } else {
            episodePageIndex = 0
        }
        ensureSeasonMeta(season)
    }

    // MARK: 剧集与连播

    private suspend fun loadEpisodePlaylist() {
        if (!isShowPlayback) return
        val list = appState.playerEpisodes(baseMedia.id, keeping = currentEpisode)
        if (closed) return
        episodes = list
        episodeIndex = currentEpisode?.let { cur -> list.indexOfFirst { it.id == cur.id } } ?: -1
        if (episodeIndex >= 0) {
            syncPanelToPlayingEpisode()
        } else {
            panelSeason = list.firstOrNull()?.seasonNumber ?: 1
        }
        ensureSeasonMeta(panelSeason)
    }

    private fun ensureSeasonMeta(seasonNumber: Int) {
        if (!isShowPlayback || !requestedSeasonMeta.add(seasonNumber)) return
        loadingSeasonMeta = true
        scope.launch {
            val meta = appState.playerSeasonMeta(baseMedia, seasonNumber)
            if (meta.isNotEmpty()) {
                val merged = tmdbEpisodeMeta.toMutableMap()
                meta.forEach { (epNo, details) -> merged["$seasonNumber:$epNo"] = details }
                tmdbEpisodeMeta = merged
            } else {
                requestedSeasonMeta.remove(seasonNumber)
            }
            loadingSeasonMeta = false
        }
    }

    fun metaFor(episode: Episode): TmdbEpisodeDetails? =
        tmdbEpisodeMeta["${episode.seasonNumber}:${episode.episodeNumber}"]

    fun displayEpisodeTitle(episode: Episode): String =
        PlayerFormatting.displayEpisodeTitle(episode, metaFor(episode)?.name)

    private fun syncPanelToPlayingEpisode() {
        if (episodeIndex < 0 || episodeIndex >= episodes.size) return
        val current = episodes[episodeIndex]
        panelSeason = current.seasonNumber
        episodePageIndex = PlayerEpisodePanelLayout.pageIndex(current.episodeNumber)
    }

    fun playAdjacentEpisode(delta: Int) {
        val target = episodeIndex + delta
        if (target !in episodes.indices) return
        playEpisodeAt(target, toastMessage = if (delta > 0) "下一集" else "上一集")
    }

    fun playEpisodeAt(targetIndex: Int, toastMessage: String? = null) {
        cancelAutoNext()
        if (targetIndex !in episodes.indices || closed) return
        scope.launch {
            persistProgress(force = true)
            val episode = episodes[targetIndex]
            isSwitching = true
            runCatching { activeEngine?.stop() }
            currentEpisode = episode
            assetKey = episode.id
            lastMemoryPlaying = null
            title = makeTitle(baseMedia, episode)
            episodeIndex = targetIndex
            syncPanelToPlayingEpisode()
            positionMs = 0L
            durationMs = 0L
            bufferMs = 0L
            lastPersistedMs = 0L
            openCurrent(startAtMs = null)
            if (toastMessage != null) showToast(toastMessage)
        }
    }

    private fun startAutoNextCountdown() {
        cancelAutoNext()
        autoNextSeconds = AUTO_NEXT_DELAY_SECONDS
        autoNextTickAtMs = System.currentTimeMillis() + 1_000L
        showControls()
    }

    fun cancelAutoNext() {
        autoNextTickAtMs = null
        if (autoNextSeconds != 0) autoNextSeconds = 0
    }

    // MARK: AI 伴看

    fun openCompanion() {
        hideDeadlineMs = null
        appState.requireAiPro {
            scope.launch { presentCompanion() }
        }
    }

    private suspend fun presentCompanion() {
        var segments = appState.playerTranscripts(assetKey)
        val uri = currentSource?.uri
        val localPath = uri?.let { PlaybackUriClassifier.localFilePath(it) }
        if (segments.isEmpty() && localPath != null) {
            appState.playerIndexLocalSidecar(assetKey, title, localPath)
            segments = appState.playerTranscripts(assetKey)
        }
        if (segments.isEmpty()) {
            showToast(
                if (localPath == null) "AI Companion 当前只支持本地或已索引媒体"
                else "这部媒体还没有可用字幕。可先放同目录 .srt，或在 Media Intelligence 里建立索引"
            )
            return
        }
        if (closed) return
        controlsVisible = true
        companionRequest = PlayerCompanionRequest(
            assetId = assetKey,
            positionMs = positionMs.toInt(),
            title = title
        )
    }

    fun dismissCompanion() {
        companionRequest = null
        scheduleHideControls()
    }

    fun jumpFromCompanion(targetMs: Int) {
        seekToMs(targetMs.toLong())
        dismissCompanion()
    }

    fun openAiSettingsFromCompanion() {
        companionRequest = null
        handleBack()
        appState.shellPush(com.openfilmly.open_filmly.state.AppDestination.AiSettings())
    }

    // MARK: 移动端手势

    fun toggleScreenLock() {
        screenLocked = !screenLocked
        if (screenLocked) sidePanel = null
        showToast(if (screenLocked) "屏幕已锁定" else "屏幕已解锁")
        scheduleHideControls()
    }

    /** 三区双击：左 1/3 快退 10s、中 1/3 暂停 / 播放、右 1/3 快进 10s。返回触发的手势类型用于触感反馈。 */
    fun handleMobileDoubleTap(x: Float, rawWidth: Float): Int {
        if (gesturesBlocked) return 0
        val width = rawWidth.coerceIn(320f, 2400f)
        return when {
            x < width / 3f -> {
                triggerDoubleTapHint(PlayerDoubleTapHint.BACKWARD)
                skip(-SKIP_STEP_MS, showsToast = false)
                1 // light impact
            }
            x > width * 2f / 3f -> {
                triggerDoubleTapHint(PlayerDoubleTapHint.FORWARD)
                skip(SKIP_STEP_MS, showsToast = false)
                1 // light impact
            }
            else -> {
                togglePlay()
                2 // selection click
            }
        }
    }

    private fun triggerDoubleTapHint(hint: PlayerDoubleTapHint) {
        if (doubleTapHint == hint) {
            doubleTapAccumSeconds += (SKIP_STEP_MS / 1000L).toInt()
        } else {
            doubleTapHint = hint
            doubleTapAccumSeconds = (SKIP_STEP_MS / 1000L).toInt()
        }
        doubleTapHintDeadlineMs = System.currentTimeMillis() + 680L
    }

    fun horizontalDragBegan() {
        if (gesturesBlocked || durationMs <= 0L) return
        hideDeadlineMs = null
        verticalHudDeadlineMs = null
        verticalHudVisible = false
        verticalGestureMode = PlayerVerticalGestureMode.NONE
        dragSeekOriginMs = positionMs
        dragSeekTargetMs = positionMs
        dragSeekAccumDx = 0f
    }

    fun horizontalDragChanged(deltaDx: Float, screenWidth: Float) {
        val origin = dragSeekOriginMs ?: return
        if (durationMs <= 0L) return
        dragSeekAccumDx += deltaDx
        dragSeekTargetMs = PlayerPlaylistLogic.dragSeekTarget(origin, dragSeekAccumDx, screenWidth, durationMs)
    }

    fun horizontalDragEnded() {
        val target = dragSeekTargetMs ?: return
        positionMs = target
        dragSeekAccumDx = 0f
        dragging = true
        scope.launch {
            activeEngine?.seekTo(target)
            dragSeekOriginMs = null
            dragSeekTargetMs = null
            delay(350L)
            dragging = false
        }
        scheduleHideControls()
    }

    fun horizontalDragCancelled() {
        if (dragSeekTargetMs == null) return
        dragSeekOriginMs = null
        dragSeekTargetMs = null
        dragSeekAccumDx = 0f
        scheduleHideControls()
    }

    fun verticalDragBegan(isLeftHalf: Boolean) {
        if (gesturesBlocked) return
        hideDeadlineMs = null
        verticalHudDeadlineMs = null
        verticalGestureMode = if (isLeftHalf) PlayerVerticalGestureMode.BRIGHTNESS else PlayerVerticalGestureMode.VOLUME
        verticalHudVisible = true
    }

    fun verticalDragChanged(deltaY: Float, screenHeight: Float) {
        if (verticalGestureMode == PlayerVerticalGestureMode.NONE) return
        val height = screenHeight.coerceIn(240f, 1200f)
        val deltaRatio = -deltaY / (height * 0.65f)
        when (verticalGestureMode) {
            PlayerVerticalGestureMode.BRIGHTNESS -> {
                val next = (screenBrightness + deltaRatio * 0.85f).coerceIn(0.05f, 1.0f)
                screenBrightness = next
                verticalHudVisible = true
                applyWindowBrightness(next)
            }
            PlayerVerticalGestureMode.VOLUME -> {
                val next = (volume + deltaRatio * 100f).coerceIn(0f, 100f)
                volume = next
                muted = next <= 0.5f
                if (next > 0.5f) volumeBeforeMute = next
                verticalHudVisible = true
                applySystemVolumePercent(next)
                scope.launch { activeEngine?.setVolume(if (muted) 0 else 100) }
            }
            PlayerVerticalGestureMode.NONE -> Unit
        }
    }

    fun verticalDragEnded() {
        if (!verticalHudVisible) return
        verticalHudDeadlineMs = System.currentTimeMillis() + 480L
        scheduleHideControls()
    }

    private fun makeTitle(media: Media, episode: Episode?): String =
        if (episode == null) media.title else "${media.title} - ${PlayerFormatting.episodeLabel(episode)}"
}
