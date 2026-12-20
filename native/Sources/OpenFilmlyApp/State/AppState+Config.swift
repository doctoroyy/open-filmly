import Foundation
import OpenFilmlyCore

/// 统一 AI 能力访问状态：就绪 / 未配置模型 / 未解锁 AI Pro（对应 Flutter `AiAccess`）。
public enum ConfigAiAccess: Equatable, Sendable {
    case ready
    case notConfigured
    case locked
}

/// AppState 拓展：设置页（`config_page.dart`）与「问 Filmly」页（`ask_filmly_page.dart`）用到的动作。
/// 所有会失败的动作都 `throws`，由页面按 Flutter 版文案拼出 Snackbar。
@MainActor
public extension AppState {
    // MARK: - AI 能力可用性（对应 Flutter `aiAccessProvider`）

    internal var contentAccess: LlmContentAccess {
        contentAccess(for: config.effectiveLlmSettings)
    }

    internal func contentAccess(for settings: LlmSettings) -> LlmContentAccess {
        LlmContentAccess(settings: settings, entitled: entitlementStore.isEntitled)
    }

    var configAiAccess: ConfigAiAccess {
        guard entitlementStore.isEntitled else { return .locked }
        let client = try? LlmClientFactory.buildActiveClient(settings: config.effectiveLlmSettings)
        return client != nil ? .ready : .notConfigured
    }

    // MARK: - 保存（对应 `ConfigNotifier.save`）

    /// 持久化配置；与 `saveConfig(_:)` 不同的是写库失败会抛出，供设置页显示「保存失败：…」。
    func configSave(_ updated: AppConfig) async throws {
        guard let configRepo else {
            throw ConfigActionError("数据库尚未就绪")
        }
        try await configRepo.saveAppConfig(updated)
        config = updated
        themePreference = FilmlyThemePreference.fromStorage(updated.themeMode)
        FilmlySentryClient.shared.configure(dsn: updated.sentryDsn, enabled: updated.crashReportingEnabled)
    }

    /// 切换并持久化主题偏好（对应 `setFilmlyThemePreference`）：先即时换肤，再落盘。
    func configSetTheme(_ preference: FilmlyThemePreference) async {
        guard themePreference != preference || config.themeMode != preference.rawValue else { return }
        await setTheme(preference)
    }

    // MARK: - 保存并扫描目录（对应 `_scanLibrary`）

    /// 保存配置 → 扫描本地目录 →（配置了 TMDB Key 时）为本次扫到的条目补全元数据，
    /// 返回要显示的 Snackbar 文案。
    func configScanLibrary(_ updated: AppConfig) async throws -> String {
        guard let mediaRepo, let episodeRepo else {
            throw ConfigActionError("数据库尚未就绪")
        }
        try await configSave(updated)

        let scanner = LibraryScannerService(mediaRepository: mediaRepo, episodeRepository: episodeRepo)
        let result = try await scanner.scanFolders(updated.selectedFolders)

        var metadataMessage = ""
        if !updated.tmdbApiKey.isEmpty, !result.mediaIds.isEmpty,
           let metadataResult = try await sourcesEnrichMetadata(mediaIds: result.mediaIds) {
            metadataMessage = "，元数据更新 \(metadataResult.updatedItems)/\(metadataResult.requestedItems)"
        }

        try await reloadAllData()

        let folderNote = result.missingFolders == 0 ? "" : "，\(result.missingFolders) 个目录不存在"
        return "扫描完成：导入 \(result.importedItems) 个媒体"
            + "（电影 \(result.movieCount) / 剧集 \(result.tvShowCount)）"
            + "\(folderNote)\(metadataMessage)"
    }

    // MARK: - 缓存（对应 `_clearImageCache`）

    func configClearImageCache() async {
        await FilmlyImageCache.shared.clearAll()
        imageCacheBytes = 0
    }

    // MARK: - 数据迁移（对应 `_exportDatabase` / `_importDatabase` / `_stagedMigrationPath`）

    private static var configDocumentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// 从电脑通过文件共享放入 App 文档目录的迁移库（存在则导入时直接使用，无需再选文件）。
    func configStagedMigrationPath() -> String? {
        let url = Self.configDocumentsDirectory.appendingPathComponent("open_filmly-macos.sqlite")
        return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    /// 导出完整数据库快照到 `path`，返回写出的文件名。
    func configExportDatabase(toPath path: String) async throws -> String {
        guard let appDatabase else { throw ConfigActionError("数据库尚未就绪") }
        let file = try await DatabaseTransferService(appDatabase: appDatabase).exportSnapshot(toPath: path)
        return file.lastPathComponent
    }

    /// 合并导入：先把当前数据备份到 App 文档目录，再合并 `path` 指向的数据库，最后刷新全部视图。
    /// `isStaged` 为 true 时（文档目录里的 `open_filmly-macos.sqlite`）导入成功后删除源文件。
    func configImportDatabase(fromPath path: String, isStaged: Bool) async throws -> DatabaseTransferResult {
        guard let appDatabase else { throw ConfigActionError("数据库尚未就绪") }
        let transfer = DatabaseTransferService(appDatabase: appDatabase)

        let backupName = "open_filmly-before-import-\(Int(Date().timeIntervalSince1970 * 1000)).sqlite"
        let backupPath = Self.configDocumentsDirectory.appendingPathComponent(backupName).path
        try await transfer.exportSnapshot(toPath: backupPath)

        let result = try await transfer.mergeImport(
            fromPath: path,
            configRepository: configRepo,
            progressRepository: progressRepo
        )
        if isStaged {
            try FileManager.default.removeItem(atPath: path)
        }
        try await reloadAllData()
        return result
    }

    // MARK: - 选择视频生成 AI 字幕（对应 `_generateAiSubtitle`，仅桌面端）

    #if os(macOS)
    /// 用本地 Worker 为所选视频生成外挂字幕，返回要显示的 Snackbar 文案。
    func configGenerateAiSubtitle(videoPath: String) async throws -> String {
        let cfg = config
        let workerPath = cfg.aiWorkerPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workerPath.isEmpty else {
            throw ConfigActionError("本地 AI Worker 未配置")
        }
        let indexDirectory = cfg.aiIndexDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let outputDirectory = indexDirectory.isEmpty
            ? nil
            : URL(fileURLWithPath: indexDirectory, isDirectory: true)
                .appendingPathComponent("subtitles", isDirectory: true)

        let generator = LocalAiSubtitleGenerator(workerPath: workerPath, modelDirectory: cfg.aiModelDirectory)
        let result = try await generator.generateSubtitles(
            forLocalFile: videoPath,
            model: cfg.aiModel,
            sourceLanguage: "auto",
            targetLanguage: cfg.aiTargetLanguage,
            outputDirectory: outputDirectory
        )

        // 所选视频若已在媒体库中，把转录结果写入智能索引，让「问 Filmly」与伴看立即可检索到对白。
        if let mediaRepo, let intelligenceStore,
           let media = try? await mediaRepo.findByPath(videoPath) {
            let segments = result.lines.enumerated().map { index, line in
                TranscriptSegment(
                    id: "\(result.assetId)-\(index)",
                    mediaId: media.id,
                    sequence: index,
                    startMs: line.startMs,
                    endMs: line.endMs,
                    text: line.text,
                    language: line.language.isEmpty ? "und" : line.language,
                    speaker: line.speaker
                )
            }
            if !segments.isEmpty {
                try? await intelligenceStore.transcripts.replaceSegments(mediaId: media.id, segments: segments)
            }
        }

        if result.translationFailed {
            return "AI 转录完成，翻译不可用，已生成原语言 SRT/VTT 字幕"
        }
        return result.translated
            ? "AI 字幕已生成（SRT/VTT），可在播放器字幕菜单中选择"
            : "AI 转录完成，已生成原语言 SRT/VTT 字幕"
    }
    #endif

    // MARK: - 问 Filmly（对应 `askFilmlyProvider` 与 `_openResult`）

    /// 本地语义检索：片名 / 元数据 + 对白时间轴 + 场景分段 + 字幕向量，最多 24 条。
    func configAskFilmlySearch(_ query: String) async throws -> [LibraryQuickSearchResult] {
        guard let mediaRepo, let intelligenceStore else { return [] }
        return try await AskFilmlySearch.search(
            query,
            limit: 24,
            mediaRepository: mediaRepo,
            intelligenceStore: intelligenceStore
        )
    }

    /// 打开一条检索结果：片段命中直接从对应时间点播放，作品命中进入详情页。
    func configOpenAskResult(_ result: LibraryQuickSearchResult) async {
        guard let mediaId = result.mediaId else { return }
        if result.isScene, let startMs = result.startMs,
           let media = allMedia.first(where: { $0.id == mediaId }) {
            var episode: Episode?
            if let episodeId = result.episodeId {
                episode = await fetchEpisodes(showId: mediaId).first { $0.id == episodeId }
            }
            openPlayer(media: media, episode: episode, offsetMs: startMs)
            return
        }
        shellPush(.mediaDetail(mediaId))
    }
}

/// 设置页动作的可读错误（`localizedDescription` 即面向用户的中文说明）。
public struct ConfigActionError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
