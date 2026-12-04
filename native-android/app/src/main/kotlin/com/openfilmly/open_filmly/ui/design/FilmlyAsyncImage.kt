package com.openfilmly.open_filmly.ui.design

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.cache.FilmlyImageCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * 统一解析 TMDB 相对路径（`/abc.jpg`）、本地路径、镜像 CDN 与普通 HTTP 地址。
 */
object FilmlyImageUrlResolver {
    const val DEFAULT_TMDB_IMAGE_BASE_URL = "https://image.tmdb.org/t/p"

    fun resolve(
        rawPath: String?,
        tmdbImageBaseUrl: String = "",
        size: String = "w500"
    ): String? {
        val trimmed = rawPath?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed.startsWith("poster://")) return null

        val mirror = tmdbImageBaseUrl.trim().trimEnd('/')
        val base = if (mirror.isEmpty()) DEFAULT_TMDB_IMAGE_BASE_URL else mirror

        if (trimmed.startsWith("file://")) return trimmed
        if (trimmed.startsWith("/")) {
            // 单段路径如 `/abc.jpg` 判定为 TMDB 相对路径，直接拼接网络地址，绝不在重组主线程同步调用 File.exists()。
            if (trimmed.length > 1 && trimmed.indexOf('/', 1) < 0) {
                return "$base/$size$trimmed"
            }
            return trimmed
        }
        val lower = trimmed.lowercase()
        if (lower.startsWith("http://") || lower.startsWith("https://")) {
            if (mirror.isNotEmpty() && lower.startsWith(DEFAULT_TMDB_IMAGE_BASE_URL)) {
                return mirror + trimmed.drop(DEFAULT_TMDB_IMAGE_BASE_URL.length)
            }
            return trimmed
        }
        return null
    }
}

/**
 * 基于 `FilmlyImageCache` 的异步海报组件：支持 TMDB 相对路径解析、镜像重写与极简影院占位底。
 */
@Composable
fun FilmlyPosterImage(
    title: String,
    posterUrl: String?,
    year: String = "",
    rating: String? = null,
    imageCache: FilmlyImageCache?,
    modifier: Modifier = Modifier,
    tmdbImageBaseUrl: String = "",
    size: String = "w500",
    cornerRadius: Dp = 12.dp,
    compact: Boolean = false,
    backdropOnly: Boolean = false
) {
    val c = FilmlyTheme.colors
    val resolvedUrl = remember(posterUrl, tmdbImageBaseUrl, size) {
        FilmlyImageUrlResolver.resolve(posterUrl, tmdbImageBaseUrl, size)
    }
    var bitmap by remember(resolvedUrl) { mutableStateOf<ImageBitmap?>(null) }

    LaunchedEffect(resolvedUrl, imageCache) {
        bitmap = null
        val target = resolvedUrl ?: return@LaunchedEffect
        if (target.startsWith("/") || target.startsWith("file://")) {
            val localBitmap = withContext(Dispatchers.IO) {
                val file = File(target.removePrefix("file://"))
                if (file.exists()) {
                    runCatching { BitmapFactory.decodeFile(file.absolutePath)?.asImageBitmap() }.getOrNull()
                } else {
                    null
                }
            }
            if (localBitmap != null) {
                bitmap = localBitmap
                return@LaunchedEffect
            }
        }
        if (imageCache != null && (target.startsWith("http://") || target.startsWith("https://"))) {
            val bytes = imageCache.getOrFetch(target)
            if (bytes != null && bytes.isNotEmpty()) {
                bitmap = withContext(Dispatchers.Default) {
                    runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }.getOrNull()
                }
            }
        }
    }

    val shape = RoundedCornerShape(cornerRadius)
    Box(
        modifier = modifier
            .clip(shape)
            .border(0.8.dp, c.hairline, shape)
    ) {
        val loaded = bitmap
        if (loaded != null) {
            Image(
                bitmap = loaded,
                contentDescription = title,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize()
            )
        } else {
            val bgColors = if (c.isDark) {
                listOf(Color(0xFF1A1C23), Color(0xFF0E1015))
            } else {
                listOf(Color(0xFFE7E0D4), Color(0xFFDAD1C2))
            }
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Brush.linearGradient(bgColors)),
                contentAlignment = Alignment.Center
            ) {
                if (!backdropOnly) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier.padding(horizontal = 10.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Movie,
                            contentDescription = null,
                            tint = c.inkMuted,
                            modifier = Modifier.size(if (compact) 18.dp else 22.dp)
                        )
                        if (!compact && title.isNotBlank()) {
                            Text(
                                text = title,
                                color = c.inkSecondary,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.Medium,
                                textAlign = TextAlign.Center,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
        }
    }
}
