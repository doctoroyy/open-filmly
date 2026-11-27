import Foundation

/// 命令面板（⌘K）的本地检索结果：作品命中或带时间轴的片段命中。
/// 对应 Flutter `AskFilmlyResult`（`lib/services/intelligence/semantic_search_service.dart`）。
public struct LibraryQuickSearchResult: Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var snippet: String
    public var reason: String
    public var score: Double
    public var mediaId: String?
    public var episodeId: String?
    public var startMs: Int?
    public var endMs: Int?
    public var year: String?

    public init(
        id: String = UUID().uuidString,
        title: String,
        snippet: String,
        reason: String,
        score: Double,
        mediaId: String? = nil,
        episodeId: String? = nil,
        startMs: Int? = nil,
        endMs: Int? = nil,
        year: String? = nil
    ) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.reason = reason
        self.score = score
        self.mediaId = mediaId
        self.episodeId = episodeId
        self.startMs = startMs
        self.endMs = endMs
        self.year = year
    }

    /// 带时间轴、可直接跳转播放的片段命中。
    public var isScene: Bool { mediaId != nil && startMs != nil }
}

/// 纯本地、无 LLM 的混合检索：片名 / 元数据匹配 + 对白时间轴匹配 + 字幕向量近似匹配。
/// 对应 Flutter `SemanticSearchService.search(query, limit: 24)` 的打分与去重规则。
public actor LibraryQuickSearchService {
    private let mediaRepository: MediaRepository
    private let intelligenceStore: IntelligenceStore
    /// 一次面板会话内复用的向量快照，避免每次按键都整表解码。
    private var cachedEmbeddings: [EmbeddingItem]?

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
    }

    /// - Parameter mediaMatches: 调用方已按媒体库口径（去重、排序）算好的片名命中；
    ///   不传则回退到仓库的全文检索。
    public func search(
        _ query: String,
        limit: Int = 24,
        mediaMatches: [Media]? = nil
    ) async throws -> [LibraryQuickSearchResult] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        var output: [LibraryQuickSearchResult] = []
        var mediaCache: [String: Media] = [:]

        // 1. 媒体库元数据匹配
        let media: [Media]
        if let mediaMatches {
            media = Array(mediaMatches.prefix(limit))
        } else {
            media = try await mediaRepository.searchMedia(query: normalized, limit: limit)
        }
        for item in media {
            mediaCache[item.id] = item
            output.append(
                LibraryQuickSearchResult(
                    title: item.title,
                    snippet: item.overview ?? "",
                    reason: "媒体库元数据匹配",
                    score: Self.mediaMatchScore(item, query: normalized),
                    mediaId: item.id,
                    year: item.year
                )
            )
        }
        try Task.checkCancellation()

        // 2. 对白时间轴匹配
        let sceneHits = (try? await intelligenceStore.transcripts.searchText(normalized, limit: limit)) ?? []
        for (index, hit) in sceneHits.enumerated() {
            let owner = try await resolveMedia(hit.mediaId, cache: &mediaCache)
            output.append(
                LibraryQuickSearchResult(
                    title: owner?.title ?? hit.mediaId,
                    snippet: hit.text,
                    reason: "对白时间轴匹配",
                    score: 2 + max(0, 1 - Double(index) * 0.02),
                    mediaId: owner?.id,
                    episodeId: hit.episodeId,
                    startMs: hit.startMs,
                    endMs: hit.endMs,
                    year: owner?.year
                )
            )
        }
        try Task.checkCancellation()

        // 3. 语义近似匹配（仅字幕向量，元数据向量已由第 1 步覆盖）
        let embeddings = try await loadEmbeddings()
        if !embeddings.isEmpty {
            let queryVector = LocalEmbeddingService.embed(normalized)
            let ranked = embeddings
                .filter { $0.segmentId != nil }
                .map { ($0, LocalEmbeddingService.cosineSimilarity(queryVector, $0.vector)) }
                .filter { $0.1 >= 0.15 }
                .sorted { $0.1 > $1.1 }
                .prefix(limit)
            var segmentsByMedia: [String: [TranscriptSegment]] = [:]
            for (item, similarity) in ranked {
                guard let segmentId = item.segmentId else { continue }
                if segmentsByMedia[item.mediaId] == nil {
                    segmentsByMedia[item.mediaId] =
                        (try? await intelligenceStore.transcripts.fetchSegments(mediaId: item.mediaId)) ?? []
                }
                guard let segment = segmentsByMedia[item.mediaId]?.first(where: { $0.id == segmentId }) else {
                    continue
                }
                let owner = try await resolveMedia(item.mediaId, cache: &mediaCache)
                output.append(
                    LibraryQuickSearchResult(
                        title: owner?.title ?? item.mediaId,
                        snippet: segment.text,
                        reason: "语义近似匹配",
                        score: 1.5 + similarity * 4,
                        mediaId: owner?.id,
                        episodeId: segment.episodeId,
                        startMs: segment.startMs,
                        endMs: segment.endMs,
                        year: owner?.year
                    )
                )
            }
        }

        output.sort { $0.score > $1.score }
        return Array(Self.dedupe(output).prefix(limit))
    }

    private func loadEmbeddings() async throws -> [EmbeddingItem] {
        if let cachedEmbeddings { return cachedEmbeddings }
        let loaded = (try? await intelligenceStore.embeddings.fetchAll()) ?? []
        cachedEmbeddings = loaded
        return loaded
    }

    private func resolveMedia(_ id: String, cache: inout [String: Media]) async throws -> Media? {
        if let hit = cache[id] { return hit }
        let found = try await mediaRepository.findById(id)
        if let found { cache[id] = found }
        return found
    }

    private static func dedupe(_ items: [LibraryQuickSearchResult]) -> [LibraryQuickSearchResult] {
        var seen = Set<String>()
        var output: [LibraryQuickSearchResult] = []
        for item in items {
            let key = [
                item.mediaId ?? item.title,
                item.startMs.map(String.init) ?? "title",
                item.snippet,
            ].joined(separator: "|")
            guard seen.insert(key).inserted else { continue }
            output.append(item)
        }
        return output
    }

    private static func mediaMatchScore(_ item: Media, query: String) -> Double {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if title == normalizedQuery { return 10 }
        if title.hasPrefix(normalizedQuery) { return 9 }
        if title.contains(normalizedQuery) { return 8 }
        if (item.overview ?? "").lowercased().contains(normalizedQuery) { return 4 }
        return 1
    }
}
