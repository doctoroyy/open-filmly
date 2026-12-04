package com.openfilmly.desktop.player

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import com.openfilmly.core.playback.MediaTrackInfo
import com.openfilmly.core.playback.PlaybackEngine
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackSnapshot
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
import com.sun.jna.Callback
import com.sun.jna.Library
import com.sun.jna.Memory
import com.sun.jna.Native
import com.sun.jna.NativeLibrary
import com.sun.jna.Pointer
import com.sun.jna.Structure
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.Image
import org.jetbrains.skia.ImageInfo
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** 本机 LGPL LibVLC 运行库探测状态。 */
data class DesktopVlcAvailability(
    val available: Boolean,
    val libraryDirectory: String? = null,
    val message: String = ""
)

/**
 * 探测宿主机器上是否存在可动态链接的 LGPLv2.1+ LibVLC 运行库（绝不引入 GPLv3 vlcj）。
 */
object LibVlcLibraryDiscovery {
    fun libraryFileName(osName: String = System.getProperty("os.name").orEmpty()): String {
        val lower = osName.lowercase()
        return when {
            lower.contains("win") -> "libvlc.dll"
            lower.contains("mac") -> "libvlc.dylib"
            else -> "libvlc.so"
        }
    }

    fun candidateDirectories(
        osName: String = System.getProperty("os.name").orEmpty(),
        env: Map<String, String> = System.getenv(),
        explicitPath: String? = null
    ): List<File> {
        val lower = osName.lowercase()
        val list = mutableListOf<File>()
        explicitPath?.trim()?.takeIf { it.isNotEmpty() }?.let { list += File(it) }
        System.getProperty("openfilmly.libvlc.path")?.trim()?.takeIf { it.isNotEmpty() }?.let { list += File(it) }
        env["OPENFILMLY_LIBVLC_PATH"]?.trim()?.takeIf { it.isNotEmpty() }?.let { list += File(it) }
        System.getProperty("compose.application.resources.dir")?.trim()?.takeIf { it.isNotEmpty() }?.let {
            list += File(it)
            list += File(it, "libvlc")
        }
        list += File("libvlc")
        list += File("app")
        list += File(".")
        when {
            lower.contains("win") -> {
                env["ProgramFiles"]?.takeIf { it.isNotEmpty() }?.let { list += File(it, "VideoLAN/VLC") }
                env["ProgramFiles(x86)"]?.takeIf { it.isNotEmpty() }?.let { list += File(it, "VideoLAN/VLC") }
                list += File("C:\\Program Files\\VideoLAN\\VLC")
                list += File("C:\\Program Files (x86)\\VideoLAN\\VLC")
            }
            lower.contains("mac") -> {
                list += File("/Applications/VLC.app/Contents/MacOS/lib")
            }
            else -> {
                list += File("/usr/lib/x86_64-linux-gnu")
                list += File("/usr/lib64")
                list += File("/usr/lib")
            }
        }
        return list.distinctBy { it.absolutePath }
    }

    fun probe(
        osName: String = System.getProperty("os.name").orEmpty(),
        env: Map<String, String> = System.getenv(),
        explicitPath: String? = null
    ): DesktopVlcAvailability {
        val fileName = libraryFileName(osName)
        for (dir in candidateDirectories(osName, env, explicitPath)) {
            val target = File(dir, fileName)
            if (target.isFile) {
                return DesktopVlcAvailability(
                    available = true,
                    libraryDirectory = dir.absolutePath,
                    message = "已检测到 LGPL LibVLC：${target.absolutePath}"
                )
            }
        }
        return DesktopVlcAvailability(
            available = false,
            libraryDirectory = null,
            message = "当前环境未安装 $fileName（打包 Windows 发布版时将自动内置官方 LGPL LibVLC；本地调试可安装 VLC 或设置 OPENFILMLY_LIBVLC_PATH）"
        )
    }
}

/** `libvlc_track_description_t` C 结构体映射。 */
@Structure.FieldOrder("i_id", "psz_name", "p_next")
open class LibVlcTrackDescription : Structure {
    @JvmField var i_id: Int = 0
    @JvmField var psz_name: Pointer? = null
    @JvmField var p_next: Pointer? = null

    constructor() : super()
    constructor(p: Pointer) : super(p) {
        read()
    }
}

private interface LibVlcApi : Library {
    fun libvlc_new(argc: Int, argv: Array<String>?): Pointer?
    fun libvlc_release(instance: Pointer)
    fun libvlc_media_new_path(instance: Pointer, path: String): Pointer?
    fun libvlc_media_new_location(instance: Pointer, psz_mrl: String): Pointer?
    fun libvlc_media_add_option(media: Pointer, psz_options: String)
    fun libvlc_media_release(media: Pointer)
    fun libvlc_media_player_new(instance: Pointer): Pointer?
    fun libvlc_media_player_set_media(mp: Pointer, media: Pointer)
    fun libvlc_media_player_release(mp: Pointer)
    fun libvlc_media_player_play(mp: Pointer): Int
    fun libvlc_media_player_set_pause(mp: Pointer, do_pause: Int)
    fun libvlc_media_player_stop(mp: Pointer)
    fun libvlc_media_player_get_time(mp: Pointer): Long
    fun libvlc_media_player_set_time(mp: Pointer, i_time: Long)
    fun libvlc_media_player_get_length(mp: Pointer): Long
    fun libvlc_media_player_set_rate(mp: Pointer, rate: Float): Int
    fun libvlc_media_player_get_state(mp: Pointer): Int
    fun libvlc_audio_set_volume(mp: Pointer, i_volume: Int): Int
    fun libvlc_audio_set_mute(mp: Pointer, status: Int)
    fun libvlc_audio_get_track(mp: Pointer): Int
    fun libvlc_audio_set_track(mp: Pointer, i_track: Int): Int
    fun libvlc_audio_get_track_description(mp: Pointer): Pointer?
    fun libvlc_video_get_spu(mp: Pointer): Int
    fun libvlc_video_set_spu(mp: Pointer, i_spu: Int): Int
    fun libvlc_video_get_spu_description(mp: Pointer): Pointer?
    fun libvlc_track_description_list_release(p_track_description: Pointer)
    fun libvlc_media_player_add_slave(mp: Pointer, i_type: Int, psz_uri: String, b_select: Boolean): Int
    fun libvlc_video_set_format(mp: Pointer, chroma: String, width: Int, height: Int, pitch: Int)
    fun libvlc_video_set_callbacks(
        mp: Pointer,
        lock: LibVlcLockCallback,
        unlock: LibVlcUnlockCallback?,
        display: LibVlcDisplayCallback,
        opaque: Pointer?
    )
}

private interface LibVlcLockCallback : Callback {
    fun invoke(opaque: Pointer?, planes: Pointer): Pointer?
}

private interface LibVlcUnlockCallback : Callback {
    fun invoke(opaque: Pointer?, picture: Pointer?, planes: Pointer?)
}

private interface LibVlcDisplayCallback : Callback {
    fun invoke(opaque: Pointer?, picture: Pointer?)
}

/**
 * 纯 JNA 动态链接 LGPLv2.1+ LibVLC 桌面播放内核（支持 Windows `libvlc.dll` 与 macOS `libvlc.dylib`）。
 * 若运行机尚未部署原生 LibVLC 库，自动安全降级并反馈清晰的错误状态，确保宿主程序零崩溃。
 */
class LibVlcJnaPlayer(
    explicitLibDir: String? = null,
    availabilityOverride: DesktopVlcAvailability? = null
) : PlaybackEngine {
    override val kind: PlaybackEngineKind = PlaybackEngineKind.LIBVLC

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _snapshot = MutableStateFlow(PlaybackSnapshot(engine = PlaybackEngineKind.LIBVLC))
    override val snapshotFlow: StateFlow<PlaybackSnapshot> = _snapshot.asStateFlow()
    override val events: Flow<PlaybackSnapshot> = snapshotFlow

    private val _frameBitmap = MutableStateFlow<ImageBitmap?>(null)
    val frameBitmap: StateFlow<ImageBitmap?> = _frameBitmap.asStateFlow()

    val availability: DesktopVlcAvailability = availabilityOverride ?: LibVlcLibraryDiscovery.probe(explicitPath = explicitLibDir)

    private val vlcMutex = Mutex()
    private var api: LibVlcApi? = null
    private var instancePtr: Pointer? = null
    private var mediaPlayerPtr: Pointer? = null
    private var pollJob: Job? = null
    private var pendingSeekMs: Long = 0L
    private var isReleased = AtomicBoolean(false)

    // 固定尺寸 RV32（BGRA）软渲染缓冲，强引用防止 JNA 回调在 GC 期间失效
    private val renderWidth = 1280
    private val renderHeight = 720
    private val pitch = renderWidth * 4

    @Volatile
    private var frameMemory: Memory? = null
    private val pixelBytes = ByteArray(pitch * renderHeight)
    private val imageInfo = ImageInfo(renderWidth, renderHeight, ColorType.BGRA_8888, ColorAlphaType.OPAQUE)

    private val lockCallback = object : LibVlcLockCallback {
        override fun invoke(opaque: Pointer?, planes: Pointer): Pointer? {
            if (isReleased.get()) return null
            val mem = frameMemory ?: return null
            planes.setPointer(0, mem)
            return null
        }
    }

    private val displayCallback = object : LibVlcDisplayCallback {
        override fun invoke(opaque: Pointer?, picture: Pointer?) {
            if (isReleased.get()) return
            val mem = frameMemory ?: return
            mem.read(0, pixelBytes, 0, pixelBytes.size)
            runCatching {
                val skiaImg = Image.makeRaster(imageInfo, pixelBytes, pitch)
                _frameBitmap.value = skiaImg.toComposeImageBitmap()
            }
        }
    }

    private fun ensureNativeInitialized(): LibVlcApi? {
        if (isReleased.get()) return null
        api?.let { return it }
        if (!availability.available || availability.libraryDirectory == null) {
            return null
        }
        return runCatching {
            val dir = availability.libraryDirectory
            val pluginsDir = File(dir, "plugins")
            NativeLibrary.addSearchPath("vlc", dir)
            NativeLibrary.addSearchPath("vlccore", dir)
            val loaded = Native.load("vlc", LibVlcApi::class.java)
            val args = buildList {
                add("--no-video-title-show")
                add("--quiet")
                if (pluginsDir.isDirectory) {
                    add("--plugin-path=${pluginsDir.absolutePath}")
                }
            }.toTypedArray()
            val inst = loaded.libvlc_new(args.size, args) ?: return null
            val mp = loaded.libvlc_media_player_new(inst) ?: run {
                loaded.libvlc_release(inst)
                return null
            }
            frameMemory = Memory(pitch.toLong() * renderHeight.toLong())
            loaded.libvlc_video_set_format(mp, "RV32", renderWidth, renderHeight, pitch)
            loaded.libvlc_video_set_callbacks(mp, lockCallback, null, displayCallback, null)
            api = loaded
            instancePtr = inst
            mediaPlayerPtr = mp
            loaded
        }.getOrNull()
    }

    override suspend fun load(source: PlaybackSourceDescriptor) {
        withContext(Dispatchers.IO) {
            pendingSeekMs = source.startPositionMs.coerceAtLeast(0L)
            _snapshot.value = _snapshot.value.copy(
                status = PlaybackStatus.PREPARING,
                positionMs = pendingSeekMs,
                errorMessage = null,
                selectedExternalSubtitleUri = null
            )

            val oldPoll = pollJob
            pollJob = null
            oldPoll?.cancelAndJoin()

            vlcMutex.withLock {
                val vlc = ensureNativeInitialized()
                val inst = instancePtr
                val mp = mediaPlayerPtr
                if (vlc == null || inst == null || mp == null) {
                    _snapshot.value = _snapshot.value.copy(
                        status = PlaybackStatus.ERROR,
                        isBuffering = false,
                        errorMessage = availability.message.ifEmpty { "未能初始化 LGPL LibVLC 播放内核" }
                    )
                    return@withContext
                }

                val media = if (source.urlOrPath.startsWith("http://", true) ||
                    source.urlOrPath.startsWith("https://", true) ||
                    source.urlOrPath.startsWith("file://", true) ||
                    source.urlOrPath.startsWith("smb://", true)
                ) {
                    vlc.libvlc_media_new_location(inst, source.urlOrPath)
                } else {
                    vlc.libvlc_media_new_path(inst, source.urlOrPath)
                }
                if (media == null) {
                    _snapshot.value = _snapshot.value.copy(
                        status = PlaybackStatus.ERROR,
                        errorMessage = "无法打开媒体地址：${source.urlOrPath}"
                    )
                    return@withContext
                }

                source.headers["User-Agent"]?.takeIf { it.isNotBlank() }?.let { ua ->
                    vlc.libvlc_media_add_option(media, ":http-user-agent=$ua")
                }
                vlc.libvlc_media_player_set_media(mp, media)
                vlc.libvlc_media_release(media)

                vlc.libvlc_media_player_play(mp)
                if (pendingSeekMs > 0L) {
                    vlc.libvlc_media_player_set_time(mp, pendingSeekMs)
                }
                startPolling(vlc, mp)
            }
        }
    }

    private fun startPolling(vlc: LibVlcApi, mp: Pointer) {
        pollJob?.cancel()
        pollJob = scope.launch {
            var tickCount = 0
            while (isActive && !isReleased.get()) {
                val syncTracksNow = (tickCount % 4 == 0)
                tickCount += 1
                var stateCode = 0
                var pos = 0L
                var len = 0L
                var audio = _snapshot.value.audioTracks
                var subs = _snapshot.value.subtitleTracks
                val readOk = vlcMutex.withLock {
                    if (isReleased.get() || mediaPlayerPtr !== mp) {
                        false
                    } else {
                        stateCode = vlc.libvlc_media_player_get_state(mp)
                        pos = vlc.libvlc_media_player_get_time(mp).coerceAtLeast(0L)
                        len = vlc.libvlc_media_player_get_length(mp).coerceAtLeast(0L)
                        if (syncTracksNow) {
                            audio = readTracks(vlc, vlc.libvlc_audio_get_track_description(mp), vlc.libvlc_audio_get_track(mp))
                            subs = readTracks(vlc, vlc.libvlc_video_get_spu_description(mp), vlc.libvlc_video_get_spu(mp))
                        }
                        true
                    }
                }
                if (!readOk) break
                val status = when (stateCode) {
                    1 -> PlaybackStatus.PREPARING
                    2 -> PlaybackStatus.BUFFERING
                    3 -> PlaybackStatus.PLAYING
                    4 -> PlaybackStatus.PAUSED
                    5 -> PlaybackStatus.READY
                    6 -> PlaybackStatus.ENDED
                    7 -> PlaybackStatus.ERROR
                    else -> _snapshot.value.status
                }
                _snapshot.value = _snapshot.value.copy(
                    status = status,
                    positionMs = pos,
                    durationMs = len,
                    isBuffering = status == PlaybackStatus.BUFFERING || status == PlaybackStatus.PREPARING,
                    bufferMs = len,
                    audioTracks = audio,
                    subtitleTracks = subs,
                    errorMessage = if (status == PlaybackStatus.ERROR) "LibVLC 解码失败，请检查片源地址或网络连接" else null
                )
                delay(250L)
            }
        }
    }

    private fun readTracks(vlc: LibVlcApi, headPtr: Pointer?, currentId: Int): List<MediaTrackInfo> {
        if (headPtr == null) return emptyList()
        val list = mutableListOf<MediaTrackInfo>()
        try {
            var cur: Pointer? = headPtr
            while (cur != null) {
                val node = LibVlcTrackDescription(cur)
                if (node.i_id != -1) {
                    val name = node.psz_name?.getString(0, "UTF-8")?.takeIf { it.isNotBlank() } ?: "轨道 ${node.i_id}"
                    list += MediaTrackInfo(
                        id = node.i_id.toString(),
                        title = name,
                        selected = node.i_id == currentId
                    )
                }
                cur = node.p_next
            }
        } finally {
            vlc.libvlc_track_description_list_release(headPtr)
        }
        return list
    }

    override suspend fun play() {
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                val vlc = api ?: return@withContext
                val mp = mediaPlayerPtr ?: return@withContext
                vlc.libvlc_media_player_play(mp)
                _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.PLAYING)
            }
        }
    }

    override suspend fun pause() {
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                val vlc = api ?: return@withContext
                val mp = mediaPlayerPtr ?: return@withContext
                vlc.libvlc_media_player_set_pause(mp, 1)
                _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.PAUSED)
            }
        }
    }

    override suspend fun seekTo(positionMs: Long) {
        val clamped = positionMs.coerceAtLeast(0L)
        _snapshot.value = _snapshot.value.copy(positionMs = clamped)
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                val vlc = api ?: return@withContext
                val mp = mediaPlayerPtr ?: return@withContext
                vlc.libvlc_media_player_set_time(mp, clamped)
            }
        }
    }

    override suspend fun setSpeed(speed: Float) {
        val clamped = speed.coerceIn(0.25f, 4.0f)
        _snapshot.value = _snapshot.value.copy(playbackSpeed = clamped)
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                val vlc = api ?: return@withContext
                val mp = mediaPlayerPtr ?: return@withContext
                vlc.libvlc_media_player_set_rate(mp, clamped)
            }
        }
    }

    override suspend fun selectAudioTrack(trackId: String) {
        val id = trackId.toIntOrNull() ?: return
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                api?.let { vlc -> mediaPlayerPtr?.let { mp -> vlc.libvlc_audio_set_track(mp, id) } }
            }
        }
    }

    override suspend fun selectSubtitleTrack(trackId: String?) {
        val id = trackId?.toIntOrNull() ?: -1
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                api?.let { vlc -> mediaPlayerPtr?.let { mp -> vlc.libvlc_video_set_spu(mp, id) } }
            }
        }
        if (trackId == null) {
            _snapshot.value = _snapshot.value.copy(selectedExternalSubtitleUri = null)
        }
    }

    override suspend fun addExternalSubtitle(pathOrUrl: String, label: String) {
        val uri = if (pathOrUrl.contains("://")) pathOrUrl else File(pathOrUrl).toURI().toString()
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                api?.let { vlc ->
                    mediaPlayerPtr?.let { mp ->
                        vlc.libvlc_media_player_add_slave(mp, 0, uri, true)
                    }
                }
            }
        }
        _snapshot.value = _snapshot.value.copy(selectedExternalSubtitleUri = pathOrUrl)
    }

    override suspend fun setVolume(volume: Int) {
        val clamped = volume.coerceIn(0, 100)
        _snapshot.value = _snapshot.value.copy(volume = clamped)
        withContext(Dispatchers.IO) {
            vlcMutex.withLock {
                if (isReleased.get()) return@withContext
                api?.let { vlc ->
                    mediaPlayerPtr?.let { mp ->
                        vlc.libvlc_audio_set_mute(mp, if (clamped == 0) 1 else 0)
                        vlc.libvlc_audio_set_volume(mp, clamped)
                    }
                }
            }
        }
    }

    private fun stopMediaPlayerWithTimeout(vlc: LibVlcApi, mp: Pointer, timeoutMs: Long = 3_500L): Boolean {
        val done = CountDownLatch(1)
        val worker = Thread({
            runCatching { vlc.libvlc_media_player_stop(mp) }
            done.countDown()
        }, "filmly-libvlc-stop")
        worker.isDaemon = true
        worker.start()
        return runCatching { done.await(timeoutMs, TimeUnit.MILLISECONDS) }.getOrDefault(false)
    }

    override suspend fun stop() {
        withContext(Dispatchers.IO) {
            val currentPoll = pollJob
            pollJob = null
            currentPoll?.cancelAndJoin()
            vlcMutex.withLock {
                val vlc = api
                val mp = mediaPlayerPtr
                if (vlc != null && mp != null && !isReleased.get()) {
                    // 带超时保护在守护线程停止底层输入，防止断流卡死关闭窗口或返回主界面。
                    stopMediaPlayerWithTimeout(vlc, mp)
                }
                _snapshot.value = _snapshot.value.copy(status = PlaybackStatus.IDLE)
            }
        }
    }

    override suspend fun release() {
        if (!isReleased.compareAndSet(false, true)) return
        withContext(Dispatchers.IO) {
            val currentPoll = pollJob
            pollJob = null
            currentPoll?.cancelAndJoin()
            vlcMutex.withLock {
                val vlc = api
                val mp = mediaPlayerPtr
                val inst = instancePtr
                mediaPlayerPtr = null
                instancePtr = null
                api = null
                val stopped = if (vlc != null && mp != null) {
                    stopMediaPlayerWithTimeout(vlc, mp)
                } else {
                    true
                }
                // 仅在底层真正停止后才释放原生活动指针与渲染缓冲，避免停流未果时触发野指针崩退。
                if (stopped) {
                    runCatching {
                        if (vlc != null && mp != null) vlc.libvlc_media_player_release(mp)
                        if (vlc != null && inst != null) vlc.libvlc_release(inst)
                    }
                    frameMemory = null
                }
                _frameBitmap.value = null
            }
        }
    }
}
