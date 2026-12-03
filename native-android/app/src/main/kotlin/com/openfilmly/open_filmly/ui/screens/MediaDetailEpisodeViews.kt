package com.openfilmly.open_filmly.ui.screens

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.rounded.CalendarToday
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.PlayCircleFilled
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.MediaDetailSeason
import com.openfilmly.core.media.TmdbEpisodeDetails
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyEaseOutCubic
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import java.io.File
import java.util.Locale
import kotlin.math.roundToInt

// ─────────────────────────────────────────────────────────────────────────────
// 剧集浏览器与单集详情弹层（移植自 lib/features/library/media_detail_page.dart）：
// `_SeasonEpisodeBrowser` / `_EpisodeCard` / `_EpisodeDetailsSheet`。
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Flutter `_SeasonEpisodeBrowser`：顶部一排带强调色下划线指示的季 Tab，下方是当前季的 16:9 分集卡片横向列表。
 */
@Composable
internal fun MediaDetailSeasonBrowser(
    seasons: List<MediaDetailSeason>,
    show: Media,
    model: MediaDetailModel,
    state: AppState,
    imageBaseUrl: String,
    isMobile: Boolean,
    onPlay: (Episode) -> Unit,
    onShowDetails: (Episode) -> Unit
) {
    var selectedSeason by remember(show.id) { mutableIntStateOf(seasons.firstOrNull()?.number ?: 1) }

    LaunchedEffect(seasons) {
        if (seasons.none { it.number == selectedSeason }) {
            seasons.firstOrNull()?.let { selectedSeason = it.number }
        }
    }

    LaunchedEffect(selectedSeason) {
        model.prepareSeason(selectedSeason)
    }

    val currentSeason = remember(seasons, selectedSeason) {
        seasons.firstOrNull { it.number == selectedSeason } ?: seasons.firstOrNull()
    }

    Column(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(46.dp)
                .filmlyBouncingOverscroll(Orientation.Horizontal)
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(32.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            seasons.forEach { season ->
                MediaDetailSeasonTab(
                    season = season,
                    selected = season.number == (currentSeason?.number ?: selectedSeason),
                    onClick = { selectedSeason = season.number }
                )
            }
        }

        Spacer(Modifier.height(14.dp))

        if (currentSeason != null) {
            AnimatedContent(
                targetState = currentSeason,
                transitionSpec = {
                    fadeIn(tween(220, easing = FilmlyEaseOutCubic)) togetherWith
                        fadeOut(tween(180, easing = FilmlyEaseOutCubic))
                },
                contentKey = { it.number },
                label = "seasonEpisodes"
            ) { season ->
                LazyRow(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(176.dp)
                        .filmlyBouncingOverscroll(Orientation.Horizontal),
                    horizontalArrangement = Arrangement.spacedBy(16.dp)
                ) {
                    items(season.episodes, key = { it.id }) { episode ->
                        MediaDetailEpisodeCard(
                            episode = episode,
                            show = show,
                            model = model,
                            state = state,
                            imageBaseUrl = imageBaseUrl,
                            isMobile = isMobile,
                            onPlay = { onPlay(episode) },
                            onShowDetails = { onShowDetails(episode) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun MediaDetailSeasonTab(
    season: MediaDetailSeason,
    selected: Boolean,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val titleColor by animateColorAsState(
        if (selected) c.textPrimary else c.textMuted,
        tween(180, easing = FilmlyEaseOutCubic),
        label = "seasonTabTitle"
    )
    val countColor by animateColorAsState(
        if (selected) c.textSecondary else c.textMuted.copy(alpha = 0.78f),
        tween(180, easing = FilmlyEaseOutCubic),
        label = "seasonTabCount"
    )
    val indicatorColor by animateColorAsState(
        if (selected) c.accent else Color.Transparent,
        tween(180, easing = FilmlyEaseOutCubic),
        label = "seasonTabIndicator"
    )

    Column(
        modifier = Modifier
            .height(46.dp)
            .semantics(mergeDescendants = true) {
                testTag = "season_tab_${season.number}"
                this.selected = selected
            }
            .filmlyClickable(role = Role.Tab, onClick = onClick),
        horizontalAlignment = Alignment.Start
    ) {
        Row(
            modifier = Modifier.padding(top = 4.dp),
            verticalAlignment = Alignment.Bottom
        ) {
            Text(
                text = "第${season.number}季",
                color = titleColor,
                style = filmlyTextStyle(
                    17,
                    if (selected) FontWeight.Bold else FontWeight.Medium,
                    letterSpacing = -0.3
                ),
                modifier = Modifier.alignByBaseline()
            )
            Spacer(Modifier.width(5.dp))
            Text(
                text = "${season.episodes.count()}集",
                color = countColor,
                style = filmlyTextStyle(12, FontWeight.Medium),
                modifier = Modifier.alignByBaseline()
            )
        }
        Spacer(Modifier.weight(1f))
        Box(
            modifier = Modifier
                .width(44.dp)
                .height(2.5.dp)
                .background(indicatorColor)
        )
    }
}

private fun List<Episode>.count(): Int = size

// ───────────────────────────── 分集卡片 ─────────────────────────────

/**
 * Flutter `_EpisodeCard`：16:9 剧照 + 左下角 `E01` 角标 + 底部观看进度条 + 右上角 ⓘ 单集详情按钮 + 「N. 标题」。
 */
@Composable
private fun MediaDetailEpisodeCard(
    episode: Episode,
    show: Media,
    model: MediaDetailModel,
    state: AppState,
    imageBaseUrl: String,
    isMobile: Boolean,
    onPlay: () -> Unit,
    onShowDetails: () -> Unit
) {
    val c = FilmlyTheme.colors
    val cardWidth = if (isMobile) 204.dp else 224.dp
    val episodeCode = remember(episode.episodeNumber) {
        "E%02d".format(Locale.ROOT, episode.episodeNumber)
    }

    LaunchedEffect(episode.seasonNumber, episode.episodeNumber, show.tmdbId) {
        model.ensureEpisodeDetails(episode.seasonNumber, episode.episodeNumber)
    }

    val details = model.episodeDetails(episode.seasonNumber, episode.episodeNumber)
    val isLoading = model.isEpisodeLoading(episode.seasonNumber, episode.episodeNumber)
    val title = remember(details?.name, episode.title, episode.episodeNumber) {
        details?.name?.takeIf { it.isNotEmpty() }
            ?: episode.title.ifEmpty { "第 ${episode.episodeNumber} 集" }
    }
    val fraction = model.episodeFraction(episode.id).coerceIn(0.0, 1.0)
    val hasProgress = fraction > 0.0

    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val showInfoButton = isMobile || hovered

    Box(
        modifier = Modifier
            .width(cardWidth)
            .hoverable(interaction)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .semantics(mergeDescendants = true) {
                    testTag = "episode_card_${episode.id}"
                    contentDescription = "第 ${episode.episodeNumber} 集 $title"
                    if (hasProgress) {
                        stateDescription = "已播放 ${(fraction * 100).roundToInt()}%"
                    }
                }
                .filmlyTapScale(onClick = onPlay, pressedScale = 0.97f, role = Role.Button)
        ) {
            val shape = RoundedCornerShape(11.dp)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .aspectRatio(16f / 9f)
                    .filmlyShadow(c.cardShadow, shape)
                    .clip(shape)
                    .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            ) {
                if (isLoading) {
                    MediaDetailEpisodeStillPlaceholder()
                } else {
                    val candidates = remember(details?.stillUrl, show.backdropPath, show.detailsJson, show.posterPath, imageBaseUrl) {
                        MediaDetailLibrary.episodeStillCandidates(
                            stillUrl = details?.stillUrl,
                            show = show,
                            imageBaseUrl = imageBaseUrl
                        )
                    }
                    MediaDetailFallbackImage(
                        state = state,
                        candidates = candidates,
                        decodeWidthPx = LibraryArtworkSource.BACKDROP_THUMB_DECODE_WIDTH,
                        localFallbackPath = show.posterPath,
                        modifier = Modifier.fillMaxSize(),
                        fallback = { MediaDetailEpisodeStillPlaceholder() }
                    )
                }

                if (!isMobile) {
                    val hoverAlpha by animateFloatAsState(
                        targetValue = if (hovered) 1f else 0f,
                        animationSpec = tween(150),
                        label = "episodeHover"
                    )
                    if (hoverAlpha > 0.01f) {
                        Box(
                            modifier = Modifier
                                .fillMaxSize()
                                .alpha(hoverAlpha)
                                .background(Color.Black.copy(alpha = 0.24f)),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.PlayCircleFilled,
                                contentDescription = null,
                                tint = Color.White,
                                modifier = Modifier.size(38.dp)
                            )
                        }
                    }
                }

                Box(
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .padding(start = 7.dp, bottom = if (hasProgress) 9.dp else 7.dp)
                        .background(Color.Black.copy(alpha = 0.58f), RoundedCornerShape(5.dp))
                        .padding(horizontal = 6.dp, vertical = 2.dp)
                ) {
                    Text(
                        text = episodeCode,
                        color = Color.White,
                        style = filmlyTextStyle(10.5, FontWeight.Bold)
                    )
                }

                if (hasProgress) {
                    Box(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .fillMaxWidth()
                            .height(3.dp)
                            .background(Color.White.copy(alpha = 0.32f))
                    ) {
                        Box(
                            modifier = Modifier
                                .fillMaxHeight()
                                .fillMaxWidth(fraction.toFloat())
                                .background(c.accent)
                        )
                    }
                }
            }

            Spacer(Modifier.height(8.dp))
            Text(
                text = "${episode.episodeNumber}. $title",
                color = c.textPrimary,
                style = filmlyTextStyle(13, FontWeight.SemiBold, letterSpacing = -0.2),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }

        if (showInfoButton) {
            Box(
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .size(if (isMobile) 44.dp else 36.dp)
                    .filmlyTag("episode_info_${episode.id}")
                    .filmlyClickable(role = Role.Button, onClickLabel = "本集详情", onClick = onShowDetails),
                contentAlignment = Alignment.Center
            ) {
                Box(
                    modifier = Modifier
                        .size(28.dp)
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.54f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Outlined.Info,
                        contentDescription = "本集详情",
                        tint = Color.White,
                        modifier = Modifier.size(16.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun MediaDetailEpisodeStillPlaceholder() {
    val c = FilmlyTheme.colors
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(
                Brush.linearGradient(
                    listOf(c.surface2, c.surface3),
                    start = Offset.Zero,
                    end = Offset.Infinite
                )
            ),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = Icons.Rounded.Movie,
            contentDescription = null,
            tint = c.textMuted.copy(alpha = 0.52f),
            modifier = Modifier.size(24.dp)
        )
    }
}

// ───────────────────────────── 单集详情底部弹层 ─────────────────────────────

/**
 * Flutter `_EpisodeDetailsSheet`：展示单集的 TMDB 元数据（剧照、播出日期、评分、简介），
 * 拿不到时平滑回退到本地信息，底部固定「播放本集」按钮。
 */
@Composable
internal fun MediaDetailEpisodeSheet(
    episode: Episode,
    show: Media,
    model: MediaDetailModel,
    state: AppState,
    imageBaseUrl: String,
    windowHeight: Dp,
    onDismiss: () -> Unit,
    onPlay: () -> Unit
) {
    val c = FilmlyTheme.colors
    val code = remember(episode.seasonNumber, episode.episodeNumber) {
        "S%02dE%02d".format(Locale.ROOT, episode.seasonNumber, episode.episodeNumber)
    }
    val fallbackTitle = remember(episode.title, code) {
        episode.title.ifEmpty { code }
    }

    LaunchedEffect(episode.seasonNumber, episode.episodeNumber) {
        model.ensureEpisodeDetails(episode.seasonNumber, episode.episodeNumber)
    }

    val details = model.episodeDetails(episode.seasonNumber, episode.episodeNumber)
    val isLoading = model.isEpisodeLoading(episode.seasonNumber, episode.episodeNumber)

    MediaDetailBottomSheet(onDismiss = onDismiss) { dismiss ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .windowInsetsPadding(WindowInsets.navigationBars)
                .heightIn(max = windowHeight * 0.78f)
                .padding(start = 20.dp, top = 10.dp, end = 20.dp, bottom = 20.dp)
        ) {
            MediaDetailSheetGrabber(Modifier.align(Alignment.CenterHorizontally))
            Spacer(Modifier.height(14.dp))

            Column(
                modifier = Modifier
                    .weight(1f, fill = false)
                    .fillMaxWidth()
                    .filmlyBouncingOverscroll()
                    .verticalScroll(rememberScrollState())
            ) {
                Text(
                    text = code,
                    color = c.textMuted,
                    style = filmlyTextStyle(13, FontWeight.SemiBold)
                )
                Spacer(Modifier.height(6.dp))

                if (isLoading) {
                    MediaDetailEpisodeSheetBody(
                        title = fallbackTitle,
                        details = null,
                        show = show,
                        state = state,
                        imageBaseUrl = imageBaseUrl
                    )
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 24.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        FilmlyLoadingIndicator(radius = 10.dp)
                    }
                } else {
                    MediaDetailEpisodeSheetBody(
                        title = details?.name?.takeIf { it.isNotEmpty() } ?: fallbackTitle,
                        details = details,
                        show = show,
                        state = state,
                        imageBaseUrl = imageBaseUrl
                    )
                }
            }

            Spacer(Modifier.height(16.dp))
            FilmlyButton(
                text = "播放本集",
                icon = Icons.Rounded.PlayArrow,
                variant = FilmlyButtonVariant.ACCENT,
                expanded = true,
                height = 48.dp,
                radius = 24.dp,
                tag = "episode_sheet_play_button",
                onClick = {
                    onPlay()
                    dismiss()
                }
            )
        }
    }
}

@Composable
private fun MediaDetailEpisodeSheetBody(
    title: String,
    details: TmdbEpisodeDetails?,
    show: Media,
    state: AppState,
    imageBaseUrl: String
) {
    val c = FilmlyTheme.colors
    val candidates = remember(details?.stillUrl, show.backdropPath, show.detailsJson, show.posterPath, imageBaseUrl) {
        MediaDetailLibrary.episodeStillCandidates(
            stillUrl = details?.stillUrl,
            show = show,
            imageBaseUrl = imageBaseUrl
        )
    }
    val hasLocalFallback = remember(show.posterPath) {
        val raw = show.posterPath?.trim().orEmpty()
        raw.isNotEmpty() && MediaDetailLibrary.networkImageUrl(raw) == null && File(raw).isFile
    }
    val airDate = details?.airDate.orEmpty()
    val rating = details?.rating.orEmpty()
    val overview = details?.overview.orEmpty()

    Text(
        text = title,
        color = c.textPrimary,
        style = filmlyTextStyle(19, FontWeight.Bold, letterSpacing = -0.3)
    )

    if (candidates.isNotEmpty() || hasLocalFallback) {
        Spacer(Modifier.height(14.dp))
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(16f / 9f)
                .clip(RoundedCornerShape(14.dp))
        ) {
            MediaDetailFallbackImage(
                state = state,
                candidates = candidates,
                decodeWidthPx = LibraryArtworkSource.BACKDROP_THUMB_DECODE_WIDTH,
                localFallbackPath = show.posterPath,
                modifier = Modifier.fillMaxSize(),
                fallback = { MediaDetailGradientPlaceholder() }
            )
        }
    }

    if (airDate.isNotEmpty() || rating.isNotEmpty()) {
        Spacer(Modifier.height(12.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (airDate.isNotEmpty()) {
                Icon(
                    imageVector = Icons.Rounded.CalendarToday,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(13.dp)
                )
                Spacer(Modifier.width(5.dp))
                Text(
                    text = airDate,
                    color = c.textSecondary,
                    style = filmlyTextStyle(12)
                )
                Spacer(Modifier.width(16.dp))
            }
            if (rating.isNotEmpty()) {
                Icon(
                    imageVector = Icons.Rounded.Star,
                    contentDescription = null,
                    tint = c.ratingGold,
                    modifier = Modifier.size(15.dp)
                )
                Spacer(Modifier.width(4.dp))
                Text(
                    text = MediaDetailLibrary.formatRating(rating) ?: rating,
                    color = c.textSecondary,
                    style = filmlyTextStyle(12)
                )
            }
        }
    }

    if (overview.isNotEmpty()) {
        Spacer(Modifier.height(14.dp))
        Text(
            text = overview,
            color = c.textSecondary,
            style = filmlyTextStyle(14, lineHeight = 1.55)
        )
    }
}
