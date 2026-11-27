import Foundation

/// 本地文件夹扫描统计结果。
public struct LibraryScanResult: Equatable, Sendable {
    public let scannedFiles: Int
    /// 入库的视频文件数（与 Flutter `importedItems` 口径一致：每个文件计 1）。
    public let importedItems: Int
    public let movieCount: Int
    /// 本次扫描涉及的不同剧集数。
    public let tvShowCount: Int
    public let episodeCount: Int
    public let missingFolders: Int
    /// 本次扫描写入的媒体条目 id（去重、保持首次出现顺序）。
    public let mediaIds: [String]
    /// 被识别为剧集的视频文件数（与 Flutter `tvCount` 口径一致）。
    public let tvCount: Int
    /// 本次扫描写入的分集 id。
    public let episodeIds: [String]
    /// 不存在或不可访问的根目录。
    public let missingRoots: [String]

    public init(
        scannedFiles: Int,
        importedItems: Int,
        movieCount: Int,
        tvShowCount: Int,
        episodeCount: Int,
        missingFolders: Int,
        mediaIds: [String],
        tvCount: Int? = nil,
        episodeIds: [String] = [],
        missingRoots: [String] = []
    ) {
        self.scannedFiles = scannedFiles
        self.importedItems = importedItems
        self.movieCount = movieCount
        self.tvShowCount = tvShowCount
        self.episodeCount = episodeCount
        self.missingFolders = missingFolders
        self.mediaIds = mediaIds
        self.tvCount = tvCount ?? episodeCount
        self.episodeIds = episodeIds
        self.missingRoots = missingRoots
    }
}

/// 递归扫描本地影音目录并将电影 / 剧集入库。
///
/// 条目由 [MediaLibraryEntryFactory.fromLocalPath] 生成，id / path / 标题 / 剧集拆分规则
/// 与 Flutter `LibraryScannerService` 完全一致：电影 id 即规范化后的文件路径，
/// 剧集 id 为 `tv:<slug>`，分集 id 为文件路径。
public final class LibraryScannerService: Sendable {
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository?

    public init(mediaRepository: MediaRepository, episodeRepository: EpisodeRepository? = nil) {
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
    }

    /// 枚举器返回的文件路径所对应的根目录前缀。
    ///
    /// 根目录经过符号链接时（如 `/var/…` 实为 `/private/var/…`），枚举出的文件路径不一定以
    /// 用户传入的根路径开头；此时用解析后的相对路径反推文件路径里真实的根前缀。
    static func libraryRoot(for filePath: String, rootURL: URL) -> String {
        var root = rootURL.path
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        if filePath.hasPrefix(root + "/") { return root }
        let resolvedRoot = rootURL.resolvingSymlinksInPath().path
        let resolvedFile = URL(fileURLWithPath: filePath).resolvingSymlinksInPath().path
        guard resolvedFile.hasPrefix(resolvedRoot + "/") else { return root }
        let relative = String(resolvedFile.dropFirst(resolvedRoot.count))
        guard filePath.hasSuffix(relative) else { return root }
        return String(filePath.dropLast(relative.count))
    }

    public func scanFolders(_ folders: [String]) async throws -> LibraryScanResult {
        var seenRoots = Set<String>()
        let roots = folders
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenRoots.insert($0).inserted }

        var scannedFiles = 0
        var importedItems = 0
        var movieCount = 0
        var tvCount = 0
        var missingRoots: [String] = []
        var mediaIds: [String] = []
        var seenMediaIds = Set<String>()
        var scannedShows: [String: Media] = [:]
        var episodes: [Episode] = []

        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                missingRoots.append(root)
                continue
            }

            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsPackageDescendants]
            ) else {
                missingRoots.append(root)
                continue
            }

            // 先同步收集路径（`NSEnumerator` 不能跨 await 迭代），再逐个入库。
            var videoPaths: [String] = []
            while let next = enumerator.nextObject() {
                guard let fileURL = next as? URL else { continue }
                let filePath = fileURL.path
                guard MediaLibraryEntryFactory.isImportableVideo(filePath) else { continue }
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                videoPaths.append(filePath)
            }

            for filePath in videoPaths {
                try Task.checkCancellation()
                scannedFiles += 1
                let entry = MediaLibraryEntryFactory.fromLocalPath(
                    filePath,
                    libraryRoot: Self.libraryRoot(for: filePath, rootURL: rootURL)
                )

                // 同一部剧的每一集都会生成相同的父条目，一次扫描里只需写入一次。
                if seenMediaIds.insert(entry.media.id).inserted {
                    try await mediaRepository.upsertScanned(entry.media)
                    mediaIds.append(entry.media.id)
                }
                importedItems += 1

                if let episode = entry.episode, episodeRepository != nil {
                    episodes.append(episode)
                }

                switch entry.media.type {
                case .movie:
                    movieCount += 1
                case .tv:
                    tvCount += 1
                    scannedShows[entry.media.id] = entry.media
                case .unknown:
                    break
                }
            }
        }

        if let episodeRepository, !episodes.isEmpty {
            try await episodeRepository.upsertEpisodes(episodes)
        }

        for show in scannedShows.values {
            try await mediaRepository.consolidateTvShow(show, episodeRepository: episodeRepository)
        }

        return LibraryScanResult(
            scannedFiles: scannedFiles,
            importedItems: importedItems,
            movieCount: movieCount,
            tvShowCount: scannedShows.count,
            episodeCount: episodes.count,
            missingFolders: missingRoots.count,
            mediaIds: mediaIds,
            tvCount: tvCount,
            episodeIds: episodes.map(\.id),
            missingRoots: missingRoots
        )
    }
}
