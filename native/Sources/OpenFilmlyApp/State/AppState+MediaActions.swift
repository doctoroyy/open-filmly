import Foundation
import OpenFilmlyCore

/// AppState 拓展：资源浏览、目录导入、TMDB 匹配/演职员与断点查询。
@MainActor
public extension AppState {
    /// 按分类货架过滤媒体库条目。
    func mediaForShelf(_ shelf: LibraryShelf) -> [Media] {
        allMedia.filter { LibraryShelfClassifier.classify($0) == shelf }
    }

    /// 根据 [ResourceSource] 或全局 SMB 默认连接构造 [SmbConfig]。
    func smbConfig(for source: ResourceSource? = nil) -> SmbConfig? {
        if let source {
            let cleanHost = source.endpoint
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^smb://"#, with: "", options: [.regularExpression, .caseInsensitive])
            guard !cleanHost.isEmpty else { return nil }
            let cleanShare = source.path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            return SmbConfig(
                host: cleanHost,
                port: UInt16(source.port) ?? 445,
                username: source.username.isEmpty ? (config.smbUsername.isEmpty ? "guest" : config.smbUsername) : source.username,
                password: source.password.isEmpty ? config.smbPassword : source.password,
                domain: source.domain.isEmpty ? config.smbDomain : source.domain,
                share: cleanShare.isEmpty ? config.smbShare : cleanShare
            )
        }
        guard !config.smbHost.isEmpty else { return nil }
        return SmbConfig(
            host: config.smbHost,
            username: config.smbUsername.isEmpty ? "guest" : config.smbUsername,
            password: config.smbPassword,
            domain: config.smbDomain,
            share: config.smbShare
        )
    }

    /// 连接 SMB 共享并列出顶层共享目录。
    func connectAndListSmbShares(source: ResourceSource) async throws -> [SmbFileEntry] {
        guard let cfg = smbConfig(for: source) else {
            throw SmbServiceError.connectionFailed("SMB 主机地址为空")
        }
        try await smbService.connect(cfg)
        return try await smbService.listShares()
    }

    /// 列出指定 SMB 目录子项（若尚未连接到该主机则自动连接）。
    func listSmbDirectory(source: ResourceSource, path: String) async throws -> [SmbFileEntry] {
        guard let cfg = smbConfig(for: source) else {
            throw SmbServiceError.connectionFailed("SMB 主机地址为空")
        }
        let currentCfg = await smbService.config
        if !(await smbService.isConnected) || currentCfg?.host != cfg.host || currentCfg?.username != cfg.username {
            try await smbService.connect(cfg)
        }
        let clean = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty || clean == "/" {
            return try await smbService.listShares()
        }
        return try await smbService.listDirectory(path: clean)
    }

    /// 递归扫描 SMB 指定目录并将可播放视频写入本地媒体库，返回入库的视频文件数。
    /// 入库规则与 Flutter `SmbLibraryImportService` 一致（实现见 Core 的 `LibraryImportServices.swift`）。
    func importSmbDirectory(source: ResourceSource, path: String) async -> Int {
        guard let cfg = smbConfig(for: source) else { return 0 }
        isBusy = true
        defer { isBusy = false }

        do {
            // 入库路径一律写成 `/共享名/子路径`，连接时不设默认共享。
            let (shareName, subpath) = SmbService.splitShareAndSubpath(path, defaultShare: cfg.share)
            let rootPath = subpath.isEmpty ? "/\(shareName)" : "/\(shareName)/\(subpath)"
            try await smbService.connect(
                SmbConfig(host: cfg.host, port: cfg.port, username: cfg.username, password: cfg.password, domain: cfg.domain)
            )
            let result = try await sourcesImportSmbFolder(rootPath)
            if let configRepo {
                let sourceId = source.id
                _ = try? await configRepo.updateAppConfig { appCfg in
                    if let idx = appCfg.resourceSources.firstIndex(where: { $0.id == sourceId }),
                       !appCfg.resourceSources[idx].importedPaths.contains(rootPath) {
                        appCfg.resourceSources[idx].importedPaths.append(rootPath)
                    }
                }
            }
            _ = try await sourcesEnrichMetadata(mediaIds: result.mediaIds)
            try await reloadAllData()
            statusBanner = "已导入 \(result.importedItems) 个媒体（电影 \(result.movieCount) / 剧集 \(result.tvCount)）"
            return result.importedItems
        } catch {
            statusBanner = "导入失败：\(sourcesDescribe(error))"
            return 0
        }
    }

    /// 列出 WebDAV 指定路径内容。
    func listWebDavDirectory(source: ResourceSource, path: String) async throws -> [WebDavEntry] {
        let baseUrl = source.displayEndpoint
        let davCfg = WebDavConfig(baseUrl: baseUrl, username: source.username, password: source.password)
        let service = WebDavService(config: davCfg)
        // `listDir` 返回相对根地址的路径，可直接用于继续浏览 / 入库（`listDirectory` 返回的是服务器绝对路径）。
        return try await service.listDir(path)
    }

    /// 拉取 Emby / Jellyfin 影片目录。
    func listEmbyItems(source: ResourceSource) async throws -> [EmbyMediaItem] {
        let embyCfg = EmbyConfig(baseUrl: source.displayEndpoint, username: source.username, password: source.password)
        let session = try await embyService.authenticate(embyCfg)
        return try await embyService.fetchItems(session: session, limit: 120)
    }

    /// 移除指定资源来源配置项。
    func removeResourceSource(id: String) async {
        var next = config
        next.resourceSources.removeAll { $0.id == id }
        await saveConfig(next)
    }

    /// 移除本地文件夹挂载路径。
    func removeLocalFolder(_ path: String) async {
        var next = config
        next.selectedFolders.removeAll { $0 == path }
        for idx in next.resourceSources.indices where next.resourceSources[idx].type == .local {
            next.resourceSources[idx].importedPaths.removeAll { $0 == path }
        }
        await saveConfig(next)
    }

    /// 搜索 TMDB 候选条目，供详情页「重新匹配」面板使用。
    func searchTmdbCandidates(query: String, type: MediaType, year: String? = nil) async throws -> [TmdbSearchResult] {
        let apiKey = config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw TmdbCreditsFetchException("请先在设置页配置 TMDB API Key", kind: .missingApiKey)
        }
        let service = TmdbMetadataService(
            baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        return try await service.search(query: query, type: type, year: year, apiKey: apiKey)
    }

    /// 使用用户选定的 TMDB 候选条目回填元数据，并严格保留原始 `detailsJson["source"]` 播放源信息。
    func applyTmdbMatch(media: Media, candidate: TmdbSearchResult) async -> Media? {
        guard let mediaRepo else { return nil }
        let apiKey = config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return nil }
        let service = TmdbMetadataService(
            baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        do {
            let payload = try await service.fetchDetails(tmdbId: candidate.id, type: candidate.type, apiKey: apiKey)
            let mergedDetails = mergeExistingSource(from: media.detailsJson, into: payload.detailsJson)
            let updated = Media.fromStored(
                id: media.id,
                title: payload.title,
                year: payload.year.isEmpty ? media.year : payload.year,
                type: payload.type.rawValue,
                path: media.path,
                fullPath: media.fullPath,
                posterPath: payload.posterPath ?? media.posterPath,
                rating: payload.rating ?? media.rating,
                details: mergedDetails,
                fileHash: media.fileHash,
                dateAdded: media.dateAdded,
                lastUpdated: FilmlyDateCoding.libraryString(from: Date()),
                isFavorite: media.isFavorite
            )
            try await mediaRepo.upsertMedia(updated)
            try await reloadAllData()
            statusBanner = "已更新元数据：\(updated.title)"
            return updated
        } catch {
            statusBanner = "重新匹配失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 获取影片或剧集的主要演职员名单。
    func fetchMediaCredits(for media: Media) async -> [TmdbCastMember] {
        guard let tmdbId = media.tmdbId else { return [] }
        let apiKey = config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return [] }
        let service = TmdbMetadataService(
            baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        return (try? await service.fetchCredits(tmdbId: tmdbId, type: media.type, apiKey: apiKey)) ?? []
    }

    /// 查询单个作品或分集的当前播放进度记录。
    func fetchProgress(for mediaId: String) async -> PlaybackProgress? {
        guard let progressRepo else { return nil }
        return try? await progressRepo.getProgress(mediaId: mediaId)
    }

    /// 在文件浏览器中点击未入库视频文件时即时构造 SMB 播放条目并起播。
    func playRawSmbFile(source: ResourceSource, entry: SmbFileEntry) {
        guard let cfg = smbConfig(for: source) else { return }
        sourcesPlaySmbFile(entry, config: cfg)
    }

    private func mergeSourceIntoDetailsJson(_ existingJson: String?, sourceDict: [String: Any]) -> String {
        var root: [String: Any] = [:]
        if let existingJson, let data = existingJson.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }
        root["source"] = sourceDict
        guard let out = try? JSONSerialization.data(withJSONObject: root),
              let text = String(data: out, encoding: .utf8) else {
            return existingJson ?? "{}"
        }
        return text
    }

    private func mergeExistingSource(from oldJson: String?, into newJson: String) -> String {
        guard let oldJson,
              let oldData = oldJson.data(using: .utf8),
              let oldObj = try? JSONSerialization.jsonObject(with: oldData) as? [String: Any],
              let sourceVal = oldObj["source"],
              let newData = newJson.data(using: .utf8),
              var newObj = try? JSONSerialization.jsonObject(with: newData) as? [String: Any] else {
            return newJson
        }
        newObj["source"] = sourceVal
        guard let out = try? JSONSerialization.data(withJSONObject: newObj),
              let str = String(data: out, encoding: .utf8) else {
            return newJson
        }
        return str
    }
}
