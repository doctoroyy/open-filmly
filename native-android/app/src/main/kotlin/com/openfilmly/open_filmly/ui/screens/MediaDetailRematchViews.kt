package com.openfilmly.open_filmly.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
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
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoFixHigh
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.VpnKey
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.TmdbSearchResult
import com.openfilmly.core.media.searchAll
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.detailMakeMetadataSync
import com.openfilmly.open_filmly.state.detailMakeTmdbService
import com.openfilmly.open_filmly.state.detailTmdbApiKey
import com.openfilmly.open_filmly.state.detailTmdbImageBaseUrl
import com.openfilmly.open_filmly.ui.design.FilmlyBadge
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyInputTextStyle
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// ─────────────────────────────────────────────────────────────────────────────
// 修正影片匹配（移植自 lib/features/library/media_detail_page.dart 的 `_ReMatchDialog` / `_ResultCard`）
// ─────────────────────────────────────────────────────────────────────────────

private enum class MediaDetailRematchFilter(val searchType: MediaType?) {
    ALL(null),
    MOVIE(MediaType.MOVIE),
    TV(MediaType.TV)
}

/**
 * 手动搜索 TMDB 并把当前条目重新匹配到选中的结果。
 * 移动端为 84% 屏高的底部弹层，宽屏为 620×540 的居中对话框。
 */
@Composable
internal fun MediaDetailRematchDialog(
    media: Media,
    state: AppState,
    isMobile: Boolean,
    windowHeight: Dp,
    onClose: () -> Unit,
    onMatched: suspend () -> Unit
) {
    val c = FilmlyTheme.colors
    val scope = rememberCoroutineScope()
    val apiKey = state.detailTmdbApiKey
    val imageBaseUrl = state.detailTmdbImageBaseUrl

    var query by remember(media.id) { mutableStateOf(media.title) }
    var selectedType by remember(media.id) {
        mutableStateOf(
            when (media.type) {
                MediaType.MOVIE -> MediaDetailRematchFilter.MOVIE
                MediaType.TV -> MediaDetailRematchFilter.TV
                MediaType.UNKNOWN -> MediaDetailRematchFilter.ALL
            }
        )
    }
    var results by remember { mutableStateOf<List<TmdbSearchResult>>(emptyList()) }
    var isLoading by remember { mutableStateOf(false) }
    var isMatching by remember { mutableStateOf(false) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var searchSerial by remember { mutableIntStateOf(0) }

    fun performSearch() {
        val currentKey = state.detailTmdbApiKey
        if (currentKey.isEmpty()) return
        val keyword = query.trim()
        if (keyword.isEmpty()) return

        searchSerial += 1
        val serial = searchSerial
        isLoading = true
        errorMessage = null

        scope.launch {
            val service = state.detailMakeTmdbService()
            val items = try {
                withContext(Dispatchers.IO) {
                    service.searchAll(
                        query = keyword,
                        apiKey = currentKey,
                        type = selectedType.searchType
                    )
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                if (serial == searchSerial) {
                    errorMessage = "搜索出错：${error.message ?: error}"
                    isLoading = false
                }
                return@launch
            }
            if (serial != searchSerial) return@launch
            results = items
            isLoading = false
        }
    }

    fun applyMatch(result: TmdbSearchResult, dismissSheet: (() -> Unit)? = null) {
        val currentKey = state.detailTmdbApiKey
        if (currentKey.isEmpty() || isMatching) return
        isMatching = true
        errorMessage = null

        scope.launch {
            try {
                val sync = state.detailMakeMetadataSync()
                val success = withContext(Dispatchers.IO) {
                    sync.manualMatch(
                        mediaId = media.id,
                        tmdbId = result.id,
                        type = result.type,
                        apiKey = currentKey
                    )
                }
                if (success) {
                    onMatched()
                    state.showToast("已成功重新匹配为《${result.title}》")
                    if (dismissSheet != null) dismissSheet() else onClose()
                } else {
                    isMatching = false
                    errorMessage = "匹配失败，无法获取影片详情。"
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                isMatching = false
                errorMessage = "匹配过程发生异常：${error.message ?: error}"
            }
        }
    }

    LaunchedEffect(media.id, apiKey) {
        if (apiKey.isNotEmpty()) performSearch()
    }

    val panelBody: @Composable (dismissAction: () -> Unit) -> Unit = { dismissAction ->
        Box(modifier = Modifier.fillMaxSize()) {
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(
                        start = if (isMobile) 18.dp else 24.dp,
                        top = if (isMobile) 10.dp else 24.dp,
                        end = if (isMobile) 18.dp else 24.dp,
                        bottom = if (isMobile) 16.dp else 24.dp
                    )
            ) {
                if (isMobile) {
                    MediaDetailSheetGrabber(Modifier.align(Alignment.CenterHorizontally))
                    Spacer(Modifier.height(12.dp))
                }

                // 头部
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(
                        imageVector = Icons.Rounded.AutoFixHigh,
                        contentDescription = null,
                        tint = c.accent,
                        modifier = Modifier.size(22.dp)
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = "修正影片匹配",
                        color = c.textPrimary,
                        style = filmlyTextStyle(19, FontWeight.Bold),
                        modifier = Modifier.weight(1f)
                    )
                    Box(
                        modifier = Modifier
                            .size(if (isMobile) 48.dp else 40.dp)
                            .clip(CircleShape)
                            .filmlyTag("re-match_close_button")
                            .filmlyClickable(
                                enabled = !isMatching,
                                role = Role.Button,
                                onClickLabel = "关闭",
                                onClick = dismissAction
                            ),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Close,
                            contentDescription = "关闭",
                            tint = c.textSecondary,
                            modifier = Modifier.size(20.dp)
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))

                if (apiKey.isEmpty()) {
                    // 未配置 TMDB Key
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.VpnKey,
                            contentDescription = null,
                            tint = c.textMuted,
                            modifier = Modifier.size(44.dp)
                        )
                        Spacer(Modifier.height(16.dp))
                        Text(
                            text = "未配置 TMDB API 密钥",
                            color = c.textPrimary,
                            style = filmlyTextStyle(16, FontWeight.SemiBold)
                        )
                        Spacer(Modifier.height(8.dp))
                        Text(
                            text = "请先前往设置配置 TMDB API Key",
                            color = c.textSecondary,
                            style = filmlyTextStyle(13),
                            textAlign = TextAlign.Center
                        )
                        Spacer(Modifier.height(18.dp))
                        FilmlyButton(
                            text = "去设置",
                            icon = Icons.Rounded.Settings,
                            variant = FilmlyButtonVariant.ACCENT,
                            onClick = {
                                onClose()
                                state.shellPush(AppDestination.Config)
                            }
                        )
                    }
                } else {
                    // 搜索与类型过滤
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Row(
                            modifier = Modifier
                                .weight(1f)
                                .height(40.dp)
                                .filmlyInsetDecoration(radius = 10.dp)
                                .padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Search,
                                contentDescription = null,
                                tint = c.textMuted,
                                modifier = Modifier.size(18.dp)
                            )
                            Spacer(Modifier.width(8.dp))
                            BasicTextField(
                                value = query,
                                onValueChange = { query = it },
                                singleLine = true,
                                textStyle = filmlyInputTextStyle(13.5, color = c.textPrimary),
                                cursorBrush = SolidColor(c.accent),
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                                keyboardActions = KeyboardActions(onSearch = { performSearch() }),
                                modifier = Modifier
                                    .weight(1f)
                                    .filmlyTag("re-match_search_input"),
                                decorationBox = { innerTextField ->
                                    Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.CenterStart) {
                                        if (query.isEmpty()) {
                                            Text(
                                                text = "输入影片名字搜索...",
                                                color = c.textMuted,
                                                style = filmlyInputTextStyle(13.5),
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis
                                            )
                                        }
                                        innerTextField()
                                    }
                                }
                            )
                        }
                        Spacer(Modifier.width(10.dp))
                        FilmlyButton(
                            text = "搜索",
                            variant = FilmlyButtonVariant.ACCENT,
                            height = 40.dp,
                            tag = "re-match_search_button",
                            onClick = { performSearch() }
                        )
                    }
                    Spacer(Modifier.height(12.dp))

                    // 类型选择 tabs
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RematchFilterTab(
                            label = "全部",
                            selected = selectedType == MediaDetailRematchFilter.ALL,
                            tag = "re-match_filter_all",
                            onClick = {
                                if (selectedType != MediaDetailRematchFilter.ALL) {
                                    selectedType = MediaDetailRematchFilter.ALL
                                    performSearch()
                                }
                            }
                        )
                        RematchFilterTab(
                            label = "电影",
                            selected = selectedType == MediaDetailRematchFilter.MOVIE,
                            tag = "re-match_filter_movie",
                            onClick = {
                                if (selectedType != MediaDetailRematchFilter.MOVIE) {
                                    selectedType = MediaDetailRematchFilter.MOVIE
                                    performSearch()
                                }
                            }
                        )
                        RematchFilterTab(
                            label = "电视剧",
                            selected = selectedType == MediaDetailRematchFilter.TV,
                            tag = "re-match_filter_tv",
                            onClick = {
                                if (selectedType != MediaDetailRematchFilter.TV) {
                                    selectedType = MediaDetailRematchFilter.TV
                                    performSearch()
                                }
                            }
                        )
                    }
                    Spacer(Modifier.height(14.dp))

                    val err = errorMessage
                    if (!err.isNullOrEmpty()) {
                        Text(
                            text = err,
                            color = c.danger,
                            style = filmlyTextStyle(12.5),
                            modifier = Modifier.padding(bottom = 12.dp)
                        )
                    }

                    // 搜索结果
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                    ) {
                        when {
                            isLoading -> {
                                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                                    FilmlyLoadingIndicator()
                                }
                            }

                            results.isEmpty() -> {
                                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                                    Text(
                                        text = "未找到匹配条目，请修改关键字重新检索。",
                                        color = c.textMuted,
                                        style = filmlyTextStyle(13.5),
                                        textAlign = TextAlign.Center
                                    )
                                }
                            }

                            else -> {
                                LazyColumn(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .filmlyBouncingOverscroll(),
                                    contentPadding = PaddingValues(top = 4.dp, bottom = 8.dp),
                                    verticalArrangement = Arrangement.spacedBy(10.dp)
                                ) {
                                    itemsIndexed(
                                        items = results,
                                        key = { _, item -> "${item.type.rawValue}_${item.id}" }
                                    ) { index, item ->
                                        MediaDetailRematchResultCard(
                                            result = item,
                                            state = state,
                                            imageBaseUrl = imageBaseUrl,
                                            tag = "re-match_result_$index",
                                            onClick = {
                                                applyMatch(
                                                    result = item,
                                                    dismissSheet = if (isMobile) dismissAction else null
                                                )
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            if (isMatching) {
                BackHandler(enabled = true) { }
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(c.canvas.copy(alpha = 0.88f))
                        .pointerInput(Unit) { detectTapGestures { } },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    FilmlyLoadingIndicator()
                    Spacer(Modifier.height(16.dp))
                    Text(
                        text = "正在同步更新影片元数据...",
                        color = c.textPrimary,
                        style = filmlyTextStyle(14, FontWeight.SemiBold)
                    )
                }
            }
        }
    }

    if (isMobile) {
        MediaDetailBottomSheet(
            onDismiss = onClose,
            dismissible = !isMatching
        ) { dismiss ->
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .imePadding()
                    .heightIn(min = 320.dp, max = windowHeight * 0.84f)
                    .height(windowHeight * 0.84f)
            ) {
                panelBody(dismiss)
            }
        }
        return
    }

    Dialog(
        onDismissRequest = { if (!isMatching) onClose() },
        properties = DialogProperties(
            usePlatformDefaultWidth = false,
            dismissOnBackPress = !isMatching,
            dismissOnClickOutside = !isMatching
        )
    ) {
        val shape = RoundedCornerShape(18.dp)
        Box(
            modifier = Modifier
                .padding(24.dp)
                .widthIn(max = 620.dp)
                .heightIn(max = 540.dp)
                .fillMaxWidth(0.92f)
                .fillMaxHeight(0.85f)
                .filmlyShadow(c.cardShadow, shape)
                .clip(shape)
                .background(c.surface1, shape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
        ) {
            panelBody(onClose)
        }
    }
}

@Composable
private fun RematchFilterTab(
    label: String,
    selected: Boolean,
    tag: String,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(15.dp)
    val bg by animateColorAsState(if (selected) c.primary else c.surface2, tween(160), label = "rematchTabBg")
    val border by animateColorAsState(if (selected) c.primary else c.borderSubtle, tween(160), label = "rematchTabBorder")

    Box(
        modifier = Modifier
            .height(30.dp)
            .clip(shape)
            .background(bg, shape)
            .border(FilmlyColors.borderWidth, border, shape)
            .semantics {
                testTag = tag
                this.selected = selected
            }
            .filmlyClickable(role = Role.Tab, onClick = onClick)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = label,
            color = if (selected) c.onPrimary else c.textSecondary,
            style = filmlyTextStyle(12, if (selected) FontWeight.SemiBold else FontWeight.Medium),
            maxLines = 1,
            softWrap = false
        )
    }
}

@Composable
private fun MediaDetailRematchResultCard(
    result: TmdbSearchResult,
    state: AppState,
    imageBaseUrl: String,
    tag: String,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    val isMovie = result.type == MediaType.MOVIE
    val interaction = remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()

    val bg by animateColorAsState(if (hovered) c.surface3 else c.surface2, tween(180), label = "rematchCardBg")
    val borderColor by animateColorAsState(
        if (hovered) c.accent.copy(alpha = 0.55f) else c.borderSubtle,
        tween(180),
        label = "rematchCardBorder"
    )
    val offsetY by animateDpAsState(if (hovered) (-3).dp else 0.dp, tween(180), label = "rematchCardLift")
    val shape = RoundedCornerShape(12.dp)

    val yearText = remember(result.releaseDate) {
        if (result.releaseDate.length >= 4) result.releaseDate.substring(0, 4) else "未知年份"
    }
    val posterUrl = remember(result.posterPath, imageBaseUrl) {
        MediaDetailLibrary.networkImageUrl(result.posterPath, size = "w500", imageBaseUrl = imageBaseUrl)
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .offset(y = offsetY)
            .then(if (hovered) Modifier.filmlyShadow(c.cardShadow, shape) else Modifier)
            .clip(shape)
            .background(bg, shape)
            .border(if (hovered) 1.dp else FilmlyColors.borderWidth, borderColor, shape)
            .hoverable(interaction)
            .filmlyTag(tag)
            .filmlyClickable(role = Role.Button, onClick = onClick)
            .padding(12.dp),
        verticalAlignment = Alignment.Top
    ) {
        val posterPlaceholder: @Composable () -> Unit = {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(c.surface3),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Rounded.Movie,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(20.dp)
                )
            }
        }
        Box(
            modifier = Modifier
                .size(width = 44.dp, height = 66.dp)
                .clip(RoundedCornerShape(6.dp))
        ) {
            if (posterUrl == null) {
                posterPlaceholder()
            } else {
                MediaDetailFallbackImage(
                    state = state,
                    candidates = listOf(posterUrl),
                    decodeWidthPx = 180,
                    modifier = Modifier.fillMaxSize(),
                    fallback = { posterPlaceholder() }
                )
            }
        }

        Spacer(Modifier.width(14.dp))

        Column(modifier = Modifier.weight(1f)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = result.title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(14.5, FontWeight.Bold),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(8.dp))
                FilmlyBadge(
                    label = if (isMovie) "电影" else "电视剧",
                    accent = isMovie,
                    padding = PaddingValues(horizontal = 6.dp, vertical = 2.dp)
                )
            }
            Spacer(Modifier.height(4.dp))
            Text(
                text = yearText,
                color = c.textMuted,
                style = filmlyTextStyle(12)
            )
            Spacer(Modifier.height(6.dp))
            Text(
                text = result.overview.ifEmpty { "暂无该影片简介数据。" },
                color = c.textSecondary,
                style = filmlyTextStyle(12, lineHeight = 1.4),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}
