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
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import com.openfilmly.core.playback.MediaTrackInfo
import com.openfilmly.core.playback.PlaybackEngine
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackSnapshot
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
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
import org.videolan.libvlc.Media as VlcMedia
import org.videolan.libvlc.MediaPlayer as VlcMediaPlayer

/**
 * 原生 Media3 ExoPlayer 引擎实现（主硬件解码引擎）。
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

    val exoPlayer: ExoPlayer = ExoPlayer.Builder(appContext).build()
    private var tickerJob: Job? = null

    init {
        exoPlayer.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                refreshSnapshot(stateOverride = playbackState)
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                refreshSnapshot()
            }

            override fun onPlayerError(error: PlaybackException) {
                _snapshot.value = _snapshot.value.copy(
                    status = PlaybackStatus.ERROR,
                    errorMessage = error.localizedMessage ?: "ExoPlayer 解码失败 (${error.errorCodeName})"
                )
            }
        })
    }

    override suspend fun load(source: PlaybackSourceDescriptor) {
        withContext(Dispatchers.Main.immediate) {
            val uri = resolvePlayableUri(source.urlOrPath)
            val subtitleConfigs = source.externalSubtitles.map { subPath ->
                MediaItem.SubtitleConfiguration.Builder(resolvePlayableUri(subPath))
                    .setMimeType(guessSubtitleMime(subPath))
                    .setLanguage("zh")
                    .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                    .build()
            }

            val mediaItem = MediaItem.Builder()
                .setUri(uri)
                .setSubtitleConfigurations(subtitleConfigs)
                .build()

            exoPlayer.setMediaItem(mediaItem)
            exoPlayer.prepare()
            if (source.startPositionMs > 0) {
                exoPlayer.seekTo(source.startPositionMs)
            }
            exoPlayer.playWhenReady = true
            startTicker()
            refreshSnapshot()
        }
    }

    override suspend fun play() {
        withContext(Dispatchers.Main.immediate) {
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
            if (trackId == null) {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            } else {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                val parts = trackId.split(":")
                val groupIdx = parts.getOrNull(0)?.toIntOrNull()
                val trackIdx = parts.getOrNull(1)?.toIntOrNull()
                if (groupIdx != null && trackIdx != null) {
                    exoPlayer.currentTracks.groups.getOrNull(groupIdx)?.let { group ->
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
            val pos = exoPlayer.currentPosition
            val wasPlaying = exoPlayer.isPlaying
            val existing = currentItem.localConfiguration?.subtitleConfigurations.orEmpty()
            val added = MediaItem.SubtitleConfiguration.Builder(resolvePlayableUri(pathOrUrl))
                .setMimeType(guessSubtitleMime(pathOrUrl))
                .setLabel(label)
                .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                .build()
            val updated = currentItem.buildUpon()
                .setSubtitleConfigurations(existing + added)
                .build()
            exoPlayer.setMediaItem(updated, pos)
            exoPlayer.prepare()
            exoPlayer.playWhenReady = wasPlaying
        }
    }

    override suspend fun release() {
        withContext(Dispatchers.Main.immediate) {
            tickerJob?.cancel()
            tickerJob = null
            exoPlayer.release()
        }
    }

    private fun startTicker() {
        tickerJob?.cancel()
        tickerJob = scope.launch {
            while (isActive) {
                refreshSnapshot()
                delay(500L)
            }
        }
    }

    private fun refreshSnapshot(stateOverride: Int? = null) {
        val state = stateOverride ?: exoPlayer.playbackState
        val status = when {
            state == Player.STATE_ENDED -> PlaybackStatus.ENDED
            state == Player.STATE_BUFFERING -> PlaybackStatus.BUFFERING
            exoPlayer.isPlaying -> PlaybackStatus.PLAYING
            state == Player.STATE_READY -> PlaybackStatus.PAUSED
            else -> PlaybackStatus.PREPARING
        }

        val audioTracks = mutableListOf<MediaTrackInfo>()
        val subtitleTracks = mutableListOf<MediaTrackInfo>()
        exoPlayer.currentTracks.groups.forEachIndexed { gIdx, group ->
            for (tIdx in 0 until group.length) {
                val format = group.getTrackFormat(tIdx)
                val id = "$gIdx:$tIdx"
                val info = MediaTrackInfo(
                    id = id,
                    title = format.label ?: format.language ?: "轨道 ${tIdx + 1}",
                    language = format.language ?: "und",
                    codec = format.codecs.orEmpty(),
                    selected = group.isTrackSelected(tIdx)
                )
                when (group.type) {
                    C.TRACK_TYPE_AUDIO -> audioTracks += info
                    C.TRACK_TYPE_TEXT -> subtitleTracks += info
                }
            }
        }

        _snapshot.value = _snapshot.value.copy(
            status = status,
            positionMs = exoPlayer.currentPosition.coerceAtLeast(0L),
            durationMs = exoPlayer.duration.coerceAtLeast(0L),
            isBuffering = state == Player.STATE_BUFFERING,
            audioTracks = audioTracks,
            subtitleTracks = subtitleTracks
        )
    }

    private fun guessSubtitleMime(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
        "ass", "ssa" -> "text/x-ssa"
        "vtt" -> "text/vtt"
        else -> "application/x-subrip"
    }
}

/**
 * 原生 VideoLAN LibVLC 引擎实现（备用全格式引擎：支持 MKV/ASS 特效字幕/ISO/杜比直出）。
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

    private val libVlc: LibVLC = LibVLC(appContext, arrayListOf("--no-drop-late-frames", "--no-skip-frames"))
    val mediaPlayer: VlcMediaPlayer = VlcMediaPlayer(libVlc)
    private var attachedLayout: VLCVideoLayout? = null
    private var tickerJob: Job? = null

    init {
        mediaPlayer.setEventListener { event ->
            when (event.type) {
                VlcMediaPlayer.Event.Opening ->
                    _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.PREPARING, isBuffering = true)
                VlcMediaPlayer.Event.Buffering ->
                    _snapshot.value = _snapshot.value.copy(
                        isBuffering = event.buffering < 100f
                    )
                VlcMediaPlayer.Event.Playing ->
                    syncTracksAndState(PlaybackStatus.PLAYING)
                VlcMediaPlayer.Event.Paused ->
                    syncTracksAndState(PlaybackStatus.PAUSED)
                VlcMediaPlayer.Event.EndReached ->
                    _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.ENDED, isBuffering = false)
                VlcMediaPlayer.Event.EncounteredError ->
                    _snapshot.value = _snapshot.value.copy(
                        status = PlaybackStatus.ERROR,
                        errorMessage = "LibVLC 播放出现解码错误"
                    )
            }
        }
    }

    fun attachVideoLayout(layout: VLCVideoLayout) {
        if (attachedLayout === layout) return
        attachedLayout = layout
        mediaPlayer.attachViews(layout, null, true, false)
    }

    fun detachVideoLayout() {
        if (attachedLayout != null) {
            runCatching { mediaPlayer.detachViews() }
            attachedLayout = null
        }
    }

    override suspend fun load(source: PlaybackSourceDescriptor) {
        withContext(Dispatchers.Main.immediate) {
            val uri = resolvePlayableUri(source.urlOrPath)
            val media = VlcMedia(libVlc, uri)
            mediaPlayer.media = media
            media.release()

            source.externalSubtitles.forEach { sub ->
                runCatching {
                    mediaPlayer.addSlave(IMedia.Slave.Type.Subtitle, resolvePlayableUri(sub), true)
                }
            }
            mediaPlayer.play()
            if (source.startPositionMs > 0L) {
                mediaPlayer.time = source.startPositionMs
            }
            startTicker()
        }
    }

    override suspend fun play() {
        withContext(Dispatchers.Main.immediate) {
            mediaPlayer.play()
            syncTracksAndState(PlaybackStatus.PLAYING)
        }
    }

    override suspend fun pause() {
        withContext(Dispatchers.Main.immediate) {
            mediaPlayer.pause()
            syncTracksAndState(PlaybackStatus.PAUSED)
        }
    }

    override suspend fun seekTo(positionMs: Long) {
        withContext(Dispatchers.Main.immediate) {
            mediaPlayer.time = positionMs.coerceAtLeast(0L)
            syncTracksAndState(_snapshot.value.status)
        }
    }

    override suspend fun setSpeed(speed: Float) {
        withContext(Dispatchers.Main.immediate) {
            val clamped = speed.coerceIn(0.25f, 4.0f)
            mediaPlayer.rate = clamped
            _snapshot.value = _snapshot.value.copy(playbackSpeed = clamped)
        }
    }

    override suspend fun selectAudioTrack(trackId: String) {
        withContext(Dispatchers.Main.immediate) {
            trackId.toIntOrNull()?.let { mediaPlayer.setAudioTrack(it) }
            syncTracksAndState(_snapshot.value.status)
        }
    }

    override suspend fun selectSubtitleTrack(trackId: String?) {
        withContext(Dispatchers.Main.immediate) {
            val id = trackId?.toIntOrNull() ?: -1
            mediaPlayer.setSpuTrack(id)
            syncTracksAndState(_snapshot.value.status)
        }
    }

    override suspend fun addExternalSubtitle(pathOrUrl: String, label: String) {
        withContext(Dispatchers.Main.immediate) {
            mediaPlayer.addSlave(IMedia.Slave.Type.Subtitle, resolvePlayableUri(pathOrUrl), true)
            syncTracksAndState(_snapshot.value.status)
        }
    }

    override suspend fun release() {
        withContext(Dispatchers.Main.immediate) {
            tickerJob?.cancel()
            tickerJob = null
            detachVideoLayout()
            runCatching { mediaPlayer.stop() }
            runCatching { mediaPlayer.release() }
            runCatching { libVlc.release() }
        }
    }

    private fun startTicker() {
        tickerJob?.cancel()
        tickerJob = scope.launch {
            while (isActive) {
                val status = if (mediaPlayer.isPlaying) PlaybackStatus.PLAYING else _snapshot.value.status
                syncTracksAndState(status)
                delay(500L)
            }
        }
    }

    private fun syncTracksAndState(status: PlaybackStatus) {
        val currentAudio = mediaPlayer.audioTrack
        val currentSub = mediaPlayer.spuTrack

        val audioList = mediaPlayer.audioTracks?.map { t ->
            MediaTrackInfo(
                id = t.id.toString(),
                title = t.name ?: "音轨 ${t.id}",
                selected = t.id == currentAudio
            )
        } ?: emptyList()

        val subList = mediaPlayer.spuTracks?.filter { it.id >= 0 }?.map { t ->
            MediaTrackInfo(
                id = t.id.toString(),
                title = t.name ?: "字幕 ${t.id}",
                selected = t.id == currentSub
            )
        } ?: emptyList()

        _snapshot.value = _snapshot.value.copy(
            status = status,
            positionMs = mediaPlayer.time.coerceAtLeast(0L),
            durationMs = mediaPlayer.length.coerceAtLeast(0L),
            isBuffering = false,
            audioTracks = audioList,
            subtitleTracks = subList
        )
    }
}

/**
 * 双引擎Compose 视频视图渲染容器：根据当前激活的内核动态挂载 `PlayerView` 或 `VLCVideoLayout`。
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
                        layoutParams = ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT
                        )
                        engine.attachVideoLayout(this)
                    }
                },
                onRelease = {
                    engine.detachVideoLayout()
                }
            )
        }
    }
}

private fun resolvePlayableUri(pathOrUrl: String): Uri =
    if (pathOrUrl.contains("://")) {
        Uri.parse(pathOrUrl)
    } else {
        Uri.fromFile(File(pathOrUrl))
    }
