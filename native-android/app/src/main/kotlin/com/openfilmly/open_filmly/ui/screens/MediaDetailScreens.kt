package com.openfilmly.open_filmly.ui.screens

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.compose.foundation.ScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ChevronLeft
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyErrorState
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

// ─────────────────────────────────────────────────────────────────────────────
// 作品详情页（移植自 lib/features/library/media_detail_page.dart；
// Swift 侧对应 MediaDetailViews.swift）：
// - 手机端：全出血顶图 + 渐变溶入画布 + 随滚动渐显的顶栏（`_MobileImmersiveDetailScaffold`）。
// - 平板宽屏：紧凑顶栏 + 可滚动正文（`_DetailTopBar`）。
// - 交互：播放 / 续播 / 从头播放 / 收藏 / 修正匹配 / 简介更多 / 季集切换 / 单集详情 / 演员 / 相关推荐。
// ─────────────────────────────────────────────────────────────────────────────

private sealed interface MediaDetailModal {
    data object Rematch : MediaDetailModal
    data class EpisodeSheet(val episode: Episode) : MediaDetailModal
    data object Overview : MediaDetailModal
}

private val SIDEBAR_WIDTH: Dp = 212.dp

/**
 * 作品详情页入口（电影 / 剧集）。
 * 保持 `(media, state, ui)` 签名与壳层 `ShellDestinations.kt` 兼容。
 */
@Composable
fun MediaDetailScreen(
    media: Media,
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val model = remember(media.id) { MediaDetailModel(mediaId = media.id, state = state, scope = scope) }

    var modal by remember(media.id) { mutableStateOf<MediaDetailModal?>(null) }
    var episodeToPlayAfterDismiss by remember(media.id) { mutableStateOf<Episode?>(null) }
    var wasPlaying by remember(media.id) { mutableStateOf(ui.playerTarget != null) }

    LaunchedEffect(media.id, ui.isReady) {
        model.start()
    }

    LaunchedEffect(ui.playerTarget) {
        val nowPlaying = ui.playerTarget != null
        if (wasPlaying && !nowPlaying) {
            model.refreshProgress()
        }
        wasPlaying = nowPlaying
    }

    LaunchedEffect(ui.config.tmdbApiKey, ui.config.tmdbImageBaseUrl) {
        model.onConfigChanged(ui.config.tmdbApiKey, ui.config.tmdbImageBaseUrl)
    }

    val libraryRevision = state.libraryData.revision
    LaunchedEffect(libraryRevision) {
        model.onLibraryRevisionChanged(libraryRevision)
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
    ) {
        val contentWidth = maxWidth
        val windowHeight = maxHeight
        val isMobile = FilmlyTheme.isMobileLayout

        when (val phase = model.phase) {
            MediaDetailPhase.Loading -> {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    FilmlyLoadingIndicator()
                }
            }

            is MediaDetailPhase.Failed -> {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .statusBarsPadding(),
                    contentAlignment = Alignment.Center
                ) {
                    FilmlyErrorState(
                        message = "加载详情失败：${phase.message}",
                        onRetry = { model.retry() }
                    )
                }
            }

            MediaDetailPhase.Missing -> {
                MediaDetailNotFoundView(
                    isMobile = isMobile,
                    onBack = { state.shellGoBack() }
                )
            }

            MediaDetailPhase.Loaded -> {
                val activeMedia = model.media ?: media
                MediaDetailLoadedContent(
                    media = activeMedia,
                    model = model,
                    state = state,
                    ui = ui,
                    isMobile = isMobile,
                    contentWidth = contentWidth,
                    onBack = { state.shellGoBack() },
                    onOpenModal = { modal = it }
                )
            }
        }

        val currentMedia = model.media ?: media
        when (val activeModal = modal) {
            null -> Unit

            MediaDetailModal.Overview -> {
                MediaDetailFullOverview(
                    title = currentMedia.title,
                    text = currentMedia.overview?.trim().orEmpty(),
                    isMobile = isMobile,
                    windowHeight = windowHeight,
                    onDismiss = { modal = null }
                )
            }

            is MediaDetailModal.EpisodeSheet -> {
                MediaDetailEpisodeSheet(
                    episode = activeModal.episode,
                    show = currentMedia,
                    model = model,
                    state = state,
                    imageBaseUrl = ui.config.tmdbImageBaseUrl,
                    windowHeight = windowHeight,
                    onDismiss = {
                        modal = null
                        val pending = episodeToPlayAfterDismiss
                        if (pending != null) {
                            episodeToPlayAfterDismiss = null
                            model.playEpisode(pending)
                        }
                    },
                    onPlay = {
                        episodeToPlayAfterDismiss = activeModal.episode
                    }
                )
            }

            MediaDetailModal.Rematch -> {
                MediaDetailRematchDialog(
                    media = currentMedia,
                    state = state,
                    isMobile = isMobile,
                    windowHeight = windowHeight,
                    onClose = { modal = null },
                    onMatched = { model.reloadAfterRematch() }
                )
            }
        }
    }
}

@Composable
private fun MediaDetailNotFoundView(
    isMobile: Boolean,
    onBack: () -> Unit
) {
    val c = FilmlyTheme.colors
    val backShape = if (isMobile) CircleShape else RoundedCornerShape(11.dp)
    Column(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .padding(start = 32.dp, top = 28.dp, end = 32.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(38.dp)
                    .filmlyTag("detail_back_btn")
                    .filmlyTapScale(onClick = onBack, pressedScale = 0.92f, role = Role.Button)
                    .filmlyShadow(c.cardShadow, backShape)
                    .background(c.surface1, backShape)
                    .border(FilmlyColors.borderWidth, c.borderSubtle, backShape),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.ChevronLeft,
                    contentDescription = "返回",
                    tint = c.textPrimary,
                    modifier = Modifier.size(22.dp)
                )
            }
            Spacer(Modifier.width(12.dp))
            Text(
                text = "媒体详情",
                color = c.textPrimary,
                style = filmlyTextStyle(26, FontWeight.ExtraBold, lineHeight = 1.12, letterSpacing = -0.7),
                modifier = Modifier.weight(1f)
            )
        }
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = "未找到该媒体",
                color = c.textSecondary,
                style = filmlyTextStyle(14)
            )
        }
    }
}

@Composable
private fun MediaDetailLoadedContent(
    media: Media,
    model: MediaDetailModel,
    state: AppState,
    ui: AppUiSnapshot,
    isMobile: Boolean,
    contentWidth: Dp,
    onBack: () -> Unit,
    onOpenModal: (MediaDetailModal) -> Unit
) {
    val density = LocalDensity.current
    val topInset = with(density) { WindowInsets.statusBars.getTop(this).toDp() }
    val scrollState = rememberScrollState()

    val body: @Composable (Modifier) -> Unit = { bodyModifier ->
        MediaDetailScrollBody(
            media = media,
            model = model,
            state = state,
            ui = ui,
            isMobile = isMobile,
            contentWidth = contentWidth,
            topInset = if (isMobile) topInset else 0.dp,
            scrollState = scrollState,
            modifier = bodyModifier,
            onOpenModal = onOpenModal
        )
    }

    if (isMobile) {
        val hasArtwork = remember(media.backdropPath, media.posterPath) {
            !(media.backdropPath.isNullOrBlank() && media.posterPath.isNullOrBlank())
        }
        MediaDetailMobileImmersiveScaffold(
            title = media.title,
            hasArtwork = hasArtwork,
            scrollState = scrollState,
            onBack = onBack,
            content = { body(Modifier.fillMaxSize()) }
        )
    } else {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
        ) {
            MediaDetailDesktopTopBar(title = media.title, onBack = onBack)
            body(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
            )
        }
    }
}

@Composable
private fun MediaDetailScrollBody(
    media: Media,
    model: MediaDetailModel,
    state: AppState,
    ui: AppUiSnapshot,
    isMobile: Boolean,
    contentWidth: Dp,
    topInset: Dp,
    scrollState: ScrollState,
    modifier: Modifier = Modifier,
    onOpenModal: (MediaDetailModal) -> Unit
) {
    val c = FilmlyTheme.colors
    val pagePad = if (isMobile) 16.dp else 32.dp
    val windowWidth = contentWidth + if (state.usesSidebarLayout) SIDEBAR_WIDTH else 0.dp
    val backdrop = media.backdropPath?.takeIf { it.isNotEmpty() } ?: media.posterPath
    val playable = media.fullPath?.takeIf { it.isNotEmpty() } ?: media.path
    val seasons = model.seasons
    val displayPath = remember(media, seasons) {
        MediaDetailLibrary.displaySourcePath(media, seasons)
    }
    val progress = model.progress
    val imageBaseUrl = ui.config.tmdbImageBaseUrl

    Column(
        modifier = modifier
            .filmlyBouncingOverscroll()
            .verticalScroll(scrollState)
    ) {
        MediaDetailCoverWithIntro(
            state = state,
            backdrop = backdrop,
            poster = media.posterPath,
            imageBaseUrl = imageBaseUrl,
            isMobile = isMobile,
            windowWidth = windowWidth,
            topInset = topInset
        ) {
            MediaDetailIntro(
                media = media,
                resumeProgress = model.resumeProgress,
                progressDurationMs = progress?.durationMs,
                completed = progress?.completed == true,
                progressLabel = progress?.progressLabel,
                isMobile = isMobile,
                onPlay = if (playable.isEmpty()) null else { { model.play(restart = false) } },
                onRestart = if (playable.isEmpty()) null else { { model.play(restart = true) } },
                onToggleFavorite = { model.toggleFavorite() },
                onReMatch = { onOpenModal(MediaDetailModal.Rematch) },
                onShowFullOverview = { onOpenModal(MediaDetailModal.Overview) }
            )
        }

        if (media.type == MediaType.TV) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = pagePad, top = 12.dp, end = pagePad, bottom = 28.dp)
            ) {
                when (val sState = model.seasonsState) {
                    MediaDetailSeasonsState.Loading -> {
                        Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                            FilmlyLoadingIndicator()
                        }
                    }

                    is MediaDetailSeasonsState.Failed -> {
                        FilmlyErrorState(
                            message = "加载剧集列表失败：${sState.message}",
                            compact = true,
                            onRetry = { model.retrySeasons() }
                        )
                    }

                    is MediaDetailSeasonsState.Loaded -> {
                        if (sState.seasons.isEmpty()) {
                            FilmlyCard(
                                modifier = Modifier.fillMaxWidth(),
                                radius = 14.dp,
                                padding = PaddingValues(20.dp)
                            ) {
                                Text(
                                    text = "暂无剧集数据。扫描包含 S01E01 等命名的文件后，剧集将自动出现在这里。",
                                    color = c.textSecondary,
                                    style = filmlyTextStyle(14, lineHeight = 1.5)
                                )
                            }
                        } else {
                            MediaDetailSeasonBrowser(
                                seasons = sState.seasons,
                                show = media,
                                model = model,
                                state = state,
                                imageBaseUrl = imageBaseUrl,
                                isMobile = isMobile,
                                onPlay = { ep -> model.playEpisode(ep) },
                                onShowDetails = { ep -> onOpenModal(MediaDetailModal.EpisodeSheet(ep)) }
                            )
                        }
                    }
                }
            }
        } else {
            Spacer(Modifier.height(12.dp))
        }

        Box(modifier = Modifier.padding(horizontal = pagePad)) {
            MediaDetailCastRow(
                state = state,
                castState = model.castState,
                media = media,
                tmdbApiKey = ui.config.tmdbApiKey,
                imageBaseUrl = imageBaseUrl,
                onRetry = { model.retryCast() }
            )
        }

        Box(modifier = Modifier.padding(horizontal = pagePad)) {
            MediaDetailRelatedRow(
                state = state,
                related = model.related,
                imageBaseUrl = imageBaseUrl,
                isMobile = isMobile
            )
        }

        Column(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (isMobile) Modifier.navigationBarsPadding() else Modifier)
                .padding(
                    start = pagePad,
                    top = 0.dp,
                    end = pagePad,
                    bottom = FilmlyMetrics.bottomScrollClearance(isMobile)
                )
        ) {
            if (displayPath.isNotEmpty()) {
                MediaDetailInfoBlock("片源路径", displayPath)
            }
            val hash = media.fileHash
            if (!hash.isNullOrEmpty()) {
                if (displayPath.isNotEmpty()) Spacer(Modifier.height(16.dp))
                MediaDetailInfoBlock("文件哈希", hash)
            }
        }
    }
}

@Composable
private fun MediaDetailInfoBlock(label: String, value: String) {
    val c = FilmlyTheme.colors
    Column(modifier = Modifier.fillMaxWidth()) {
        Text(
            text = label,
            color = c.textMuted,
            style = filmlyTextStyle(12, FontWeight.SemiBold)
        )
        Spacer(Modifier.height(6.dp))
        SelectionContainer {
            Text(
                text = value,
                color = c.textSecondary,
                style = filmlyTextStyle(13, lineHeight = 1.4)
            )
        }
    }
}

// ───────────────────────────── 移动端沉浸式容器 + 顶栏 ─────────────────────────────

/**
 * Flutter `_MobileImmersiveDetailScaffold`：
 * 顶部全出血封面时返回键透明悬浮；向下滚动后平滑过渡为半透明导航栏与居中片名，避免返回键压住正文。
 */
@Composable
private fun MediaDetailMobileImmersiveScaffold(
    title: String,
    hasArtwork: Boolean,
    scrollState: ScrollState,
    onBack: () -> Unit,
    content: @Composable () -> Unit
) {
    val c = FilmlyTheme.colors
    val density = LocalDensity.current
    val collapse = remember(scrollState.value, density, hasArtwork) {
        if (!hasArtwork) {
            1f
        } else {
            val scrollDp = with(density) { scrollState.value.toDp().value }
            ((scrollDp - 24f) / 64f).coerceIn(0f, 1f)
        }
    }

    MediaDetailStatusBarEffect(isDarkTheme = c.isDark, collapse = collapse)

    Box(modifier = Modifier.fillMaxSize()) {
        content()

        // 顶栏本体留在安全区内，底色向上延伸盖住状态栏区域，避免正文中段按钮滑入状态栏造成遮挡。
        Column(
            modifier = Modifier
                .align(Alignment.TopCenter)
                .fillMaxWidth()
                .background(
                    Brush.verticalGradient(
                        colors = listOf(
                            Color.Black.copy(alpha = 0.42f * (1f - collapse)),
                            Color.Transparent
                        )
                    )
                )
                .background(c.canvas.copy(alpha = 0.97f * collapse))
                .drawBehind {
                    if (collapse > 0.01f) {
                        val y = size.height - 0.3.dp.toPx()
                        drawLine(
                            color = c.divider.copy(alpha = collapse),
                            start = Offset(0f, y),
                            end = Offset(size.width, y),
                            strokeWidth = 0.6.dp.toPx()
                        )
                    }
                }
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .statusBarsPadding()
                    .padding(start = 12.dp, top = 6.dp, end = 12.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                val buttonBg = lerp(Color.Black.copy(alpha = 0.42f), c.surface1.copy(alpha = 0.94f), collapse)
                val buttonBorder = lerp(Color.White.copy(alpha = 0.18f), c.borderSubtle, collapse)
                val iconColor = lerp(Color.White, c.textPrimary, collapse)

                Box(
                    modifier = Modifier
                        .size(38.dp)
                        .filmlyTag("detail_back_btn")
                        .filmlyTapScale(onClick = onBack, pressedScale = 0.92f, role = Role.Button)
                        .clip(CircleShape)
                        .background(buttonBg, CircleShape)
                        .border(0.8.dp, buttonBorder, CircleShape),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ChevronLeft,
                        contentDescription = "返回",
                        tint = iconColor,
                        modifier = Modifier.size(26.dp)
                    )
                }

                Spacer(Modifier.width(10.dp))

                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(38.dp),
                    contentAlignment = Alignment.Center
                ) {
                    if (collapse > 0.01f) {
                        Text(
                            text = title,
                            color = c.textPrimary.copy(alpha = collapse),
                            style = filmlyTextStyle(16.5, FontWeight.Bold, letterSpacing = -0.25),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            textAlign = TextAlign.Center
                        )
                    }
                }

                Spacer(Modifier.width(48.dp))
            }
        }
    }
}

@Composable
private fun MediaDetailDesktopTopBar(
    title: String,
    onBack: () -> Unit
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 4.dp, top = 4.dp, end = 12.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(40.dp)
                .clip(CircleShape)
                .filmlyTag("detail_back_btn")
                .filmlyClickable(role = Role.Button, onClickLabel = "返回", onClick = onBack),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Rounded.ChevronLeft,
                contentDescription = "返回",
                tint = c.textPrimary,
                modifier = Modifier.size(28.dp)
            )
        }
        Text(
            text = title,
            color = c.textPrimary,
            style = filmlyTextStyle(17, FontWeight.SemiBold, letterSpacing = -0.2),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f)
        )
    }
}

@Composable
private fun MediaDetailStatusBarEffect(isDarkTheme: Boolean, collapse: Float) {
    val view = LocalView.current
    val activity = LocalContext.current.findDetailActivity() ?: return
    val lightIconsOnLightCanvas = !isDarkTheme && collapse > 0.5f
    DisposableEffect(activity, lightIconsOnLightCanvas, isDarkTheme) {
        val controller = WindowCompat.getInsetsController(activity.window, view)
        controller.isAppearanceLightStatusBars = lightIconsOnLightCanvas
        onDispose {
            controller.isAppearanceLightStatusBars = !isDarkTheme
        }
    }
}

private tailrec fun Context.findDetailActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findDetailActivity()
    else -> null
}
