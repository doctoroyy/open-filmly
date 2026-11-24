import Foundation

/// 本地文件夹扫描统计结果。
public struct LibraryScanResult: Equatable, Sendable {
    public let scannedFiles: Int
    public let importedItems: Int
    public let movieCount: Int
    public let tvShowCount: Int
    public let episodeCount: Int
    public let missingFolders: Int
    public let mediaIds: [String]

    public init(
        scannedFiles: Int,
        importedItems: Int,
        movieCount: Int,
        tvShowCount: Int,
        episodeCount: Int,
        missingFolders: Int,
        mediaIds: [String]
    ) {
        self.scannedFiles = scannedFiles
        self.importedItems = importedItems
        self.movieCount = movieCount
        self.tvShowCount = tvShowCount
        self.episodeCount = episodeCount
        self.missingFolders = missingFolders
        self.mediaIds = mediaIds
    }
}

/// 递归扫描本地影音目录并将电影/剧集入库。
public final class LibraryScannerService: Sendable {
    private let mediaRepository: MediaRepository
    private let episodeRepository: EpisodeRepository?

    public init(mediaRepository: MediaRepository, episodeRepository: EpisodeRepository? = nil) {
        self.mediaRepository = mediaRepository
        self.episodeRepository = episodeRepository
    }

    public func scanFolders(_ folders: [String]) async throws -> LibraryScanResult {
        let roots = Array(Set(
            folders.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )).sorted()

        var scannedFiles = 0
        var importedItems = 0
        var movieCount = 0
        var tvShows: [String: Media] = [:]
        var episodeCount = 0
        var missingFolders = 0
        var mediaIds: [String] = []
        var parsedMovies: [Media] = []
        var parsedEpisodes: [Episode] = []

        let fm = FileManager.default
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
                missingFolders += 1
                continue
            }

            let rootURL = URL(fileURLWithPath: root)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsPackageDescendants]
            ) else {
                continue
            }

            while let nextObject = enumerator.nextObject() {
                guard let fileURL = nextObject as? URL else { continue }
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                guard values?.isRegularFile == true else { continue }

                let filePath = fileURL.path
                guard TitleCleanup.isImportableVideo(filePath) else { continue }

                scannedFiles += 1
                let entry = TitleCleanup.parseLocalPath(filePath, rootPrefix: rootURL.path)
                switch entry.media.type {
                case .movie:
                    parsedMovies.append(entry.media)
                    movieCount += 1
                    importedItems += 1
                    mediaIds.append(entry.media.id)
                case .tv:
                    if tvShows[entry.media.id] == nil {
                        tvShows[entry.media.id] = entry.media
                        mediaIds.append(entry.media.id)
                    }
                    if let episode = entry.episode {
                        parsedEpisodes.append(episode)
                        episodeCount += 1
                    }
                    importedItems += 1
                case .unknown:
                    parsedMovies.append(entry.media)
                    importedItems += 1
                    mediaIds.append(entry.media.id)
                }
            }
        }

        let allShows = Array(tvShows.values)
        try await mediaRepository.upsertAllMedia(parsedMovies + allShows)
        if let episodeRepository, !parsedEpisodes.isEmpty {
            try await episodeRepository.upsertEpisodes(parsedEpisodes)
        }

        return LibraryScanResult(
            scannedFiles: scannedFiles,
            importedItems: importedItems,
            movieCount: movieCount,
            tvShowCount: allShows.count,
            episodeCount: episodeCount,
            missingFolders: missingFolders,
            mediaIds: mediaIds
        )
    }
}
