package com.openfilmly.open_filmly.ui.screens

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.VideoFile
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.openfilmly.core.media.MediaLibraryEntryFactory
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.sourcesDescribeError
import com.openfilmly.open_filmly.state.sourcesGoBack
import com.openfilmly.open_filmly.state.sourcesImportPickedVideoUris
import com.openfilmly.open_filmly.state.sourcesRefreshMetadata
import com.openfilmly.open_filmly.state.sourcesRemoveLocalFolder
import com.openfilmly.open_filmly.state.sourcesScanAllLocalFolders
import com.openfilmly.open_filmly.state.sourcesShowToast
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyEmptyState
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
import kotlinx.coroutines.launch
import java.io.File

/**
 * 本地视频与目录管理页面（对齐 Flutter `LocalFoldersPage` 移动端分支与 Swift `SourcesLocalFoldersView`）。
 * 供 `ShellDestinations` 接线调用：签名 `(state, ui)`。
 */
@Composable
fun LocalFoldersScreen(state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val context = LocalContext.current
    val coroutineScope = rememberCoroutineScope()

    var busy by remember { mutableStateOf(false) }
    var statusText by remember { mutableStateOf<String?>(null) }

    val videoPicker = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult
        busy = true
        statusText = "正在导入选中的 ${uris.size} 个视频文件…"
        coroutineScope.launch {
            try {
                val (copied, scanResult) = state.sourcesImportPickedVideoUris(context, uris)
                val summary = if (scanResult != null) {
                    "已导入 $copied 个文件（${scanResult.importedMovies} 部电影 / ${scanResult.importedEpisodes} 集剧集）"
                } else {
                    "未能读取选中的视频文件"
                }
                state.sourcesShowToast(summary)
            } catch (e: Throwable) {
                state.sourcesShowToast("导入失败：${sourcesDescribeError(e)}")
            } finally {
                busy = false
                statusText = null
            }
        }
    }

    fun launchPicker() {
        videoPicker.launch(arrayOf("video/*"))
    }

    fun scanAll() {
        if (busy) return
        busy = true
        statusText = "正在扫描本地目录…"
        coroutineScope.launch {
            try {
                val (result, pruned) = state.sourcesScanAllLocalFolders()
                val tail = if (pruned > 0) "，清理 $pruned 条失效记录" else ""
                state.sourcesShowToast(
                    "扫描完成：${result.importedMovies} 部电影，${result.importedEpisodes} 集剧集$tail"
                )
            } catch (e: Throwable) {
                state.sourcesShowToast("扫描失败：${sourcesDescribeError(e)}")
            } finally {
                busy = false
                statusText = null
            }
        }
    }

    fun rematchMetadata(forceAll: Boolean) {
        if (busy) return
        if (ui.config.tmdbApiKey.isBlank()) {
            state.sourcesShowToast("请先在设置中配置 TMDB API Key")
            return
        }
        busy = true
        statusText = "正在匹配 TMDB 元数据…"
        coroutineScope.launch {
            try {
                val res = state.sourcesRefreshMetadata(forceAll = forceAll) { done, total, title ->
                    statusText = "正在刮削 ($done/$total)：$title"
                }
                state.sourcesShowToast("刮削完成：成功 ${res.enriched} 部，未匹配 ${res.failed} 部")
            } catch (e: Throwable) {
                state.sourcesShowToast("刮削失败：${sourcesDescribeError(e)}")
            } finally {
                busy = false
                statusText = null
            }
        }
    }

    val folders = ui.config.selectedFolders

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 680.dp)
                .statusBarsPadding()
                .filmlyBouncingOverscroll()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 10.dp else 18.dp))

            FilmlyPageHeader(
                title = "本地视频",
                subtitle = "选择本机视频文件导入并按片名自动刮削封面与详情",
                onBack = { state.sourcesGoBack() }
            )

            Spacer(Modifier.height(18.dp))

            // 顶部操作栏
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                FilmlyButton(
                    text = "添加本地视频",
                    icon = Icons.Rounded.VideoFile,
                    variant = FilmlyButtonVariant.ACCENT,
                    enabled = !busy,
                    expanded = true,
                    onClick = ::launchPicker
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    FilmlyButton(
                        text = "扫描全部",
                        icon = Icons.Rounded.Refresh,
                        variant = FilmlyButtonVariant.SECONDARY,
                        enabled = !busy && folders.isNotEmpty(),
                        modifier = Modifier.weight(1f),
                        expanded = true,
                        onClick = ::scanAll
                    )
                    FilmlyButton(
                        text = "补全元数据",
                        icon = Icons.Rounded.AutoAwesome,
                        variant = FilmlyButtonVariant.SECONDARY,
                        enabled = !busy,
                        modifier = Modifier.weight(1f),
                        expanded = true,
                        onClick = { rematchMetadata(forceAll = false) }
                    )
                }
            }

            if (!statusText.isNullOrBlank()) {
                Spacer(Modifier.height(14.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    FilmlyLoadingIndicator(radius = 8.dp, strokeWidth = 2.dp)
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = statusText!!,
                        color = c.textSecondary,
                        style = filmlyTextStyle(13)
                    )
                }
            }

            Spacer(Modifier.height(20.dp))

            if (folders.isEmpty()) {
                FilmlyEmptyState(
                    icon = Icons.Rounded.FolderOpen,
                    title = "暂无本地目录",
                    message = "点击上方「添加本地视频」选择手机中的电影或剧集文件",
                    actionTitle = "选择视频文件",
                    onAction = ::launchPicker
                )
            } else {
                FilmlySection(title = "已添加目录（${folders.size}）") {
                    folders.forEachIndexed { idx, folderPath ->
                        if (idx > 0) FilmlySectionDivider()
                        val dir = remember(folderPath) { File(folderPath) }
                        val videoCount = remember(folderPath, ui.allMedia) {
                            if (!dir.exists() || !dir.isDirectory) 0
                            else dir.walkTopDown()
                                .onEnter { !it.name.startsWith(".") }
                                .count { it.isFile && MediaLibraryEntryFactory.isImportableVideo(it.absolutePath) }
                        }
                        val displayName = dir.name.ifBlank { folderPath }

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(start = 14.dp, top = 13.dp, bottom = 13.dp, end = 8.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            FilmlyIconPlate(
                                icon = Icons.Rounded.FolderOpen,
                                size = 32.dp,
                                accentTinted = true
                            )
                            Spacer(Modifier.width(12.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = displayName,
                                    color = c.textPrimary,
                                    style = filmlyTextStyle(15, FontWeight.Medium, letterSpacing = -0.2),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                Spacer(Modifier.height(2.dp))
                                Text(
                                    text = "$videoCount 个可导入视频 · $folderPath",
                                    color = c.textMuted,
                                    style = filmlyTextStyle(12),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .size(36.dp)
                                    .filmlyClickable(enabled = !busy, role = Role.Button) {
                                        busy = true
                                        coroutineScope.launch {
                                            try {
                                                state.sourcesRemoveLocalFolder(folderPath)
                                                state.sourcesShowToast("已移除目录「$displayName」")
                                            } catch (e: Throwable) {
                                                state.sourcesShowToast("移除失败：${sourcesDescribeError(e)}")
                                            } finally {
                                                busy = false
                                            }
                                        }
                                    },
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.DeleteOutline,
                                    contentDescription = "移除目录",
                                    tint = c.danger,
                                    modifier = Modifier.size(19.dp)
                                )
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(bottomClearance))
        }
    }
}
