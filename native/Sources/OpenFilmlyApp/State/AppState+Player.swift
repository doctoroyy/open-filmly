import Foundation
import OpenFilmlyCore

/// AppState 拓展：播放器页（`player_page.dart`）与伴看面板用到的取数与动作。
@MainActor
extension AppState {
    // MARK: - 片源解析

    /// 按主机查找已保存的 SMB 凭据（多台 NAS 时避免拿错账号）。
    func playerSmbConfig(forHost host: String?) -> SmbConfig? {
        Self.playerSmbConfig(in: config, host: host)
    }

    nonisolated static func playerSmbConfig(in config: AppConfig, host: String?) -> SmbConfig? {
        func cleanHost(_ raw: String) -> String {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = value.range(of: #"^smb://"#, options: [.regularExpression, .caseInsensitive]) {
                value.removeSubrange(range)
            }
            if let slash = value.firstIndex(of: "/") {
                value = String(value[..<slash])
            }
            return value
        }
        let wanted = host.map(cleanHost)?.lowercased()
        let legacyHost = cleanHost(config.smbHost)
        #if DEBUG
        // 验收用：`--debug-smb-port <n>` 把 SMB 端口改到一个连不上的端口，用来真实走一遍「NAS 不可达」的错误态。
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--debug-smb-port"), index + 1 < arguments.count,
           let port = UInt16(arguments[index + 1]), !legacyHost.isEmpty {
            return SmbConfig(host: legacyHost, port: port, username: config.smbUsername, password: config.smbPassword)
        }
        #endif

        let sources = config.resourceSources.filter { $0.type == .smb && $0.enabled && !cleanHost($0.endpoint).isEmpty }
        let matched = wanted.flatMap { wanted in sources.first { cleanHost($0.endpoint).lowercased() == wanted } }
        if let source = matched {
            let sameAsLegacy = cleanHost(source.endpoint).lowercased() == legacyHost.lowercased()
            return SmbConfig(
                host: cleanHost(source.endpoint),
                port: UInt16(source.port) ?? 445,
                username: !source.username.isEmpty
                    ? source.username
                    : (sameAsLegacy && !config.smbUsername.isEmpty ? config.smbUsername : "guest"),
                password: !source.password.isEmpty ? source.password : (sameAsLegacy ? config.smbPassword : ""),
                domain: !source.domain.isEmpty ? source.domain : (sameAsLegacy ? config.smbDomain : "")
            )
        }
        if !legacyHost.isEmpty, wanted == nil || wanted == legacyHost.lowercased() {
            return SmbConfig(
                host: legacyHost,
                username: config.smbUsername.isEmpty ? "guest" : config.smbUsername,
                password: config.smbPassword,
                domain: config.smbDomain
            )
        }
        // 没有按主机命中时：退回第一条已启用的 SMB 源（解析器会校验主机是否一致，不一致会明确报错）。
        if wanted == nil, let first = sources.first {
            return playerSmbConfig(in: config, host: cleanHost(first.endpoint))
        }
        return nil
    }

    nonisolated static func playerOpenListConfig(in config: AppConfig, targetBaseUrl: String) -> OpenListConfig? {
        let wanted = OpenListConfig.normalizeBaseUrl(targetBaseUrl).lowercased()
        let sources = config.resourceSources.filter {
            $0.type == .openlist && $0.enabled && !$0.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !wanted.isEmpty,
           let matched = sources.first(where: { src in
               let cand = OpenListConfig.normalizeBaseUrl(src.endpoint).lowercased()
               return cand == wanted || cand.contains(wanted.replacingOccurrences(of: #"^https?://"#, with: "", options: .regularExpression).split(separator: "/").first.map(String.init) ?? "")
           }) {
            return OpenListConfig(baseUrl: matched.endpoint, username: matched.username, password: matched.password)
        }
        if !config.openlistUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return OpenListConfig(baseUrl: config.openlistUrl, username: config.openlistUsername, password: config.openlistPassword)
        }
        if let first = sources.first {
            return OpenListConfig(baseUrl: first.endpoint, username: first.username, password: first.password)
        }
        return wanted.isEmpty ? nil : OpenListConfig(baseUrl: targetBaseUrl)
    }

    /// 构造播放器用的片源解析器（对应 Flutter `playbackSourceResolverProvider`）。
    func playerMakeResolver() -> PlaybackSourceResolver {
        let captured = config
        let emby = embyService
        return PlaybackSourceResolver(
            smbService: smbService,
            proxyServer: proxyServer,
            smbConfigProvider: { Self.playerSmbConfig(in: captured, host: nil) },
            webDavConfigProvider: {
                captured.webdavUrl.isEmpty
                    ? nil
                    : WebDavConfig(baseUrl: captured.webdavUrl, username: captured.webdavUsername, password: captured.webdavPassword)
            },
            embyService: emby,
            embySessionProvider: {
                guard !captured.embyUrl.isEmpty else { return nil }
                return try await emby.authenticate(
                    EmbyConfig(baseUrl: captured.embyUrl, username: captured.embyUsername, password: captured.embyPassword)
                )
            },
            smbConfigForHost: { host in Self.playerSmbConfig(in: captured, host: host) },
            openListConfigForBase: { base in Self.playerOpenListConfig(in: captured, targetBaseUrl: base) }
        )
    }

    // MARK: - 剧集播放列表

    /// 某部剧的全部分集（同一季集的多来源重复项已去重，按季、集升序）。
    /// [keeping] 指定的分集（正在播放的那一集）一定会保留在列表里，保证上一集 / 下一集能定位。
    func playerEpisodes(showId: String, keeping current: Episode?) async -> [Episode] {
        guard let episodeRepo, let rows = try? await episodeRepo.fetchEpisodes(showId: showId) else { return [] }
        var episodes = MediaDetailLibrary.deduplicatedEpisodes(rows)
        if let current, !episodes.contains(where: { $0.id == current.id }) {
            if let index = episodes.firstIndex(where: {
                $0.seasonNumber == current.seasonNumber && $0.episodeNumber == current.episodeNumber
            }) {
                episodes[index] = current
            } else {
                episodes.append(current)
                episodes.sort {
                    $0.seasonNumber != $1.seasonNumber ? $0.seasonNumber < $1.seasonNumber : $0.episodeNumber < $1.episodeNumber
                }
            }
        }
        return episodes
    }

    /// 拉取某一季的 TMDB 分集信息（中文标题、简介、剧照），键为集号。未配置 Key 或没有 TMDB id 时返回空。
    func playerSeasonMeta(show: Media, seasonNumber: Int) async -> [Int: TmdbEpisodeDetails] {
        let apiKey = config.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else { return [:] }
        var tmdbId = show.tmdbId
        if tmdbId == nil, let fresh = try? await mediaRepo?.findById(show.id) {
            tmdbId = fresh.tmdbId
        }
        guard let tmdbId else { return [:] }
        let service = TmdbMetadataService(
            baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
            imageBaseUrl: config.tmdbImageBaseUrl
        )
        return (try? await service.fetchSeasonEpisodes(tvId: tmdbId, seasonNumber: seasonNumber, apiKey: apiKey)) ?? [:]
    }

    // MARK: - 智能内容（伴看 / 跳过片头片尾 / AI 字幕）

    /// 某个播放条目已索引的字幕片段。
    func playerTranscripts(assetId: String) async -> [TranscriptSegment] {
        (try? await intelligenceStore?.transcripts.fetchSegments(mediaId: assetId)) ?? []
    }

    /// 片头 / 片尾跳过区间。
    func playerSmartSkipMarkers(assetId: String) async -> [PlayerSmartSkipMarker] {
        guard let segments = try? await intelligenceStore?.contentSegments.fetchSegments(mediaId: assetId) else { return [] }
        return PlayerSmartSkipMarker.markers(from: segments)
    }

    /// 为本地媒体建立字幕索引（优先使用同目录外挂字幕，不需要语音识别）。
    func playerIndexLocalMedia(assetId: String, title: String, localPath: String) async {
        guard let indexer else { return }
        let media = Media(id: assetId, title: title, type: .movie, path: localPath, fullPath: localPath)
        _ = try? await indexer.indexMedia(media)
    }

    /// 伴看问答（对应 Flutter `mediaContextServiceProvider.answer`）：未解锁或未配置模型时使用本地字幕摘录。
    func playerCompanionAnswer(assetId: String, question: String, positionMs: Int) async throws -> PlayerCompanionAnswer {
        guard let intelligenceStore else {
            throw LlmException(kind: .unknown, message: "智能索引尚未就绪，请稍后重试。")
        }
        let client: LlmClient? = configAiAccess == .ready
            ? (try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings))
            : nil
        return try await PlayerCompanionService(intelligenceStore: intelligenceStore).answer(
            assetId: assetId,
            question: question,
            positionMs: positionMs,
            llmClient: client
        )
    }

    /// 记录一条观影事件（设置里关闭「本地观看记忆」后不再写入）。
    func playerRecordWatchEvent(
        mediaId: String,
        episodeId: String?,
        kind: WatchEventKind,
        positionMs: Int,
        durationMs: Int
    ) {
        guard config.aiMemoryEnabled, let repository = intelligenceStore?.watchEvents else { return }
        let event = WatchEvent(
            mediaId: mediaId,
            episodeId: episodeId,
            kind: kind,
            positionMs: positionMs,
            durationMs: durationMs
        )
        Task { try? await repository.record(event) }
    }

    // MARK: - 调试起播（仅 DEBUG；供实机 / UI 测试验收）

    #if DEBUG
    func playerDebugPlay(kind: String, value: String) {
        var target = value
        var offset: Int?
        if let range = value.range(of: "@@", options: .backwards) {
            offset = Int(value[range.upperBound...])
            target = String(value[..<range.lowerBound])
        }
        switch kind {
        case "play":
            if let media = allMedia.first(where: { $0.id == target }) {
                openPlayer(media: media, offsetMs: offset)
            }
        case "playep":
            let parts = target.components(separatedBy: "||")
            guard parts.count == 2, let show = allMedia.first(where: { $0.id == parts[0] }) else { return }
            let numbers = parts[1].lowercased().split(separator: "x").compactMap { Int($0) }
            guard numbers.count == 2 else { return }
            Task {
                let episodes = await playerEpisodes(showId: show.id, keeping: nil)
                if let episode = episodes.first(where: { $0.seasonNumber == numbers[0] && $0.episodeNumber == numbers[1] }) {
                    openPlayer(media: show, episode: episode, offsetMs: offset)
                }
            }
        case "playbad":
            let host = config.smbHost.isEmpty ? "192.0.2.1" : config.smbHost
            let path = "/wd/__open_filmly_unreachable__.mkv"
            let details = #"{"source":{"kind":"smb","host":"\#(host)","path":"\#(path)","share":"wd"}}"#
            openPlayer(media: Media(id: "debug-unreachable", title: "不可达片源", type: .movie, path: "smb://\(host)\(path)", fullPath: path, detailsJson: details))
        default:
            break
        }
    }
    #endif
}
