package com.openfilmly.open_filmly.ui.screens

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.CheckBox
import androidx.compose.material.icons.rounded.CheckBoxOutlineBlank
import androidx.compose.material.icons.rounded.CloudDone
import androidx.compose.material.icons.rounded.CloudQueue
import androidx.compose.material.icons.rounded.CreateNewFolder
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.Folder
import androidx.compose.material.icons.rounded.InsertDriveFile
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.Movie
import androidx.compose.material.icons.rounded.MovieFilter
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.SelectAll
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.media.MediaLibraryEntryFactory
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.OpenListEntry
import com.openfilmly.core.network.OpenListService
import com.openfilmly.core.network.SmbFileEntry
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.WebDavEntry
import com.openfilmly.core.network.WebDavService
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.SourcesEmbyBrowserModel
import com.openfilmly.open_filmly.state.SourcesOpenListBrowserModel
import com.openfilmly.open_filmly.state.SourcesSmbBrowserModel
import com.openfilmly.open_filmly.state.SourcesWebDavBrowserModel
import com.openfilmly.open_filmly.state.resolvedEmbyUrl
import com.openfilmly.open_filmly.state.resolvedOpenListUrl
import com.openfilmly.open_filmly.state.resolvedWebDavUrl
import com.openfilmly.open_filmly.state.sourcesDescribeError
import com.openfilmly.open_filmly.state.sourcesEnrichMetadata
import com.openfilmly.open_filmly.state.sourcesGoBack
import com.openfilmly.open_filmly.state.sourcesIdsWithoutPoster
import com.openfilmly.open_filmly.state.sourcesImportEmbyLibrary
import com.openfilmly.open_filmly.state.sourcesImportOpenListFolder
import com.openfilmly.open_filmly.state.sourcesImportSmbFolder
import com.openfilmly.open_filmly.state.sourcesImportWebDavFolder
import com.openfilmly.open_filmly.state.sourcesPlayOpenListFile
import com.openfilmly.open_filmly.state.sourcesPlaySmbFile
import com.openfilmly.open_filmly.state.sourcesPlayWebDavFile
import com.openfilmly.open_filmly.state.sourcesResolve
import com.openfilmly.open_filmly.state.sourcesShowToast
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyEmptyState
import com.openfilmly.open_filmly.ui.design.FilmlyErrorState
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.design.FilmlySection
import com.openfilmly.open_filmly.ui.design.FilmlySectionDivider
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// ─────────────────────────────────────────────────────────────────────────────
// 网络文件源浏览与导入页面：SMB / WebDAV / Emby（对应 Flutter config/*_browser_page.dart）。
// ─────────────────────────────────────────────────────────────────────────────

/**
 * SMB 浏览与导入页面。
 * 供 `ShellDestinations` 接线调用：签名 `(sourceId, state, ui)`。
 */
@Composable
fun SmbBrowserScreen(sourceId: String?, state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val coroutineScope = rememberCoroutineScope()

    val model = remember(sourceId) { SourcesSmbBrowserModel() }
    val resolvedSource = remember(sourceId, ui.config.resourceSources) {
        state.sourcesResolve(ResourceSourceType.SMB, sourceId)
    }

    suspend fun loadCurrentDirectory() {
        model.loading = true
        model.errorMessage = null
        try {
            val entries = withContext(Dispatchers.IO) {
                if (model.pathStack.isEmpty()) {
                    state.smbService.listShares()
                } else {
                    state.smbService.listDirectory(model.currentPath)
                }
            }
            model.entries = entries.sortedWith(
                compareByDescending<SmbFileEntry> { it.isDirectory }.thenBy { it.name.lowercase() }
            )
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            model.errorMessage = sourcesDescribeError(e)
        } finally {
            model.loading = false
        }
    }

    suspend fun connectAndBrowse() {
        val cfg = model.toSmbConfig()
        if (cfg.host.isEmpty()) {
            model.errorMessage = "请输入 SMB 主机或 IP 地址"
            return
        }
        model.connecting = true
        model.errorMessage = null
        try {
            withContext(Dispatchers.IO) { state.smbService.connect(cfg) }
            model.connected = true
            val initialShare = model.manualShare.trim().trim('/')
            model.pathStack = if (initialShare.isNotEmpty()) listOf("/$initialShare") else emptyList()
            model.selectedPaths = emptySet()
            loadCurrentDirectory()
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            model.connected = false
            model.errorMessage = sourcesDescribeError(e)
        } finally {
            model.connecting = false
        }
    }

    fun navigateUpDirectory() {
        if (model.pathStack.isEmpty()) return
        model.pathStack = model.pathStack.dropLast(1)
        model.selectedPaths = emptySet()
        coroutineScope.launch { loadCurrentDirectory() }
    }

    fun runImport(paths: List<String>) {
        if (model.importing || paths.isEmpty()) return
        model.importing = true
        model.importProgress = "正在准备导入…"
        coroutineScope.launch {
            try {
                val cfg = model.toSmbConfig()
                val res = state.sourcesImportSmbFolder(cfg, paths, sourceId) { progress ->
                    model.importProgress = progress
                }
                if (state.ui.value.config.tmdbApiKey.isNotBlank() && res.importedMediaIds.isNotEmpty()) {
                    model.importProgress = "正在同步 TMDB 元数据…"
                    state.sourcesEnrichMetadata(res.importedMediaIds)
                }
                model.selectedPaths = emptySet()
                state.sourcesShowToast(
                    "导入完成：${res.importedMovies} 部电影，${res.importedEpisodes} 集剧集"
                )
            } catch (e: Throwable) {
                state.sourcesShowToast("导入失败：${sourcesDescribeError(e)}")
            } finally {
                model.importing = false
                model.importProgress = ""
            }
        }
    }

    LaunchedEffect(sourceId, resolvedSource) {
        if (resolvedSource != null && model.host.isBlank()) {
            model.host = resolvedSource.endpoint
            model.port = resolvedSource.port.ifBlank { "445" }
            model.username = resolvedSource.username.ifBlank { "guest" }
            model.password = resolvedSource.password
            model.domain = resolvedSource.domain
            model.manualShare = resolvedSource.path.trim('/')
            if (model.host.isNotBlank() && !model.connected && !model.connecting) {
                connectAndBrowse()
            }
        }
    }

    BackHandler(enabled = model.connected && model.pathStack.isNotEmpty()) {
        navigateUpDirectory()
    }

    fun entryFullPath(entry: SmbFileEntry): String {
        val base = model.currentPath.trimEnd('/')
        return if (base.isEmpty() || base == "/") "/${entry.name}" else "$base/${entry.name}"
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 760.dp)
                .statusBarsPadding()
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 10.dp else 18.dp))

            FilmlyPageHeader(
                title = resolvedSource?.name?.ifBlank { "SMB 浏览" } ?: "SMB 浏览",
                subtitle = if (model.connected) {
                    "当前位置：${if (model.pathStack.isEmpty()) "共享根目录" else model.currentPath}"
                } else {
                    "连接局域网 SMB 共享并浏览导入影片"
                },
                onBack = { state.sourcesGoBack() },
                trailing = if (model.connected) {
                    {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilmlyCircleButton(
                                icon = Icons.Rounded.Refresh,
                                contentDescription = "刷新目录",
                                onClick = { coroutineScope.launch { loadCurrentDirectory() } }
                            )
                            FilmlyCircleButton(
                                icon = Icons.Rounded.LinkOff,
                                contentDescription = "断开连接",
                                onClick = {
                                    coroutineScope.launch {
                                        withContext(Dispatchers.IO) { runCatching { state.smbService.disconnect() } }
                                        model.connected = false
                                        model.entries = emptyList()
                                        model.pathStack = emptyList()
                                        model.selectedPaths = emptySet()
                                    }
                                }
                            )
                        }
                    }
                } else null
            )

            Spacer(Modifier.height(16.dp))

            if (!model.connected) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .filmlyBouncingOverscroll()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    FilmlyCard(padding = PaddingValues(16.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                SourcesInsetField(
                                    value = model.host,
                                    onValueChange = { model.host = it },
                                    label = "主机 / IP",
                                    placeholder = "192.168.1.10",
                                    keyboardType = KeyboardType.Uri,
                                    modifier = Modifier.weight(1f)
                                )
                                SourcesInsetField(
                                    value = model.port,
                                    onValueChange = { model.port = it.filter(Char::isDigit) },
                                    label = "端口",
                                    placeholder = "445",
                                    keyboardType = KeyboardType.Number,
                                    modifier = Modifier.width(96.dp)
                                )
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                SourcesInsetField(
                                    value = model.username,
                                    onValueChange = { model.username = it },
                                    label = "用户名",
                                    placeholder = "guest",
                                    modifier = Modifier.weight(1f)
                                )
                                SourcesInsetField(
                                    value = model.password,
                                    onValueChange = { model.password = it },
                                    label = "密码",
                                    placeholder = "可留空",
                                    obscureText = true,
                                    modifier = Modifier.weight(1f)
                                )
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                SourcesInsetField(
                                    value = model.domain,
                                    onValueChange = { model.domain = it },
                                    label = "域 / 工作组",
                                    placeholder = "可选",
                                    modifier = Modifier.weight(1f)
                                )
                                SourcesInsetField(
                                    value = model.manualShare,
                                    onValueChange = { model.manualShare = it },
                                    label = "默认共享（可选）",
                                    placeholder = "例如 Media",
                                    imeAction = ImeAction.Done,
                                    onImeAction = { coroutineScope.launch { connectAndBrowse() } },
                                    modifier = Modifier.weight(1f)
                                )
                            }

                            if (!model.errorMessage.isNullOrBlank()) {
                                Text(
                                    text = model.errorMessage!!,
                                    color = c.danger,
                                    style = filmlyTextStyle(12.5, lineHeight = 1.4)
                                )
                            }

                            FilmlyButton(
                                text = "连接 SMB",
                                icon = Icons.Rounded.Dns,
                                variant = FilmlyButtonVariant.ACCENT,
                                loading = model.connecting,
                                expanded = true,
                                onClick = { coroutineScope.launch { connectAndBrowse() } }
                            )
                        }
                    }
                    Spacer(Modifier.height(bottomClearance))
                }
            } else {
                // 工具栏：上级目录 / 导入此文件夹 / 全选（窄屏自动流式换行，避免按钮挤压折行）
                @OptIn(ExperimentalLayoutApi::class)
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (model.pathStack.isNotEmpty()) {
                        FilmlyButton(
                            text = "上级目录",
                            icon = Icons.Rounded.ArrowUpward,
                            variant = FilmlyButtonVariant.SECONDARY,
                            height = 36.dp,
                            contentPadding = PaddingValues(horizontal = 12.dp),
                            onClick = ::navigateUpDirectory
                        )
                        FilmlyButton(
                            text = "导入此文件夹",
                            icon = Icons.Rounded.CreateNewFolder,
                            variant = FilmlyButtonVariant.PRIMARY,
                            height = 36.dp,
                            enabled = !model.importing,
                            contentPadding = PaddingValues(horizontal = 12.dp),
                            onClick = { runImport(listOf(model.currentPath)) }
                        )
                    }
                    val selectablePaths = remember(model.entries, model.pathStack) {
                        model.entries.mapNotNull { entry ->
                            val isDir = model.pathStack.isEmpty() || entry.isDirectory
                            val isVideo = !isDir && MediaLibraryEntryFactory.isVideoPath(entry.name) && entry.sizeBytes > 0L
                            if (isDir || isVideo) entryFullPath(entry) else null
                        }
                    }
                    if (selectablePaths.isNotEmpty()) {
                        val allSelected = selectablePaths.all { it in model.selectedPaths }
                        FilmlyButton(
                            text = if (allSelected) "取消全选" else "全选",
                            icon = Icons.Rounded.SelectAll,
                            variant = FilmlyButtonVariant.GHOST,
                            height = 36.dp,
                            contentPadding = PaddingValues(horizontal = 10.dp),
                            onClick = {
                                model.selectedPaths = if (allSelected) emptySet() else selectablePaths.toSet()
                            }
                        )
                    }
                }

                Spacer(Modifier.height(10.dp))

                when {
                    model.loading -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyLoadingIndicator(radius = 16.dp)
                        }
                    }

                    !model.errorMessage.isNullOrBlank() -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyErrorState(
                                message = model.errorMessage!!,
                                onRetry = { coroutineScope.launch { loadCurrentDirectory() } }
                            )
                        }
                    }

                    model.entries.isEmpty() -> {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f)
                                .verticalScroll(rememberScrollState()),
                            horizontalAlignment = Alignment.CenterHorizontally
                        ) {
                            FilmlyEmptyState(
                                icon = Icons.Rounded.Folder,
                                title = if (model.pathStack.isEmpty()) "未枚举到共享目录" else "文件夹为空",
                                message = if (model.pathStack.isEmpty()) {
                                    "部分 NAS 会隐藏共享列表，可手动输入共享名打开"
                                } else {
                                    "当前目录下没有子目录或文件"
                                }
                            )
                            if (model.pathStack.isEmpty()) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(top = 8.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                                    verticalAlignment = Alignment.Bottom
                                ) {
                                    SourcesInsetField(
                                        value = model.manualShare,
                                        onValueChange = { model.manualShare = it },
                                        label = "共享名称",
                                        placeholder = "例如：Media",
                                        modifier = Modifier.weight(1f)
                                    )
                                    FilmlyButton(
                                        text = "打开",
                                        variant = FilmlyButtonVariant.ACCENT,
                                        height = 42.dp,
                                        onClick = {
                                            val share = model.manualShare.trim().trim('/')
                                            if (share.isNotEmpty()) {
                                                model.pathStack = listOf("/$share")
                                                coroutineScope.launch { loadCurrentDirectory() }
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }

                    else -> {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f)
                                .filmlyBouncingOverscroll(),
                            contentPadding = PaddingValues(bottom = bottomClearance)
                        ) {
                            item {
                                FilmlySection {
                                    model.entries.forEachIndexed { idx, entry ->
                                        if (idx > 0) FilmlySectionDivider()
                                        val isDir = model.pathStack.isEmpty() || entry.isDirectory
                                        val isVideo = !isDir && MediaLibraryEntryFactory.isVideoPath(entry.name) && entry.sizeBytes > 0L
                                        val fullPath = entryFullPath(entry)
                                        val isSelected = fullPath in model.selectedPaths

                                        BrowserFileRow(
                                            name = entry.name,
                                            isDirectory = isDir,
                                            isVideo = isVideo,
                                            sizeBytes = entry.sizeBytes,
                                            selectable = isDir || isVideo,
                                            selected = isSelected,
                                            onToggleSelect = {
                                                model.selectedPaths = if (isSelected) {
                                                    model.selectedPaths - fullPath
                                                } else {
                                                    model.selectedPaths + fullPath
                                                }
                                            },
                                            onOpen = {
                                                when {
                                                    isDir -> {
                                                        model.pathStack = model.pathStack + fullPath
                                                        model.selectedPaths = emptySet()
                                                        coroutineScope.launch { loadCurrentDirectory() }
                                                    }
                                                    isVideo -> {
                                                        state.sourcesPlaySmbFile(model.toSmbConfig(), fullPath)
                                                    }
                                                    else -> Unit
                                                }
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (model.selectedPaths.isNotEmpty() || model.importing) {
                    Spacer(Modifier.height(8.dp))
                    SourcesSelectionImportPanel(
                        selectedCount = model.selectedPaths.size,
                        importing = model.importing,
                        progressText = model.importProgress,
                        onImport = { runImport(model.selectedPaths.toList()) },
                        onClear = { model.selectedPaths = emptySet() },
                        modifier = Modifier.padding(bottom = if (isMobile) 92.dp else 20.dp)
                    )
                }
            }
        }
    }
}

/**
 * WebDAV 浏览与导入页面。
 * 供 `ShellDestinations` 接线调用：签名 `(sourceId, state, ui)`。
 */
@Composable
fun WebDavBrowserScreen(sourceId: String?, state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val coroutineScope = rememberCoroutineScope()

    val model = remember(sourceId) { SourcesWebDavBrowserModel() }
    val resolvedSource = remember(sourceId, ui.config.resourceSources) {
        state.sourcesResolve(ResourceSourceType.WEBDAV, sourceId)
    }

    suspend fun loadDirectory(dirPath: String) {
        model.loading = true
        model.errorMessage = null
        try {
            val cfg = model.toWebDavConfig()
            val normDir = WebDavService.fixSlashes(dirPath)
            val list = withContext(Dispatchers.IO) { WebDavService(state.appHttp).listDir(cfg, normDir) }
            model.currentPath = normDir
            model.entries = list
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            model.errorMessage = sourcesDescribeError(e)
        } finally {
            model.loading = false
        }
    }

    suspend fun connectAndLoad() {
        val cfg = model.toWebDavConfig()
        if (cfg.normalizedBaseUrl.isEmpty()) {
            model.errorMessage = "请输入有效的 WebDAV 地址"
            return
        }
        model.connecting = true
        model.errorMessage = null
        try {
            withContext(Dispatchers.IO) { WebDavService(state.appHttp).testConnectionOrThrow(cfg) }
            model.connected = true
            model.pathHistory = listOf("/")
            model.selectedPaths = emptySet()
            loadDirectory("/")
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            model.connected = false
            model.errorMessage = sourcesDescribeError(e)
        } finally {
            model.connecting = false
        }
    }

    fun navigateUp() {
        if (model.pathHistory.size <= 1) return
        val nextHistory = model.pathHistory.dropLast(1)
        model.pathHistory = nextHistory
        model.selectedPaths = emptySet()
        coroutineScope.launch { loadDirectory(nextHistory.last()) }
    }

    fun runImport(paths: List<String>) {
        if (model.importing || paths.isEmpty()) return
        model.importing = true
        model.importProgress = "正在准备导入…"
        coroutineScope.launch {
            try {
                val cfg = model.toWebDavConfig()
                val res = state.sourcesImportWebDavFolder(cfg, paths, sourceId) { progress ->
                    model.importProgress = progress
                }
                if (state.ui.value.config.tmdbApiKey.isNotBlank() && res.importedMediaIds.isNotEmpty()) {
                    model.importProgress = "正在同步 TMDB 元数据…"
                    state.sourcesEnrichMetadata(res.importedMediaIds)
                }
                model.selectedPaths = emptySet()
                state.sourcesShowToast(
                    "导入完成：${res.importedMovies} 部电影，${res.importedEpisodes} 集剧集"
                )
            } catch (e: Throwable) {
                state.sourcesShowToast("导入失败：${sourcesDescribeError(e)}")
            } finally {
                model.importing = false
                model.importProgress = ""
            }
        }
    }

    LaunchedEffect(sourceId, resolvedSource) {
        if (resolvedSource != null && model.baseUrl.isBlank()) {
            model.baseUrl = resolvedSource.resolvedWebDavUrl()
            model.username = resolvedSource.username
            model.password = resolvedSource.password
            if (model.baseUrl.isNotBlank() && !model.connected && !model.connecting) {
                connectAndLoad()
            }
        }
    }

    BackHandler(enabled = model.connected && model.pathHistory.size > 1) {
        navigateUp()
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 760.dp)
                .statusBarsPadding()
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 10.dp else 18.dp))

            FilmlyPageHeader(
                title = resolvedSource?.name?.ifBlank { "WebDAV 浏览" } ?: "WebDAV 浏览",
                subtitle = if (model.connected) "当前目录：${model.currentPath}" else "连接 WebDAV 服务并选择目录导入",
                onBack = { state.sourcesGoBack() },
                trailing = if (model.connected) {
                    {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilmlyCircleButton(
                                icon = Icons.Rounded.Refresh,
                                contentDescription = "刷新目录",
                                onClick = { coroutineScope.launch { loadDirectory(model.currentPath) } }
                            )
                            FilmlyCircleButton(
                                icon = Icons.Rounded.LinkOff,
                                contentDescription = "断开连接",
                                onClick = {
                                    model.connected = false
                                    model.entries = emptyList()
                                    model.selectedPaths = emptySet()
                                }
                            )
                        }
                    }
                } else null
            )

            Spacer(Modifier.height(16.dp))

            if (!model.connected) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .filmlyBouncingOverscroll()
                        .verticalScroll(rememberScrollState())
                ) {
                    FilmlyCard(padding = PaddingValues(16.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            SourcesInsetField(
                                value = model.baseUrl,
                                onValueChange = { model.baseUrl = it },
                                label = "WebDAV 服务器地址",
                                placeholder = "https://nas.example.com:5006/dav",
                                keyboardType = KeyboardType.Uri
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                SourcesInsetField(
                                    value = model.username,
                                    onValueChange = { model.username = it },
                                    label = "用户名（可选）",
                                    placeholder = "请输入用户名",
                                    modifier = Modifier.weight(1f)
                                )
                                SourcesInsetField(
                                    value = model.password,
                                    onValueChange = { model.password = it },
                                    label = "密码（可选）",
                                    placeholder = "请输入密码",
                                    obscureText = true,
                                    imeAction = ImeAction.Done,
                                    onImeAction = { coroutineScope.launch { connectAndLoad() } },
                                    modifier = Modifier.weight(1f)
                                )
                            }
                            if (!model.errorMessage.isNullOrBlank()) {
                                Text(
                                    text = model.errorMessage!!,
                                    color = c.danger,
                                    style = filmlyTextStyle(12.5, lineHeight = 1.4)
                                )
                            }
                            FilmlyButton(
                                text = "连接 WebDAV",
                                icon = Icons.Rounded.CloudQueue,
                                variant = FilmlyButtonVariant.ACCENT,
                                loading = model.connecting,
                                expanded = true,
                                onClick = { coroutineScope.launch { connectAndLoad() } }
                            )
                        }
                    }
                    Spacer(Modifier.height(bottomClearance))
                }
            } else {
                @OptIn(ExperimentalLayoutApi::class)
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (model.pathHistory.size > 1) {
                        FilmlyButton(
                            text = "上级目录",
                            icon = Icons.Rounded.ArrowUpward,
                            variant = FilmlyButtonVariant.SECONDARY,
                            height = 36.dp,
                            contentPadding = PaddingValues(horizontal = 12.dp),
                            onClick = ::navigateUp
                        )
                    }
                    FilmlyButton(
                        text = "导入此文件夹",
                        icon = Icons.Rounded.CreateNewFolder,
                        variant = FilmlyButtonVariant.PRIMARY,
                        height = 36.dp,
                        enabled = !model.importing,
                        contentPadding = PaddingValues(horizontal = 12.dp),
                        onClick = { runImport(listOf(model.currentPath)) }
                    )
                    val selectablePaths = remember(model.entries) {
                        model.entries.mapNotNull { entry ->
                            val isVideo = !entry.isDirectory && MediaLibraryEntryFactory.isVideoPath(entry.name)
                            if (entry.isDirectory || isVideo) entry.path else null
                        }
                    }
                    if (selectablePaths.isNotEmpty()) {
                        val allSelected = selectablePaths.all { it in model.selectedPaths }
                        FilmlyButton(
                            text = if (allSelected) "取消全选" else "全选",
                            icon = Icons.Rounded.SelectAll,
                            variant = FilmlyButtonVariant.GHOST,
                            height = 36.dp,
                            contentPadding = PaddingValues(horizontal = 10.dp),
                            onClick = {
                                model.selectedPaths = if (allSelected) emptySet() else selectablePaths.toSet()
                            }
                        )
                    }
                }

                Spacer(Modifier.height(10.dp))

                when {
                    model.loading -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyLoadingIndicator(radius = 16.dp)
                        }
                    }

                    !model.errorMessage.isNullOrBlank() -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyErrorState(
                                message = model.errorMessage!!,
                                onRetry = { coroutineScope.launch { loadDirectory(model.currentPath) } }
                            )
                        }
                    }

                    model.entries.isEmpty() -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyEmptyState(
                                icon = Icons.Rounded.Folder,
                                title = "文件夹为空",
                                message = "当前目录下没有子文件夹或视频文件"
                            )
                        }
                    }

                    else -> {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f)
                                .filmlyBouncingOverscroll(),
                            contentPadding = PaddingValues(bottom = bottomClearance)
                        ) {
                            item {
                                FilmlySection {
                                    model.entries.forEachIndexed { idx, entry ->
                                        if (idx > 0) FilmlySectionDivider()
                                        val isVideo = !entry.isDirectory && MediaLibraryEntryFactory.isVideoPath(entry.name)
                                        val isSelected = entry.path in model.selectedPaths

                                        BrowserFileRow(
                                            name = entry.name,
                                            isDirectory = entry.isDirectory,
                                            isVideo = isVideo,
                                            sizeBytes = entry.contentLength,
                                            selectable = entry.isDirectory || isVideo,
                                            selected = isSelected,
                                            onToggleSelect = {
                                                model.selectedPaths = if (isSelected) {
                                                    model.selectedPaths - entry.path
                                                } else {
                                                    model.selectedPaths + entry.path
                                                }
                                            },
                                            onOpen = {
                                                when {
                                                    entry.isDirectory -> {
                                                        val target = WebDavService.fixSlashes(entry.path)
                                                        model.pathHistory = model.pathHistory + target
                                                        model.selectedPaths = emptySet()
                                                        coroutineScope.launch { loadDirectory(target) }
                                                    }
                                                    isVideo -> {
                                                        state.sourcesPlayWebDavFile(model.toWebDavConfig(), entry.path)
                                                    }
                                                    else -> Unit
                                                }
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (model.selectedPaths.isNotEmpty() || model.importing) {
                    Spacer(Modifier.height(8.dp))
                    SourcesSelectionImportPanel(
                        selectedCount = model.selectedPaths.size,
                        importing = model.importing,
                        progressText = model.importProgress,
                        onImport = { runImport(model.selectedPaths.toList()) },
                        onClear = { model.selectedPaths = emptySet() },
                        modifier = Modifier.padding(bottom = if (isMobile) 92.dp else 20.dp)
                    )
                }
            }
        }
    }
}

/**
 * OpenList（兼容 AList v3）浏览与导入页面。
 * 供 `ShellDestinations` 接线调用：签名 `(sourceId, state, ui)`。
 */
@Composable
fun OpenListBrowserScreen(sourceId: String?, state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val coroutineScope = rememberCoroutineScope()

    val model = remember(sourceId) { SourcesOpenListBrowserModel() }
    val resolvedSource = remember(sourceId, ui.config.resourceSources) {
        state.sourcesResolve(ResourceSourceType.OPENLIST, sourceId)
    }

    suspend fun loadDirectory(dirPath: String) {
        model.loading = true
        model.errorMessage = null
        try {
            val cfg = model.toOpenListConfig()
            val normDir = OpenListService.normalizeDirPath(dirPath)
            val list = withContext(Dispatchers.IO) {
                OpenListService(state.appHttp).listDir(cfg, normDir)
            }.sortedWith(
                compareByDescending<OpenListEntry> { it.isDirectory }.thenBy { it.name.lowercase() }
            )
            model.currentPath = normDir
            model.entries = list
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            model.errorMessage = sourcesDescribeError(e)
        } finally {
            model.loading = false
        }
    }

    suspend fun connectAndLoad(initialPath: String = "/") {
        val cfg = model.toOpenListConfig()
        if (cfg.normalizedBaseUrl.isEmpty()) {
            model.errorMessage = "请输入有效的 OpenList 地址"
            return
        }
        model.connecting = true
        model.errorMessage = null
        try {
            withContext(Dispatchers.IO) { OpenListService(state.appHttp).testConnectionOrThrow(cfg) }
            model.connected = true
            val startDir = OpenListService.normalizeDirPath(initialPath)
            model.pathHistory = if (startDir == "/") listOf("/") else listOf("/", startDir)
            model.selectedPaths = emptySet()
            loadDirectory(startDir)
        } catch (ce: CancellationException) {
            throw ce
        } catch (e: Throwable) {
            model.connected = false
            model.errorMessage = sourcesDescribeError(e)
        } finally {
            model.connecting = false
        }
    }

    fun navigateUp() {
        if (model.pathHistory.size <= 1) return
        val nextHistory = model.pathHistory.dropLast(1)
        model.pathHistory = nextHistory
        model.selectedPaths = emptySet()
        coroutineScope.launch { loadDirectory(nextHistory.last()) }
    }

    fun runImport(paths: List<String>) {
        if (model.importing || paths.isEmpty()) return
        model.importing = true
        model.importProgress = "正在准备导入…"
        coroutineScope.launch {
            try {
                val cfg = model.toOpenListConfig()
                val res = state.sourcesImportOpenListFolder(cfg, paths, sourceId) { progress ->
                    model.importProgress = progress
                }
                if (state.ui.value.config.tmdbApiKey.isNotBlank() && res.importedMediaIds.isNotEmpty()) {
                    model.importProgress = "正在同步 TMDB 元数据…"
                    state.sourcesEnrichMetadata(res.importedMediaIds)
                }
                model.selectedPaths = emptySet()
                state.sourcesShowToast(
                    "导入完成：${res.importedMovies} 部电影，${res.importedEpisodes} 集剧集"
                )
            } catch (e: Throwable) {
                state.sourcesShowToast("导入失败：${sourcesDescribeError(e)}")
            } finally {
                model.importing = false
                model.importProgress = ""
            }
        }
    }

    LaunchedEffect(sourceId, resolvedSource) {
        if (resolvedSource != null && model.baseUrl.isBlank()) {
            model.baseUrl = resolvedSource.resolvedOpenListUrl()
            model.username = resolvedSource.username
            model.password = resolvedSource.password
            if (model.baseUrl.isNotBlank() && !model.connected && !model.connecting) {
                connectAndLoad(resolvedSource.path.ifBlank { "/" })
            }
        }
    }

    BackHandler(enabled = model.connected && model.pathHistory.size > 1) {
        navigateUp()
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 760.dp)
                .statusBarsPadding()
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 10.dp else 18.dp))

            FilmlyPageHeader(
                title = resolvedSource?.name?.ifBlank { "OpenList 浏览" } ?: "OpenList 浏览",
                subtitle = if (model.connected) "当前目录：${model.currentPath}" else "连接 OpenList（兼容 AList v3）多网盘聚合目录",
                onBack = { state.sourcesGoBack() },
                trailing = if (model.connected) {
                    {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilmlyCircleButton(
                                icon = Icons.Rounded.Refresh,
                                contentDescription = "刷新目录",
                                onClick = { coroutineScope.launch { loadDirectory(model.currentPath) } }
                            )
                            FilmlyCircleButton(
                                icon = Icons.Rounded.LinkOff,
                                contentDescription = "断开连接",
                                onClick = {
                                    model.connected = false
                                    model.entries = emptyList()
                                    model.selectedPaths = emptySet()
                                }
                            )
                        }
                    }
                } else null
            )

            Spacer(Modifier.height(16.dp))

            if (!model.connected) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .filmlyBouncingOverscroll()
                        .verticalScroll(rememberScrollState())
                ) {
                    FilmlyCard(padding = PaddingValues(16.dp)) {
                        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            SourcesInsetField(
                                value = model.baseUrl,
                                onValueChange = { model.baseUrl = it },
                                label = "OpenList 服务器地址",
                                placeholder = "https://openlist.example.com:5244",
                                keyboardType = KeyboardType.Uri
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                SourcesInsetField(
                                    value = model.username,
                                    onValueChange = { model.username = it },
                                    label = "用户名（可选）",
                                    placeholder = "令牌或匿名留空",
                                    modifier = Modifier.weight(1f)
                                )
                                SourcesInsetField(
                                    value = model.password,
                                    onValueChange = { model.password = it },
                                    label = "密码 / 令牌",
                                    placeholder = "匿名可留空",
                                    obscureText = true,
                                    imeAction = ImeAction.Done,
                                    onImeAction = { coroutineScope.launch { connectAndLoad() } },
                                    modifier = Modifier.weight(1f)
                                )
                            }
                            if (!model.errorMessage.isNullOrBlank()) {
                                Text(
                                    text = model.errorMessage!!,
                                    color = c.danger,
                                    style = filmlyTextStyle(12.5, lineHeight = 1.4)
                                )
                            }
                            FilmlyButton(
                                text = "连接 OpenList",
                                icon = Icons.Rounded.Storage,
                                variant = FilmlyButtonVariant.ACCENT,
                                loading = model.connecting,
                                expanded = true,
                                onClick = { coroutineScope.launch { connectAndLoad() } }
                            )
                        }
                    }
                    Spacer(Modifier.height(bottomClearance))
                }
            } else {
                @OptIn(ExperimentalLayoutApi::class)
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (model.pathHistory.size > 1) {
                        FilmlyButton(
                            text = "上级目录",
                            icon = Icons.Rounded.ArrowUpward,
                            variant = FilmlyButtonVariant.SECONDARY,
                            height = 36.dp,
                            contentPadding = PaddingValues(horizontal = 12.dp),
                            onClick = ::navigateUp
                        )
                    }
                    FilmlyButton(
                        text = "导入此文件夹",
                        icon = Icons.Rounded.CreateNewFolder,
                        variant = FilmlyButtonVariant.PRIMARY,
                        height = 36.dp,
                        enabled = !model.importing,
                        contentPadding = PaddingValues(horizontal = 12.dp),
                        onClick = { runImport(listOf(model.currentPath)) }
                    )
                    val selectablePaths = remember(model.entries) {
                        model.entries.mapNotNull { entry ->
                            val isVideo = !entry.isDirectory && MediaLibraryEntryFactory.isVideoPath(entry.name)
                            if (entry.isDirectory || isVideo) entry.path else null
                        }
                    }
                    if (selectablePaths.isNotEmpty()) {
                        val allSelected = selectablePaths.all { it in model.selectedPaths }
                        FilmlyButton(
                            text = if (allSelected) "取消全选" else "全选",
                            icon = Icons.Rounded.SelectAll,
                            variant = FilmlyButtonVariant.GHOST,
                            height = 36.dp,
                            contentPadding = PaddingValues(horizontal = 10.dp),
                            onClick = {
                                model.selectedPaths = if (allSelected) emptySet() else selectablePaths.toSet()
                            }
                        )
                    }
                }

                Spacer(Modifier.height(10.dp))

                when {
                    model.loading -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyLoadingIndicator(radius = 16.dp)
                        }
                    }

                    !model.errorMessage.isNullOrBlank() -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyErrorState(
                                message = model.errorMessage!!,
                                onRetry = { coroutineScope.launch { loadDirectory(model.currentPath) } }
                            )
                        }
                    }

                    model.entries.isEmpty() -> {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f),
                            contentAlignment = Alignment.Center
                        ) {
                            FilmlyEmptyState(
                                icon = Icons.Rounded.Folder,
                                title = "文件夹为空",
                                message = "当前目录下没有子文件夹或视频文件"
                            )
                        }
                    }

                    else -> {
                        LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .weight(1f)
                                .filmlyBouncingOverscroll(),
                            contentPadding = PaddingValues(bottom = bottomClearance)
                        ) {
                            item {
                                FilmlySection {
                                    model.entries.forEachIndexed { idx, entry ->
                                        if (idx > 0) FilmlySectionDivider()
                                        val isVideo = !entry.isDirectory && MediaLibraryEntryFactory.isVideoPath(entry.name)
                                        val isSelected = entry.path in model.selectedPaths

                                        BrowserFileRow(
                                            name = entry.name,
                                            isDirectory = entry.isDirectory,
                                            isVideo = isVideo,
                                            sizeBytes = entry.sizeBytes,
                                            selectable = entry.isDirectory || isVideo,
                                            selected = isSelected,
                                            onToggleSelect = {
                                                model.selectedPaths = if (isSelected) {
                                                    model.selectedPaths - entry.path
                                                } else {
                                                    model.selectedPaths + entry.path
                                                }
                                            },
                                            onOpen = {
                                                when {
                                                    entry.isDirectory -> {
                                                        val target = OpenListService.normalizeDirPath(entry.path)
                                                        model.pathHistory = model.pathHistory + target
                                                        model.selectedPaths = emptySet()
                                                        coroutineScope.launch { loadDirectory(target) }
                                                    }
                                                    isVideo -> {
                                                        state.sourcesPlayOpenListFile(model.toOpenListConfig(), entry.path)
                                                    }
                                                    else -> Unit
                                                }
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (model.selectedPaths.isNotEmpty() || model.importing) {
                    Spacer(Modifier.height(8.dp))
                    SourcesSelectionImportPanel(
                        selectedCount = model.selectedPaths.size,
                        importing = model.importing,
                        progressText = model.importProgress,
                        onImport = { runImport(model.selectedPaths.toList()) },
                        onClear = { model.selectedPaths = emptySet() },
                        modifier = Modifier.padding(bottom = if (isMobile) 92.dp else 20.dp)
                    )
                }
            }
        }
    }
}

/**
 * Emby / Jellyfin 连接与同步导入页面。
 * 供 `ShellDestinations` 接线调用：签名 `(sourceId, state, ui)`。
 */
@Composable
fun EmbyBrowserScreen(sourceId: String?, state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val coroutineScope = rememberCoroutineScope()

    val model = remember(sourceId) { SourcesEmbyBrowserModel() }
    val resolvedSource = remember(sourceId, ui.config.resourceSources) {
        state.sourcesResolve(ResourceSourceType.EMBY, sourceId)
    }

    LaunchedEffect(sourceId, resolvedSource) {
        if (resolvedSource != null && model.serverUrl.isBlank()) {
            model.serverUrl = resolvedSource.resolvedEmbyUrl()
            model.username = resolvedSource.username
            model.password = resolvedSource.password
        }
    }

    fun startSync() {
        val cfg = model.toEmbyConfig()
        if (cfg.normalizedServerUrl.isEmpty() || cfg.username.isEmpty()) {
            model.errorMessage = "请填写服务器地址与用户名"
            return
        }
        model.busy = true
        model.errorMessage = null
        model.lastSummary = null
        model.statusText = "正在认证并拉取媒体库…"
        coroutineScope.launch {
            try {
                val res = state.sourcesImportEmbyLibrary(cfg, sourceId) { msg ->
                    model.statusText = msg
                }
                if (state.ui.value.config.tmdbApiKey.isNotBlank()) {
                    val missing = state.sourcesIdsWithoutPoster().filter { it in res.importedMediaIds }
                    if (missing.isNotEmpty()) {
                        model.statusText = "正在为缺少封面的条目匹配 TMDB 元数据…"
                        state.sourcesEnrichMetadata(missing)
                    }
                }
                val summary = "已同步 ${res.importedMovies} 部电影，${res.importedShows} 部剧集（共 ${res.importedEpisodes} 集）"
                model.lastSummary = summary
                model.statusText = summary
                state.sourcesShowToast(summary)
            } catch (e: Throwable) {
                val msg = sourcesDescribeError(e)
                model.errorMessage = msg
                model.statusText = null
                state.sourcesShowToast("同步失败：$msg")
            } finally {
                model.busy = false
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 640.dp)
                .statusBarsPadding()
                .filmlyBouncingOverscroll()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 10.dp else 18.dp))

            FilmlyPageHeader(
                title = resolvedSource?.name?.ifBlank { "Emby / Jellyfin" } ?: "Emby / Jellyfin",
                subtitle = "一键认证并导入服务端电影、剧集与分集列表",
                onBack = { state.sourcesGoBack() }
            )

            Spacer(Modifier.height(20.dp))

            FilmlyCard(padding = PaddingValues(16.dp)) {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    SourcesInsetField(
                        value = model.serverUrl,
                        onValueChange = { model.serverUrl = it },
                        label = "服务器地址",
                        placeholder = "http://192.168.1.10:8096",
                        keyboardType = KeyboardType.Uri
                    )
                    SourcesInsetField(
                        value = model.username,
                        onValueChange = { model.username = it },
                        label = "用户名",
                        placeholder = "请输入服务器账号"
                    )
                    SourcesInsetField(
                        value = model.password,
                        onValueChange = { model.password = it },
                        label = "密码",
                        placeholder = "无密码可留空",
                        obscureText = true,
                        imeAction = ImeAction.Done,
                        onImeAction = ::startSync
                    )

                    if (!model.errorMessage.isNullOrBlank()) {
                        Text(
                            text = model.errorMessage!!,
                            color = c.danger,
                            style = filmlyTextStyle(12.5, lineHeight = 1.4)
                        )
                    }

                    if (!model.statusText.isNullOrBlank()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (model.busy) {
                                FilmlyLoadingIndicator(radius = 8.dp, strokeWidth = 2.dp)
                                Spacer(Modifier.width(8.dp))
                            } else {
                                Icon(
                                    imageVector = Icons.Rounded.CloudDone,
                                    contentDescription = null,
                                    tint = c.success,
                                    modifier = Modifier.size(16.dp)
                                )
                                Spacer(Modifier.width(8.dp))
                            }
                            Text(
                                text = model.statusText!!,
                                color = c.textSecondary,
                                style = filmlyTextStyle(13)
                            )
                        }
                    }

                    FilmlyButton(
                        text = "连接并同步媒体库",
                        icon = Icons.Rounded.MovieFilter,
                        variant = FilmlyButtonVariant.ACCENT,
                        loading = model.busy,
                        expanded = true,
                        onClick = ::startSync
                    )
                }
            }

            if (!model.lastSummary.isNullOrBlank()) {
                Spacer(Modifier.height(16.dp))
                FilmlyCard(glowAccent = true, padding = PaddingValues(16.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        FilmlyIconPlate(icon = Icons.Rounded.CloudDone, accentTinted = true)
                        Spacer(Modifier.width(12.dp))
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "同步完成",
                                color = c.textPrimary,
                                style = filmlyTextStyle(15, FontWeight.SemiBold)
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                text = model.lastSummary!!,
                                color = c.textSecondary,
                                style = filmlyTextStyle(12.5)
                            )
                        }
                    }
                }
            }

            Spacer(Modifier.height(bottomClearance))
        }
    }
}

@Composable
private fun BrowserFileRow(
    name: String,
    isDirectory: Boolean,
    isVideo: Boolean,
    sizeBytes: Long,
    selectable: Boolean,
    selected: Boolean,
    onToggleSelect: () -> Unit,
    onOpen: () -> Unit
) {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyClickable(role = Role.Button, onClick = onOpen)
            .padding(horizontal = 12.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (selectable) {
            Box(
                modifier = Modifier
                    .size(34.dp)
                    .filmlyClickable(role = Role.Checkbox, onClick = onToggleSelect),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = if (selected) Icons.Rounded.CheckBox else Icons.Rounded.CheckBoxOutlineBlank,
                    contentDescription = if (selected) "取消选择" else "选择",
                    tint = if (selected) c.accent else c.textMuted,
                    modifier = Modifier.size(20.dp)
                )
            }
            Spacer(Modifier.width(6.dp))
        } else {
            Spacer(Modifier.width(6.dp))
        }

        FilmlyIconPlate(
            icon = when {
                isDirectory -> Icons.Rounded.Folder
                isVideo -> Icons.Rounded.Movie
                else -> Icons.Rounded.InsertDriveFile
            },
            size = 32.dp,
            accentTinted = isDirectory
        )
        Spacer(Modifier.width(12.dp))

        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = name,
                color = if (isDirectory || isVideo) c.textPrimary else c.textMuted,
                style = filmlyTextStyle(14.5, FontWeight.Medium, letterSpacing = -0.15),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (!isDirectory && sizeBytes > 0L) {
                Spacer(Modifier.height(2.dp))
                Text(
                    text = formatFileSize(sizeBytes),
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5, tabularFigures = true)
                )
            }
        }

        if (isVideo) {
            Box(
                modifier = Modifier
                    .background(c.accentSoft, RoundedCornerShape(8.dp))
                    .border(FilmlyColors.borderWidth, c.accent.copy(alpha = 0.3f), RoundedCornerShape(8.dp))
                    .padding(horizontal = 8.dp, vertical = 4.dp)
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        imageVector = Icons.Rounded.PlayArrow,
                        contentDescription = "播放",
                        tint = c.accent,
                        modifier = Modifier.size(14.dp)
                    )
                    Spacer(Modifier.width(2.dp))
                    Text(
                        text = "播放",
                        color = c.accent,
                        style = filmlyTextStyle(11.5, FontWeight.SemiBold)
                    )
                }
            }
        }
    }
}

private fun formatFileSize(bytes: Long): String {
    if (bytes <= 0L) return ""
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format("%.0f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format("%.1f MB", mb)
    val gb = mb / 1024.0
    return String.format("%.2f GB", gb)
}
