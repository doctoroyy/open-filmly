package com.openfilmly.open_filmly.playback

import android.content.Context
import android.net.Uri
import android.view.ViewGroup
import androidx.annotation.OptIn
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView
import com.openfilmly.core.playback.MediaTrackInfo
import com.openfilmly.core.playback.PlaybackEngine
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackSnapshot
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
import com.openfilmly.core.playback.PlaybackUriClassifier
import com.openfilmly.core.playback.PlaybackUrlBuilder
import com.openfilmly.core.playback.SubtitleFileNormalizer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.interfaces.IMedia
import org.videolan.libvlc.util.VLCVideoLayout
import java.io.File
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt
import org.videolan.libvlc.Media as VlcMedia
import org.videolan.libvlc.MediaPlayer as VlcMediaPlayer

/**
 * 原生 Media3 ExoPlayer 引擎实现（硬件优先解码引擎）。
 */
@OptIn(UnstableApi::class)
class Media3ExoPlayerEngine(
    context: Context
) : PlaybackEngine {
    override val kind: PlaybackEngineKind = PlaybackEngineKind.EXOPLAYER

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _snapshot = MutableStateFlow(PlaybackSnapshot(engine = kind))
    override val snapshotFlow: StateFlow<PlaybackSnapshot> = _snapshot.asStateFlow()
    override val events: Flow<PlaybackSnapshot> = snapshotFlow

    val exoPlayer: ExoPlayer = ExoPlayer.Builder(appContext)
        .setLoadControl(
            DefaultLoadControl.Builder()
                .setBufferDurationsMs(30_000, 90_000, 1_500, 3_000)
                .build()
        )
        .build()
    private val subtitleNormalizer = SubtitleFileNormalizer(File(appContext.cacheDir, "exo_subtitles"))
    private var tickerJob: Job? = null
    private var currentHeaders: Map<String, String> = emptyMap()
    private val externalSubtitleByLabel = LinkedHashMap<String, String>()
    private var selectedExternalUri: String? = null
    private var lastLoadedStartPositionMs: Long = 0L

    init {
        exoPlayer.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                refreshSnapshot(stateOverride = playbackState)
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                refreshSnapshot()
            }

            override fun onTracksChanged(tracks: androidx.media3.common.Tracks) {
                refreshSnapshot()
            }

            override fun onPlayerError(error: PlaybackException) {
                val shouldFallback = error.errorCode in 3000..5999
                _snapshot.value = _snapshot.value.copy(
                    status = PlaybackStatus.ERROR,
                    isBuffering = false,
                    errorMessage = error.localizedMessage ?: "ExoPlayer 解码失败 (${error.errorCodeName})",
                    fallbackToLibVlcRecommended = shouldFallback
                )
            }
        })
    }

    override suspend fun load(source: PlaybackSourceDescriptor) {
        withContext(Dispatchers.Main.immediate) {
            currentHeaders = source.headers
            externalSubtitleByLabel.clear()
            selectedExternalUri = null
            lastLoadedStartPositionMs = source.startPositionMs.coerceAtLeast(0L)
            _snapshot.value = _snapshot.value.copy(
                status = PlaybackStatus.PREPARING,
                isBuffering = true,
                errorMessage = null,
                fallbackToLibVlcRecommended = false
            )

            val uri = resolvePlayableUri(source.urlOrPath)
            val subtitleConfigs = source.externalSubtitles.mapIndexed { idx, subPath ->
                val normalizedUri = normalizeSubtitleUri(subPath)
                val label = File(PlaybackUriClassifier.localFilePath(subPath) ?: subPath).name.ifEmpty { "外挂字幕 ${idx + 1}" }
                externalSubtitleByLabel[label] = subPath
                MediaItem.SubtitleConfiguration.Builder(normalizedUri)
                    .setMimeType(guessSubtitleMime(subPath))
                    .setLabel(label)
                    .setLanguage("zh")
                    .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                    .build()
            }

            val mediaItem = MediaItem.Builder()
                .setUri(uri)
                .setSubtitleConfigurations(subtitleConfigs)
                .build()

            applyMediaItem(mediaItem, startPosMs = lastLoadedStartPositionMs, playWhenReady = true)
            startTicker()
            refreshSnapshot()
        }
    }

    override suspend fun play() {
        withContext(Dispatchers.Main.immediate) {
            if (exoPlayer.playbackState == Player.STATE_ENDED) {
                exoPlayer.seekTo(0L)
            }
            exoPlayer.play()
            refreshSnapshot()
        }
    }

    override suspend fun pause() {
        withContext(Dispatchers.Main.immediate) {
            exoPlayer.pause()
            refreshSnapshot()
        }
    }

    override suspend fun seekTo(positionMs: Long) {
        withContext(Dispatchers.Main.immediate) {
            exoPlayer.seekTo(positionMs.coerceAtLeast(0L))
            refreshSnapshot()
        }
    }

    override suspend fun setSpeed(speed: Float) {
        withContext(Dispatchers.Main.immediate) {
            val clamped = speed.coerceIn(0.25f, 4.0f)
            exoPlayer.setPlaybackSpeed(clamped)
            _snapshot.value = _snapshot.value.copy(playbackSpeed = clamped)
        }
    }

    override suspend fun setVolume(volume: Int) {
        withContext(Dispatchers.Main.immediate) {
            val clamped = volume.coerceIn(0, 100)
            exoPlayer.volume = clamped / 100f
            _snapshot.value = _snapshot.value.copy(volume = clamped)
        }
    }

    override suspend fun selectAudioTrack(trackId: String) {
        withContext(Dispatchers.Main.immediate) {
            val parts = trackId.split(":")
            val groupIdx = parts.getOrNull(0)?.toIntOrNull() ?: return@withContext
            val trackIdx = parts.getOrNull(1)?.toIntOrNull() ?: return@withContext
            val group = exoPlayer.currentTracks.groups.getOrNull(groupIdx) ?: return@withContext
            val params = exoPlayer.trackSelectionParameters.buildUpon()
                .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, trackIdx))
                .build()
            exoPlayer.trackSelectionParameters = params
            refreshSnapshot()
        }
    }

    override suspend fun selectSubtitleTrack(trackId: String?) {
        withContext(Dispatchers.Main.immediate) {
            val builder = exoPlayer.trackSelectionParameters.buildUpon()
            if (trackId == null || trackId == "-1") {
                selectedExternalUri = null
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            } else {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                val parts = trackId.split(":")
                val groupIdx = parts.getOrNull(0)?.toIntOrNull()
                val trackIdx = parts.getOrNull(1)?.toIntOrNull()
                if (groupIdx != null && trackIdx != null) {
                    val group = exoPlayer.currentTracks.groups.getOrNull(groupIdx)
                    if (group != null) {
                        val fmt = group.getTrackFormat(trackIdx)
                        selectedExternalUri = fmt.label?.let { externalSubtitleByLabel[it] }
                        builder.setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, trackIdx))
                    }
                }
            }
            exoPlayer.trackSelectionParameters = builder.build()
            refreshSnapshot()
        }
    }

    override suspend fun addExternalSubtitle(pathOrUrl: String, label: String) {
        withContext(Dispatchers.Main.immediate) {
            val currentItem = exoPlayer.currentMediaItem ?: return@withContext
            val pos = exoPlayer.currentPosition.coerceAtLeast(0L)
            val wasPlaying = exoPlayer.isPlaying || exoPlayer.playWhenReady
            val normalizedUri = normalizeSubtitleUri(pathOrUrl)
            externalSubtitleByLabel[label] = pathOrUrl
            selectedExternalUri = pathOrUrl

            val existing = currentItem.localConfiguration?.subtitleConfigurations.orEmpty()
                .filterNot { it.label == label }
            val added = MediaItem.SubtitleConfiguration.Builder(normalizedUri)
                .setMimeType(guessSubtitleMime(pathOrUrl))
                .setLabel(label)
                .setLanguage("zh")
                .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                .build()
            val updated = currentItem.buildUpon()
                .setSubtitleConfigurations(existing + added)
                .build()
            val params = exoPlayer.trackSelectionParameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .build()
            exoPlayer.trackSelectionParameters = params
            applyMediaItem(updated, startPosMs = pos, playWhenReady = wasPlaying)
        }
    }

    override suspend fun stop() {
        withContext(Dispatchers.Main.immediate) {
            tickerJob?.cancel()
            tickerJob = null
            exoPlayer.stop()
            exoPlayer.clearMediaItems()
            _snapshot.value = _snapshot.value.copy(
                status = PlaybackStatus.IDLE,
                isBuffering = false
            )
        }
    }

    override suspend fun release() {
        withContext(Dispatchers.Main.immediate) {
            tickerJob?.cancel()
            tickerJob = null
            subtitleNormalizer.cleanup()
            exoPlayer.release()
        }
    }

    private fun applyMediaItem(mediaItem: MediaItem, startPosMs: Long, playWhenReady: Boolean) {
        if (currentHeaders.isNotEmpty()) {
            val httpFactory = DefaultHttpDataSource.Factory()
                .setAllowCrossProtocolRedirects(true)
                .setDefaultRequestProperties(currentHeaders)
            val dataSourceFactory = DefaultDataSource.Factory(appContext, httpFactory)
            val mediaSource = DefaultMediaSourceFactory(dataSourceFactory).createMediaSource(mediaItem)
            if (startPosMs > 0L) {
                exoPlayer.setMediaSource(mediaSource, startPosMs)
            } else {
                exoPlayer.setMediaSource(mediaSource)
            }
        } else {
            if (startPosMs > 0L) {
                exoPlayer.setMediaItem(mediaItem, startPosMs)
            } else {
                exoPlayer.setMediaItem(mediaItem)
            }
        }
        exoPlayer.prepare()
        exoPlayer.playWhenReady = playWhenReady
    }

    private fun normalizeSubtitleUri(pathOrUrl: String): Uri {
        val lower = pathOrUrl.lowercase(Locale.ROOT)
        if (lower.startsWith("http://") || lower.startsWith("https://") || lower.startsWith("content://")) {
            return Uri.parse(pathOrUrl)
        }
        val localPath = PlaybackUriClassifier.localFilePath(pathOrUrl)
        if (localPath != null) {
            val file = File(localPath)
            if (file.isFile) {
                val normalized = runCatching { subtitleNormalizer.normalizedCopy(file) }.getOrNull()
                if (normalized != null) return Uri.fromFile(normalized)
            }
        }
        return resolvePlayableUri(pathOrUrl)
    }

    private fun startTicker() {
        tickerJob?.cancel()
        tickerJob = scope.launch {
            while (isActive) {
                refreshSnapshot()
                delay(250L)
            }
        }
    }

    private fun refreshSnapshot(stateOverride: Int? = null) {
        val state = stateOverride ?: exoPlayer.playbackState
        val currentError = _snapshot.value.errorMessage
        val status = when {
            state == Player.STATE_ENDED -> PlaybackStatus.ENDED
            state == Player.STATE_BUFFERING -> PlaybackStatus.BUFFERING
            exoPlayer.isPlaying -> PlaybackStatus.PLAYING
            state == Player.STATE_READY -> PlaybackStatus.PAUSED
            currentError != null -> PlaybackStatus.ERROR
            else -> PlaybackStatus.PREPARING
        }

        val audioTracks = mutableListOf<MediaTrackInfo>()
        val subtitleTracks = mutableListOf<MediaTrackInfo>()
        var activeExternalUri: String? = null
        exoPlayer.currentTracks.groups.forEachIndexed { gIdx, group ->
            for (tIdx in 0 until group.length) {
                val format = group.getTrackFormat(tIdx)
                val id = "$gIdx:$tIdx"
                val label = format.label
                val matchedExtUri = label?.let { externalSubtitleByLabel[it] }
                val isSelected = group.isTrackSelected(tIdx)
                if (isSelected && matchedExtUri != null) {
                    activeExternalUri = matchedExtUri
                }
                val info = MediaTrackInfo(
                    id = id,
                    title = label ?: format.language ?: "轨道 ${tIdx + 1}",
                    language = format.language ?: "und",
                    codec = format.codecs.orEmpty(),
                    selected = isSelected,
                    isExternal = matchedExtUri != null
                )
                when (group.type) {
                    C.TRACK_TYPE_AUDIO -> audioTracks += info
                    C.TRACK_TYPE_TEXT -> subtitleTracks += info
                }
            }
        }

        val durationMs = exoPlayer.duration.takeIf { it != C.TIME_UNSET }?.coerceAtLeast(0L) ?: 0L
        val posMs = exoPlayer.currentPosition.coerceAtLeast(0L)
        val bufMs = exoPlayer.bufferedPosition.takeIf { it != C.TIME_UNSET }?.coerceAtLeast(0L) ?: posMs

        _snapshot.value = _snapshot.value.copy(
            status = status,
            positionMs = posMs,
            durationMs = durationMs,
            bufferMs = bufMs,
            isBuffering = state == Player.STATE_BUFFERING,
            errorMessage = if (exoPlayer.isPlaying) null else currentError,
            fallbackToLibVlcRecommended = if (exoPlayer.isPlaying) false else _snapshot.value.fallbackToLibVlcRecommended,
            audioTracks = audioTracks,
            subtitleTracks = subtitleTracks,
            selectedExternalSubtitleUri = activeExternalUri ?: selectedExternalUri,
            volume = (exoPlayer.volume * 100f).roundToInt().coerceIn(0, 100)
        )
    }

    private fun guessSubtitleMime(path: String): String =
        when (path.substringBefore('?').substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "ass", "ssa" -> "text/x-ssa"
            "vtt" -> "text/vtt"
            else -> "application/x-subrip"
        }
}

/**
 * 已退役 libVLC 播放器实例延迟回收池：
 * 先摘掉监听与视图，将阻塞风险高的 `stop()` 与 `playerState/release()` 全量移至后台 IO 线程，
 * 避免换片或退出时触发 `libvlc_event_send` 空指针崩溃或主线程死锁 ANR。
 */
private object VlcPlayerRetirementPool {
    private data class Entry(
        val player: VlcMediaPlayer,
        val retiredAtMs: Long,
        @Volatile var stopCompleted: Boolean = false
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lock = Any()
    private val entries = mutableListOf<Entry>()
    private var sweepJob: Job? = null

    fun retire(player: VlcMediaPlayer) {
        runCatching { player.setEventListener(null) }
        runCatching { player.detachViews() }
        val entry = Entry(player = player, retiredAtMs = System.currentTimeMillis())
        synchronized(lock) {
            entries += entry
            scheduleSweepLocked()
        }
        // 在后台 IO 线程发出 stop() 并记录完成标志，严禁阻塞主线程。
        scope.launch {
            runCatching { player.stop() }
            entry.stopCompleted = true
        }
    }

    private fun scheduleSweepLocked() {
        if (sweepJob?.isActive == true) return
        sweepJob = scope.launch {
            while (true) {
                delay(1_000L)
                val hasMore = sweep()
                if (!hasMore) break
            }
            synchronized(lock) {
                if (entries.isEmpty()) {
                    sweepJob = null
                } else {
                    scheduleSweepLocked()
                }
            }
        }
    }

    private fun sweep(): Boolean {
        val now = System.currentTimeMillis()
        val toRelease = mutableListOf<VlcMediaPlayer>()
        var remaining: Boolean
        synchronized(lock) {
            val iterator = entries.iterator()
            while (iterator.hasNext()) {
                val entry = iterator.next()
                if (entry.player.isReleased) {
                    iterator.remove()
                    continue
                }
                val age = now - entry.retiredAtMs
                // 只有在后台 stop() 已返回后才读取 playerState 与 release，杜绝在主线程或未停稳时抢占 libVLC 内部锁。
                if (entry.stopCompleted && age >= 3_000L) {
                    val st = runCatching { entry.player.playerState }.getOrDefault(IMedia.State.Stopped)
                    val settled = st == IMedia.State.Stopped || st == IMedia.State.Ended ||
                        st == IMedia.State.Error || st == IMedia.State.NothingSpecial
                    if (settled || age >= 10_000L) {
                        toRelease += entry.player
                        iterator.remove()
                    }
                }
            }
            remaining = entries.isNotEmpty()
        }
        for (p in toRelease) {
            runCatching { p.release() }
        }
        return remaining
    }
}

/**
 * 原生 VideoLAN LibVLC 引擎实现（全格式兼容引擎：MKV / ASS 特效字幕 / ISO / 杜比音轨）。
 *
 * 与 Swift `VLCKitPlaybackEngine` 对齐修复 3 项播放器内核缺陷：
 * 1. 每次切集/重开使用新的 `VlcMediaPlayer`，旧实例交由 [VlcPlayerRetirementPool] 异步停稳释放；
 * 2. 关闭自动加载同目录字幕与播完停留在最后一帧（`--no-sub-autodetect-file` + `--no-play-and-pause`），
 *    本地外挂字幕挂载前由 [SubtitleFileNormalizer] 转为 UTF-8 副本；
 * 3. `Authorization: Basic` 请求头改写进 URL userinfo 传递给 libVLC HTTP 模块。
 */
class LibVlcPlaybackEngine(
    context: Context
) : PlaybackEngine {
    override val kind: PlaybackEngineKind = PlaybackEngineKind.LIBVLC

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _snapshot = MutableStateFlow(PlaybackSnapshot(engine = kind))
    override val snapshotFlow: StateFlow<PlaybackSnapshot> = _snapshot.asStateFlow()
    override val events: Flow<PlaybackSnapshot> = snapshotFlow

    // 与 Flutter 移动端 VlcPlayerOptions 一致的 libVLC 启动参数，同时显式关掉 play-and-pause 与自动字幕加载。
    private val libVlc: LibVLC = LibVLC(
        appContext,
        arrayListOf(
            "--network-caching=12000",
            "--file-caching=8000",
            "--clock-jitter=0",
            "--http-reconnect",
            "--no-sub-autodetect-file",
            "--subsdec-encoding=UTF-8",
            "--subsdec-autodetect-utf8",
            "--no-play-and-pause",
            "--drop-late-frames",
            "--skip-frames",
            "--no-video-title-show",
            "--no-osd",
            "--no-stats"
        )
    )

    private var activePlayer: VlcMediaPlayer? = null
    private var attachedLayout: VLCVideoLayout? = null
    private var tickerJob: Job? = null
    private val subtitleNormalizer = SubtitleFileNormalizer(File(appContext.cacheDir, "vlc_subtitles"))

    private var currentSource: PlaybackSourceDescriptor? = null
    private var isNetworkMedia = false
    private var pendingStartMs = 0L
    private var didApplyStartPosition = true
    private var hasStartedPlayback = false
    private var hasEnded = false
    private var sawError = false
    private var userPaused = false
    private var isOpening = false
    private var isVlcBuffering = false
    private var lastAdvancePosition = -1L
    private var lastAdvanceAtMs = 0L
    private var stallRecoveries = 0
    private var customError: String? = null
    private var trackSignature = ""
    private var lastTrackSyncAtMs = 0L
    private var tracksDirty = true
    private var openGeneration = 0

    private val externalTrackIdByUri = LinkedHashMap<String, Int>()
    private var awaitingSlave: AwaitingSlave? = null
    private var preparingSlaveUri: String? = null
    private var queuedExternalUri: String? = null

    private var intendedAudioId: String? = null
    private var intendedSubtitle: SubtitleIntent? = null
    private var needsSelectionRestore = false

    private data class AwaitingSlave(val uri: String, val knownIds: Set<Int>, val deadlineMs: Long)

    private sealed interface SubtitleIntent {
        data object Off : SubtitleIntent
        data class Embedded(val id: String) : SubtitleIntent
        data class External(val uri: String) : SubtitleIntent
    }

    fun attachVideoLayout(layout: VLCVideoLayout) {
        if (attachedLayout === layout) return
        attachedLayout?.let { runCatching { activePlayer?.detachViews() } }
        attachedLayout = layout
        activePlayer?.let { player ->
            runCatching { player.attachViews(layout, null, true, false) }
        }
    }

    fun detachVideoLayout() {
        if (attachedLayout != null) {
            runCatching { activePlayer?.detachViews() }
            attachedLayout = null
        }
    }

    override suspend fun load(source: PlaybackSourceDescriptor) {
        withContext(Dispatchers.Main.immediate) {
            retireCurrentPlayer()
            resetForNewMedia(source.startPositionMs)
            currentSource = source
            intendedAudioId = null
            intendedSubtitle = null
            needsSelectionRestore = false
            stallRecoveries = 0
            val generation = openGeneration

            prepare(source, source.startPositionMs, generation)
            if (openGeneration != generation) return@withContext
            // 如果起播时带了 externalSubtitles 列表（旧接口），队列第一条或按偏好由上层再挂载
            source.externalSubtitles.firstOrNull()?.let { firstSub ->
                queuedExternalUri = firstSub
                intendedSubtitle = SubtitleIntent.External(firstSub)
            }
            activePlayer?.let { player ->
                player.play()
                player.rate = _snapshot.value.playbackSpeed
            }
        }
    }

    override suspend fun play() {
        withContext(Dispatchers.Main.immediate) {
            if (_snapshot.value.errorMessage != null) return@withContext
            userPaused = false
            if (hasEnded) {
                restart(atMs = 0L, autoPlay = true)
                return@withContext
            }
            val player = activePlayer ?: return@withContext
            if (!player.hasMedia()) return@withContext
            player.play()
            player.rate = _snapshot.value.playbackSpeed
            noteProgress(_snapshot.value.positionMs)
            refreshStatus()
        }
    }

    override suspend fun pause() {
        withContext(Dispatchers.Main.immediate) {
            val player = activePlayer ?: return@withContext
            if (!player.hasMedia() || hasEnded) return@withContext
            userPaused = true
            val st = player.playerState
            if (player.isPlaying || st == IMedia.State.Opening || st == IMedia.State.NothingSpecial) {
                player.pause()
            }
            _snapshot.value = _snapshot.value.copy(
                status = PlaybackStatus.PAUSED,
                isBuffering = false
            )
        }
    }

    override suspend fun seekTo(positionMs: Long) {
        val target = positionMs.coerceAtLeast(0L)
        withContext(Dispatchers.Main.immediate) {
            if (hasEnded) {
                restart(atMs = target, autoPlay = true)
                return@withContext
            }
            val player = activePlayer ?: return@withContext
            if (!player.hasMedia()) return@withContext
            didApplyStartPosition = true
            player.time = target
            noteProgress(target)
            _snapshot.value = _snapshot.value.copy(positionMs = target)
            refreshStatus()
        }
    }

    override suspend fun setSpeed(speed: Float) {
        withContext(Dispatchers.Main.immediate) {
            val clamped = speed.coerceIn(0.25f, 4.0f)
            activePlayer?.rate = clamped
            _snapshot.value = _snapshot.value.copy(playbackSpeed = clamped)
        }
    }

    override suspend fun setVolume(volume: Int) {
        withContext(Dispatchers.Main.immediate) {
            val clamped = volume.coerceIn(0, 100)
            activePlayer?.volume = clamped
            _snapshot.value = _snapshot.value.copy(volume = clamped)
        }
    }

    override suspend fun selectAudioTrack(trackId: String) {
        withContext(Dispatchers.Main.immediate) {
            val id = trackId.toIntOrNull() ?: return@withContext
            intendedAudioId = trackId
            activePlayer?.setAudioTrack(id)
            tracksDirty = true
            refreshStatus()
        }
    }

    override suspend fun selectSubtitleTrack(trackId: String?) {
        withContext(Dispatchers.Main.immediate) {
            queuedExternalUri = null
            preparingSlaveUri = null
            awaitingSlave = null
            val player = activePlayer ?: return@withContext
            val id = trackId?.toIntOrNull() ?: -1
            intendedSubtitle = if (id < 0) SubtitleIntent.Off else SubtitleIntent.Embedded(id.toString())
            player.setSpuTrack(id)
            if (id < 0) {
                _snapshot.value = _snapshot.value.copy(selectedExternalSubtitleUri = null)
            } else {
                _snapshot.value = _snapshot.value.copy(
                    selectedExternalSubtitleUri = externalTrackIdByUri.entries.firstOrNull { it.value == id }?.key
                )
            }
            tracksDirty = true
            refreshStatus()
        }
    }

    override suspend fun addExternalSubtitle(pathOrUrl: String, label: String) {
        withContext(Dispatchers.Main.immediate) {
            val player = activePlayer ?: return@withContext
            if (!player.hasMedia()) return@withContext
            intendedSubtitle = SubtitleIntent.External(pathOrUrl)
            val knownId = externalTrackIdByUri[pathOrUrl]
            if (knownId != null) {
                queuedExternalUri = null
                preparingSlaveUri = null
                awaitingSlave = null
                player.setSpuTrack(knownId)
                _snapshot.value = _snapshot.value.copy(selectedExternalSubtitleUri = pathOrUrl)
                tracksDirty = true
                refreshStatus()
                return@withContext
            }
            _snapshot.value = _snapshot.value.copy(selectedExternalSubtitleUri = pathOrUrl)
            tracksDirty = true
            if (!hasStartedPlayback) {
                queuedExternalUri = pathOrUrl
                return@withContext
            }
            attachSlave(pathOrUrl, player)
        }
    }

    override suspend fun stop() {
        withContext(Dispatchers.Main.immediate) {
            openGeneration += 1
            preparingSlaveUri = null
            tickerJob?.cancel()
            tickerJob = null
            retireCurrentPlayer()
            _snapshot.value = _snapshot.value.copy(
                status = PlaybackStatus.IDLE,
                isBuffering = false
            )
        }
    }

    override suspend fun release() {
        withContext(Dispatchers.Main.immediate) {
            openGeneration += 1
            preparingSlaveUri = null
            tickerJob?.cancel()
            tickerJob = null
            detachVideoLayout()
            retireCurrentPlayer()
            currentSource = null
            withContext(Dispatchers.IO) {
                subtitleNormalizer.cleanup()
            }
        }
    }

    private fun resetForNewMedia(startPositionMs: Long) {
        openGeneration += 1
        pendingStartMs = max(0L, startPositionMs)
        didApplyStartPosition = startPositionMs <= 0L
        hasStartedPlayback = false
        hasEnded = false
        sawError = false
        customError = null
        userPaused = false
        isOpening = true
        isVlcBuffering = true
        lastAdvancePosition = -1L
        lastAdvanceAtMs = System.currentTimeMillis()
        isNetworkMedia = false
        trackSignature = ""
        lastTrackSyncAtMs = 0L
        tracksDirty = true
        externalTrackIdByUri.clear()
        awaitingSlave = null
        preparingSlaveUri = null
        queuedExternalUri = null
        _snapshot.value = PlaybackSnapshot(
            engine = kind,
            status = PlaybackStatus.PREPARING,
            positionMs = max(0L, startPositionMs),
            durationMs = 0L,
            playbackSpeed = _snapshot.value.playbackSpeed,
            isBuffering = true,
            volume = _snapshot.value.volume
        )
    }

    private suspend fun prepare(source: PlaybackSourceDescriptor, startPositionMs: Long, generation: Int) {
        val rawUri = source.urlOrPath.trim()
        if (rawUri.isEmpty()) {
            fail("媒体地址无效")
            return
        }
        val localPath = PlaybackUriClassifier.localFilePath(rawUri)
        if (localPath != null) {
            val exists = withContext(Dispatchers.IO) { File(localPath).exists() }
            if (openGeneration != generation) return
            if (!exists) {
                fail("找不到媒体文件，可能已被移动或删除：$localPath")
                return
            }
        }
        val authUri = PlaybackUrlBuilder.embeddingBasicCredentials(rawUri, source.headers)
        val uri = resolvePlayableUri(authUri)
        val scheme = uri.scheme?.lowercase(Locale.ROOT).orEmpty()
        isNetworkMedia = scheme == "http" || scheme == "https" || scheme == "rtsp" || scheme == "smb"

        val media = VlcMedia(libVlc, uri).apply {
            setHWDecoderEnabled(true, false)
            addOption(":no-sub-autodetect-file")
            addOption(":no-play-and-pause")
            addOption(":subsdec-encoding=UTF-8")
            addOption(":network-caching=12000")
            addOption(":file-caching=8000")
            source.headers.entries.firstOrNull { it.key.equals("user-agent", ignoreCase = true) }?.value?.let { ua ->
                addOption(":http-user-agent=$ua")
            }
            if (startPositionMs > 0L) {
                addOption(":start-time=${startPositionMs / 1000.0}")
            }
        }

        val player = makeFreshPlayer()
        player.media = media
        media.release()
        player.volume = _snapshot.value.volume
        startTicker()
    }

    private fun makeFreshPlayer(): VlcMediaPlayer {
        retireCurrentPlayer()
        val created = VlcMediaPlayer(libVlc)
        created.setEventListener { event ->
            scope.launch {
                if (activePlayer !== created) return@launch
                when (event.type) {
                    VlcMediaPlayer.Event.Opening -> {
                        isOpening = true
                        isVlcBuffering = true
                        tracksDirty = true
                    }
                    VlcMediaPlayer.Event.Buffering -> {
                        isVlcBuffering = event.buffering < 100f
                        if (hasStartedPlayback) return@launch
                    }
                    VlcMediaPlayer.Event.Playing -> {
                        isOpening = false
                        isVlcBuffering = false
                        tracksDirty = true
                    }
                    VlcMediaPlayer.Event.EndReached -> {
                        tracksDirty = true
                        noteEnded(created)
                    }
                    VlcMediaPlayer.Event.EncounteredError -> {
                        tracksDirty = true
                        sawError = true
                    }
                    else -> return@launch
                }
                refreshStatus()
            }
        }
        attachedLayout?.let { layout ->
            runCatching { created.attachViews(layout, null, true, false) }
        }
        activePlayer = created
        return created
    }

    private fun retireCurrentPlayer() {
        val old = activePlayer ?: return
        activePlayer = null
        VlcPlayerRetirementPool.retire(old)
    }

    private suspend fun restart(atMs: Long, autoPlay: Boolean) {
        val source = currentSource ?: return
        val prev = _snapshot.value
        val keepDuration = prev.durationMs
        val keepAudioTracks = prev.audioTracks
        val keepSubTracks = prev.subtitleTracks.filterNot { it.isExternal }
        val keepSelectedAudio = prev.selectedAudioId
        val keepSelectedSub = prev.selectedSubtitleId

        tickerJob?.cancel()
        tickerJob = null
        resetForNewMedia(atMs)
        _snapshot.value = _snapshot.value.copy(
            durationMs = keepDuration,
            audioTracks = keepAudioTracks,
            subtitleTracks = keepSubTracks.map { it.copy(selected = it.id == keepSelectedSub) }
        )
        needsSelectionRestore = true
        when (val intent = intendedSubtitle) {
            is SubtitleIntent.External -> {
                queuedExternalUri = intent.uri
                _snapshot.value = _snapshot.value.copy(selectedExternalSubtitleUri = intent.uri)
            }
            else -> Unit
        }
        if (keepSelectedAudio != null && intendedAudioId == null) {
            intendedAudioId = keepSelectedAudio
        }

        val generation = openGeneration
        prepare(source, atMs, generation)
        if (openGeneration != generation) return
        if (autoPlay && _snapshot.value.errorMessage == null) {
            activePlayer?.let { player ->
                player.play()
                player.rate = _snapshot.value.playbackSpeed
            }
        }
    }

    private suspend fun attachSlave(uri: String, player: VlcMediaPlayer) {
        preparingSlaveUri = uri
        queuedExternalUri = null
        val generation = openGeneration
        val slaveUri = resolveSlaveUri(uri)
        if (openGeneration != generation || activePlayer !== player || !player.hasMedia()) {
            if (preparingSlaveUri == uri) preparingSlaveUri = null
            return
        }
        if (preparingSlaveUri == uri) preparingSlaveUri = null
        slaveUri ?: return
        val known = player.spuTracks?.map { it.id }?.toSet() ?: emptySet()
        runCatching {
            player.addSlave(IMedia.Slave.Type.Subtitle, slaveUri, true)
        }
        awaitingSlave = AwaitingSlave(uri, known, System.currentTimeMillis() + 6_000L)
        tracksDirty = true
    }

    private suspend fun resolveSlaveUri(uri: String): Uri? {
        val lower = uri.lowercase(Locale.ROOT)
        if (lower.startsWith("http://") || lower.startsWith("https://") || lower.startsWith("content://")) {
            return Uri.parse(uri)
        }
        val path = PlaybackUriClassifier.localFilePath(uri) ?: return null
        return withContext(Dispatchers.IO) {
            val file = File(path)
            if (!file.isFile) {
                Uri.fromFile(file)
            } else {
                val normalized = runCatching { subtitleNormalizer.normalizedCopy(file) }.getOrNull() ?: file
                Uri.fromFile(normalized)
            }
        }
    }

    private fun startTicker() {
        tickerJob?.cancel()
        tickerJob = scope.launch {
            while (isActive) {
                refreshStatus()
                delay(250L)
            }
        }
    }

    private suspend fun refreshStatus() {
        val player = activePlayer ?: return
        if (!player.hasMedia()) return
        val vlcState = player.playerState
        val playing = player.isPlaying
        val position = player.time.coerceAtLeast(0L)
        val duration = player.length.coerceAtLeast(0L)
        val current = _snapshot.value

        var nextDuration = if (duration > 0L) duration else current.durationMs
        var nextPosition = if (position > 0L || (playing && didApplyStartPosition)) position else current.positionMs
        var nextPlaying = playing
        var nextError: String? = current.errorMessage

        if (playing) {
            isOpening = false
            if (!hasStartedPlayback) {
                hasStartedPlayback = true
                noteProgress(position)
                restoreSelections(player)
                queuedExternalUri?.let { uri ->
                    queuedExternalUri = null
                    scope.launch { attachSlave(uri, player) }
                }
            }
            nextError = null
            applyStartPositionIfNeeded(player, position)
        }

        if (vlcState == IMedia.State.Ended) noteEnded(player)
        if (vlcState == IMedia.State.Error) sawError = true

        // 卡顿检测：VLC 播放中重缓冲时仍可能报告 playing，用位置停滞判定。
        var stalled = false
        val nowMs = System.currentTimeMillis()
        if (playing && !userPaused) {
            if (position != lastAdvancePosition) {
                noteProgress(position)
            } else {
                val stalledFor = nowMs - lastAdvanceAtMs
                if (stalledFor > 1_500L) {
                    stalled = true
                    if (nextDuration > 0L && position >= nextDuration - 2_000L) {
                        if (stalledFor > 4_000L) hasEnded = true
                    } else if (stalledFor > 20_000L && stallRecoveries < 2) {
                        stallRecoveries += 1
                        restart(atMs = max(position, current.positionMs), autoPlay = true)
                        return
                    } else if (stalledFor > 50_000L) {
                        customError = "播放长时间没有进展，请检查网络或片源后重试"
                        sawError = true
                    }
                }
            }
        }

        val buffering = !userPaused && !hasEnded &&
            (isOpening || vlcState == IMedia.State.Opening || (isVlcBuffering && !playing) || stalled)
        val bufferMs = if (isNetworkMedia) {
            val ahead = if (hasStartedPlayback && !stalled) 20_000L else 0L
            val estimated = nextPosition + ahead
            if (nextDuration > 0L) minOf(nextDuration, estimated) else estimated
        } else {
            nextDuration
        }

        if (hasEnded) {
            nextPlaying = false
            if (nextDuration > 0L) nextPosition = nextDuration
        }
        if (sawError && nextError == null) {
            nextError = customError ?: "VLC 无法解码或读取当前媒体"
            nextPlaying = false
        }

        val status = when {
            sawError -> PlaybackStatus.ERROR
            hasEnded -> PlaybackStatus.ENDED
            nextPlaying -> PlaybackStatus.PLAYING
            buffering -> PlaybackStatus.BUFFERING
            userPaused || vlcState == IMedia.State.Paused -> PlaybackStatus.PAUSED
            else -> PlaybackStatus.PREPARING
        }

        val (audios, subs, extUri) = if (tracksDirty || awaitingSlave != null || nowMs - lastTrackSyncAtMs >= 1_000L) {
            lastTrackSyncAtMs = nowMs
            tracksDirty = false
            extractTracks(player, current)
        } else {
            Triple(current.audioTracks, current.subtitleTracks, current.selectedExternalSubtitleUri)
        }
        _snapshot.value = current.copy(
            status = status,
            positionMs = nextPosition,
            durationMs = nextDuration,
            bufferMs = bufferMs,
            isBuffering = if (hasEnded || sawError) false else buffering,
            errorMessage = nextError,
            audioTracks = audios,
            subtitleTracks = subs,
            selectedExternalSubtitleUri = extUri
        )
    }

    private fun extractTracks(
        player: VlcMediaPlayer,
        current: PlaybackSnapshot
    ): Triple<List<MediaTrackInfo>, List<MediaTrackInfo>, String?> {
        val rawAudios = player.audioTracks?.toList().orEmpty()
        val rawSubs = player.spuTracks?.toList().orEmpty()
        val currentAudio = player.audioTrack
        val currentSub = player.spuTrack

        // 片尾拆除输入线程时轨道会先于 ended 被清空：保留最后一份，不让面板突然变空。
        if (hasStartedPlayback && (current.audioTracks.isNotEmpty() || current.subtitleTracks.isNotEmpty()) &&
            rawAudios.none { it.id >= 0 } && rawSubs.none { it.id >= 0 }
        ) {
            return Triple(current.audioTracks, current.subtitleTracks, current.selectedExternalSubtitleUri)
        }

        val subIds = rawSubs.map { it.id }
        awaitingSlave?.let { waiting ->
            val fresh = subIds.firstOrNull { it >= 0 && it !in waiting.knownIds }
            if (fresh != null) {
                externalTrackIdByUri[waiting.uri] = fresh
                awaitingSlave = null
                if (currentSub != fresh) player.setSpuTrack(fresh)
            } else if (System.currentTimeMillis() > waiting.deadlineMs) {
                awaitingSlave = null
            }
        }

        val effectiveSub = player.spuTrack
        val extIds = externalTrackIdByUri.values.toSet()
        val audios = rawAudios.filter { it.id >= 0 }.map { t ->
            MediaTrackInfo(
                id = t.id.toString(),
                title = t.name ?: "音轨 ${t.id}",
                language = extractLanguage(t.name) ?: "und",
                selected = t.id == currentAudio
            )
        }
        val subs = rawSubs.filter { it.id >= 0 }.map { t ->
            MediaTrackInfo(
                id = t.id.toString(),
                title = t.name ?: "字幕 ${t.id}",
                language = extractLanguage(t.name) ?: "und",
                selected = t.id == effectiveSub,
                isExternal = t.id in extIds
            )
        }
        val selectedExt = when {
            preparingSlaveUri != null -> preparingSlaveUri
            awaitingSlave != null -> awaitingSlave?.uri
            queuedExternalUri != null -> queuedExternalUri
            effectiveSub >= 0 -> externalTrackIdByUri.entries.firstOrNull { it.value == effectiveSub }?.key
            else -> null
        }
        return Triple(audios, subs, selectedExt)
    }

    private fun restoreSelections(player: VlcMediaPlayer) {
        if (!needsSelectionRestore) return
        needsSelectionRestore = false
        intendedAudioId?.toIntOrNull()?.let { audioId ->
            if (player.audioTracks?.any { it.id == audioId } == true) {
                player.setAudioTrack(audioId)
            }
        }
        when (val intent = intendedSubtitle) {
            SubtitleIntent.Off -> player.setSpuTrack(-1)
            is SubtitleIntent.Embedded -> intent.id.toIntOrNull()?.let { subId ->
                if (player.spuTracks?.any { it.id == subId } == true) {
                    player.setSpuTrack(subId)
                }
            }
            is SubtitleIntent.External, null -> Unit
        }
    }

    private fun noteEnded(player: VlcMediaPlayer) {
        val length = player.length.coerceAtLeast(0L)
        if (hasStartedPlayback && max(length, _snapshot.value.durationMs) > 0L) {
            hasEnded = true
        } else {
            sawError = true
        }
    }

    private fun noteProgress(position: Long) {
        lastAdvancePosition = position
        lastAdvanceAtMs = System.currentTimeMillis()
    }

    private fun applyStartPositionIfNeeded(player: VlcMediaPlayer, position: Long) {
        if (didApplyStartPosition) return
        didApplyStartPosition = true
        if (pendingStartMs > 0L && player.isSeekable && abs(position - pendingStartMs) > 5_000L) {
            player.time = pendingStartMs
        }
    }

    private fun fail(message: String) {
        sawError = true
        customError = message
        _snapshot.value = _snapshot.value.copy(
            status = PlaybackStatus.ERROR,
            isBuffering = false,
            errorMessage = message
        )
    }

    private fun extractLanguage(name: String?): String? {
        if (name.isNullOrBlank()) return null
        val match = Regex("""[\[(]([A-Za-z]{2,3})[\])]""").find(name)
        return match?.groupValues?.getOrNull(1)
    }
}

/**
 * 双引擎 Compose 视频视图渲染容器：根据当前激活的内核动态挂载 `PlayerView` 或 `VLCVideoLayout`。
 * 不截获触摸事件，所有点击/双击/拖动均交由上层 Compose 手势层处理。
 */
@OptIn(UnstableApi::class)
@Composable
fun FilmlyVideoSurface(
    engine: PlaybackEngine?,
    modifier: Modifier = Modifier
) {
    when (engine) {
        is Media3ExoPlayerEngine -> {
            AndroidView(
                modifier = modifier,
                factory = { ctx ->
                    PlayerView(ctx).apply {
                        useController = false
                        controllerAutoShow = false
                        isClickable = false
                        isFocusable = false
                        layoutParams = ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT
                        )
                        player = engine.exoPlayer
                    }
                },
                update = { view ->
                    if (view.player !== engine.exoPlayer) {
                        view.player = engine.exoPlayer
                    }
                }
            )
        }

        is LibVlcPlaybackEngine -> {
            AndroidView(
                modifier = modifier,
                factory = { ctx ->
                    VLCVideoLayout(ctx).apply {
                        isClickable = false
                        isFocusable = false
                        layoutParams = ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT
                        )
                        engine.attachVideoLayout(this)
                    }
                },
                update = { layout ->
                    engine.attachVideoLayout(layout)
                },
                onRelease = {
                    engine.detachVideoLayout()
                }
            )
        }
    }
}

private fun resolvePlayableUri(pathOrUrl: String): Uri =
    if (pathOrUrl.contains("://") || pathOrUrl.startsWith("content:")) {
        Uri.parse(pathOrUrl)
    } else {
        Uri.fromFile(File(pathOrUrl))
    }
