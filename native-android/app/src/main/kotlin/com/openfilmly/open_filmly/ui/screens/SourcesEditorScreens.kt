package com.openfilmly.open_filmly.ui.screens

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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CloudQueue
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.FolderOpen
import androidx.compose.material.icons.rounded.Link
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MovieFilter
import androidx.compose.material.icons.rounded.PersonOutline
import androidx.compose.material.icons.rounded.Storage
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.open_filmly.state.AppDestination
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.state.sourcesDescribeError
import com.openfilmly.open_filmly.state.sourcesGoBack
import com.openfilmly.open_filmly.state.sourcesNewId
import com.openfilmly.open_filmly.state.sourcesResolve
import com.openfilmly.open_filmly.state.sourcesReturnToRoot
import com.openfilmly.open_filmly.state.sourcesSave
import com.openfilmly.open_filmly.state.sourcesShowToast
import com.openfilmly.open_filmly.state.sourcesTestConnection
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyIconPlate
import com.openfilmly.open_filmly.ui.design.FilmlyListTile
import com.openfilmly.open_filmly.ui.design.FilmlyMetrics
import com.openfilmly.open_filmly.ui.design.FilmlySection
import com.openfilmly.open_filmly.ui.design.FilmlySectionDivider
import com.openfilmly.open_filmly.ui.design.FilmlySegmentedControl
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle
import kotlinx.coroutines.launch
import java.net.URI

/**
 * 添加文件源选择页（对应 Flutter `AddResourceSourcePage` 与 Swift `AddResourceSourceView`）。
 * 供 `ShellDestinations` 接线调用：签名 `(state, ui)`。
 */
@Composable
fun AddResourceSourceScreen(state: AppState, ui: AppUiSnapshot) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)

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

            SourcesCenteredHeader(
                title = "添加文件源",
                onBack = { state.sourcesGoBack() }
            )

            Spacer(Modifier.height(18.dp))

            // 分组 1：网络存储
            FilmlySection(title = "网络存储") {
                FilmlyListTile(
                    icon = Icons.Rounded.CloudQueue,
                    title = "WebDAV",
                    subtitle = "连接 Alist、Nextcloud 或自建 WebDAV",
                    emphasized = true,
                    onClick = {
                        state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.WEBDAV))
                    }
                )
                FilmlySectionDivider()
                FilmlyListTile(
                    icon = Icons.Rounded.Storage,
                    title = "OpenList",
                    subtitle = "挂载阿里云盘、115、夸克等多网盘聚合目录",
                    emphasized = true,
                    onClick = {
                        state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.OPENLIST))
                    }
                )
            }

            Spacer(Modifier.height(20.dp))

            // 分组 2：局域网共享
            FilmlySection(title = "局域网共享") {
                FilmlyListTile(
                    icon = Icons.Rounded.Dns,
                    title = "SMB / NAS",
                    subtitle = "连接局域网 Windows、macOS、群晖与威联通共享",
                    emphasized = true,
                    onClick = {
                        state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.SMB))
                    }
                )
            }

            Spacer(Modifier.height(20.dp))

            // 分组 3：个人媒体服务器
            FilmlySection(title = "个人媒体服务器") {
                FilmlyListTile(
                    icon = Icons.Rounded.MovieFilter,
                    title = "Emby",
                    subtitle = "同步 Emby 服务器海报墙、剧集与直链流",
                    onClick = {
                        state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.EMBY))
                    }
                )
                FilmlySectionDivider()
                FilmlyListTile(
                    icon = Icons.Rounded.MovieFilter,
                    title = "Jellyfin",
                    subtitle = "兼容 Jellyfin 开源媒体服务器",
                    onClick = {
                        state.shell.push(AppDestination.EditResourceSource(ResourceSourceType.JELLYFIN))
                    }
                )
            }

            Spacer(Modifier.height(20.dp))

            // 分组 4：本机存储
            FilmlySection(title = "本机存储") {
                FilmlyListTile(
                    icon = Icons.Rounded.FolderOpen,
                    title = "本地视频",
                    subtitle = "选择本机视频文件导入应用目录并智能刮削",
                    onClick = {
                        state.shell.push(AppDestination.LocalFolders)
                    }
                )
            }

            Spacer(Modifier.height(bottomClearance))
        }
    }
}

/**
 * 新建 / 编辑文件源配置页（对应 Flutter `EditResourceSourcePage` 与 Swift `EditResourceSourceView`）。
 * 供 `ShellDestinations` 接线调用：签名 `(type, sourceId, state, ui)`。
 */
@Composable
fun EditResourceSourceScreen(
    type: ResourceSourceType,
    sourceId: String?,
    state: AppState,
    ui: AppUiSnapshot
) {
    val c = FilmlyTheme.colors
    val isMobile = FilmlyTheme.isMobileLayout
    val horizontalPadding = FilmlyMetrics.pageHorizontalPadding(isMobile)
    val bottomClearance = FilmlyMetrics.bottomScrollClearance(isMobile)
    val coroutineScope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current

    val existing = remember(type, sourceId, ui.config.resourceSources) {
        if (sourceId.isNullOrBlank()) null else state.sourcesResolve(type, sourceId)
    }

    var name by remember { mutableStateOf("") }
    var protocol by remember { mutableStateOf("https") }
    var endpoint by remember { mutableStateOf("") }
    var port by remember { mutableStateOf("") }
    var path by remember { mutableStateOf("/") }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var domain by remember { mutableStateOf("") }
    var passwordVisible by remember { mutableStateOf(false) }

    var endpointError by remember { mutableStateOf<String?>(null) }
    var usernameError by remember { mutableStateOf<String?>(null) }
    var testing by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var initializedKey by remember { mutableStateOf<String?>(null) }

    val initKey = "${type.rawValue}:${sourceId.orEmpty()}"
    LaunchedEffect(initKey, existing) {
        if (initializedKey == initKey) return@LaunchedEffect
        initializedKey = initKey
        if (existing != null) {
            name = existing.name
            protocol = existing.protocolScheme.ifBlank { "https" }.lowercase()
            endpoint = existing.endpoint
            port = existing.port
            path = existing.path.ifBlank { "/" }
            username = existing.username
            password = existing.password
            domain = existing.domain
            // 若历史 WebDAV/OpenList/Emby endpoint 存了完整 URL，拆分为协议/主机/端口/路径，防止拼接重复
            if ((type == ResourceSourceType.WEBDAV || type == ResourceSourceType.OPENLIST || type == ResourceSourceType.EMBY || type == ResourceSourceType.JELLYFIN) &&
                (endpoint.startsWith("http://", ignoreCase = true) || endpoint.startsWith("https://", ignoreCase = true))
            ) {
                runCatching { URI(endpoint) }.getOrNull()?.let { uri ->
                    uri.scheme?.lowercase()?.takeIf { it == "http" || it == "https" }?.let { protocol = it }
                    uri.host?.takeIf { it.isNotBlank() }?.let { endpoint = it }
                    if (uri.port > 0) port = uri.port.toString()
                    uri.rawPath?.takeIf { it.isNotBlank() && it != "/" }?.let { path = it }
                }
            }
        } else {
            protocol = if (type == ResourceSourceType.OPENLIST) "http" else "https"
            port = when (type) {
                ResourceSourceType.SMB -> "445"
                ResourceSourceType.OPENLIST -> "5244"
                ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> "8096"
                ResourceSourceType.WEBDAV -> ""
                else -> ""
            }
            username = if (type == ResourceSourceType.SMB) "guest" else ""
            path = if (type == ResourceSourceType.SMB) "" else "/"
        }
    }

    fun applySmartPaste() {
        val raw = clipboard.getText()?.text?.trim().orEmpty()
        if (raw.isEmpty()) {
            state.sourcesShowToast("剪贴板为空")
            return
        }
        val uri = runCatching { URI(raw) }.getOrNull()
        if (uri != null && !uri.host.isNullOrBlank()) {
            val scheme = uri.scheme?.lowercase()
            if (scheme == "http" || scheme == "https") {
                protocol = scheme
            }
            endpoint = uri.host
            if (uri.port > 0) {
                port = uri.port.toString()
            }
            val userInfo = uri.userInfo
            if (!userInfo.isNullOrBlank()) {
                val colon = userInfo.indexOf(':')
                if (colon >= 0) {
                    username = userInfo.substring(0, colon)
                    password = userInfo.substring(colon + 1)
                } else {
                    username = userInfo
                }
            }
            val rawPath = uri.rawPath.orEmpty()
            if (rawPath.isNotBlank() && rawPath != "/") {
                path = if (type == ResourceSourceType.SMB) rawPath.trim('/') else rawPath
            }
            if (name.isBlank()) {
                name = uri.host
            }
            endpointError = null
            state.sourcesShowToast("已从剪贴板解析连接信息")
        } else {
            endpoint = raw.substringBefore('/').substringBefore(':')
            endpointError = null
            state.sourcesShowToast("已填入地址")
        }
    }

    fun validateAndBuild(): ResourceSource? {
        var valid = true
        val cleanEndpoint = endpoint.trim()
        if (cleanEndpoint.isEmpty()) {
            endpointError = when (type) {
                ResourceSourceType.SMB -> "请输入 NAS IP 或主机名"
                else -> "请输入服务器地址"
            }
            valid = false
        } else {
            endpointError = null
        }
        if ((type == ResourceSourceType.EMBY || type == ResourceSourceType.JELLYFIN) && username.trim().isEmpty()) {
            usernameError = "请输入登录用户名"
            valid = false
        } else {
            usernameError = null
        }
        if (!valid) return null

        val resolvedName = name.trim().ifEmpty {
            cleanEndpoint.removePrefix("https://").removePrefix("http://").substringBefore('/').ifEmpty {
                sourcesTypeLabel(type)
            }
        }
        return ResourceSource(
            id = existing?.id ?: sourcesNewId(),
            name = resolvedName,
            type = type,
            endpoint = cleanEndpoint,
            protocolScheme = protocol,
            port = port.trim(),
            username = username.trim(),
            password = password,
            // 保留原有 SMB domain，避免编辑保存时误清
            domain = if (type == ResourceSourceType.SMB) (domain.trim().ifEmpty { existing?.domain.orEmpty() }) else "",
            path = if (type == ResourceSourceType.SMB) path.trim().trim('/') else path.trim().ifEmpty { "/" },
            importedPaths = existing?.importedPaths ?: emptyList(),
            enabled = existing?.enabled ?: true
        )
    }

    val headerTitle = (if (existing != null) "编辑 " else "添加 ") + sourcesTypeLabel(type)

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas),
        contentAlignment = Alignment.TopCenter
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .widthIn(max = 600.dp)
                .statusBarsPadding()
                .filmlyBouncingOverscroll()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = horizontalPadding)
        ) {
            Spacer(Modifier.height(if (isMobile) 10.dp else 18.dp))

            SourcesCenteredHeader(
                title = headerTitle,
                onBack = { state.sourcesGoBack() },
                trailing = {
                    Row(
                        modifier = Modifier
                            .background(c.surface2, RoundedCornerShape(999.dp))
                            .filmlyClickable(role = Role.Button, onClick = ::applySmartPaste)
                            .padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.ContentPaste,
                            contentDescription = "智能粘贴",
                            tint = c.accent,
                            modifier = Modifier.size(14.dp)
                        )
                        Spacer(Modifier.width(4.dp))
                        Text(
                            text = "粘贴",
                            color = c.textPrimary,
                            style = filmlyTextStyle(12, FontWeight.Medium)
                        )
                    }
                }
            )

            Spacer(Modifier.height(20.dp))

            // WebDAV / OpenList / Emby / Jellyfin 协议切换
            if (type == ResourceSourceType.WEBDAV ||
                type == ResourceSourceType.OPENLIST ||
                type == ResourceSourceType.EMBY ||
                type == ResourceSourceType.JELLYFIN
            ) {
                FilmlySegmentedControl(
                    options = listOf("https" to "HTTPS", "http" to "HTTP"),
                    selected = protocol,
                    onSelect = { protocol = it }
                )
                Spacer(Modifier.height(16.dp))
            }

            SourcesOutlinedField(
                value = name,
                onValueChange = { name = it },
                label = "名称（可选）",
                placeholder = when (type) {
                    ResourceSourceType.SMB -> "例如：客厅 NAS"
                    ResourceSourceType.WEBDAV -> "例如：Alist 网盘"
                    ResourceSourceType.OPENLIST -> "例如：我的 OpenList"
                    else -> "例如：家庭影院服务器"
                },
                prefixIcon = Icons.Rounded.Storage
            )

            Spacer(Modifier.height(14.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                SourcesOutlinedField(
                    value = endpoint,
                    onValueChange = {
                        endpoint = it
                        endpointError = null
                    },
                    label = if (type == ResourceSourceType.SMB) "主机 / IP" else "服务器地址",
                    placeholder = if (type == ResourceSourceType.SMB) "192.168.1.10" else "nas.example.com",
                    prefixIcon = Icons.Rounded.Link,
                    errorText = endpointError,
                    keyboardType = KeyboardType.Uri,
                    modifier = Modifier.weight(1f)
                )
                SourcesOutlinedField(
                    value = port,
                    onValueChange = { port = it.filter { ch -> ch.isDigit() } },
                    label = "端口",
                    placeholder = when (type) {
                        ResourceSourceType.SMB -> "445"
                        ResourceSourceType.OPENLIST -> "5244"
                        ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> "8096"
                        else -> if (protocol == "https") "443" else "80"
                    },
                    keyboardType = KeyboardType.Number,
                    modifier = Modifier.width(108.dp)
                )
            }

            Spacer(Modifier.height(14.dp))

            if (type == ResourceSourceType.WEBDAV || type == ResourceSourceType.OPENLIST || type == ResourceSourceType.SMB) {
                SourcesOutlinedField(
                    value = path,
                    onValueChange = { path = it },
                    label = when (type) {
                        ResourceSourceType.SMB -> "共享目录（可选）"
                        ResourceSourceType.OPENLIST -> "起始路径（可选）"
                        else -> "基础路径"
                    },
                    placeholder = when (type) {
                        ResourceSourceType.SMB -> "例如：Media"
                        ResourceSourceType.OPENLIST -> "默认根目录 /"
                        else -> "例如：/dav"
                    },
                    prefixIcon = Icons.Rounded.FolderOpen
                )
                Spacer(Modifier.height(14.dp))
            }

            SourcesOutlinedField(
                value = username,
                onValueChange = {
                    username = it
                    usernameError = null
                },
                label = if (type == ResourceSourceType.EMBY || type == ResourceSourceType.JELLYFIN) "用户名" else "用户名（可选）",
                placeholder = when (type) {
                    ResourceSourceType.SMB -> "guest"
                    ResourceSourceType.OPENLIST -> "使用令牌或匿名请留空"
                    else -> "请输入用户名"
                },
                prefixIcon = Icons.Rounded.PersonOutline,
                errorText = usernameError
            )

            Spacer(Modifier.height(14.dp))

            SourcesOutlinedField(
                value = password,
                onValueChange = { password = it },
                label = if (type == ResourceSourceType.OPENLIST) "密码 / 令牌" else "密码",
                placeholder = if (type == ResourceSourceType.OPENLIST) "密码或个人令牌（匿名留空）" else "请输入密码（将本地加密存储）",
                prefixIcon = Icons.Rounded.Lock,
                obscureText = !passwordVisible,
                imeAction = ImeAction.Done,
                trailing = {
                    Box(
                        modifier = Modifier
                            .size(32.dp)
                            .filmlyClickable(role = Role.Button) { passwordVisible = !passwordVisible },
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = if (passwordVisible) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                            contentDescription = if (passwordVisible) "隐藏密码" else "显示密码",
                            tint = c.textMuted,
                            modifier = Modifier.size(18.dp)
                        )
                    }
                }
            )

            if (type == ResourceSourceType.SMB) {
                Spacer(Modifier.height(14.dp))
                SourcesOutlinedField(
                    value = domain,
                    onValueChange = { domain = it },
                    label = "工作组 / 域（可选）",
                    placeholder = "例如：WORKGROUP",
                    imeAction = ImeAction.Done
                )
            }

            Spacer(Modifier.height(24.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                FilmlyButton(
                    text = "测试连接",
                    onClick = {
                        val draft = validateAndBuild() ?: return@FilmlyButton
                        testing = true
                        coroutineScope.launch {
                            try {
                                val result = state.sourcesTestConnection(draft)
                                result.fold(
                                    onSuccess = { msg -> state.sourcesShowToast("✓ $msg") },
                                    onFailure = { err ->
                                        state.sourcesShowToast("✗ 连接失败：${sourcesDescribeError(err)}")
                                    }
                                )
                            } finally {
                                testing = false
                            }
                        }
                    },
                    variant = FilmlyButtonVariant.SECONDARY,
                    loading = testing,
                    enabled = !saving,
                    modifier = Modifier.weight(1f),
                    expanded = true
                )

                FilmlyButton(
                    text = "保存",
                    onClick = {
                        val source = validateAndBuild() ?: return@FilmlyButton
                        saving = true
                        coroutineScope.launch {
                            try {
                                state.sourcesSave(source)
                                state.sourcesShowToast("已保存「${source.name}」")
                                state.sourcesReturnToRoot()
                            } catch (e: Throwable) {
                                state.sourcesShowToast("保存失败：${sourcesDescribeError(e)}")
                            } finally {
                                saving = false
                            }
                        }
                    },
                    variant = FilmlyButtonVariant.ACCENT,
                    loading = saving,
                    enabled = !testing,
                    modifier = Modifier.weight(1f),
                    expanded = true
                )
            }

            Spacer(Modifier.height(bottomClearance))
        }
    }
}
