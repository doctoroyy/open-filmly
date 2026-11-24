import CryptoKit
import Foundation

// MARK: - 字幕文件解析与入库

/// 将 `.srt` / `.vtt` / `.ass` / `.ssa` 字幕内容解析为标准化时间轴片段，并写入 [TranscriptRepository]。
public final class SubtitleIngestService: Sendable {
    private let transcripts: TranscriptRepository

    public init(transcripts: TranscriptRepository) {
        self.transcripts = transcripts
    }

    public func ingestFile(
        mediaId: String,
        episodeId: String? = nil,
        fileURL: URL,
        language: String = "zh-CN"
    ) async throws -> [TranscriptSegment] {
        let data = try Data(contentsOf: fileURL)
        let text = SubtitleTextNormalizer.decodeToString(data)
        let ext = fileURL.pathExtension.lowercased()
        let segments = Self.parse(
            text: text,
            format: ext,
            mediaId: mediaId,
            episodeId: episodeId,
            language: language
        )
        try await transcripts.replaceSegments(mediaId: mediaId, segments: segments)
        return segments
    }

    public func ingestRaw(
        mediaId: String,
        episodeId: String? = nil,
        rawText: String,
        format: String = "srt",
        language: String = "zh-CN"
    ) async throws -> [TranscriptSegment] {
        let segments = Self.parse(
            text: rawText,
            format: format,
            mediaId: mediaId,
            episodeId: episodeId,
            language: language
        )
        try await transcripts.replaceSegments(mediaId: mediaId, segments: segments)
        return segments
    }

    /// 纯静态时间轴解析器（支持 SRT、VTT、ASS/SSA）。
    public static func parse(
        text: String,
        format: String,
        mediaId: String,
        episodeId: String? = nil,
        language: String = "zh-CN"
    ) -> [TranscriptSegment] {
        switch format.lowercased() {
        case "ass", "ssa":
            return parseAss(text: text, mediaId: mediaId, episodeId: episodeId, language: language)
        default:
            return parseSrtOrVtt(text: text, mediaId: mediaId, episodeId: episodeId, language: language)
        }
    }

    private static func parseSrtOrVtt(
        text: String,
        mediaId: String,
        episodeId: String?,
        language: String
    ) -> [TranscriptSegment] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var result: [TranscriptSegment] = []

        for block in blocks {
            let lines = block
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            if lines.first?.uppercased().hasPrefix("WEBVTT") == true { continue }

            guard let timeLineIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timeParts = lines[timeLineIdx].components(separatedBy: "-->")
            guard timeParts.count == 2,
                  let startMs = parseTimestampMs(timeParts[0]),
                  let endMs = parseTimestampMs(timeParts[1]) else {
                continue
            }
            let bodyLines = lines[(timeLineIdx + 1)...]
                .map { stripMarkup($0) }
                .filter { !$0.isEmpty }
            let joinedText = bodyLines.joined(separator: " ")
            guard !joinedText.isEmpty else { continue }

            let seq = result.count
            result.append(
                TranscriptSegment(
                    id: "\(mediaId)-sub-\(seq)",
                    mediaId: mediaId,
                    episodeId: episodeId,
                    sequence: seq,
                    startMs: startMs,
                    endMs: max(startMs, endMs),
                    text: joinedText,
                    language: language
                )
            )
        }
        return result
    }

    private static func parseAss(
        text: String,
        mediaId: String,
        episodeId: String?,
        language: String
    ) -> [TranscriptSegment] {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        var result: [TranscriptSegment] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("dialogue:") else { continue }
            let body = String(trimmed.dropFirst("dialogue:".count)).trimmingCharacters(in: .whitespaces)
            let cols = body.split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 10,
                  let startMs = parseTimestampMs(cols[1]),
                  let endMs = parseTimestampMs(cols[2]) else {
                continue
            }
            let cleanText = stripAssOverrides(cols[9])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanText.isEmpty else { continue }

            let seq = result.count
            let speaker = cols[4].trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(
                TranscriptSegment(
                    id: "\(mediaId)-ass-\(seq)",
                    mediaId: mediaId,
                    episodeId: episodeId,
                    sequence: seq,
                    startMs: startMs,
                    endMs: max(startMs, endMs),
                    text: cleanText,
                    language: language,
                    speaker: speaker.isEmpty ? nil : speaker
                )
            )
        }
        return result
    }

    /// 兼容 `00:01:23,456`、`00:01:23.456`、`0:01:23.45` (ASS 厘秒) 与 `01:23.456` (VTT)。
    public static func parseTimestampMs(_ raw: String) -> Int? {
        let clean = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespaces)
            .first ?? ""
        let commaSplit = clean.replacingOccurrences(of: ",", with: ".")
        let dotParts = commaSplit.split(separator: ".", maxSplits: 1).map(String.init)
        let hmsParts = dotParts[0].split(separator: ":").compactMap { Int($0) }

        let baseSeconds: Int
        switch hmsParts.count {
        case 3:
            baseSeconds = hmsParts[0] * 3600 + hmsParts[1] * 60 + hmsParts[2]
        case 2:
            baseSeconds = hmsParts[0] * 60 + hmsParts[1]
        default:
            return nil
        }

        var ms = 0
        if dotParts.count == 2 {
            let frac = dotParts[1]
            if frac.count == 2, let cs = Int(frac) {
                ms = cs * 10
            } else if frac.count >= 3, let val = Int(frac.prefix(3)) {
                ms = val
            } else if frac.count == 1, let ds = Int(frac) {
                ms = ds * 100
            }
        }
        return baseSeconds * 1000 + ms
    }

    private static func stripMarkup(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripAssOverrides(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\N", with: " ")
            .replacingOccurrences(of: "\\n", with: " ")
    }
}

// MARK: - 剧情结构与片头片尾分段探测

/// 基于字幕时间分布、关键词特征识别片头（intro）、前情提要（recap）、演职员表（credits）及正片章节。
public enum ContentSegmentService {
    public static func detectSegments(
        media: Media,
        transcripts: [TranscriptSegment],
        durationMs: Int
    ) -> [ContentSegment] {
        var segments: [ContentSegment] = []
        let safeDuration = max(durationMs, (transcripts.last?.endMs ?? 0) + 120_000)

        // 1. 前情提要识别（前 90 秒匹配提示词）
        if let recapHit = transcripts.first(where: {
            $0.startMs <= 90_000 && ($0.text.contains("前情提要") || $0.text.lowercased().contains("previously on"))
        }) {
            segments.append(
                ContentSegment(
                    id: "\(media.id)-recap",
                    mediaId: media.id,
                    kind: "recap",
                    startMs: max(0, recapHit.startMs),
                    endMs: min(90_000, recapHit.endMs + 25_000),
                    confidence: 0.88,
                    title: "前情提要",
                    summary: recapHit.text,
                    spoilerLevel: 0
                )
            )
        }

        // 2. 片头识别（音乐符号或首轮长对话空白前区间）
        if media.type == .tv || transcripts.contains(where: {
            $0.startMs < 240_000 && ($0.text.contains("主题曲") || $0.text.contains("♪") || $0.text.contains("Opening"))
        }) {
            let introStart = 5_000
            let introEnd = min(95_000, max(35_000, safeDuration / 10))
            if introEnd > introStart {
                segments.append(
                    ContentSegment(
                        id: "\(media.id)-intro",
                        mediaId: media.id,
                        kind: "intro",
                        startMs: introStart,
                        endMs: introEnd,
                        confidence: 0.78,
                        title: "片头曲",
                        summary: "自动探测的片头区间",
                        spoilerLevel: 0
                    )
                )
            }
        }

        // 3. 按剧透安全递增为字幕聚类正片场景段落
        if !transcripts.isEmpty {
            let bucketCount = max(1, min(6, transcripts.count / 2 + 1))
            let chunkSize = max(1, transcripts.count / bucketCount)
            var index = 0
            var sceneIdx = 1
            while index < transcripts.count {
                let endIndex = min(transcripts.count, index + chunkSize)
                let slice = Array(transcripts[index..<endIndex])
                if let first = slice.first, let last = slice.last {
                    let progressRatio = Double(last.startMs) / Double(max(1, safeDuration))
                    let spoiler = progressRatio >= 0.7 ? 2 : (progressRatio >= 0.35 ? 1 : 0)
                    let snippet = slice.prefix(2).map(\.text).joined(separator: " ")
                    segments.append(
                        ContentSegment(
                            id: "\(media.id)-scene-\(sceneIdx)",
                            mediaId: media.id,
                            kind: "scene",
                            startMs: first.startMs,
                            endMs: last.endMs,
                            confidence: 0.85,
                            title: "\(media.title) · 片段 \(sceneIdx)",
                            summary: snippet,
                            spoilerLevel: spoiler
                        )
                    )
                    sceneIdx += 1
                }
                index = endIndex
            }
        }

        // 4. 片尾演职员表探测
        if safeDuration > 300_000 {
            let tailMarker = transcripts.last(where: {
                $0.startMs > Int(Double(safeDuration) * 0.8)
                    && ($0.text.contains("演职员") || $0.text.contains("导演") || $0.text.lowercased().contains("directed by"))
            })
            let creditsStart = tailMarker?.startMs ?? Int(Double(safeDuration) * 0.93)
            if creditsStart < safeDuration {
                segments.append(
                    ContentSegment(
                        id: "\(media.id)-credits",
                        mediaId: media.id,
                        kind: "credits",
                        startMs: creditsStart,
                        endMs: safeDuration,
                        confidence: tailMarker != nil ? 0.9 : 0.72,
                        title: "片尾演职员表",
                        summary: "可自动跳转至下一集或片尾彩蛋前",
                        spoilerLevel: 2
                    )
                )
            }
        }

        return segments
    }
}

// MARK: - 确定性本地中文 + 英文特征哈希向量生成器

/// 零网络依赖本地语义嵌入引擎：对中文二元组（Bigram）与拉丁词干进行 L2 归一化特征哈希投影。
public enum LocalEmbeddingService {
    public static let dimensions = 128

    public static func embed(_ text: String) -> [Double] {
        var vector = [Double](repeating: 0, count: dimensions)
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return vector }

        for token in tokens {
            let hash = stableHash64(token)
            let bucket = Int(hash % UInt64(dimensions))
            let sign: Double = ((hash >> 63) == 0) ? 1.0 : -1.0
            vector[bucket] += sign
        }

        let norm = sqrt(vector.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { return vector }
        return vector.map { $0 / norm }
    }

    public static func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var dot = 0.0
        var normA = 0.0
        var normB = 0.0
        for i in 0..<count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        return denom > 0 ? (dot / denom) : 0
    }

    private static func tokenize(_ text: String) -> [String] {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return [] }

        var tokens: [String] = []
        // 拉丁/数字词切分
        let latinWords = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        tokens.append(contentsOf: latinWords)

        // 中文字符单字 + 相邻二元组切分，显著提升中文口语检索召回率
        let cjkChars = lower.unicodeScalars.filter {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }.map(String.init)
        tokens.append(contentsOf: cjkChars)
        if cjkChars.count >= 2 {
            for i in 0..<(cjkChars.count - 1) {
                tokens.append(cjkChars[i] + cjkChars[i + 1])
            }
        }
        return tokens
    }

    private static func stableHash64(_ value: String) -> UInt64 {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.withUnsafeBytes { ptr in
            ptr.loadUnaligned(as: UInt64.self)
        }
    }
}

// MARK: - 媒体库全量 / 单项 AI 索引构建器

public struct IndexingSummary: Equatable, Sendable {
    public let indexedMediaCount: Int
    public let totalTranscripts: Int
    public let totalSegments: Int
    public let totalEmbeddings: Int

    public init(indexedMediaCount: Int, totalTranscripts: Int, totalSegments: Int, totalEmbeddings: Int) {
        self.indexedMediaCount = indexedMediaCount
        self.totalTranscripts = totalTranscripts
        self.totalSegments = totalSegments
        self.totalEmbeddings = totalEmbeddings
    }
}

/// 编排单个或全库媒体的字幕读取、结构分析、向量构建及兼容性画像写入。
public final class LibraryIntelligenceIndexer: Sendable {
    private let mediaRepository: MediaRepository
    private let intelligenceStore: IntelligenceStore
    private let subtitleIngestor: SubtitleIngestService

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
        self.subtitleIngestor = SubtitleIngestService(transcripts: intelligenceStore.transcripts)
    }

    public func indexAllMedia(progressHandler: (@Sendable (Double, String) -> Void)? = nil) async throws -> IndexingSummary {
        let all = try await mediaRepository.fetchAllMedia()
        let job = AiJob(
            taskType: .indexLibrary,
            status: .running,
            progress: 0,
            message: "开始为 \(all.count) 部作品构建 AI 索引"
        )
        try await intelligenceStore.jobs.upsert(job)

        var totalTranscripts = 0
        var totalSegments = 0
        var totalEmbeddings = 0

        for (idx, item) in all.enumerated() {
            let outcome = try await indexMedia(item)
            totalTranscripts += outcome.transcripts
            totalSegments += outcome.segments
            totalEmbeddings += outcome.embeddings

            let fraction = Double(idx + 1) / Double(max(1, all.count))
            progressHandler?(fraction, "已索引：\(item.title)")
            var updatedJob = job
            updatedJob.progress = fraction
            updatedJob.message = "已索引：\(item.title)"
            updatedJob.updatedAt = Date()
            try await intelligenceStore.jobs.upsert(updatedJob)
        }

        var finishedJob = job
        finishedJob.status = .completed
        finishedJob.progress = 1.0
        finishedJob.message = "完成 \(all.count) 部作品智能索引"
        finishedJob.updatedAt = Date()
        try await intelligenceStore.jobs.upsert(finishedJob)

        return IndexingSummary(
            indexedMediaCount: all.count,
            totalTranscripts: totalTranscripts,
            totalSegments: totalSegments,
            totalEmbeddings: totalEmbeddings
        )
    }

    @discardableResult
    public func indexMedia(_ media: Media) async throws -> (transcripts: Int, segments: Int, embeddings: Int) {
        // 1. 先检查数据库已有字幕或同级磁盘外挂字幕
        var segments = try await intelligenceStore.transcripts.fetchSegments(mediaId: media.id)
        if segments.isEmpty {
            let sidecars = ExternalSubtitleFinder.findForLocalVideo(media.fullPath ?? media.path)
            if let preferred = sidecars.first {
                segments = try await subtitleIngestor.ingestFile(
                    mediaId: media.id,
                    fileURL: URL(fileURLWithPath: preferred.path),
                    language: preferred.languageHint ?? "zh-CN"
                )
            }
        }

        // 2. 结构段落识别
        let profile = PlaybackCompatibilityService.analyze(media: media)
        try await intelligenceStore.technicalProfiles.upsert(profile)

        let contentSegs = ContentSegmentService.detectSegments(
            media: media,
            transcripts: segments,
            durationMs: profile.durationMs
        )
        try await intelligenceStore.contentSegments.replaceSegments(mediaId: media.id, segments: contentSegs)

        // 3. 构建片名 + 简介 + 字幕向量索引
        var embeddings: [EmbeddingItem] = []
        let overviewBlob = [media.title, media.year, media.genres.joined(separator: " "), media.overview ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        if !overviewBlob.isEmpty {
            embeddings.append(
                EmbeddingItem(
                    id: "\(media.id)-emb-meta",
                    mediaId: media.id,
                    text: overviewBlob,
                    vector: LocalEmbeddingService.embed(overviewBlob)
                )
            )
        }
        for sub in segments {
            embeddings.append(
                EmbeddingItem(
                    id: "\(media.id)-emb-\(sub.sequence)",
                    mediaId: media.id,
                    segmentId: sub.id,
                    text: sub.text,
                    vector: LocalEmbeddingService.embed(sub.text)
                )
            )
        }
        try await intelligenceStore.embeddings.replaceEmbeddings(mediaId: media.id, items: embeddings)

        // 4. 更新资产状态
        let asset = IntelligenceAsset(
            id: "asset-\(media.id)",
            mediaId: media.id,
            sourceType: segments.isEmpty ? "metadata" : "subtitle+metadata",
            transcriptCount: segments.count,
            segmentCount: contentSegs.count,
            embeddingCount: embeddings.count,
            status: "ready"
        )
        try await intelligenceStore.assets.upsert(asset)

        return (segments.count, contentSegs.count, embeddings.count)
    }
}
