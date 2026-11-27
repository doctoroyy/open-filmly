package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.Hub
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.Tv
import androidx.compose.material.icons.rounded.Animation
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PlayCircleOutline
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.material.icons.rounded.Star
import androidx.compose.material.icons.rounded.Tv
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.openfilmly.core.intelligence.AskFilmlySearch
import com.openfilmly.core.intelligence.LibraryQuickSearchResult
import com.openfilmly.core.llm.LlmErrorKind
import com.openfilmly.core.llm.LlmException
import com.openfilmly.core.llm.LlmHttpSupport
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ConfigAiAccess
import com.openfilmly.open_filmly.state.configAiAccess
import com.openfilmly.open_filmly.state.configAskFilmlySearch
import com.openfilmly.open_filmly.state.configErrorText
import com.openfilmly.open_filmly.state.configOpenAskResult
import com.openfilmly.open_filmly.ui.design.FilmlyBadge
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyChip
import com.openfilmly.open_filmly.ui.design.FilmlyHaptics
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.design.FilmlySearchField
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyCardDecoration
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInputTextStyle
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.SocketException
import java.net.SocketTimeoutException

// ─────────────────────────────────────────────────────────────────────────────
// 搜索页（移植自 Flutter `lib/features/home/search_page.dart`）与
// 「问 Filmly」页（移植自 Flutter `lib/features/intelligence/ask_filmly_page.dart`）。
// ─────────────────────────────────────────────────────────────────────────────

private data class SearchShortcut(
    val label: String,
    val icon: ImageVector,
    val tag: String,
    val onOpen: (AppState) -> Unit
)

private val SEARCH_SHORTCUTS = listOf(
    SearchShortcut("电影", Icons.Outlined.Movie, "search_shortcut_movie") {
        it.shellPush(AppDestination.ShelfGrid(LibraryShelf.MOVIE))
    },
    SearchShortcut("电视剧", Icons.Outlined.Tv, "search_shortcut_tv") {
        it.shellPush(AppDestination.ShelfGrid(LibraryShelf.TV))
    },
    SearchShortcut("动漫", Icons.Rounded.Animation, "search_shortcut_anime") {
        it.shellPush(AppDestination.ShelfGrid(LibraryShelf.ANIME))
    },
    SearchShortcut("纪录片", Icons.AutoMirrored.Outlined.MenuBook, "search_shortcut_documentary") {
        it.shellPush(AppDestination.ShelfGrid(LibraryShelf.DOCUMENTARY))
    },
    SearchShortcut("问 Filmly", Icons.Outlined.AutoAwesome, "search_mode_picker_ask") {
        it.openAskFilmly()
    }
)

/**
 * 独立搜索页：快速探索胶囊 + 最近入库 3 列海报墙 / 无结果提示卡 / 匹配结果列表。
 * 取数口径对齐 `state.librarySnapshot`（同剧去重、多词 AND、最近入库前 9 条）。
 */
@Composable
fun SearchAndAskScreen(
    state: AppState,
    @Suppress("UNUSED_PARAMETER") ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val focusManager = LocalFocusManager.current
    var query by rememberSaveable { mutableStateOf("") }
    val trimmed = query.trim()

    val revision = state.libraryData.revision
    var results by remember {
        val snapshot = state.librarySnapshot
        mutableStateOf(
            if (trimmed.isEmpty() || !snapshot.isLoaded) emptyList()
            else snapshot.browse(searchTerm = trimmed, sort = MediaSort.RECENTLY_ADDED, limit = 24)
        )
    }
    LaunchedEffect(revision, trimmed) {
        val snapshot = state.librarySnapshot
        results = if (trimmed.isEmpty() || !snapshot.isLoaded) {
            emptyList()
        } else {
            withContext(Dispatchers.Default) {
                snapshot.browse(searchTerm = trimmed, sort = MediaSort.RECENTLY_ADDED, limit = 24)
            }
        }
    }
    val recent = remember(revision) {
        state.librarySnapshot.recentlyAdded.take(9)
    }

    fun openMedia(media: Media) {
        focusManager.clearFocus()
        state.shellPush(AppDestination.MediaDetail(media.id))
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.safeDrawing)
    ) {
        Text(
            text = "搜索",
            color = c.textPrimary,
            style = filmlyTextStyle(30, FontWeight.ExtraBold, letterSpacing = -0.9),
            modifier = Modifier.padding(start = hPad, top = 12.dp, end = hPad, bottom = 10.dp)
        )

        FilmlySearchField(
            value = query,
            onValueChange = { query = it },
            hintText = "搜索影片、剧集、演员或简介…",
            tag = "fts_input_field",
            modifier = Modifier.padding(start = hPad, end = hPad, bottom = 12.dp)
        )

        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
        ) {
            when {
                trimmed.isEmpty() -> SearchEmptyBrowse(
                    state = state,
                    recent = recent,
                    hPad = hPad,
                    isMobile = isMobile,
                    onShortcut = { shortcut ->
                        focusManager.clearFocus()
                        shortcut.onOpen(state)
                    },
                    onOpenMedia = ::openMedia
                )

                results.isEmpty() -> SearchNoResults(query = trimmed, hPad = hPad)

                else -> SearchResultsList(
                    results = results,
                    state = state,
                    hPad = hPad,
                    isMobile = isMobile,
                    onOpenMedia = ::openMedia
                )
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SearchEmptyBrowse(
    state: AppState,
    recent: List<Media>,
    hPad: Dp,
    isMobile: Boolean,
    onShortcut: (SearchShortcut) -> Unit,
    onOpenMedia: (Media) -> Unit
) {
    val c = FilmlyTheme.colors
    val view = LocalView.current
    val focusManager = LocalFocusManager.current
    val scrollState = rememberScrollState()
    val imageBaseUrl = rememberLibraryImageBaseUrl(state)

    LaunchedEffect(scrollState) {
        snapshotFlow { scrollState.isScrollInProgress }.filter { it }.collect { focusManager.clearFocus() }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .filmlyBouncingOverscroll()
            .verticalScroll(scrollState)
            .padding(
                start = hPad,
                top = 4.dp,
                end = hPad,
                bottom = FilmlyMetrics.bottomScrollClearance(isMobile)
            )
    ) {
        FilmlySectionHeader(
            title = "快速探索",
            padding = PaddingValues(bottom = 10.dp)
        )

        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            SEARCH_SHORTCUTS.forEach { shortcut ->
                FilmlyChip(
                    label = shortcut.label,
                    icon = shortcut.icon,
                    tag = shortcut.tag,
                    onClick = {
                        FilmlyHaptics.selectionClick(view)
                        onShortcut(shortcut)
                    }
                )
            }
        }

        if (recent.isNotEmpty()) {
            Spacer(Modifier.height(22.dp))
            FilmlySectionHeader(
                title = "最近入库",
                padding = PaddingValues(bottom = 12.dp)
            )

            val columns = if (isMobile) 3 else 5
            Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                recent.chunked(columns).forEach { row ->
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        row.forEach { media ->
                            MediaPosterCard(
                                media = media,
                                state = state,
                                imageBaseUrl = imageBaseUrl,
                                tag = "search_recent_${media.id}",
                                modifier = Modifier
                                    .weight(1f)
                                    .aspectRatio(0.54f),
                                onClick = { onOpenMedia(media) }
                            )
                        }
                        repeat(columns - row.size) {
                            Spacer(Modifier.weight(1f))
                        }
                    }
                }
            }
        } else {
            Spacer(Modifier.height(72.dp))
            Text(
                text = "输入片名开始搜索",
                color = c.textMuted,
                style = filmlyTextStyle(14),
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth()
            )
        }
    }
}

@Composable
private fun SearchNoResults(query: String, hPad: Dp) {
    val c = FilmlyTheme.colors
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = hPad),
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            FilmlyCard(radius = 20.dp, padding = PaddingValues(18.dp)) {
                Icon(
                    imageVector = Icons.Rounded.SearchOff,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(28.dp)
                )
            }
            Spacer(Modifier.height(14.dp))
            Text(
                text = "没有找到与「$query」匹配的内容",
                color = c.textSecondary,
                style = filmlyTextStyle(14),
                textAlign = TextAlign.Center
            )
        }
    }
}

@Composable
private fun SearchResultsList(
    results: List<Media>,
    state: AppState,
    hPad: Dp,
    isMobile: Boolean,
    onOpenMedia: (Media) -> Unit
) {
    val listState = rememberLazyListState()
    val focusManager = LocalFocusManager.current
    val imageBaseUrl = rememberLibraryImageBaseUrl(state)

    LaunchedEffect(listState) {
        snapshotFlow { listState.isScrollInProgress }.filter { it }.collect { focusManager.clearFocus() }
    }

    LazyColumn(
        state = listState,
        modifier = Modifier
            .fillMaxSize()
            .filmlyBouncingOverscroll(),
        contentPadding = PaddingValues(
            start = hPad,
            top = 4.dp,
            end = hPad,
            bottom = FilmlyMetrics.bottomScrollClearance(isMobile)
        ),
        verticalArrangement = Arrangement.spacedBy(10.dp)
    ) {
        items(results, key = { it.id }) { media ->
            SearchResultRow(
                media = media,
                state = state,
                imageBaseUrl = imageBaseUrl,
                onClick = { onOpenMedia(media) }
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SearchResultRow(
    media: Media,
    state: AppState,
    imageBaseUrl: String,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val rating = remember(media.rating) { MediaLibraryBrowser.formatRating(media.rating) }

    FilmlyCard(
        radius = 14.dp,
        padding = PaddingValues(10.dp),
        onClick = onClick,
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("search_result_${media.id}")
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            SearchMiniPoster(media = media, state = state, imageBaseUrl = imageBaseUrl)
            Spacer(Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = media.title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(15, FontWeight.Bold, letterSpacing = -0.2),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Spacer(Modifier.height(6.dp))
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)
                ) {
                    FilmlyBadge(
                        label = if (media.type == MediaType.TV) "电视剧" else "电影",
                        accent = true,
                        padding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                        modifier = Modifier.align(Alignment.CenterVertically)
                    )
                    if (media.year.isNotEmpty()) {
                        Text(
                            text = media.year,
                            color = c.textSecondary,
                            style = filmlyTextStyle(12, tabularFigures = true),
                            modifier = Modifier.align(Alignment.CenterVertically)
                        )
                    }
                    if (!rating.isNullOrEmpty()) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.align(Alignment.CenterVertically)
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Star,
                                contentDescription = null,
                                tint = c.ratingGold,
                                modifier = Modifier.size(13.dp)
                            )
                            Spacer(Modifier.width(2.dp))
                            Text(
                                text = rating,
                                color = c.textSecondary,
                                style = filmlyTextStyle(12, FontWeight.SemiBold, tabularFigures = true)
                            )
                        }
                    }
                }
            }
            Icon(
                imageVector = Icons.Rounded.ChevronRight,
                contentDescription = null,
                tint = c.textMuted,
                modifier = Modifier.size(20.dp)
            )
        }
    }
}

@Composable
private fun SearchMiniPoster(
    media: Media,
    state: AppState,
    imageBaseUrl: String
) {
    val shape = RoundedCornerShape(8.dp)
    val placeholder: @Composable () -> Unit = {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(
                    Brush.linearGradient(
                        listOf(Color(0xFF1A1D28), Color(0xFF101218))
                    )
                ),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = if (media.type == MediaType.TV) Icons.Rounded.Tv else Icons.Rounded.Movie,
                contentDescription = null,
                tint = Color.White.copy(alpha = 0.45f),
                modifier = Modifier.size(18.dp)
            )
        }
    }
    LibraryArtworkImage(
        candidates = listOf(LibraryArtworkSource.resolve(media.posterPath, LibraryTmdbImageSize.W500, imageBaseUrl)),
        diskCache = state.imageCache,
        decodeWidthPx = LibraryArtworkSource.POSTER_SHARED_DECODE_WIDTH,
        modifier = Modifier
            .size(width = 44.dp, height = 64.dp)
            .clip(shape),
        placeholder = { placeholder() },
        failure = { placeholder() }
    )
}

// ─────────────────────────────────────────────────────────────────────────────
// 「问 Filmly」自然语言对白与场景语义检索页（移植自 `ask_filmly_page.dart`）
// 注：App 路由里的 `/ask` 与 `/ask-filmly` 重定向到 Agent `/find`；此组件保留供独立检索场景调用。
// ─────────────────────────────────────────────────────────────────────────────

private val ASK_EXAMPLES = listOf("雨夜 长安", "宫崎骏", "关于时间的对白", "赛博朋克但不沉重")

private sealed interface AskSearchPhase {
    data object Loading : AskSearchPhase
    data class Loaded(val items: List<LibraryQuickSearchResult>) : AskSearchPhase
    data class Failed(val error: Throwable) : AskSearchPhase
}

/**
 * 「问 Filmly」自然语言对白与场景语义检索页。
 */
@Composable
fun AskFilmlyScreen(
    state: AppState,
    ui: AppUiSnapshot,
    initialQuery: String? = null
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val focusManager = LocalFocusManager.current
    val focusRequester = remember { FocusRequester() }
    val scope = rememberCoroutineScope()

    val isUnlocked = ui.proState.isUnlocked
    var query by rememberSaveable { mutableStateOf(initialQuery?.trim().orEmpty()) }
    val trimmed = query.trim()
    var retrySerial by remember { mutableIntStateOf(0) }
    var phase by remember { mutableStateOf<AskSearchPhase>(AskSearchPhase.Loaded(emptyList())) }

    LaunchedEffect(isUnlocked) {
        if (isUnlocked) runCatching { focusRequester.requestFocus() }
    }

    LaunchedEffect(trimmed, isUnlocked, retrySerial) {
        if (!isUnlocked || trimmed.isEmpty()) {
            phase = AskSearchPhase.Loaded(emptyList())
            return@LaunchedEffect
        }
        phase = AskSearchPhase.Loading
        delay(220)
        try {
            val items = state.configAskFilmlySearch(trimmed)
            phase = AskSearchPhase.Loaded(items)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            phase = AskSearchPhase.Failed(error)
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.safeDrawing),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 860.dp)
                .fillMaxSize()
                .padding(
                    start = hPad,
                    top = if (isMobile) 14.dp else 28.dp,
                    end = hPad,
                    bottom = 24.dp
                )
        ) {
            FilmlyPageHeader(
                title = "问 Filmly",
                onBack = { state.shellGoBack() },
                backTag = "ask_filmly_back_btn"
            )
            Spacer(Modifier.height(12.dp))
            Text(
                text = "描述一个场景、对白、人物或主题，直接跳到影片中的对应时刻。",
                color = c.textMuted,
                style = filmlyTextStyle(14)
            )
            Spacer(Modifier.height(18.dp))

            if (!isUnlocked) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                    contentAlignment = Alignment.Center
                ) {
                    AskFilmlyProGateCard(onUnlock = { state.presentAiProPaywall() })
                }
            } else {
                if (configAiAccess(ui) == ConfigAiAccess.NOT_CONFIGURED) {
                    AskFilmlyNotConfiguredHint(
                        onOpenAiSettings = { state.shellPush(AppDestination.AiSettings()) }
                    )
                    Spacer(Modifier.height(12.dp))
                }

                AskFilmlySearchInput(
                    value = query,
                    onValueChange = { query = it },
                    focusRequester = focusRequester,
                    onSubmit = { retrySerial += 1 }
                )
                Spacer(Modifier.height(18.dp))

                Box(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                ) {
                    when (val current = phase) {
                        AskSearchPhase.Loading -> Column(
                            modifier = Modifier.align(Alignment.Center),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            FilmlyLoadingIndicator()
                            Spacer(Modifier.height(12.dp))
                            Text(
                                text = "正在检索影视库与字幕索引…",
                                color = c.textMuted,
                                style = filmlyTextStyle(13)
                            )
                        }

                        is AskSearchPhase.Failed -> Box(
                            modifier = Modifier.fillMaxSize(),
                            contentAlignment = Alignment.Center
                        ) {
                            AskFilmlyErrorCard(
                                error = current.error,
                                onOpenSettings = { state.shellPush(AppDestination.AiSettings()) },
                                onRetry = { retrySerial += 1 }
                            )
                        }

                        is AskSearchPhase.Loaded -> {
                            if (trimmed.isEmpty()) {
                                AskFilmlyEmptyQuery(
                                    onSelectExample = { query = it },
                                    onOpenIndexer = { state.openAgent("/index") }
                                )
                            } else if (current.items.isEmpty()) {
                                Column(
                                    modifier = Modifier.align(Alignment.Center),
                                    horizontalAlignment = Alignment.CenterHorizontally
                                ) {
                                    Text(
                                        text = "暂时没有找到匹配内容",
                                        color = c.textSecondary,
                                        style = filmlyTextStyle(13)
                                    )
                                    Spacer(Modifier.height(10.dp))
                                    FilmlyButton(
                                        text = "去索引本地字幕旁车",
                                        variant = FilmlyButtonVariant.GHOST,
                                        height = 36.dp,
                                        onClick = { state.openAgent("/index") }
                                    )
                                }
                            } else {
                                LazyColumn(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .filmlyBouncingOverscroll(),
                                    contentPadding = PaddingValues(bottom = 12.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    items(
                                        current.items,
                                        key = { "${it.mediaId ?: it.title}|${it.startMs ?: "t"}|${it.snippet}" }
                                    ) { item ->
                                        AskFilmlyResultCard(
                                            result = item,
                                            onClick = {
                                                focusManager.clearFocus()
                                                scope.launch { state.configOpenAskResult(item) }
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun AskFilmlyProGateCard(onUnlock: () -> Unit) {
    val c = FilmlyTheme.colors
    FilmlyCard(
        radius = 20.dp,
        glowAccent = true,
        padding = PaddingValues(22.dp),
        modifier = Modifier
            .widthIn(max = 440.dp)
            .fillMaxWidth()
            .filmlyTag("ask_filmly_pro_gate")
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(
                imageVector = Icons.Outlined.AutoAwesome,
                contentDescription = null,
                tint = c.accent,
                modifier = Modifier.size(20.dp)
            )
            Spacer(Modifier.width(8.dp))
            Text(
                text = "解锁 Filmly AI Pro",
                color = c.textPrimary,
                style = filmlyTextStyle(17, FontWeight.Bold)
            )
        }
        Spacer(Modifier.height(10.dp))
        Text(
            text = "一次性买断即可启用自然语言场景检索、跨库对白精准定位与全套 Filmly Agent 工具。",
            color = c.textSecondary,
            style = filmlyTextStyle(13.5, lineHeight = 1.5)
        )
        Spacer(Modifier.height(18.dp))
        FilmlyButton(
            text = "解锁 AI Pro",
            variant = FilmlyButtonVariant.ACCENT,
            expanded = true,
            tag = "ask_filmly_unlock_pro_button",
            onClick = onUnlock
        )
    }
}

@Composable
private fun AskFilmlyNotConfiguredHint(onOpenAiSettings: () -> Unit) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("ask_filmly_not_configured_banner")
            .filmlyCardDecoration(radius = 12.dp, withShadow = false)
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = "尚未配置 AI 模型，当前使用本地语义索引检索；配置模型可启用更深入的自然语言理解。",
            color = c.textSecondary,
            style = filmlyTextStyle(12.5, lineHeight = 1.4),
            modifier = Modifier.weight(1f)
        )
        Spacer(Modifier.width(10.dp))
        Text(
            text = "前往设置",
            color = c.accent,
            style = filmlyTextStyle(12.5, FontWeight.SemiBold, letterSpacing = 0.1),
            modifier = Modifier
                .filmlyTag("ask_filmly_open_ai_settings")
                .filmlyClickable(role = Role.Button, onClick = onOpenAiSettings)
                .padding(horizontal = 8.dp, vertical = 6.dp)
        )
    }
}

@Composable
private fun AskFilmlySearchInput(
    value: String,
    onValueChange: (String) -> Unit,
    focusRequester: FocusRequester,
    onSubmit: () -> Unit
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyCardDecoration(radius = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier.width(48.dp),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = Icons.Rounded.AutoAwesome,
                contentDescription = null,
                tint = c.accent,
                modifier = Modifier.size(24.dp)
            )
        }
        BasicTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            textStyle = filmlyInputTextStyle(16, color = c.textPrimary),
            cursorBrush = SolidColor(c.accent),
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
            keyboardActions = KeyboardActions(onSearch = { onSubmit() }),
            modifier = Modifier
                .weight(1f)
                .focusRequester(focusRequester)
                .filmlyTag("ask_input_field")
                .padding(top = 14.dp, bottom = 14.dp, end = 14.dp),
            decorationBox = { innerTextField ->
                Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) {
                        Text(
                            text = "例如：找所有雨夜等待、纽约夜景或关于时间的对白",
                            color = c.textMuted,
                            style = filmlyInputTextStyle(15),
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    innerTextField()
                }
            }
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AskFilmlyEmptyQuery(
    onSelectExample: (String) -> Unit,
    onOpenIndexer: () -> Unit
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxSize()
            .filmlyBouncingOverscroll()
            .verticalScroll(rememberScrollState())
            .padding(bottom = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Spacer(Modifier.height(28.dp))
        Text(
            text = "输入自然语言开始搜索你的影视库",
            color = c.textMuted,
            style = filmlyTextStyle(13),
            textAlign = TextAlign.Center
        )
        Spacer(Modifier.height(18.dp))
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            ASK_EXAMPLES.forEach { example ->
                FilmlyChip(label = example) { onSelectExample(example) }
            }
        }
        Spacer(Modifier.height(22.dp))
        FilmlyButton(
            text = "还没有字幕结果？先建立媒体智能引擎索引",
            icon = Icons.Outlined.Hub,
            variant = FilmlyButtonVariant.GHOST,
            height = 36.dp,
            onClick = onOpenIndexer
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun AskFilmlyErrorCard(
    error: Throwable,
    onOpenSettings: () -> Unit,
    onRetry: () -> Unit
) {
    val c = FilmlyTheme.colors
    var title = "搜索失败"
    var message = LlmHttpSupport.sanitizeErrorText(configErrorText(error))
    var needsConfig = false

    when (error) {
        is LlmException -> {
            message = error.message ?: message
            needsConfig = error.kind == LlmErrorKind.AUTH || error.kind == LlmErrorKind.NOT_CONFIGURED
            title = if (needsConfig) "模型配置无效或未填写" else "模型服务暂不可用"
        }

        is SocketTimeoutException -> {
            title = "请求超时"
            message = "连接超时，请检查网络或代理设置后重试。"
        }

        is SocketException -> {
            title = "网络连接异常"
            message = "无法连接到网络或模型服务，请检查网络后重试。"
        }

        else -> {
            val lower = message.lowercase()
            if (lower.contains("api key") || lower.contains("not configured") || lower.contains("未配置")) {
                title = "尚未配置 AI 服务"
                message = "请先在 AI 服务设置中填写有效的凭证或连接本地服务。"
                needsConfig = true
            } else if (message.isEmpty()) {
                message = "检索发生异常，请稍后重试。"
            }
        }
    }

    FilmlyCard(
        radius = 18.dp,
        padding = PaddingValues(20.dp),
        modifier = Modifier
            .widthIn(max = 440.dp)
            .fillMaxWidth()
            .filmlyTag("ask_filmly_error_card")
    ) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Icon(
                imageVector = Icons.Rounded.ErrorOutline,
                contentDescription = null,
                tint = c.danger,
                modifier = Modifier.size(28.dp)
            )
            Spacer(Modifier.height(10.dp))
            Text(
                text = title,
                color = c.textPrimary,
                style = filmlyTextStyle(16, FontWeight.Bold)
            )
            Spacer(Modifier.height(6.dp))
            Text(
                text = message,
                color = c.textSecondary,
                style = filmlyTextStyle(13, lineHeight = 1.45),
                textAlign = TextAlign.Center
            )
            Spacer(Modifier.height(16.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (needsConfig) {
                    FilmlyButton(
                        text = "前往 AI 设置",
                        variant = FilmlyButtonVariant.ACCENT,
                        tag = "ask_filmly_error_settings_button",
                        onClick = onOpenSettings
                    )
                }
                FilmlyButton(
                    text = "重试",
                    variant = if (needsConfig) FilmlyButtonVariant.SECONDARY else FilmlyButtonVariant.ACCENT,
                    tag = "ask_filmly_error_retry_button",
                    onClick = onRetry
                )
            }
        }
    }
}

@Composable
private fun AskFilmlyResultCard(
    result: LibraryQuickSearchResult,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val timestamp = result.startMs?.let { AskFilmlySearch.formatTimestamp(it) }.orEmpty()
    val footnote = listOfNotNull(
        result.reason.takeIf { it.isNotEmpty() },
        timestamp.takeIf { it.isNotEmpty() }
    ).joinToString(" · ")

    FilmlyCard(
        radius = 16.dp,
        padding = PaddingValues(16.dp),
        onClick = onClick,
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(
                imageVector = if (result.isScene) Icons.Rounded.PlayCircleOutline else Icons.Outlined.Movie,
                contentDescription = null,
                tint = c.accent,
                modifier = Modifier.size(30.dp)
            )
            Spacer(Modifier.width(14.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = result.title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(13, FontWeight.Bold)
                )
                if (result.snippet.isNotEmpty()) {
                    Spacer(Modifier.height(5.dp))
                    Text(
                        text = result.snippet,
                        color = c.textSecondary,
                        style = filmlyTextStyle(13),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Spacer(Modifier.height(6.dp))
                Text(
                    text = footnote,
                    color = c.textMuted,
                    style = filmlyTextStyle(12)
                )
            }
            if (result.isScene) {
                Icon(
                    imageVector = Icons.Rounded.ChevronRight,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(20.dp)
                )
            }
        }
    }
}
