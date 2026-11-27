import Foundation

/// 一次数据库导入 / 导出拷贝的行数统计（对应 Flutter `DatabaseTransferResult`）。
public struct DatabaseTransferResult: Equatable, Sendable {
    public let mediaRows: Int
    public let episodeRows: Int
    public let configRows: Int

    public init(mediaRows: Int, episodeRows: Int, configRows: Int) {
        self.mediaRows = mediaRows
        self.episodeRows = episodeRows
        self.configRows = configRows
    }
}

public enum DatabaseTransferError: Error, LocalizedError, Sendable {
    case missingFile(String)
    case notFilmlyDatabase

    public var errorDescription: String? {
        switch self {
        case .missingFile(let path): return "迁移文件不存在：\(path)"
        case .notFilmlyDatabase: return "所选文件不是 Open Filmly 数据库"
        }
    }
}

/// 设置页「数据迁移」用的合并式导入 / 快照导出，逐条对应 Flutter
/// `lib/services/data/database_transfer_service.dart`：
/// 导入是**合并**而不是替换——保留当前设备已有的媒体，同一媒体的收藏取并集，播放进度取较新的一条。
public extension DatabaseTransferService {
    private static var playbackPrefix: String { PlaybackProgressRepository.keyPrefix }

    /// 把 `path` 指向的 SQLite 快照合并进当前数据库。源文件只读、读完即关闭。
    ///
    /// - Parameters:
    ///   - configRepository / progressRepository: 传入 App 正在使用的仓储实例，
    ///     以便它们的内存缓存与落盘结果保持一致；不传则使用临时实例。
    func mergeImport(
        fromPath path: String,
        configRepository: ConfigRepository? = nil,
        progressRepository: PlaybackProgressRepository? = nil
    ) async throws -> DatabaseTransferResult {
        guard FileManager.default.fileExists(atPath: path) else {
            throw DatabaseTransferError.missingFile(path)
        }

        let source = try SQLiteDatabase(path: path)
        do {
            let result = try await merge(
                from: source,
                configRepository: configRepository ?? ConfigRepository(appDatabase: appDatabase),
                progressRepository: progressRepository ?? PlaybackProgressRepository(appDatabase: appDatabase)
            )
            await source.close()
            return result
        } catch {
            await source.close()
            throw error
        }
    }

    private func merge(
        from source: SQLiteDatabase,
        configRepository: ConfigRepository,
        progressRepository: PlaybackProgressRepository
    ) async throws -> DatabaseTransferResult {
        let tables = try await source.tableNames()
        guard tables.contains("media") else {
            throw DatabaseTransferError.notFilmlyDatabase
        }

        let targetMedia = MediaRepository(appDatabase: appDatabase)
        let targetEpisodes = EpisodeRepository(appDatabase: appDatabase)

        // 1. 媒体：整行以导入方为准，但收藏状态取两端并集。
        let incomingMedia = try await MediaRepository(db: source).fetchAllMedia()
        let currentFavorites = Set(try await targetMedia.fetchFavorites().map(\.id))
        let mergedMedia = incomingMedia.map { row -> Media in
            var next = row
            next.isFavorite = row.isFavorite || currentFavorites.contains(row.id)
            return next
        }
        try await targetMedia.upsertAllMedia(mergedMedia)

        // 2. 分集：按 id 覆盖写入。
        var episodeRows = 0
        if tables.contains("episodes") {
            let sourceEpisodes = EpisodeRepository(db: source)
            let showRows = try await source.query("SELECT DISTINCT show_id FROM episodes;")
            for row in showRows {
                let showId = row.string("show_id")
                let episodes = try await sourceEpisodes.fetchEpisodes(showId: showId)
                guard !episodes.isEmpty else { continue }
                // 孤儿分集（所属剧集行缺失）会被外键拒绝；跳过即可，不中断整次导入。
                if (try? await targetEpisodes.upsertEpisodes(episodes)) != nil {
                    episodeRows += episodes.count
                }
            }
        }

        // 3. 配置：播放进度取较新的一条，其余键以导入方为准。
        var configRows = 0
        if tables.contains("config") {
            let rows = try await source.query("SELECT key, value FROM config;")
            configRows = rows.count
            for row in rows {
                let key = row.string("key")
                let incoming = row.string("value")
                if key.hasPrefix(Self.playbackPrefix) {
                    let mediaId = String(key.dropFirst(Self.playbackPrefix.count))
                    guard let data = incoming.data(using: .utf8),
                          let incomingProgress = PlaybackProgress.decodeCompatible(mediaIdFromKey: mediaId, data: data)
                    else {
                        try await configRepository.setString(key: key, value: incoming)
                        continue
                    }
                    if let current = try await progressRepository.getProgress(mediaId: incomingProgress.mediaId),
                       current.updatedAt > incomingProgress.updatedAt {
                        continue
                    }
                    try await progressRepository.upsertProgress(incomingProgress)
                } else {
                    try await configRepository.setString(key: key, value: incoming)
                }
            }
        }

        return DatabaseTransferResult(
            mediaRows: incomingMedia.count,
            episodeRows: episodeRows,
            configRows: configRows
        )
    }

    /// 写出完整的 SQLite 快照。先写到同目录的临时文件再改名，
    /// 避免导出中途被打断时留下半截备份。
    @discardableResult
    func exportSnapshot(toPath path: String) async throws -> URL {
        let fm = FileManager.default
        let temporary = path + ".tmp"
        if fm.fileExists(atPath: temporary) {
            try fm.removeItem(atPath: temporary)
        }
        do {
            try await appDatabase.db.backup(to: temporary)
        } catch {
            try? fm.removeItem(atPath: temporary)
            throw error
        }
        if fm.fileExists(atPath: path) {
            try fm.removeItem(atPath: path)
        }
        try fm.moveItem(atPath: temporary, toPath: path)
        return URL(fileURLWithPath: path)
    }
}
