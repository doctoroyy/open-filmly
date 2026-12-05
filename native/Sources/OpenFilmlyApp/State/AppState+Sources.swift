import Foundation
import OpenFilmlyCore
import SwiftUI

/// AppState 拓展：资源库（本地目录 / SMB / WebDAV / Emby）的配置读写、导入入库、
/// 元数据补全与浏览器内直接播放。对应 Flutter `configProvider`、`smb_providers.dart`
/// 以及各资源页里的 `_saveSource` / `_importFolders` 流程。
@MainActor
public extension AppState {
    // MARK: - 资源源配置

    /// 对齐 Flutter `ResourceSource.newId`：`<type>-<microsecondsSinceEpoch>`。
    nonisolated static func sourcesNewId(_ type: ResourceSourceType) -> String {
        "\(type.rawValue)-\(Int64(Date().timeIntervalSince1970 * 1_000_000))"
    }

    /// 对齐各浏览器页的 `_sourceFromConfig`：先按 id 精确查找，找不到则回退到该类型的第一个资源源。
    func sourcesResolve(sourceId: String?, fallbackTypes: Set<ResourceSourceType>) -> ResourceSource? {
        if let sourceId, let hit = config.resourceSources.first(where: { $0.id == sourceId }) {
            return hit
        }
        return config.resourceSources.first { fallbackTypes.contains($0.type) }
    }

    /// 按 id 写入或追加一个资源源，并允许同时修改旧版连接字段（播放解析仍在读它们）。
    func sourcesSave(_ source: ResourceSource, legacy: (inout AppConfig) -> Void = { _ in }) async {
        var next = config
        if let index = next.resourceSources.firstIndex(where: { $0.id == source.id }) {
            next.resourceSources[index] = source
        } else {
            next.resourceSources.append(source)
        }
        legacy(&next)
        await saveConfig(next)
    }

    /// 删除一个已保存的资源源（只移除连接信息，不动远端文件与已入库条目）。
    func sourcesDelete(id: String) async {
        var next = config
        next.resourceSources.removeAll { $0.id == id }
        await saveConfig(next)
    }

    /// 等价 Flutter `ref.invalidate(configProvider)`：从数据库重新读取配置。
    func sourcesReloadConfig() async {
        guard let configRepo, let fresh = try? await configRepo.loadAppConfig() else { return }
        config = fresh
        themePreference = FilmlyThemePreference.fromStorage(fresh.themeMode)
    }

    /// 保存完成后回到资源库根页（等价 Flutter `context.go('/sources')`）。
    func sourcesReturnToRoot() {
        func isSourcesFlow(_ destination: AppDestination) -> Bool {
            switch destination {
            case .addResourceSource, .editResourceSource, .smbBrowser, .webDavBrowser, .openListBrowser, .embyBrowser, .localFolders:
                return true
            default:
                return false
            }
        }
        // 从别的 Tab 进入添加流程时，把那边残留的流程页一并出栈。
        while let last = homeNavPath.last, isSourcesFlow(last) { homeNavPath.removeLast() }
        while let last = searchNavPath.last, isSourcesFlow(last) { searchNavPath.removeLast() }
        while let last = meNavPath.last, isSourcesFlow(last) { meNavPath.removeLast() }
        shellGo(.sources)
    }

    /// 等价 Flutter `context.canPop() ? context.pop() : context.go('/sources')`。
    func sourcesGoBack() {
        if shellCanPop {
            shellGoBack()
        } else {
            shellGo(.sources)
        }
    }

    // MARK: - 元数据补全

    /// 当前是否可用 AI（已解锁且已配置模型），对应 Flutter `aiAccessProvider == AiAccess.ready`。
    private var sourcesReadyLlmClient: LlmClient? {
        guard entitlementStore.isEntitled else { return nil }
        return try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings)
    }

    private var sourcesTmdbApiKey: String {
        config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 打开本地离线元数据库（优先使用配置路径，否则回落到应用数据目录 `offline_catalog.db`）。
    nonisolated static func sourcesOpenOfflineCatalog(for cfg: AppConfig) -> OfflineMetadataCatalog? {
        let customPath = cfg.offlineCatalogPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPath: String
        if !customPath.isEmpty {
            targetPath = customPath
        } else {
            let fm = FileManager.default
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
            let dir = base.appendingPathComponent("OpenFilmlyNative", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            targetPath = dir.appendingPathComponent("offline_catalog.db").path
        }
        return try? OfflineMetadataCatalog(path: targetPath)
    }

    /// 为指定条目补全元数据（优先本地离线目录 → 免 Key 免费公开源 → TMDB）；列表为空时返回 nil。
    ///
    /// 这里都是用户显式发起的操作（导入 / 重扫目录后补全、「重新匹配元数据」），所以无视之前的
    ///「匹配失败」记忆逐个重试；结果照常写回记忆，供启动扫描与首页刷新按退避间隔跳过。
    func sourcesEnrichMetadata(mediaIds: [String]) async throws -> LibraryMetadataSyncResult? {
        let apiKey = sourcesTmdbApiKey
        guard !mediaIds.isEmpty, let mediaRepo, let appDatabase else { return nil }
        let llmClient = sourcesReadyLlmClient
        let service = LibraryMetadataSyncService(
            mediaRepository: mediaRepo,
            episodeRepository: episodeRepo,
            tmdb: TmdbMetadataService(
                baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
                imageBaseUrl: config.tmdbImageBaseUrl
            ),
            offlineCatalog: Self.sourcesOpenOfflineCatalog(for: config),
            freeFallbackProvider: FreePublicMetadataProvider()
        )
        return try await service.enrich(
            mediaIds: mediaIds,
            apiKey: apiKey,
            llmClient: llmClient,
            aiEntitled: llmClient != nil,
            options: MetadataEnrichOptions(
                memory: MetadataMatchMemory(appDatabase: appDatabase),
                retryPolicy: .force,
                mutationLock: libraryMutationLock
            )
        )
    }

    /// 等价 Flutter `invalidateLibraryViews(ref)`：刷新首页货架、计数等所有媒体库快照。
    func sourcesInvalidateLibraryViews() async {
        try? await reloadAllData()
    }

    // MARK: - 导入入库

    /// 把当前 SMB 会话下的一个目录递归导入媒体库。
    func sourcesImportSmbFolder(_ path: String) async throws -> NetworkLibraryImportResult {
        guard let mediaRepo else { throw LibraryImportError.smbNotConnected }
        return try await SmbLibraryImportService(
            smb: smbService,
            mediaRepository: mediaRepo,
            episodeRepository: episodeRepo
        ).importFolder(path)
    }

    /// 把一个 WebDAV 目录递归导入媒体库。
    func sourcesImportWebDavFolder(_ path: String, service: WebDavService) async throws -> NetworkLibraryImportResult {
        guard let mediaRepo else { throw LibraryImportError.webDavNotConnected }
        return try await WebDavLibraryImportService(
            dav: service,
            mediaRepository: mediaRepo,
            episodeRepository: episodeRepo
        ).importFolder(path)
    }

    /// 把一个 OpenList 目录递归导入媒体库。
    func sourcesImportOpenListFolder(_ path: String, service: OpenListService) async throws -> NetworkLibraryImportResult {
        guard let mediaRepo else { throw LibraryImportError.openListNotConnected }
        return try await OpenListLibraryImportService(
            openList: service,
            mediaRepository: mediaRepo,
            episodeRepository: episodeRepo
        ).importFolder(path)
    }

    /// 导入 Emby / Jellyfin 媒体库的全部电影与剧集。
    func sourcesImportEmbyLibrary(session: EmbySession, baseUrl: String) async throws -> EmbyImportResult {
        guard let mediaRepo else { throw LibraryImportError.embyNotConnected }
        return try await EmbyLibraryImportService(
            emby: embyService,
            mediaRepository: mediaRepo,
            episodeRepository: episodeRepo
        ).importLibrary(session: session, baseUrl: baseUrl)
    }

    /// 没有海报的条目 id（Emby 导入后只补全这部分，避免多余的 TMDB 请求）。
    func sourcesIdsWithoutPoster() async -> [String] {
        (try? await mediaRepo?.idsWithoutPoster()) ?? []
    }

    // MARK: - 浏览器内直接播放

    /// 在 SMB 浏览器里点击视频文件：构造一条不入库的临时条目，由播放解析器经本地代理取流，
    /// 并自动挂载同目录下的外挂字幕。
    func sourcesPlaySmbFile(_ entry: SmbFileEntry, config smb: SmbConfig) {
        let path = entry.path.hasPrefix("/") ? entry.path : "/\(entry.path)"
        let uri = "smb://\(smb.host)\(path)"
        let details: [String: Any] = [
            "source": [
                "kind": "smb",
                "host": smb.host,
                "path": entry.path,
                "share": entry.share,
                "domain": smb.domain,
                "username": smb.username,
            ],
        ]
        openPlayer(
            media: Media(
                id: uri,
                title: entry.name,
                type: .movie,
                path: uri,
                fullPath: entry.path,
                detailsJson: Self.sourcesEncodeJson(details)
            )
        )
    }

    /// 在 WebDAV 浏览器里点击视频文件：构造一条不入库的临时条目，字段与入库的电影条目一致，
    /// 由播放解析器拼出已编码的 HTTP(S) 地址、附带 Basic 认证头并挂载同目录外挂字幕。
    func sourcesPlayWebDavFile(_ entry: WebDavEntry, baseUrl: String) {
        let details: [String: Any] = [
            "source": ["kind": "webdav", "base": baseUrl, "path": entry.path],
        ]
        let id = MediaLibraryEntryFactory.webDavId(baseUrl: baseUrl, relativePath: entry.path)
        openPlayer(
            media: Media(
                id: id,
                title: entry.name,
                type: .movie,
                path: id,
                fullPath: entry.path,
                detailsJson: Self.sourcesEncodeJson(details)
            )
        )
    }

    /// 在 OpenList 浏览器里点击视频文件：构造临时条目交由播放解析器实时换取带 sign 的直链与请求头。
    func sourcesPlayOpenListFile(_ entry: OpenListEntry, baseUrl: String) {
        let details: [String: Any] = [
            "source": ["kind": "openlist", "base": baseUrl, "path": entry.path],
        ]
        let id = MediaLibraryEntryFactory.openListId(baseUrl: baseUrl, relativePath: entry.path)
        openPlayer(
            media: Media(
                id: id,
                title: entry.name,
                type: .movie,
                path: id,
                fullPath: entry.path,
                detailsJson: Self.sourcesEncodeJson(details)
            )
        )
    }

    private nonisolated static func sourcesEncodeJson(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    // MARK: - 本地目录

    /// macOS：把用户在 NSOpenPanel 里选中的文件夹加入扫描列表，并持久化 security-scoped 书签。
    /// 返回要显示的 Snackbar 文案。
    func sourcesAddLocalFolder(_ url: URL) async -> String {
        let path = url.path
        if config.selectedFolders.contains(path) {
            // 列表里已有、但还没有书签的目录（例如从旧版配置迁移来的）：借这次选择补上访问授权。
            if SourcesFolderBookmarks.shared.hasBookmark(path: path) {
                return "该目录已添加"
            }
            SourcesFolderBookmarks.shared.remember(url)
            return "已重新授权：\(path)"
        }
        SourcesFolderBookmarks.shared.remember(url)
        var next = config
        next.selectedFolders.append(path)
        await saveConfig(next)
        return "已添加：\(path)"
    }

    /// 从扫描列表里移除一个文件夹（不删除已入库条目，与 Flutter 一致）。
    func sourcesRemoveLocalFolder(_ folder: String) async {
        var next = config
        next.selectedFolders.removeAll { $0 == folder }
        await saveConfig(next)
        SourcesFolderBookmarks.shared.forget(path: folder)
    }

    /// 启动时恢复本地文件夹的访问权限：
    /// - macOS：解析并激活已保存的 security-scoped 书签（沙盒下重启后才能继续扫描 / 播放）；
    /// - iOS：应用容器路径会在升级后变化，把指向旧容器的「ImportedMedia」目录改写到当前容器。
    func sourcesRestoreLocalFolderAccess() async {
        #if os(macOS)
        SourcesFolderBookmarks.shared.restore(paths: config.selectedFolders)
        #else
        let current = Self.sourcesImportedMediaDirectory().path
        let suffix = "/Documents/ImportedMedia"
        var changed = false
        var folders: [String] = []
        for folder in config.selectedFolders {
            let mapped = (folder.hasSuffix(suffix) && folder != current) ? current : folder
            if mapped != folder { changed = true }
            if !folders.contains(mapped) { folders.append(mapped) }
        }
        if changed {
            var next = config
            next.selectedFolders = folders
            await saveConfig(next)
        }
        #endif
    }

    /// iOS 导入的视频统一复制到 `Documents/ImportedMedia`。
    nonisolated static func sourcesImportedMediaDirectory() -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return documents.appendingPathComponent("ImportedMedia", isDirectory: true)
    }

    /// iOS：把系统文件选择器选中的视频复制进应用目录、登记目录并扫描入库。返回 Snackbar 文案。
    func sourcesImportPickedVideos(_ urls: [URL]) async -> String {
        guard !urls.isEmpty else { return "" }
        do {
            let importDir = Self.sourcesImportedMediaDirectory()
            let imported = try await Task.detached(priority: .userInitiated) { () -> Int in
                let fm = FileManager.default
                try fm.createDirectory(at: importDir, withIntermediateDirectories: true)
                var count = 0
                for url in urls {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let target = importDir.appendingPathComponent(url.lastPathComponent)
                    if fm.fileExists(atPath: target.path) {
                        try fm.removeItem(at: target)
                    }
                    try fm.copyItem(at: url, to: target)
                    count += 1
                }
                return count
            }.value

            guard let mediaRepo else { return "" }
            if !config.selectedFolders.contains(importDir.path) {
                var next = config
                next.selectedFolders.append(importDir.path)
                await saveConfig(next)
            }

            let scanner = LibraryScannerService(mediaRepository: mediaRepo, episodeRepository: episodeRepo)
            let result = try await scanner.scanFolders([importDir.path])
            await sourcesInvalidateLibraryViews()
            return "已导入 \(imported) 个文件，识别 \(result.importedItems) 项"
        } catch {
            return "导入本地视频失败：\(sourcesDescribe(error))"
        }
    }

    /// 「扫描全部」：重新扫描所有已添加的文件夹、清掉已不存在的本地条目，并补全元数据。
    /// 返回 Snackbar 文案。
    ///
    /// Flutter 版在扫描前直接 `deleteAll()` 清空整个媒体库，会连带删掉 SMB / WebDAV / Emby
    /// 导入的条目以及收藏与已匹配的元数据。这里改为扫描后只清理「本地来源且本次没扫到」的条目，
    /// 同样能去掉失效记录，但不误伤网络来源，也保留仍然存在的条目的收藏与元数据。
    func sourcesScanAllLocalFolders() async -> String {
        let folders = config.selectedFolders
        guard !folders.isEmpty else { return "请先添加至少一个文件夹" }
        guard let mediaRepo else { return "扫描失败：媒体库尚未就绪" }

        do {
            let scanner = LibraryScannerService(mediaRepository: mediaRepo, episodeRepository: episodeRepo)
            let result = try await scanner.scanFolders(folders)
            try await sourcesPruneStaleLocalEntries(after: result)

            var metaMsg = ""
            if let meta = try await sourcesEnrichMetadata(mediaIds: result.mediaIds) {
                metaMsg = "，元数据 \(meta.updatedItems) 项已更新"
            }

            await sourcesInvalidateLibraryViews()
            var missingMsg = ""
            if result.missingFolders > 0 {
                #if os(macOS)
                missingMsg = "；\(result.missingFolders) 个文件夹无法访问，请重新添加以授权"
                #else
                missingMsg = "；\(result.missingFolders) 个文件夹无法访问"
                #endif
            }
            return "扫描完成：发现 \(result.scannedFiles) 个文件，"
                + "导入 \(result.importedItems) 项"
                + "（电影 \(result.movieCount) / 剧集 \(result.tvCount)）"
                + metaMsg
                + missingMsg
        } catch {
            return "扫描失败：\(sourcesDescribe(error))"
        }
    }

    /// 清理本地来源里本次扫描没有再出现的条目与分集。暂时不可访问的根目录下的条目保留不动
    ///（例如外接硬盘没插、沙盒书签失效），避免一次扫描把整库清空。
    private func sourcesPruneStaleLocalEntries(after result: LibraryScanResult) async throws {
        guard let mediaRepo else { return }
        let scannedIds = Set(result.mediaIds)
        let scannedEpisodeIds = Set(result.episodeIds)
        let missingPrefixes = result.missingRoots.map { $0.hasSuffix("/") ? $0 : $0 + "/" }

        func isUnderMissingRoot(_ path: String?) -> Bool {
            guard let path, !path.isEmpty else { return false }
            return missingPrefixes.contains { path.hasPrefix($0) }
        }

        for media in try await mediaRepo.fetchAllMedia() {
            guard Self.sourcesIsLocalEntry(media) else { continue }

            if scannedIds.contains(media.id) {
                // 仍然存在的剧集：去掉文件已经不在了的分集。
                guard media.type == .tv, let episodeRepo else { continue }
                for episode in try await episodeRepo.fetchEpisodes(showId: media.id)
                where !scannedEpisodeIds.contains(episode.id) && !isUnderMissingRoot(episode.fullPath ?? episode.path) {
                    try await episodeRepo.deleteEpisode(id: episode.id)
                }
                continue
            }

            if isUnderMissingRoot(media.fullPath) || isUnderMissingRoot(media.path) { continue }
            try await episodeRepo?.deleteEpisodes(showId: media.id)
            try await mediaRepo.deleteMedia(id: media.id)
        }
    }

    /// 没有 `detailsJson["source"]`、路径也不是网络地址的条目视为本地来源。
    private nonisolated static func sourcesIsLocalEntry(_ media: Media) -> Bool {
        if let raw = media.detailsJson, !raw.isEmpty,
           let data = raw.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["source"] is [String: Any] {
            return false
        }
        let path = media.path.lowercased()
        for prefix in ["smb://", "webdav", "openlist", "emby", "http://", "https://", "tv:smb:", "tv:webdav:", "tv:openlist:"]
        where path.hasPrefix(prefix) {
            return false
        }
        return true
    }

    /// 「重新匹配元数据」：强制刷新全部条目（或只补缺海报的条目）的元数据（支持免费离线目录与免 Key 公开源）。返回 Snackbar 文案。
    func sourcesRefreshMetadata(forceAll: Bool) async -> String {
        guard let mediaRepo else { return "元数据刷新失败：媒体库尚未就绪" }
        do {
            let ids = forceAll ? try await mediaRepo.allIds() : try await mediaRepo.idsWithoutPoster()
            if ids.isEmpty {
                return forceAll ? "媒体库为空" : "所有媒体都已有元数据"
            }
            // 后台如果正在自动匹配，让位给这次显式的全量重试，避免同一批条目被请求两遍。
            cancelLibraryEnrichment()
            guard let result = try await sourcesEnrichMetadata(mediaIds: ids) else {
                return "元数据刷新失败：媒体库尚未就绪"
            }
            await sourcesInvalidateLibraryViews()
            if let reason = result.abortReason {
                return "元数据刷新中断：\(reason)（已更新 \(result.updatedItems) 项）"
            }
            return "元数据刷新完成：更新 \(result.updatedItems) 项，失败 \(result.failedItems) 项"
        } catch {
            return "元数据刷新失败：\(sourcesDescribe(error))"
        }
    }

    // MARK: - 错误文案

    /// 把底层错误转成拼进「连接失败：…」之类前缀后依然通顺的短句。
    nonisolated func sourcesDescribe(_ error: Error) -> String {
        if let smb = error as? SmbServiceError {
            switch smb {
            case .connectionFailed(let message): return message
            case .authenticationFailed: return "认证失败，请检查用户名或密码"
            case .notConnected: return "尚未连接到服务器"
            case .fileNotFound(let path): return "找不到路径 \(path)"
            }
        }
        if let http = error as? HTTPClientError {
            switch http {
            case .httpStatus(let code, _):
                if code == 401 || code == 403 { return "认证失败（HTTP \(code)），请检查用户名或密码" }
                return "服务器返回 HTTP \(code)"
            default:
                break
            }
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return text.isEmpty ? String(describing: error) : text
    }
}

// MARK: - macOS security-scoped 书签

/// 本地文件夹的 security-scoped 书签存取。
///
/// 沙盒（Release 构建）下，NSOpenPanel 授予的目录访问权限只在本次运行有效；
/// 把书签存进 UserDefaults 并在启动时解析 + `startAccessingSecurityScopedResource()`，
/// 重启后才能继续扫描和播放这些目录里的文件。访问权限在应用生命周期内一直保持。
@MainActor
final class SourcesFolderBookmarks {
    static let shared = SourcesFolderBookmarks()

    private let defaultsKey = "sources.localFolderBookmarks.v1"
    private var active: [String: URL] = [:]

    private init() {}

    private func load() -> [String: Data] {
        (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Data]) ?? [:]
    }

    private func store(_ bookmarks: [String: Data]) {
        UserDefaults.standard.set(bookmarks, forKey: defaultsKey)
    }

    func hasBookmark(path: String) -> Bool {
        #if os(macOS)
        return active[path] != nil || load()[path] != nil
        #else
        return true
        #endif
    }

    /// 为刚刚由用户选中的目录创建并保存书签。
    func remember(_ url: URL) {
        #if os(macOS)
        let data = (try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        guard let data else { return }
        var bookmarks = load()
        bookmarks[url.path] = data
        store(bookmarks)
        // NSOpenPanel 返回的 URL 在本次运行内已自带访问权限，这里只登记，不重复 start。
        active[url.path] = url
        #endif
    }

    func forget(path: String) {
        #if os(macOS)
        if let url = active.removeValue(forKey: path) {
            url.stopAccessingSecurityScopedResource()
        }
        var bookmarks = load()
        if bookmarks.removeValue(forKey: path) != nil {
            store(bookmarks)
        }
        #endif
    }

    /// 解析并激活 [paths] 对应的书签；过期的书签顺手刷新。
    func restore(paths: [String]) {
        #if os(macOS)
        var bookmarks = load()
        var dirty = false
        for path in paths where active[path] == nil {
            guard let data = bookmarks[path] else { continue }
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) else { continue }
            guard url.startAccessingSecurityScopedResource() else { continue }
            active[path] = url
            if stale, let fresh = try? url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                bookmarks[path] = fresh
                dirty = true
            }
        }
        if dirty { store(bookmarks) }
        #endif
    }
}
