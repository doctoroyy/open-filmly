package com.openfilmly.open_filmly.state

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.openfilmly.core.media.EmbyImportResult
import com.openfilmly.core.media.EmbyLibraryImportService
import com.openfilmly.core.media.LibraryConsolidation
import com.openfilmly.core.media.LibraryImportError
import com.openfilmly.core.media.LibraryMetadataSyncResult
import com.openfilmly.core.media.LibraryMetadataSyncService
import com.openfilmly.core.media.LibraryScanResult
import com.openfilmly.core.media.LibraryScannerService
import com.openfilmly.core.media.MediaLibraryEntryFactory
import com.openfilmly.core.media.NetworkLibraryImportResult
import com.openfilmly.core.media.OpenListLibraryImportService
import com.openfilmly.core.media.SmbLibraryImportService
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.WebDavLibraryImportService
import com.openfilmly.core.media.allIds
import com.openfilmly.core.media.idsWithoutPoster
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.network.EmbyConfig
import com.openfilmly.core.network.EmbyService
import com.openfilmly.core.network.OpenListConfig
import com.openfilmly.core.network.OpenListEntry
import com.openfilmly.core.network.OpenListService
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbFileEntry
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.WebDavConfig
import com.openfilmly.core.network.WebDavEntry
import com.openfilmly.core.network.WebDavService
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URI
import java.util.UUID

// ─────────────────────────────────────────────────────────────────────────────
// AppState 拓展：文件源管理、网络源浏览导入与本地文件夹管理（对齐 Flutter & Swift AppState+Sources）。
// ─────────────────────────────────────────────────────────────────────────────

fun sourcesNewId(): String = UUID.randomUUID().toString()

/**
 * 解析当前待编辑或待连接的 [ResourceSource]：优先按 `sourceId` 在 `resourceSources` 中查找，
 * 未找到时回退到旧版单源字段（兼容历史 `app_config`）。
 */
fun AppState.sourcesResolve(type: ResourceSourceType, sourceId: String?): ResourceSource? {
    val cfg = ui.value.config
    if (!sourceId.isNullOrBlank()) {
        cfg.resourceSources.firstOrNull { it.id == sourceId }?.let { return it }
    }
    val matching = cfg.resourceSources.firstOrNull { source ->
        when (type) {
            ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN ->
                source.type == ResourceSourceType.EMBY || source.type == ResourceSourceType.JELLYFIN
            else -> source.type == type
        }
    }
    if (matching != null && sourceId.isNullOrBlank()) return matching

    return when (type) {
        ResourceSourceType.SMB -> if (cfg.smbHost.isNotBlank()) {
            ResourceSource(
                id = sourceId ?: "legacy-smb",
                name = cfg.smbHost,
                type = ResourceSourceType.SMB,
                endpoint = cfg.smbHost,
                port = "445",
                username = cfg.smbUsername,
                password = cfg.smbPassword,
                domain = cfg.smbDomain,
                path = cfg.smbShare.ifBlank { "/" }
            )
        } else null

        ResourceSourceType.WEBDAV -> if (cfg.webdavUrl.isNotBlank()) {
            val parsed = runCatching { URI(WebDavService.normalizeBaseUrl(cfg.webdavUrl)) }.getOrNull()
            ResourceSource(
                id = sourceId ?: "legacy-webdav",
                name = parsed?.host ?: "WebDAV",
                type = ResourceSourceType.WEBDAV,
                endpoint = cfg.webdavUrl,
                protocolScheme = parsed?.scheme?.lowercase()?.takeIf { it == "http" || it == "https" } ?: "https",
                port = parsed?.port?.takeIf { it > 0 }?.toString().orEmpty(),
                username = cfg.webdavUsername,
                password = cfg.webdavPassword,
                path = parsed?.path?.takeIf { it.isNotBlank() } ?: "/"
            )
        } else null

        ResourceSourceType.OPENLIST -> if (cfg.openlistUrl.isNotBlank()) {
            val parsed = runCatching { URI(OpenListConfig.normalizeBaseUrl(cfg.openlistUrl)) }.getOrNull()
            ResourceSource(
                id = sourceId ?: "legacy-openlist",
                name = parsed?.host ?: "OpenList",
                type = ResourceSourceType.OPENLIST,
                endpoint = cfg.openlistUrl,
                protocolScheme = parsed?.scheme?.lowercase()?.takeIf { it == "http" || it == "https" } ?: "http",
                port = parsed?.port?.takeIf { it > 0 }?.toString() ?: "5244",
                username = cfg.openlistUsername,
                password = cfg.openlistPassword,
                path = "/"
            )
        } else null

        ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> if (cfg.embyUrl.isNotBlank()) {
            val parsed = runCatching { URI(EmbyService.normalizeBaseUrl(cfg.embyUrl)) }.getOrNull()
            ResourceSource(
                id = sourceId ?: "legacy-emby",
                name = parsed?.host ?: type.label,
                type = type,
                endpoint = cfg.embyUrl,
                protocolScheme = parsed?.scheme?.lowercase()?.takeIf { it == "http" || it == "https" } ?: "https",
                port = parsed?.port?.takeIf { it > 0 }?.toString().orEmpty(),
                username = cfg.embyUsername,
                password = cfg.embyPassword,
                path = "/"
            )
        } else null

        else -> null
    }
}

/**
 * 拼接标准 WebDAV 完整访问地址（用于 `WebDavConfig` 与旧版 `webdavUrl` 字段同步）。
 */
fun ResourceSource.resolvedWebDavUrl(): String {
    val rawEndpoint = endpoint.trim()
    if (rawEndpoint.isEmpty()) return ""
    if (rawEndpoint.startsWith("http://", ignoreCase = true) ||
        rawEndpoint.startsWith("https://", ignoreCase = true)
    ) {
        val parsed = runCatching { URI(rawEndpoint) }.getOrNull()
        val rawUriPath = parsed?.rawPath.orEmpty()
        val extraPath = path.trim()
        val withPath = if ((rawUriPath.isEmpty() || rawUriPath == "/") && extraPath.isNotEmpty() && extraPath != "/") {
            "${rawEndpoint.trimEnd('/')}/${extraPath.trimStart('/')}"
        } else {
            rawEndpoint
        }
        return WebDavService.normalizeBaseUrl(withPath)
    }
    val scheme = if (protocolScheme.equals("http", ignoreCase = true)) "http" else "https"
    val cleanPort = port.trim().toIntOrNull()
    val isDefaultPort = (scheme == "http" && cleanPort == 80) || (scheme == "https" && cleanPort == 443)
    val portSuffix = if (cleanPort != null && cleanPort > 0 && !isDefaultPort) ":$cleanPort" else ""
    val cleanPath = path.trim().let {
        if (it.isEmpty() || it == "/") "" else "/${it.trim('/')}"
    }
    return "$scheme://${rawEndpoint.trimEnd('/')}$portSuffix$cleanPath"
}

/**
 * 拼接 OpenList 完整服务器地址（省略协议时默认 http，兼容内网 5244 端口）。
 */
fun ResourceSource.resolvedOpenListUrl(): String {
    val raw = endpoint.trim()
    if (raw.isEmpty()) return ""
    if (raw.startsWith("http://", ignoreCase = true) ||
        raw.startsWith("https://", ignoreCase = true)
    ) {
        return OpenListConfig.normalizeBaseUrl(raw)
    }
    val scheme = if (protocolScheme.equals("https", ignoreCase = true)) "https" else "http"
    val cleanPort = port.trim().toIntOrNull()
    val isDefaultPort = (scheme == "http" && cleanPort == 80) || (scheme == "https" && cleanPort == 443)
    val portSuffix = if (cleanPort != null && cleanPort > 0 && !isDefaultPort) ":$cleanPort" else ""
    return "$scheme://${raw.trimEnd('/')}$portSuffix"
}

/**
 * 拼接 Emby / Jellyfin 完整服务器 URL。
 */
fun ResourceSource.resolvedEmbyUrl(): String {
    val raw = endpoint.trim()
    if (raw.isEmpty()) return ""
    if (raw.startsWith("http://", ignoreCase = true) ||
        raw.startsWith("https://", ignoreCase = true)
    ) {
        return EmbyService.normalizeBaseUrl(raw)
    }
    val scheme = if (protocolScheme.equals("http", ignoreCase = true)) "http" else "https"
    val cleanPort = port.trim().toIntOrNull()
    val isDefaultPort = (scheme == "http" && cleanPort == 80) || (scheme == "https" && cleanPort == 443)
    val portSuffix = if (cleanPort != null && cleanPort > 0 && !isDefaultPort) ":$cleanPort" else ""
    return "$scheme://${raw.trimEnd('/')}$portSuffix"
}

/**
 * 保存或更新 [ResourceSource]，同步旧版单源字段并持久化到加密配置库。
 */
suspend fun AppState.sourcesSave(source: ResourceSource) {
    val cfg = configRepository.loadConfig()
    val currentList = cfg.resourceSources.toMutableList()
    val idx = currentList.indexOfFirst { it.id == source.id }
    if (idx >= 0) {
        currentList[idx] = source
    } else {
        currentList += source
    }
    var next = cfg.copy(resourceSources = currentList)
    val isFirstOfType = currentList.firstOrNull { it.type == source.type }?.id == source.id
    if (isFirstOfType) {
        next = when (source.type) {
            ResourceSourceType.SMB -> next.copy(
                smbHost = source.endpoint.trim(),
                smbUsername = source.username.trim(),
                smbPassword = source.password,
                smbDomain = source.domain.trim(),
                smbShare = source.path.trim().trim('/')
            )
            ResourceSourceType.WEBDAV -> next.copy(
                webdavUrl = source.resolvedWebDavUrl(),
                webdavUsername = source.username.trim(),
                webdavPassword = source.password
            )
            ResourceSourceType.OPENLIST -> next.copy(
                openlistUrl = source.resolvedOpenListUrl(),
                openlistUsername = source.username.trim(),
                openlistPassword = source.password
            )
            ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> next.copy(
                embyUrl = source.resolvedEmbyUrl(),
                embyUsername = source.username.trim(),
                embyPassword = source.password
            )
            else -> next
        }
    }
    configSave(next)
    refreshState(config = next)
}

/**
 * 删除指定 [sourceId] 文件源配置，并同步清理匹配的旧版字段（不删除已入库媒体条目）。
 */
suspend fun AppState.sourcesDelete(sourceId: String) {
    val cfg = configRepository.loadConfig()
    val target = cfg.resourceSources.firstOrNull { it.id == sourceId }
    val remaining = cfg.resourceSources.filterNot { it.id == sourceId }
    var next = cfg.copy(resourceSources = remaining)
    if (target != null) {
        when (target.type) {
            ResourceSourceType.SMB -> if (next.smbHost == target.endpoint.trim()) {
                val fallback = remaining.firstOrNull { it.type == ResourceSourceType.SMB }
                next = next.copy(
                    smbHost = fallback?.endpoint.orEmpty(),
                    smbUsername = fallback?.username ?: "guest",
                    smbPassword = fallback?.password.orEmpty(),
                    smbDomain = fallback?.domain.orEmpty(),
                    smbShare = fallback?.path?.trim('/').orEmpty()
                )
            }
            ResourceSourceType.WEBDAV -> if (next.webdavUrl == target.resolvedWebDavUrl()) {
                val fallback = remaining.firstOrNull { it.type == ResourceSourceType.WEBDAV }
                next = next.copy(
                    webdavUrl = fallback?.resolvedWebDavUrl().orEmpty(),
                    webdavUsername = fallback?.username.orEmpty(),
                    webdavPassword = fallback?.password.orEmpty()
                )
            }
            ResourceSourceType.OPENLIST -> if (next.openlistUrl == target.resolvedOpenListUrl()) {
                val fallback = remaining.firstOrNull { it.type == ResourceSourceType.OPENLIST }
                next = next.copy(
                    openlistUrl = fallback?.resolvedOpenListUrl().orEmpty(),
                    openlistUsername = fallback?.username.orEmpty(),
                    openlistPassword = fallback?.password.orEmpty()
                )
            }
            ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> if (next.embyUrl == target.resolvedEmbyUrl()) {
                val fallback = remaining.firstOrNull {
                    it.type == ResourceSourceType.EMBY || it.type == ResourceSourceType.JELLYFIN
                }
                next = next.copy(
                    embyUrl = fallback?.resolvedEmbyUrl().orEmpty(),
                    embyUsername = fallback?.username.orEmpty(),
                    embyPassword = fallback?.password.orEmpty()
                )
            }
            else -> Unit
        }
    }
    configSave(next)
    refreshState(config = next)
}

suspend fun AppState.sourcesReloadConfig() {
    val loaded = withContext(Dispatchers.IO) { configRepository.loadConfig() }
    configApplyInMemory(loaded)
}

fun AppState.sourcesReturnToRoot() {
    shell.go(ShellRootItem.Sources)
}

fun AppState.sourcesGoBack() {
    shell.goBack()
}

fun AppState.sourcesShowToast(message: String) {
    shell.showToast(message)
}

fun sourcesIsLocalEntry(media: Media): Boolean {
    val scope = LibraryConsolidation.sourceScope(media)
    return scope == "local"
}

suspend fun AppState.sourcesIdsWithoutPoster(): List<String> = withContext(Dispatchers.IO) {
    mediaRepository.idsWithoutPoster()
}

suspend fun AppState.sourcesEnrichMetadata(
    mediaIds: List<String>,
    onProgress: ((Int, Int, String) -> Unit)? = null
): LibraryMetadataSyncResult {
    val cfg = ui.value.config
    val service = TmdbMetadataService.configured(
        http = appHttp,
        apiBaseUrl = cfg.tmdbApiBaseUrl,
        imageBaseUrl = cfg.tmdbImageBaseUrl
    )
    val result = withContext(Dispatchers.IO) {
        LibraryMetadataSyncService(
            mediaRepository = mediaRepository,
            episodeRepository = episodeRepository,
            tmdbService = service,
            http = appHttp
        ).enrichByIds(
            mediaIds = mediaIds,
            tmdbApiKey = cfg.tmdbApiKey,
            llmSettings = cfg.effectiveLlmSettings,
            onProgress = onProgress
        )
    }
    refreshState()
    return result
}

suspend fun AppState.sourcesTestConnection(source: ResourceSource): Result<String> = withContext(Dispatchers.IO) {
    runCatching {
        when (source.type) {
            ResourceSourceType.SMB -> {
                val host = source.endpoint.substringBefore(':').trim()
                val port = source.port.toIntOrNull() ?: 445
                require(host.isNotEmpty()) { "SMB 主机地址不能为空" }
                val smbConfig = SmbConfig(
                    host = host,
                    port = port,
                    username = source.username.trim().ifEmpty { "guest" },
                    password = source.password,
                    domain = source.domain.trim(),
                    share = source.path.trim().trim('/')
                )
                val tempSmb = SmbService()
                tempSmb.connect(smbConfig)
                try {
                    val shares = tempSmb.listShares()
                    "连接成功（发现 ${shares.size} 个共享）"
                } finally {
                    runCatching { tempSmb.disconnect() }
                }
            }
            ResourceSourceType.WEBDAV -> {
                val url = source.resolvedWebDavUrl()
                require(url.isNotEmpty()) { "WebDAV 地址不能为空" }
                WebDavService(appHttp).testConnectionOrThrow(
                    WebDavConfig(baseUrl = url, username = source.username.trim(), password = source.password)
                )
                "WebDAV 连接成功"
            }
            ResourceSourceType.OPENLIST -> {
                val url = source.resolvedOpenListUrl()
                require(url.isNotEmpty()) { "OpenList 地址不能为空" }
                OpenListService(appHttp).testConnectionOrThrow(
                    OpenListConfig(baseUrl = url, username = source.username.trim(), password = source.password)
                )
                "OpenList 连接成功"
            }
            ResourceSourceType.EMBY, ResourceSourceType.JELLYFIN -> {
                val url = source.resolvedEmbyUrl()
                require(url.isNotEmpty()) { "服务器地址不能为空" }
                val session = EmbyService(appHttp).authenticate(
                    EmbyConfig(serverUrl = url, username = source.username.trim(), password = source.password)
                )
                "登录成功（用户 ${session.userId.take(8)}…）"
            }
            ResourceSourceType.LOCAL -> {
                val dir = File(source.path)
                if (dir.exists() && dir.isDirectory) "目录可用" else throw IllegalStateException("目录不存在")
            }
            ResourceSourceType.CLOUD -> throw UnsupportedOperationException("云盘暂未开放")
        }
    }
}

suspend fun AppState.sourcesImportSmbFolder(
    config: SmbConfig,
    selectedPaths: List<String>,
    sourceId: String? = null,
    onProgress: ((String) -> Unit)? = null
): NetworkLibraryImportResult {
    val result = withContext(Dispatchers.IO) {
        SmbLibraryImportService(smbService, mediaRepository, episodeRepository)
            .importSelectedPaths(config, selectedPaths, onProgress)
    }
    if (!sourceId.isNullOrBlank()) {
        val current = ui.value.config.resourceSources.firstOrNull { it.id == sourceId }
        if (current != null) {
            val mergedPaths = (current.importedPaths + selectedPaths).distinct()
            sourcesSave(current.copy(importedPaths = mergedPaths))
        }
    }
    refreshState()
    return result
}

suspend fun AppState.sourcesImportWebDavFolder(
    config: WebDavConfig,
    selectedPaths: List<String>,
    sourceId: String? = null,
    onProgress: ((String) -> Unit)? = null
): NetworkLibraryImportResult {
    val result = withContext(Dispatchers.IO) {
        WebDavLibraryImportService(WebDavService(appHttp), mediaRepository, episodeRepository)
            .importSelectedPaths(config, selectedPaths, onProgress)
    }
    if (!sourceId.isNullOrBlank()) {
        val current = ui.value.config.resourceSources.firstOrNull { it.id == sourceId }
        if (current != null) {
            val mergedPaths = (current.importedPaths + selectedPaths).distinct()
            sourcesSave(current.copy(importedPaths = mergedPaths))
        }
    }
    refreshState()
    return result
}

suspend fun AppState.sourcesImportOpenListFolder(
    config: OpenListConfig,
    selectedPaths: List<String>,
    sourceId: String? = null,
    onProgress: ((String) -> Unit)? = null
): NetworkLibraryImportResult {
    val result = withContext(Dispatchers.IO) {
        OpenListLibraryImportService(OpenListService(appHttp), mediaRepository, episodeRepository)
            .importSelectedPaths(config, selectedPaths, onProgress)
    }
    if (!sourceId.isNullOrBlank()) {
        val current = ui.value.config.resourceSources.firstOrNull { it.id == sourceId }
        if (current != null) {
            val mergedPaths = (current.importedPaths + selectedPaths).distinct()
            sourcesSave(current.copy(importedPaths = mergedPaths))
        }
    }
    refreshState()
    return result
}

suspend fun AppState.sourcesImportEmbyLibrary(
    config: EmbyConfig,
    sourceId: String? = null,
    onProgress: ((String) -> Unit)? = null
): EmbyImportResult {
    val result = withContext(Dispatchers.IO) {
        EmbyLibraryImportService(EmbyService(appHttp), mediaRepository, episodeRepository)
            .importLibrary(config, onProgress)
    }
    if (!sourceId.isNullOrBlank()) {
        val current = ui.value.config.resourceSources.firstOrNull { it.id == sourceId }
        if (current != null) {
            val mergedPaths = (current.importedPaths + "/").distinct()
            sourcesSave(current.copy(importedPaths = mergedPaths))
        }
    }
    refreshState()
    return result
}

/**
 * 从 SMB 浏览器直接播放单个视频文件（不强制预先入库）。
 */
fun AppState.sourcesPlaySmbFile(config: SmbConfig, filePath: String) {
    val normalized = "/" + MediaLibraryEntryFactory.PosixPath.normalize(filePath).trimStart('/')
    val segments = MediaLibraryEntryFactory.PosixPath.split(normalized)
    val resolvedShare = config.share.trim().ifEmpty { segments.firstOrNull().orEmpty() }
    val title = MediaLibraryEntryFactory.cleanTitle(
        MediaLibraryEntryFactory.PosixPath.basenameWithoutExtension(normalized)
    ).ifEmpty { MediaLibraryEntryFactory.PosixPath.basename(normalized) }
    val details = """{"source":{"kind":"smb","host":"${escapeJson(config.host)}","path":"${escapeJson(normalized)}","share":"${escapeJson(resolvedShare)}","domain":"${escapeJson(config.domain)}","username":"${escapeJson(config.username)}"}}"""
    val ephemeral = Media(
        id = "smb://${config.host}$normalized",
        title = title,
        type = MediaType.MOVIE,
        path = "smb://${config.host}$normalized",
        fullPath = normalized,
        detailsJson = details
    )
    openPlayer(ephemeral)
}

/**
 * 从 WebDAV 浏览器直接播放单个视频文件（不强制预先入库）。
 */
fun AppState.sourcesPlayWebDavFile(config: WebDavConfig, filePath: String) {
    val cleanBase = config.normalizedBaseUrl
    val relPath = MediaLibraryEntryFactory.PosixPath.normalize(filePath).trimStart('/')
    val title = MediaLibraryEntryFactory.cleanTitle(
        MediaLibraryEntryFactory.PosixPath.basenameWithoutExtension(relPath)
    ).ifEmpty { MediaLibraryEntryFactory.PosixPath.basename(relPath) }
    val mediaId = MediaLibraryEntryFactory.webDavId(cleanBase, relPath)
    val details = """{"source":{"kind":"webdav","base":"${escapeJson(cleanBase)}","path":"/${escapeJson(relPath)}"}}"""
    val ephemeral = Media(
        id = mediaId,
        title = title,
        type = MediaType.MOVIE,
        path = mediaId,
        fullPath = relPath,
        detailsJson = details
    )
    openPlayer(ephemeral)
}

/**
 * 从 OpenList 浏览器直接播放单个视频文件（交由播放解析器实时换取带 sign 的直链与网盘请求头）。
 */
fun AppState.sourcesPlayOpenListFile(config: OpenListConfig, filePath: String) {
    val cleanBase = config.normalizedBaseUrl
    val normalizedPath = OpenListService.normalizeFilePath(filePath)
    val title = MediaLibraryEntryFactory.cleanTitle(
        MediaLibraryEntryFactory.PosixPath.basenameWithoutExtension(normalizedPath)
    ).ifEmpty { MediaLibraryEntryFactory.PosixPath.basename(normalizedPath) }
    val mediaId = MediaLibraryEntryFactory.openListId(cleanBase, normalizedPath)
    val details = """{"source":{"kind":"openlist","base":"${escapeJson(cleanBase)}","path":"${escapeJson(normalizedPath)}"}}"""
    val ephemeral = Media(
        id = mediaId,
        title = title,
        type = MediaType.MOVIE,
        path = mediaId,
        fullPath = normalizedPath,
        detailsJson = details
    )
    openPlayer(ephemeral)
}

private fun escapeJson(raw: String): String = raw
    .replace("\\", "\\\\")
    .replace("\"", "\\\"")

/**
 * 从系统文件选择器返回的 SAF URI 拷贝视频文件到应用 `ImportedMedia` 目录并执行本地扫描。
 */
suspend fun AppState.sourcesImportPickedVideoUris(
    context: Context,
    uris: List<Uri>
): Pair<Int, LibraryScanResult?> {
    if (uris.isEmpty()) return 0 to null
    val importedDir = File(context.filesDir, "ImportedMedia")
    val copiedCount = withContext(Dispatchers.IO) {
        if (!importedDir.exists()) importedDir.mkdirs()
        var count = 0
        for (uri in uris) {
            val displayName = resolveUriDisplayName(context, uri)
                ?: "video_${System.currentTimeMillis()}_$count.mp4"
            val sanitizedName = displayName.replace(Regex("""[\\/:*?"<>|]"""), "_")
            val target = uniqueDestinationFile(importedDir, sanitizedName)
            val input = runCatching { context.contentResolver.openInputStream(uri) }.getOrNull() ?: continue
            input.use { stream ->
                target.outputStream().use { out ->
                    stream.copyTo(out)
                }
            }
            count += 1
        }
        count
    }
    if (copiedCount <= 0) return 0 to null

    val cfg = configRepository.loadConfig()
    val folderPath = importedDir.absolutePath
    val updatedFolders = if (folderPath in cfg.selectedFolders) cfg.selectedFolders else cfg.selectedFolders + folderPath
    val nextConfig = cfg.copy(selectedFolders = updatedFolders)
    configSave(nextConfig)

    val (scanResult, _) = sourcesScanAllLocalFolders()
    return copiedCount to scanResult
}

private fun resolveUriDisplayName(context: Context, uri: Uri): String? {
    runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) return cursor.getString(idx)
            }
        }
    }
    return uri.lastPathSegment?.substringAfterLast('/')
}

private fun uniqueDestinationFile(dir: File, fileName: String): File {
    val candidate = File(dir, fileName)
    if (!candidate.exists()) return candidate
    val dot = fileName.lastIndexOf('.')
    val stem = if (dot > 0) fileName.substring(0, dot) else fileName
    val ext = if (dot > 0) fileName.substring(dot) else ""
    var index = 1
    while (true) {
        val next = File(dir, "${stem}_$index$ext")
        if (!next.exists()) return next
        index += 1
    }
}

/**
 * 扫描全部已添加本地目录：绝不调用 `deleteAll()`，仅精准清理已移除或失效的本地条目（Swift 修复移植）。
 */
suspend fun AppState.sourcesScanAllLocalFolders(): Pair<LibraryScanResult, Int> {
    val cfg = configRepository.loadConfig()
    val folders = cfg.selectedFolders
    val scanResult = withContext(Dispatchers.IO) {
        LibraryScannerService(mediaRepository, episodeRepository, null).scanFolders(folders)
    }
    val pruned = sourcesPruneStaleLocalEntries(
        folders = folders,
        scannedIds = scanResult.importedMediaIds.toSet()
    )
    if (cfg.tmdbApiKey.isNotBlank()) {
        val missingIds = sourcesIdsWithoutPoster()
        if (missingIds.isNotEmpty()) {
            sourcesEnrichMetadata(missingIds)
            return scanResult to pruned
        }
    }
    refreshState()
    return scanResult to pruned
}

/**
 * 移除指定本地目录，同时裁剪已经失效的本地媒体条目并保留 SMB/WebDAV/Emby 记录。
 */
suspend fun AppState.sourcesRemoveLocalFolder(folderPath: String) {
    val cfg = configRepository.loadConfig()
    val nextFolders = cfg.selectedFolders.filterNot { it == folderPath }
    val nextCfg = cfg.copy(selectedFolders = nextFolders)
    configSave(nextCfg)

    if (nextFolders.isEmpty()) {
        withContext(Dispatchers.IO) {
            val allLocal = mediaRepository.fetchAllRaw().filter { sourcesIsLocalEntry(it) }
            for (localMedia in allLocal) {
                if (localMedia.type == MediaType.TV) {
                    episodeRepository.deleteByShowId(localMedia.id)
                }
                mediaRepository.deleteById(localMedia.id)
            }
        }
        refreshState(config = nextCfg)
    } else {
        sourcesScanAllLocalFolders()
    }
}

private suspend fun AppState.sourcesPruneStaleLocalEntries(
    folders: List<String>,
    scannedIds: Set<String>
): Int = withContext(Dispatchers.IO) {
    val existingRoots = folders.mapNotNull { path ->
        val f = File(path)
        if (f.exists() && f.isDirectory) MediaLibraryEntryFactory.PosixPath.normalize(f.absolutePath) else null
    }
    if (existingRoots.isEmpty()) return@withContext 0

    var removed = 0
    val all = mediaRepository.fetchAllRaw()
    for (item in all) {
        if (!sourcesIsLocalEntry(item)) continue
        if (item.id in scannedIds) continue
        val itemPath = MediaLibraryEntryFactory.PosixPath.normalize(item.fullPath ?: item.path)
        val belongsToExistingRoot = existingRoots.any { root ->
            itemPath == root || itemPath.startsWith("$root/")
        }
        if (belongsToExistingRoot || !File(itemPath).exists()) {
            if (item.type == MediaType.TV) {
                val liveEps = episodeRepository.listByShowId(item.id).filter { File(it.fullPath ?: it.path).exists() }
                if (liveEps.isEmpty()) {
                    episodeRepository.deleteByShowId(item.id)
                    mediaRepository.deleteById(item.id)
                    removed += 1
                }
            } else {
                mediaRepository.deleteById(item.id)
                removed += 1
            }
        }
    }
    removed
}

/**
 * 触发全部或缺失海报条目的 TMDB 元数据同步。
 */
suspend fun AppState.sourcesRefreshMetadata(
    forceAll: Boolean,
    onProgress: ((Int, Int, String) -> Unit)? = null
): LibraryMetadataSyncResult {
    val ids = withContext(Dispatchers.IO) {
        if (forceAll) mediaRepository.allIds() else mediaRepository.idsWithoutPoster()
    }
    return sourcesEnrichMetadata(ids, onProgress)
}

fun sourcesDescribeError(error: Throwable): String {
    if (error is CancellationException) throw error
    if (error is LibraryImportError) return error.message ?: "导入失败"
    val raw = error.message?.trim().orEmpty()
    return raw.ifEmpty { error::class.simpleName ?: "操作失败" }
}

// ───────────────────────────── 浏览器局部状态模型 ─────────────────────────────

@Stable
class SourcesSmbBrowserModel {
    var host by mutableStateOf("")
    var port by mutableStateOf("445")
    var username by mutableStateOf("guest")
    var password by mutableStateOf("")
    var domain by mutableStateOf("")
    var manualShare by mutableStateOf("")

    var connected by mutableStateOf(false)
    var connecting by mutableStateOf(false)
    var loading by mutableStateOf(false)
    var importing by mutableStateOf(false)
    var importProgress by mutableStateOf("")
    var errorMessage by mutableStateOf<String?>(null)

    var pathStack by mutableStateOf<List<String>>(emptyList())
    var entries by mutableStateOf<List<SmbFileEntry>>(emptyList())
    var selectedPaths by mutableStateOf<Set<String>>(emptySet())

    val currentPath: String
        get() = pathStack.lastOrNull() ?: "/"

    fun toSmbConfig(): SmbConfig = SmbConfig(
        host = host.trim(),
        port = port.trim().toIntOrNull() ?: 445,
        username = username.trim().ifEmpty { "guest" },
        password = password,
        domain = domain.trim(),
        share = manualShare.trim().trim('/')
    )
}

@Stable
class SourcesWebDavBrowserModel {
    var baseUrl by mutableStateOf("")
    var username by mutableStateOf("")
    var password by mutableStateOf("")

    var connected by mutableStateOf(false)
    var connecting by mutableStateOf(false)
    var loading by mutableStateOf(false)
    var importing by mutableStateOf(false)
    var importProgress by mutableStateOf("")
    var errorMessage by mutableStateOf<String?>(null)

    var currentPath by mutableStateOf("/")
    var pathHistory by mutableStateOf<List<String>>(listOf("/"))
    var entries by mutableStateOf<List<WebDavEntry>>(emptyList())
    var selectedPaths by mutableStateOf<Set<String>>(emptySet())

    fun toWebDavConfig(): WebDavConfig = WebDavConfig(
        baseUrl = WebDavService.normalizeBaseUrl(baseUrl),
        username = username.trim(),
        password = password
    )
}

@Stable
class SourcesOpenListBrowserModel {
    var baseUrl by mutableStateOf("")
    var username by mutableStateOf("")
    var password by mutableStateOf("")

    var connected by mutableStateOf(false)
    var connecting by mutableStateOf(false)
    var loading by mutableStateOf(false)
    var importing by mutableStateOf(false)
    var importProgress by mutableStateOf("")
    var errorMessage by mutableStateOf<String?>(null)

    var currentPath by mutableStateOf("/")
    var pathHistory by mutableStateOf<List<String>>(listOf("/"))
    var entries by mutableStateOf<List<OpenListEntry>>(emptyList())
    var selectedPaths by mutableStateOf<Set<String>>(emptySet())

    fun toOpenListConfig(): OpenListConfig = OpenListConfig(
        baseUrl = OpenListConfig.normalizeBaseUrl(baseUrl),
        username = username.trim(),
        password = password
    )
}

@Stable
class SourcesEmbyBrowserModel {
    var serverUrl by mutableStateOf("")
    var username by mutableStateOf("")
    var password by mutableStateOf("")

    var busy by mutableStateOf(false)
    var statusText by mutableStateOf<String?>(null)
    var errorMessage by mutableStateOf<String?>(null)
    var lastSummary by mutableStateOf<String?>(null)

    fun toEmbyConfig(): EmbyConfig = EmbyConfig(
        serverUrl = EmbyService.normalizeBaseUrl(serverUrl),
        username = username.trim(),
        password = password
    )
}
