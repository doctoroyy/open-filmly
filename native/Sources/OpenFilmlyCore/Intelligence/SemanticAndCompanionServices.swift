import Foundation

// MARK: - Ask Filmly 混合语义检索服务

/// 基于本地 FTS + 字幕向量相似度 + 可选远端 LLM 汇总的 Ask Filmly 语义搜索引擎。
public final class SemanticSearchService: Sendable {
    private let mediaRepository: MediaRepository
    private let intelligenceStore: IntelligenceStore

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
    }

    public func ask(
        query: String,
        llmClient: LlmClient? = nil,
        isEntitled: Bool = true,
        limit: Int = 8
    ) async throws -> AskFilmlyResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AskFilmlyResult(query: query, answer: "请输入你想检索的台词、剧情描述或作品关键词。")
        }

        let queryVector = LocalEmbeddingService.embed(trimmed)
        let allMedia = try await mediaRepository.fetchAllMedia()
        let mediaById = Dictionary(uniqueKeysWithValues: allMedia.map { ($0.id, $0) })

        // 1. FTS / LIKE 媒体标题匹配
        let keywordMatches = try await mediaRepository.searchMedia(query: trimmed, limit: limit)
        var scoresByMediaId: [String: Double] = [:]
        var citations: [Citation] = []
        var seenCitationKeys: Set<String> = []

        for (index, item) in keywordMatches.enumerated() {
            let boost = 0.9 - Double(index) * 0.05
            scoresByMediaId[item.id, default: 0] += boost
            let excerpt = item.overview?.isEmpty == false ? item.overview! : "\(item.title)（\(item.year)）"
            let citKey = "\(item.id)|meta"
            if seenCitationKeys.insert(citKey).inserted {
                citations.append(
                    Citation(mediaId: item.id, title: item.title, excerpt: excerpt, score: boost)
                )
            }
        }

        // 2. 字幕关键词直查
        let directSubs = try await intelligenceStore.transcripts.searchText(trimmed, limit: limit)
        for seg in directSubs {
            guard let media = mediaById[seg.mediaId] else { continue }
            scoresByMediaId[seg.mediaId, default: 0] += 1.0
            let key = "\(seg.mediaId)|\(seg.id)"
            if seenCitationKeys.insert(key).inserted {
                citations.append(
                    Citation(
                        mediaId: seg.mediaId,
                        title: media.title,
                        episodeId: seg.episodeId,
                        timestampMs: seg.startMs,
                        excerpt: "[\(seg.timeLabel)] \(seg.text)",
                        score: 0.98
                    )
                )
            }
        }

        // 3. 向量余弦相似度补充召回
        let allEmbeddings = try await intelligenceStore.embeddings.fetchAll()
        let rankedVectors = allEmbeddings.map { item -> (EmbeddingItem, Double) in
            (item, LocalEmbeddingService.cosineSimilarity(queryVector, item.vector))
        }
        .filter { $0.1 >= 0.15 }
        .sorted { $0.1 > $1.1 }

        for (item, sim) in rankedVectors.prefix(limit) {
            guard let media = mediaById[item.mediaId] else { continue }
            scoresByMediaId[item.mediaId, default: 0] += sim
            let key = "\(item.mediaId)|\(item.segmentId ?? item.id)"
            if seenCitationKeys.insert(key).inserted {
                var timestamp: Int?
                if let segId = item.segmentId {
                    let mediaSegs = try? await intelligenceStore.transcripts.fetchSegments(mediaId: item.mediaId)
                    timestamp = mediaSegs?.first(where: { $0.id == segId })?.startMs
                }
                citations.append(
                    Citation(
                        mediaId: item.mediaId,
                        title: media.title,
                        timestampMs: timestamp,
                        excerpt: item.text,
                        score: sim
                    )
                )
            }
        }

        citations.sort { $0.score > $1.score }
        let topCitations = Array(citations.prefix(limit))
        let matchedIds = scoresByMediaId
            .sorted { $0.value > $1.value }
            .map(\.key)

        // 4. 若用户已解锁且配置了可用 LLM，则基于检索引用合成自然语言答案
        if isEntitled, let llmClient, !topCitations.isEmpty {
            let evidenceContext = topCitations.enumerated().map { idx, c in
                let ts = c.timestampMs.map { " @ \(PlaybackProgress.formatClock(milliseconds: $0))" } ?? ""
                return "[\(idx + 1)] 《\(c.title)》\(ts)：\(c.excerpt)"
            }.joined(separator: "\n")

            let req = LlmRequest(
                messages: [
                    LlmMessage(role: .system, text: "你是 Open Filmly 智能影视管家。仅根据提供的片库引用证据回答用户问题，严禁编造片库中不存在的作品或台词，回答末尾保留引用编号。"),
                    LlmMessage(role: .user, text: "问题：\(trimmed)\n\n检索到的片库证据：\n\(evidenceContext)"),
                ],
                temperature: 0.2,
                maxOutputTokens: 512
            )
            if let resp = try? await llmClient.complete(req), !resp.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return AskFilmlyResult(
                    query: trimmed,
                    answer: resp.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    citations: topCitations,
                    matchedMediaIds: matchedIds,
                    usedRemoteLlm: true
                )
            }
        }

        let summary: String
        if topCitations.isEmpty {
            summary = "在当前片库索引中未找到与「\(trimmed)」高度匹配的作品或字幕片段，可尝试构建 AI 索引后重试。"
        } else {
            let lines = topCitations.prefix(4).map { cit in
                if let ts = cit.timestampMs {
                    return "• 《\(cit.title)》(\(PlaybackProgress.formatClock(milliseconds: ts)))：\(cit.excerpt)"
                }
                return "• 《\(cit.title)》：\(cit.excerpt)"
            }
            summary = "为你从本地片库定位到 \(matchedIds.count) 部相关作品：\n" + lines.joined(separator: "\n")
        }

        return AskFilmlyResult(
            query: trimmed,
            answer: summary,
            citations: topCitations,
            matchedMediaIds: matchedIds,
            usedRemoteLlm: false
        )
    }
}

// MARK: - 防剧透伴看守卫服务

/// 强制以当前播放位置为硬截止线过滤未来字幕与剧情片段，保障零剧透伴看问答体验。
public final class SpoilerGuardService: Sendable {
    private let intelligenceStore: IntelligenceStore

    public init(intelligenceStore: IntelligenceStore) {
        self.intelligenceStore = intelligenceStore
    }

    public func askCompanion(
        media: Media,
        question: String,
        currentPositionMs: Int,
        durationMs: Int,
        spoilerFreeEnabled: Bool = true,
        llmClient: LlmClient? = nil
    ) async throws -> CompanionResponse {
        let allTranscripts = try await intelligenceStore.transcripts.fetchSegments(mediaId: media.id)
        let allContentSegments = try await intelligenceStore.contentSegments.fetchSegments(mediaId: media.id)

        let effectiveCutoffMs: Int? = spoilerFreeEnabled ? max(0, currentPositionMs) : nil
        let safeTranscripts: [TranscriptSegment]
        let filteredCount: Int

        if let cutoff = effectiveCutoffMs {
            let allowed = allTranscripts.filter { $0.startMs <= cutoff }
            let blockedSegs = allContentSegments.filter { $0.startMs > cutoff }
            safeTranscripts = allowed
            filteredCount = (allTranscripts.count - allowed.count) + blockedSegs.count
        } else {
            safeTranscripts = allTranscripts
            filteredCount = 0
        }

        let safeFraction: Double
        if durationMs > 0 {
            safeFraction = min(1.0, max(0.0, Double(currentPositionMs) / Double(durationMs)))
        } else {
            safeFraction = spoilerFreeEnabled ? 0.0 : 1.0
        }

        // 在允许窗口内进行匹配排序
        let qVec = LocalEmbeddingService.embed(question)
        let scoredSubs = safeTranscripts.map { seg -> (TranscriptSegment, Double) in
            let sim = LocalEmbeddingService.cosineSimilarity(qVec, LocalEmbeddingService.embed(seg.text))
            return (seg, sim)
        }
        .sorted { lhs, rhs in
            if abs(lhs.1 - rhs.1) > 0.05 { return lhs.1 > rhs.1 }
            return lhs.0.startMs > rhs.0.startMs
        }

        let citations = scoredSubs.prefix(4).map { seg, score in
            Citation(
                mediaId: media.id,
                title: media.title,
                episodeId: seg.episodeId,
                timestampMs: seg.startMs,
                excerpt: seg.text,
                score: score
            )
        }

        let contextText = citations.map {
            "[\(PlaybackProgress.formatClock(milliseconds: $0.timestampMs ?? 0))] \($0.excerpt)"
        }.joined(separator: "\n")

        if let llmClient {
            let guardRule = spoilerFreeEnabled
                ? "严格禁止剧透：只能依据下方已观看至 \(PlaybackProgress.formatClock(milliseconds: currentPositionMs)) 前的情节作答，任何后续反转或结局均不得暗示或透露。"
                : "用户已允许自由讨论全片剧情。"
            let req = LlmRequest(
                messages: [
                    LlmMessage(role: .system, text: "你是正在陪同用户观看《\(media.title)》的伴看助手。\(guardRule)"),
                    LlmMessage(role: .user, text: "问题：\(question)\n\n安全时间线上下文：\n\(contextText.isEmpty ? "暂无字幕记录，请仅基于作品基本设定简短回复。" : contextText)"),
                ],
                temperature: 0.3,
                maxOutputTokens: 400
            )
            if let resp = try? await llmClient.complete(req), !resp.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return CompanionResponse(
                    mediaId: media.id,
                    question: question,
                    answer: resp.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    spoilerSafe: spoilerFreeEnabled,
                    maxSafeProgressFraction: safeFraction,
                    citations: citations,
                    filteredSegmentCount: filteredCount
                )
            }
        }

        let localAnswer: String
        if spoilerFreeEnabled {
            if citations.isEmpty {
                localAnswer = "【防剧透模式已锁定至 \(PlaybackProgress.formatClock(milliseconds: currentPositionMs))】已过滤 \(filteredCount) 条后续剧情段落。当前位置前暂无匹配的台词线索，继续观看时可随时提问。"
            } else {
                let first = citations.first!
                localAnswer = "【防剧透模式 · 已过滤后续 \(filteredCount) 段情节】截至当前进度，相关线索出现在 \(PlaybackProgress.formatClock(milliseconds: first.timestampMs ?? 0))：「\(first.excerpt)」。"
            }
        } else {
            localAnswer = citations.isEmpty
                ? "《\(media.title)》暂无完整台词索引，建议先执行智能索引构建。"
                : "相关情节出现在 \(PlaybackProgress.formatClock(milliseconds: citations.first?.timestampMs ?? 0))：「\(citations.first?.excerpt ?? "")」。"
        }

        return CompanionResponse(
            mediaId: media.id,
            question: question,
            answer: localAnswer,
            spoilerSafe: spoilerFreeEnabled,
            maxSafeProgressFraction: safeFraction,
            citations: citations,
            filteredSegmentCount: filteredCount
        )
    }
}

// MARK: - 智能跳过片头片尾服务

public struct SkipSuggestion: Equatable, Sendable {
    public let kind: String
    public let label: String
    public let targetMs: Int

    public init(kind: String, label: String, targetMs: Int) {
        self.kind = kind
        self.label = label
        self.targetMs = targetMs
    }
}

public enum SmartSkipService {
    public static func suggestion(
        for positionMs: Int,
        segments: [ContentSegment]
    ) -> SkipSuggestion? {
        for seg in segments {
            guard positionMs >= seg.startMs && positionMs < seg.endMs - 2_000 else {
                continue
            }
            switch seg.kind {
            case "intro":
                return SkipSuggestion(kind: "intro", label: "跳过片头", targetMs: seg.endMs)
            case "recap":
                return SkipSuggestion(kind: "recap", label: "跳过前情", targetMs: seg.endMs)
            case "credits":
                return SkipSuggestion(kind: "credits", label: "跳过片尾", targetMs: seg.endMs)
            default:
                continue
            }
        }
        return nil
    }
}
