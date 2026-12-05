package com.openfilmly.open_filmly.ui.screens

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.MenuBook
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.BrightnessAuto
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.FileDownload
import androidx.compose.material.icons.outlined.FileUpload
import androidx.compose.material.icons.outlined.LightMode
import androidx.compose.material.icons.outlined.Save
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material.icons.rounded.Animation
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.ChevronRight
import androidx.compose.material.icons.rounded.Code
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.Gavel
import androidx.compose.material.icons.rounded.LiveTv
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Policy
import androidx.compose.material.icons.rounded.SupportAgent
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.openfilmly.core.diagnostics.FilmlyLog
import com.openfilmly.core.diagnostics.FilmlyLogCategory
import com.openfilmly.core.models.AppConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.open_filmly.BuildConfig
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.CONFIG_EXPORT_SUGGESTED_NAME
import com.openfilmly.open_filmly.state.ConfigPendingImport
import com.openfilmly.open_filmly.state.ShellRootItem
import com.openfilmly.open_filmly.state.configClearImageCache
import com.openfilmly.open_filmly.state.configDiscardPendingImport
import com.openfilmly.open_filmly.state.configErrorText
import com.openfilmly.open_filmly.state.configExportDatabase
import com.openfilmly.open_filmly.state.configImportDatabase
import com.openfilmly.open_filmly.state.configPurgeTransferTemporaries
import com.openfilmly.open_filmly.state.configRethrowCancellation
import com.openfilmly.open_filmly.state.configSave
import com.openfilmly.open_filmly.state.configSetTheme
import com.openfilmly.open_filmly.state.configStageImportFromUri
import com.openfilmly.open_filmly.state.configStagedMigration
import com.openfilmly.open_filmly.ui.design.FilmlyBadge
import com.openfilmly.open_filmly.ui.design.FilmlyBrandIcon
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyListTile
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlyPageHeader
import com.openfilmly.open_filmly.ui.design.FilmlySection
import com.openfilmly.open_filmly.ui.design.FilmlySectionDivider
import com.openfilmly.open_filmly.ui.design.FilmlySectionHeader
import com.openfilmly.open_filmly.ui.design.FilmlySegmentOption
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyShadow
import com.openfilmly.open_filmly.ui.design.FilmlySwitchTile
import com.openfilmly.open_filmly.ui.design.FilmlyTextField
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.FilmlyThemePreference
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch

// ─────────────────────────────────────────────────────────────────────────────
// 「我的」个人中心（移植自 Flutter `lib/features/home/me_page.dart`）与
// 系统设置页（移植自 Flutter `lib/features/config/config_page.dart`）。
// ─────────────────────────────────────────────────────────────────────────────

private val ME_BROWSE_SHELVES: List<Pair<LibraryShelf, ImageVector>> = listOf(
    LibraryShelf.ANIME to Icons.Rounded.Animation,
    LibraryShelf.VARIETY to Icons.Rounded.LiveTv,
    LibraryShelf.CONCERT to Icons.Rounded.MusicNote,
    LibraryShelf.DOCUMENTARY to Icons.AutoMirrored.Rounded.MenuBook,
    LibraryShelf.OTHER to Icons.Rounded.MoreHoriz
)

/**
 * 「我的」个人中心：品牌统计卡 + 影音与智能 + 浏览分类 + 应用。
 * 统计口径走 `state.librarySnapshot`（电影 / 剧集为互斥货架计数，文件源只数启用中的）。
 */
@Composable
fun MeHubScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val snapshot = state.librarySnapshot

    val movieCount = snapshot.count(LibraryShelf.MOVIE)
    val tvCount = snapshot.count(LibraryShelf.TV)
    val favoriteCount = snapshot.favorites.size
    val sourceCount = ui.config.resourceSources.count { it.enabled }
    val isUnlocked = ui.proState.isUnlocked

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.systemBars.union(WindowInsets.displayCutout))
            .filmlyBouncingOverscroll()
            .verticalScroll(rememberScrollState())
            .padding(
                start = hPad,
                top = 12.dp,
                end = hPad,
                bottom = FilmlyMetrics.bottomScrollClearance(isMobile)
            )
    ) {
        Text(
            text = "我的",
            color = c.textPrimary,
            style = filmlyTextStyle(30, FontWeight.ExtraBold, letterSpacing = -0.9)
        )
        Spacer(Modifier.height(16.dp))

        // 品牌身份与实时媒体库统计卡片
        FilmlyCard(
            radius = 18.dp,
            glowAccent = true,
            padding = PaddingValues(18.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically
            ) {
                FilmlyBrandIcon(size = 52.dp, cornerRadius = 14.dp)
                Spacer(Modifier.width(14.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Open Filmly",
                        color = c.textPrimary,
                        style = filmlyTextStyle(18, FontWeight.ExtraBold, letterSpacing = -0.4)
                    )
                    Spacer(Modifier.height(3.dp))
                    Text(
                        text = "私人智能影音库 · 无广告纯净观影",
                        color = c.textSecondary,
                        style = filmlyTextStyle(12.5)
                    )
                }
                FilmlyCircleButton(
                    icon = Icons.Rounded.Tune,
                    contentDescription = "设置",
                    tag = "me_brand_settings_button",
                    size = 36.dp,
                    iconSize = 18.dp,
                    circle = false,
                    onClick = { state.shellPush(AppDestination.Config) }
                )
            }

            Spacer(Modifier.height(16.dp))
            FilmlySectionDivider(indent = 0.dp)
            Spacer(Modifier.height(14.dp))

            Row(modifier = Modifier.fillMaxWidth()) {
                MeStatCell(
                    label = "电影",
                    value = movieCount,
                    modifier = Modifier.weight(1f),
                    onClick = { state.shellPush(AppDestination.ShelfGrid(LibraryShelf.MOVIE)) }
                )
                MeStatCell(
                    label = "剧集",
                    value = tvCount,
                    modifier = Modifier.weight(1f),
                    onClick = { state.shellPush(AppDestination.ShelfGrid(LibraryShelf.TV)) }
                )
                MeStatCell(
                    label = "收藏",
                    value = favoriteCount,
                    modifier = Modifier.weight(1f),
                    onClick = { state.shellPush(AppDestination.Favorites) }
                )
                MeStatCell(
                    label = "文件源",
                    value = sourceCount,
                    modifier = Modifier.weight(1f),
                    onClick = { state.shellGo(ShellRootItem.Sources) }
                )
            }
        }

        Spacer(Modifier.height(22.dp))
        FilmlySectionHeader(title = "影音与智能")
        FilmlySection(
            children = listOf(
                {
                    FilmlyListTile(
                        icon = Icons.Rounded.FavoriteBorder,
                        title = "收藏",
                        trailingText = if (favoriteCount > 0) "$favoriteCount" else null,
                        tag = "me_favorites_entry",
                        onClick = { state.shellPush(AppDestination.Favorites) }
                    )
                },
                {
                    FilmlyListTile(
                        icon = Icons.Outlined.AutoAwesome,
                        title = "Filmly Agent",
                        subtitle = "找片、体检与媒体库整理",
                        trailingText = if (isUnlocked) "已解锁" else "需买断",
                        emphasized = true,
                        tag = "me_agent_row",
                        badge = {
                            FilmlyBadge(
                                label = "PRO",
                                accent = isUnlocked,
                                padding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                                modifier = Modifier.filmlyTag("me_filmly_agent_pro_badge")
                            )
                        },
                        onClick = { state.requireAiPro { state.openAgent() } }
                    )
                }
            )
        )

        Spacer(Modifier.height(22.dp))
        FilmlySectionHeader(title = "浏览分类")
        FilmlySection(
            children = ME_BROWSE_SHELVES.map { (shelf, icon) ->
                {
                    val cnt = snapshot.count(shelf)
                    FilmlyListTile(
                        icon = icon,
                        title = shelf.label,
                        trailingText = if (cnt > 0) "$cnt" else null,
                        tag = "me_shelf_${shelf.rawValue}",
                        onClick = { state.shellPush(AppDestination.ShelfGrid(shelf)) }
                    )
                }
            }
        )

        Spacer(Modifier.height(22.dp))
        FilmlySectionHeader(title = "应用")
        FilmlySection(
            children = listOf {
                FilmlyListTile(
                    icon = Icons.Outlined.Settings,
                    title = "设置",
                    tag = "me_config_btn",
                    onClick = { state.shellPush(AppDestination.Config) }
                )
            }
        )

        Spacer(Modifier.height(22.dp))
        AboutAndLegalSection(useConfigCard = false)
    }
}

@Composable
private fun MeStatCell(
    label: String,
    value: Int,
    modifier: Modifier = Modifier,
    onClick: () -> Unit
) {
    val c = FilmlyTheme.colors
    Column(
        modifier = modifier
            .filmlyTag("me_stat_$label")
            .filmlyClickable(role = Role.Button, onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(
            text = "$value",
            color = c.textPrimary,
            style = filmlyTextStyle(19, FontWeight.ExtraBold, letterSpacing = -0.4, tabularFigures = true)
        )
        Spacer(Modifier.height(3.dp))
        Text(
            text = label,
            color = c.textMuted,
            style = filmlyTextStyle(11.5, FontWeight.Medium)
        )
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// 系统设置页（移植自 Flutter `lib/features/config/config_page.dart`）
// ─────────────────────────────────────────────────────────────────────────────

/**
 * 分组设置页（移动端布局）：外观主题、媒体库、AI 服务、元数据 API、NAS / SMB 默认连接、
 * AI 媒体理解、缓存管理与数据迁移（SAF 导入 / 导出，导入前自动备份）。
 */
@Composable
fun ConfigScreen(
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val hPad = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val context = LocalContext.current
    val focusManager = LocalFocusManager.current
    val scope = rememberCoroutineScope()

    // 表单字段
    var host by remember { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var domain by remember { mutableStateOf("") }
    var share by remember { mutableStateOf("") }
    var tmdb by remember { mutableStateOf("") }
    var tmdbApiBaseUrl by remember { mutableStateOf("") }
    var tmdbImageBaseUrl by remember { mutableStateOf("") }
    var autoScan by remember { mutableStateOf(true) }
    var aiAllowRemoteText by remember { mutableStateOf(false) }
    var aiMemoryEnabled by remember { mutableStateOf(true) }
    var crashReportingEnabled by remember { mutableStateOf(true) }
    var sentryDsn by remember { mutableStateOf("") }
    var exportingDiagnostics by remember { mutableStateOf(false) }

    // 页面状态
    var filled by remember { mutableStateOf(false) }
    var obscurePass by remember { mutableStateOf(true) }
    var obscureTmdb by remember { mutableStateOf(true) }
    var saving by remember { mutableStateOf(false) }
    var clearingCache by remember { mutableStateOf(false) }
    var transferring by remember { mutableStateOf(false) }
    var pendingImport by remember { mutableStateOf<ConfigPendingImport?>(null) }

    LaunchedEffect(Unit) {
        configPurgeTransferTemporaries(context.applicationContext)
    }

    LaunchedEffect(ui.isReady, ui.config, filled) {
        if (!filled && ui.isReady) {
            val cfg = ui.config
            host = cfg.smbHost
            username = cfg.smbUsername
            password = cfg.smbPassword
            domain = cfg.smbDomain
            share = cfg.smbShare
            tmdb = cfg.tmdbApiKey
            tmdbApiBaseUrl = cfg.tmdbApiBaseUrl
            tmdbImageBaseUrl = cfg.tmdbImageBaseUrl
            autoScan = cfg.autoScanOnStartup
            aiAllowRemoteText = cfg.aiAllowRemoteText
            aiMemoryEnabled = cfg.aiMemoryEnabled
            crashReportingEnabled = cfg.crashReportingEnabled
            sentryDsn = cfg.sentryDsn
            filled = true
        }
    }

    fun buildConfig(base: AppConfig = ui.config): AppConfig {
        val trimmedUser = username.trim()
        return base.copy(
            smbHost = host.trim(),
            smbUsername = trimmedUser.ifEmpty { "guest" },
            smbPassword = password,
            smbDomain = domain.trim(),
            smbShare = share.trim(),
            tmdbApiKey = tmdb.trim(),
            tmdbApiBaseUrl = tmdbApiBaseUrl.trim(),
            tmdbImageBaseUrl = tmdbImageBaseUrl.trim(),
            aiAllowRemoteText = aiAllowRemoteText,
            aiMemoryEnabled = aiMemoryEnabled,
            autoScanOnStartup = autoScan,
            crashReportingEnabled = crashReportingEnabled,
            sentryDsn = sentryDsn.trim()
        )
    }

    fun saveAll() {
        if (saving) return
        focusManager.clearFocus()
        saving = true
        scope.launch {
            try {
                state.configSave(buildConfig())
                state.showToast("设置已保存")
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    state.showToast("保存失败：${configErrorText(it)}")
                }
            } finally {
                saving = false
            }
        }
    }

    fun persistToggle(transform: (AppConfig) -> AppConfig) {
        scope.launch {
            try {
                state.configSave(transform(ui.config))
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    state.showToast("保存失败：${configErrorText(it)}")
                }
            }
        }
    }

    fun clearImageCache() {
        if (clearingCache) return
        clearingCache = true
        scope.launch {
            try {
                state.configClearImageCache()
                LibraryArtworkLoader.clearMemory()
                state.showToast("海报缓存已清除")
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    state.showToast("清除缓存失败：${configErrorText(it)}")
                }
            } finally {
                clearingCache = false
            }
        }
    }

    val importLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        scope.launch {
            try {
                pendingImport = configStageImportFromUri(context.applicationContext, uri)
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    state.showToast("导入失败：${configErrorText(it)}")
                }
            }
        }
    }

    val exportLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("application/octet-stream")
    ) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        if (transferring) return@rememberLauncherForActivityResult
        transferring = true
        scope.launch {
            try {
                val exportedName = state.configExportDatabase(context.applicationContext, uri)
                state.showToast("已导出数据库：$exportedName")
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    state.showToast("导出失败：${configErrorText(it)}")
                }
            } finally {
                transferring = false
            }
        }
    }

    val exportDiagnosticsLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("application/zip")
    ) { uri ->
        uri ?: return@rememberLauncherForActivityResult
        if (exportingDiagnostics) return@rememberLauncherForActivityResult
        exportingDiagnostics = true
        scope.launch {
            val tmpZip = File(context.cacheDir, "filmly_diag_${UUID.randomUUID()}.zip")
            try {
                withContext(Dispatchers.IO) {
                    FilmlyLog.exportArchive(tmpZip)
                    val output = context.contentResolver.openOutputStream(uri, "wt")
                        ?: context.contentResolver.openOutputStream(uri)
                        ?: error("无法写入所选位置")
                    output.use { out -> tmpZip.inputStream().use { input -> input.copyTo(out) } }
                }
                FilmlyLog.info(FilmlyLogCategory.APP, "Android 用户已导出诊断日志包")
                state.showToast("诊断日志已导出")
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    FilmlyLog.warning(FilmlyLogCategory.APP, "导出诊断日志失败", mapOf("error" to configErrorText(it)))
                    state.showToast("导出诊断日志失败：${configErrorText(it)}")
                }
            } finally {
                runCatching { tmpZip.delete() }
                exportingDiagnostics = false
            }
        }
    }

    fun beginImport() {
        if (transferring) return
        scope.launch {
            val staged = configStagedMigration(context.applicationContext)
            if (staged != null) {
                pendingImport = staged
            } else {
                importLauncher.launch(arrayOf("*/*"))
            }
        }
    }

    fun beginExport() {
        if (transferring) return
        exportLauncher.launch(CONFIG_EXPORT_SUGGESTED_NAME)
    }

    fun cancelPendingImport() {
        val pending = pendingImport ?: return
        pendingImport = null
        scope.launch { configDiscardPendingImport(pending) }
    }

    fun confirmPendingImport(pending: ConfigPendingImport) {
        if (transferring) return
        pendingImport = null
        transferring = true
        scope.launch {
            try {
                val result = state.configImportDatabase(context.applicationContext, pending)
                filled = false
                state.showToast(
                    "导入完成：媒体 ${result.mediaRows} 条，剧集 ${result.episodeRows} 条；当前数据备份已保存在 App 文档目录。"
                )
            } catch (error: Throwable) {
                configRethrowCancellation(error) {
                    state.showToast("导入失败：${configErrorText(it)}")
                }
            } finally {
                configDiscardPendingImport(pending)
                transferring = false
            }
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.safeDrawing)
    ) {
        if (!ui.isReady) {
            FilmlyLoadingIndicator(modifier = Modifier.align(Alignment.Center))
        } else {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .filmlyBouncingOverscroll()
                    .verticalScroll(rememberScrollState()),
                contentAlignment = Alignment.TopCenter
            ) {
                Column(
                    modifier = Modifier
                        .widthIn(max = 640.dp)
                        .fillMaxWidth()
                        .padding(
                            start = hPad,
                            top = if (isMobile) 12.dp else 28.dp,
                            end = hPad,
                            bottom = FilmlyMetrics.bottomScrollClearance(isMobile)
                        )
                ) {
                    FilmlyPageHeader(
                        title = "设置",
                        subtitle = "管理外观主题、媒体库、元数据来源与缓存。",
                        onBack = { state.shellGoBack() },
                        backTag = "config_back_btn"
                    )
                    Spacer(Modifier.height(if (isMobile) 20.dp else 28.dp))

                    // 外观主题
                    ConfigSection(title = "外观主题") {
                        FilmlySegmentedControl(
                            options = listOf(
                                FilmlySegmentOption(
                                    value = FilmlyThemePreference.DARK,
                                    label = FilmlyThemePreference.DARK.label,
                                    icon = Icons.Outlined.DarkMode,
                                    tag = "theme_segment_0"
                                ),
                                FilmlySegmentOption(
                                    value = FilmlyThemePreference.LIGHT,
                                    label = FilmlyThemePreference.LIGHT.label,
                                    icon = Icons.Outlined.LightMode,
                                    tag = "theme_segment_1"
                                ),
                                FilmlySegmentOption(
                                    value = FilmlyThemePreference.SYSTEM,
                                    label = FilmlyThemePreference.SYSTEM.label,
                                    icon = Icons.Outlined.BrightnessAuto,
                                    tag = "theme_segment_2"
                                )
                            ),
                            value = FilmlyThemePreference.fromStorage(ui.themeMode),
                            onChanged = { preference ->
                                scope.launch {
                                    try {
                                        state.configSetTheme(preference)
                                    } catch (error: Throwable) {
                                        configRethrowCancellation(error) {
                                            state.showToast("保存失败：${configErrorText(it)}")
                                        }
                                    }
                                }
                            }
                        )
                    }

                    Spacer(Modifier.height(20.dp))

                    // 媒体库（Android 移动端不展示桌面专属的扫描目录文本域与「保存并扫描目录」按钮）
                    ConfigSection(title = "媒体库") {
                        FilmlySwitchTile(
                            title = "启动时自动扫描",
                            subtitle = "打开应用时增量扫描已配置来源并补全元数据",
                            checked = autoScan,
                            onCheckedChange = { checked ->
                                autoScan = checked
                                persistToggle { it.copy(autoScanOnStartup = checked) }
                            },
                            padding = PaddingValues(0.dp),
                            tag = "config_auto_scan_switch"
                        )
                    }

                    Spacer(Modifier.height(20.dp))

                    // AI 服务
                    ConfigAiServiceSection(
                        ui = ui,
                        onOpenAiSettings = { state.shellPush(AppDestination.AiSettings()) }
                    )

                    Spacer(Modifier.height(20.dp))

                    // 元数据 API
                    ConfigSection(title = "元数据 API") {
                        ConfigField(
                            value = tmdb,
                            onValueChange = { tmdb = it },
                            label = "TMDB API Key",
                            hint = "用于抓取海报、评分、简介",
                            obscure = obscureTmdb,
                            onToggleObscure = { obscureTmdb = !obscureTmdb },
                            tag = "config_tmdb_api_key"
                        )
                        ConfigField(
                            value = tmdbApiBaseUrl,
                            onValueChange = { tmdbApiBaseUrl = it },
                            label = "TMDB API 镜像地址（可选）",
                            hint = "留空默认 https://api.themoviedb.org/3",
                            tag = "config_tmdb_api_base_url"
                        )
                        ConfigField(
                            value = tmdbImageBaseUrl,
                            onValueChange = { tmdbImageBaseUrl = it },
                            label = "TMDB 图片镜像地址（可选）",
                            hint = "留空默认 https://image.tmdb.org/t/p",
                            tag = "config_tmdb_image_base_url"
                        )
                        Text(
                            text = "配置完成后点击保存即可立即生效。",
                            color = c.textMuted,
                            style = filmlyTextStyle(12, lineHeight = 1.45),
                            modifier = Modifier.padding(bottom = 12.dp)
                        )
                        FilmlyButton(
                            text = if (saving) "保存中…" else "保存元数据设置",
                            icon = if (saving) null else Icons.Outlined.Save,
                            loading = saving,
                            enabled = !saving,
                            tag = "config_save_metadata_button",
                            onClick = ::saveAll
                        )
                    }

                    Spacer(Modifier.height(20.dp))

                    // NAS / SMB 默认连接
                    ConfigSection(title = "NAS / SMB 默认连接") {
                        ConfigField(
                            value = host,
                            onValueChange = { host = it },
                            label = "主机地址",
                            hint = "192.168.1.100",
                            tag = "config_smb_host"
                        )
                        ConfigField(
                            value = username,
                            onValueChange = { username = it },
                            label = "用户名",
                            tag = "config_smb_username"
                        )
                        ConfigField(
                            value = password,
                            onValueChange = { password = it },
                            label = "密码",
                            obscure = obscurePass,
                            onToggleObscure = { obscurePass = !obscurePass },
                            tag = "config_smb_password"
                        )
                        ConfigField(
                            value = domain,
                            onValueChange = { domain = it },
                            label = "域 / 工作组（可选）",
                            hint = "WORKGROUP",
                            tag = "config_smb_domain"
                        )
                        ConfigField(
                            value = share,
                            onValueChange = { share = it },
                            label = "默认共享（可选）",
                            bottomPadding = 0.dp,
                            tag = "config_smb_share"
                        )
                    }

                    Spacer(Modifier.height(20.dp))

                    // AI 媒体理解（移动端隐藏桌面专属的本地 Worker / 模型路径与本地视频字幕生成）
                    ConfigSection(title = "AI 媒体理解") {
                        FilmlySwitchTile(
                            title = "允许云端处理文本片段",
                            subtitle = "默认关闭；不会自动上传视频文件",
                            checked = aiAllowRemoteText,
                            onCheckedChange = { checked ->
                                aiAllowRemoteText = checked
                                persistToggle { it.copy(aiAllowRemoteText = checked) }
                            },
                            padding = PaddingValues(bottom = 14.dp),
                            tag = "config_ai_remote_text_switch"
                        )
                        FilmlySwitchTile(
                            title = "记录本地观看记忆",
                            subtitle = "用于观看回顾和本地推荐；关闭后不再写入观看事件",
                            checked = aiMemoryEnabled,
                            onCheckedChange = { checked ->
                                aiMemoryEnabled = checked
                                persistToggle { it.copy(aiMemoryEnabled = checked) }
                            },
                            padding = PaddingValues(bottom = 14.dp),
                            tag = "config_ai_memory_switch"
                        )
                        Text(
                            text = "AI 索引与媒体库数据库分开保存，删除或重建 AI 索引不会影响媒体、收藏和播放进度。",
                            color = c.textMuted,
                            style = filmlyTextStyle(12, lineHeight = 1.45),
                            modifier = Modifier.padding(top = 4.dp, bottom = 10.dp)
                        )
                        FilmlyButton(
                            text = if (saving) "保存中…" else "保存 AI 设置",
                            icon = if (saving) null else Icons.Outlined.AutoAwesome,
                            loading = saving,
                            enabled = !saving,
                            tag = "config_save_ai_button",
                            onClick = ::saveAll
                        )
                    }

                    Spacer(Modifier.height(24.dp))

                    // 缓存管理
                    ConfigSection(title = "缓存管理") {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = "清除海报缓存",
                                    color = c.textPrimary,
                                    style = filmlyTextStyle(15, FontWeight.Medium)
                                )
                                Spacer(Modifier.height(3.dp))
                                Text(
                                    text = "删除本地缓存的海报图片，下次将重新下载",
                                    color = c.textMuted,
                                    style = filmlyTextStyle(12)
                                )
                            }
                            Spacer(Modifier.width(12.dp))
                            FilmlyButton(
                                text = if (clearingCache) "清除中…" else "清除",
                                loading = clearingCache,
                                enabled = !clearingCache,
                                tag = "config_clear_cache_button",
                                onClick = ::clearImageCache
                            )
                        }
                    }

                    Spacer(Modifier.height(24.dp))

                    // 数据迁移
                    ConfigSection(title = "数据迁移") {
                        Text(
                            text = "覆盖安装不会自动复制其他设备的数据。导出数据库后，可通过 AirDrop、文件共享或“文件”App 放到另一台设备再导入。导入前会自动备份当前设备数据。",
                            color = c.textMuted,
                            style = filmlyTextStyle(12, lineHeight = 1.5),
                            modifier = Modifier.padding(bottom = 14.dp)
                        )
                        FilmlyButton(
                            text = if (transferring) "处理中…" else "导入数据库",
                            icon = if (transferring) null else Icons.Outlined.FileDownload,
                            loading = transferring,
                            enabled = !transferring,
                            tag = "config_import_database_button",
                            onClick = ::beginImport
                        )
                        Spacer(Modifier.height(10.dp))
                        FilmlyButton(
                            text = if (transferring) "处理中…" else "导出数据库",
                            icon = if (transferring) null else Icons.Outlined.FileUpload,
                            loading = transferring,
                            enabled = !transferring,
                            tag = "config_export_database_button",
                            onClick = ::beginExport
                        )
                    }

                    Spacer(Modifier.height(24.dp))

                    // 诊断与错误上报
                    ConfigSection(title = "诊断与错误上报") {
                        FilmlySwitchTile(
                            title = "自动上报崩溃与卡顿 (Sentry)",
                            subtitle = "仅上报匿名崩溃堆栈、主线程卡顿与错误摘要，自动脱敏凭据",
                            checked = crashReportingEnabled,
                            onCheckedChange = { checked ->
                                crashReportingEnabled = checked
                                persistToggle { it.copy(crashReportingEnabled = checked) }
                            },
                            padding = PaddingValues(bottom = 14.dp),
                            tag = "config_crash_reporting_switch"
                        )
                        ConfigField(
                            value = sentryDsn,
                            onValueChange = { sentryDsn = it },
                            label = "Sentry DSN（可选）",
                            hint = "留空时回退环境变量或构建默认配置",
                            tag = "config_sentry_dsn"
                        )
                        FilmlyButton(
                            text = if (exportingDiagnostics) "正在打包诊断日志…" else "导出诊断日志",
                            icon = if (exportingDiagnostics) null else Icons.Outlined.FileUpload,
                            loading = exportingDiagnostics,
                            enabled = !exportingDiagnostics,
                            tag = "config_export_diagnostics_button",
                            onClick = { exportDiagnosticsLauncher.launch("OpenFilmly-Diagnostics.zip") }
                        )
                    }

                    Spacer(Modifier.height(28.dp))

                    FilmlyButton(
                        text = if (saving) "保存中…" else "保存设置",
                        icon = if (saving) null else Icons.Rounded.Check,
                        variant = FilmlyButtonVariant.PRIMARY,
                        expanded = true,
                        loading = saving,
                        enabled = !saving,
                        tag = "config_save_button",
                        onClick = ::saveAll
                    )

                    if (BuildConfig.DEBUG) {
                        Spacer(Modifier.height(24.dp))
                        DeveloperPurchaseDebugSection(state = state, ui = ui)
                    }

                    Spacer(Modifier.height(24.dp))
                    AboutAndLegalSection(useConfigCard = true)
                }
            }
        }

        val pending = pendingImport
        if (pending != null && !transferring) {
            ConfigImportConfirmDialog(
                pending = pending,
                onCancel = ::cancelPendingImport,
                onConfirm = { confirmPendingImport(pending) }
            )
        }
    }
}

@Composable
private fun ConfigSection(
    title: String,
    content: @Composable ColumnScope.() -> Unit
) {
    Column(modifier = Modifier.fillMaxWidth()) {
        FilmlySectionHeader(title = title)
        FilmlyCard(
            radius = 18.dp,
            padding = PaddingValues(16.dp),
            modifier = Modifier.fillMaxWidth(),
            content = content
        )
    }
}

@Composable
private fun ConfigAiServiceSection(
    ui: AppUiSnapshot,
    onOpenAiSettings: () -> Unit
) {
    val c = FilmlyTheme.colors
    val llm = ui.config.effectiveLlmSettings
    val activeId = llm.activeProviderId
    val isConfigured = llm.isProviderConfigured(activeId)
    val preset = LlmProviderPresets.byIdOrCustom(activeId)
    val resolved = llm.resolveCredential(activeId)
    val activeModel = resolved?.model?.trim()?.takeIf { it.isNotEmpty() } ?: preset.defaultModel
    val statusText = if (isConfigured) "${preset.displayName} · $activeModel" else "未配置，点击设置"

    ConfigSection(title = "AI 服务") {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .filmlyTag("config_open_ai_settings")
                .filmlyClickable(role = Role.Button, onClick = onOpenAiSettings)
                .padding(vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .background(c.iconPlateAccentBg, RoundedCornerShape(10.dp)),
                contentAlignment = Alignment.Center
            ) {
                Icon(
                    imageVector = Icons.Outlined.AutoAwesome,
                    contentDescription = null,
                    tint = c.iconPlateAccentFg,
                    modifier = Modifier.size(19.dp)
                )
            }
            Spacer(Modifier.width(12.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "AI 服务与模型",
                    color = c.textPrimary,
                    style = filmlyTextStyle(15, FontWeight.SemiBold)
                )
                Spacer(Modifier.height(3.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(
                        modifier = Modifier
                            .size(6.dp)
                            .background(if (isConfigured) c.success else c.textMuted, CircleShape)
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(
                        text = statusText,
                        color = c.textSecondary,
                        style = filmlyTextStyle(12.5),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            Spacer(Modifier.width(8.dp))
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
private fun ConfigField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    hint: String = "",
    obscure: Boolean = false,
    onToggleObscure: (() -> Unit)? = null,
    bottomPadding: androidx.compose.ui.unit.Dp = 14.dp,
    tag: String? = null
) {
    val c = FilmlyTheme.colors
    FilmlyTextField(
        value = value,
        onValueChange = onValueChange,
        placeholder = hint,
        label = label,
        obscureText = obscure,
        tag = tag,
        modifier = Modifier.padding(bottom = bottomPadding),
        trailing = onToggleObscure?.let { toggle ->
            {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .filmlyClickable(
                            role = Role.Button,
                            onClickLabel = if (obscure) "显示" else "隐藏",
                            onClick = toggle
                        ),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = if (obscure) Icons.Rounded.Visibility else Icons.Rounded.VisibilityOff,
                        contentDescription = if (obscure) "显示" else "隐藏",
                        tint = c.textMuted,
                        modifier = Modifier.size(19.dp)
                    )
                }
            }
        }
    )
}

@Composable
private fun ConfigImportConfirmDialog(
    pending: ConfigPendingImport,
    onCancel: () -> Unit,
    onConfirm: () -> Unit
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(18.dp)
    Dialog(
        onDismissRequest = onCancel,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.54f))
                .pointerInput(Unit) { detectTapGestures { onCancel() } },
            contentAlignment = Alignment.Center
        ) {
            Column(
                modifier = Modifier
                    .padding(horizontal = 40.dp, vertical = 24.dp)
                    .widthIn(min = 280.dp, max = 560.dp)
                    .pointerInput(Unit) { detectTapGestures { } }
                    .filmlyShadow(
                        listOf(FilmlyShadow(Color.Black.copy(alpha = 0.30f), blurRadius = 24.dp, offsetY = 12.dp)),
                        shape
                    )
                    .background(c.surface1, shape)
                    .border(FilmlyColors.borderWidth, c.borderSubtle, shape)
                    .padding(24.dp)
            ) {
                Text(
                    text = "导入媒体库数据？",
                    color = c.textPrimary,
                    style = filmlyTextStyle(24, FontWeight.Bold, lineHeight = 1.33, letterSpacing = 0)
                )
                Spacer(Modifier.height(16.dp))
                Text(
                    text = if (pending.isStaged) {
                        "检测到从电脑放入的 Open Filmly 数据库，将合并导入当前设备。当前数据不会被删除。"
                    } else {
                        "将把 ${pending.displayName} 合并到当前设备。当前数据不会被删除，同一媒体的收藏会保留，播放进度取较新的记录。"
                    },
                    color = c.textSecondary,
                    style = filmlyTextStyle(13.5)
                )
                Spacer(Modifier.height(24.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End
                ) {
                    FilmlyButton(
                        text = "取消",
                        variant = FilmlyButtonVariant.GHOST,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 14.dp),
                        tag = "config_import_cancel_button",
                        onClick = onCancel
                    )
                    Spacer(Modifier.width(8.dp))
                    FilmlyButton(
                        text = "开始导入",
                        variant = FilmlyButtonVariant.PRIMARY,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 16.dp),
                        tag = "config_import_confirm_button",
                        onClick = onConfirm
                    )
                }
            }
        }
    }
}

@Composable
private fun AboutAndLegalSection(useConfigCard: Boolean) {
    val c = FilmlyTheme.colors
    val uriHandler = LocalUriHandler.current
    var showLicenses by remember { mutableStateOf(false) }

    FilmlySectionHeader(title = "关于与法律")
    val rows = listOf<@Composable () -> Unit>(
        {
            FilmlyListTile(
                icon = Icons.Rounded.Policy,
                title = "隐私政策",
                subtitle = "filmly.doctoroyy.net/privacy",
                tag = "legal_privacy_row",
                onClick = { runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/privacy") } }
            )
        },
        {
            FilmlyListTile(
                icon = Icons.Rounded.Gavel,
                title = "使用条款 (EULA)",
                subtitle = "filmly.doctoroyy.net/terms",
                tag = "legal_terms_row",
                onClick = { runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/terms") } }
            )
        },
        {
            FilmlyListTile(
                icon = Icons.Rounded.SupportAgent,
                title = "技术支持与联系",
                subtitle = "filmly.doctoroyy.net/support",
                tag = "legal_support_row",
                onClick = { runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/support") } }
            )
        },
        {
            FilmlyListTile(
                icon = Icons.Rounded.Code,
                title = "开源许可声明",
                subtitle = "LibVLC (LGPLv2.1+)、Media3、Compose、SQLite",
                tag = "legal_licenses_row",
                onClick = { showLicenses = true }
            )
        }
    )

    if (useConfigCard) {
        FilmlyCard(
            radius = 18.dp,
            padding = PaddingValues(vertical = 4.dp),
            modifier = Modifier.fillMaxWidth()
        ) {
            rows.forEachIndexed { index, row ->
                row()
                if (index < rows.lastIndex) FilmlySectionDivider()
            }
        }
    } else {
        FilmlySection(children = rows)
    }

    Spacer(Modifier.height(10.dp))
    Text(
        text = "Open Filmly v${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
        color = c.textMuted,
        style = filmlyTextStyle(11.5),
        modifier = Modifier.padding(horizontal = 4.dp)
    )

    if (showLicenses) {
        OpenSourceLicensesDialog(onDismiss = { showLicenses = false })
    }
}

@Composable
private fun OpenSourceLicensesDialog(onDismiss: () -> Unit) {
    val c = FilmlyTheme.colors
    val uriHandler = LocalUriHandler.current
    val shape = RoundedCornerShape(20.dp)
    val items = listOf(
        "LibVLC / libvlccore (LGPLv2.1+)" to "动态链接多媒体播放引擎，完整源码获取与说明见官网。",
        "AndroidX Media3 / ExoPlayer (Apache-2.0)" to "Android 硬件解码与自适应流媒体内核。",
        "Jetpack Compose / Kotlin Coroutines (Apache-2.0)" to "声明式界面与异步运行时框架。",
        "SQLite & kotlinx.serialization (Public Domain / Apache-2.0)" to "本地媒体库持久化与结构化配置解析。"
    )

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false)
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(Color.Black.copy(alpha = 0.56f))
                .pointerInput(Unit) { detectTapGestures { onDismiss() } }
                .padding(horizontal = 24.dp),
            contentAlignment = Alignment.Center
        ) {
            Column(
                modifier = Modifier
                    .widthIn(max = 500.dp)
                    .fillMaxWidth()
                    .filmlyShadow(c.floatingShadow, shape)
                    .clip(shape)
                    .background(c.surface1, shape)
                    .border(FilmlyColors.borderWidth, c.borderStrong, shape)
                    .pointerInput(Unit) { detectTapGestures { /* 拦截穿透 */ } }
                    .padding(22.dp)
            ) {
                Text(
                    text = "开源组件与许可声明",
                    color = c.textPrimary,
                    style = filmlyTextStyle(18, FontWeight.Bold)
                )
                Spacer(Modifier.height(12.dp))
                Column(
                    modifier = Modifier.verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    items.forEach { (name, desc) ->
                        Column {
                            Text(
                                text = name,
                                color = c.textPrimary,
                                style = filmlyTextStyle(13.5, FontWeight.SemiBold)
                            )
                            Spacer(Modifier.height(2.dp))
                            Text(
                                text = desc,
                                color = c.textSecondary,
                                style = filmlyTextStyle(12, lineHeight = 1.4)
                            )
                        }
                    }
                }
                Spacer(Modifier.height(16.dp))
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.End
                ) {
                    FilmlyButton(
                        text = "完整声明网页",
                        variant = FilmlyButtonVariant.GHOST,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 12.dp),
                        onClick = {
                            runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/licenses") }
                        }
                    )
                    Spacer(Modifier.width(8.dp))
                    FilmlyButton(
                        text = "关闭",
                        variant = FilmlyButtonVariant.PRIMARY,
                        height = 36.dp,
                        contentPadding = PaddingValues(horizontal = 16.dp),
                        onClick = onDismiss
                    )
                }
            }
        }
    }
}
