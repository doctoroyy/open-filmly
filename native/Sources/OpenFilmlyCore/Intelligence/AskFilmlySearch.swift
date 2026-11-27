import Foundation

/// 「问 Filmly」页的本地检索入口（对应 Flutter `askFilmlyProvider` →
/// `SemanticSearchService.search(query, limit: 24)`）。
///
/// 在 `LibraryQuickSearchService`（片名 / 元数据 + 对白时间轴 + 字幕向量）之上补齐
/// Flutter 版的第三路召回：场景分段 / 结构标记（`ContentSegmentService.search`），
/// 再统一按分数排序、去重并截断。
public enum AskFilmlySearch {
    public static func search(
        _ query: String,
        limit: Int = 24,
        mediaRepository: MediaRepository,
        intelligenceStore: IntelligenceStore
    ) async throws -> [LibraryQuickSearchResult] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        let quick = LibraryQuickSearchService(
            mediaRepository: mediaRepository,
            intelligenceStore: intelligenceStore
        )
        var output = try await quick.search(normalized, limit: limit)
        try Task.checkCancellation()

        let segmentHits = (try? await searchContentSegments(
            normalized,
            limit: limit,
            intelligenceStore: intelligenceStore
        )) ?? []
        var mediaCache: [String: Media] = [:]
        for hit in segmentHits {
            let owner: Media?
            if let cached = mediaCache[hit.mediaId] {
                owner = cached
            } else {
                owner = try await mediaRepository.findById(hit.mediaId)
                if let owner { mediaCache[hit.mediaId] = owner }
            }
            // Flutter 按标题前缀（`Scene …` / `Intro` / `End`）区分；原生索引器把类型写在 `kind` 里
            //（scene / intro / recap / credits），标题是中文，所以两种写法都认。
            let isScene = hit.kind == "scene" || hit.title.hasPrefix("Scene")
            let isStructural = !isScene
                && (["intro", "recap", "credits"].contains(hit.kind)
                    || hit.title.contains("Intro") || hit.title.contains("End"))
            output.append(
                LibraryQuickSearchResult(
                    title: owner?.title ?? hit.mediaId,
                    snippet: hit.summary.isEmpty ? hit.title : hit.summary,
                    reason: isScene ? "场景分段匹配" : "结构标记 · \(hit.title)",
                    score: isStructural ? 3.5 : 3.2,
                    mediaId: owner?.id,
                    episodeId: hit.episodeId,
                    startMs: hit.startMs,
                    endMs: hit.endMs,
                    year: owner?.year
                )
            )
        }

        // 稳定排序：分数相同保持召回顺序（与 Dart `List.sort` 在小列表上的表现一致）。
        let sorted = output.enumerated().sorted { lhs, rhs in
            lhs.element.score == rhs.element.score ? lhs.offset < rhs.offset : lhs.element.score > rhs.element.score
        }.map(\.element)
        return Array(dedupe(sorted).prefix(limit))
    }

    /// 场景分段检索：整句命中、多词全部命中，或中文短语按字序命中。
    static func searchContentSegments(
        _ query: String,
        limit: Int,
        intelligenceStore: IntelligenceStore
    ) async throws -> [ContentSegment] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return [] }
        let tokens = normalized.split(whereSeparator: \.isWhitespace).map(String.init)
        let isCjk = normalized.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }

        let rows = try await intelligenceStore.database.db.query(
            "SELECT * FROM content_segments ORDER BY start_ms ASC;"
        )
        var hits: [ContentSegment] = []
        for row in rows {
            let title = row.string("title")
            let summary = row.string("summary")
            let haystack = "\(title) \(summary)".lowercased()
            let exact = haystack.contains(normalized)
            let tokenHit = !tokens.isEmpty && tokens.allSatisfy { haystack.contains($0) }
            let cjk = isCjk && containsInOrder(haystack, normalized)
            guard exact || tokenHit || cjk else { continue }
            hits.append(
                ContentSegment(
                    id: row.string("id"),
                    mediaId: row.string("media_id"),
                    episodeId: row.optionalString("episode_id"),
                    kind: row.string("kind"),
                    startMs: row.int("start_ms"),
                    endMs: row.int("end_ms"),
                    confidence: row.double("confidence", default: 0.8),
                    title: title,
                    summary: summary,
                    spoilerLevel: row.int("spoiler_level"),
                    source: row.string("source", default: "heuristic")
                )
            )
            if hits.count >= limit { break }
        }
        return hits
    }

    private static func containsInOrder(_ content: String, _ query: String) -> Bool {
        var searchFrom = content.startIndex
        for character in query where !character.isWhitespace {
            guard let index = content[searchFrom...].firstIndex(of: character) else { return false }
            searchFrom = content.index(after: index)
        }
        return true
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
}
