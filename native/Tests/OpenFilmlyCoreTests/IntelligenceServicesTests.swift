import Foundation
import XCTest
@testable import OpenFilmlyCore

final class IntelligenceServicesTests: XCTestCase {
    func testSubtitleIngestContentSegmentsAndSmartSkip() async throws {
        let store = try await IntelligenceStore.open()
        let ingest = SubtitleIngestService(transcripts: store.transcripts)

        let srt = """
        1
        00:00:08,000 --> 00:00:12,000
        前情提要：黑洞引力的秘密

        2
        00:00:15,500 --> 00:00:20,000
        ♪ 主题曲响起 ♪

        3
        01:40:00,000 --> 01:40:05,000
        墨菲终于解开了方程
        """
        let segments = try await ingest.ingestRaw(mediaId: "m-interstellar", rawText: srt, format: "srt")
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(segments[0].startMs, 8_000)
        XCTAssertEqual(segments[2].startMs, 6_000_000)

        let ass = """
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:02:10.50,0:02:14.20,Default,库珀,0,0,0,,{\\an8}不要温和地走进那个良夜
        """
        let assSegs = SubtitleIngestService.parse(text: ass, format: "ass", mediaId: "m2")
        XCTAssertEqual(assSegs.count, 1)
        XCTAssertEqual(assSegs.first?.startMs, 130_500)
        XCTAssertEqual(assSegs.first?.text, "不要温和地走进那个良夜")
        XCTAssertEqual(assSegs.first?.speaker, "库珀")

        let movie = Media(id: "m-interstellar", title: "星际穿越", type: .movie, path: "/interstellar.mkv")
        let contentSegs = ContentSegmentService.detectSegments(media: movie, transcripts: segments, durationMs: 10_000_000)
        XCTAssertTrue(contentSegs.contains { $0.kind == "recap" })
        XCTAssertTrue(contentSegs.contains { $0.kind == "intro" })
        XCTAssertTrue(contentSegs.contains { $0.kind == "credits" })

        let skip = SmartSkipService.suggestion(for: 10_000, segments: contentSegs)
        XCTAssertEqual(skip?.kind, "recap")

        await store.database.close()
    }

    func testEmbeddingsIndexingSemanticSearchAndSpoilerGuard() async throws {
        let appDb = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let mediaRepo = MediaRepository(appDatabase: appDb)

        let movie = Media(
            id: "mov-dune",
            title: "沙丘2",
            year: "2024",
            type: .movie,
            path: "/Movies/Dune.2024.2160p.HEVC.HDR.mkv",
            rating: "8.5",
            overview: "厄拉科斯星球的香料战争与沙虫骑士",
            genres: ["科幻", "冒险"],
            tmdbId: 693134,
            isFavorite: true
        )
        try await mediaRepo.upsertMedia(movie)

        try await intel.transcripts.replaceSegments(mediaId: movie.id, segments: [
            TranscriptSegment(id: "s1", mediaId: movie.id, sequence: 0, startMs: 120_000, endMs: 125_000, text: "谁控制香料谁就控制宇宙"),
            TranscriptSegment(id: "s2", mediaId: movie.id, sequence: 1, startMs: 4_800_000, endMs: 4_805_000, text: "大结局大反转：保罗击败菲德罗萨并登基成为皇帝"),
        ])

        let indexer = LibraryIntelligenceIndexer(mediaRepository: mediaRepo, intelligenceStore: intel)
        let summary = try await indexer.indexAllMedia()
        XCTAssertEqual(summary.indexedMediaCount, 1)
        XCTAssertEqual(summary.totalTranscripts, 2)
        XCTAssertGreaterThanOrEqual(summary.totalEmbeddings, 3)

        // Semantic Search (Ask Filmly) 验证中文语义检索及引用出处
        let searchService = SemanticSearchService(mediaRepository: mediaRepo, intelligenceStore: intel)
        let askResult = try await searchService.ask(query: "谁控制香料")
        XCTAssertEqual(askResult.matchedMediaIds.first, "mov-dune")
        XCTAssertFalse(askResult.citations.isEmpty)

        // SpoilerGuard 硬截止线验证：180_000ms 时绝对禁止泄露 4_800_000ms 的结局大反转
        let spoilerGuard = SpoilerGuardService(intelligenceStore: intel)
        let safeReply = try await spoilerGuard.askCompanion(
            media: movie,
            question: "最后菲德罗萨和大结局怎么了",
            currentPositionMs: 180_000,
            durationMs: 6_000_000,
            spoilerFreeEnabled: true
        )
        XCTAssertTrue(safeReply.spoilerSafe)
        XCTAssertGreaterThan(safeReply.filteredSegmentCount, 0)
        XCTAssertFalse(safeReply.answer.contains("登基成为皇帝"))
        XCTAssertTrue(safeReply.citations.allSatisfy { ($0.timestampMs ?? 0) <= 180_000 })

        // 关闭防剧透后可放行结局引用
        let fullReply = try await spoilerGuard.askCompanion(
            media: movie,
            question: "菲德罗萨结局",
            currentPositionMs: 180_000,
            durationMs: 6_000_000,
            spoilerFreeEnabled: false
        )
        XCTAssertFalse(fullReply.spoilerSafe)
        XCTAssertEqual(fullReply.filteredSegmentCount, 0)

        await appDb.close()
        await intel.database.close()
    }

    func testHealthAuditMemorySmartCollectionAndCompatibility() async throws {
        let appDb = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let mediaRepo = MediaRepository(appDatabase: appDb)

        try await mediaRepo.upsertAllMedia([
            Media(id: "m1", title: "Oppenheimer.2023.2160p.x265.HDR.TrueHD", year: "2023", type: .movie, path: "/M/Oppenheimer.2023.2160p.x265.HDR.TrueHD.mkv", genres: ["剧情"], isFavorite: true),
            Media(id: "m2", title: "Oppenheimer", year: "2023", type: .movie, path: "/M/Oppenheimer (2023).mp4", posterPath: "https://img/opp.jpg", rating: "8.8", genres: ["剧情", "历史"]),
        ])

        let health = LibraryHealthService(mediaRepository: mediaRepo)
        let report = try await health.audit()
        XCTAssertEqual(report.duplicateCount, 1)
        XCTAssertEqual(report.missingPosterCount, 1)
        XCTAssertEqual(report.dirtyTitleCount, 1)

        let foundM1 = try await mediaRepo.findById("m1")
        let m1Media = try XCTUnwrap(foundM1)
        let compatProfile = PlaybackCompatibilityService.analyze(media: m1Media)
        XCTAssertEqual(compatProfile.videoCodec, "hevc")
        XCTAssertEqual(compatProfile.audioCodec, "truehd")
        XCTAssertTrue(compatProfile.isHdr)
        XCTAssertEqual(compatProfile.compatibilityLevel, "vlc_recommended")
        try await intel.technicalProfiles.upsert(compatProfile)

        let collections = SmartCollectionService(mediaRepository: mediaRepo, intelligenceStore: intel)
        let hdrCollection = try await collections.createOrUpdateCollection(name: "4K HDR", query: "4k hdr", isPinned: true)
        XCTAssertEqual(hdrCollection.mediaIds, ["m1"])

        try await intel.watchEvents.record(WatchEvent(mediaId: "m2", kind: .completed, positionMs: 6_000_000, durationMs: 6_000_000))
        try await intel.watchEvents.record(WatchEvent(mediaId: "m2", kind: .skippedIntro, positionMs: 80_000, durationMs: 6_000_000))
        let memory = PersonalMemoryService(mediaRepository: mediaRepo, intelligenceStore: intel)
        let memProfile = try await memory.refreshProfile()
        XCTAssertEqual(memProfile.completedCount, 1)
        XCTAssertEqual(memProfile.skipIntroCount, 1)
        XCTAssertTrue(memProfile.favoriteGenres.contains("剧情"))

        await appDb.close()
        await intel.database.close()
    }
}
