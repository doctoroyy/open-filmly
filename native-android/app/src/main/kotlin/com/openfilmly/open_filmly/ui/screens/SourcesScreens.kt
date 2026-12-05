package com.openfilmly.open_filmly.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.AddCircleOutline
import androidx.compose.material.icons.rounded.CloudQueue
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.MovieFilter
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Storage
import androidx.compose.material.icons.rounded.WifiTethering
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.sourcesDelete
import com.openfilmly.open_filmly.state.sourcesDescribeError
import com.openfilmly.open_filmly.state.sourcesEnrichMetadata
import com.openfilmly.open_filmly.state.sourcesIdsWithoutPoster
import com.openfilmly.open_filmly.state.sourcesReloadConfig
import com.openfilmly.open_filmly.state.sourcesScanAllLocalFolders
import com.openfilmly.open_filmly.state.sourcesShowToast
import com.openfilmly.open_filmly.state.sourcesTestConnection
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlyListTile
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.design.FilmlySection
import com.openfilmly.open_filmly.ui.design.FilmlySectionDivider
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyFloatingDecoration
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch

/**
 * 文件源主页面：对应 Flutter `SourcesPage` 与 Swift `SourcesView`。
 * 保留 `SourcesScreen(state, ui)` 入口签名及刷新按钮 `testTag = "sources_rescan_btn"`。
 */
@Composable
fun SourcesScreen(state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val coroutineScope = rememberCoroutineScope()

    var refreshing by remember { mutableStateOf(false) }
    var actionTarget by remember { mutableStateOf<ResourceSource?>(null) }
    var deleteCandidate by remember { mutableStateOf<ResourceSource?>(null) }

    val enabledSources = remember(ui.config.resourceSources) {
        ui.config.resourceSources.filter { it.enabled }
    }
    val webdavSources = remember(enabledSources) {
        enabledSources.filter { it.type == ResourceSourceType.WEBDAV }
    }
    val openlistSources = remember(enabledSources) {
        enabledSources.filter { it.type == ResourceSourceType.OPENLIST }
    }
    val smbSources = remember(enabledSources) {
        enabledSources.filter { it.type == ResourceSourceType.SMB }
    }
    val mediaServerSources = remember(enabledSources) {
        enabledSources.filter {
            it.type == ResourceSourceType.EMBY || it.type == ResourceSourceType.JELLYFIN
        }
    }

    fun openSourceBrowser(source: ResourceSource) {
        when (source.type) {
            ResourceSourceType.SMB -> state.shell.push(AppDestination.SmbBrowser(source.id))
            ResourceSourceType.WEBDAV -> state.shell.push(AppDestination.WebDavBrowser(source.id))
            ResourceSourceType.OPENLIST -> state.shell.push(AppDestination.OpenListBrowser(source.id))
            ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN ->
                state.shell.push(AppDestination.EmbyBrowser(source.id))
            ResourceSourceType.LOCAL -> state.shell.push(AppDestination.LocalFolders)
            ResourceSourceType.CLOUD -> state.sourcesShowToast("云盘挂载即将支持")
        }
    }

    fun triggerRefresh() {
        if (refreshing) return
        refreshing = true
        coroutineScope.launch {
            try {
                state.sourcesReloadConfig()
                val cfg = state.ui.value.config
                if (cfg.selectedFolders.isNotEmpty()) {
                    val (scanResult, _) = state.sourcesScanAllLocalFolders()
                    state.sourcesShowToast(
                        "刷新完成：${scanResult.importedMovies} 部电影，${scanResult.importedEpisodes} 集剧集"
                    )
                } else {
                    if (cfg.tmdbApiKey.isNotBlank()) {
                        val missing = state.sourcesIdsWithoutPoster()
                        if (missing.isNotEmpty()) {
                            state.sourcesEnrichMetadata(missing)
                        } else {
                            state.refreshState()
                        }
                    } else {
                        state.refreshState()
                    }
                    state.sourcesShowToast("文件源已刷新")
                }
            } catch (e: Throwable) {
                state.sourcesShowToast("刷新失败：${sourcesDescribeError(e)}")
            } finally {
                refreshing = false
            }
        }
    }

    BackHandler(enabled = actionTarget != null || deleteCandidate != null) {
        when {
            deleteCandidate != null -> deleteCandidate = null
            actionTarget != null -> actionTarget = null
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
                .widthIn(max = 720.dp)
                .statusBarsPadding()
                .filmlyBouncingOverscroll()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 12.dp else 20.dp))

            FilmlyPageHeader(
                title = "文件源",
                trailing = {
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (refreshing) {
                            Box(
                                modifier = Modifier.size(38.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                FilmlyLoadingIndicator(radius = 10.dp, strokeWidth = 2.dp)
                            }
                        } else {
                            FilmlyCircleButton(
                                icon = Icons.Rounded.Refresh,
                                contentDescription = "刷新文件源与本地扫描",
                                tag = "sources_rescan_btn",
                                onClick = ::triggerRefresh
                            )
                        }
                        FilmlyCircleButton(
                            icon = Icons.Rounded.Add,
                            contentDescription = "添加文件源",
                            tag = "sources_add_btn",
                            accent = true,
                            onClick = { state.shell.push(AppDestination.AddResourceSource) }
                        )
                    }
                }
            )

            Spacer(Modifier.height(22.dp))

            // 分组 1：本地存储
            FilmlySection(title = "本地存储") {
                val folderCount = ui.config.selectedFolders.size
                FilmlyListTile(
                    icon = Icons.Rounded.FolderOpen,
                    title = "本地目录",
                    subtitle = "管理手机文件夹、导入视频并刮削入库",
                    trailingText = if (folderCount > 0) "$folderCount 项" else null,
                    tag = "sources_local_tile",
                    onClick = { state.shell.push(AppDestination.LocalFolders) }
                )
            }

            Spacer(Modifier.height(16.dp))

            // 分组 3：WebDAV
            FilmlySection(title = "WebDAV") {
                if (webdavSources.isEmpty()) {
                    FilmlyListTile(
                        icon = Icons.Rounded.CloudQueue,
                        title = "添加 WebDAV 存储",
                        subtitle = "点击配置 Alist、网盘或私有 WebDAV 服务",
                        onClick = {
                            state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.WEBDAV))
                        }
                    )
                } else {
                    webdavSources.forEachIndexed { index, source ->
                        if (index > 0) FilmlySectionDivider()
                        SourcesEntryTile(
                            source = source,
                            onTap = { openSourceBrowser(source) },
                            onMore = { actionTarget = source }
                        )
                    }
                }
            }

            Spacer(Modifier.height(20.dp))

            // 分组 3.5：OpenList
            FilmlySection(title = "OpenList") {
                if (openlistSources.isEmpty()) {
                    FilmlyListTile(
                        icon = Icons.Rounded.Storage,
                        title = "添加 OpenList 聚合源",
                        subtitle = "挂载阿里云盘、115、夸克等多网盘聚合目录",
                        onClick = {
                            state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.OPENLIST))
                        }
                    )
                } else {
                    openlistSources.forEachIndexed { index, source ->
                        if (index > 0) FilmlySectionDivider()
                        SourcesEntryTile(
                            source = source,
                            onTap = { openSourceBrowser(source) },
                            onMore = { actionTarget = source }
                        )
                    }
                }
            }

            Spacer(Modifier.height(20.dp))

            // 分组 4：SMB / NAS
            FilmlySection(title = "SMB / NAS") {
                if (smbSources.isEmpty()) {
                    FilmlyListTile(
                        icon = Icons.Rounded.Dns,
                        title = "添加 SMB / NAS 共享",
                        subtitle = "点击连接局域网电脑或群晖、威联通等 NAS",
                        onClick = {
                            state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.SMB))
                        }
                    )
                } else {
                    smbSources.forEachIndexed { index, source ->
                        if (index > 0) FilmlySectionDivider()
                        SourcesEntryTile(
                            source = source,
                            onTap = { openSourceBrowser(source) },
                            onMore = { actionTarget = source }
                        )
                    }
                }
            }

            Spacer(Modifier.height(20.dp))

            // 分组 5：媒体服务器
            FilmlySection(title = "媒体服务器") {
                if (mediaServerSources.isEmpty()) {
                    FilmlyListTile(
                        icon = Icons.Rounded.MovieFilter,
                        title = "添加 Emby / Jellyfin",
                        subtitle = "点击同步个人媒体服务器片库与元数据",
                        onClick = {
                            state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.EMBY))
                        }
                    )
                } else {
                    mediaServerSources.forEachIndexed { index, source ->
                        if (index > 0) FilmlySectionDivider()
                        SourcesEntryTile(
                            source = source,
                            onTap = { openSourceBrowser(source) },
                            onMore = { actionTarget = source }
                        )
                    }
                }
            }

            Spacer(Modifier.height(22.dp))

            // 底部强调入口卡片
            FilmlyCard(
                modifier = Modifier.fillMaxWidth(),
                glowAccent = true,
                padding = PaddingValues(horizontal = 16.dp, vertical = 15.dp),
                onClick = { state.shell.push(AppDestination.AddResourceSource) }
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FilmlyIconPlate(
                        icon = Icons.Rounded.Add,
                        size = 36.dp,
                        accentTinted = true
                    )
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "添加新的文件源",
                            color = c.textPrimary,
                            style = filmlyTextStyle(15, FontWeight.SemiBold, letterSpacing = -0.2)
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = "支持多种协议接入更多影视资源库",
                            color = c.textSecondary,
                            style = filmlyTextStyle(12)
                        )
                    }
                }
            }

            Spacer(Modifier.height(bottomClearance))
        }

        // 底部操作菜单（浏览、编辑、连接测试、删除）
        AnimatedVisibility(
            visible = actionTarget != null,
            enter = fadeIn(),
            exit = fadeOut()
        ) {
            val target = actionTarget
            if (target != null) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.52f))
                        .filmlyClickable { actionTarget = null },
                    contentAlignment = Alignment.BottomCenter
                ) {
                    Column(
                        modifier = Modifier
                            .widthIn(max = 560.dp)
                            .fillMaxWidth()
                            .padding(horizontal = 14.dp, vertical = 20.dp)
                            .filmlyFloatingDecoration(radius = 22.dp)
                            .padding(16.dp)
                            .filmlyClickable { }
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            FilmlyIconPlate(
                                icon = sourcesTypeIcon(target.type),
                                size = 34.dp,
                                accentTinted = true
                            )
                            Spacer(Modifier.width(10.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = target.name.ifBlank { sourcesTypeLabel(target.type) },
                                    color = c.textPrimary,
                                    style = filmlyTextStyle(15.5, FontWeight.SemiBold)
                                )
                                Text(
                                    text = sourcesTypeLabel(target.type),
                                    color = c.textMuted,
                                    style = filmlyTextStyle(12)
                                )
                            }
                        }

                        Spacer(Modifier.height(14.dp))

                        FilmlySection {
                            FilmlyListTile(
                                icon = Icons.Rounded.FolderOpen,
                                title = "浏览与导入",
                                onClick = {
                                    actionTarget = null
                                    openSourceBrowser(target)
                                }
                            )
                            FilmlySectionDivider()
                            FilmlyListTile(
                                icon = Icons.Rounded.Edit,
                                title = "编辑配置",
                                onClick = {
                                    actionTarget = null
                                    state.shell.push(
                                        AppDestination.EditResourceSource(target.type, target.id)
                                    )
                                }
                            )
                            FilmlySectionDivider()
                            FilmlyListTile(
                                icon = Icons.Rounded.WifiTethering,
                                title = "连接测试",
                                onClick = {
                                    actionTarget = null
                                    state.sourcesShowToast("正在测试「${target.name}」连接…")
                                    coroutineScope.launch {
                                        val res = state.sourcesTestConnection(target)
                                        res.fold(
                                            onSuccess = { msg -> state.sourcesShowToast("✓ ${target.name}：$msg") },
                                            onFailure = { err ->
                                                state.sourcesShowToast("✗ 连接失败：${sourcesDescribeError(err)}")
                                            }
                                        )
                                    }
                                }
                            )
                            FilmlySectionDivider()
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .filmlyClickable(role = Role.Button) {
                                        actionTarget = null
                                        deleteCandidate = target
                                    }
                                    .padding(horizontal = 14.dp, vertical = 13.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Box(
                                    modifier = Modifier
                                        .size(32.dp)
                                        .background(c.dangerSoft, RoundedCornerShape(9.dp)),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Icon(
                                        imageVector = Icons.Rounded.DeleteOutline,
                                        contentDescription = null,
                                        tint = c.danger,
                                        modifier = Modifier.size(17.dp)
                                    )
                                }
                                Spacer(Modifier.width(12.dp))
                                Text(
                                    text = "删除文件源",
                                    color = c.danger,
                                    style = filmlyTextStyle(15, FontWeight.Medium)
                                )
                            }
                        }

                        Spacer(Modifier.height(12.dp))

                        FilmlyButton(
                            text = "取消",
                            onClick = { actionTarget = null },
                            variant = FilmlyButtonVariant.SECONDARY,
                            expanded = true
                        )
                    }
                }
            }
        }

        // 删除确认对话框
        if (deleteCandidate != null) {
            val target = deleteCandidate!!
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(Color.Black.copy(alpha = 0.56f))
                    .filmlyClickable { deleteCandidate = null },
                contentAlignment = Alignment.Center
            ) {
                Column(
                    modifier = Modifier
                        .widthIn(max = 380.dp)
                        .fillMaxWidth()
                        .padding(horizontal = 24.dp)
                        .filmlyFloatingDecoration(radius = 20.dp)
                        .padding(20.dp)
                        .filmlyClickable { }
                ) {
                    Text(
                        text = "删除「${target.name.ifBlank { sourcesTypeLabel(target.type) }}」？",
                        color = c.textPrimary,
                        style = filmlyTextStyle(17, FontWeight.Bold, letterSpacing = -0.3)
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = "仅会移除该文件源的连接配置，已经导入到媒体库的电影与剧集记录不会被删除。",
                        color = c.textSecondary,
                        style = filmlyTextStyle(13.5, lineHeight = 1.45)
                    )
                    Spacer(Modifier.height(18.dp))
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        FilmlyButton(
                            text = "取消",
                            onClick = { deleteCandidate = null },
                            variant = FilmlyButtonVariant.SECONDARY,
                            modifier = Modifier.weight(1f),
                            expanded = true
                        )
                        FilmlyButton(
                            text = "删除",
                            onClick = {
                                deleteCandidate = null
                                coroutineScope.launch {
                                    runCatching { state.sourcesDelete(target.id) }
                                        .onSuccess { state.sourcesShowToast("已删除「${target.name}」") }
                                        .onFailure { err ->
                                            state.sourcesShowToast("删除失败：${sourcesDescribeError(err)}")
                                        }
                                }
                            },
                            variant = FilmlyButtonVariant.DANGER,
                            modifier = Modifier.weight(1f),
                            expanded = true
                        )
                    }
                }
            }
        }
    }
}
