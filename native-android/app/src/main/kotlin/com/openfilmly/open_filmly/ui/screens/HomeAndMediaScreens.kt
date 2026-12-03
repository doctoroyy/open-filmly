package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.LiveTv
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.MovieCreation
import androidx.compose.material.icons.outlined.Tv
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Animation
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.PlainTooltip
import androidx.compose.material3.Text
import androidx.compose.material3.TooltipBox
import androidx.compose.material3.TooltipDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.PullToRefreshDefaults
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.material3.rememberTooltipState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.ContinueWatchingItem
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.state.libraryContinueWatching
import com.openfilmly.open_filmly.state.libraryIsInitialLoading
import com.openfilmly.open_filmly.state.refreshLibrary
import com.openfilmly.open_filmly.state.resumePlayback
import com.openfilmly.open_filmly.state.retryLibraryLoad
import com.openfilmly.open_filmly.ui.design.FilmlyBrandIcon
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyChip
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyErrorState
import com.openfilmly.open_filmly.ui.design.FilmlyHaptics
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPlatform
import com.openfilmly.open_filmly.ui.design.FilmlyShadow
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTapScale
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch

// ─────────────────────────────────────────────────────────────────────────────
// 首页媒体库（逐 widget 移植自 Flutter `lib/features/home/home_page.dart`）与
// 影院海报卡片（`lib/widgets/media_poster_card.dart`）。
//
// Android 上 Flutter 的 `PlatformCapabilities.isMobile` 恒为 true（平板的侧边栏布局也是），
// 所以这里只保留移动端分支的度量；桌面端独有的悬停态、顶栏搜索键不存在于 Android 版。
// ─────────────────────────────────────────────────────────────────────────────

/**
 * 首页媒体库：顶部大标题 + 快捷分类胶囊 + 16:9 续播横滑 + 2:3 海报墙分组，支持下拉刷新。
 * 所有数量 / 货架内容取自 `state.librarySnapshot`（与 Flutter 的 library provider 同口径）。
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeScreen(
    state: AppState,
    @Suppress("UNUSED_PARAMETER") ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyPlatform.isMobile
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val snapshot = state.librarySnapshot
    val total = snapshot.totalCount
    val scope = rememberCoroutineScope()

    // 顶栏按钮与下拉手势共用一轮刷新；`pullRefreshing` 只在由下拉触发时让指示器停留。
    var refreshing by remember { mutableStateOf(false) }
    var pullRefreshing by remember { mutableStateOf(false) }
    fun refresh(fromPull: Boolean) {
        if (refreshing) return
        refreshing = true
        pullRefreshing = fromPull
        scope.launch {
            try {
                val message = state.refreshLibrary()
                state.showToast(message)
            } finally {
                refreshing = false
                pullRefreshing = false
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            // Flutter：SafeArea(bottom: !isIOS)
            .windowInsetsPadding(WindowInsets.systemBars.union(WindowInsets.displayCutout))
    ) {
        HomeTopBar(
            totalCount = total,
            refreshing = refreshing,
            onRefresh = { refresh(fromPull = false) },
            onSources = { state.shellGo(ShellRootItem.Sources) }
        )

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

                // 首次冷启动数据库尚未返回前展示轻盈加载态，避免误闪「空库引导页」。
                state.libraryIsInitialLoading -> FilmlyLoadingIndicator(modifier = Modifier.align(Alignment.Center))

                total == 0 -> HomeEmptyLibrary(isMobile = isMobile, onAddSource = { state.shellGo(ShellRootItem.Sources) })

                else -> {
                    val pullState = rememberPullToRefreshState()
                    PullToRefreshBox(
                        isRefreshing = pullRefreshing,
                        onRefresh = { refresh(fromPull = true) },
                        state = pullState,
                        modifier = Modifier.fillMaxSize(),
                        indicator = {
                            // Flutter Material 3 `RefreshIndicator`：画布底色的圆片 + 主色圆弧。
                            PullToRefreshDefaults.Indicator(
                                state = pullState,
                                isRefreshing = pullRefreshing,
                                containerColor = c.canvas,
                                color = c.primary,
                                modifier = Modifier.align(Alignment.TopCenter)
                            )
                        }
                    ) {
                        HomeShelves(state = state, isMobile = isMobile, hPad = hPad)
                    }
                }
            }
        }
    }
}

// ───────────────────────────── 货架信息流 ─────────────────────────────

@Composable
private fun HomeShelves(state: AppState, isMobile: Boolean, hPad: Dp) {
    val snapshot = state.librarySnapshot
    val continueItems = state.libraryContinueWatching
    val favorites = snapshot.favorites
    val movies = snapshot.featuredMovies
    val tv = snapshot.featuredTv
    val recent = if (continueItems.isEmpty() && movies.isEmpty() && tv.isEmpty()) snapshot.recentlyAdded else emptyList()
    val imageBaseUrl = rememberLibraryImageBaseUrl(state)
    // 首屏第一张海报卡（UI 测试用 `media_card_first` 定位）。
    val firstShelf = when {
        favorites.isNotEmpty() -> "home_fav"
        movies.isNotEmpty() -> "home_movies"
        tv.isNotEmpty() -> "home_tv"
        else -> "home_recent"
    }
    var quickMenuItem by remember { mutableStateOf<ContinueWatchingItem?>(null) }

    LazyColumn(
        // Flutter：AlwaysScrollable + BouncingScrollPhysics。顶部的下拉留给刷新指示器，只在底部回弹。
        modifier = Modifier
            .fillMaxSize()
            .filmlyBouncingOverscroll(bounceAtStart = false),
        contentPadding = PaddingValues(top = 4.dp, bottom = FilmlyMetrics.bottomScrollClearance(isMobile))
    ) {
        if (isMobile) {
            item(key = "quick_categories", contentType = "strip") {
                HomeQuickCategoryStrip(
                    hPad = hPad,
                    shelfCounts = snapshot.countsByShelf,
                    favoriteCount = favorites.size,
                    onOpen = { state.shellPush(it) }
                )
            }
        }
        if (continueItems.isNotEmpty()) {
            item(key = "continue", contentType = "continue") {
                HomeContinueShelf(
                    items = continueItems,
                    state = state,
                    imageBaseUrl = imageBaseUrl,
                    hPad = hPad,
                    isMobile = isMobile,
                    onTap = { state.resumePlayback(it) },
                    onLongPress = { quickMenuItem = it },
                    onMore = { state.shellPush(AppDestination.RecentPlayed) }
                )
            }
        }
        if (favorites.isNotEmpty()) {
            item(key = "favorites", contentType = "posters") {
                HomePosterShelf(
                    title = "收藏",
                    scope = "home_fav",
                    items = favorites,
                    state = state,
                    imageBaseUrl = imageBaseUrl,
                    hPad = hPad,
                    isMobile = isMobile,
                    moreLabel = "全部 ${favorites.size}",
                    tagFirstCard = firstShelf == "home_fav",
                    onMore = { state.shellPush(AppDestination.Favorites) }
                )
            }
        }
        if (movies.isNotEmpty()) {
            item(key = "movies", contentType = "posters") {
                HomePosterShelf(
                    title = "电影",
                    scope = "home_movies",
                    items = movies,
                    state = state,
                    imageBaseUrl = imageBaseUrl,
                    hPad = hPad,
                    isMobile = isMobile,
                    moreLabel = "全部 ${snapshot.countsByShelf[LibraryShelf.MOVIE] ?: movies.size}",
                    tagFirstCard = firstShelf == "home_movies",
                    onMore = { state.shellPush(AppDestination.ShelfGrid(LibraryShelf.MOVIE)) }
                )
            }
        }
        if (tv.isNotEmpty()) {
            item(key = "tv", contentType = "posters") {
                HomePosterShelf(
                    title = "电视剧",
                    scope = "home_tv",
                    items = tv,
                    state = state,
                    imageBaseUrl = imageBaseUrl,
                    hPad = hPad,
                    isMobile = isMobile,
                    moreLabel = "全部 ${snapshot.countsByShelf[LibraryShelf.TV] ?: tv.size}",
                    tagFirstCard = firstShelf == "home_tv",
                    onMore = { state.shellPush(AppDestination.ShelfGrid(LibraryShelf.TV)) }
                )
            }
        }
        if (recent.isNotEmpty()) {
            item(key = "recent", contentType = "posters") {
                HomePosterShelf(
                    title = "最近添加",
                    scope = "home_recent",
                    items = recent,
                    state = state,
                    imageBaseUrl = imageBaseUrl,
                    hPad = hPad,
                    isMobile = isMobile,
                    moreLabel = null,
                    tagFirstCard = firstShelf == "home_recent",
                    onMore = null
                )
            }
        }
    }

    // 续播卡长按：底部操作表「继续播放 / 查看影片详情 / 取消」。
    quickMenuItem?.let { item ->
        LibraryActionSheet(
            title = item.media.title,
            actions = listOf(
                LibraryActionSheetAction(
                    label = "继续播放",
                    isDefault = true,
                    tag = "continue_menu_resume",
                    onClick = { state.resumePlayback(item) }
                ),
                LibraryActionSheetAction(
                    label = "查看影片详情",
                    tag = "continue_menu_detail",
                    onClick = { state.shellPush(AppDestination.MediaDetail(item.media.id)) }
                )
            ),
            onDismiss = { quickMenuItem = null }
        )
    }
}

// ───────────────────────────── 空库引导 ─────────────────────────────

@Composable
private fun BoxScope.HomeEmptyLibrary(isMobile: Boolean, onAddSource: () -> Unit) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .align(Alignment.Center)
            .padding(start = 28.dp, end = 28.dp, bottom = if (isMobile) 84.dp else 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(
            modifier = Modifier
                .filmlyShadow(
                    listOf(FilmlyShadow(Color.Black.copy(alpha = 0.22f), blurRadius = 24.dp, offsetY = 10.dp)),
                    RoundedCornerShape(24.dp)
                )
                .padding(6.dp)
        ) {
            FilmlyBrandIcon(size = 76.dp, cornerRadius = 20.dp)
        }
        Spacer(Modifier.height(22.dp))
        Text(
            text = "开始构建你的影视库",
            color = c.textPrimary,
            style = filmlyTextStyle(21, FontWeight.Bold, letterSpacing = -0.4)
        )
        Spacer(Modifier.height(10.dp))
        Text(
            text = "添加 NAS、WebDAV 或本地目录后，系统将自动整理并生成高清海报墙。",
            color = c.textSecondary,
            style = filmlyTextStyle(14, lineHeight = 1.45),
            textAlign = TextAlign.Center
        )
        Spacer(Modifier.height(24.dp))
        FilmlyButton(
            text = "添加来源",
            onClick = onAddSource,
            variant = FilmlyButtonVariant.PRIMARY,
            icon = Icons.Rounded.Add,
            tag = "home_empty_add_source",
            height = 46.dp,
            radius = 14.dp,
            contentPadding = PaddingValues(horizontal = 24.dp)
        )
    }
}

// ───────────────────────────── 顶部栏 ─────────────────────────────

/** 顶部栏：左侧大标题（含影片数微提示），右侧圆形操作按钮。 */
@Composable
private fun HomeTopBar(
    totalCount: Int,
    refreshing: Boolean,
    onRefresh: () -> Unit,
    onSources: () -> Unit
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 16.dp, top = 12.dp, end = 16.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = "媒体库",
                color = c.textPrimary,
                style = filmlyTextStyle(30, FontWeight.ExtraBold, lineHeight = 1.1, letterSpacing = -0.9),
                modifier = Modifier.semantics { heading() }
            )
            if (totalCount > 0) {
                Spacer(Modifier.height(2.dp))
                Text(
                    text = "已整理 $totalCount 部影音",
                    color = c.textMuted,
                    style = filmlyTextStyle(12, FontWeight.Medium, tabularFigures = true),
                    modifier = Modifier.filmlyTag("home_total_count")
                )
            }
        }
        HomeTooltip("刷新媒体库") {
            if (refreshing) {
                Box(
                    modifier = Modifier
                        .filmlyTag("home_refresh_button")
                        .size(38.dp)
                        .filmlyShadow(c.cardShadow, CircleShape)
                        .background(c.surface1, CircleShape)
                        .border(FilmlyColors.borderWidth, c.borderSubtle, CircleShape)
                        .semantics { contentDescription = "正在刷新媒体库" },
                    contentAlignment = Alignment.Center
                ) {
                    FilmlyLoadingIndicator(radius = 8.5.dp)
                }
            } else {
                FilmlyCircleButton(
                    icon = Icons.Rounded.Refresh,
                    contentDescription = "刷新媒体库",
                    tag = "home_refresh_button",
                    size = 38.dp,
                    onClick = onRefresh
                )
            }
        }
        Spacer(Modifier.width(10.dp))
        HomeTooltip("添加来源") {
            FilmlyCircleButton(
                icon = Icons.Rounded.Add,
                contentDescription = "添加来源",
                tag = "home_add_source_button",
                size = 38.dp,
                onClick = onSources
            )
        }
    }
}

/** Flutter `Tooltip`：长按按钮时在其附近浮出说明文字（Material 3 默认配色：与主题反色的 90% 底）。 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HomeTooltip(message: String, content: @Composable () -> Unit) {
    val c = FilmlyTheme.colors
    TooltipBox(
        positionProvider = TooltipDefaults.rememberPlainTooltipPositionProvider(),
        tooltip = {
            PlainTooltip(
                shape = RoundedCornerShape(4.dp),
                containerColor = if (c.isDark) Color.White.copy(alpha = 0.9f) else Color(0xFF616161).copy(alpha = 0.9f),
                contentColor = if (c.isDark) Color.Black else Color.White
            ) {
                Text(text = message, style = filmlyTextStyle(14))
            }
        },
        state = rememberTooltipState(),
        content = content
    )
}

// ───────────────────────────── 快捷分类胶囊栏 ─────────────────────────────

private class HomeCategoryEntry(
    val label: String,
    val icon: ImageVector,
    val destination: AppDestination,
    val count: Int,
    val tag: String
)

/** 快捷分类胶囊栏：单色胶囊（图标 + 名称 + 等宽计数），点按进入对应分类页。 */
@Composable
private fun HomeQuickCategoryStrip(
    hPad: Dp,
    shelfCounts: Map<LibraryShelf, Int>,
    favoriteCount: Int,
    onOpen: (AppDestination) -> Unit
) {
    val view = LocalView.current
    fun shelfEntry(label: String, icon: ImageVector, shelf: LibraryShelf) = HomeCategoryEntry(
        label = label,
        icon = icon,
        destination = AppDestination.ShelfGrid(shelf),
        count = shelfCounts[shelf] ?: 0,
        tag = "home_category_${shelf.rawValue}"
    )
    val entries = listOf(
        shelfEntry("电影", Icons.Outlined.Movie, LibraryShelf.MOVIE),
        shelfEntry("电视剧", Icons.Outlined.Tv, LibraryShelf.TV),
        shelfEntry("动漫", Icons.Rounded.Animation, LibraryShelf.ANIME),
        shelfEntry("纪录片", Icons.AutoMirrored.Outlined.MenuBook, LibraryShelf.DOCUMENTARY),
        shelfEntry("综艺", Icons.Outlined.LiveTv, LibraryShelf.VARIETY),
        HomeCategoryEntry("收藏", Icons.Rounded.FavoriteBorder, AppDestination.Favorites, favoriteCount, "home_category_favorites")
    )
    LazyRow(
        modifier = Modifier
            .fillMaxWidth()
            .height(44.dp)
            .filmlyBouncingOverscroll(Orientation.Horizontal),
        contentPadding = PaddingValues(horizontal = hPad, vertical = 3.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        items(entries, key = { it.tag }) { entry ->
            FilmlyChip(
                label = entry.label,
                icon = entry.icon,
                count = entry.count,
                tag = entry.tag,
                // 横向列表把子项拉满交叉轴：胶囊高 38。
                modifier = Modifier.fillParentMaxHeight(),
                padding = PaddingValues(horizontal = 12.dp, vertical = 7.dp),
                onClick = {
                    FilmlyHaptics.selectionClick(view)
                    onOpen(entry.destination)
                }
            )
        }
    }
}

// ───────────────────────────── 分组标题栏 ─────────────────────────────

/** 分组标题栏，带「全部 N ›」入口。 */
@Composable
private fun HomeShelfHeader(
    title: String,
    hPad: Dp,
    moreLabel: String?,
    moreTag: String?,
    onMore: (() -> Unit)?
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = hPad, top = 18.dp, end = hPad, bottom = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = title,
            color = c.textPrimary,
            style = filmlyTextStyle(19, FontWeight.Bold, letterSpacing = -0.35),
            modifier = Modifier
                .weight(1f)
                .semantics { heading() }
        )
        if (onMore != null) {
            Row(
                modifier = Modifier
                    .filmlyTag(moreTag)
                    .filmlyClickable(onClickLabel = "查看全部$title", onClick = onMore)
                    .padding(vertical = 4.dp, horizontal = 2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = moreLabel ?: "全部",
                    color = c.textSecondary,
                    style = filmlyTextStyle(13, FontWeight.Medium, tabularFigures = true)
                )
                Spacer(Modifier.width(2.dp))
                Icon(
                    imageVector = Icons.Rounded.ChevronRight,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(18.dp)
                )
            }
        }
    }
}

// ───────────────────────────── 最近播放（继续观看）货架 ─────────────────────────────

/** 16:9 最近播放横向卡片流。 */
@Composable
private fun HomeContinueShelf(
    items: List<ContinueWatchingItem>,
    state: AppState,
    imageBaseUrl: String,
    hPad: Dp,
    isMobile: Boolean,
    onTap: (ContinueWatchingItem) -> Unit,
    onLongPress: (ContinueWatchingItem) -> Unit,
    onMore: () -> Unit
) {
    val cardWidth = if (isMobile) 248.dp else 278.dp
    val shelfHeight = if (isMobile) 180.dp else 198.dp
    Column(modifier = Modifier.fillMaxWidth()) {
        HomeShelfHeader(
            title = "最近播放",
            hPad = hPad,
            moreLabel = "全部 ${items.size}",
            moreTag = "home_more_continue",
            onMore = onMore
        )
        LazyRow(
            modifier = Modifier
                .fillMaxWidth()
                .height(shelfHeight)
                .filmlyBouncingOverscroll(Orientation.Horizontal),
            contentPadding = PaddingValues(horizontal = hPad),
            horizontalArrangement = Arrangement.spacedBy(if (isMobile) 12.dp else 16.dp)
        ) {
            items(items, key = { it.media.id }) { item ->
                HomeContinueCard(
                    item = item,
                    state = state,
                    imageBaseUrl = imageBaseUrl,
                    width = cardWidth,
                    onTap = { onTap(item) },
                    onLongPress = { onLongPress(item) }
                )
            }
        }
    }
}

/** 续播卡片：点击从上次进度继续播放；长按弹出「继续播放 / 查看影片详情」。 */
@Composable
private fun HomeContinueCard(
    item: ContinueWatchingItem,
    state: AppState,
    imageBaseUrl: String,
    width: Dp,
    onTap: () -> Unit,
    onLongPress: () -> Unit
) {
    val c = FilmlyTheme.colors
    val media = item.media
    val fraction = item.progress.fractionWatched.toFloat().coerceIn(0f, 1f)
    val shape = RoundedCornerShape(13.dp)
    Column(
        modifier = Modifier
            .filmlyTag("cw_card_${media.id}")
            .filmlyTapScale(onClick = onTap, onLongClick = onLongPress, pressedScale = 0.97f)
            .width(width)
            .semantics { contentDescription = "${media.title}，已播放 ${item.progress.progressLabel}" }
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .aspectRatio(16f / 9f)
                .filmlyShadow(
                    listOf(
                        FilmlyShadow(
                            Color.Black.copy(alpha = if (c.isDark) 0.36f else 0.14f),
                            blurRadius = 14.dp,
                            offsetY = 6.dp
                        )
                    ),
                    shape
                )
                .clip(shape)
        ) {
            val placeholder: @Composable BoxScope.() -> Unit = {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(
                            Brush.linearGradient(
                                listOf(Color(0xFF23283A), Color(0xFF151926)),
                                start = Offset.Zero,
                                end = Offset.Infinite
                            )
                        ),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = if (media.type == MediaType.TV) Icons.Rounded.Tv else Icons.Rounded.Movie,
                        contentDescription = null,
                        tint = Color.White.copy(alpha = 0.4f),
                        modifier = Modifier.size(34.dp)
                    )
                }
            }
            // 先剧照，失败或缺失时退回海报。
            LibraryArtworkImage(
                candidates = listOf(
                    LibraryArtworkSource.resolve(media.backdropPath, LibraryTmdbImageSize.W780, imageBaseUrl),
                    LibraryArtworkSource.resolve(media.posterPath, LibraryTmdbImageSize.W780, imageBaseUrl)
                ),
                diskCache = state.imageCache,
                decodeWidthPx = LibraryArtworkSource.BACKDROP_THUMB_DECODE_WIDTH,
                modifier = Modifier.fillMaxSize(),
                placeholder = placeholder
            )
            // 底部柔和暗色渐变，保障播放按钮与进度文字可读性。
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(
                        Brush.verticalGradient(
                            0f to Color.Transparent,
                            0.5f to Color.Black.copy(alpha = 0.06f),
                            1f to Color.Black.copy(alpha = 0.64f)
                        )
                    )
            )
            // 极细内描边，防止暗背景剧照融入暗夜画布。
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .border(
                        0.6.dp,
                        if (c.isDark) Color.White.copy(alpha = 0.10f) else Color.Black.copy(alpha = 0.06f),
                        shape
                    )
            )
            // 左下角续播图标
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .padding(start = 10.dp, bottom = 12.dp)
                    .size(32.dp)
                    .background(Color.Black.copy(alpha = 0.62f), CircleShape)
                    .border(0.7.dp, Color.White.copy(alpha = 0.24f), CircleShape),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.PlayArrow,
                    contentDescription = null,
                    tint = c.accent,
                    modifier = Modifier.size(20.dp)
                )
            }
            // 右下角等宽进度标签
            Text(
                text = item.progress.progressLabel,
                color = Color.White,
                style = filmlyTextStyle(11, FontWeight.SemiBold, tabularFigures = true),
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = 10.dp, bottom = 14.dp)
                    .background(Color.Black.copy(alpha = 0.64f), RoundedCornerShape(6.dp))
                    .padding(horizontal = 7.dp, vertical = 3.dp)
            )
            // 底部品牌强调进度条
            Box(
                modifier = Modifier
                    .align(Alignment.BottomStart)
                    .fillMaxWidth()
                    .height(3.5.dp)
                    .background(Color.White.copy(alpha = 0.22f))
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxHeight()
                        .fillMaxWidth(fraction)
                        .background(c.accent)
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(
            text = TitleCleanup.cleanDisplayTitle(media.title),
            color = c.textPrimary,
            style = filmlyTextStyle(13.5, FontWeight.SemiBold, letterSpacing = -0.2),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

// ───────────────────────────── 海报货架 ─────────────────────────────

/** 2:3 海报横向书架。 */
@Composable
private fun HomePosterShelf(
    title: String,
    scope: String,
    items: List<Media>,
    state: AppState,
    imageBaseUrl: String,
    hPad: Dp,
    isMobile: Boolean,
    moreLabel: String?,
    tagFirstCard: Boolean,
    onMore: (() -> Unit)?
) {
    val cardWidth = if (isMobile) 114.dp else 136.dp
    val shelfHeight = if (isMobile) 216.dp else 244.dp
    Column(modifier = Modifier.fillMaxWidth()) {
        HomeShelfHeader(
            title = title,
            hPad = hPad,
            moreLabel = moreLabel,
            moreTag = "home_more_${scope.removePrefix("home_")}",
            onMore = onMore
        )
        LazyRow(
            modifier = Modifier
                .fillMaxWidth()
                .height(shelfHeight)
                .filmlyBouncingOverscroll(Orientation.Horizontal),
            contentPadding = PaddingValues(horizontal = hPad),
            horizontalArrangement = Arrangement.spacedBy(if (isMobile) 12.dp else 16.dp)
        ) {
            itemsIndexed(items, key = { _, media -> media.id }) { index, media ->
                MediaPosterCard(
                    media = media,
                    state = state,
                    modifier = Modifier
                        .width(cardWidth)
                        .fillParentMaxHeight(),
                    imageBaseUrl = imageBaseUrl,
                    tag = if (tagFirstCard && index == 0) "media_card_first" else "media_card_${media.id}"
                )
            }
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// 影院海报卡片（移植自 Flutter `lib/widgets/media_poster_card.dart`）
// ─────────────────────────────────────────────────────────────────────────────

/**
 * 影院海报卡片：纯净无遮挡的高清海报 + 评分 / 集数角标，下方标题与年份；轻触回弹缩放（0.96）与细腻阴影。
 *
 * 卡片高度由调用方决定（[modifier] 里给定高度或宽高比），海报占满标题 / 年份之外的全部高度
 *（对应 Flutter 的 `Expanded`）：横向货架用固定高度，海报墙用 `aspectRatio(0.54f)`。
 *
 * @param imageBaseUrl 自定义 TMDB 图片镜像基址；缺省读取当前配置
 * @param tag 测试标签；缺省为 `media_card_<id>`
 * @param onClick 自定义点击行为；缺省进入影片详情
 */
@Composable
fun MediaPosterCard(
    media: Media,
    state: AppState,
    modifier: Modifier = Modifier,
    imageBaseUrl: String? = null,
    tag: String? = null,
    onClick: (() -> Unit)? = null
) {
    val c = FilmlyTheme.colors
    val baseUrl = imageBaseUrl ?: rememberLibraryImageBaseUrl(state)
    val rating = remember(media.rating) { libraryRatingBadgeText(media.rating) }
    val episodeCount = if (media.type == MediaType.TV) state.librarySnapshot.episodeCount(media.id) else 0
    val year = media.year.trim()
    val shape = RoundedCornerShape(12.dp)
    val typeIcon = if (media.type == MediaType.TV) Icons.Rounded.Tv else Icons.Outlined.MovieCreation

    Column(
        modifier = modifier
            .filmlyTag(tag ?: "media_card_${media.id}")
            .filmlyTapScale(
                onClick = onClick ?: { state.shellPush(AppDestination.MediaDetail(media.id)) },
                pressedScale = 0.96f
            )
            .semantics(mergeDescendants = true) {
                contentDescription = buildString {
                    append(media.title)
                    if (year.isNotEmpty()) append("，").append(year)
                    if (rating != null) append("，评分 ").append(rating)
                }
            }
    ) {
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .filmlyShadow(
                    listOf(
                        FilmlyShadow(
                            Color.Black.copy(alpha = if (c.isDark) 0.36f else 0.14f),
                            blurRadius = 13.dp,
                            offsetY = 5.dp
                        )
                    ),
                    shape
                )
                .clip(shape)
        ) {
            LibraryArtworkImage(
                candidates = listOf(LibraryArtworkSource.resolve(media.posterPath, LibraryTmdbImageSize.W500, baseUrl)),
                diskCache = state.imageCache,
                // 列表海报与详情小海报共用同一档解码宽度，命中同一份内存缓存。
                decodeWidthPx = LibraryArtworkSource.POSTER_SHARED_DECODE_WIDTH,
                modifier = Modifier.fillMaxSize(),
                placeholder = {
                    // 图片加载中的占位。
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(
                                Brush.linearGradient(
                                    listOf(c.surface2, c.surface1),
                                    start = Offset.Zero,
                                    end = Offset.Infinite
                                )
                            ),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = typeIcon,
                            contentDescription = null,
                            tint = c.textMuted.copy(alpha = 0.45f),
                            modifier = Modifier.size(26.dp)
                        )
                    }
                },
                failure = {
                    // 没有海报 / 加载失败时的占位：深色渐变 + 类型图标 + 片名。
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .background(
                                Brush.linearGradient(
                                    if (c.isDark) listOf(Color(0xFF1A1D28), Color(0xFF101218))
                                    else listOf(Color(0xFF282521), Color(0xFF181512)),
                                    start = Offset.Zero,
                                    end = Offset.Infinite
                                )
                            )
                            .padding(12.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Icon(
                            imageVector = typeIcon,
                            contentDescription = null,
                            tint = Color.White.copy(alpha = 0.48f),
                            modifier = Modifier.size(32.dp)
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = TitleCleanup.cleanDisplayTitle(media.title),
                            color = Color.White.copy(alpha = 0.88f),
                            style = filmlyTextStyle(12, FontWeight.Medium, lineHeight = 1.3),
                            textAlign = TextAlign.Center,
                            maxLines = 3,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            )
            // 极细内描边：深色模式下以微高光界定黑边海报，浅色模式下防白底融边。
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .border(
                        0.6.dp,
                        if (c.isDark) Color.White.copy(alpha = 0.10f) else Color.Black.copy(alpha = 0.06f),
                        shape
                    )
            )
            if (rating != null) {
                Row(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(top = 6.dp, end = 6.dp)
                        .background(Color.Black.copy(alpha = 0.68f), RoundedCornerShape(7.dp))
                        .padding(horizontal = 6.dp, vertical = 3.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Star,
                        contentDescription = null,
                        tint = Color(0xFFF0A84B),
                        modifier = Modifier.size(11.dp)
                    )
                    Spacer(Modifier.width(2.dp))
                    Text(
                        text = rating,
                        color = Color.White,
                        style = filmlyTextStyle(10.5, FontWeight.Bold, lineHeight = 1.1, tabularFigures = true)
                    )
                }
            }
            if (episodeCount > 0) {
                Text(
                    text = "共${episodeCount}集",
                    color = Color.White,
                    style = filmlyTextStyle(10, FontWeight.SemiBold, lineHeight = 1.1),
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .padding(start = 6.dp, bottom = 6.dp)
                        .background(Color.Black.copy(alpha = 0.62f), RoundedCornerShape(6.dp))
                        .padding(horizontal = 6.dp, vertical = 3.dp)
                )
            }
        }
        Spacer(Modifier.height(8.dp))
        Text(
            text = TitleCleanup.cleanDisplayTitle(media.title),
            color = c.textPrimary,
            style = filmlyTextStyle(13, FontWeight.SemiBold, lineHeight = 1.25, letterSpacing = -0.2),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
        Spacer(Modifier.height(2.dp))
        Text(
            text = year.ifEmpty { "—" },
            color = c.textMuted,
            style = filmlyTextStyle(11, FontWeight.Normal, tabularFigures = true),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

/**
 * 评分角标文案（Flutter `formatRating`）：统一一位小数（`8.381` → `8.4`）。
 * 没有评分或评分为 0（TMDB 的「暂无评分」）时不显示角标。
 */
fun libraryRatingBadgeText(rawRating: String?): String? {
    val formatted = MediaLibraryBrowser.formatRating(rawRating)?.takeIf { it.isNotEmpty() } ?: return null
    val numeric = formatted.toDoubleOrNull()
    if (numeric != null && numeric <= 0.0) return null
    return formatted
}

/**
 * 旧入口（上一版 Kotlin 页面在用）：固定 2:3 海报的 [MediaPosterCard]。新代码请直接用 [MediaPosterCard]。
 */
@Composable
fun MediaPosterTile(
    media: Media,
    state: AppState,
    tmdbImageBaseUrl: String = "",
    isFirstCard: Boolean = false,
    modifier: Modifier = Modifier
) {
    MediaPosterCard(
        media = media,
        state = state,
        // 海报 2:3 + 标题区 42dp，在常见卡片宽度下与海报墙的 0.54 宽高比一致。
        modifier = modifier.aspectRatio(0.54f),
        // 旧调用方不传镜像地址时读取当前配置。
        imageBaseUrl = tmdbImageBaseUrl.ifBlank { null },
        tag = if (isFirstCard) "media_card_first" else null
    )
}
