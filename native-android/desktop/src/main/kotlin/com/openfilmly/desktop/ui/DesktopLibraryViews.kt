package com.openfilmly.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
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
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.playback.PlayerFormatting
import com.openfilmly.desktop.state.DesktopAppState
import com.openfilmly.desktop.state.DesktopRoute
import com.openfilmly.desktop.state.DesktopUiState
import java.io.File

@Composable
fun DesktopHomeView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val snap = ui.library

    if (snap.totalCount == 0) {
        Column(
            modifier = Modifier.fillMaxSize().padding(36.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            DesktopBrandMark(54.dp)
            Spacer(Modifier.height(16.dp))
            Text("开始构建你的影视库", color = c.textPrimary, fontSize = 22.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(8.dp))
            Text("添加本地硬盘文件夹，或连接局域网 SMB / WebDAV / Emby 媒体服务器。", color = c.textSecondary, fontSize = 13.5.sp)
            Spacer(Modifier.height(20.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                DesktopButton("添加本地目录", icon = Icons.Rounded.Add, style = DesktopButtonStyle.PRIMARY) {
                    state.pushRoute(DesktopRoute.LocalFolders)
                }
                DesktopButton("管理网络文件源", style = DesktopButtonStyle.SECONDARY) {
                    state.selectRoot(DesktopRoute.Sources)
                }
            }
        }
        return
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 28.dp, vertical = 22.dp)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = Modifier.weight(1f)) {
                Text("首页", color = c.textPrimary, fontSize = 26.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(2.dp))
                Text("已收录 ${snap.totalCount} 部作品", color = c.textMuted, fontSize = 12.5.sp)
            }
            DesktopButton("添加文件源", icon = Icons.Rounded.Add, style = DesktopButtonStyle.SECONDARY) {
                state.selectRoot(DesktopRoute.Sources)
            }
        }

        if (ui.continueWatching.isNotEmpty()) {
            Spacer(Modifier.height(24.dp))
            ShelfSectionHeader("最近播放", count = ui.continueWatching.size) {
                state.selectRoot(DesktopRoute.Recent)
            }
            Spacer(Modifier.height(12.dp))
            LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                items(ui.continueWatching, key = { it.media.id }) { item ->
                    DesktopContinueCard(state, item)
                }
            }
        }

        if (snap.favorites.isNotEmpty()) {
            Spacer(Modifier.height(26.dp))
            ShelfSectionHeader("我的收藏", count = snap.favorites.size) {
                state.selectRoot(DesktopRoute.Favorites)
            }
            Spacer(Modifier.height(12.dp))
            LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                items(snap.favorites.take(8), key = { it.id }) { m ->
                    DesktopPosterCard(state, m, episodeCount = snap.episodeCount(m.id))
                }
            }
        }

        if (snap.featuredMovies.isNotEmpty()) {
            Spacer(Modifier.height(26.dp))
            ShelfSectionHeader("电影", count = snap.count(LibraryShelf.MOVIE)) {
                state.selectRoot(DesktopRoute.Shelf(LibraryShelf.MOVIE))
            }
            Spacer(Modifier.height(12.dp))
            LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                items(snap.featuredMovies, key = { it.id }) { m ->
                    DesktopPosterCard(state, m, episodeCount = 0)
                }
            }
        }

        if (snap.featuredTv.isNotEmpty()) {
            Spacer(Modifier.height(26.dp))
            ShelfSectionHeader("电视剧", count = snap.count(LibraryShelf.TV)) {
                state.selectRoot(DesktopRoute.Shelf(LibraryShelf.TV))
            }
            Spacer(Modifier.height(12.dp))
            LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                items(snap.featuredTv, key = { it.id }) { m ->
                    DesktopPosterCard(state, m, episodeCount = snap.episodeCount(m.id))
                }
            }
        }
    }
}

@Composable
private fun ShelfSectionHeader(title: String, count: Int, onMore: () -> Unit) {
    val c = LocalDesktopColors.current
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(title, color = c.textPrimary, fontSize = 17.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
        Text(
            text = "全部 $count >",
            color = c.textSecondary,
            fontSize = 12.5.sp,
            fontWeight = FontWeight.Medium,
            modifier = Modifier
                .pointerHoverIcon(PointerIcon.Hand)
                .clickable(onClick = onMore)
                .padding(horizontal = 6.dp, vertical = 2.dp)
        )
    }
}

@Composable
private fun DesktopContinueCard(state: DesktopAppState, item: ContinueWatchingItem) {
    val c = LocalDesktopColors.current
    val cleanTitle = TitleCleanup.cleanDisplayTitle(item.media.title)
    Column(
        modifier = Modifier
            .width(236.dp)
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable { state.playMedia(item.media, startOffsetMs = item.progress.positionMs.toLong()) }
    ) {
        val shape = RoundedCornerShape(12.dp)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(16f / 9f)
                .clip(shape)
                .border(0.7.dp, c.borderSubtle, shape)
        ) {
            DesktopArtworkBox(
                state = state,
                artworkPath = item.media.backdropPath ?: item.media.posterPath,
                fallbackTitle = cleanTitle,
                modifier = Modifier.fillMaxSize()
            )
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(10.dp)
                    .size(32.dp)
                    .clip(CircleShape)
                    .background(Color.Black.copy(alpha = 0.65f)),
                contentAlignment = Alignment.Center
            ) {
                Icon(Icons.Rounded.PlayArrow, contentDescription = "继续播放", tint = c.accent, modifier = Modifier.size(18.dp))
            }
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(10.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .background(Color.Black.copy(alpha = 0.65f))
                    .padding(horizontal = 6.dp, vertical = 2.dp)
            ) {
                Text(
                    text = "${PlayerFormatting.formatDuration(item.progress.positionMs.toLong())} / ${PlayerFormatting.formatDuration(item.progress.durationMs.toLong())}",
                    color = Color.White,
                    fontSize = 11.sp,
                    maxLines = 1,
                    softWrap = false
                )
            }
            // 底部琥珀色进度条
            val frac = item.progress.fractionWatched.toFloat().coerceIn(0f, 1f)
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .fillMaxWidth()
                    .height(3.dp)
                    .background(Color.White.copy(alpha = 0.2f))
            ) {
                Box(modifier = Modifier.fillMaxWidth(frac).height(3.dp).background(c.accent))
            }
        }
        Spacer(Modifier.height(7.dp))
        Text(cleanTitle, color = c.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
fun DesktopPosterCard(state: DesktopAppState, media: Media, episodeCount: Int) {
    val c = LocalDesktopColors.current
    val cleanTitle = TitleCleanup.cleanDisplayTitle(media.title)
    val shape = RoundedCornerShape(12.dp)
    Column(
        modifier = Modifier
            .width(152.dp)
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable { state.pushRoute(DesktopRoute.Detail(media.id)) }
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(2f / 3f)
                .clip(shape)
                .border(0.7.dp, c.borderSubtle, shape)
        ) {
            DesktopArtworkBox(state, media.posterPath ?: media.backdropPath, cleanTitle, Modifier.fillMaxSize())
            media.rating?.takeIf { it.isNotBlank() && it != "0.0" }?.let { r ->
                Row(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(6.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(Color.Black.copy(alpha = 0.66f))
                        .padding(horizontal = 6.dp, vertical = 2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp)
                ) {
                    Icon(Icons.Rounded.Star, contentDescription = null, tint = c.ratingGold, modifier = Modifier.size(11.dp))
                    Text(r, color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.SemiBold)
                }
            }
            if (episodeCount > 0) {
                Box(
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .padding(6.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(Color.Black.copy(alpha = 0.66f))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                ) {
                    Text("共${episodeCount}集", color = Color.White, fontSize = 11.sp)
                }
            }
        }
        Spacer(Modifier.height(7.dp))
        Text(cleanTitle, color = c.textPrimary, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (media.year.isNotBlank()) {
            Text(media.year, color = c.textMuted, fontSize = 11.5.sp, maxLines = 1)
        }
    }
}

@Composable
fun DesktopShelfGridView(state: DesktopAppState, ui: DesktopUiState, shelf: LibraryShelf) {
    val c = LocalDesktopColors.current
    var filter by remember(shelf) { mutableStateOf("") }
    var sort by remember(shelf) { mutableStateOf(MediaSort.TITLE) }
    val items = remember(ui.library, shelf, filter, sort) {
        ui.library.browse(shelf = shelf, searchTerm = filter, sort = sort)
    }

    Column(modifier = Modifier.fillMaxSize().padding(horizontal = 28.dp, vertical = 20.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = Modifier.weight(1f)) {
                Text(shelf.label, color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
                Text("共 ${items.size} 部", color = c.textMuted, fontSize = 12.5.sp)
            }
            DesktopButton(
                text = if (sort == MediaSort.TITLE) "排序：标题 A-Z" else "排序：最新添加",
                style = DesktopButtonStyle.SECONDARY
            ) {
                sort = if (sort == MediaSort.TITLE) MediaSort.RECENTLY_ADDED else MediaSort.TITLE
            }
        }
        Spacer(Modifier.height(14.dp))
        DesktopTextField(value = filter, onValueChange = { filter = it }, placeholder = "筛选${shelf.label}…")
        Spacer(Modifier.height(16.dp))
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minSize = 152.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
            modifier = Modifier.weight(1f)
        ) {
            items(items, key = { it.id }) { m ->
                DesktopPosterCard(state, m, ui.library.episodeCount(m.id))
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DesktopDetailView(state: DesktopAppState, ui: DesktopUiState, mediaId: String) {
    val c = LocalDesktopColors.current
    val media = ui.library.mediaById(mediaId)
    if (media == null) {
        Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text("作品已不存在", color = c.textMuted, fontSize = 14.sp)
        }
        return
    }
    val cleanTitle = TitleCleanup.cleanDisplayTitle(media.title)
    val base = ui.config.tmdbImageBaseUrl.ifBlank { "https://image.tmdb.org/t/p" }
    val hasArtwork = remember(media.backdropPath, media.posterPath, base) {
        MediaDetailLibrary.coverImageCandidates(media.backdropPath, media.posterPath, base).isNotEmpty() ||
            listOf(media.backdropPath, media.posterPath).any { raw ->
                val p = raw?.trim().orEmpty()
                p.isNotEmpty() && !p.startsWith("demo://") && File(p).exists()
            }
    }

    Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
        if (hasArtwork) {
            Box(modifier = Modifier.fillMaxWidth().height(260.dp)) {
                DesktopArtworkBox(state, media.backdropPath ?: media.posterPath, cleanTitle, Modifier.fillMaxSize())
                Box(
                    modifier = Modifier.fillMaxSize().background(
                        Brush.verticalGradient(listOf(Color.Transparent, c.canvas.copy(alpha = 0.86f), c.canvas))
                    )
                )
            }
        } else {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(24.dp)
                    .background(Brush.verticalGradient(listOf(c.surface2.copy(alpha = 0.5f), c.canvas)))
            )
        }

        Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 36.dp, vertical = 8.dp)) {
            Text(cleanTitle, color = c.textPrimary, fontSize = 28.sp, fontWeight = FontWeight.Bold)
            Spacer(Modifier.height(6.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                if (media.year.isNotBlank()) Text(media.year, color = c.textSecondary, fontSize = 13.sp)
                media.rating?.takeIf { it.isNotBlank() }?.let { r ->
                    Text("★ $r", color = c.ratingGold, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
                if (media.genres.isNotEmpty()) {
                    Text(media.genres.take(3).joinToString(" / "), color = c.textMuted, fontSize = 12.5.sp)
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                DesktopButton("立即播放", icon = Icons.Rounded.PlayArrow, style = DesktopButtonStyle.PRIMARY) {
                    state.playMedia(media)
                }
                DesktopButton(
                    text = if (media.isFavorite) "已收藏" else "收藏",
                    icon = if (media.isFavorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                    style = DesktopButtonStyle.SECONDARY
                ) {
                    state.toggleFavorite(media.id)
                }
            }

            media.overview?.takeIf { it.isNotBlank() }?.let { overview ->
                Spacer(Modifier.height(18.dp))
                Text(overview, color = c.textSecondary, fontSize = 13.5.sp, lineHeight = 20.sp)
            }

            val episodes = ui.detailEpisodes
            if (episodes.isNotEmpty()) {
                Spacer(Modifier.height(24.dp))
                Text("分集列表 (${episodes.size})", color = c.textPrimary, fontSize = 16.sp, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(12.dp))
                FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    episodes.forEach { ep ->
                        DesktopCard(
                            padding = PaddingValues(10.dp),
                            modifier = Modifier
                                .width(204.dp)
                                .pointerHoverIcon(PointerIcon.Hand)
                                .clickable { state.playMedia(media, episode = ep) }
                        ) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .aspectRatio(16f / 9f)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(c.surface2),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(Icons.Rounded.Movie, contentDescription = null, tint = c.textMuted.copy(alpha = 0.55f), modifier = Modifier.size(22.dp))
                                Box(
                                    modifier = Modifier
                                        .align(Alignment.TopStart)
                                        .padding(6.dp)
                                        .clip(RoundedCornerShape(5.dp))
                                        .background(Color.Black.copy(alpha = 0.62f))
                                        .padding(horizontal = 6.dp, vertical = 2.dp)
                                ) {
                                    Text(
                                        text = "E%02d".format(ep.episodeNumber),
                                        color = Color.White,
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                        softWrap = false
                                    )
                                }
                            }
                            Spacer(Modifier.height(8.dp))
                            Text(
                                text = ep.title.ifBlank { "第 ${ep.episodeNumber} 集" },
                                color = c.textPrimary,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                    }
                }
            }
            Spacer(Modifier.height(28.dp))
        }
    }
}

@Composable
fun DesktopFavoritesView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val favs = ui.library.favorites
    Column(modifier = Modifier.fillMaxSize().padding(28.dp)) {
        Text("收藏 (${favs.size})", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(16.dp))
        if (favs.isEmpty()) {
            Text("还没有收藏作品，可在作品详情页点击“收藏”。", color = c.textMuted, fontSize = 13.5.sp)
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minSize = 152.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
                modifier = Modifier.weight(1f)
            ) {
                items(favs, key = { it.id }) { m -> DesktopPosterCard(state, m, ui.library.episodeCount(m.id)) }
            }
        }
    }
}

@Composable
fun DesktopRecentView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    Column(modifier = Modifier.fillMaxSize().padding(28.dp)) {
        Text("最近观看 (${ui.continueWatching.size})", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(16.dp))
        if (ui.continueWatching.isEmpty()) {
            Text("暂无观看进度记录。", color = c.textMuted, fontSize = 13.5.sp)
        } else {
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minSize = 236.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
                modifier = Modifier.weight(1f)
            ) {
                items(ui.continueWatching, key = { it.media.id }) { item -> DesktopContinueCard(state, item) }
            }
        }
    }
}

@Composable
fun DesktopSearchView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val hits = ui.library.browse(searchTerm = ui.searchQuery, limit = 40)
    Column(modifier = Modifier.fillMaxSize().padding(28.dp)) {
        Text("搜索影视库", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(12.dp))
        DesktopTextField(value = ui.searchQuery, onValueChange = { state.updateSearchQuery(it) }, placeholder = "输入影片或剧集标题…")
        Spacer(Modifier.height(16.dp))
        LazyVerticalGrid(
            columns = GridCells.Adaptive(minSize = 152.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
            modifier = Modifier.weight(1f)
        ) {
            items(hits, key = { it.id }) { m -> DesktopPosterCard(state, m, ui.library.episodeCount(m.id)) }
        }
    }
}
