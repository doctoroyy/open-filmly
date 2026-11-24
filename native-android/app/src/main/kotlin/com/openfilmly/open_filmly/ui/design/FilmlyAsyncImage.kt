package com.openfilmly.open_filmly.ui.design

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.LocalMovies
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.cache.FilmlyImageCache
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.abs

/**
 * 基于 `FilmlyImageCache` 的异步海报渲染组件。
 * 当海报地址为本地演示占位（或处于无网/离线沙盒环境）时，自动渲染高审美映画排版海报占位卡片，
 * 确保任意网络状态下的列表和详情页均有精致的胶片质感呈现。
 */
@Composable
fun FilmlyPosterImage(
    title: String,
    posterUrl: String?,
    year: String = "",
    rating: String? = null,
    imageCache: FilmlyImageCache?,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
    backdropOnly: Boolean = false
) {
    val c = FilmlyTheme.colors
    var bitmap by remember(posterUrl) { mutableStateOf<ImageBitmap?>(null) }

    LaunchedEffect(posterUrl, imageCache) {
        bitmap = null
        if (!posterUrl.isNullOrBlank() &&
            imageCache != null &&
            !posterUrl.startsWith("poster://")
        ) {
            val bytes = imageCache.getOrFetch(posterUrl)
            if (bytes != null && bytes.isNotEmpty()) {
                val decoded = withContext(Dispatchers.Default) {
                    runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() }
                        .getOrNull()
                }
                bitmap = decoded
            }
        }
    }

    val shape = RoundedCornerShape(14.dp)
    Box(
        modifier = modifier
            .clip(shape)
            .border(1.dp, c.hairline, shape)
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
            ProceduralEditorialPoster(
                title = title,
                year = year,
                rating = rating,
                compact = compact,
                backdropOnly = backdropOnly
            )
        }
    }
}

@Composable
private fun ProceduralEditorialPoster(
    title: String,
    year: String,
    rating: String?,
    compact: Boolean,
    backdropOnly: Boolean = false
) {
    val seed = abs(title.hashCode())
    val palettes = remember {
        listOf(
            listOf(Color(0xFF1F2633), Color(0xFF0E1118), Color(0xFFE89B3C)),
            listOf(Color(0xFF2D1E1B), Color(0xFF140D0B), Color(0xFFC45B33)),
            listOf(Color(0xFF182924), Color(0xFF0C1512), Color(0xFF79B49D)),
            listOf(Color(0xFF272235), Color(0xFF12101A), Color(0xFFD69A64))
        )
    }
    val chosen = palettes[seed % palettes.size]

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(
                Brush.linearGradient(
                    colors = listOf(chosen[0], chosen[1])
                )
            )
            .padding(if (compact) 8.dp else 14.dp)
    ) {
        // 右上角光学光斑装饰
        Box(
            modifier = Modifier
                .align(Alignment.TopEnd)
                .size(if (compact) 32.dp else 68.dp)
                .clip(CircleShape)
                .background(chosen[2].copy(alpha = 0.16f))
        )

        if (!backdropOnly) {
            Column(
                modifier = Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Rounded.LocalMovies,
                        contentDescription = null,
                        tint = chosen[2].copy(alpha = 0.85f),
                        modifier = Modifier.size(if (compact) 14.dp else 18.dp)
                    )
                    if (!rating.isNullOrBlank() && !compact) {
                        Text(
                            text = "★ $rating",
                            color = chosen[2],
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }

                if (!compact) {
                    Column {
                        Text(
                            text = title,
                            color = Color(0xFFF6F1E8),
                            fontFamily = FilmlyTypography.displaySerif,
                            fontWeight = FontWeight.Bold,
                            fontSize = 16.sp,
                            lineHeight = 21.sp,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                        if (year.isNotBlank()) {
                            Spacer(modifier = Modifier.height(3.dp))
                            Text(
                                text = year,
                                color = Color(0xB8F6F1E8),
                                style = FilmlyTypography.micro
                            )
                        }
                    }
                } else if (year.isNotBlank()) {
                    Text(
                        text = year,
                        color = Color(0xCCF6F1E8),
                        style = FilmlyTypography.micro
                    )
                }
            }
        } else if (!rating.isNullOrBlank()) {
            Text(
                text = "★ $rating",
                color = chosen[2],
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.align(Alignment.TopEnd)
            )
        }
    }
}
