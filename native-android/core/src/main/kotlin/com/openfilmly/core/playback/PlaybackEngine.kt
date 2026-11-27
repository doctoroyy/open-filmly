package com.openfilmly.core.playback

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * 播放器引擎类型枚举：
 * - EXOPLAYER: Android 端原生 Media3 ExoPlayer（硬件解码与 DASH/HLS 表现优秀）
 * - LIBVLC: VideoLAN LibVLC 全能解码引擎（支持 MKV、ASS/SSA 特效字幕、ISO、杜比音效与复杂编码）
 */
enum class PlaybackEngineKind(val rawValue: String, val displayName: String) {
    EXOPLAYER("exoplayer", "ExoPlayer（硬件优先）"),
    LIBVLC("libvlc", "LibVLC（全格式字幕）");

    companion object {
        fun fromRaw(raw: String?): PlaybackEngineKind =
            entries.firstOrNull { it.rawValue.equals(raw, ignoreCase = true) } ?: EXOPLAYER
    }
}

data class MediaTrackInfo(
    val id: String,
    val title: String,
    val language: String = "und",
    val codec: String = "",
    val selected: Boolean = false,
    /** 这条字幕轨是否由外挂字幕挂载产生（字幕面板的「内嵌字幕」分组不重复列出）。 */
    val isExternal: Boolean = false
)

enum class PlaybackStatus {
    IDLE,
    PREPARING,
    READY,
    PLAYING,
    PAUSED,
    BUFFERING,
    ENDED,
    ERROR
}

data class PlaybackSnapshot(
    val engine: PlaybackEngineKind = PlaybackEngineKind.EXOPLAYER,
    val status: PlaybackStatus = PlaybackStatus.IDLE,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val playbackSpeed: Float = 1.0f,
    val isBuffering: Boolean = false,
    val errorMessage: String? = null,
    val audioTracks: List<MediaTrackInfo> = emptyList(),
    val subtitleTracks: List<MediaTrackInfo> = emptyList(),
    /** 已缓冲到的时间点（毫秒）。网络流为估算值，本地文件等于总时长。 */
    val bufferMs: Long = 0L,
    /** 当前选中的是外挂字幕时为其地址（与 [PlaybackSubtitleSource.uri] 对应），否则为 `null`。 */
    val selectedExternalSubtitleUri: String? = null,
    /** 播放内核音量（0–100）。 */
    val volume: Int = 100,
    /** 硬件解码器或容器解析失败时，建议上层自动切换至 LibVLC 软解兜底。 */
    val fallbackToLibVlcRecommended: Boolean = false
) {
    val isPlaying: Boolean get() = status == PlaybackStatus.PLAYING
    val isCompleted: Boolean get() = status == PlaybackStatus.ENDED
    val selectedAudioId: String? get() = audioTracks.firstOrNull { it.selected }?.id
    val selectedSubtitleId: String? get() = subtitleTracks.firstOrNull { it.selected }?.id
}

/** 解析片源时一并发现的外挂字幕（同目录 sidecar；网络字幕已转成 UTF-8 的本地代理地址）。 */
data class PlaybackSubtitleSource(
    val uri: String,
    val title: String,
    val language: String? = null
)

/** 解析完毕、可直接交给播放内核打开的片源（对应 Flutter `PlaybackSource`）。 */
data class PlaybackSource(
    val uri: String,
    val httpHeaders: Map<String, String> = emptyMap(),
    val subtitles: List<PlaybackSubtitleSource> = emptyList(),
    val sourceKind: com.openfilmly.core.models.ResourceSourceType = com.openfilmly.core.models.ResourceSourceType.LOCAL
) {
    fun toDescriptor(title: String = "", startPositionMs: Long = 0L): PlaybackSourceDescriptor =
        PlaybackSourceDescriptor(
            urlOrPath = uri,
            title = title,
            headers = httpHeaders,
            externalSubtitles = emptyList(),
            startPositionMs = startPositionMs,
            subtitles = subtitles
        )
}

data class PlaybackSourceDescriptor(
    val urlOrPath: String,
    val title: String = "",
    val headers: Map<String, String> = emptyMap(),
    /** 起播时立即挂载的外挂字幕（旧接口；播放器页改为起播后按偏好挂载 [subtitles] 里的某一条）。 */
    val externalSubtitles: List<String> = emptyList(),
    val startPositionMs: Long = 0L,
    /** 可供选择的外挂字幕（不会自动挂载）。 */
    val subtitles: List<PlaybackSubtitleSource> = emptyList()
)

/**
 * 统一播放器抽象接口，抹平 ExoPlayer 与 LibVLC 的 API 差异。
 */
interface PlaybackEngine {
    val kind: PlaybackEngineKind
    val snapshotFlow: StateFlow<PlaybackSnapshot>
    val events: Flow<PlaybackSnapshot>

    suspend fun load(source: PlaybackSourceDescriptor)
    suspend fun play()
    suspend fun pause()
    suspend fun seekTo(positionMs: Long)
    suspend fun setSpeed(speed: Float)
    suspend fun selectAudioTrack(trackId: String)
    suspend fun selectSubtitleTrack(trackId: String?)
    suspend fun addExternalSubtitle(pathOrUrl: String, label: String = "外挂字幕")
    suspend fun release()

    /** 播放内核音量（0–100）。 */
    suspend fun setVolume(volume: Int) {}

    /** 停止当前媒体但保留内核（换片前调用）。 */
    suspend fun stop() {}
}

/**
 * 内存可测试模拟引擎，验证双引擎路由器与断点记忆协作。
 */
class FakePlaybackEngine(
    override val kind: PlaybackEngineKind
) : PlaybackEngine {
    private val _snapshot = MutableStateFlow(PlaybackSnapshot(engine = kind))
    override val snapshotFlow: StateFlow<PlaybackSnapshot> = _snapshot.asStateFlow()
    override val events: Flow<PlaybackSnapshot> = snapshotFlow

    var loadedSource: PlaybackSourceDescriptor? = null
    val actionHistory = mutableListOf<String>()

    override suspend fun load(source: PlaybackSourceDescriptor) {
        loadedSource = source
        actionHistory += "load:${source.urlOrPath}"
        _snapshot.value = _snapshot.value.copy(
            status = PlaybackStatus.READY,
            positionMs = source.startPositionMs,
            durationMs = 7_200_000L,
            audioTracks = listOf(
                MediaTrackInfo("a1", "主音轨 (EAC3 5.1)", "zh", "eac3", selected = true),
                MediaTrackInfo("a2", "原声评论轨 (AAC)", "en", "aac", selected = false)
            ),
            subtitleTracks = listOf(
                MediaTrackInfo("s1", "简体中文 ASS", "zh", "ass", selected = true)
            ) + source.externalSubtitles.mapIndexed { i, path ->
                MediaTrackInfo("ext-$i", path.substringAfterLast('/'), "zh", "srt", selected = false)
            }
        )
    }

    override suspend fun play() {
        actionHistory += "play"
        _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.PLAYING)
    }

    override suspend fun pause() {
        actionHistory += "pause"
        _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.PAUSED)
    }

    override suspend fun seekTo(positionMs: Long) {
        actionHistory += "seek:$positionMs"
        _snapshot.value = _snapshot.value.copy(positionMs = positionMs.coerceAtLeast(0L))
    }

    override suspend fun setSpeed(speed: Float) {
        actionHistory += "speed:$speed"
        _snapshot.value = _snapshot.value.copy(playbackSpeed = speed.coerceIn(0.25f, 4.0f))
    }

    override suspend fun selectAudioTrack(trackId: String) {
        actionHistory += "audio:$trackId"
        _snapshot.value = _snapshot.value.copy(
            audioTracks = _snapshot.value.audioTracks.map { it.copy(selected = it.id == trackId) }
        )
    }

    override suspend fun selectSubtitleTrack(trackId: String?) {
        actionHistory += "subtitle:${trackId ?: "off"}"
        _snapshot.value = _snapshot.value.copy(
            subtitleTracks = _snapshot.value.subtitleTracks.map { it.copy(selected = it.id == trackId) }
        )
    }

    override suspend fun addExternalSubtitle(pathOrUrl: String, label: String) {
        actionHistory += "addSub:$pathOrUrl"
        val newTrack = MediaTrackInfo(
            id = "ext-${_snapshot.value.subtitleTracks.size + 1}",
            title = label,
            language = "zh",
            codec = pathOrUrl.substringAfterLast('.', "srt"),
            selected = true
        )
        _snapshot.value = _snapshot.value.copy(
            subtitleTracks = _snapshot.value.subtitleTracks.map { it.copy(selected = false) } + newTrack
        )
    }

    override suspend fun release() {
        actionHistory += "release"
        _snapshot.value = PlaybackSnapshot(engine = kind, status = PlaybackStatus.IDLE)
    }
}

/**
 * 双引擎路由控制器：根据媒体容器格式、字幕格式与用户偏好选择最合适的解码引擎，
 * 并支持在播放中无感热切换引擎且保留当前播放进度。
 */
class PlaybackEngineRouter(
    private val factories: Map<PlaybackEngineKind, () -> PlaybackEngine>
) {
    private var activeEngine: PlaybackEngine? = null
    private var lastSource: PlaybackSourceDescriptor? = null

    val currentEngine: PlaybackEngine?
        get() = activeEngine

    fun recommendEngine(
        urlOrPath: String,
        externalSubtitles: List<String> = emptyList(),
        preferred: PlaybackEngineKind? = null
    ): PlaybackEngineKind {
        val ext = urlOrPath.substringBefore('?').substringAfterLast('.', "").lowercase()
        val hasAss = externalSubtitles.any {
            val subExt = it.substringAfterLast('.', "").lowercase()
            subExt == "ass" || subExt == "ssa"
        }
        // 对于 ASS/SSA 特效字幕、ISO、RMVB、AVI 等复杂容器优先选用 LibVLC
        if (hasAss || ext in setOf("iso", "rmvb", "avi", "wmv")) {
            if (factories.containsKey(PlaybackEngineKind.LIBVLC)) {
                return PlaybackEngineKind.LIBVLC
            }
        }
        if (preferred != null && factories.containsKey(preferred)) {
            return preferred
        }
        return factories.keys.firstOrNull() ?: PlaybackEngineKind.EXOPLAYER
    }

    suspend fun open(
        source: PlaybackSourceDescriptor,
        preferred: PlaybackEngineKind? = null
    ): PlaybackEngine {
        val chosen = recommendEngine(source.urlOrPath, source.externalSubtitles, preferred)
        return switchTo(chosen, source)
    }

    suspend fun switchEngineKeepingPosition(targetKind: PlaybackEngineKind): PlaybackEngine? {
        val source = lastSource ?: return null
        val snap = activeEngine?.snapshotFlow?.value
        val currentPos = when {
            snap == null -> source.startPositionMs
            snap.positionMs == 0L && snap.status == PlaybackStatus.ERROR -> source.startPositionMs
            else -> snap.positionMs
        }
        return switchTo(targetKind, source.copy(startPositionMs = currentPos))
    }

    private suspend fun switchTo(
        targetKind: PlaybackEngineKind,
        source: PlaybackSourceDescriptor
    ): PlaybackEngine {
        val prev = activeEngine
        if (prev != null && prev.kind != targetKind) {
            prev.release()
            activeEngine = null
        }

        val engine = activeEngine ?: (factories[targetKind]?.invoke()
            ?: error("未注册播放引擎工厂: $targetKind"))
        activeEngine = engine
        lastSource = source
        engine.load(source)
        return engine
    }

    suspend fun release() {
        activeEngine?.release()
        activeEngine = null
    }
}
