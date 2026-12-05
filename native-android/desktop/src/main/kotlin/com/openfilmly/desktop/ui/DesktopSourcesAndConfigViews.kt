package com.openfilmly.desktop.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.CloudQueue
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Dns
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Storage
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Code
import androidx.compose.material.icons.rounded.Gavel
import androidx.compose.material.icons.rounded.Policy
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.SupportAgent
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.openfilmly.core.models.AgentConversationRole
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.desktop.platform.DesktopWindowChrome
import com.openfilmly.desktop.state.DesktopAppState
import com.openfilmly.desktop.state.DesktopRoute
import com.openfilmly.desktop.state.DesktopUiState
import kotlinx.coroutines.launch
import java.util.UUID

@Composable
fun DesktopSourcesView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 36.dp, vertical = 24.dp)
    ) {
        Text("文件与媒体源", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Text("接入本地磁盘目录、局域网 SMB / NAS、WebDAV 与 Emby / Jellyfin。", color = c.textMuted, fontSize = 13.sp)
        Spacer(Modifier.height(20.dp))

        Text("本地媒体目录", color = c.textMuted, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(6.dp))
        DesktopCard(modifier = Modifier.fillMaxWidth()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .pointerHoverIcon(PointerIcon.Hand)
                    .clickable { state.pushRoute(DesktopRoute.LocalFolders) },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Icon(Icons.Outlined.Folder, contentDescription = null, tint = c.accent, modifier = Modifier.size(20.dp))
                Spacer(Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text("管理本地文件夹", color = c.textPrimary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    Text("已添加 ${ui.config.selectedFolders.size} 个本地目录", color = c.textMuted, fontSize = 12.sp)
                }
                DesktopButton("进入管理", style = DesktopButtonStyle.SECONDARY) {
                    state.pushRoute(DesktopRoute.LocalFolders)
                }
            }
        }

        Spacer(Modifier.height(20.dp))
        Text("网络与媒体服务器", color = c.textMuted, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(6.dp))
        DesktopCard(modifier = Modifier.fillMaxWidth()) {
            SourceActionRow(Icons.Outlined.CloudQueue, "WebDAV", "挂载 Alist、Nextcloud 或自建 WebDAV") {
                state.pushRoute(DesktopRoute.EditSource(ResourceSourceType.WEBDAV))
            }
            Spacer(Modifier.height(10.dp))
            SourceActionRow(Icons.Outlined.Storage, "OpenList", "挂载阿里云盘、115、夸克等多网盘聚合目录") {
                state.pushRoute(DesktopRoute.EditSource(ResourceSourceType.OPENLIST))
            }
            Spacer(Modifier.height(10.dp))
            SourceActionRow(Icons.Outlined.Storage, "SMB / NAS", "直连局域网共享文件夹与 NAS 存储") {
                state.pushRoute(DesktopRoute.EditSource(ResourceSourceType.SMB))
            }
            Spacer(Modifier.height(10.dp))
            SourceActionRow(Icons.Outlined.Dns, "Emby / Jellyfin", "接入个人流媒体服务器片库") {
                state.pushRoute(DesktopRoute.EditSource(ResourceSourceType.EMBY))
            }
        }

        if (ui.config.resourceSources.isNotEmpty()) {
            Spacer(Modifier.height(20.dp))
            Text("已配置来源 (${ui.config.resourceSources.size})", color = c.textMuted, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(6.dp))
            ui.config.resourceSources.forEach { src ->
                DesktopCard(modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(src.name, color = c.textPrimary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                            Text("${src.type.label} · ${src.endpoint}", color = c.textMuted, fontSize = 12.sp)
                        }
                        if (src.type == ResourceSourceType.OPENLIST ||
                            src.type == ResourceSourceType.WEBDAV ||
                            src.type == ResourceSourceType.EMBY ||
                            src.type == ResourceSourceType.JELLYFIN
                        ) {
                            DesktopButton(
                                text = if (ui.scanningLibrary) "导入中…" else "导入片库",
                                style = DesktopButtonStyle.PRIMARY,
                                enabled = !ui.scanningLibrary
                            ) {
                                state.importResourceSource(src)
                            }
                            Spacer(Modifier.width(8.dp))
                        }
                        DesktopButton("编辑", style = DesktopButtonStyle.SECONDARY) {
                            state.pushRoute(DesktopRoute.EditSource(src.type, src.id))
                        }
                        Spacer(Modifier.width(8.dp))
                        DesktopButton("移除", style = DesktopButtonStyle.DANGER) {
                            state.deleteResourceSource(src.id)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SourceActionRow(icon: ImageVector, title: String, subtitle: String, onClick: () -> Unit) {
    val c = LocalDesktopColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(c.surface2.copy(alpha = 0.55f))
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable(onClick = onClick)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, contentDescription = null, tint = c.accent, modifier = Modifier.size(19.dp))
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = c.textPrimary, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            Text(subtitle, color = c.textMuted, fontSize = 12.sp)
        }
        Text("配置 >", color = c.accent, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
fun DesktopEditSourceView(state: DesktopAppState, ui: DesktopUiState, type: ResourceSourceType, sourceId: String?) {
    val existing = ui.config.resourceSources.firstOrNull { it.id == sourceId }
    var name by remember(sourceId) { mutableStateOf(existing?.name ?: type.label) }
    var endpoint by remember(sourceId) { mutableStateOf(existing?.endpoint.orEmpty()) }
    val defaultPort = when (type) {
        ResourceSourceType.SMB -> "445"
        ResourceSourceType.OPENLIST -> "5244"
        else -> ""
    }
    var port by remember(sourceId) { mutableStateOf(existing?.port ?: defaultPort) }
    var username by remember(sourceId) { mutableStateOf(existing?.username.orEmpty()) }
    var password by remember(sourceId) { mutableStateOf(existing?.password.orEmpty()) }
    var path by remember(sourceId) { mutableStateOf(existing?.path ?: "/") }
    var testResult by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val c = LocalDesktopColors.current

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(36.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text("${type.label} 配置", color = c.textPrimary, fontSize = 22.sp, fontWeight = FontWeight.Bold)
        DesktopCard(modifier = Modifier.widthIn(max = 620.dp)) {
            DesktopTextField(name, { name = it }, "名称，例如：客厅 NAS", label = "显示名称")
            Spacer(Modifier.height(10.dp))
            DesktopTextField(
                endpoint,
                { endpoint = it },
                when (type) {
                    ResourceSourceType.SMB -> "192.168.x.x 或主机名"
                    ResourceSourceType.OPENLIST -> "https://openlist.example.com:5244"
                    else -> "http(s)://server:port"
                },
                label = if (type == ResourceSourceType.SMB) "主机地址" else "服务器 URL"
            )
            if (type == ResourceSourceType.SMB || type == ResourceSourceType.OPENLIST) {
                Spacer(Modifier.height(10.dp))
                DesktopTextField(port, { port = it }, defaultPort, label = "端口")
            }
            if (type == ResourceSourceType.SMB || type == ResourceSourceType.OPENLIST || type == ResourceSourceType.WEBDAV) {
                Spacer(Modifier.height(10.dp))
                DesktopTextField(
                    path,
                    { path = it },
                    if (type == ResourceSourceType.SMB) "/Movies" else "/",
                    label = if (type == ResourceSourceType.SMB) "共享根路径" else "导入起始路径"
                )
            }
            Spacer(Modifier.height(10.dp))
            DesktopTextField(
                username,
                { username = it },
                if (type == ResourceSourceType.OPENLIST) "选填（使用令牌或匿名请留空）" else "用户名",
                label = if (type == ResourceSourceType.OPENLIST) "用户名（可选）" else "用户名"
            )
            Spacer(Modifier.height(10.dp))
            DesktopTextField(
                password,
                { password = it },
                if (type == ResourceSourceType.OPENLIST) "密码或个人令牌（匿名留空）" else "密码",
                label = if (type == ResourceSourceType.OPENLIST) "密码 / 令牌" else "密码"
            )
            testResult?.let { msg ->
                Spacer(Modifier.height(10.dp))
                Text(msg, color = c.accent, fontSize = 12.5.sp)
            }
            Spacer(Modifier.height(14.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                DesktopButton("测试连接", style = DesktopButtonStyle.SECONDARY) {
                    val src = ResourceSource(
                        id = existing?.id ?: UUID.randomUUID().toString(),
                        name = name.ifBlank { type.label },
                        type = type,
                        endpoint = endpoint,
                        port = port,
                        username = username,
                        password = password,
                        path = path
                    )
                    scope.launch { testResult = state.testSourceConnection(src) }
                }
                DesktopButton("保存配置", style = DesktopButtonStyle.PRIMARY) {
                    val src = ResourceSource(
                        id = existing?.id ?: UUID.randomUUID().toString(),
                        name = name.ifBlank { type.label },
                        type = type,
                        endpoint = endpoint,
                        port = port,
                        username = username,
                        password = password,
                        path = path
                    )
                    state.saveResourceSource(src)
                }
            }
        }
    }
}

@Composable
fun DesktopLocalFoldersView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val scope = rememberCoroutineScope()
    Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(36.dp)) {
        Text("本地目录管理", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Text("添加本地磁盘文件夹后，将递归扫描其中的影片并自动匹配海报与分集。", color = c.textMuted, fontSize = 13.sp)
        Spacer(Modifier.height(18.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            DesktopButton("添加文件夹", icon = Icons.Rounded.Add, style = DesktopButtonStyle.PRIMARY) {
                DesktopWindowChrome.pickDirectory()?.let { state.addLocalFolder(it.absolutePath) }
            }
            DesktopButton(
                text = if (ui.scanningLibrary) "扫描中…" else "扫描全部目录",
                icon = Icons.Rounded.Refresh,
                enabled = !ui.scanningLibrary && ui.config.selectedFolders.isNotEmpty()
            ) {
                scope.launch { state.scanLocalFolders(ui.config.selectedFolders) }
            }
        }
        Spacer(Modifier.height(18.dp))
        DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
            if (ui.config.selectedFolders.isEmpty()) {
                Text("暂未添加任何本地扫描目录", color = c.textMuted, fontSize = 13.sp)
            } else {
                ui.config.selectedFolders.forEach { folder ->
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(Icons.Outlined.Folder, contentDescription = null, tint = c.accent, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(10.dp))
                        Text(folder, color = c.textPrimary, fontSize = 13.sp, modifier = Modifier.weight(1f))
                        Icon(
                            imageVector = Icons.Outlined.DeleteOutline,
                            contentDescription = "删除",
                            tint = c.danger,
                            modifier = Modifier
                                .size(20.dp)
                                .pointerHoverIcon(PointerIcon.Hand)
                                .clickable { state.removeLocalFolder(folder) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
fun DesktopConfigView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val scope = rememberCoroutineScope()
    var tmdbKey by remember(ui.config.tmdbApiKey) { mutableStateOf(ui.config.tmdbApiKey) }
    var sentryDsn by remember(ui.config.sentryDsn) { mutableStateOf(ui.config.sentryDsn) }
    var manualFolderText by remember(ui.config.selectedFolders) {
        mutableStateOf(ui.config.selectedFolders.joinToString("\n"))
    }
    var showManualFolders by remember { mutableStateOf(false) }
    var showLicensesDialog by remember { mutableStateOf(false) }

    Box(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 36.dp, vertical = 24.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            Column {
                Text("设置", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
                Text("管理外观主题、媒体库扫描目录、AI 模型与数据迁移。", color = c.textMuted, fontSize = 13.sp)
            }

            // 1. 外观主题
            DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
                Text("外观主题", color = c.textPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    DesktopButton(
                        text = "暗夜影院",
                        style = if (ui.config.themeMode == "dark") DesktopButtonStyle.PRIMARY else DesktopButtonStyle.SECONDARY
                    ) { state.setThemeMode("dark") }
                    DesktopButton(
                        text = "暖纸浅色",
                        style = if (ui.config.themeMode == "light") DesktopButtonStyle.PRIMARY else DesktopButtonStyle.SECONDARY
                    ) { state.setThemeMode("light") }
                }
            }

            // 2. 媒体库与可视化目录列表
            DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("本地扫描目录", color = c.textPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                    Text(
                        text = if (showManualFolders) "收起手动编辑" else "手动路径",
                        color = c.textSecondary,
                        fontSize = 12.sp,
                        modifier = Modifier.pointerHoverIcon(PointerIcon.Hand).clickable { showManualFolders = !showManualFolders }
                    )
                    Spacer(Modifier.width(10.dp))
                    DesktopButton("添加目录", icon = Icons.Rounded.Add, style = DesktopButtonStyle.SECONDARY) {
                        DesktopWindowChrome.pickDirectory()?.let { state.addLocalFolder(it.absolutePath) }
                    }
                }
                Spacer(Modifier.height(10.dp))
                if (ui.config.selectedFolders.isEmpty()) {
                    Text("暂未添加本地目录，点击右上角「添加目录」选择文件夹。", color = c.textMuted, fontSize = 12.5.sp)
                } else {
                    ui.config.selectedFolders.forEach { folder ->
                        Row(modifier = Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Outlined.Folder, contentDescription = null, tint = c.accent, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(folder, color = c.textPrimary, fontSize = 12.5.sp, modifier = Modifier.weight(1f))
                            Text("移除", color = c.danger, fontSize = 12.sp, modifier = Modifier.pointerHoverIcon(PointerIcon.Hand).clickable { state.removeLocalFolder(folder) })
                        }
                    }
                }
                if (showManualFolders) {
                    Spacer(Modifier.height(10.dp))
                    DesktopTextField(
                        value = manualFolderText,
                        onValueChange = { manualFolderText = it },
                        placeholder = "每行一个绝对路径",
                        singleLine = false
                    )
                    Spacer(Modifier.height(8.dp))
                    DesktopButton("应用路径列表", style = DesktopButtonStyle.SECONDARY) {
                        val list = manualFolderText.lines().map { it.trim() }.filter { it.isNotEmpty() }.distinct()
                        scope.launch {
                            state.saveConfig(ui.config.copy(selectedFolders = list))
                            state.showToast("已更新本地目录列表")
                        }
                    }
                }
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("启动时自动增量扫描", color = c.textPrimary, fontSize = 13.5.sp, modifier = Modifier.weight(1f))
                    Switch(
                        checked = ui.config.autoScanOnStartup,
                        onCheckedChange = { checked ->
                            scope.launch { state.saveConfig(ui.config.copy(autoScanOnStartup = checked)) }
                        },
                        colors = SwitchDefaults.colors(checkedTrackColor = c.accent)
                    )
                }
            }

            // 3. AI 服务入口 + 元数据
            DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
                val activeId = ui.config.effectiveLlmSettings.activeProviderId
                val preset = LlmProviderPresets.byIdOrCustom(activeId)
                Row(
                    modifier = Modifier.fillMaxWidth().pointerHoverIcon(PointerIcon.Hand).clickable { state.pushRoute(DesktopRoute.AiSettings) },
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Icon(Icons.Outlined.AutoAwesome, contentDescription = null, tint = c.accent, modifier = Modifier.size(20.dp))
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text("AI 服务与模型", color = c.textPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                        Text("${preset.displayName} · Windows 桌面版全部免费开放", color = c.textMuted, fontSize = 12.sp)
                    }
                    Text("配置 >", color = c.accent, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
                Spacer(Modifier.height(14.dp))
                DesktopTextField(tmdbKey, { tmdbKey = it }, "TMDB API Key (可选)", label = "TMDB API Key")
                Spacer(Modifier.height(10.dp))
                DesktopButton("保存 TMDB Key", style = DesktopButtonStyle.SECONDARY) {
                    scope.launch {
                        state.saveConfig(ui.config.copy(tmdbApiKey = tmdbKey.trim()))
                        state.showToast("TMDB Key 已安全写入凭据库")
                    }
                }
            }

            // 4. 缓存与数据迁移
            DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
                Text("数据管理与迁移", color = c.textPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    DesktopButton("导出数据库快照", style = DesktopButtonStyle.SECONDARY) {
                        DesktopWindowChrome.pickDatabaseExportFile()?.let { state.exportDatabase(it) }
                    }
                    DesktopButton("合并导入数据库", style = DesktopButtonStyle.SECONDARY) {
                        DesktopWindowChrome.pickDatabaseImportFile()?.let { state.importDatabase(it) }
                    }
                    DesktopButton("清除海报缓存", style = DesktopButtonStyle.GHOST) {
                        state.clearImageCache()
                    }
                }
            }

            // 4.5 诊断与错误上报
            DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
                Text("诊断与错误上报", color = c.textPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(10.dp))
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("自动上报崩溃与卡顿 (Sentry)", color = c.textPrimary, fontSize = 13.5.sp)
                        Text("仅上报匿名崩溃堆栈、主线程卡顿与错误摘要，自动脱敏凭据", color = c.textMuted, fontSize = 11.5.sp)
                    }
                    Switch(
                        checked = ui.config.crashReportingEnabled,
                        onCheckedChange = { checked ->
                            scope.launch { state.saveConfig(ui.config.copy(crashReportingEnabled = checked)) }
                        },
                        colors = SwitchDefaults.colors(checkedTrackColor = c.accent)
                    )
                }
                Spacer(Modifier.height(10.dp))
                DesktopTextField(sentryDsn, { sentryDsn = it }, "留空时回退环境变量或构建默认配置", label = "Sentry DSN（可选）")
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    DesktopButton("保存诊断配置", style = DesktopButtonStyle.SECONDARY) {
                        scope.launch {
                            state.saveConfig(ui.config.copy(sentryDsn = sentryDsn.trim()))
                            state.showToast("诊断配置已保存")
                        }
                    }
                    DesktopButton("导出诊断日志", style = DesktopButtonStyle.SECONDARY) {
                        DesktopWindowChrome.pickDiagnosticsExportFile()?.let { state.exportDiagnostics(it) }
                    }
                }
            }

            // 5. 关于与法律（隐私 / 条款 / 支持 / LGPL 声明）
            DesktopCard(modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth()) {
                Text("关于与法律", color = c.textPrimary, fontSize = 14.5.sp, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(10.dp))
                LegalRow(Icons.Rounded.Policy, "隐私政策", "filmly.doctoroyy.net/privacy") {
                    DesktopWindowChrome.openExternalUrl("https://filmly.doctoroyy.net/privacy")
                }
                LegalRow(Icons.Rounded.Gavel, "使用条款 (EULA)", "filmly.doctoroyy.net/terms") {
                    DesktopWindowChrome.openExternalUrl("https://filmly.doctoroyy.net/terms")
                }
                LegalRow(Icons.Rounded.SupportAgent, "技术支持与反馈", "filmly.doctoroyy.net/support") {
                    DesktopWindowChrome.openExternalUrl("https://filmly.doctoroyy.net/support")
                }
                LegalRow(Icons.Rounded.Code, "开源组件与 LibVLC LGPLv2.1+ 声明", "点击查看详细开源许可与源码获取方式") {
                    showLicensesDialog = true
                }
                Spacer(Modifier.height(8.dp))
                Text("Open Filmly Desktop v${DesktopAppState.APP_VERSION}", color = c.textMuted, fontSize = 11.5.sp)
            }
        }

        if (showLicensesDialog) {
            DesktopLicensesDialog { showLicensesDialog = false }
        }
    }
}

@Composable
private fun LegalRow(icon: ImageVector, title: String, subtitle: String, onClick: () -> Unit) {
    val c = LocalDesktopColors.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .pointerHoverIcon(PointerIcon.Hand)
            .clickable(onClick = onClick)
            .padding(vertical = 7.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(icon, contentDescription = null, tint = c.accent, modifier = Modifier.size(17.dp))
        Spacer(Modifier.width(10.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(title, color = c.textPrimary, fontSize = 13.5.sp, fontWeight = FontWeight.Medium)
            Text(subtitle, color = c.textMuted, fontSize = 11.5.sp)
        }
        Text(">", color = c.textMuted, fontSize = 13.sp)
    }
}

@Composable
private fun DesktopLicensesDialog(onDismiss: () -> Unit) {
    val c = LocalDesktopColors.current
    val shape = RoundedCornerShape(16.dp)
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black.copy(alpha = 0.56f))
            .pointerInput(Unit) { detectTapGestures { onDismiss() } }
            .padding(24.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 500.dp)
                .fillMaxWidth()
                .clip(shape)
                .background(c.surface1, shape)
                .border(0.8.dp, c.borderStrong, shape)
                .pointerInput(Unit) { detectTapGestures { } }
                .padding(22.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text("开源组件与许可声明", color = c.textPrimary, fontSize = 17.sp, fontWeight = FontWeight.Bold)
            Text("• LibVLC / libvlccore (LGPLv2.1+)：通过 JNA 动态链接调用 libvlc.dll，未修改 VLC 源码，未使用 GPLv3 vlcj。", color = c.textSecondary, fontSize = 12.5.sp)
            Text("• Compose Multiplatform / Kotlin / Coroutines (Apache-2.0)", color = c.textSecondary, fontSize = 12.5.sp)
            Text("• Xerial SQLite JDBC (Apache-2.0 / SQLite Public Domain) 与 JNA (LGPLv2.1+ / Apache-2.0)", color = c.textSecondary, fontSize = 12.5.sp)
            Spacer(Modifier.height(6.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                DesktopButton("查看官网完整声明", style = DesktopButtonStyle.GHOST) {
                    DesktopWindowChrome.openExternalUrl("https://filmly.doctoroyy.net/licenses")
                }
                Spacer(Modifier.width(8.dp))
                DesktopButton("关闭", style = DesktopButtonStyle.PRIMARY) { onDismiss() }
            }
        }
    }
}

@Composable
fun DesktopAiSettingsView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    val scope = rememberCoroutineScope()
    val llm = ui.config.effectiveLlmSettings
    var selectedProviderId by remember(llm.activeProviderId) { mutableStateOf(llm.activeProviderId) }
    val preset = LlmProviderPresets.byIdOrCustom(selectedProviderId)
    val saved = llm.providers[selectedProviderId]
    var apiKey by remember(selectedProviderId) { mutableStateOf(saved?.apiKey.orEmpty()) }
    var baseUrl by remember(selectedProviderId) { mutableStateOf(saved?.baseUrl?.ifBlank { preset.defaultBaseUrl } ?: preset.defaultBaseUrl) }
    var model by remember(selectedProviderId) { mutableStateOf(saved?.model?.ifBlank { preset.defaultModel } ?: preset.defaultModel) }
    var llamaModelPath by remember(ui.config.llamaModelPath) { mutableStateOf(ui.config.llamaModelPath) }
    var llamaLoraPath by remember(ui.config.llamaLoraPath) { mutableStateOf(ui.config.llamaLoraPath) }
    var testMessage by remember { mutableStateOf<String?>(null) }

    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(36.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Text("AI 服务与模型配置", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            listOf(
                LlmProviderPresets.llamacpp,
                LlmProviderPresets.ollama,
                LlmProviderPresets.gemini,
                LlmProviderPresets.openai,
                LlmProviderPresets.deepseek
            ).forEach { p ->
                DesktopButton(
                    text = p.displayName,
                    style = if (selectedProviderId == p.id) DesktopButtonStyle.PRIMARY else DesktopButtonStyle.SECONDARY
                ) { selectedProviderId = p.id }
            }
        }
        DesktopCard(modifier = Modifier.widthIn(max = 620.dp)) {
            if (preset.requiresApiKey) {
                DesktopTextField(apiKey, { apiKey = it }, "填入 API Key（加密保存于系统 DPAPI / 私有库）", label = "API Key")
                Spacer(Modifier.height(10.dp))
            }
            if (selectedProviderId == LlmProviderPresets.llamacpp.id) {
                DesktopTextField(llamaModelPath, { llamaModelPath = it }, "例如：~/Models/Qwen3.5-0.8B-Q4_K_M.gguf", label = "本地 GGUF 小模型路径")
                Spacer(Modifier.height(10.dp))
                DesktopTextField(llamaLoraPath, { llamaLoraPath = it }, "选填：./filmly-agent-lora.gguf（特异化微调）", label = "LoRA 适配器路径（可选）")
                Spacer(Modifier.height(10.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                    DesktopButton("启动本地引擎", style = DesktopButtonStyle.PRIMARY) {
                        state.startLocalLlamaServer(llamaModelPath, llamaLoraPath)
                    }
                    DesktopButton("停止引擎", style = DesktopButtonStyle.SECONDARY) {
                        state.stopLocalLlamaServer()
                    }
                    Text(ui.llamaServerStatusText, color = c.textMuted, fontSize = 12.sp)
                }
                Spacer(Modifier.height(14.dp))
            }
            DesktopTextField(baseUrl, { baseUrl = it }, preset.defaultBaseUrl, label = "API Base URL")
            Spacer(Modifier.height(10.dp))
            DesktopTextField(model, { model = it }, preset.defaultModel, label = "模型 ID")
            testMessage?.let { msg ->
                Spacer(Modifier.height(10.dp))
                Text(msg, color = c.accent, fontSize = 12.5.sp)
            }
            Spacer(Modifier.height(14.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                DesktopButton("连通测试", style = DesktopButtonStyle.SECONDARY) {
                    scope.launch {
                        testMessage = state.testLlmConnection(selectedProviderId, LlmProviderConfig(apiKey, baseUrl, model))
                    }
                }
                DesktopButton("保存并激活", style = DesktopButtonStyle.PRIMARY) {
                    scope.launch {
                        val updatedLlm = llm.withProviderCredential(
                            providerId = selectedProviderId,
                            credential = LlmProviderConfig(apiKey.trim(), baseUrl.trim(), model.trim()),
                            activate = true
                        )
                        state.saveConfig(ui.config.copy(llm = updatedLlm))
                        state.showToast("已激活 ${preset.displayName} · $model")
                    }
                }
            }
        }
    }
}

@Composable
fun DesktopAgentView(state: DesktopAppState, ui: DesktopUiState) {
    val c = LocalDesktopColors.current
    var input by remember { mutableStateOf("") }
    var pendingConsentText by remember { mutableStateOf<String?>(null) }

    fun submit(text: String) {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        if (state.needsCloudAiConsent()) {
            pendingConsentText = trimmed
            return
        }
        input = ""
        state.sendAgentMessage(trimmed)
    }

    Box(modifier = Modifier.fillMaxSize()) {
        Column(modifier = Modifier.fillMaxSize().padding(28.dp)) {
            Text("Filmly Agent", color = c.textPrimary, fontSize = 24.sp, fontWeight = FontWeight.Bold)
            Text("斜杠指令（/audit /collections /memory）与智能对话工作台。", color = c.textMuted, fontSize = 12.5.sp)
            Spacer(Modifier.height(14.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("/audit 体检媒体库", "/collections 生成智能片单", "/memory 观影记忆").forEach { cmd ->
                    DesktopButton(cmd, style = DesktopButtonStyle.SECONDARY) {
                        submit(cmd.substringBefore(" "))
                    }
                }
            }
            Spacer(Modifier.height(16.dp))
            Column(
                modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                ui.agentMessages.forEach { msg ->
                    val isUser = msg.role == AgentConversationRole.USER
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = if (isUser) Arrangement.End else Arrangement.Start) {
                        Box(
                            modifier = Modifier
                                .widthIn(max = 620.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(if (isUser) c.accentSoft else c.surface1)
                                .border(0.7.dp, c.borderSubtle, RoundedCornerShape(12.dp))
                                .padding(horizontal = 14.dp, vertical = 10.dp)
                        ) {
                            Text(msg.content, color = c.textPrimary, fontSize = 13.5.sp, lineHeight = 19.sp)
                        }
                    }
                }
            }
            Spacer(Modifier.height(12.dp))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                DesktopTextField(
                    value = input,
                    onValueChange = { input = it },
                    placeholder = "输入问题或 /audit、/collections…",
                    modifier = Modifier.weight(1f)
                )
                DesktopButton(if (ui.agentBusy) "处理中" else "发送", icon = Icons.AutoMirrored.Rounded.Send, style = DesktopButtonStyle.PRIMARY, enabled = !ui.agentBusy) {
                    submit(input)
                }
            }
        }

        if (pendingConsentText != null) {
            DesktopAiPrivacyConsentDialog(
                providerName = state.activeProviderDisplayName(),
                onDecline = { pendingConsentText = null },
                onAccept = {
                    val prompt = pendingConsentText
                    pendingConsentText = null
                    input = ""
                    state.markAiConsentGranted()
                    if (!prompt.isNullOrEmpty()) {
                        state.sendAgentMessage(prompt)
                    }
                }
            )
        }
    }
}
