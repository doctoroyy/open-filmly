package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Sort
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.VideoLibrary
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.state.libraryContinueWatching
import com.openfilmly.open_filmly.state.libraryIsInitialLoading
import com.openfilmly.open_filmly.state.resumePlayback
import com.openfilmly.open_filmly.state.retryLibraryLoad
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyErrorState
import com.openfilmly.open_filmly.ui.design.FilmlyHaptics
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.design.FilmlyPlatform
import com.openfilmly.open_filmly.ui.design.FilmlySearchField
import com.openfilmly.open_filmly.ui.design.FilmlyShadow
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyCardDecoration
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.math.floor

// ─────────────────────────────────────────────────────────────────────────────
// 分类海报墙 / 我的收藏 / 最近播放（逐 widget 移植自 Flutter
// `lib/features/library/library_page.dart`、`favorites_page.dart`、`recent_page.dart`
// 与 `lib/widgets/responsive_media_grid.dart`）。
// ─────────────────────────────────────────────────────────────────────────────

// ───────────────────────────── 分类海报墙 ─────────────────────────────

/** 分类海报墙页面：页内搜索 + 排序，三列起的自适应紧凑海报墙。按互斥货架浏览。 */
@Composable
fun LibraryShelfGridScreen(shelf: LibraryShelf, state: AppState) {
    LibraryBrowsePage(shelf = shelf, type = null, customTitle = null, state = state)
}

/** 按数据库 `type` 列浏览（对应 Flutter `LibraryPage(type:)`，例如「未分类」）。 */
@Composable
fun LibraryTypeGridScreen(type: MediaType, state: AppState, customTitle: String? = null) {
    LibraryBrowsePage(shelf = null, type = type, customTitle = customTitle, state = state)
}

@Composable
private fun LibraryBrowsePage(shelf: LibraryShelf?, type: MediaType?, customTitle: String?, state: AppState) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyPlatform.isMobile
    val title = customTitle ?: shelf?.label ?: when (type) {
        MediaType.MOVIE -> "电影"
        MediaType.TV -> "剧集"
        MediaType.UNKNOWN -> "未分类"
        null -> "媒体库"
    }
    val scope = rememberCoroutineScope()
    val view = LocalView.current

    var searchTerm by rememberSaveable { mutableStateOf("") }
    var sort by rememberSaveable { mutableStateOf(MediaSort.TITLE) }
    var showSortSheet by remember { mutableStateOf(false) }

    val revision = state.libraryData.revision
    // 首帧同步取数，避免每次进页面闪一下加载态；之后的搜索 / 排序 / 库变更在后台线程重算。
    var items by remember {
        val snapshot = state.librarySnapshot
        mutableStateOf(
            if (snapshot.isLoaded) snapshot.browse(type = type, shelf = shelf, searchTerm = searchTerm, sort = sort) else null
        )
    }
    LaunchedEffect(revision, searchTerm, sort) {
        val snapshot = state.librarySnapshot
        items = if (!snapshot.isLoaded) {
            null
        } else {
            withContext(Dispatchers.Default) {
                snapshot.browse(type = type, shelf = shelf, searchTerm = searchTerm, sort = sort)
            }
        }
    }
    val gridState = rememberLazyGridState()
    // 换了搜索词或排序方式：结果集变了，回到顶部（首次进入 / 状态恢复时不动）。
    LaunchedEffect(gridState) {
        snapshotFlow { searchTerm to sort }.drop(1).collect { gridState.scrollToItem(0) }
    }

    LibraryPageScaffold(
        title = title,
        subtitle = items?.let { "共 ${it.size} 部" } ?: "正在整理内容",
        state = state,
        backTag = "library_back_btn"
    ) {
        Spacer(Modifier.height(if (isMobile) 14.dp else 22.dp))
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            FilmlySearchField(
                value = searchTerm,
                onValueChange = { searchTerm = it },
                hintText = "搜索$title...",
                modifier = Modifier.weight(1f),
                tag = "library_search_field"
            )
            Spacer(Modifier.width(if (isMobile) 8.dp else 14.dp))
            // 排序入口：点按弹出底部操作表。
            Row(
                modifier = Modifier
                    .filmlyTag("library_sort_button")
                    .filmlyTapScale(
                        onClick = {
                            FilmlyHaptics.selectionClick(view)
                            showSortSheet = true
                        },
                        pressedScale = 0.95f,
                        role = Role.Button
                    )
                    .height(44.dp)
                    .filmlyCardDecoration(radius = 14.dp)
                    .padding(horizontal = 12.dp)
                    .semantics { contentDescription = "排序方式：${sort.label}" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.Sort,
                    contentDescription = null,
                    tint = c.textSecondary,
                    modifier = Modifier.size(16.dp)
                )
                Spacer(Modifier.width(5.dp))
                Text(
                    text = sort.label,
                    color = c.textPrimary,
                    style = filmlyTextStyle(13, FontWeight.SemiBold),
                    maxLines = 1
                )
            }
        }
        Spacer(Modifier.height(if (isMobile) 14.dp else 20.dp))

        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
        ) {
            val loadError = state.libraryData.loadError
            val current = items
            when {
                current == null && loadError != null -> FilmlyErrorState(
                    message = "加载失败：$loadError",
                    modifier = Modifier.align(Alignment.Center),
                    onRetry = { scope.launch { state.retryLibraryLoad() } }
                )

                current == null -> FilmlyLoadingIndicator(modifier = Modifier.align(Alignment.Center))

                current.isEmpty() && searchTerm.trim().isEmpty() -> LibraryEmptyShelf(
                    title = title,
                    onAddSource = { state.shellGo(ShellRootItem.Sources) }
                )

                current.isEmpty() -> LibraryEmptySearch(searchTerm = searchTerm)

                else -> Column(modifier = Modifier.fillMaxSize()) {
                    if (searchTerm.trim().isNotEmpty()) {
                        Text(
                            text = "找到 ${current.size} 部",
                            color = c.textMuted,
                            style = filmlyTextStyle(12.5, FontWeight.Medium),
                            modifier = Modifier.filmlyTag("library_result_count")
                        )
                        Spacer(Modifier.height(12.dp))
                    }
                    LibraryPosterGrid(
                        items = current,
                        state = state,
                        isMobile = isMobile,
                        gridState = gridState,
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth(),
                        tagFor = { "library_media_${it.title}" }
                    )
                }
            }
        }
    }

    if (showSortSheet) {
        LibraryActionSheet(
            title = "排序方式",
            actions = MediaSort.entries.map { option ->
                LibraryActionSheetAction(
                    label = if (option == sort) "${option.label} ✓" else option.label,
                    isDefault = option == sort,
                    tag = "library_sort_${option.rawValue}",
                    onClick = { sort = option }
                )
            },
            onDismiss = { showSortSheet = false }
        )
    }
}

@Composable
private fun BoxScope.LibraryEmptyShelf(title: String, onAddSource: () -> Unit) {
    val c = FilmlyTheme.colors
    Column(modifier = Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
        FilmlyCard(radius = 24.dp, padding = PaddingValues(22.dp)) {
            Icon(
                imageVector = Icons.Outlined.VideoLibrary,
                contentDescription = null,
                tint = c.textMuted,
                modifier = Modifier.size(32.dp)
            )
        }
        Spacer(Modifier.height(18.dp))
        Text(
            text = "还没有${title}内容",
            color = c.textPrimary,
            style = filmlyTextStyle(19, FontWeight.Bold, letterSpacing = -0.4),
            textAlign = TextAlign.Center
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = "添加来源并扫描后，内容将自动出现",
            color = c.textSecondary,
            style = filmlyTextStyle(13.5),
            textAlign = TextAlign.Center
        )
        Spacer(Modifier.height(22.dp))
        FilmlyButton(
            text = "添加来源",
            onClick = onAddSource,
            variant = FilmlyButtonVariant.PRIMARY,
            icon = Icons.Rounded.Add,
            tag = "library_empty_add_source"
        )
    }
}

@Composable
private fun BoxScope.LibraryEmptySearch(searchTerm: String) {
    val c = FilmlyTheme.colors
    Column(modifier = Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
        FilmlyCard(radius = 22.dp, padding = PaddingValues(19.dp)) {
            Icon(
                imageVector = Icons.Rounded.SearchOff,
                contentDescription = null,
                tint = c.textMuted,
                modifier = Modifier.size(30.dp)
            )
        }
        Spacer(Modifier.height(16.dp))
        Text(
            text = "未找到 “$searchTerm” 的相关内容",
            color = c.textSecondary,
            style = filmlyTextStyle(14),
            textAlign = TextAlign.Center
        )
    }
}

// ───────────────────────────── 我的收藏 ─────────────────────────────

/** 我的收藏海报墙。 */
@Composable
fun LibraryFavoritesScreen(state: AppState) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyPlatform.isMobile
    val scope = rememberCoroutineScope()
    val snapshot = state.librarySnapshot
    val favorites = snapshot.favorites

    LibraryPageScaffold(
        title = "我的收藏",
        subtitle = if (favorites.isEmpty()) "收藏喜欢的影片，方便随时回看。" else "共 ${favorites.size} 部",
        state = state,
        backTag = "favorites_back_btn"
    ) {
        Spacer(Modifier.height(if (isMobile) 16.dp else 24.dp))
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
        ) {
            val loadError = state.libraryData.loadError
            when {
                !snapshot.isLoaded && loadError != null -> FilmlyErrorState(
                    message = "加载失败：$loadError",
                    modifier = Modifier.align(Alignment.Center),
                    onRetry = { scope.launch { state.retryLibraryLoad() } }
                )

                state.libraryIsInitialLoading -> FilmlyLoadingIndicator(modifier = Modifier.align(Alignment.Center))

                favorites.isEmpty() -> Column(
                    modifier = Modifier.align(Alignment.Center),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    FilmlyCard(radius = 24.dp, padding = PaddingValues(22.dp)) {
                        Icon(
                            imageVector = Icons.Rounded.FavoriteBorder,
                            contentDescription = null,
                            tint = c.accent,
                            modifier = Modifier.size(32.dp)
                        )
                    }
                    Spacer(Modifier.height(18.dp))
                    Text(
                        text = "还没有收藏",
                        color = c.textPrimary,
                        style = filmlyTextStyle(19, FontWeight.Bold, letterSpacing = -0.4)
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = "在影片详情页点击 ♥ 即可收藏。",
                        color = c.textSecondary,
                        style = filmlyTextStyle(13.5),
                        textAlign = TextAlign.Center
                    )
                }

                else -> LibraryPosterGrid(
                    items = favorites,
                    state = state,
                    isMobile = isMobile,
                    modifier = Modifier.fillMaxSize(),
                    tagFor = { "favorite_media_${it.id}" }
                )
            }
        }
    }
}

// ───────────────────────────── 最近播放 ─────────────────────────────

/** 最近播放列表页：点击卡片直接续播，点击右侧信息按钮进入影片详情。 */
@Composable
fun LibraryRecentScreen(state: AppState) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyPlatform.isMobile
    val scope = rememberCoroutineScope()
    val isLoading = state.libraryIsInitialLoading
    val items = state.libraryContinueWatching
    val imageBaseUrl = rememberLibraryImageBaseUrl(state)

    LibraryPageScaffold(
        title = "最近播放",
        subtitle = when {
            isLoading -> "正在加载观看记录"
            items.isEmpty() -> "暂无观看记录"
            else -> "共 ${items.size} 部"
        },
        state = state,
        backTag = "recent_back_btn"
    ) {
        Spacer(Modifier.height(if (isMobile) 16.dp else 24.dp))
        BoxWithConstraints(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
        ) {
            val loadError = state.libraryData.loadError
            when {
                !state.librarySnapshot.isLoaded && loadError != null -> FilmlyErrorState(
                    message = "加载失败：$loadError",
                    modifier = Modifier.align(Alignment.Center),
                    onRetry = { scope.launch { state.retryLibraryLoad() } }
                )

                isLoading -> FilmlyLoadingIndicator(modifier = Modifier.align(Alignment.Center))

                items.isEmpty() -> Column(
                    modifier = Modifier.align(Alignment.Center),
                    horizontalAlignment = Alignment.CenterHorizontally
                ) {
                    Box(
                        modifier = Modifier
                            .size(76.dp)
                            .filmlyCardDecoration(radius = 24.dp, color = c.surface2),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.History,
                            contentDescription = null,
                            tint = c.textMuted,
                            modifier = Modifier.size(32.dp)
                        )
                    }
                    Spacer(Modifier.height(18.dp))
                    Text(
                        text = "还没有观看记录",
                        color = c.textPrimary,
                        style = filmlyTextStyle(19, FontWeight.Bold, letterSpacing = -0.4)
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = "开始播放任意影片后，这里会自动保存你的续播进度。",
                        color = c.textSecondary,
                        style = filmlyTextStyle(13.5),
                        textAlign = TextAlign.Center
                    )
                }

                else -> {
                    val columns = if (maxWidth >= 900.dp) 3 else if (maxWidth >= 560.dp) 2 else 1
                    val card: @Composable (ContinueWatchingItem) -> Unit = { item ->
                        LibraryRecentCard(
                            item = item,
                            state = state,
                            imageBaseUrl = imageBaseUrl,
                            onPlay = { state.resumePlayback(item) },
                            onDetail = { state.shellPush(AppDestination.MediaDetail(item.media.id)) }
                        )
                    }
                    if (columns == 1) {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxSize()
                                .filmlyBouncingOverscroll(),
                            contentPadding = PaddingValues(bottom = 32.dp),
                            verticalArrangement = Arrangement.spacedBy(16.dp)
                        ) {
                            items(items, key = { it.media.id }) { card(it) }
                        }
                    } else {
                        // Flutter 这里用固定 1.38 宽高比的网格，卡片在窄列里会被裁掉标题行；改为按内容自适应高度。
                        LazyVerticalGrid(
                            columns = GridCells.Fixed(columns),
                            modifier = Modifier
                                .fillMaxSize()
                                .filmlyBouncingOverscroll(),
                            contentPadding = PaddingValues(bottom = 32.dp),
                            horizontalArrangement = Arrangement.spacedBy(16.dp),
                            verticalArrangement = Arrangement.spacedBy(16.dp)
                        ) {
                            items(items, key = { it.media.id }) { card(it) }
                        }
                    }
                }
            }
        }
    }
}

/** 最近播放卡片：16:9 剧照 + 进度，底部标题行带「查看详情」按钮。 */
@Composable
private fun LibraryRecentCard(
    item: ContinueWatchingItem,
    state: AppState,
    imageBaseUrl: String,
    onPlay: () -> Unit,
    onDetail: () -> Unit
) {
    val c = FilmlyTheme.colors
    val media = item.media
    val fraction = item.progress.fractionWatched.toFloat().coerceIn(0f, 1f)
    val shape = RoundedCornerShape(16.dp)
    val year = media.year
    Column(
        modifier = Modifier
            .filmlyTag("recent_card_${media.id}")
            .filmlyTapScale(onClick = onPlay, pressedScale = 0.98f)
            .fillMaxWidth()
            .filmlyCardDecoration(radius = 16.dp)
            .clip(shape)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(16f / 9f)
        ) {
            val backdrop = media.backdropPath?.trim().orEmpty()
            val artworkPath = backdrop.ifEmpty { media.posterPath?.trim().orEmpty() }
            LibraryArtworkImage(
                candidates = listOf(LibraryArtworkSource.resolve(artworkPath, LibraryTmdbImageSize.W780, imageBaseUrl)),
                diskCache = state.imageCache,
                decodeWidthPx = LibraryArtworkSource.BACKDROP_THUMB_DECODE_WIDTH,
                modifier = Modifier.fillMaxSize(),
                placeholder = {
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
                            imageVector = if (media.type == MediaType.TV) Icons.Rounded.Tv else Icons.Rounded.Movie,
                            contentDescription = null,
                            tint = c.textMuted.copy(alpha = 0.65f),
                            modifier = Modifier.size(36.dp)
                        )
                    }
                }
            )
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            0.45f to Color.Transparent,
                            1f to Color.Black.copy(alpha = 0.56f)
                        )
                    )
            )
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 12.dp, bottom = 14.dp)
                    .size(34.dp)
                    .filmlyShadow(
                        listOf(FilmlyShadow(Color.Black.copy(alpha = 0.32f), blurRadius = 10.dp, offsetY = 3.dp)),
                        CircleShape
                    )
                    .background(c.accent, CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.PlayArrow,
                    contentDescription = null,
                    tint = c.onAccent,
                    modifier = Modifier.size(22.dp)
                )
            }
            Text(
                text = item.progress.progressLabel,
                color = Color.White,
                style = filmlyTextStyle(11.5, FontWeight.SemiBold),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = 12.dp, bottom = 16.dp)
                    .background(Color.Black.copy(alpha = 0.58f), RoundedCornerShape(6.dp))
                    .padding(horizontal = 8.dp, vertical = 3.dp)
            )
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .fillMaxWidth()
                    .height(3.5.dp)
                    .background(Color.White.copy(alpha = 0.25f))
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxHeight()
                        .fillMaxWidth(fraction)
                        .background(c.accent)
                )
            }
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 14.dp, top = 10.dp, end = 8.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = media.title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(15, FontWeight.Bold, letterSpacing = -0.2),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                if (year.isNotEmpty()) {
                    Spacer(Modifier.height(2.dp))
                    Text(
                        text = "${if (media.type == MediaType.TV) "电视剧" else "电影"} · $year",
                        color = c.textMuted,
                        style = filmlyTextStyle(12),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            // Material `IconButton`：48dp 点击区、20dp 图标。
            Box(
                modifier = Modifier
                    .filmlyTag("recent_detail_${media.id}")
                    .size(48.dp)
                    .clip(CircleShape)
                    .filmlyClickable(role = Role.Button, onClickLabel = "查看详情", onClick = onDetail),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Outlined.Info,
                    contentDescription = "查看详情",
                    tint = c.textSecondary,
                    modifier = Modifier.size(20.dp)
                )
            }
        }
    }
}

// ───────────────────────────── 页面骨架 ─────────────────────────────

/**
 * 二级页面骨架：画布底色 + 自绘大标题头栏（带返回圆键）+ 内容区。
 * 对应 Flutter 各页的 `Scaffold > SafeArea > Padding(hPad, 12, hPad, 0) > Column`
 *（`Scaffold` 默认在软键盘弹出时收缩内容区，这里用 `safeDrawing` 一并避让）。
 */
@Composable
private fun LibraryPageScaffold(
    title: String,
    subtitle: String,
    state: AppState,
    backTag: String,
    content: @Composable ColumnScope.() -> Unit
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyPlatform.isMobile
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.safeDrawing)
            .padding(start = hPad, top = if (isMobile) 12.dp else 26.dp, end = hPad)
    ) {
        FilmlyPageHeader(
            title = title,
            subtitle = subtitle,
            onBack = { state.shellGoBack() },
            backTag = backTag
        )
        content()
    }
}

// ───────────────────────────── 响应式海报网格 ─────────────────────────────

/** Flutter `ResponsiveMediaGrid.calculateColumnCount`：列数 = clamp(⌊(宽 + 间距) / (目标宽 + 间距)⌋, 最小列数, 最大列数)。 */
fun libraryPosterGridColumnCount(
    width: Dp,
    targetItemWidth: Dp = 160.dp,
    spacing: Dp = 16.dp,
    minColumns: Int = 2,
    maxColumns: Int = 8
): Int {
    if (width <= 0.dp) return minColumns
    val raw = floor((width.value + spacing.value) / (targetItemWidth.value + spacing.value)).toInt()
    return raw.coerceIn(minColumns, maxColumns)
}

/**
 * 自适应海报网格（Flutter `ResponsiveMediaGrid` 在分类页 / 收藏页的用法）：
 * 间距 12、目标卡宽 106、至少 3 列、卡片宽高比 0.54，底部预留悬浮坞站的滚动余量。
 * 拖动列表时收起软键盘。
 */
@Composable
fun LibraryPosterGrid(
    items: List<Media>,
    state: AppState,
    isMobile: Boolean,
    modifier: Modifier = Modifier,
    gridState: LazyGridState = rememberLazyGridState(),
    tagFor: ((Media) -> String)? = null
) {
    val spacing = if (isMobile) 12.dp else 20.dp
    val targetItemWidth = if (isMobile) 106.dp else 160.dp
    val minColumns = if (isMobile) 3 else 2
    val childAspectRatio = if (isMobile) 0.54f else 0.56f
    val imageBaseUrl = rememberLibraryImageBaseUrl(state)
    val focusManager = LocalFocusManager.current

    LaunchedEffect(gridState) {
        snapshotFlow { gridState.isScrollInProgress }.filter { it }.collect { focusManager.clearFocus() }
    }

    BoxWithConstraints(modifier = modifier) {
        val columns = libraryPosterGridColumnCount(
            width = maxWidth,
            targetItemWidth = targetItemWidth,
            spacing = spacing,
            minColumns = minColumns
        )
        LazyVerticalGrid(
            columns = GridCells.Fixed(columns),
            state = gridState,
            // Flutter：BouncingScrollPhysics。
            modifier = Modifier
                .fillMaxSize()
                .filmlyBouncingOverscroll(),
            contentPadding = PaddingValues(bottom = FilmlyMetrics.bottomScrollClearance(isMobile)),
            horizontalArrangement = Arrangement.spacedBy(spacing),
            verticalArrangement = Arrangement.spacedBy(spacing)
        ) {
            items(items, key = { it.id }, contentType = { "poster" }) { media ->
                MediaPosterCard(
                    media = media,
                    state = state,
                    modifier = Modifier
                        .fillMaxWidth()
                        .aspectRatio(childAspectRatio),
                    imageBaseUrl = imageBaseUrl,
                    tag = tagFor?.invoke(media)
                )
            }
        }
    }
}
