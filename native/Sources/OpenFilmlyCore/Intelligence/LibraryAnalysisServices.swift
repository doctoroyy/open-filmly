import Foundation

// MARK: - 片库健康体检服务

public struct LibraryHealthIssue: Identifiable, Equatable, Sendable {
    public let id: String
    public let mediaId: String
    public let title: String
    public let category: String
    public let severity: String
    public let detail: String

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        title: String,
        category: String,
        severity: String,
        detail: String
    ) {
        self.id = id
        self.mediaId = mediaId
        self.title = title
        self.category = category
        self.severity = severity
        self.detail = detail
    }
}

public struct LibraryHealthReport: Equatable, Sendable {
    public let totalItems: Int
    public let issues: [LibraryHealthIssue]
    public let duplicateCount: Int
    public let missingPosterCount: Int
    public let dirtyTitleCount: Int
    public let unmatchedTmdbCount: Int

    public init(
        totalItems: Int,
        issues: [LibraryHealthIssue],
        duplicateCount: Int,
        missingPosterCount: Int,
        dirtyTitleCount: Int,
        unmatchedTmdbCount: Int
    ) {
        self.totalItems = totalItems
        self.issues = issues
        self.duplicateCount = duplicateCount
        self.missingPosterCount = missingPosterCount
        self.dirtyTitleCount = dirtyTitleCount
        self.unmatchedTmdbCount = unmatchedTmdbCount
    }
}

/// 巡检片库中的重复条目、缺失海报、未刮削项目与脏文件名。
public final class LibraryHealthService: Sendable {
    private let mediaRepository: MediaRepository

    public init(mediaRepository: MediaRepository) {
        self.mediaRepository = mediaRepository
    }

    public func audit() async throws -> LibraryHealthReport {
        let items = try await mediaRepository.fetchAllMedia()
        var issues: [LibraryHealthIssue] = []
        var seenKey: [String: Media] = [:]
        var duplicateCount = 0
        var missingPosterCount = 0
        var dirtyTitleCount = 0
        var unmatchedTmdbCount = 0

        for item in items {
            let canonicalKey = "\(TitleCleanup.cleanTitle(item.title).lowercased())|\(item.year)|\(item.type.rawValue)"
            if let existing = seenKey[canonicalKey], existing.id != item.id {
                duplicateCount += 1
                issues.append(
                    LibraryHealthIssue(
                        mediaId: item.id,
                        title: item.title,
                        category: "duplicate",
                        severity: "warning",
                        detail: "与《\(existing.title)》(\(existing.path)) 疑似重复入库"
                    )
                )
            } else {
                seenKey[canonicalKey] = item
            }

            if (item.posterPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                missingPosterCount += 1
                issues.append(
                    LibraryHealthIssue(
                        mediaId: item.id,
                        title: item.title,
                        category: "missing_poster",
                        severity: "info",
                        detail: "缺少海报封面，建议执行 TMDB 元数据同步"
                    )
                )
            }

            if item.tmdbId == nil {
                unmatchedTmdbCount += 1
            }

            if TitleCleanup.titleLooksDirty(item.title) {
                dirtyTitleCount += 1
                issues.append(
                    LibraryHealthIssue(
                        mediaId: item.id,
                        title: item.title,
                        category: "dirty_title",
                        severity: "warning",
                        detail: "标题仍包含编码/发布组噪声，可整理为「\(TitleCleanup.cleanTitle(item.title))」"
                    )
                )
            }
        }

        return LibraryHealthReport(
            totalItems: items.count,
            issues: issues,
            duplicateCount: duplicateCount,
            missingPosterCount: missingPosterCount,
            dirtyTitleCount: dirtyTitleCount,
            unmatchedTmdbCount: unmatchedTmdbCount
        )
    }
}

// MARK: - AI 智能命名服务

public struct MediaNameRecognition: Equatable, Sendable {
    public let cleanTitle: String
    public let mediaType: MediaType
    public let year: String?
    public let confidence: Double

    public init(cleanTitle: String, mediaType: MediaType, year: String? = nil, confidence: Double) {
        self.cleanTitle = cleanTitle
        self.mediaType = mediaType
        self.year = year
        self.confidence = confidence
    }
}

/// 媒体智能重命名规划器（优先使用 LLM 进行模糊译名识别，离线/未解锁时无缝降级至本地清洗规则）。
public final class MediaNamingService: Sendable {
    private let mediaRepository: MediaRepository

    public init(mediaRepository: MediaRepository) {
        self.mediaRepository = mediaRepository
    }

    public func suggestTitle(
        filename: String,
        llmClient: LlmClient? = nil,
        isEntitled: Bool = true
    ) async -> MediaNameRecognition {
        let localTitle = TitleCleanup.cleanTitle(filename)
        let localYear = TitleCleanup.extractYear(from: filename)
        let localType: MediaType = TitleCleanup.extractSeasonEpisode(from: filename) != nil ? .tv : .movie

        guard isEntitled, let llmClient else {
            return MediaNameRecognition(
                cleanTitle: localTitle,
                mediaType: localType,
                year: localYear.isEmpty ? nil : localYear,
                confidence: 0.78
            )
        }

        let prompt = """
        分析影视文件名，返回 JSON：{"cleanTitle":"正式片名","mediaType":"movie|tv","year":"年份或空","confidence":0.95}
        文件名：\(filename)
        """
        let req = LlmRequest(
            messages: [LlmMessage(role: .user, text: prompt)],
            temperature: 0.1,
            maxOutputTokens: 160,
            jsonMode: true
        )
        if let resp = try? await llmClient.complete(req),
           let data = resp.text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let title = obj["cleanTitle"] as? String,
           !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return MediaNameRecognition(
                cleanTitle: title.trimmingCharacters(in: .whitespacesAndNewlines),
                mediaType: MediaType.fromRaw(obj["mediaType"] as? String),
                year: obj["year"] as? String,
                confidence: (obj["confidence"] as? Double) ?? 0.9
            )
        }

        return MediaNameRecognition(
            cleanTitle: localTitle,
            mediaType: localType,
            year: localYear.isEmpty ? nil : localYear,
            confidence: 0.78
        )
    }

    public func buildRenamePreviewItems() async throws -> [AgentPreviewItem] {
        let items = try await mediaRepository.fetchAllMedia()
        var previews: [AgentPreviewItem] = []
        for item in items {
            let cleaned = TitleCleanup.cleanTitle(item.title)
            if cleaned != item.title && !cleaned.isEmpty {
                previews.append(
                    AgentPreviewItem(
                        mediaId: item.id,
                        title: item.title,
                        action: "rename_title",
                        beforeValue: item.title,
                        afterValue: cleaned,
                        confidence: 0.92,
                        selected: true,
                        riskLevel: "low"
                    )
                )
            }
        }
        return previews
    }
}

// MARK: - 个人观影记忆画像服务

public struct PersonalMemoryProfile: Equatable, Sendable {
    public let totalWatchEvents: Int
    public let completedCount: Int
    public let skipIntroCount: Int
    public let favoriteGenres: [String]
    public let summaryText: String

    public init(
        totalWatchEvents: Int,
        completedCount: Int,
        skipIntroCount: Int,
        favoriteGenres: [String],
        summaryText: String
    ) {
        self.totalWatchEvents = totalWatchEvents
        self.completedCount = completedCount
        self.skipIntroCount = skipIntroCount
        self.favoriteGenres = favoriteGenres
        self.summaryText = summaryText
    }
}

/// 聚合观影行为与收藏记录，凝练个人观影记忆标签并持久化摘要。
public final class PersonalMemoryService: Sendable {
    private let mediaRepository: MediaRepository
    private let intelligenceStore: IntelligenceStore

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
    }

    public func refreshProfile() async throws -> PersonalMemoryProfile {
        let events = try await intelligenceStore.watchEvents.fetchRecent(limit: 200)
        let allMedia = try await mediaRepository.fetchAllMedia()
        let mediaById = Dictionary(uniqueKeysWithValues: allMedia.map { ($0.id, $0) })

        var genreCounts: [String: Int] = [:]
        var completedCount = 0
        var skipIntroCount = 0

        for media in allMedia where media.isFavorite {
            for g in media.genres {
                genreCounts[g, default: 0] += 3
            }
        }

        for event in events {
            if event.kind == .completed { completedCount += 1 }
            if event.kind == .skippedIntro { skipIntroCount += 1 }
            if let media = mediaById[event.mediaId] {
                for g in media.genres {
                    genreCounts[g, default: 0] += 1
                }
            }
        }

        let topGenres = genreCounts
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map(\.key)

        let genreDesc = topGenres.isEmpty ? "多元题材" : topGenres.joined(separator: "、")
        let skipDesc = skipIntroCount > 0 ? "习惯快速跳过片头" : "偏好完整片头氛围"
        let summary = "偏爱「\(genreDesc)」题材，累计记录 \(events.count) 次观影事件（完播 \(completedCount) 部），\(skipDesc)。"

        try await intelligenceStore.memoryNotes.upsertNote(key: "viewer_taste_summary", summary: summary)
        if !topGenres.isEmpty {
            try await intelligenceStore.memoryNotes.upsertNote(key: "top_genres", summary: genreDesc)
        }

        return PersonalMemoryProfile(
            totalWatchEvents: events.count,
            completedCount: completedCount,
            skipIntroCount: skipIntroCount,
            favoriteGenres: topGenres,
            summaryText: summary
        )
    }
}

// MARK: - 智能合集服务

/// 根据自然语言/规则条件聚合片库影片，生成持久化 [SmartCollection]。
public final class SmartCollectionService: Sendable {
    private let mediaRepository: MediaRepository
    private let intelligenceStore: IntelligenceStore

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
    }

    @discardableResult
    public func createOrUpdateCollection(name: String, query: String, isPinned: Bool = false) async throws -> SmartCollection {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = normalizedQuery.lowercased().split(separator: " ").map(String.init)
        let allMedia = try await mediaRepository.fetchAllMedia()
        let profiles = Dictionary(
            uniqueKeysWithValues: (try await intelligenceStore.technicalProfiles.fetchAll()).map { ($0.mediaId, $0) }
        )

        var matchedIds: [String] = []
        for media in allMedia {
            let profile = profiles[media.id]
            let blob = [
                media.title,
                media.year,
                media.genres.joined(separator: " "),
                media.overview ?? "",
                media.path,
                profile?.resolutionLabel ?? "",
                profile?.videoCodec ?? "",
                profile?.isHdr == true ? "hdr" : "",
                (Double(media.rating ?? "") ?? 0) >= 8.0 ? "高分" : "",
                media.isFavorite ? "收藏 favorite" : "",
            ].joined(separator: " ").lowercased()

            let matchedAll = tokens.isEmpty || tokens.allSatisfy { token in
                blob.contains(token)
            }
            if matchedAll {
                matchedIds.append(media.id)
            }
        }

        let collection = SmartCollection(
            name: name,
            description: "基于条件「\(normalizedQuery)」自动聚合 \(matchedIds.count) 部作品",
            query: normalizedQuery,
            mediaIds: matchedIds,
            isPinned: isPinned
        )
        try await intelligenceStore.smartCollections.upsert(collection)
        return collection
    }
}

// MARK: - 播放技术规格与兼容性探测服务

public enum PlaybackCompatibilityService {
    /// 依据容器格式、路径编码标识与文件头特征，推断硬件解码与直放兼容等级。
    public static func analyze(media: Media, episode: Episode? = nil) -> MediaTechnicalProfile {
        let rawPath = episode?.fullPath ?? episode?.path ?? media.fullPath ?? media.path
        let lower = rawPath.lowercased()
        let ext = URL(fileURLWithPath: rawPath).pathExtension.lowercased()
        let container = ext.isEmpty ? "mp4" : ext

        let videoCodec: String
        if lower.contains("av1") {
            videoCodec = "av1"
        } else if lower.contains("x265") || lower.contains("h265") || lower.contains("hevc") {
            videoCodec = "hevc"
        } else {
            videoCodec = "h264"
        }

        let audioCodec: String
        if lower.contains("truehd") || lower.contains("atmos") {
            audioCodec = "truehd"
        } else if lower.contains("dts") {
            audioCodec = "dts"
        } else if lower.contains("eac3") || lower.contains("ddp") {
            audioCodec = "eac3"
        } else if lower.contains("flac") {
            audioCodec = "flac"
        } else {
            audioCodec = "aac"
        }

        let (width, height): (Int, Int)
        if lower.contains("2160p") || lower.contains("4k") || lower.contains("uhd") {
            (width, height) = (3840, 2160)
        } else if lower.contains("1080p") {
            (width, height) = (1920, 1080)
        } else if lower.contains("720p") {
            (width, height) = (1280, 720)
        } else {
            (width, height) = (1920, 1080)
        }

        let isHdr = lower.contains("hdr") || lower.contains("dovi") || lower.contains("dolby.vision")
        let hdrFormat: String? = lower.contains("dovi") ? "Dolby Vision" : (isHdr ? "HDR10" : nil)
        let bitDepth = (isHdr || lower.contains("10bit")) ? 10 : 8

        let level: String
        let notes: String?
        if container == "mkv" || container == "avi" || audioCodec == "truehd" || audioCodec == "dts" {
            level = "vlc_recommended"
            notes = "容器或无损音轨更适合由 VLCKit 内核硬件直解播放"
        } else {
            level = "direct_play"
            notes = "完美匹配 AVFoundation 系统硬件直放管线"
        }

        var fileSize: Int64 = 0
        if !rawPath.hasPrefix("http"), !rawPath.hasPrefix("smb://"),
           let attrs = try? FileManager.default.attributesOfItem(atPath: rawPath),
           let sizeNum = attrs[.size] as? NSNumber {
            fileSize = sizeNum.int64Value
        }

        return MediaTechnicalProfile(
            mediaId: media.id,
            container: container,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            width: width,
            height: height,
            bitDepth: bitDepth,
            isHdr: isHdr,
            hdrFormat: hdrFormat,
            audioChannels: (audioCodec == "truehd" || audioCodec == "dts" || audioCodec == "eac3") ? 6 : 2,
            fileSizeBytes: fileSize,
            durationMs: 0,
            subtitleStreams: [],
            compatibilityLevel: level,
            notes: notes
        )
    }
}
