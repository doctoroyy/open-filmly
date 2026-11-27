package com.openfilmly.open_filmly.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowOutward
import androidx.compose.material.icons.outlined.Forum
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.TravelExplore
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.intelligence.LibraryQuickSearchResult
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.ShellSearchSession
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyFloatingDecoration
import com.openfilmly.open_filmly.ui.design.filmlyInputTextStyle
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

// ─────────────────────────────────────────────────────────────────────────────
// 壳层之上的全局浮层：全局搜索（⌘/Ctrl+F、首页搜索按钮、侧边栏搜索框）与命令面板（⌘/Ctrl+K）。
// 对应 Flutter `lib/widgets/global_search.dart` 与 `lib/widgets/media_command_palette.dart`。
// ─────────────────────────────────────────────────────────────────────────────

@Composable
internal fun ShellGlobalOverlayHost(state: AppState, ui: AppUiSnapshot) {
    val shell = state.shell

    ShellModalOverlay(
        visible = shell.showGlobalSearch,
        barrierAlpha = 0.55f,
        barrierLabel = "搜索",
        durationMillis = 220,
        onDismiss = { shell.showGlobalSearch = false },
        // 220ms easeOutCubic 淡入 + 自上方 4% 滑入。
        contentEnter = fadeIn(tween(220, easing = ShellEaseOutCubic)) +
            slideInVertically(tween(220, easing = ShellEaseOutCubic)) { -(it * 0.04f).toInt() },
        contentExit = fadeOut(tween(220, easing = ShellEaseOutCubic)) +
            slideOutVertically(tween(220, easing = ShellEaseOutCubic)) { -(it * 0.04f).toInt() }
    ) {
        ShellGlobalSearchSheet(state = state, onClose = { shell.showGlobalSearch = false })
    }

    ShellModalOverlay(
        visible = shell.showCommandPalette,
        barrierAlpha = 0.34f,
        barrierLabel = "Search your library",
        durationMillis = 180,
        onDismiss = { shell.showCommandPalette = false },
        // 180ms easeOutCubic 淡入 + 以顶部居中为锚点自 0.985 放大。
        contentEnter = fadeIn(tween(180, easing = ShellEaseOutCubic)) +
            scaleIn(tween(180, easing = ShellEaseOutCubic), 0.985f, TransformOrigin(0.5f, 0f)),
        contentExit = fadeOut(tween(180, easing = ShellEaseOutCubic)) +
            scaleOut(tween(180, easing = ShellEaseOutCubic), 0.985f, TransformOrigin(0.5f, 0f))
    ) {
        ShellCommandPaletteSheet(state = state, onClose = { shell.showCommandPalette = false })
    }
}

/** `showGeneralDialog` 的等价物：可点击关闭的遮罩 + 带转场的内容；系统返回键关闭。 */
@Composable
private fun ShellModalOverlay(
    visible: Boolean,
    barrierAlpha: Float,
    barrierLabel: String,
    durationMillis: Int,
    onDismiss: () -> Unit,
    contentEnter: androidx.compose.animation.EnterTransition,
    contentExit: androidx.compose.animation.ExitTransition,
    content: @Composable () -> Unit
) {
    val transition = remember { MutableTransitionState(false) }
    transition.targetState = visible
    if (!transition.currentState && !transition.targetState) return

    BackHandler(enabled = visible, onBack = onDismiss)
    Box(modifier = Modifier.fillMaxSize()) {
        AnimatedVisibility(
            visibleState = transition,
            enter = fadeIn(tween(durationMillis)),
            exit = fadeOut(tween(durationMillis))
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = barrierAlpha))
                    .semantics { contentDescription = barrierLabel }
                    .pointerInput(Unit) { detectTapGestures { onDismiss() } }
            )
        }
        AnimatedVisibility(visibleState = transition, enter = contentEnter, exit = contentExit) {
            content()
        }
    }
}

/** Flutter 默认 `Divider(height: 1)`：主题线宽 0.5、`divider` 色。 */
@Composable
private fun ShellHairlineDivider() {
    val color = FilmlyTheme.colors.divider
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(1.dp)
            .drawBehind {
                drawLine(
                    color = color,
                    start = Offset(0f, size.height / 2f),
                    end = Offset(size.width, size.height / 2f),
                    strokeWidth = 0.5.dp.toPx()
                )
            }
    )
}

/** 浮层可用区域：避开状态栏 / 导航栏 / 刘海与输入法（Flutter 的对话框不随键盘收缩，内容会被键盘压住，这里修正）。 */
@Composable
private fun Modifier.shellOverlayBounds(): Modifier =
    this.windowInsetsPadding(
        WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal)
            .union(WindowInsets.ime.union(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)))
    )

// ───────────────────────────── 全局搜索 ─────────────────────────────

private sealed interface ShellSearchPhase {
    data object Loading : ShellSearchPhase
    data class Failed(val message: String) : ShellSearchPhase
    data class Loaded(val items: List<Media>) : ShellSearchPhase
}

/**
 * 全局搜索面板：距顶 80、最大 640×560、圆角 20 的浮层装饰、内边距 16；
 * 实时检索全库，键盘「搜索」/ 回车打开首个结果。
 */
@Composable
private fun ShellGlobalSearchSheet(state: AppState, onClose: () -> Unit) {
    val c = FilmlyTheme.colors
    val session = remember { ShellSearchSession(state) }
    var query by remember { mutableStateOf("") }
    val trimmed = query.trim()
    var phase by remember { mutableStateOf<ShellSearchPhase>(ShellSearchPhase.Loading) }
    val focusRequester = remember { FocusRequester() }

    LaunchedEffect(Unit) { runCatching { focusRequester.requestFocus() } }
    LaunchedEffect(trimmed) {
        if (trimmed.isEmpty()) return@LaunchedEffect
        phase = ShellSearchPhase.Loading
        phase = try {
            ShellSearchPhase.Loaded(session.searchMedia(trimmed))
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            ShellSearchPhase.Failed(error.message ?: error.toString())
        }
    }

    fun openMedia(media: Media) {
        onClose()
        state.shellPush(AppDestination.MediaDetail(media.id))
    }

    fun openFirstResult() {
        if (trimmed.isEmpty()) return
        (phase as? ShellSearchPhase.Loaded)?.items?.firstOrNull()?.let(::openMedia)
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .shellOverlayBounds()
            .semantics { testTag = "global_search_overlay" },
        contentAlignment = Alignment.TopCenter
    ) {
        // Flutter 原版在窄屏上面板会贴满左右边缘；这里与 iOS 原生版一致留 16 的侧边距。
        val narrow = maxWidth < 672.dp
        val maxSheetHeight = (maxHeight - 80.dp - 16.dp).coerceIn(160.dp, 560.dp)
        Column(
            modifier = Modifier
                .padding(top = 80.dp)
                .padding(horizontal = if (narrow) 16.dp else 0.dp)
                .widthIn(max = 640.dp)
                .fillMaxWidth()
                .heightIn(max = maxSheetHeight)
                .filmlyFloatingDecoration(radius = 20.dp, color = c.surface1)
                .clip(RoundedCornerShape(20.dp))
                // 面板内的点击不穿透到遮罩。
                .pointerInput(Unit) { detectTapGestures { } }
                .padding(16.dp)
        ) {
            // 输入行
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    imageVector = Icons.Rounded.Search,
                    contentDescription = null,
                    tint = c.textSecondary,
                    modifier = Modifier.size(22.dp)
                )
                Spacer(Modifier.width(12.dp))
                BasicTextField(
                    value = query,
                    onValueChange = { query = it },
                    singleLine = true,
                    textStyle = filmlyInputTextStyle(18, FontWeight.Medium, color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { openFirstResult() }),
                    modifier = Modifier
                        .weight(1f)
                        .focusRequester(focusRequester)
                        .semantics { testTag = "global_search_field" }
                        .onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                            when (event.key) {
                                Key.Escape -> {
                                    onClose()
                                    true
                                }
                                Key.Enter, Key.NumPadEnter -> {
                                    openFirstResult()
                                    true
                                }
                                else -> false
                            }
                        },
                    decorationBox = { inner ->
                        Box(contentAlignment = Alignment.CenterStart) {
                            if (query.isEmpty()) {
                                Text(
                                    text = "搜索全部影片、剧集…",
                                    color = c.textMuted,
                                    style = filmlyInputTextStyle(18, FontWeight.Normal),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            inner()
                        }
                    }
                )
                // Material `IconButton`：48×48 触控区、24 图标。
                Box(
                    modifier = Modifier
                        .size(48.dp)
                        .semantics { testTag = "global_search_close" }
                        .filmlyClickable(role = Role.Button, onClickLabel = "关闭", onClick = onClose),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "关闭",
                        tint = c.textSecondary,
                        modifier = Modifier.size(24.dp)
                    )
                }
            }
            Spacer(Modifier.height(12.dp))

            // 结果区
            Box(modifier = Modifier.weight(1f, fill = false)) {
                when {
                    trimmed.isEmpty() -> ShellSearchHint("输入关键词以搜索整个媒体库")
                    else -> when (val current = phase) {
                        ShellSearchPhase.Loading -> Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(24.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(36.dp),
                                color = c.accent,
                                strokeWidth = 2.dp,
                                trackColor = Color.Transparent
                            )
                        }

                        is ShellSearchPhase.Failed -> ShellSearchHint("搜索失败：${current.message}")
                        is ShellSearchPhase.Loaded ->
                            if (current.items.isEmpty()) {
                                ShellSearchHint("没有找到与 “$trimmed” 相关的内容")
                            } else {
                                // 结果少时面板随内容收缩，多时在最大高度内滚动（`shrinkWrap` ListView）。
                                LazyColumn(
                                    verticalArrangement = androidx.compose.foundation.layout.Arrangement.spacedBy(6.dp)
                                ) {
                                    items(current.items, key = { it.id }) { media ->
                                        ShellSearchResultTile(media = media, onTap = { openMedia(media) })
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
private fun ShellSearchHint(message: String) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 40.dp, horizontal = 16.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(
            text = message,
            color = FilmlyTheme.colors.textMuted,
            style = filmlyTextStyle(14),
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun ShellSearchResultTile(media: Media, onTap: () -> Unit) {
    val c = FilmlyTheme.colors
    val plateShape = RoundedCornerShape(10.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(14.dp))
            .filmlyClickable(role = Role.Button, onClick = onTap)
            .padding(horizontal = 8.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(36.dp)
                .background(c.iconPlateBg, plateShape)
                .border(FilmlyColors.borderWidth, c.borderSubtle, plateShape),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = if (media.type == MediaType.TV) Icons.Rounded.LiveTv else Icons.Rounded.Movie,
                contentDescription = null,
                tint = c.iconPlateFg,
                modifier = Modifier.size(18.dp)
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = media.title,
                color = c.textPrimary,
                style = filmlyTextStyle(15, FontWeight.Medium),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (media.year.isNotEmpty()) {
                Text(text = media.year, color = c.textMuted, style = filmlyTextStyle(12))
            }
        }
        val rating = media.rating?.takeIf { it.isNotEmpty() }
        if (rating != null) {
            Text(
                text = "★ ${MediaLibraryBrowser.formatRating(rating)}",
                color = c.ratingGold,
                style = filmlyTextStyle(13, FontWeight.SemiBold, tabularFigures = true),
                maxLines = 1
            )
        }
    }
}

// ───────────────────────────── 命令面板 ─────────────────────────────

private enum class ShellPaletteAction { OPEN_RESULT, ASK_ALL, CONTINUE_CONVERSATION }

private data class ShellPaletteEntry(
    val action: ShellPaletteAction,
    val result: LibraryQuickSearchResult? = null
)

private sealed interface ShellPalettePhase {
    data object Loading : ShellPalettePhase
    data class Failed(val message: String) : ShellPalettePhase
    data class Loaded(val items: List<LibraryQuickSearchResult>) : ShellPalettePhase
}

/**
 * 命令面板：搜索直接打开媒体库目的地；只有显式移交才会开启一段 Filmly 对话。
 * 面板距顶 12% 屏高、左右 20、底 24；最大 720×640，圆角 16 的浮层装饰。
 */
@Composable
private fun ShellCommandPaletteSheet(state: AppState, onClose: () -> Unit) {
    val c = FilmlyTheme.colors
    val session = remember { ShellSearchSession(state) }
    var query by remember { mutableStateOf("") }
    val trimmed = query.trim()
    var selectedIndex by remember { mutableIntStateOf(0) }
    var phase by remember { mutableStateOf<ShellPalettePhase>(ShellPalettePhase.Loading) }
    var recent by remember { mutableStateOf<List<LibraryQuickSearchResult>>(emptyList()) }
    val focusRequester = remember { FocusRequester() }

    LaunchedEffect(Unit) {
        runCatching { focusRequester.requestFocus() }
        recent = session.recentDestinations()
    }
    LaunchedEffect(trimmed) {
        if (trimmed.isEmpty()) return@LaunchedEffect
        phase = ShellPalettePhase.Loading
        phase = try {
            ShellPalettePhase.Loaded(session.quickSearch(trimmed))
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (error: Throwable) {
            ShellPalettePhase.Failed(error.message ?: error.toString())
        }
    }

    val loaded = (phase as? ShellPalettePhase.Loaded)?.items
    val mediaHits = loaded?.filter { !it.isScene }?.take(5).orEmpty()
    val momentHits = loaded?.filter { it.isScene }?.take(5).orEmpty()
    val continueEntry = ShellPaletteEntry(ShellPaletteAction.CONTINUE_CONVERSATION)
    val entries: List<ShellPaletteEntry> = when {
        trimmed.isEmpty() ->
            recent.map { ShellPaletteEntry(ShellPaletteAction.OPEN_RESULT, it) } + continueEntry
        phase is ShellPalettePhase.Loading -> emptyList()
        phase is ShellPalettePhase.Failed -> listOf(continueEntry)
        loaded.isNullOrEmpty() -> listOf(ShellPaletteEntry(ShellPaletteAction.ASK_ALL), continueEntry)
        else -> (mediaHits + momentHits).map { ShellPaletteEntry(ShellPaletteAction.OPEN_RESULT, it) } +
            continueEntry
    }
    val effectiveIndex = if (entries.isEmpty()) 0 else selectedIndex.coerceIn(0, entries.size - 1)

    fun openResult(result: LibraryQuickSearchResult) {
        onClose()
        val id = result.mediaId ?: return
        val startMs = result.startMs
        if (result.isScene && startMs != null) {
            state.openPlayer(id, result.episodeId, startMs.toLong())
        } else {
            state.shellPush(AppDestination.MediaDetail(id))
        }
    }

    // 未解锁时先弹出 AI Pro 付费墙，用户买断或恢复后再继续跳转。
    fun openAgent() {
        val prompt = trimmed
        onClose()
        state.requireAiPro { state.openAgent(prompt.ifEmpty { null }) }
    }

    fun openAskFilmly() {
        val q = trimmed
        onClose()
        state.requireAiPro { state.openAskFilmly(q.ifEmpty { null }) }
    }

    fun activateSelected() {
        if (entries.isEmpty()) {
            if (trimmed.isEmpty()) openAgent() else openAskFilmly()
            return
        }
        val entry = entries[effectiveIndex]
        when (entry.action) {
            ShellPaletteAction.OPEN_RESULT -> entry.result?.let(::openResult)
            ShellPaletteAction.ASK_ALL -> openAskFilmly()
            ShellPaletteAction.CONTINUE_CONVERSATION -> openAgent()
        }
    }

    BoxWithConstraints(
        modifier = Modifier
            .fillMaxSize()
            .shellOverlayBounds(),
        contentAlignment = Alignment.TopCenter
    ) {
        val topInset = maxOf(maxHeight * 0.12f, 0.dp)
        val available = maxHeight - topInset - 24.dp
        Column(
            modifier = Modifier
                .padding(start = 20.dp, top = topInset, end = 20.dp, bottom = 24.dp)
                .widthIn(max = 720.dp)
                .fillMaxWidth()
                .heightIn(max = available.coerceIn(220.dp, 640.dp))
                .filmlyFloatingDecoration(radius = 16.dp, color = c.surface1)
                .clip(RoundedCornerShape(16.dp))
                .pointerInput(Unit) { detectTapGestures { } }
                .semantics { testTag = "media_command_palette" }
        ) {
            // 输入栏
            Row(
                modifier = Modifier.padding(start = 18.dp, top = 16.dp, end = 14.dp, bottom = 15.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(
                    imageVector = Icons.Rounded.Search,
                    contentDescription = null,
                    tint = c.textMuted,
                    modifier = Modifier.size(20.dp)
                )
                Spacer(Modifier.width(12.dp))
                BasicTextField(
                    value = query,
                    onValueChange = {
                        query = it
                        selectedIndex = 0
                    },
                    singleLine = true,
                    textStyle = filmlyInputTextStyle(17, FontWeight.Medium, letterSpacing = -0.2, color = c.textPrimary),
                    cursorBrush = SolidColor(c.accent),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { activateSelected() }),
                    modifier = Modifier
                        .weight(1f)
                        .focusRequester(focusRequester)
                        .semantics { testTag = "media_command_palette_field" }
                        .onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                            when {
                                event.key == Key.Escape ||
                                    (event.key == Key.K && (event.isMetaPressed || event.isCtrlPressed)) -> {
                                    onClose()
                                    true
                                }

                                entries.isNotEmpty() && event.key == Key.DirectionDown -> {
                                    selectedIndex = (effectiveIndex + 1) % entries.size
                                    true
                                }

                                entries.isNotEmpty() && event.key == Key.DirectionUp -> {
                                    selectedIndex = (effectiveIndex - 1 + entries.size) % entries.size
                                    true
                                }

                                event.key == Key.Enter || event.key == Key.NumPadEnter -> {
                                    if (event.isShiftPressed) openAgent() else activateSelected()
                                    true
                                }

                                else -> false
                            }
                        },
                    decorationBox = { inner ->
                        Box(contentAlignment = Alignment.CenterStart) {
                            if (query.isEmpty()) {
                                Text(
                                    text = "Search your library",
                                    color = c.textMuted,
                                    style = filmlyInputTextStyle(17, FontWeight.Normal),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            inner()
                        }
                    }
                )
                Spacer(Modifier.width(8.dp))
                // Flutter 这里在「ESC 提示」与 48dp 的清除按钮之间切换，输入第一个字时整行会跳高；
                // 改为固定高度的尾部槽位，避免跳动。
                Box(modifier = Modifier.height(26.dp), contentAlignment = Alignment.Center) {
                    if (query.isNotEmpty()) {
                        Box(
                            modifier = Modifier
                                .size(26.dp)
                                .filmlyClickable(role = Role.Button, onClickLabel = "Clear") {
                                    query = ""
                                    selectedIndex = 0
                                    runCatching { focusRequester.requestFocus() }
                                },
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.Close,
                                contentDescription = "Clear",
                                tint = c.textPrimary,
                                modifier = Modifier.size(19.dp)
                            )
                        }
                    } else {
                        ShellKeyHint("ESC")
                    }
                }
            }
            ShellHairlineDivider()

            // 主体
            Box(modifier = Modifier.weight(1f, fill = false)) {
                when {
                    trimmed.isEmpty() -> ShellPaletteEmptyState(
                        recent = recent,
                        selectedIndex = effectiveIndex,
                        onOpenResult = ::openResult,
                        onContinue = ::openAgent
                    )

                    phase is ShellPalettePhase.Loading -> Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(230.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(36.dp),
                            color = c.primary,
                            strokeWidth = 2.dp,
                            trackColor = Color.Transparent
                        )
                    }

                    phase is ShellPalettePhase.Failed -> ShellPaletteNotice(
                        icon = Icons.Rounded.CloudOff,
                        title = "Search is temporarily unavailable",
                        detail = (phase as ShellPalettePhase.Failed).message
                    )

                    else -> ShellPaletteResults(
                        media = mediaHits,
                        moments = momentHits,
                        selectedIndex = effectiveIndex,
                        onOpenResult = ::openResult,
                        onAskAll = ::openAskFilmly,
                        onContinue = ::openAgent
                    )
                }
            }
            ShellHairlineDivider()

            // 底栏按键提示
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 18.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                ShellKeyHint("↑↓ Navigate")
                Spacer(Modifier.width(8.dp))
                ShellKeyHint("↵ Open")
                Spacer(Modifier.width(8.dp))
                ShellKeyHint("⇧↵ Continue")
                Spacer(Modifier.weight(1f))
                ShellKeyHint("Esc")
            }
        }
    }
}

@Composable
private fun ShellPaletteEmptyState(
    recent: List<LibraryQuickSearchResult>,
    selectedIndex: Int,
    onOpenResult: (LibraryQuickSearchResult) -> Unit,
    onContinue: () -> Unit
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(start = 18.dp, top = 16.dp, end = 18.dp, bottom = 18.dp)
    ) {
        ShellSectionLabel("SEARCH YOUR LIBRARY")
        Spacer(Modifier.height(9.dp))
        Text(
            text = "Type a title, a person, a line, or the moment you remember.",
            color = c.textSecondary,
            style = filmlyTextStyle(13, lineHeight = 1.45)
        )
        Spacer(Modifier.height(10.dp))
        Text(
            text = "e.g. 唐朝诡事录 · 雨夜 长安 · 宫崎骏",
            color = c.textMuted.copy(alpha = c.textMuted.alpha * 0.9f),
            style = filmlyTextStyle(12)
        )
        if (recent.isNotEmpty()) {
            Spacer(Modifier.height(16.dp))
            ShellSectionLabel("RECENT")
            Spacer(Modifier.height(6.dp))
            recent.forEachIndexed { index, result ->
                ShellPaletteResultRow(
                    result = result,
                    resultIndex = index,
                    selected = index == selectedIndex,
                    onTap = { onOpenResult(result) }
                )
            }
        }
        Spacer(Modifier.height(12.dp))
        ShellPaletteCommandRow(
            tag = "media_command_palette_continue_conversation",
            icon = Icons.Rounded.ArrowOutward,
            title = "Continue in Filmly",
            subtitle = "Use a durable conversation for a question or a safe plan",
            outcome = "Ask",
            selected = recent.size == selectedIndex,
            onTap = onContinue
        )
    }
}

@Composable
private fun ShellPaletteResults(
    media: List<LibraryQuickSearchResult>,
    moments: List<LibraryQuickSearchResult>,
    selectedIndex: Int,
    onOpenResult: (LibraryQuickSearchResult) -> Unit,
    onAskAll: () -> Unit,
    onContinue: () -> Unit
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(start = 18.dp, top = 14.dp, end = 18.dp, bottom = 12.dp)
    ) {
        if (media.isEmpty() && moments.isEmpty()) {
            ShellSectionLabel("NO LOCAL MATCHES")
            Spacer(Modifier.height(10.dp))
            Text(
                text = "Try a title, a person, or describe a moment you remember.",
                color = c.textSecondary,
                style = filmlyTextStyle(13, lineHeight = 1.4)
            )
            Spacer(Modifier.height(14.dp))
            ShellSectionLabel("ASK")
            Spacer(Modifier.height(6.dp))
            ShellPaletteCommandRow(
                tag = "media_command_palette_ask_all",
                icon = Icons.Rounded.TravelExplore,
                title = "Search all in Ask Filmly",
                subtitle = "Open the full search workspace with this query",
                outcome = "Open",
                selected = selectedIndex == 0,
                onTap = onAskAll
            )
            ShellPaletteCommandRow(
                tag = "media_command_palette_continue_conversation",
                icon = Icons.Outlined.Forum,
                title = "Continue in Filmly",
                subtitle = "Ask a follow-up or prepare a safe plan",
                outcome = "Ask",
                selected = selectedIndex == 1,
                onTap = onContinue
            )
            return@Column
        }

        var entryIndex = 0
        if (media.isNotEmpty()) {
            ShellSectionLabel("BEST MATCH", modifier = Modifier.padding(bottom = 6.dp))
            media.forEach { result ->
                val index = entryIndex
                ShellPaletteResultRow(
                    result = result,
                    resultIndex = index,
                    selected = index == selectedIndex,
                    onTap = { onOpenResult(result) }
                )
                entryIndex += 1
            }
        }
        if (moments.isNotEmpty()) {
            ShellSectionLabel(
                "MOMENTS",
                modifier = Modifier.padding(top = if (media.isEmpty()) 0.dp else 10.dp, bottom = 6.dp)
            )
            moments.forEach { result ->
                val index = entryIndex
                ShellPaletteResultRow(
                    result = result,
                    resultIndex = index,
                    selected = index == selectedIndex,
                    onTap = { onOpenResult(result) }
                )
                entryIndex += 1
            }
        }
        ShellSectionLabel("ASK", modifier = Modifier.padding(top = 10.dp, bottom = 6.dp))
        ShellPaletteCommandRow(
            tag = "media_command_palette_continue_conversation",
            icon = Icons.Outlined.Forum,
            title = "Continue in Filmly",
            subtitle = "Ask a follow-up or prepare a safe plan",
            outcome = "Ask",
            selected = entryIndex == selectedIndex,
            onTap = onContinue
        )
    }
}

/** 选中态行底：`accentSoft` 填充 + 左侧 2dp 强调色条，圆角 10，120ms 过渡。 */
@Composable
private fun Modifier.shellPaletteRowBackground(selected: Boolean): Modifier {
    val c = FilmlyTheme.colors
    val fill by animateColorAsState(
        if (selected) c.accentSoft else Color.Transparent,
        tween(120),
        label = "paletteRowFill"
    )
    val bar by animateColorAsState(
        if (selected) c.accent else Color.Transparent,
        tween(120),
        label = "paletteRowBar"
    )
    return this
        .clip(RoundedCornerShape(10.dp))
        .drawBehind {
            drawRect(fill)
            drawRect(bar, size = Size(2.dp.toPx(), size.height))
        }
}

@Composable
private fun ShellPaletteResultRow(
    result: LibraryQuickSearchResult,
    resultIndex: Int,
    selected: Boolean,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    val outcome = if (result.isScene) {
        result.startMs?.let { "Play ${shellFormatTimestamp(it)}" } ?: "Play"
    } else {
        "Open"
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics {
                testTag = "media_command_result_$resultIndex"
                this.selected = selected
            }
            .shellPaletteRowBackground(selected)
            .filmlyClickable(role = Role.Button, onClick = onTap)
            .padding(start = 10.dp, top = 10.dp, end = 12.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(38.dp)
                .background(if (result.isScene) c.accentSoft else c.surface2, RoundedCornerShape(11.dp)),
            contentAlignment = Alignment.Center
        ) {
            Icon(
                imageVector = if (result.isScene) Icons.Rounded.PlayArrow else Icons.Outlined.Movie,
                contentDescription = null,
                tint = if (result.isScene) c.accent else c.textSecondary,
                modifier = Modifier.size(24.dp)
            )
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = result.title,
                    color = c.textPrimary,
                    style = filmlyTextStyle(13, FontWeight.SemiBold),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (!result.year.isNullOrEmpty()) {
                    Spacer(Modifier.width(6.dp))
                    Text(text = result.year.orEmpty(), color = c.textMuted, style = filmlyTextStyle(12), maxLines = 1)
                }
            }
            if (result.snippet.isNotEmpty()) {
                Text(
                    text = result.snippet,
                    color = c.textSecondary,
                    style = filmlyTextStyle(12),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 3.dp)
                )
            }
            Spacer(Modifier.height(5.dp))
            Text(text = result.reason, color = c.textMuted, style = filmlyTextStyle(11))
        }
        Spacer(Modifier.width(10.dp))
        Text(
            text = outcome,
            color = if (result.isScene) c.accent else c.textSecondary,
            style = filmlyTextStyle(11, FontWeight.Bold),
            maxLines = 1
        )
    }
}

@Composable
private fun ShellPaletteCommandRow(
    tag: String,
    icon: ImageVector,
    title: String,
    subtitle: String,
    outcome: String,
    selected: Boolean,
    onTap: () -> Unit
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .semantics {
                testTag = tag
                this.selected = selected
            }
            .shellPaletteRowBackground(selected)
            .filmlyClickable(role = Role.Button, onClick = onTap)
            .padding(start = 10.dp, top = 10.dp, end = 12.dp, bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(imageVector = icon, contentDescription = null, tint = c.textSecondary, modifier = Modifier.size(20.dp))
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, color = c.textPrimary, style = filmlyTextStyle(13, FontWeight.SemiBold))
            Spacer(Modifier.height(2.dp))
            Text(text = subtitle, color = c.textMuted, style = filmlyTextStyle(12))
        }
        Text(
            text = outcome,
            color = c.textSecondary,
            style = filmlyTextStyle(11, FontWeight.Bold),
            maxLines = 1
        )
    }
}

@Composable
private fun ShellPaletteNotice(icon: ImageVector, title: String, detail: String) {
    val c = FilmlyTheme.colors
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(220.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 42.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Icon(imageVector = icon, contentDescription = null, tint = c.textMuted, modifier = Modifier.size(28.dp))
            Spacer(Modifier.height(12.dp))
            Text(
                text = title,
                color = c.textPrimary,
                style = filmlyTextStyle(13, FontWeight.SemiBold),
                textAlign = TextAlign.Center
            )
            Spacer(Modifier.height(5.dp))
            Text(
                text = detail,
                color = c.textMuted,
                style = filmlyTextStyle(12),
                textAlign = TextAlign.Center,
                maxLines = 4,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun ShellSectionLabel(label: String, modifier: Modifier = Modifier) {
    Text(
        text = label,
        color = FilmlyTheme.colors.textMuted,
        style = filmlyTextStyle(10, FontWeight.ExtraBold, letterSpacing = 1.05),
        modifier = modifier
    )
}

@Composable
private fun ShellKeyHint(label: String) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(5.dp)
    Text(
        text = label,
        color = c.textSecondary,
        style = filmlyTextStyle(10, FontWeight.SemiBold),
        maxLines = 1,
        modifier = Modifier
            .background(c.surface2, shape)
            .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            .padding(horizontal = 7.dp, vertical = 3.dp)
    )
}

private fun shellFormatTimestamp(ms: Int): String {
    val totalSeconds = ms / 1000
    val hours = totalSeconds / 3600
    val minutes = (totalSeconds % 3600) / 60
    val seconds = totalSeconds % 60
    fun two(n: Int) = n.toString().padStart(2, '0')
    return if (hours > 0) "${two(hours)}:${two(minutes)}:${two(seconds)}" else "${two(minutes)}:${two(seconds)}"
}
