package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.RestartAlt
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.VpnKey
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.coerceIn
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.media.TmdbCastMember
import com.openfilmly.core.media.TmdbCreditsErrorKind
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyShadow
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyCardDecoration
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch

// ─────────────────────────────────────────────────────────────────────────────
// 作品详情页的组件（移植自 lib/features/library/media_detail_page.dart）：
// `_FallbackNetworkImage` / `_CoverWithIntro` / `_DetailIntro` / `_ActionIconButton` / `_ClampedOverview` /
// `_CastRow` / `_RelatedRecommendationsRow`，以及各弹层共用的底部弹层容器。
// ─────────────────────────────────────────────────────────────────────────────

// ───────────────────────────── 图片 ─────────────────────────────

/**
 * Flutter `_FallbackNetworkImage`：按 [candidates] 逐级回退的网络图片，全部失败后尝试本地文件 [localFallbackPath]，
 * 仍然没有则显示 [fallback]（加载期间同样显示它，避免单集剧照缺失或失败时出现坏图）。
 */
@Composable
internal fun MediaDetailFallbackImage(
    state: AppState,
    candidates: List<String>,
    decodeWidthPx: Int,
    modifier: Modifier = Modifier,
    localFallbackPath: String? = null,
    alignment: Alignment = Alignment.Center,
    fallback: @Composable BoxScope.() -> Unit
) {
    val sources = remember(candidates, localFallbackPath) {
        buildList<LibraryArtworkSource> {
            candidates.forEach { add(LibraryArtworkSource.Remote(it)) }
            val local = localFallbackPath?.trim()
            if (!local.isNullOrEmpty() && LibraryArtworkSource.networkUrl(local) == null) {
                (LibraryArtworkSource.resolve(local) as? LibraryArtworkSource.LocalFile)?.let { add(it) }
            }
        }
    }
    LibraryArtworkImage(
        candidates = sources,
        diskCache = state.imageCache,
        decodeWidthPx = decodeWidthPx,
        modifier = modifier,
        alignment = alignment,
        placeholder = fallback,
        failure = fallback
    )
}

/** 封面 / 剧照缺省时的占位底：`surface2 → surface3` 左上到右下渐变。 */
@Composable
internal fun MediaDetailGradientPlaceholder(
    modifier: Modifier = Modifier,
    content: @Composable BoxScope.() -> Unit = {}
) {
    val c = FilmlyTheme.colors
    Box(
        modifier = modifier
            .fillMaxSize()
            .background(
                Brush.linearGradient(listOf(c.surface2, c.surface3), start = Offset.Zero, end = Offset.Infinite)
            ),
        contentAlignment = Alignment.Center,
        content = content
    )
}

// ───────────────────────────── 底部弹层 / 对话框容器 ─────────────────────────────

/**
 * Flutter `showModalBottomSheet(isScrollControlled: true)`：`surface1` 底、顶部 22 圆角、黑色 54% 遮罩；
 * 可下拉 / 点遮罩 / 系统返回键关闭。内容自行处理底部安全区（对应 `SafeArea(top: false)`）。
 *
 * @param content 参数 `dismiss` 以收起动画关闭弹层（对应 `Navigator.pop()`）
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun MediaDetailBottomSheet(
    onDismiss: () -> Unit,
    dismissible: Boolean = true,
    content: @Composable ColumnScope.(dismiss: () -> Unit) -> Unit
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val sheetState = rememberModalBottomSheetState(
        skipPartiallyExpanded = true,
        confirmValueChange = { dismissible || it != SheetValue.Hidden }
    )
    val dismiss: () -> Unit = {
        scope.launch { sheetState.hide() }.invokeOnCompletion { onDismiss() }
    }
    ModalBottomSheet(
        onDismissRequest = { if (dismissible) onDismiss() },
        sheetState = sheetState,
        shape = RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp),
        containerColor = c.surface1,
        contentColor = c.textPrimary,
        tonalElevation = 0.dp,
        scrimColor = Color.Black.copy(alpha = 0.54f),
        dragHandle = null,
        contentWindowInsets = { WindowInsets(0, 0, 0, 0) }
    ) {
        content(dismiss)
    }
}

/** 底部弹层顶部的抓手：36×4、`surface3`、圆角 2。 */
@Composable
internal fun MediaDetailSheetGrabber(modifier: Modifier = Modifier) {
    Box(
        modifier = modifier
            .size(width = 36.dp, height = 4.dp)
            .background(FilmlyTheme.colors.surface3, RoundedCornerShape(2.dp))
    )
}

// ───────────────────────────── 封面 + 简介连续区块 ─────────────────────────────

/**
 * Flutter `_CoverWithIntro`：封面大图 + 简介连续区块——封面顶部带柔和压暗，底部多段梯度溶入画布背景色。
 *
 * @param windowWidth 整窗宽度（Flutter `MediaQuery.sizeOf(context).width`），封面高度据此计算
 * @param topInset 状态栏高度（移动端封面全出血到状态栏之下）
 */
@Composable
internal fun MediaDetailCoverWithIntro(
    state: AppState,
    backdrop: String?,
    poster: String?,
    imageBaseUrl: String,
    isMobile: Boolean,
    windowWidth: Dp,
    topInset: Dp,
    intro: @Composable () -> Unit
) {
    val c = FilmlyTheme.colors
    val effectiveTopInset = if (isMobile) topInset else 0.dp
    val hasArtwork = remember(backdrop, poster, imageBaseUrl) {
        hasRenderableCoverArtwork(backdrop, poster, imageBaseUrl)
    }
    val hPad = if (isMobile) 16.dp else 36.dp

    if (!hasArtwork) {
        Box(modifier = Modifier.fillMaxWidth()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(effectiveTopInset + (if (isMobile) 128.dp else 96.dp))
                    .background(
                        Brush.verticalGradient(
                            listOf(
                                c.surface2.copy(alpha = 0.65f),
                                c.canvas.copy(alpha = 0f)
                            )
                        )
                    )
            )
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(
                        start = hPad,
                        top = if (isMobile) effectiveTopInset + 56.dp else 18.dp,
                        end = hPad,
                        bottom = 4.dp
                    )
            ) {
                intro()
            }
        }
        return
    }

    val coverHeight = if (isMobile) {
        (windowWidth / 1.38f + effectiveTopInset).coerceIn(248.dp, 340.dp)
    } else {
        (windowWidth / 1.9f).coerceIn(260.dp, 460.dp)
    }
    val overlap = if (isMobile) {
        (coverHeight * 0.20f).coerceIn(44.dp, 68.dp)
    } else {
        (coverHeight * 0.28f).coerceIn(72.dp, 130.dp)
    }
    val blendStart = coverHeight * (if (isMobile) 0.34f else 0.42f)

    Box(modifier = Modifier.fillMaxWidth()) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(coverHeight)
        ) {
            MediaDetailCoverImage(state = state, backdrop = backdrop, poster = poster, imageBaseUrl = imageBaseUrl)
        }
        if (isMobile) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(effectiveTopInset + 64.dp)
                    .background(
                        Brush.verticalGradient(listOf(Color.Black.copy(alpha = 0.42f), Color.Transparent))
                    )
            )
        }
        // 多段平滑溶入画布底色，避免封面与内容区出现生硬割裂线。
        Box(
            modifier = Modifier
                .matchParentSize()
                .drawBehind {
                    val top = blendStart.toPx()
                    if (size.height <= top) return@drawBehind
                    drawRect(
                        brush = Brush.verticalGradient(
                            0.0f to c.canvas.copy(alpha = 0f),
                            0.20f to c.canvas.copy(alpha = 0.22f),
                            0.42f to c.canvas.copy(alpha = 0.60f),
                            0.64f to c.canvas.copy(alpha = 0.93f),
                            0.82f to c.canvas,
                            1.0f to c.canvas,
                            startY = top,
                            endY = size.height
                        ),
                        topLeft = Offset(0f, top),
                        size = Size(size.width, size.height - top)
                    )
                }
        )
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = hPad, top = coverHeight - overlap, end = hPad, bottom = 4.dp)
        ) {
            intro()
        }
    }
}

private fun hasRenderableCoverArtwork(backdrop: String?, poster: String?, imageBaseUrl: String): Boolean {
    if (MediaDetailLibrary.coverImageCandidates(backdrop, poster, imageBaseUrl).isNotEmpty()) {
        return true
    }
    return listOf(backdrop, poster).any { raw ->
        val path = raw?.trim().orEmpty()
        path.isNotEmpty() &&
            !path.startsWith("demo://") &&
            LibraryArtworkSource.resolve(path) is LibraryArtworkSource.LocalFile
    }
}

@Composable
private fun MediaDetailCoverImage(state: AppState, backdrop: String?, poster: String?, imageBaseUrl: String) {
    val hasDistinctBackdrop = !backdrop.isNullOrEmpty() && backdrop != poster
    val path = if (!backdrop.isNullOrEmpty()) backdrop else poster
    if (path.isNullOrEmpty()) {
        MediaDetailGradientPlaceholder()
        return
    }
    // 没有独立横幅而回退到海报时，直接复用列表页已缓存的 w500 地址与解码档位，实现零等待秒开。
    val decodeWidth = if (hasDistinctBackdrop) {
        LibraryArtworkSource.HERO_COVER_DECODE_WIDTH
    } else {
        LibraryArtworkSource.POSTER_SHARED_DECODE_WIDTH
    }
    val sources = remember(backdrop, poster, imageBaseUrl) {
        buildList<LibraryArtworkSource> {
            // 封面本身就是本地图片文件时优先用它。
            if (!path.startsWith("http://") && !path.startsWith("https://") &&
                LibraryArtworkSource.networkUrl(path) == null
            ) {
                (LibraryArtworkSource.resolve(path) as? LibraryArtworkSource.LocalFile)?.let { add(it) }
            }
            MediaDetailLibrary.coverImageCandidates(backdrop, poster, imageBaseUrl)
                .forEach { add(LibraryArtworkSource.Remote(it)) }
            val localPoster = poster?.trim()
            if (!localPoster.isNullOrEmpty() && LibraryArtworkSource.networkUrl(localPoster) == null) {
                (LibraryArtworkSource.resolve(localPoster) as? LibraryArtworkSource.LocalFile)
                    ?.takeIf { it !in this }
                    ?.let { add(it) }
            }
        }
    }
    LibraryArtworkImage(
        candidates = sources,
        diskCache = state.imageCache,
        decodeWidthPx = decodeWidth,
        modifier = Modifier.fillMaxSize(),
        alignment = Alignment.TopCenter,
        placeholder = { MediaDetailGradientPlaceholder() }
    )
}

// ───────────────────────────── 简介区：片名 / 元信息 / 播放 / 收藏 / 修正匹配 ─────────────────────────────

/**
 * Flutter `_DetailIntro`：片名 →（评分 / 日期 / 时长 / 类型）→ 播放 + 收藏 + 修正匹配 → 从头播放 + 上次进度 → 两行简介。
 *
 * @param onPlay 为 null 时播放按钮呈禁用外观（没有可播放路径）
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun MediaDetailIntro(
    media: Media,
    resumeProgress: PlaybackProgress?,
    progressDurationMs: Int?,
    completed: Boolean,
    progressLabel: String?,
    isMobile: Boolean,
    onPlay: (() -> Unit)?,
    onRestart: (() -> Unit)?,
    onToggleFavorite: () -> Unit,
    onReMatch: () -> Unit,
    onShowFullOverview: () -> Unit
) {
    val c = FilmlyTheme.colors
    val formattedRating = remember(media.rating) {
        MediaDetailLibrary.formatRating(media.rating)?.takeIf { it.isNotEmpty() }
    }
    val dateText = media.releaseDate?.takeIf { it.isNotEmpty() } ?: media.year
    val durationMinutes = progressDurationMs?.let { it / 60_000 }?.takeIf { it > 0 }
    val durationText = if (durationMinutes != null) "$durationMinutes 分钟" else ""
    val localizedGenres = remember(media.genres) {
        media.genres.map { MediaDetailLibrary.localizeGenreName(it) }.filter { it.isNotEmpty() }
    }
    val playLabel = if (resumeProgress != null) "继续播放" else "播放"
    val showRestart = resumeProgress != null || completed
    val restartLabel = if (completed) "重新播放" else "从头播放"
    val overview = media.overview?.trim().orEmpty()
    val titleStyle = filmlyTextStyle(26, FontWeight.ExtraBold, lineHeight = 1.15, letterSpacing = -0.6)
    val favoriteIcon = if (media.isFavorite) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder
    val favoriteLabel = if (media.isFavorite) "取消收藏" else "收藏"

    if (isMobile) {
        Column(modifier = Modifier.fillMaxWidth()) {
            Text(
                text = TitleCleanup.cleanDisplayTitle(media.title),
                color = c.textPrimary,
                style = titleStyle,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            if (formattedRating != null || dateText.isNotEmpty() || durationText.isNotEmpty() ||
                localizedGenres.isNotEmpty()
            ) {
                Spacer(Modifier.height(10.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    if (formattedRating != null) {
                        Row(
                            modifier = Modifier
                                .align(Alignment.CenterVertically)
                                .background(c.ratingGold.copy(alpha = 0.16f), RoundedCornerShape(7.dp))
                                .padding(horizontal = 8.dp, vertical = 3.5.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Star,
                                contentDescription = "评分",
                                tint = c.ratingGold,
                                modifier = Modifier.size(13.dp)
                            )
                            Spacer(Modifier.width(3.dp))
                            Text(
                                text = formattedRating,
                                color = if (c.isDark) c.ratingGold else Color(0xFFA05B09),
                                style = filmlyTextStyle(12, FontWeight.Bold, tabularFigures = true)
                            )
                        }
                    }
                    if (dateText.isNotEmpty()) MediaDetailMetaChip(dateText, Modifier.align(Alignment.CenterVertically))
                    if (durationText.isNotEmpty()) {
                        MediaDetailMetaChip(durationText, Modifier.align(Alignment.CenterVertically))
                    }
                    for (genre in localizedGenres.take(3)) {
                        MediaDetailMetaChip(genre, Modifier.align(Alignment.CenterVertically))
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Row(verticalAlignment = Alignment.CenterVertically) {
                MediaDetailPlayButton(
                    label = playLabel,
                    filled = true,
                    large = true,
                    onClick = onPlay,
                    tag = "detail_play_btn",
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(10.dp))
                MediaDetailActionIconButton(
                    icon = favoriteIcon,
                    contentDescription = favoriteLabel,
                    onClick = onToggleFavorite,
                    tint = if (media.isFavorite) c.danger else null,
                    elevated = true,
                    tag = "detail_favorite_btn"
                )
                Spacer(Modifier.width(8.dp))
                MediaDetailActionIconButton(
                    icon = Icons.Rounded.AutoFixHigh,
                    contentDescription = "修正影片匹配",
                    onClick = onReMatch,
                    elevated = true,
                    tag = "detail_re-match_button"
                )
            }
            if (showRestart) {
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    MediaDetailPlayButton(
                        label = restartLabel,
                        filled = false,
                        onClick = onRestart,
                        tag = "detail_restart_btn"
                    )
                    if (resumeProgress != null && progressLabel != null) {
                        Spacer(Modifier.width(12.dp))
                        Text(
                            text = "上次播放到 $progressLabel",
                            color = c.textMuted,
                            style = filmlyTextStyle(12, FontWeight.Medium),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                    }
                }
            }
            if (overview.isNotEmpty()) {
                Spacer(Modifier.height(16.dp))
                MediaDetailClampedOverview(text = overview, onShowFull = onShowFullOverview)
            } else if (media.tmdbId != null) {
                Spacer(Modifier.height(14.dp))
                Text(
                    text = "暂无剧情简介",
                    color = c.textMuted,
                    style = filmlyTextStyle(13, lineHeight = 1.5)
                )
            }
        }
        return
    }

    // 宽屏（Flutter 桌面分支）：片名右侧是修正匹配 / 收藏图标键；下方「播放列 | 元信息 + 两行简介」。
    val meta = buildList {
        if (formattedRating != null) add("★ $formattedRating")
        if (dateText.isNotEmpty()) add(dateText)
        if (durationText.isNotEmpty()) add(durationText)
        addAll(localizedGenres.take(3))
    }.joinToString("  ")

    Column(modifier = Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                text = TitleCleanup.cleanDisplayTitle(media.title),
                color = c.textPrimary,
                style = titleStyle,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Spacer(Modifier.width(8.dp))
            MediaDetailActionIconButton(
                icon = Icons.Rounded.AutoFixHigh,
                contentDescription = "修正影片匹配",
                onClick = onReMatch,
                tag = "detail_re-match_button"
            )
            MediaDetailActionIconButton(
                icon = favoriteIcon,
                contentDescription = favoriteLabel,
                onClick = onToggleFavorite,
                tint = if (media.isFavorite) c.danger else null,
                tag = "detail_favorite_btn"
            )
        }
        Spacer(Modifier.height(14.dp))
        BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
            val wide = maxWidth >= 560.dp
            val playColumn: @Composable () -> Unit = {
                Column {
                    MediaDetailPlayButton(label = playLabel, filled = true, onClick = onPlay, tag = "detail_play_btn")
                    if (showRestart) {
                        Spacer(Modifier.height(10.dp))
                        MediaDetailPlayButton(
                            label = restartLabel,
                            filled = false,
                            onClick = onRestart,
                            tag = "detail_restart_btn"
                        )
                    }
                }
            }
            val infoColumn: @Composable (Modifier) -> Unit = { modifier ->
                Column(modifier = modifier) {
                    if (meta.isNotEmpty()) {
                        Text(
                            text = meta,
                            color = c.textSecondary,
                            style = filmlyTextStyle(13, FontWeight.Medium, lineHeight = 1.3),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    if (overview.isNotEmpty()) {
                        if (meta.isNotEmpty()) Spacer(Modifier.height(6.dp))
                        MediaDetailClampedOverview(text = overview, onShowFull = onShowFullOverview)
                    }
                }
            }
            if (!wide) {
                Column {
                    playColumn()
                    if (resumeProgress != null && progressLabel != null) {
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = "上次播放到 $progressLabel",
                            color = c.textMuted,
                            style = filmlyTextStyle(12)
                        )
                    }
                    if (meta.isNotEmpty() || overview.isNotEmpty()) {
                        Spacer(Modifier.height(14.dp))
                        infoColumn(Modifier.fillMaxWidth())
                    }
                }
            } else {
                Row(verticalAlignment = Alignment.Top) {
                    playColumn()
                    Spacer(Modifier.width(20.dp))
                    infoColumn(Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
private fun MediaDetailMetaChip(label: String, modifier: Modifier = Modifier) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(7.dp)
    Text(
        text = label,
        color = c.textSecondary,
        style = filmlyTextStyle(12, FontWeight.Medium),
        maxLines = 1,
        modifier = modifier
            .background(c.surface2, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            .padding(horizontal = 8.dp, vertical = 3.5.dp)
    )
}

/**
 * Flutter `_DetailIntro._playButton`：实心主色播放键（[filled]）或 `surface2` 描边的「从头播放」键；
 * [large] 为移动端的 48 高通栏样式。[onClick] 为 null 时呈禁用外观。
 */
@Composable
private fun MediaDetailPlayButton(
    label: String,
    filled: Boolean,
    onClick: (() -> Unit)?,
    modifier: Modifier = Modifier,
    large: Boolean = false,
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    val enabled = onClick != null
    val shape = RoundedCornerShape(if (large) 14.dp else 10.dp)
    val foreground = if (filled) c.onPrimary else c.textPrimary
    Row(
        modifier = modifier
            .filmlyTag(tag)
            .filmlyTapScale(onClick = onClick, pressedScale = 0.97f, role = Role.Button)
            .height(if (large) 48.dp else 40.dp)
            .then(
                if (filled) {
                    Modifier
                        .filmlyShadow(
                            listOf(
                                FilmlyShadow(
                                    Color.Black.copy(alpha = if (enabled) 0.20f else 0.05f),
                                    blurRadius = 14.dp,
                                    offsetY = 6.dp
                                )
                            ),
                            shape
                        )
                        .background(c.primary.copy(alpha = if (enabled) 1f else 0.45f), shape)
                } else {
                    Modifier
                        .background(c.surface2, shape)
                        .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                }
            )
            .padding(horizontal = if (large) 20.dp else 18.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = if (filled) Icons.Rounded.PlayArrow else Icons.Rounded.RestartAlt,
            contentDescription = null,
            tint = foreground,
            modifier = Modifier.size(if (large) 22.dp else 20.dp)
        )
        Spacer(Modifier.width(6.dp))
        Text(
            text = label,
            color = foreground,
            style = filmlyTextStyle(if (large) 15 else 13.5, FontWeight.Bold, letterSpacing = -0.2),
            maxLines = 1
        )
    }
}

/**
 * Flutter `_ActionIconButton`：[elevated] 为移动端 48×48、14 圆角的卡片式图标键（按压缩放 0.93）；
 * 否则是宽屏标题行里 40×40 的纯图标键。
 */
@Composable
private fun MediaDetailActionIconButton(
    icon: ImageVector,
    contentDescription: String,
    onClick: () -> Unit,
    tint: Color? = null,
    elevated: Boolean = false,
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    if (elevated) {
        Box(
            modifier = Modifier
                .filmlyTag(tag)
                .filmlyTapScale(onClick = onClick, pressedScale = 0.93f, role = Role.Button)
                .size(48.dp)
                .filmlyCardDecoration(radius = 14.dp),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = icon,
                contentDescription = contentDescription,
                tint = tint ?: c.textPrimary,
                modifier = Modifier.size(21.dp)
            )
        }
        return
    }
    Box(
        modifier = Modifier
            .filmlyTag(tag)
            .size(40.dp)
            .clip(CircleShape)
            .filmlyClickable(role = Role.Button, onClick = onClick),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = tint ?: c.textPrimary,
            modifier = Modifier.size(22.dp)
        )
    }
}

// ───────────────────────────── 两行简介 +「更多」 ─────────────────────────────

/**
 * Flutter `_ClampedOverview`：恰好两行的简介；被截断时第二行行尾是强调色的「更多」，点击打开完整简介。
 */
@Composable
internal fun MediaDetailClampedOverview(text: String, onShowFull: () -> Unit) {
    val c = FilmlyTheme.colors
    val bodyStyle = filmlyTextStyle(13, lineHeight = 1.55, color = c.textSecondary)
    val moreStyle = filmlyTextStyle(13, FontWeight.SemiBold, lineHeight = 1.55, color = c.accent)
    val measurer = rememberTextMeasurer()
    val density = LocalDensity.current

    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val maxWidthPx = constraints.maxWidth
        val overflows = remember(text, maxWidthPx, bodyStyle) {
            measurer.measure(
                text = text,
                style = bodyStyle,
                constraints = Constraints(maxWidth = maxWidthPx)
            ).lineCount > 2
        }
        if (!overflows) {
            Text(text = text, style = bodyStyle, maxLines = 2)
            return@BoxWithConstraints
        }

        val lineHeight = with(density) { remember(bodyStyle) { measurer.measure("占", bodyStyle).size.height }.toDp() }
        // 给第二行行尾的「更多」留出位置，正文淡入其中。
        val moreWidth = with(density) {
            remember(moreStyle) { measurer.measure("更多", moreStyle).size.width }.toDp()
        } + 2.dp

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(lineHeight * 2)
        ) {
            // 正文右侧留白，省略号不会压在「更多」下面。
            Text(
                text = text,
                style = bodyStyle,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(end = moreWidth)
            )
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = moreWidth - 8.dp)
                    .size(width = 28.dp, height = lineHeight)
                    .background(Brush.horizontalGradient(listOf(c.canvas.copy(alpha = 0f), c.canvas)))
            )
            Box(
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .height(lineHeight)
                    .filmlyTag("detail_overview_more")
                    .filmlyClickable(role = Role.Button, onClickLabel = "查看完整简介", onClick = onShowFull),
                contentAlignment = Alignment.CenterEnd
            ) {
                Text(text = "更多", style = moreStyle)
            }
        }
    }
}

/**
 * 完整简介（Flutter `_ClampedOverview._showFullOverview`）：移动端是最高 72% 屏高的底部弹层，宽屏是居中对话框。
 *
 * @param windowHeight 整窗高度（Flutter `MediaQuery.sizeOf(ctx).height`）
 */
@Composable
internal fun MediaDetailFullOverview(
    title: String,
    text: String,
    isMobile: Boolean,
    windowHeight: Dp,
    onDismiss: () -> Unit
) {
    val c = FilmlyTheme.colors
    if (isMobile) {
        MediaDetailBottomSheet(onDismiss = onDismiss) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .heightIn(max = windowHeight * 0.72f)
                    .padding(start = 20.dp, top = 10.dp, end = 20.dp, bottom = 20.dp)
            ) {
                MediaDetailSheetGrabber(Modifier.align(Alignment.CenterHorizontally))
                Spacer(Modifier.height(16.dp))
                Text(
                    text = title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(18, FontWeight.Bold)
                )
                Spacer(Modifier.height(12.dp))
                Text(
                    text = text,
                    color = c.textSecondary,
                    style = filmlyTextStyle(14.5, lineHeight = 1.68),
                    modifier = Modifier
                        .weight(1f, fill = false)
                        .verticalScroll(rememberScrollState())
                )
            }
        }
        return
    }

    // 宽屏：Material `AlertDialog` 的度量（24 内边距、标题下 16、动作行上 24）。
    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        val shape = RoundedCornerShape(16.dp)
        Column(
            modifier = Modifier
                .padding(horizontal = 40.dp, vertical = 24.dp)
                .widthIn(max = 528.dp)
                .background(c.surface1, shape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                .padding(24.dp)
        ) {
            Text(
                text = title,
                color = c.textPrimary,
                style = filmlyTextStyle(17, FontWeight.Bold)
            )
            Spacer(Modifier.height(16.dp))
            Text(
                text = text,
                color = c.textSecondary,
                style = filmlyTextStyle(14, lineHeight = 1.65),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = windowHeight * 0.5f)
                    .verticalScroll(rememberScrollState())
            )
            Spacer(Modifier.height(24.dp))
            Text(
                text = "关闭",
                color = c.accent,
                style = filmlyTextStyle(14, FontWeight.Medium, letterSpacing = 0.1),
                modifier = Modifier
                    .align(Alignment.End)
                    .clip(RoundedCornerShape(20.dp))
                    .filmlyClickable(role = Role.Button, onClick = onDismiss)
                    .padding(horizontal = 12.dp, vertical = 10.dp)
            )
        }
    }
}

// ───────────────────────────── 相关演员 ─────────────────────────────

/**
 * Flutter `_CastRow`：详情页「相关演员」横向圆形头像 + 姓名 + 角色栏。
 *
 * - 缓存命中或请求成功时渲染演员横向滚动列表（头像统一 w185 档）；
 * - 网络失败且无本地缓存时显示轻量占位「…… · 重试 / 去设置」；
 * - 未匹配 TMDB、或该条目确实无演员数据时隐藏；已匹配但未配置 TMDB Key 时提示去设置。
 */
@Composable
internal fun MediaDetailCastRow(
    state: AppState,
    castState: MediaDetailCastState,
    media: Media,
    tmdbApiKey: String,
    imageBaseUrl: String,
    onRetry: () -> Unit
) {
    val c = FilmlyTheme.colors
    val openConfig = { state.shellPush(AppDestination.Config) }

    if (castState is MediaDetailCastState.Failed) {
        val kind = castState.kind
        val isConfigIssue = kind == TmdbCreditsErrorKind.INVALID_API_KEY || kind == TmdbCreditsErrorKind.MISSING_API_KEY
        val message = when (kind) {
            TmdbCreditsErrorKind.TIMEOUT -> "连接 TMDB 超时 · 重试"
            TmdbCreditsErrorKind.NETWORK -> "网络请求失败 · 重试"
            TmdbCreditsErrorKind.INVALID_API_KEY -> "TMDB Key 无效 · 去设置"
            TmdbCreditsErrorKind.MISSING_API_KEY -> "配置 TMDB Key 查看演员 · 去设置"
            TmdbCreditsErrorKind.HTTP_ERROR -> "演员信息加载失败 · 重试"
        }
        MediaDetailCastStatusBanner(
            tag = if (isConfigIssue) "detail_cast_config_button" else "detail_cast_retry_button",
            icon = if (isConfigIssue) Icons.Rounded.Settings else Icons.Rounded.Refresh,
            label = message,
            onClick = if (isConfigIssue) openConfig else onRetry
        )
        return
    }

    val cast = (castState as? MediaDetailCastState.Loaded)?.cast ?: emptyList()
    if (cast.isEmpty()) {
        val needsApiKey = castState !is MediaDetailCastState.Loading &&
            media.tmdbId != null &&
            tmdbApiKey.trim().isEmpty()
        if (needsApiKey) {
            MediaDetailCastStatusBanner(
                tag = "detail_cast_config_button",
                icon = Icons.Rounded.VpnKey,
                label = "配置 TMDB Key 查看演员 · 去设置",
                onClick = openConfig
            )
        }
        return
    }

    val fontScale = LocalDensity.current.fontScale.coerceIn(1f, 2f)
    val rowHeight = 76.dp + 44.dp * fontScale

    Column(modifier = Modifier.padding(bottom = 28.dp)) {
        MediaDetailSectionTitle("相关演员")
        Spacer(Modifier.height(14.dp))
        LazyRow(
            modifier = Modifier
                .fillMaxWidth()
                .height(rowHeight)
                .filmlyBouncingOverscroll(Orientation.Horizontal),
            horizontalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            itemsIndexed(cast) { _, member ->
                MediaDetailCastItem(state = state, member = member, imageBaseUrl = imageBaseUrl)
            }
        }
    }
}

@Composable
private fun MediaDetailCastItem(state: AppState, member: TmdbCastMember, imageBaseUrl: String) {
    val c = FilmlyTheme.colors
    val profileUrl = remember(member.profileUrl, imageBaseUrl) {
        MediaDetailLibrary.castProfileUrl(member.profileUrl, imageBaseUrl)
    }
    val avatarPlaceholder: @Composable BoxScope.() -> Unit = {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(c.surface2),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Rounded.Person,
                contentDescription = null,
                tint = c.textMuted,
                modifier = Modifier.size(30.dp)
            )
        }
    }
    Column(
        modifier = Modifier
            .width(72.dp)
            .semantics(mergeDescendants = true) {
                contentDescription =
                    if (member.character.isNotEmpty()) "${member.name}，饰演 ${member.character}" else member.name
            },
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(
            modifier = Modifier
                .size(64.dp)
                .clip(CircleShape)
        ) {
            if (profileUrl == null) {
                avatarPlaceholder()
            } else {
                MediaDetailFallbackImage(
                    state = state,
                    candidates = listOf(profileUrl),
                    decodeWidthPx = CAST_AVATAR_DECODE_WIDTH,
                    modifier = Modifier.fillMaxSize(),
                    fallback = avatarPlaceholder
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(
            text = member.name,
            color = c.textPrimary,
            style = filmlyTextStyle(12, FontWeight.Medium),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = TextAlign.Center
        )
        if (member.character.isNotEmpty()) {
            Text(
                text = member.character,
                color = c.textMuted,
                style = filmlyTextStyle(11),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center
            )
        }
    }
}

/** 演员头像的解码宽度档位（物理像素，对应 Flutter `_avatarMemCacheWidth`）。 */
private const val CAST_AVATAR_DECODE_WIDTH = 240

@Composable
private fun MediaDetailCastStatusBanner(tag: String, icon: ImageVector, label: String, onClick: () -> Unit) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(12.dp)
    Column(modifier = Modifier.padding(bottom = 28.dp)) {
        MediaDetailSectionTitle("相关演员")
        Spacer(Modifier.height(12.dp))
        Row(
            modifier = Modifier
                .filmlyTag(tag)
                .filmlyTapScale(onClick = onClick, pressedScale = 0.98f, role = Role.Button)
                .background(c.surface2, shape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                .padding(horizontal = 14.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(imageVector = icon, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
            Text(
                text = label,
                color = c.textSecondary,
                style = filmlyTextStyle(13, FontWeight.SemiBold)
            )
        }
    }
}

/** 「相关演员」「相关推荐」的栏目标题：18 w700 字距 -0.3。 */
@Composable
internal fun MediaDetailSectionTitle(title: String) {
    Text(
        text = title,
        color = FilmlyTheme.colors.textPrimary,
        style = filmlyTextStyle(18, FontWeight.Bold, letterSpacing = -0.3)
    )
}

// ───────────────────────────── 相关推荐 ─────────────────────────────

/**
 * Flutter `_RelatedRecommendationsRow`：详情页「相关推荐」横向海报列表（同题材 / 高分影片），点击进入另一部作品的详情。
 * 没有推荐时整栏隐藏。
 */
@Composable
internal fun MediaDetailRelatedRow(
    state: AppState,
    related: List<Media>,
    imageBaseUrl: String,
    isMobile: Boolean
) {
    if (related.isEmpty()) return
    val fontScale = LocalDensity.current.fontScale.coerceIn(1f, 2f)
    val cardWidth = if (isMobile) 116.dp else 134.dp
    val rowHeight = (if (isMobile) 174.dp else 200.dp) + 46.dp * fontScale

    Column(modifier = Modifier.padding(bottom = 28.dp)) {
        MediaDetailSectionTitle("相关推荐")
        Spacer(Modifier.height(14.dp))
        LazyRow(
            modifier = Modifier
                .fillMaxWidth()
                .height(rowHeight)
                .filmlyBouncingOverscroll(Orientation.Horizontal),
            horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            itemsIndexed(related, key = { _, item -> item.id }) { _, item ->
                MediaPosterCard(
                    media = item,
                    state = state,
                    modifier = Modifier
                        .width(cardWidth)
                        .fillMaxHeight(),
                    imageBaseUrl = imageBaseUrl,
                    tag = "detail_related_card_${item.id}",
                    onClick = { state.shellPush(AppDestination.MediaDetail(item.id)) }
                )
            }
        }
    }
}
