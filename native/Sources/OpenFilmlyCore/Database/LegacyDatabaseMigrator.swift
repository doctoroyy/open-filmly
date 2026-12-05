import Foundation

/// 旧版 Flutter SQLite 自动迁移执行结果。
public struct LegacyMigrationResult: Equatable, Sendable {
    public let migrated: Bool
    public let sourcePath: String?
    public let mediaCount: Int
    public let episodeCount: Int
    public let configCount: Int
    public let replacedDemoData: Bool

    public init(
        migrated: Bool,
        sourcePath: String? = nil,
        mediaCount: Int = 0,
        episodeCount: Int = 0,
        configCount: Int = 0,
        replacedDemoData: Bool = false
    ) {
        self.migrated = migrated
        self.sourcePath = sourcePath
        self.mediaCount = mediaCount
        self.episodeCount = episodeCount
        self.configCount = configCount
        self.replacedDemoData = replacedDemoData
    }
}

/// 无损、幂等的旧版 Flutter SQLite（`open_filmly.sqlite`）自动迁移器。
///
/// 仅在目标原生库尚为空白（或仅包含内置 `demo-*` 演示数据且无任何真实用户配置与观影记录）时触发，
/// 并通过临时目录副本导入，保证原始旧库文件 100% 只读无损。
public enum LegacyDatabaseMigrator {
    private static let demoResourceEndpoints: Set<String> = [
        "",
        "nas.home.local",
        "https://nas.home.local:5006",
        "http://192.168.31.252:8096",
        "http://emby.home.local:8096",
    ]

    /// 返回默认探测的旧版数据库候选路径列表（已按标准化路径去重）。
    public static func defaultCandidatePaths() -> [URL] {
        var candidates: [URL] = []
        if let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            candidates.append(docsDir.appendingPathComponent("open_filmly.sqlite"))
        }
        #if os(macOS)
        let macContainerDb = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Containers/com.openfilmly.openFilmly/Data/Documents/open_filmly.sqlite")
        candidates.append(macContainerDb)
        #endif

        var seenPaths = Set<String>()
        return candidates.compactMap { url in
            let standardized = url.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { return nil }
            return standardized
        }
    }

    /// 检查当前原生数据库是否为空库或仅含演示数据，若符合条件则从可用的旧版 Flutter 数据库无损迁移全量数据。
    @discardableResult
    public static func migrateIfNeeded(
        into appDatabase: AppDatabase,
        candidatePaths: [URL] = defaultCandidatePaths()
    ) async throws -> LegacyMigrationResult {
        let eligibility = try await isEligibleForMigration(in: appDatabase.db)
        guard eligibility.eligible else {
            let counts = try await inspectCounts(in: appDatabase.db)
            return LegacyMigrationResult(
                migrated: false,
                sourcePath: nil,
                mediaCount: counts.media,
                episodeCount: counts.episodes,
                configCount: counts.config,
                replacedDemoData: false
            )
        }

        let fm = FileManager.default
        let targetStandardizedPath = URL(fileURLWithPath: appDatabase.db.path).standardizedFileURL.path
        let transfer = DatabaseTransferService(appDatabase: appDatabase)

        for candidate in candidatePaths {
            let sourceURL = candidate.standardizedFileURL
            guard sourceURL.path != targetStandardizedPath,
                  fm.fileExists(atPath: sourceURL.path),
                  let attrs = try? fm.attributesOfItem(atPath: sourceURL.path),
                  let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
                  fileSize > 0 else {
                continue
            }

            let tempDir = fm.temporaryDirectory
                .appendingPathComponent("filmly_legacy_migration_\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempDir) }

            let tempSqliteURL = tempDir.appendingPathComponent(sourceURL.lastPathComponent)
            do {
                try fm.copyItem(at: sourceURL, to: tempSqliteURL)
                for suffix in ["-wal", "-shm"] {
                    let sidecarSrc = URL(fileURLWithPath: sourceURL.path + suffix)
                    if fm.fileExists(atPath: sidecarSrc.path) {
                        let sidecarDst = URL(fileURLWithPath: tempSqliteURL.path + suffix)
                        try? fm.copyItem(at: sidecarSrc, to: sidecarDst)
                    }
                }

                try await transfer.restoreSQLiteBackup(from: tempSqliteURL.path)
                let migratedCounts = try await inspectCounts(in: appDatabase.db)
                if migratedCounts.media > 0 || migratedCounts.episodes > 0 || migratedCounts.config > 0 {
                    return LegacyMigrationResult(
                        migrated: true,
                        sourcePath: sourceURL.path,
                        mediaCount: migratedCounts.media,
                        episodeCount: migratedCounts.episodes,
                        configCount: migratedCounts.config,
                        replacedDemoData: eligibility.hasDemoData
                    )
                }
            } catch {
                // 单个候选库损坏或结构不匹配时继续尝试后续候选，避免阻断应用启动
                continue
            }
        }

        return LegacyMigrationResult(migrated: false)
    }

    private static func isEligibleForMigration(in db: SQLiteDatabase) async throws -> (
        eligible: Bool,
        hasDemoData: Bool
    ) {
        let tables = try await db.tableNames()
        let mediaTotal = tables.contains("media")
            ? try await db.scalarInt("SELECT COUNT(*) FROM media;")
            : 0
        let nonDemoMedia = tables.contains("media")
            ? try await db.scalarInt("SELECT COUNT(*) FROM media WHERE id NOT LIKE 'demo-%';")
            : 0
        let nonDemoEpisodes = tables.contains("episodes")
            ? try await db.scalarInt("SELECT COUNT(*) FROM episodes WHERE show_id NOT LIKE 'demo-%';")
            : 0
        let nonDemoProgress = tables.contains("config")
            ? try await db.scalarInt(
                "SELECT COUNT(*) FROM config WHERE key LIKE 'playback_progress:%' AND key NOT LIKE 'playback_progress:demo-%';"
            )
            : 0

        guard nonDemoMedia == 0, nonDemoEpisodes == 0, nonDemoProgress == 0 else {
            return (false, false)
        }

        var hasConfigRow = false
        if tables.contains("config") {
            let rows = try await db.query("SELECT value FROM config WHERE key = 'app_config' LIMIT 1;")
            if let rawConfig = rows.first?.optionalString("value") {
                hasConfigRow = true
                guard let data = rawConfig.data(using: .utf8),
                      let cfg = try? JSONDecoder().decode(AppConfig.self, from: data),
                      isDemoOnlyConfig(cfg) else {
                    return (false, false)
                }
            }
        }

        let hasDemoData = mediaTotal > 0 || hasConfigRow
        return (true, hasDemoData)
    }

    private static func isDemoOnlyConfig(_ cfg: AppConfig) -> Bool {
        let smbHost = cfg.smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard smbHost.isEmpty || smbHost == "nas.home.local" else { return false }
        guard cfg.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard cfg.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !cfg.llm.hasAnyConfiguredProvider else { return false }
        guard cfg.webdavUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard cfg.embyUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard cfg.openlistUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return cfg.resourceSources.allSatisfy { source in
            demoResourceEndpoints.contains(source.endpoint.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func inspectCounts(in db: SQLiteDatabase) async throws -> (
        media: Int,
        episodes: Int,
        config: Int
    ) {
        let tables = try await db.tableNames()
        let media = tables.contains("media")
            ? try await db.scalarInt("SELECT COUNT(*) FROM media;")
            : 0
        let episodes = tables.contains("episodes")
            ? try await db.scalarInt("SELECT COUNT(*) FROM episodes;")
            : 0
        let config = tables.contains("config")
            ? try await db.scalarInt("SELECT COUNT(*) FROM config;")
            : 0
        return (media, episodes, config)
    }
}
