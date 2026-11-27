package com.openfilmly.open_filmly.ui.screens

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import com.openfilmly.core.cache.FilmlyImageCache
import com.openfilmly.open_filmly.state.AppState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import java.io.File
import java.net.URI

// ─────────────────────────────────────────────────────────────────────────────
// 海报 / 剧照加载（对应 Flutter `lib/core/image/filmly_image_cache.dart` 的 `FilmlyImageCache.networkUrl`
// 与 `FilmlyNetworkImage`，以及 Swift `LibraryArtwork.swift`）：
// - 地址解析：完整 URL / TMDB 相对路径 / 本地文件，支持自定义 TMDB 图片镜像；
// - 磁盘缓存走 Core 的 `FilmlyImageCache`，已解码位图另有进程内内存缓存；
// - 内存命中时同步出图、不淡入（列表 ↔ 详情往返不闪占位）；未命中时 120ms 淡入。
// ─────────────────────────────────────────────────────────────────────────────

/** TMDB 图片尺寸档位（对应 Flutter `TmdbImageSize`）。 */
enum class LibraryTmdbImageSize(val pathSegment: String) {
    W185("w185"),
    W342("w342"),
    W500("w500"),
    W780("w780"),
    W1280("w1280"),
    ORIGINAL("original"),
}

/** 海报 / 剧照的实际来源：网络地址或本地文件。 */
sealed interface LibraryArtworkSource {
    data class Remote(val url: String) : LibraryArtworkSource
    data class LocalFile(val path: String) : LibraryArtworkSource

    /** 内存缓存键里的地址部分。 */
    val location: String
        get() = when (this) {
            is Remote -> url
            is LocalFile -> "file:$path"
        }

    companion object {
        /** 官方 TMDB 图片默认基址。 */
        const val DEFAULT_TMDB_IMAGE_BASE_URL = "https://image.tmdb.org/t/p"

        /** 2:3 海报在列表与详情页共享的解码宽度档位（物理像素），保证同一张海报命中同一份内存缓存。 */
        const val POSTER_SHARED_DECODE_WIDTH = 540

        /** 16:9 续播 / 剧集缩略图共享的解码宽度档位。 */
        const val BACKDROP_THUMB_DECODE_WIDTH = 780

        /** 详情页顶部横幅大图的解码宽度档位。 */
        const val HERO_COVER_DECODE_WIDTH = 1080

        /** 校验并归一化用户填写的 TMDB 图片镜像基址；为空或不合法时返回 `null`（回退官方域名）。 */
        fun normalizeImageBaseUrl(raw: String?): String? {
            val trimmed = raw?.trim().orEmpty()
            if (trimmed.isEmpty()) return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase()
            if (scheme != "http" && scheme != "https") return null
            if (uri.host.isNullOrEmpty()) return null
            return trimmed.trimEnd('/')
        }

        /**
         * 把数据库里存的海报 / 背景路径解析为网络地址（Flutter `FilmlyImageCache.networkUrl`）：
         * - 完整 URL：原样使用；配置了自定义 TMDB 图片镜像时，把官方域名重写到镜像；
         * - 单段相对路径（`/abc.jpg`）：拼成 `<镜像或官方基址>/<尺寸>/abc.jpg`；
         * - 其余（本地路径、空串）：返回 `null`。
         */
        fun networkUrl(
            path: String?,
            size: LibraryTmdbImageSize = LibraryTmdbImageSize.W500,
            imageBaseUrl: String? = null
        ): String? {
            val value = path?.trim().orEmpty()
            if (value.isEmpty()) return null
            val customBase = normalizeImageBaseUrl(imageBaseUrl)
            if (value.startsWith("http://") || value.startsWith("https://")) {
                if (customBase != null) {
                    for (prefix in listOf("https://image.tmdb.org/t/p", "http://image.tmdb.org/t/p")) {
                        if (value.startsWith("$prefix/")) return customBase + value.substring(prefix.length)
                    }
                }
                return value
            }
            // 仅把单段 TMDB 相对路径（如 `/abc123.jpg`）视为远程路径；
            // 含多段斜杠的绝对路径（如 `/storage/.../poster.jpg`）属于本地文件。
            if (value.startsWith("/") && value.length > 1 && !value.substring(1).contains('/')) {
                return "${customBase ?: DEFAULT_TMDB_IMAGE_BASE_URL}/${size.pathSegment}$value"
            }
            return null
        }

        /** 解析为可加载的来源：网络地址优先，其次本地文件；既不是 URL 也不是文件路径时返回 `null`。 */
        fun resolve(
            path: String?,
            size: LibraryTmdbImageSize = LibraryTmdbImageSize.W500,
            imageBaseUrl: String? = null
        ): LibraryArtworkSource? {
            val value = path?.trim().orEmpty()
            if (value.isEmpty()) return null
            networkUrl(value, size, imageBaseUrl)?.let { return Remote(it) }
            if (value.startsWith("file://")) {
                val filePath = runCatching { File(URI(value)).path }.getOrNull() ?: value.removePrefix("file://")
                return LocalFile(filePath)
            }
            if (value.startsWith("/")) return LocalFile(value)
            // 例如演示数据的 `poster://` 占位——没有可加载的图片。
            return null
        }
    }
}

/**
 * 已解码位图的进程内缓存与加载器。
 * 同一张图的并发请求只解码一次；页面离开后加载仍会完成并落入缓存，快速滚回时直接命中。
 */
object LibraryArtworkLoader {
    /** 与 Flutter `ImageCache` 默认上限同量级（100 MB），按位图实际占用计。 */
    private const val MAX_CACHE_KILOBYTES = 100 * 1024

    private val memory = object : LruCache<String, ImageBitmap>(MAX_CACHE_KILOBYTES) {
        override fun sizeOf(key: String, value: ImageBitmap): Int =
            maxOf(1, value.width * value.height * 4 / 1024)
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val inFlight = HashMap<String, Deferred<ImageBitmap?>>()

    /** 限制同时进行的下载 / 解码数量，快速滚动海报墙时不挤占播放与数据库线程。 */
    private val gate = Semaphore(6)

    fun cacheKey(source: LibraryArtworkSource, decodeWidthPx: Int): String = "${source.location}#$decodeWidthPx"

    /** 同步查询内存缓存（在组合阶段调用，命中即可直接出图）。 */
    fun cached(source: LibraryArtworkSource, decodeWidthPx: Int): ImageBitmap? =
        memory.get(cacheKey(source, decodeWidthPx))

    /** 加载并解码；失败（网络错误、文件不存在、不是图片）返回 `null`，下次进入页面会重试。 */
    suspend fun load(source: LibraryArtworkSource, decodeWidthPx: Int, diskCache: FilmlyImageCache): ImageBitmap? {
        val key = cacheKey(source, decodeWidthPx)
        memory.get(key)?.let { return it }
        val job = synchronized(inFlight) {
            inFlight[key] ?: scope.async {
                try {
                    gate.withPermit {
                        memory.get(key) ?: decode(source, decodeWidthPx, diskCache)?.also { memory.put(key, it) }
                    }
                } finally {
                    synchronized(inFlight) { inFlight.remove(key) }
                }
            }.also { inFlight[key] = it }
        }
        return job.await()
    }

    /** 清空内存缓存（例如切换了 TMDB 图片镜像或清理缓存之后）。 */
    fun clearMemory() {
        memory.evictAll()
    }

    private suspend fun decode(source: LibraryArtworkSource, decodeWidthPx: Int, diskCache: FilmlyImageCache): ImageBitmap? {
        val bitmap = when (source) {
            is LibraryArtworkSource.Remote -> {
                val bytes = runCatching { diskCache.getOrFetch(source.url) }.getOrNull()
                if (bytes == null || bytes.isEmpty()) return null
                runCatching {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, decodeOptions(bounds.outWidth, decodeWidthPx))
                }.getOrNull()
            }

            is LibraryArtworkSource.LocalFile -> {
                val file = File(source.path)
                if (!file.isFile) return null
                runCatching {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.path, bounds)
                    BitmapFactory.decodeFile(file.path, decodeOptions(bounds.outWidth, decodeWidthPx))
                }.getOrNull()
            }
        }
        return bitmap?.asImageBitmap()
    }

    /**
     * 按目标解码宽度选取 2 的幂降采样倍率（解码结果不小于目标宽度，不放大），
     * 并解码成只读的硬件位图：像素存放在图形内存里，不占 Java 堆，绘制时也无需再次上传纹理。
     */
    private fun decodeOptions(sourceWidth: Int, decodeWidthPx: Int): BitmapFactory.Options {
        var sample = 1
        if (sourceWidth > 0 && decodeWidthPx > 0) {
            while (sourceWidth / (sample * 2) >= decodeWidthPx) sample *= 2
        }
        return BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.HARDWARE
        }
    }
}

/** 当前生效的 TMDB 图片镜像基址（配置变化时自动更新；为空表示官方域名）。 */
@Composable
fun rememberLibraryImageBaseUrl(state: AppState): String {
    val flow = remember(state) { state.ui.map { it.config.tmdbImageBaseUrl }.distinctUntilChanged() }
    val value by flow.collectAsState(initial = state.ui.value.config.tmdbImageBaseUrl)
    return value
}

/**
 * 带磁盘 + 内存缓存的图片（对应 Flutter `FilmlyNetworkImage` / `Image.file`），默认以 cover 方式铺满自身区域。
 *
 * 按顺序尝试 [candidates]（例如先剧照后海报），全部失败或没有可用来源时显示 [failure]；
 * 加载期间显示 [placeholder]。内存缓存命中时同步出图、不做淡入；未命中时 120ms 淡入。
 *
 * @param decodeWidthPx 解码宽度档位（物理像素），同时是内存缓存键的一部分；
 *   海报统一用 [LibraryArtworkSource.POSTER_SHARED_DECODE_WIDTH]，16:9 缩略图用 [LibraryArtworkSource.BACKDROP_THUMB_DECODE_WIDTH]。
 */
@Composable
fun LibraryArtworkImage(
    candidates: List<LibraryArtworkSource?>,
    diskCache: FilmlyImageCache,
    decodeWidthPx: Int,
    modifier: Modifier = Modifier,
    contentDescription: String? = null,
    alignment: Alignment = Alignment.Center,
    contentScale: ContentScale = ContentScale.Crop,
    placeholder: @Composable BoxScope.() -> Unit,
    failure: @Composable BoxScope.() -> Unit = placeholder
) {
    val sources = remember(candidates) { candidates.filterNotNull() }
    // 组合阶段同步查内存缓存：命中则首帧直接出图。
    val memoryHit = remember(sources, decodeWidthPx) {
        sources.firstNotNullOfOrNull { LibraryArtworkLoader.cached(it, decodeWidthPx) }
    }
    var loaded by remember(sources, decodeWidthPx) { mutableStateOf(memoryHit) }
    var failed by remember(sources, decodeWidthPx) { mutableStateOf(sources.isEmpty()) }
    val fade = remember(sources, decodeWidthPx) { Animatable(if (memoryHit != null) 1f else 0f) }

    LaunchedEffect(sources, decodeWidthPx) {
        if (loaded != null || sources.isEmpty()) return@LaunchedEffect
        for (source in sources) {
            val image = LibraryArtworkLoader.load(source, decodeWidthPx, diskCache) ?: continue
            loaded = image
            fade.animateTo(1f, tween(FADE_IN_MILLIS, easing = LinearEasing))
            return@LaunchedEffect
        }
        failed = true
    }

    Box(modifier = modifier.clipToBounds()) {
        val image = loaded
        // 淡入完成前占位仍在下方，避免露出底色。
        if (image == null || fade.value < 1f) {
            if (image == null && failed) failure() else placeholder()
        }
        if (image != null) {
            Image(
                bitmap = image,
                contentDescription = contentDescription,
                contentScale = contentScale,
                alignment = alignment,
                filterQuality = FilterQuality.Medium,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer { alpha = fade.value }
            )
        }
    }
}

private const val FADE_IN_MILLIS = 120
