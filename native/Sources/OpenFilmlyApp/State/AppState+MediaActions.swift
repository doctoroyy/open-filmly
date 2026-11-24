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

    /// 递归扫描 SMB 指定目录（最多 4 层）并将可播放视频写入本地媒体库。
    func importSmbDirectory(source: ResourceSource, path: String) async -> Int {
        guard let mediaRepo, let cfg = smbConfig(for: source) else { return 0 }
        isBusy = true
        defer { isBusy = false }

        do {
            try await smbService.connect(cfg)
            var videoPaths: [String] = []
            var queue: [(dir: String, depth: Int)] = [(SmbService.normalizePlayPath(path), 0)]
            while !queue.isEmpty {
                let current = queue.removeFirst()
                let entries = try await smbService.listDirectory(path: current.dir)
                for entry in entries {
                    if entry.isDirectory {
                        if current.depth < 3 && !TitleCleanup.isJunkOrSamplePath("\(entry.path)/dummy.mkv") {
                            queue.append((entry.path, current.depth + 1))
                        }
                    } else if TitleCleanup.isImportableVideo(entry.path) {
                        videoPaths.append(entry.path)
                    }
                }
            }

            var movies: [Media] = []
            var tvShows: [String: Media] = [:]
            var episodes: [Episode] = []
            let cleanRoot = SmbService.normalizePlayPath(path)

            for smbPath in videoPaths {
                let parsed = TitleCleanup.parseLocalPath(smbPath, rootPrefix: cleanRoot, fullPathOverride: smbPath)
                let (shareName, _) = SmbService.splitShareAndSubpath(smbPath, defaultShare: cfg.share)
                let srcPayload: [String: Any] = [
                    "kind": "smb",
                    "host": cfg.host,
                    "path": smbPath,
                    "share": shareName,
                    "domain": cfg.domain,
                    "username": cfg.username,
                ]
                var patched = parsed.media
                patched.path = "smb://\(cfg.host)\(smbPath)"
                patched.fullPath = smbPath
                patched.detailsJson = mergeSourceIntoDetailsJson(patched.detailsJson, sourceDict: srcPayload)

                if patched.type == .tv {
                    if tvShows[patched.id] == nil {
                        var showCopy = patched
                        showCopy.path = "tv:\(patched.id)"
                        tvShows[patched.id] = showCopy
                    }
                    if var ep = parsed.episode {
                        ep.path = "smb://\(cfg.host)\(smbPath)"
                        ep.fullPath = smbPath
                        episodes.append(ep)
                    }
                } else {
                    movies.append(patched)
                }
            }

            let allImported = movies + Array(tvShows.values)
            if !allImported.isEmpty {
                try await mediaRepo.upsertAllMedia(allImported)
            }
            if !episodes.isEmpty, let episodeRepo {
                try await episodeRepo.upsertEpisodes(episodes)
            }
            if let configRepo {
                _ = try? await configRepo.updateAppConfig { appCfg in
                    if let idx = appCfg.resourceSources.firstIndex(where: { $0.id == source.id }),
                       !appCfg.resourceSources[idx].importedPaths.contains(cleanRoot) {
                        appCfg.resourceSources[idx].importedPaths.append(cleanRoot)
                    }
                }
            }
            try await reloadAllData()
            statusBanner = "SMB 导入完成：新增/更新 \(allImported.count) 部作品（\(episodes.count) 集）"
            return allImported.count
        } catch {
            statusBanner = "SMB 目录导入失败：\(error.localizedDescription)"
            return 0
        }
    }

    /// 列出 WebDAV 指定路径内容。
    func listWebDavDirectory(source: ResourceSource, path: String) async throws -> [WebDavEntry] {
        let baseUrl = source.displayEndpoint
        let davCfg = WebDavConfig(baseUrl: baseUrl, username: source.username, password: source.password)
        let service = WebDavService(config: davCfg)
        return try await service.listDirectory(path: path)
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
                lastUpdated: FilmlyDateCoding.string(from: Date()),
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
        let normPath = SmbService.normalizePlayPath(entry.path)
        let detailsDict: [String: Any] = [
            "source": [
                "kind": "smb",
                "host": cfg.host,
                "path": normPath,
                "share": entry.share.isEmpty ? cfg.share : entry.share,
                "domain": cfg.domain,
                "username": cfg.username,
            ],
        ]
        let json = (try? String(data: JSONSerialization.data(withJSONObject: detailsDict), encoding: .utf8)) ?? "{}"
        let transient = Media(
            id: "smb:\(normPath)",
            title: TitleCleanup.cleanTitle((entry.name as NSString).deletingPathExtension),
            type: .movie,
            path: "smb://\(cfg.host)\(normPath)",
            fullPath: normPath,
            detailsJson: json
        )
        openPlayer(media: transient)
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
