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
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.OverlayRoute
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyDimens
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlyPosterImage
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlyStatusBadge
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyTypography

/**
 * 首页主剧场视图（Hero 推荐映片、继续观看横滑轨、智能货架筛选胶囊、精选片库网格与专题片单）。
 */
@Composable
fun HomeScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val visibleMedia = state.filteredMedia()
    val heroMedia = ui.continueWatching.firstOrNull()?.media ?: ui.allMedia.firstOrNull()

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
        // 顶部编辑部眉题栏
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column {
                Text(
                    text = "OPEN FILMLY",
                    color = c.accent,
                    style = FilmlyTypography.micro,
                    letterSpacing = 1.6.sp
                )
                Spacer(modifier = Modifier.height(2.dp))
                Text(
                    text = "私人映象馆",
                    color = c.inkPrimary,
                    style = FilmlyTypography.screenTitle
                )
            }

            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(
                    modifier = Modifier
                        .clip(RoundedCornerShape(999.dp))
                        .background(c.accentSoft)
                        .border(1.dp, c.accent.copy(alpha = 0.35f), RoundedCornerShape(999.dp))
                        .clickable { state.openOverlay(OverlayRoute.AGENT_CHAT) }
                        .padding(horizontal = 12.dp, vertical = 7.dp)
                        .semantics { testTag = "home_agent_chip" },
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Rounded.AutoAwesome,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(15.dp)
                    )
                    Spacer(modifier = Modifier.width(5.dp))
                    Text(
                        text = "AI 管家",
                        color = c.accent,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }

                Box(
                    modifier = Modifier
                        .size(36.dp)
                        .clip(CircleShape)
                        .background(c.surface)
                        .border(1.dp, c.hairline, CircleShape)
                        .clickable { state.openOverlay(OverlayRoute.CONFIG) }
                        .semantics { testTag = "home_config_btn" },
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Settings,
                        contentDescription = "配置",
                        tint = c.inkPrimary,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }
        }

        // 首焦映片 Hero Banner
        if (heroMedia != null) {
            FilmlyCard(
                modifier = Modifier.fillMaxWidth(),
                elevated = true,
                padding = PaddingValues(0.dp),
                onClick = { state.openDetail(heroMedia.id) }
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(210.dp)
                ) {
                    FilmlyPosterImage(
                        title = heroMedia.title,
                        posterUrl = heroMedia.posterPath,
                        year = heroMedia.year,
                        rating = heroMedia.rating,
                        imageCache = state.imageCache,
                        modifier = Modifier.fillMaxSize(),
                        backdropOnly = true
                    )
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(
                                Brush.verticalGradient(
                                    colors = listOf(Color.Transparent, Color(0xE60B0C10))
                                )
                            )
                    )
                    Column(
                        modifier = Modifier
                            .align(Alignment.BottomStart)
                            .padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        FilmlyStatusBadge(
                            text = if (ui.continueWatching.isNotEmpty()) "继续热映 · ${heroMedia.genres.take(2).joinToString(" / ")}" else "精选首推",
                            accent = true
                        )
                        Text(
                            text = heroMedia.title,
                            color = Color(0xFFF6F1E8),
                            style = FilmlyTypography.heroTitle
                        )
                        Text(
                            text = heroMedia.overview.orEmpty(),
                            color = Color(0xCCEDE6DA),
                            style = FilmlyTypography.caption,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis
                        )
                        Spacer(modifier = Modifier.height(4.dp))
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            FilmlyButton(
                                text = "立即放映",
                                icon = Icons.Rounded.PlayArrow,
                                onClick = { state.openPlayer(heroMedia.id) },
                                tag = "hero_play_btn"
                            )
                            FilmlyButton(
                                text = "影片详情",
                                variant = FilmlyButtonVariant.GHOST,
                                onClick = { state.openDetail(heroMedia.id) },
                                tag = "hero_detail_btn"
                            )
                        }
                    }
                }
            }
        }

        // 继续观看横滑轨道
        if (ui.continueWatching.isNotEmpty()) {
            FilmlySectionHeader(
                title = "继续观看",
                subtitle = "精确保存至毫秒的多端断点"
            )
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                items(ui.continueWatching, key = { it.id }) { item ->
                    FilmlyCard(
                        modifier = Modifier
                            .width(235.dp)
                            .semantics { testTag = "cw_card_${item.id}" },
                        padding = PaddingValues(12.dp),
                        onClick = { state.openPlayer(item.media.id) }
                    ) {
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                            FilmlyPosterImage(
                                title = item.media.title,
                                posterUrl = item.media.posterPath,
                                year = item.media.year,
                                rating = item.media.rating,
                                imageCache = state.imageCache,
                                modifier = Modifier
                                    .width(56.dp)
                                    .height(78.dp),
                                compact = true
                            )
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                                Text(
                                    text = item.media.title,
                                    color = c.inkPrimary,
                                    style = FilmlyTypography.cardTitle,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Text(
                                    text = item.progress.progressLabel,
                                    color = c.inkSecondary,
                                    style = FilmlyTypography.micro
                                )
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(4.dp)
                                        .clip(RoundedCornerShape(99.dp))
                                        .background(c.surfaceMuted)
                                ) {
                                    Box(
                                        modifier = Modifier
                                            .fillMaxWidth(item.progress.fractionWatched.toFloat().coerceIn(0.06f, 1f))
                                            .height(4.dp)
                                            .background(c.accent)
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        // 货架分类筛选胶囊栏
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            ShelfChip(
                label = "全部 (${ui.allMedia.size})",
                selected = ui.selectedShelf == null,
                onClick = { state.selectShelf(null) }
            )
            listOf(
                LibraryShelf.MOVIE,
                LibraryShelf.TV,
                LibraryShelf.ANIME,
                LibraryShelf.DOCUMENTARY
            ).forEach { shelf ->
                ShelfChip(
                    label = shelf.label,
                    selected = ui.selectedShelf == shelf,
                    onClick = { state.selectShelf(shelf) }
                )
            }
        }

        // 片库海报双列网格
        FilmlySectionHeader(
            title = ui.selectedShelf?.label ?: "全部藏片",
            subtitle = "共 ${visibleMedia.size} 部本地与网络媒体"
        )
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            visibleMedia.chunked(2).forEach { pair ->
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    pair.forEachIndexed { idx, item ->
                        MediaGridTile(
                            media = item,
                            imageCache = state.imageCache,
                            onClick = { state.openDetail(item.id) },
                            modifier = Modifier
                                .weight(1f)
                                .semantics { testTag = "media_card_${item.id}" }
                        )
                    }
                    if (pair.size == 1) {
                        Spacer(modifier = Modifier.weight(1f))
                    }
                }
            }
        }

        // 智能专题片单区
        if (ui.smartCollections.isNotEmpty()) {
            FilmlySectionHeader(
                title = "AI 智能策展片单",
                subtitle = "按口碑、4K HDR 规格与偏好自动聚合"
            )
            ui.smartCollections.forEach { col ->
                FilmlyCard(modifier = Modifier.fillMaxWidth()) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        FilmlyIconPlate(icon = Icons.Rounded.AutoAwesome)
                        Column(modifier = Modifier.weight(1f)) {
                            Text(text = col.name, color = c.inkPrimary, style = FilmlyTypography.cardTitle)
                            Spacer(modifier = Modifier.height(2.dp))
                            Text(text = col.description, color = c.inkSecondary, style = FilmlyTypography.caption)
                        }
                        FilmlyStatusBadge(text = "${col.mediaIds.size} 部", accent = true)
                    }
                }
            }
        }
    }
}

@Composable
private fun ShelfChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(999.dp)
    Box(
        modifier = Modifier
            .clip(shape)
            .background(if (selected) c.accent else c.surface)
            .border(1.dp, if (selected) Color.Transparent else c.hairline, shape)
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 7.dp)
    ) {
        Text(
            text = label,
            color = if (selected) c.onAccent else c.inkSecondary,
            fontSize = 13.sp,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
        )
    }
}

@Composable
private fun MediaGridTile(
    media: Media,
    imageCache: com.openfilmly.core.cache.FilmlyImageCache,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val c = FilmlyTheme.colors
    FilmlyCard(
        modifier = modifier,
        padding = PaddingValues(10.dp),
        onClick = onClick
    ) {
        FilmlyPosterImage(
            title = media.title,
            posterUrl = media.posterPath,
            year = media.year,
            rating = media.rating,
            imageCache = imageCache,
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(0.72f)
        )
        Spacer(modifier = Modifier.height(10.dp))
        Text(
            text = media.title,
            color = c.inkPrimary,
            style = FilmlyTypography.cardTitle,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Spacer(modifier = Modifier.height(3.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = listOfNotNull(
                    media.year.takeIf { it.isNotBlank() },
                    media.genres.firstOrNull()
                ).joinToString(" · "),
                color = c.inkMuted,
                style = FilmlyTypography.caption,
                maxLines = 1
            )
            if (!media.rating.isNullOrBlank()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        imageVector = Icons.Rounded.Star,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(12.dp)
                    )
                    Spacer(modifier = Modifier.width(2.dp))
                    Text(
                        text = media.rating!!,
                        color = c.accent,
                        style = FilmlyTypography.micro
                    )
                }
            }
        }
    }
}

/**
 * 作品详情页：海报、技术规格标签、收藏开关、立即播放 / 选集列表与双引擎直切入口。
 */
@Composable
fun MediaDetailScreen(
    media: Media,
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .statusBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp)
            .padding(top = 12.dp, bottom = 36.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        // 顶部返回与收藏操作栏
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Row(
                modifier = Modifier
                    .clip(RoundedCornerShape(999.dp))
                    .background(c.surface)
                    .border(1.dp, c.hairline, RoundedCornerShape(999.dp))
                    .clickable { state.closeDetail() }
                    .padding(horizontal = 12.dp, vertical = 8.dp)
                    .semantics { testTag = "detail_back_btn" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.ArrowBack,
                    contentDescription = "返回",
                    tint = c.inkPrimary,
                    modifier = Modifier.size(18.dp)
                )
                Spacer(modifier = Modifier.width(5.dp))
                Text(text = "返回", color = c.inkPrimary, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }

            Box(
                modifier = Modifier
                    .size(38.dp)
                    .clip(CircleShape)
                    .background(if (media.isFavorite) c.accentSoft else c.surface)
                    .border(1.dp, c.hairline, CircleShape)
                    .clickable { state.toggleFavorite(media.id) }
                    .semantics { testTag = "detail_favorite_btn" },
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = if (media.isFavorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
                    contentDescription = "收藏",
                    tint = if (media.isFavorite) c.accent else c.inkSecondary,
                    modifier = Modifier.size(19.dp)
                )
            }
        }

        // 海报 + 基础信息
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalAlignment = Alignment.Top
        ) {
            FilmlyPosterImage(
                title = media.title,
                posterUrl = media.posterPath,
                year = media.year,
                rating = media.rating,
                imageCache = state.imageCache,
                modifier = Modifier
                    .width(132.dp)
                    .height(186.dp)
            )
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(text = media.title, color = c.inkPrimary, style = FilmlyTypography.screenTitle)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    if (media.year.isNotBlank()) FilmlyStatusBadge(media.year, accent = true)
                    if (!media.rating.isNullOrBlank()) FilmlyStatusBadge("★ ${media.rating}")
                }
                Text(
                    text = media.genres.joinToString(" · ").ifBlank { media.type.rawValue.uppercase() },
                    color = c.inkSecondary,
                    style = FilmlyTypography.caption
                )
                Spacer(modifier = Modifier.height(4.dp))
                FilmlyButton(
                    text = "立即播放",
                    icon = Icons.Rounded.PlayArrow,
                    onClick = { state.openPlayer(media.id) },
                    modifier = Modifier.fillMaxWidth(),
                    tag = "detail_play_btn"
                )
            }
        }

        // 剧情简介卡
        FilmlyCard(modifier = Modifier.fillMaxWidth()) {
            Text(text = "故事简介", color = c.inkPrimary, style = FilmlyTypography.sectionHeading)
            Spacer(modifier = Modifier.height(8.dp))
            Text(
                text = media.overview.orEmpty().ifBlank { "暂无简介信息。" },
                color = c.inkSecondary,
                style = FilmlyTypography.body
            )
            Spacer(modifier = Modifier.height(10.dp))
            Text(
                text = "源文件：${media.path}",
                color = c.inkMuted,
                style = FilmlyTypography.micro
            )
        }

        // 剧集分集列表
        if (ui.detailEpisodes.isNotEmpty()) {
            FilmlySectionHeader(
                title = "分集目录",
                subtitle = "共 ${ui.detailEpisodes.size} 集"
            )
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
                                Spacer(modifier = Modifier.height(2.dp))
                                Text(text = ep.path, color = c.inkMuted, style = FilmlyTypography.micro, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            FilmlyIconPlate(icon = Icons.Rounded.PlayArrow, size = 34.dp)
                        }
                    }
                }
            }
        }
    }
}
