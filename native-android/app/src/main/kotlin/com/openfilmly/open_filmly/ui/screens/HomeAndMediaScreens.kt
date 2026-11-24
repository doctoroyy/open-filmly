package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircleFilled
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Replay
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyChip
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyDimens
import com.openfilmly.open_filmly.ui.design.FilmlyDockTab
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlyPosterImage
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography

/**
 * 首页（媒体库）：1:1 对齐 Flutter `home_page.dart` 与苹果端排版。
 * 顶栏 `媒体库` + 快捷分类条 + 16:9 最近播放 + 收藏/电影/电视剧干净 2:3 海报横滑架。
 */
@Composable
fun HomeScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val favorites = ui.allMedia.filter { it.isFavorite }
    val movies = ui.allMedia.filter { LibraryShelfClassifier.classify(it) == LibraryShelf.MOVIE }
    val tvShows = ui.allMedia.filter { LibraryShelfClassifier.classify(it) == LibraryShelf.TV }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp)
            .padding(top = 12.dp, bottom = FilmlyDimens.dockBottomClearance),
        verticalArrangement = Arrangement.spacedBy(20.dp)
    ) {
        // 顶部标题栏：媒体库 + 已整理 N 部影音 + 仅刷新与 + 两个圆形按钮
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column {
                Text(
                    text = "媒体库",
                    color = c.inkPrimary,
                    fontSize = 30.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = (-0.6).sp
                )
                Text(
                    text = "已整理 ${ui.allMedia.size} 部影音",
                    color = c.inkMuted,
                    fontSize = 13.sp
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilmlyCircleButton(
                    icon = Icons.Rounded.Refresh,
                    contentDescription = "刷新",
                    onClick = { state.runManualRescanDemo() }
                )
                FilmlyCircleButton(
                    icon = Icons.Rounded.Add,
                    contentDescription = "添加来源",
                    onClick = { state.selectTab(FilmlyDockTab.SOURCES) }
                )
            }
        }

        if (ui.allMedia.isEmpty()) {
            FilmlyCard(modifier = Modifier.fillMaxWidth(), padding = PaddingValues(28.dp)) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    FilmlyIconPlate(icon = Icons.Rounded.Movie, size = 48.dp)
                    Text(text = "开始构建你的影视库", color = c.inkPrimary, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                    Text(
                        text = "挂载 SMB / NAS、WebDAV、Emby 或本地目录，自动整理海报与播放断点。",
                        color = c.inkSecondary,
                        fontSize = 13.sp
                    )
                    FilmlyButton(
                        text = "添加来源",
                        icon = Icons.Rounded.Add,
                        onClick = { state.selectTab(FilmlyDockTab.SOURCES) }
                    )
                }
            }
        } else {
            // 快捷分类胶囊条
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FilmlyChip(
                    label = "全部",
                    selected = ui.selectedShelf == null,
                    onClick = { state.selectShelf(null) }
                )
                listOf(
                    Triple(LibraryShelf.MOVIE, "电影", Icons.Rounded.Movie),
                    Triple(LibraryShelf.TV, "电视剧", Icons.Rounded.LiveTv),
                    Triple(LibraryShelf.ANIME, "动漫", Icons.Rounded.AutoAwesome),
                    Triple(LibraryShelf.DOCUMENTARY, "纪录片", Icons.Rounded.Public),
                    Triple(LibraryShelf.VARIETY, "综艺", Icons.Rounded.MusicNote)
                ).forEach { (shelf, label, icon) ->
                    FilmlyChip(
                        label = label,
                        icon = icon,
                        selected = ui.selectedShelf == shelf,
                        onClick = { state.selectShelf(if (ui.selectedShelf == shelf) null else shelf) }
                    )
                }
            }

            val firstMediaId = (favorites.firstOrNull() ?: movies.firstOrNull() ?: tvShows.firstOrNull())?.id
            if (ui.selectedShelf != null) {
                val filtered = state.filteredMedia()
                FilmlySectionHeader(
                    title = "${ui.selectedShelf.label} (${filtered.size})"
                )
                PosterGridRows(
                    items = filtered,
                    state = state,
                    tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                    firstCardMediaId = firstMediaId
                )
            } else {
                // 最近播放 16:9 横滑货架
                if (ui.continueWatching.isNotEmpty()) {
                    FilmlySectionHeader(title = "最近播放")
                    LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        items(ui.continueWatching, key = { it.id }) { item ->
                            ContinueWatchingStripCard(
                                item = item,
                                tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                                state = state
                            )
                        }
                    }
                }

                if (favorites.isNotEmpty()) {
                    PosterShelfRow(
                        title = "收藏",
                        trailing = "全部 ${favorites.size} ›",
                        items = favorites.take(24),
                        state = state,
                        tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                        firstCardMediaId = firstMediaId,
                        onSeeAll = { state.selectShelf(LibraryShelf.MOVIE) }
                    )
                }

                if (movies.isNotEmpty()) {
                    PosterShelfRow(
                        title = "电影",
                        trailing = "全部 ${movies.size} ›",
                        items = movies.take(24),
                        state = state,
                        tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                        firstCardMediaId = if (favorites.isEmpty()) firstMediaId else null,
                        onSeeAll = { state.selectShelf(LibraryShelf.MOVIE) }
                    )
                }

                if (tvShows.isNotEmpty()) {
                    PosterShelfRow(
                        title = "电视剧",
                        trailing = "全部 ${tvShows.size} ›",
                        items = tvShows.take(24),
                        state = state,
                        tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                        firstCardMediaId = if (favorites.isEmpty() && movies.isEmpty()) firstMediaId else null,
                        onSeeAll = { state.selectShelf(LibraryShelf.TV) }
                    )
                }
            }
        }
    }
}

@Composable
private fun ContinueWatchingStripCard(
    item: ContinueWatchingItem,
    tmdbImageBaseUrl: String,
    state: AppState
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .width(228.dp)
            .clickable { state.openPlayer(item.media.id) }
            .semantics { testTag = "cw_card_${item.id}" },
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(128.dp)
                .clip(RoundedCornerShape(12.dp))
                .border(0.8.dp, c.hairline, RoundedCornerShape(12.dp))
        ) {
            FilmlyPosterImage(
                title = item.media.title,
                posterUrl = item.media.backdropPath ?: item.media.posterPath,
                tmdbImageBaseUrl = tmdbImageBaseUrl,
                size = "w780",
                cornerRadius = 12.dp,
                imageCache = state.imageCache,
                modifier = Modifier.fillMaxSize(),
                backdropOnly = true
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            colors = listOf(Color.Transparent, Color(0xCC0A0B0E))
                        )
                    )
            )
            Column(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .fillMaxWidth()
                    .padding(10.dp),
                verticalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Icon(
                        imageVector = Icons.Rounded.PlayCircleFilled,
                        contentDescription = null,
                        tint = Color.White,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = item.progress.progressLabel,
                        color = Color.White.copy(alpha = 0.9f),
                        style = FilmlyTypography.micro
                    )
                }
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(3.5.dp)
                        .clip(RoundedCornerShape(99.dp))
                        .background(Color.White.copy(alpha = 0.24f))
                ) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth(item.progress.fractionWatched.toFloat().coerceIn(0.05f, 1f))
                            .height(3.5.dp)
                            .background(c.accent)
                    )
                }
            }
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = item.media.title,
                color = c.inkPrimary,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Icon(
                imageVector = Icons.Rounded.Info,
                contentDescription = "详情",
                tint = c.inkMuted,
                modifier = Modifier
                    .size(16.dp)
                    .clickable { state.openDetail(item.media.id) }
            )
        }
    }
}

@Composable
private fun PosterShelfRow(
    title: String,
    trailing: String,
    items: List<Media>,
    state: AppState,
    tmdbImageBaseUrl: String,
    firstCardMediaId: String?,
    onSeeAll: () -> Unit
) {
    val c = FilmlyTheme.colors
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        FilmlySectionHeader(
            title = title,
            trailing = {
                Text(
                    text = trailing,
                    color = c.accent,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable(onClick = onSeeAll)
                )
            }
        )
        LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(items, key = { "${title}_${it.id}" }) { media ->
                MediaPosterTile(
                    media = media,
                    state = state,
                    tmdbImageBaseUrl = tmdbImageBaseUrl,
                    isFirstCard = media.id == firstCardMediaId,
                    modifier = Modifier.width(120.dp)
                )
            }
        }
    }
}

@Composable
private fun PosterGridRows(
    items: List<Media>,
    state: AppState,
    tmdbImageBaseUrl: String,
    firstCardMediaId: String?
) {
    val rows = items.chunked(3)
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        rows.forEach { row ->
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                row.forEach { media ->
                    MediaPosterTile(
                        media = media,
                        state = state,
                        tmdbImageBaseUrl = tmdbImageBaseUrl,
                        isFirstCard = media.id == firstCardMediaId,
                        modifier = Modifier.weight(1f)
                    )
                }
                repeat(3 - row.size) {
                    Spacer(modifier = Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
fun MediaPosterTile(
    media: Media,
    state: AppState,
    tmdbImageBaseUrl: String = "",
    isFirstCard: Boolean = false,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    val rating = media.rating?.trim()?.takeIf { it.isNotEmpty() && it != "0" && it != "0.0" }
    Column(
        modifier = modifier
            .then(
                if (isFirstCard) Modifier.semantics { testTag = "media_card_first" }
                else Modifier.semantics { testTag = "media_card_${media.id}" }
            )
            .clickable { state.openDetail(media.id) },
        verticalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(2f / 3f)
        ) {
            FilmlyPosterImage(
                title = media.title,
                posterUrl = media.posterPath,
                year = media.year,
                rating = media.rating,
                tmdbImageBaseUrl = tmdbImageBaseUrl,
                cornerRadius = 12.dp,
                imageCache = state.imageCache,
                modifier = Modifier.fillMaxSize()
            )
            if (rating != null) {
                Row(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(6.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color.Black.copy(alpha = 0.68f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Star,
                        contentDescription = null,
                        tint = Color(0xFFE89B3C),
                        modifier = Modifier.size(10.dp)
                    )
                    Text(text = rating, color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.SemiBold)
                }
            }
            if (media.type == MediaType.TV) {
                Text(
                    text = "剧集",
                    color = Color.White,
                    fontSize = 9.5.sp,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .padding(6.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(Color.Black.copy(alpha = 0.68f))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                )
            }
        }
        Text(
            text = media.title,
            color = c.inkPrimary,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Text(
            text = media.year.ifBlank { "—" },
            color = c.inkMuted,
            fontSize = 11.sp,
            maxLines = 1
        )
    }
}

/**
 * 沉浸式作品详情页（1:1 对齐 Flutter `media_detail_page.dart`）：全宽剧照融合 + 评分/类型 + 播放/重头播/收藏 + 简介折叠 + 分集。
 */
@Composable
fun MediaDetailScreen(
    media: Media,
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    var expandedOverview by remember { mutableStateOf(false) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .verticalScroll(rememberScrollState())
            .padding(bottom = 36.dp)
    ) {
        // 顶部全宽剧照背景平滑渐变融合 + 浮动返回/收藏按钮
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(270.dp)
        ) {
            FilmlyPosterImage(
                title = media.title,
                posterUrl = media.backdropPath ?: media.posterPath,
                tmdbImageBaseUrl = ui.config.tmdbImageBaseUrl,
                size = "w1280",
                cornerRadius = 0.dp,
                imageCache = state.imageCache,
                modifier = Modifier.fillMaxSize(),
                backdropOnly = true
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            colors = listOf(
                                Color.Black.copy(alpha = 0.35f),
                                Color.Transparent,
                                c.canvas.copy(alpha = 0.85f),
                                c.canvas
                            )
                        )
                    )
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.55f))
                        .clickable { state.closeDetail() }
                        .semantics { testTag = "detail_back_btn" },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                        contentDescription = "返回",
                        tint = Color.White,
                        modifier = Modifier.size(19.dp)
                    )
                }

                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.55f))
                        .clickable { state.toggleFavorite(media.id) }
                        .semantics { testTag = "detail_favorite_btn" },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = if (media.isFavorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                        contentDescription = "收藏",
                        tint = if (media.isFavorite) c.accent else Color.White,
                        modifier = Modifier.size(19.dp)
                    )
                }
            }

            Column(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(horizontal = 18.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = media.title,
                    color = c.inkPrimary,
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Bold
                )
                Row(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    if (!media.rating.isNullOrBlank()) {
                        FilmlyStatusBadge("★ ${media.rating}", accent = true)
                    }
                    if (media.year.isNotBlank()) {
                        Text(text = media.year, color = c.inkSecondary, fontSize = 12.5.sp)
                    }
                    FilmlyStatusBadge(LibraryShelfClassifier.classify(media).label)
                    media.genres.take(2).forEach { g ->
                        FilmlyStatusBadge(g)
                    }
                }
            }
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 18.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                FilmlyButton(
                    text = "立即播放",
                    icon = Icons.Rounded.PlayArrow,
                    onClick = { state.openPlayer(media.id, ui.detailEpisodes.firstOrNull()?.id) },
                    modifier = Modifier.weight(1f),
                    tag = "detail_play_btn"
                )
                FilmlyCircleButton(
                    icon = Icons.Rounded.Replay,
                    contentDescription = "从头播放",
                    onClick = { state.openPlayer(media.id, ui.detailEpisodes.firstOrNull()?.id) }
                )
            }

            if (!media.overview.isNullOrBlank()) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(text = "剧情简介", color = c.inkPrimary, fontSize = 15.sp, fontWeight = FontWeight.Bold)
                    Text(
                        text = media.overview.orEmpty(),
                        color = c.inkSecondary,
                        fontSize = 13.5.sp,
                        lineHeight = 20.sp,
                        maxLines = if (expandedOverview) Int.MAX_VALUE else 3,
                        overflow = TextOverflow.Ellipsis
                    )
                    Text(
                        text = if (expandedOverview) "收起" else "展开全部",
                        color = c.accent,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.clickable { expandedOverview = !expandedOverview }
                    )
                }
            }

            if (ui.detailEpisodes.isNotEmpty()) {
                FilmlySectionHeader(title = "剧集", subtitle = "共 ${ui.detailEpisodes.size} 集")
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    ui.detailEpisodes.forEach { ep ->
                        FilmlyCard(
                            modifier = Modifier.fillMaxWidth(),
                            padding = PaddingValues(14.dp),
                            onClick = { state.openPlayer(media.id, ep.id) }
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(text = ep.displayLabel, color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                                    Text(
                                        text = ep.path,
                                        color = c.inkMuted,
                                        style = FilmlyTypography.micro,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis
                                    )
                                }
                                FilmlyIconPlate(icon = Icons.Rounded.PlayArrow, size = 34.dp)
                            }
                        }
                    }
                }
            }

            FilmlyCard(modifier = Modifier.fillMaxWidth(), padding = PaddingValues(14.dp)) {
                Text(text = "来源路径", color = c.inkMuted, style = FilmlyTypography.micro)
                Spacer(modifier = Modifier.height(4.dp))
                Text(text = media.fullPath ?: media.path, color = c.inkSecondary, style = FilmlyTypography.micro)
            }
        }
    }
}
