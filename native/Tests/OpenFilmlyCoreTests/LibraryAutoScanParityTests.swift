import Foundation
import XCTest
@testable import OpenFilmlyCore

/// `LibraryAutoScanService` 与 Flutter 版的一致性测试，以及会删除 / 合并数据的各步骤的安全性测试。
///
/// 断言移植自 Flutter 的 `library_auto_scan_service_test.dart` 与 `episode_hierarchy_test.dart`
///（剧集合并、分集去重部分），其余是针对空库、幂等、各来源条目不被误删等边界的补充。

// MARK: - 测试替身

private actor EnrichRecorder {
    struct Call: Sendable {
        let ids: [String]
        let apiKey: String
        let llmProviderId: String?
        let aiEntitled: Bool
    }

    private(set) var calls: [Call] = []

    func record(_ call: Call) {
        calls.append(call)
    }
}

private actor StepRecorder {
    private(set) var steps: [LibraryAutoScanStep] = []
    private(set) var counts: [LibraryAutoScanStep: Int] = [:]

    func record(_ step: LibraryAutoScanStep, _ count: Int) {
        steps.append(step)
        counts[step] = count
    }
}

private struct StubLlm: LlmClient {
    let providerId: String
    let modelName = "stub-model"

    func complete(_ request: LlmRequest) async throws -> LlmResponse {
        LlmResponse(text: "")
    }

    func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private struct EnrichFailure: Error, LocalizedError {
    var errorDescription: String? { "TMDB 不可用" }
}

/// 一个临时媒体库：数据库 + 两个仓库 + 常用的断言辅助。
private struct Library {
    let db: AppDatabase
    let media: MediaRepository
    let episodes: EpisodeRepository
    /// 磁盘库所在的临时目录（内存库为 `nil`）。
    let directory: URL?

    /// 原生 schema 的内存库。
    static func inMemory() async throws -> Library {
        let db = try await AppDatabase.open()
        return Library(
            db: db,
            media: MediaRepository(appDatabase: db),
            episodes: EpisodeRepository(appDatabase: db),
            directory: nil
        )
    }

    /// 从 Flutter 旧库迁移来的 schema：`episodes.show_id` 的外键**没有** `ON DELETE CASCADE`，
    /// 与用户真实库的表结构一致。
    static func legacyFlutterSchema() async throws -> Library {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_autoscan_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("open_filmly.db").path

        let raw = try SQLiteDatabase(path: path)
        try await raw.executeBatch("""
        CREATE TABLE "media" ("id" TEXT NOT NULL, "title" TEXT NOT NULL, "year" TEXT NOT NULL DEFAULT '', \
        "type" TEXT NOT NULL, "path" TEXT NOT NULL, "full_path" TEXT NULL, "poster_path" TEXT NULL, \
        "rating" TEXT NULL, "details" TEXT NULL, "file_hash" TEXT NULL, "date_added" TEXT NOT NULL, \
        "last_updated" TEXT NOT NULL, "is_favorite" INTEGER NOT NULL DEFAULT 0 CHECK ("is_favorite" IN (0, 1)), \
        PRIMARY KEY ("id"));
        CREATE TABLE "episodes" ("id" TEXT NOT NULL, "show_id" TEXT NOT NULL REFERENCES media (id), \
        "season_number" INTEGER NOT NULL, "episode_number" INTEGER NOT NULL, "title" TEXT NOT NULL DEFAULT '', \
        "path" TEXT NOT NULL, "full_path" TEXT NULL, "date_added" TEXT NOT NULL, PRIMARY KEY ("id"));
        CREATE TABLE "config" ("key" TEXT NOT NULL, "value" TEXT NOT NULL, PRIMARY KEY ("key"));
        PRAGMA user_version = 3;
        """)
        await raw.close()

        let db = try await AppDatabase.open(path: path)
        return Library(
            db: db,
            media: MediaRepository(appDatabase: db),
            episodes: EpisodeRepository(appDatabase: db),
            directory: dir
        )
    }

    func close() async {
        await db.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func service(
        behavior: LibraryAutoScanService.Behavior = .hardened,
        enricher: LibraryAutoScanService.Enricher? = nil,
        llmClientProvider: LibraryAutoScanService.LlmClientProvider? = nil
    ) -> LibraryAutoScanService {
        LibraryAutoScanService(
            appDatabase: db,
            // 缺省的补全实现会联网访问 TMDB；测试里一律注入，没注入的用例如果走到这里就是用例写错了。
            enricher: enricher ?? { ids, _, _, _ in
                XCTFail("这个用例不应该触发元数据补全")
                return LibraryMetadataSyncResult(requestedItems: ids.count, updatedItems: 0, failedItems: 0)
            },
            llmClientProvider: llmClientProvider ?? { _ in nil },
            behavior: behavior
        )
    }

    func add(_ items: Media...) async throws {
        try await media.upsertAllMedia(items)
    }

    func add(_ items: Episode...) async throws {
        try await episodes.upsertEpisodes(items)
    }

    func add(_ entry: LibraryEntry) async throws {
        try await media.upsertScanned(entry.media)
        if let episode = entry.episode {
            try await episodes.upsertEpisode(episode)
        }
    }

    func setConfig(_ key: String, _ value: String) async throws {
        try await db.db.execute(
            "INSERT INTO config (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
            arguments: [.text(key), .text(value)]
        )
    }

    func shows() async throws -> [Media] {
        try await media.fetchAllMedia().filter { $0.type == .tv }.sorted { $0.id < $1.id }
    }

    func movies() async throws -> [Media] {
        try await media.fetchAllMedia().filter { $0.type == .movie }.sorted { $0.id < $1.id }
    }

    func allEpisodes() async throws -> [Episode] {
        try await db.db.query("SELECT * FROM episodes ORDER BY id;").map { row in
            Episode(
                id: row.string("id"),
                showId: row.string("show_id"),
                seasonNumber: row.int("season_number"),
                episodeNumber: row.int("episode_number"),
                title: row.string("title"),
                path: row.string("path"),
                fullPath: row.optionalString("full_path"),
                dateAdded: row.string("date_added")
            )
        }
    }

    /// 三张表全部行、全部列的文本快照（含 `last_updated`），用来断言「什么都没动」。
    func snapshot() async throws -> [String] {
        var lines: [String] = []
        for (table, key) in [("media", "id"), ("episodes", "id"), ("config", "key")] {
            for row in try await db.db.query("SELECT * FROM \(table) ORDER BY \(key);") {
                lines.append(table + " " + Self.describe(row))
            }
        }
        return lines
    }

    static func describe(_ row: SQLiteRow) -> String {
        row.columns.keys.sorted().map { key in
            switch row.columns[key] {
            case .text(let value): return "\(key)=\(value)"
            case .integer(let value): return "\(key)=\(value)"
            case .real(let value): return "\(key)=\(value)"
            case .blob(let value): return "\(key)=<\(value.count) bytes>"
            default: return "\(key)=NULL"
            }
        }.joined(separator: " | ")
    }
}

private let smbSource = #"{"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}"#

// MARK: - 用例

final class LibraryAutoScanParityTests: XCTestCase {
    // MARK: Flutter `library_auto_scan_service_test.dart`

    func testDeleteAllClearsMediaEvenWhenEpisodesReferenceThem() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await lib.add(Media(id: "show-1", title: "Stranger Things", year: "2016", type: .tv, path: "/tv/stranger"))
        try await lib.add(
            Episode(id: "ep-1", showId: "show-1", seasonNumber: 1, episodeNumber: 1, path: "/tv/stranger/s01e01.mkv")
        )

        // 不能因为外键约束而失败。
        try await lib.media.deleteAllMedia()

        let shows = try await lib.shows()
        XCTAssertTrue(shows.isEmpty)
        let episodes = try await lib.allEpisodes()
        XCTAssertTrue(episodes.isEmpty)
        await lib.close()
    }

    func testSkipsFolderScanWhenAutoScanOnStartupIsDisabled() async throws {
        let root = try makeTempFolder(files: ["Movies/The.Matrix.1999.mkv"])
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = try await Library.inMemory()

        let result = await lib.service().run(
            config: AppConfig(
                selectedFolders: [root.appendingPathComponent("Movies").path],
                autoScanOnStartup: false
            )
        )

        XCTAssertNil(result.failureMessage)
        XCTAssertTrue(result.skipped)
        XCTAssertEqual(result.importedItems, 0)
        let movies = try await lib.movies()
        XCTAssertTrue(movies.isEmpty)
        await lib.close()
    }

    func testRetitlesDirtyLegacyEntriesEvenWhenScanIsSkipped() async throws {
        let lib = try await Library.inMemory()
        // 旧版 SMB 导入的条目，标题是带发布名噪音的脏标题。
        try await lib.add(
            Media(
                id: "smb://nas/m/drishyam",
                title: "Drishyam 10bit MNHD FRDS",
                year: "2015",
                type: .movie,
                path: "smb://nas/m/drishyam",
                fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv"
            )
        )
        // 已补全的条目：TMDB 标题不能动。
        try await lib.add(
            Media(
                id: "enriched",
                title: "黑客帝国",
                year: "1999",
                type: .movie,
                path: "/m/matrix.mkv",
                fullPath: "/m/The.Matrix.1999.1080p.mkv",
                detailsJson: #"{"tmdbId": 603}"#
            )
        )

        let result = await lib.service().run(config: AppConfig())

        XCTAssertNil(result.failureMessage)
        XCTAssertTrue(result.skipped)
        XCTAssertEqual(result.retitledItems, 1)
        XCTAssertEqual(result.retitledDirtyTitles, 1)
        XCTAssertTrue(result.hasChanges)

        let fixed = try await lib.media.findById("smb://nas/m/drishyam")
        XCTAssertEqual(fixed?.title, "Drishyam")
        let untouched = try await lib.media.findById("enriched")
        XCTAssertEqual(untouched?.title, "黑客帝国")
        await lib.close()
    }

    func testSkipsWhenNoFoldersAreConfigured() async throws {
        let lib = try await Library.inMemory()
        let result = await lib.service().run(config: AppConfig())
        XCTAssertTrue(result.skipped)
        await lib.close()
    }

    func testRepairsNumericEpisodeRowsAndPurgesAppleDoubleSidecars() async throws {
        let lib = try await Library.inMemory()
        let showId = "smb://nas/tv/唐朝诡事录.4K.内封/22.mkv"
        try await lib.add(
            Media(
                id: showId,
                title: "唐朝诡事录",
                year: "2022",
                type: .tv,
                path: showId,
                fullPath: "/tv/唐朝诡事录.4K.内封",
                detailsJson: #"{"tmdbId":211089}"#
            )
        )
        try await lib.add(
            Episode(
                id: "ep-09", showId: showId, seasonNumber: 1, episodeNumber: 1,
                path: "smb://nas/tv/唐朝诡事录.4K.内封/09.mkv", fullPath: "/tv/唐朝诡事录.4K.内封/09.mkv"
            ),
            Episode(
                id: "ep-22", showId: showId, seasonNumber: 1, episodeNumber: 1,
                path: "smb://nas/tv/唐朝诡事录.4K.内封/22.mkv", fullPath: "/tv/唐朝诡事录.4K.内封/22.mkv"
            ),
            Episode(
                id: "sidecar", showId: showId, seasonNumber: 1, episodeNumber: 9,
                path: "/tv/唐朝诡事录.4K.内封/._09.mkv", fullPath: "/tv/唐朝诡事录.4K.内封/._09.mkv"
            )
        )

        let result = await lib.service().run(config: AppConfig())
        let episodes = try await lib.episodes.fetchEpisodes(showId: showId)

        XCTAssertNil(result.failureMessage)
        XCTAssertTrue(result.hasChanges)
        XCTAssertEqual(result.purgedFakeEpisodes, 1)
        XCTAssertEqual(result.repairedEpisodeNumbers, 2)
        XCTAssertEqual(episodes.map(\.episodeNumber), [9, 22])
        XCTAssertEqual(episodes.map(\.id), ["ep-09", "ep-22"])
        XCTAssertTrue(episodes.allSatisfy { !$0.path.contains("._") })
        await lib.close()
    }

    func testRemovesExactDuplicateEpisodeRowsWithoutRemovingAlternatives() async throws {
        let lib = try await Library.inMemory()
        let showId = "tv:duplicate-episode-paths"
        try await lib.add(Media(id: showId, title: "测试剧集", year: "2022", type: .tv, path: "/tv/test"))
        try await lib.add(
            Episode(
                id: "same-file-old", showId: showId, seasonNumber: 1, episodeNumber: 1,
                path: "/tv/test/S01E01.mkv", fullPath: "/tv/test/S01E01.mkv"
            ),
            Episode(
                id: "same-file-new", showId: showId, seasonNumber: 1, episodeNumber: 1,
                path: "/tv/test/S01E01.mkv", fullPath: "/tv/test/S01E01.mkv"
            ),
            Episode(
                id: "alternative-file", showId: showId, seasonNumber: 1, episodeNumber: 1,
                path: "smb://nas/tv/test/S01E01.mkv", fullPath: "/tv/test/S01E01.mkv"
            )
        )

        let result = await lib.service().run(config: AppConfig())

        XCTAssertNil(result.failureMessage)
        XCTAssertEqual(result.removedDuplicateEpisodes, 1)
        let raw = try await lib.episodes.fetchEpisodes(showId: showId)
        XCTAssertEqual(raw.count, 2)
        XCTAssertTrue(raw.map(\.id).contains("alternative-file"))
        await lib.close()
    }

    func testImportsNewFilesWithoutClearingTheExistingLibrary() async throws {
        let root = try makeTempFolder(files: ["Movies/Inception.2010.mkv"])
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = try await Library.inMemory()
        // 增量扫描必须保留的既有条目。
        try await lib.add(
            Media(id: "manual-1", title: "Manually Added", year: "2000", type: .movie, path: "/elsewhere/manual.mkv")
        )
        let config = AppConfig(selectedFolders: [root.appendingPathComponent("Movies").path])

        let result = await lib.service().run(config: config)

        XCTAssertNil(result.failureMessage)
        XCTAssertFalse(result.skipped)
        XCTAssertEqual(result.scannedFiles, 1)
        XCTAssertEqual(result.importedItems, 1)
        let movies = try await lib.movies()
        // 手动添加的与新扫到的都在。
        XCTAssertEqual(movies.count, 2)
        XCTAssertTrue(movies.map(\.title).contains("Manually Added"))
        XCTAssertTrue(movies.map(\.title).contains("Inception"))

        // 「新增」只统计真正新入库的条目：同一目录再扫一遍不应再报新增（Flutter 每次都报）。
        let again = await lib.service().run(config: config)
        XCTAssertFalse(again.skipped)
        XCTAssertEqual(again.scannedFiles, 1)
        XCTAssertEqual(again.importedItems, 0)
        XCTAssertFalse(again.hasChanges)
        await lib.close()
    }

    // MARK: Flutter `episode_hierarchy_test.dart`（合并 / 分集去重）

    func testConsolidateAllMergesSeasonsThatShareTmdbIdAcrossWeakTitles() async throws {
        let lib = try await Library.legacyFlutterSchema()
        let details = #"{"tmdbId":1418,"source":{"kind":"smb","host":"nas","share":"tv"}}"#
        try await lib.add(
            Media(id: "tv:smb:scope:s02", title: "生活大爆炸", year: "2007", type: .tv, path: "s02", detailsJson: details),
            Media(id: "tv:smb:scope:s05", title: "S05", year: "", type: .tv, path: "s05", detailsJson: details)
        )
        try await lib.add(
            Episode(id: "ep-s02e01", showId: "tv:smb:scope:s02", seasonNumber: 2, episodeNumber: 1, path: "/s02e01.mkv"),
            Episode(id: "ep-s05e01", showId: "tv:smb:scope:s05", seasonNumber: 5, episodeNumber: 1, path: "/s05e01.mkv")
        )

        let removed = try await lib.media.consolidateAllTvShows(episodeRepository: lib.episodes)
        XCTAssertEqual(removed, 1)

        let remaining = try await lib.shows()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.title, "生活大爆炸")
        XCTAssertEqual(remaining.first?.tmdbId, 1418)
        let episodes = try await lib.episodes.fetchEpisodes(showId: remaining[0].id)
        XCTAssertEqual(episodes.count, 2)
        XCTAssertEqual(Set(episodes.map(\.seasonNumber)), [2, 5])
        await lib.close()
    }

    func testEpisodeQualityPrefersPlayableVideoOverStaleRows() {
        let generated = Episode(
            id: "generated-s1e1", showId: "s", seasonNumber: 1, episodeNumber: 1, path: "/tv/Duplicate Show"
        )
        let appleDouble = Episode(
            id: "apple-double-s1e1", showId: "s", seasonNumber: 1, episodeNumber: 1,
            path: "/tv/Duplicate Show/._Show.S01E01.mkv"
        )
        let video = Episode(
            id: "video-s1e1", showId: "s", seasonNumber: 1, episodeNumber: 1,
            path: "/tv/Duplicate Show/Show.S01E01.mkv", fullPath: "/tv/Duplicate Show/Show.S01E01.mkv"
        )
        let synthetic = Episode(
            id: "tv:show_s1e1", showId: "s", seasonNumber: 1, episodeNumber: 1, path: "tv:smb:abc:show"
        )

        XCTAssertEqual(LibraryAutoScanService.episodeQuality(generated), 5)
        XCTAssertEqual(LibraryAutoScanService.episodeQuality(appleDouble), -100)
        XCTAssertEqual(LibraryAutoScanService.episodeQuality(video), 27)
        XCTAssertEqual(LibraryAutoScanService.episodeQuality(synthetic), -50)
    }

    // MARK: 判定规则

    func testWeakSeasonTitleDetection() {
        for weak in ["", "  ", "S01", "s5", "S01E10", "Season 2", "season12", "第一季", "第12季",
                     "Game Of Thrones S05", "权力的游戏 第三季", "aria2-downloads", "btsync-data"] {
            XCTAssertTrue(LibraryAutoScanService.isWeakSeasonTitle(weak), weak)
        }
        for strong in ["生活大爆炸", "Severance", "Genius", "S.W.A.T.", "Season of the Witch", "1883"] {
            XCTAssertFalse(LibraryAutoScanService.isWeakSeasonTitle(strong), strong)
        }
    }

    func testSeasonFullPathDetection() {
        for split in [
            "/btsync-data/生活大爆炸 1-10 季/S01.第一季",
            "/wd/电视剧/异星灾变.第1季/S01E10",
            "/tv/Show/Season 3",
            "/tv/Show/第二季/",
            "/tv/Game.Of.Thrones.S05.1080p.Bluray.x265",
            "/dl/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]",
            "/wd/电视剧/黑镜.中英双语字幕.第1季-第3季.Black.Mirror.S01-S03.1080p.x265",
        ] {
            XCTAssertTrue(LibraryAutoScanService.looksLikeSeasonFullPath(split), split)
        }
        for whole in [
            "",
            "/btsync-data/生活大爆炸 1-10 季",
            "/wd/电视剧/绝命毒师",
            "/wd/电视剧/曼达洛人.第1季.The.Mandalorian.S01",
            "/tv/Show.S01E02.1080p.WEB-DL",
            "/tv/Sherlock",
        ] {
            XCTAssertFalse(LibraryAutoScanService.looksLikeSeasonFullPath(whole), whole)
        }
    }

    func testLogicalMediaPath() {
        XCTAssertEqual(LibraryAutoScanService.logicalMediaPath(""), "")
        XCTAssertEqual(LibraryAutoScanService.logicalMediaPath("   "), "")
        XCTAssertEqual(LibraryAutoScanService.logicalMediaPath("/tv/Show/S01E01.mkv"), "/tv/Show/S01E01.mkv")
        XCTAssertEqual(LibraryAutoScanService.logicalMediaPath("tv/Show/S01E01.mkv"), "/tv/Show/S01E01.mkv")
        XCTAssertEqual(
            LibraryAutoScanService.logicalMediaPath("smb://nas/share/剧集/S01E01.mkv"),
            "/share/剧集/S01E01.mkv"
        )
        XCTAssertEqual(LibraryAutoScanService.logicalMediaPath("smb://nas"), "/nas")
        XCTAssertEqual(
            LibraryAutoScanService.logicalMediaPath("https://dav.example.com/dav/TV/Show/S01E01.mkv"),
            "/dav/TV/Show/S01E01.mkv"
        )
    }

    func testDetailsWithoutTmdbKeepsPlaybackSource() throws {
        XCTAssertNil(LibraryAutoScanService.detailsWithoutTmdb(nil))
        XCTAssertEqual(LibraryAutoScanService.detailsWithoutTmdb(""), "")
        XCTAssertEqual(LibraryAutoScanService.detailsWithoutTmdb("not json"), "not json")
        XCTAssertEqual(LibraryAutoScanService.detailsWithoutTmdb("[1,2]"), "[1,2]")

        let raw = """
        {"tmdbId":999,"overview":"x","backdrop_path":"/b.jpg","release_date":"2020-01-01","genres":["剧情"],\
        "source":{"kind":"smb","host":"nas","share":"wd","path":"/wd/tv/Show"},"custom":1}
        """
        let stripped = try XCTUnwrap(LibraryAutoScanService.detailsWithoutTmdb(raw))
        let map = try XCTUnwrap(LibraryConsolidation.jsonObject(stripped))
        XCTAssertEqual(Set(map.keys), ["source", "custom"])
        let source = try XCTUnwrap(map["source"] as? [String: Any])
        XCTAssertEqual(source["path"] as? String, "/wd/tv/Show")
        XCTAssertEqual(source["host"] as? String, "nas")
    }

    // MARK: 边界：空库 / 没有剧集

    func testEmptyLibraryIsNoOp() async throws {
        let lib = try await Library.legacyFlutterSchema()
        let recorder = StepRecorder()

        let result = await lib.service().run(config: AppConfig()) { step, count in
            await recorder.record(step, count)
        }

        var expected = LibraryAutoScanResult()
        expected.skipped = true
        XCTAssertEqual(result, expected)
        XCTAssertFalse(result.hasChanges)
        let steps = await recorder.steps
        XCTAssertEqual(steps, [
            .purgeJunk, .purgeFakeEpisodes, .repairEpisodeNumbers, .removeExactEpisodeDuplicates,
            .retitleDirtyTitles, .repairSplitTvShows, .repairDumpRootShows,
        ])
        let snapshot = try await lib.snapshot()
        XCTAssertTrue(snapshot.isEmpty)
        await lib.close()
    }

    func testLibraryWithoutShowsOnlyRunsMovieHygiene() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await lib.add(
            Media(id: "/m/Dune.2021.1080p.mkv", title: "Dune", year: "2021", type: .movie,
                  path: "/m/Dune.2021.1080p.mkv", fullPath: "/m/Dune.2021.1080p.mkv"),
            Media(id: "/m/家庭录像.mov", title: "家庭录像", type: .unknown,
                  path: "/m/家庭录像.mov", fullPath: "/m/家庭录像.mov")
        )
        let before = try await lib.snapshot()

        let result = await lib.service().run(config: AppConfig())

        XCTAssertNil(result.failureMessage)
        XCTAssertFalse(result.hasChanges)
        let after = try await lib.snapshot()
        XCTAssertEqual(after, before)
        await lib.close()
    }

    // MARK: 步骤 1：垃圾行

    func testPurgeJunkDeletesOnlyJunkRowsAndTheirEpisodes() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await lib.add(
            // AppleDouble 伴生文件被当成影片导入。
            Media(id: "/m/._Dune.2021.mkv", title: "Dune", year: "2021", type: .movie,
                  path: "/m/._Dune.2021.mkv", fullPath: "/m/._Dune.2021.mkv", isFavorite: true),
            // 回收站里的剧集，带一条分集（旧库外键没有级联删除）。
            Media(id: "tv:trashed", title: "Trashed", type: .tv,
                  path: "/nas/.Trash-1000/Trashed", fullPath: "/nas/.Trash-1000/Trashed"),
            // 样片。
            Media(id: "smb://nas/m/Dune/sample.mkv", title: "sample", type: .movie,
                  path: "smb://nas/m/Dune/sample.mkv", fullPath: "/m/Dune/sample.mkv"),
            // 正常条目：必须留下。
            Media(id: "/m/Dune.2021.mkv", title: "Dune", year: "2021", type: .movie,
                  path: "/m/Dune.2021.mkv", fullPath: "/m/Dune.2021.mkv"),
            // fullPath 为空的条目回退到 path 判断；这里 path 正常，不能删。
            Media(id: "manual", title: "手动条目", type: .movie, path: "/elsewhere/manual.mkv")
        )
        try await lib.add(
            Episode(id: "trashed-ep", showId: "tv:trashed", seasonNumber: 1, episodeNumber: 1,
                    path: "/nas/.Trash-1000/Trashed/S01E01.mkv")
        )

        let purged = try await lib.service().purgeJunk()

        XCTAssertEqual(purged, 3)
        let ids = try await lib.media.allIds().sorted()
        XCTAssertEqual(ids, ["/m/Dune.2021.mkv", "manual"])
        let episodes = try await lib.allEpisodes()
        XCTAssertTrue(episodes.isEmpty)
        // 再跑一次没有可删的。
        let again = try await lib.service().purgeJunk()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    // MARK: 步骤 2：占位分集

    func testPurgeFakeEpisodesDropsPlaceholdersButKeepsEverySourceKind() async throws {
        let lib = try await Library.inMemory()
        try await seedFakeEpisodeFixture(lib)

        let removed = try await lib.service().purgeFakeEpisodes()

        XCTAssertEqual(removed, 3)
        let remaining = try await lib.allEpisodes().map(\.id)
        XCTAssertEqual(remaining, [
            "emby-ep|1001", "emby-ep|1002", "local", "smb", "webdav",
        ])
        let again = try await lib.service().purgeFakeEpisodes()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    /// 记录与 Flutter 的差异：Flutter 的判定会把 Emby 分集（路径是服务端条目 id）全部当成占位分集删掉。
    func testFlutterExactBehaviorWouldPurgeEmbyEpisodes() async throws {
        let lib = try await Library.inMemory()
        try await seedFakeEpisodeFixture(lib)

        let removed = try await lib.service(behavior: .flutterExact).purgeFakeEpisodes()

        XCTAssertEqual(removed, 5)
        let remaining = try await lib.allEpisodes().map(\.id)
        XCTAssertEqual(remaining, ["local", "smb", "webdav"])
        await lib.close()
    }

    private func seedFakeEpisodeFixture(_ lib: Library) async throws {
        try await lib.add(Media(id: "tv:show", title: "Show", type: .tv, path: "/tv/Show", fullPath: "/tv/Show"))
        try await lib.add(
            // 占位：路径是媒体 id。
            Episode(id: "tv:show_s1e1", showId: "tv:show", seasonNumber: 1, episodeNumber: 1,
                    path: "tv:smb:abc:show", fullPath: "tv:smb:abc:show"),
            // 占位：既不是视频文件，也不是绝对路径 / smb 地址。
            Episode(id: "relative", showId: "tv:show", seasonNumber: 1, episodeNumber: 2, path: "Show"),
            // AppleDouble 伴生文件。
            Episode(id: "sidecar", showId: "tv:show", seasonNumber: 1, episodeNumber: 3,
                    path: "/tv/Show/._S01E03.mkv", fullPath: "/tv/Show/._S01E03.mkv"),
            // 真实文件：本地 / SMB / WebDAV 各一条。
            Episode(id: "local", showId: "tv:show", seasonNumber: 1, episodeNumber: 4,
                    path: "/tv/Show/S01E04.mkv", fullPath: "/tv/Show/S01E04.mkv"),
            Episode(id: "smb", showId: "tv:show", seasonNumber: 1, episodeNumber: 5,
                    path: "smb://nas/tv/Show/S01E05.mkv", fullPath: "/tv/Show/S01E05.mkv"),
            Episode(id: "webdav", showId: "tv:show", seasonNumber: 1, episodeNumber: 6,
                    path: "webdav|https://dav.example.com/dav|/TV/Show/S01E06.mkv",
                    fullPath: "/TV/Show/S01E06.mkv")
        )

        let embyShow = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
            baseUrl: "http://emby.local:8096", itemId: "900", title: "Emby Show", year: "2020", isSeries: true
        )
        try await lib.add(embyShow)
        try await lib.add(
            MediaLibraryEntryFactory.fromEmbyEpisode(
                showId: embyShow.id, itemId: "1001", seasonNumber: 1, episodeNumber: 1, title: "Pilot"
            ),
            MediaLibraryEntryFactory.fromEmbyEpisode(
                showId: embyShow.id, itemId: "1002", seasonNumber: 1, episodeNumber: 2, title: "Second"
            )
        )
    }

    // MARK: 步骤 3：分集号

    func testRepairEpisodeNumbersKeepsIdentityFields() async throws {
        let lib = try await Library.inMemory()
        let showId = "tv:smb:scope:唐朝诡事录"
        try await lib.add(
            Media(id: showId, title: "唐朝诡事录", type: .tv, path: showId, fullPath: "tv/唐朝诡事录.4K.内封")
        )
        try await lib.add(
            Episode(
                id: "ep-09", showId: showId, seasonNumber: 1, episodeNumber: 1, title: "我起的标题",
                path: "smb://nas/tv/唐朝诡事录.4K.内封/09.mkv", fullPath: "/tv/唐朝诡事录.4K.内封/09.mkv",
                dateAdded: "2024-01-02T03:04:05.000"
            ),
            // 没有 fullPath 的旧行：用 path 解析，并补上 fullPath。
            Episode(
                id: "ep-22", showId: showId, seasonNumber: 1, episodeNumber: 1,
                path: "/tv/唐朝诡事录.4K.内封/22.mkv", dateAdded: "2024-01-02T03:04:06.000"
            ),
            // 已经正确的行不动。
            Episode(
                id: "ep-03", showId: showId, seasonNumber: 1, episodeNumber: 3, title: "原样",
                path: "smb://nas/tv/唐朝诡事录.4K.内封/03.mkv", fullPath: "/tv/唐朝诡事录.4K.内封/03.mkv",
                dateAdded: "2024-01-02T03:04:07.000"
            )
        )

        let repaired = try await lib.service().repairEpisodeNumbers()

        XCTAssertEqual(repaired, 2)
        let byId = Dictionary(uniqueKeysWithValues: try await lib.allEpisodes().map { ($0.id, $0) })
        XCTAssertEqual(byId["ep-09"], Episode(
            id: "ep-09", showId: showId, seasonNumber: 1, episodeNumber: 9, title: "我起的标题",
            path: "smb://nas/tv/唐朝诡事录.4K.内封/09.mkv", fullPath: "/tv/唐朝诡事录.4K.内封/09.mkv",
            dateAdded: "2024-01-02T03:04:05.000"
        ))
        let ep22 = try XCTUnwrap(byId["ep-22"])
        XCTAssertEqual(ep22.episodeNumber, 22)
        XCTAssertEqual(ep22.path, "/tv/唐朝诡事录.4K.内封/22.mkv")
        XCTAssertEqual(ep22.fullPath, "/tv/唐朝诡事录.4K.内封/22.mkv")
        XCTAssertEqual(ep22.dateAdded, "2024-01-02T03:04:06.000")
        XCTAssertEqual(ep22.showId, showId)
        XCTAssertEqual(byId["ep-03"]?.title, "原样")
        XCTAssertEqual(byId["ep-03"]?.episodeNumber, 3)

        let again = try await lib.service().repairEpisodeNumbers()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    // MARK: 步骤 4：重复分集

    func testRemoveExactDuplicatesKeepsTheEarliestRow() async throws {
        let lib = try await Library.inMemory()
        try await lib.add(
            Media(id: "tv:a", title: "A", type: .tv, path: "/tv/A"),
            Media(id: "tv:b", title: "B", type: .tv, path: "/tv/B")
        )
        try await lib.add(
            Episode(id: "late", showId: "tv:a", seasonNumber: 1, episodeNumber: 1,
                    path: "/tv/A/S01E01.mkv", fullPath: "/tv/A/S01E01.mkv", dateAdded: "2025-06-01T00:00:00.000"),
            Episode(id: "early", showId: "tv:a", seasonNumber: 1, episodeNumber: 1,
                    path: "/tv/A/S01E01.mkv", fullPath: "/tv/A/S01E01.mkv", dateAdded: "2024-06-01T00:00:00.000"),
            Episode(id: "latest", showId: "tv:a", seasonNumber: 1, episodeNumber: 1,
                    path: "/tv/A/S01E01.mkv", fullPath: "/tv/A/S01E01.mkv", dateAdded: "2026-06-01T00:00:00.000"),
            // 同一文件但季集号不同：不是精确重复。
            Episode(id: "other-number", showId: "tv:a", seasonNumber: 1, episodeNumber: 2,
                    path: "/tv/A/S01E01.mkv", fullPath: "/tv/A/S01E01.mkv", dateAdded: "2024-06-01T00:00:00.000"),
            // 同一文件挂在另一部剧下：不是精确重复。
            Episode(id: "other-show", showId: "tv:b", seasonNumber: 1, episodeNumber: 1,
                    path: "/tv/A/S01E01.mkv", fullPath: "/tv/A/S01E01.mkv", dateAdded: "2024-06-01T00:00:00.000"),
            // fullPath 不同（一条为空）：不是精确重复。
            Episode(id: "no-full-path", showId: "tv:a", seasonNumber: 1, episodeNumber: 1,
                    path: "/tv/A/S01E01.mkv", dateAdded: "2024-06-01T00:00:00.000")
        )

        let removed = try await lib.service().removeExactEpisodeDuplicates()

        XCTAssertEqual(removed, 2)
        let remaining = try await lib.allEpisodes().map(\.id)
        XCTAssertEqual(remaining, ["early", "no-full-path", "other-number", "other-show"])
        let again = try await lib.service().removeExactEpisodeDuplicates()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    // MARK: 步骤 5：脏标题

    func testRetitleKeepsFavoriteAndLeavesShowsAndCleanTitlesAlone() async throws {
        let lib = try await Library.inMemory()
        try await lib.add(
            Media(id: "dirty", title: "Drishyam 10bit MNHD FRDS", year: "", type: .movie,
                  path: "smb://nas/m/drishyam", fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv",
                  posterPath: nil, detailsJson: smbSource, isFavorite: true),
            // 已有年份的不覆盖年份。
            Media(id: "dirty-with-year", title: "Dune 1080p BluRay", year: "1984", type: .movie,
                  path: "/m/Dune.2021.1080p.BluRay.mkv", fullPath: "/m/Dune.2021.1080p.BluRay.mkv"),
            // 用户手动改过的干净标题：即使路径很脏也不动。
            Media(id: "clean", title: "误杀瞒天记", year: "2015", type: .movie,
                  path: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv",
                  fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv"),
            // 剧集标题来自目录名，这一步不碰。
            Media(id: "tv:dirty-show", title: "Genius AMZN DDP5 1 x265", type: .tv,
                  path: "/tv/Genius.S01.1080p", fullPath: "/tv/Genius.S01.1080p"),
            // 没有任何路径可供推导。
            Media(id: "no-path", title: "Something 1080p x264", type: .movie, path: "")
        )
        let before = Dictionary(uniqueKeysWithValues: try await lib.media.fetchAllMedia().map { ($0.id, $0) })

        let changed = try await lib.service().retitleDirtyTitles()

        XCTAssertEqual(changed, 2)
        let after = Dictionary(uniqueKeysWithValues: try await lib.media.fetchAllMedia().map { ($0.id, $0) })
        XCTAssertEqual(after["dirty"]?.title, "Drishyam")
        XCTAssertEqual(after["dirty"]?.year, "2015")
        XCTAssertEqual(after["dirty"]?.isFavorite, true)
        XCTAssertEqual(after["dirty"]?.detailsJson, smbSource)
        XCTAssertEqual(after["dirty"]?.path, "smb://nas/m/drishyam")
        XCTAssertEqual(after["dirty"]?.dateAdded, before["dirty"]?.dateAdded)
        XCTAssertEqual(after["dirty-with-year"]?.title, "Dune")
        XCTAssertEqual(after["dirty-with-year"]?.year, "1984")
        XCTAssertEqual(after["clean"], before["clean"])
        XCTAssertEqual(after["tv:dirty-show"], before["tv:dirty-show"])
        XCTAssertEqual(after["no-path"], before["no-path"])

        let again = try await lib.service().retitleDirtyTitles()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    // MARK: 步骤 6：被拆散的剧集

    func testRepairSplitShowsReunitesSeasonsAndDropsStaleMatch() async throws {
        let lib = try await Library.legacyFlutterSchema()
        // 旧解析器把每个季目录当成一部剧：标题只剩 "S01" / "S02"，其中 S01 还被错配到了别的剧。
        try await lib.add(
            Media(
                id: "tv:smb:scope:s01", title: "S01", year: "2007", type: .tv, path: "tv:smb:scope:s01",
                fullPath: "btsync-data/生活大爆炸 1-10 季/S01.第一季",
                posterPath: "https://image.tmdb.org/t/p/w500/wrong.jpg", rating: "6.1",
                detailsJson: """
                {"tmdbId":999,"overview":"别的剧","genres":["恐怖"],\
                "source":{"kind":"smb","host":"nas","share":"wd-downloads","path":"/wd-downloads/btsync-data"}}
                """,
                isFavorite: true
            ),
            Media(
                id: "tv:smb:scope:s02", title: "S02", type: .tv, path: "tv:smb:scope:s02",
                fullPath: "btsync-data/生活大爆炸 1-10 季/S02.第二季", detailsJson: smbSource
            ),
            // 不相关的正常剧集：不能被卷进来。
            Media(
                id: "tv:smb:scope:绝命毒师", title: "绝命毒师", type: .tv, path: "tv:smb:scope:绝命毒师",
                fullPath: "电视剧/绝命毒师", posterPath: "https://image.tmdb.org/t/p/w500/bb.jpg",
                detailsJson: #"{"tmdbId":1396,"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}"#
            )
        )
        try await lib.add(
            Episode(id: "bbt-s01e01", showId: "tv:smb:scope:s01", seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/btsync-data/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv",
                    fullPath: "/btsync-data/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv"),
            Episode(id: "bbt-s02e01", showId: "tv:smb:scope:s02", seasonNumber: 2, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/btsync-data/生活大爆炸 1-10 季/S02.第二季/S02E01.mkv",
                    fullPath: "/btsync-data/生活大爆炸 1-10 季/S02.第二季/S02E01.mkv"),
            Episode(id: "bb-s01e01", showId: "tv:smb:scope:绝命毒师", seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/电视剧/绝命毒师/S01/Breaking.Bad.S01E01.mkv",
                    fullPath: "/电视剧/绝命毒师/S01/Breaking.Bad.S01E01.mkv")
        )
        let breakingBadBefore = try await lib.media.findById("tv:smb:scope:绝命毒师")

        let repaired = try await lib.service().repairSplitTvShows()

        // 2 行重新命名 + 1 行被合并掉。
        XCTAssertEqual(repaired, 3)
        let shows = try await lib.shows()
        XCTAssertEqual(shows.map(\.title).sorted(), ["生活大爆炸", "绝命毒师"])
        let bbt = try XCTUnwrap(shows.first { $0.title == "生活大爆炸" })
        // 错配的 TMDB 匹配被丢掉，等补全重新抓；播放来源与收藏标记必须留下。
        XCTAssertNil(bbt.tmdbId)
        XCTAssertNil(bbt.posterPath)
        XCTAssertNil(bbt.rating)
        XCTAssertNil(bbt.overview)
        XCTAssertTrue(bbt.isFavorite)
        XCTAssertEqual(LibraryConsolidation.sourceScope(bbt), "smb|nas|wd-downloads")
        XCTAssertEqual(bbt.fullPath, "/btsync-data/生活大爆炸 1-10 季")

        // 两季的分集都还在，id 与物理路径不变，只是挂到了同一部剧下。
        let episodes = try await lib.allEpisodes()
        XCTAssertEqual(episodes.map(\.id), ["bb-s01e01", "bbt-s01e01", "bbt-s02e01"])
        XCTAssertEqual(episodes.filter { $0.showId == bbt.id }.map(\.seasonNumber).sorted(), [1, 2])
        XCTAssertTrue(episodes.contains { $0.id == "bbt-s02e01" && $0.path.hasSuffix("S02.第二季/S02E01.mkv") })

        // 正常剧集一个字段都没变。
        let breakingBadAfter = try await lib.media.findById("tv:smb:scope:绝命毒师")
        XCTAssertEqual(breakingBadAfter, breakingBadBefore)

        let again = try await lib.service().repairSplitTvShows()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    /// 发布名风格的季包目录在当前解析器下本身就是剧集目录，不是被拆散的季。
    /// 加固后不再每轮清掉它的 TMDB 匹配；`flutterExact` 记录 Flutter 原行为。
    func testRepairSplitShowsKeepsMatchForReleaseStyleSeasonPack() async throws {
        let episodePath = "/wd-downloads/aria2-downloads/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/"
            + "Genius.S01E01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA.mkv"
        let parsed = MediaLibraryEntryFactory.fromLocalPath(episodePath)
        XCTAssertEqual(parsed.media.type, .tv)
        let showDir = try XCTUnwrap(parsed.media.fullPath)
        XCTAssertTrue(LibraryAutoScanService.looksLikeSeasonFullPath(showDir), showDir)

        func seed(_ lib: Library, fullPath: String) async throws {
            try await lib.add(
                Media(id: parsed.media.id, title: parsed.media.title, type: .tv, path: showDir, fullPath: fullPath,
                      posterPath: "https://image.tmdb.org/t/p/w500/genius.jpg", rating: "8.2",
                      detailsJson: #"{"tmdbId":66524,"overview":"天才"}"#, isFavorite: true)
            )
            try await lib.add(
                Episode(id: "genius-e01", showId: parsed.media.id, seasonNumber: 1, episodeNumber: 1,
                        path: "smb://nas" + episodePath, fullPath: episodePath)
            )
        }

        // SMB 导入时存的目录没有前导斜杠，同样视为同一个目录。
        for storedFullPath in [showDir, String(showDir.dropFirst())] {
            let lib = try await Library.inMemory()
            try await seed(lib, fullPath: storedFullPath)
            let before = try await lib.snapshot()

            let repaired = try await lib.service().repairSplitTvShows()

            XCTAssertEqual(repaired, 0, storedFullPath)
            let after = try await lib.snapshot()
            XCTAssertEqual(after, before, storedFullPath)
            await lib.close()
        }

        let exact = try await Library.inMemory()
        try await seed(exact, fullPath: showDir)
        let flutterFirst = try await exact.service(behavior: .flutterExact).repairSplitTvShows()
        XCTAssertEqual(flutterFirst, 1)
        let wiped = try await exact.media.findById(parsed.media.id)
        XCTAssertNil(wiped?.posterPath)
        XCTAssertNil(wiped?.tmdbId)
        // Flutter 每一轮都会再改一次。
        let flutterSecond = try await exact.service(behavior: .flutterExact).repairSplitTvShows()
        XCTAssertEqual(flutterSecond, 1)
        await exact.close()
    }

    /// 已和 TMDB 匹配的剧集在目录未被拆散且标题正常时，`.hardened` 自动整理保留其 TMDB/人工标题（如「曼达洛人」「人生切割术」）；
    /// `.flutterExact` 仍保留 Flutter 原实现行为用于对照。
    func testTmdbTitledShowIsRetitledFromPathOnceAndKeepsItsMatch() async throws {
        func seed(_ lib: Library) async throws -> (String, String) {
            let entry = MediaLibraryEntryFactory.fromSmbFile(
                host: "nas", domain: "", username: "guest",
                path: "/wd/电视剧/曼达洛人.第1季.The.Mandalorian.S01/The.Mandalorian.S01E01.mkv", share: "wd"
            )
            try await lib.add(entry)
            let enrichedRow = try await lib.media.findById(entry.media.id)
            var enriched = try XCTUnwrap(enrichedRow)
            let pathTitle = enriched.title
            enriched.title = "曼达洛人"
            enriched.posterPath = "https://image.tmdb.org/t/p/w500/mando.jpg"
            enriched.rating = "8.4"
            enriched.detailsJson = LibraryConsolidation.preservingSource(
                from: enriched.detailsJson, into: #"{"tmdbId":82856,"overview":"赏金猎人"}"#
            )
            enriched.isFavorite = true
            try await lib.media.upsertMedia(enriched)
            XCTAssertNotEqual(pathTitle, "曼达洛人")
            return (entry.media.id, pathTitle)
        }

        // hardened：保留已匹配的 TMDB 中文标题，不退回目录名。
        let lib = try await Library.inMemory()
        let (showId, pathTitle) = try await seed(lib)
        let first = try await lib.service().repairSplitTvShows()
        XCTAssertEqual(first, 0)
        guard let show = try await lib.media.findById(showId) else {
            return XCTFail("missing show")
        }
        XCTAssertEqual(show.title, "曼达洛人")
        XCTAssertEqual(show.posterPath, "https://image.tmdb.org/t/p/w500/mando.jpg")
        XCTAssertEqual(show.rating, "8.4")
        XCTAssertEqual(show.tmdbId, 82856)
        XCTAssertTrue(show.isFavorite)
        XCTAssertEqual(LibraryConsolidation.sourceScope(show), "smb|nas|wd")
        await lib.close()

        // flutterExact：对照原版行为，退回目录名但保留匹配信息。
        let exact = try await Library.inMemory()
        let (exactShowId, _) = try await seed(exact)
        let exactFirst = try await exact.service(behavior: .flutterExact).repairSplitTvShows()
        XCTAssertEqual(exactFirst, 1)
        guard let exactShow = try await exact.media.findById(exactShowId) else {
            return XCTFail("missing exactShow")
        }
        XCTAssertEqual(exactShow.title, pathTitle)
        XCTAssertEqual(exactShow.tmdbId, 82856)
        let exactSecond = try await exact.service(behavior: .flutterExact).repairSplitTvShows()
        XCTAssertEqual(exactSecond, 0)
        await exact.close()
    }

    /// 回归：演示库中的「人生切割术」（TMDB 已匹配，分集位于 `/NAS/TV/Severance/…`）
    /// 执行自动整理后标题仍保持「人生切割术」，不会被改成目录名「Severance」。
    func testAutoScanPreservesCuratedTmdbShowTitleAcrossRuns() async throws {
        let lib = try await Library.inMemory()
        let episodePath = "/NAS/TV/Severance/Season 1/Severance.S01E01.1080p.mkv"
        let parsed = MediaLibraryEntryFactory.fromSmbFile(
            host: "192.168.31.252", domain: "", username: "guest",
            path: episodePath, share: "NAS"
        )
        try await lib.add(parsed)
        guard var show = try await lib.media.findById(parsed.media.id) else {
            return XCTFail("missing seeded show")
        }
        show.title = "人生切割术"
        show.posterPath = "https://image.tmdb.org/t/p/w500/sev_zh.jpg"
        show.detailsJson = LibraryConsolidation.preservingSource(
            from: show.detailsJson, into: #"{"tmdbId":95396,"overview":"宏观数据精算部门"}"#
        )
        try await lib.media.upsertMedia(show)

        let result = await lib.service().runLocalPhase(config: AppConfig())
        XCTAssertEqual(result.retitledItems, 0)
        guard let after = try await lib.media.findById(parsed.media.id) else {
            return XCTFail("missing after show")
        }
        XCTAssertEqual(after.title, "人生切割术")
        XCTAssertEqual(after.tmdbId, 95396)
        await lib.close()
    }

    /// 加固：标题只差大小写 / 分隔符时不改写（真实库里的 `tv:severance`：TMDB 标题 "Severance"，文件名是小写）。
    func testRepairSplitShowsLeavesTitlesThatDifferOnlyInCaseOrSeparators() async throws {
        let episodePath = "/tv/rick.and.morty/Season 1/rick.and.morty.s01e01.mkv"
        let parsed = MediaLibraryEntryFactory.fromLocalPath(episodePath)
        XCTAssertEqual(parsed.media.type, .tv)
        let curatedTitle = "Rick and Morty"
        XCTAssertNotEqual(parsed.media.title, curatedTitle)
        XCTAssertEqual(
            LibraryConsolidation.normalizedShowTitle(parsed.media.title),
            LibraryConsolidation.normalizedShowTitle(curatedTitle)
        )

        func seed(_ lib: Library) async throws {
            try await lib.add(
                Media(id: parsed.media.id, title: curatedTitle, type: .tv, path: parsed.media.path,
                      fullPath: parsed.media.fullPath, posterPath: "https://image.tmdb.org/t/p/w500/rm.jpg",
                      detailsJson: #"{"tmdbId":60625}"#)
            )
            try await lib.add(
                Episode(id: episodePath, showId: parsed.media.id, seasonNumber: 1, episodeNumber: 1,
                        path: episodePath, fullPath: episodePath)
            )
        }

        let lib = try await Library.inMemory()
        try await seed(lib)
        let before = try await lib.snapshot()
        let repaired = try await lib.service().repairSplitTvShows()
        XCTAssertEqual(repaired, 0)
        let after = try await lib.snapshot()
        XCTAssertEqual(after, before)
        await lib.close()

        // Flutter 原行为：改回路径推导出的标题。
        let exact = try await Library.inMemory()
        try await seed(exact)
        let flutterRepaired = try await exact.service(behavior: .flutterExact).repairSplitTvShows()
        XCTAssertEqual(flutterRepaired, 1)
        let retitled = try await exact.media.findById(parsed.media.id)
        XCTAssertEqual(retitled?.title, parsed.media.title)
        await exact.close()
    }

    // MARK: 步骤 7：下载目录伪剧集

    private let geniusE01 = "/wd-downloads/aria2-downloads/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/"
        + "Genius.S01E01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA.mkv"
    private let geniusE02 = "/wd-downloads/aria2-downloads/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/"
        + "Genius.S01E02.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA.mkv"
    private let severanceE01 = "/wd-downloads/aria2-downloads/Severance.S01E01.1080p.WEB.H264.mkv"

    private func seedDumpShow(_ lib: Library) async throws {
        try await lib.add(
            Media(id: "tv:smb:scope:aria2-downloads", title: "aria2 downloads", type: .tv,
                  path: "tv:smb:scope:aria2-downloads", fullPath: "wd-downloads/aria2-downloads",
                  detailsJson: smbSource)
        )
        try await lib.add(
            Episode(id: "smb://nas" + geniusE01, showId: "tv:smb:scope:aria2-downloads",
                    seasonNumber: 1, episodeNumber: 1, title: "Genius 第一集",
                    path: "smb://nas" + geniusE01, fullPath: geniusE01, dateAdded: "2024-05-01T00:00:00.000"),
            Episode(id: "smb://nas" + geniusE02, showId: "tv:smb:scope:aria2-downloads",
                    seasonNumber: 1, episodeNumber: 2,
                    path: "smb://nas" + geniusE02, fullPath: geniusE02, dateAdded: "2024-05-02T00:00:00.000"),
            // 与 Genius 第一集撞了季集号的另一部剧。
            Episode(id: "smb://nas" + severanceE01, showId: "tv:smb:scope:aria2-downloads",
                    seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas" + severanceE01, fullPath: severanceE01, dateAdded: "2024-05-03T00:00:00.000")
        )
    }

    func testRepairDumpRootShowSplitsEpisodesIntoTheirRealShows() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await seedDumpShow(lib)
        let genius = MediaLibraryEntryFactory.fromLocalPath(geniusE01).media
        let severance = MediaLibraryEntryFactory.fromLocalPath(severanceE01).media
        XCTAssertNotEqual(genius.id, severance.id)
        XCTAssertFalse(genius.title.lowercased().contains("aria2"))

        let fixed = try await lib.service().repairDumpRootShows()

        // 三集全部迁走，空壳伪剧集被删除。
        XCTAssertEqual(fixed, 3)
        let shows = try await lib.shows()
        XCTAssertEqual(Set(shows.map(\.id)), [genius.id, severance.id])
        for show in shows {
            // 沿用原条目的 SMB 来源，播放时才找得到文件。
            XCTAssertEqual(LibraryConsolidation.sourceScope(show), "smb|nas|wd-downloads", show.id)
        }
        let episodes = try await lib.allEpisodes()
        XCTAssertEqual(episodes.count, 3)
        let e01 = try XCTUnwrap(episodes.first { $0.id == "smb://nas" + geniusE01 })
        XCTAssertEqual(e01.showId, genius.id)
        XCTAssertEqual(e01.title, "Genius 第一集")
        XCTAssertEqual(e01.path, "smb://nas" + geniusE01)
        XCTAssertEqual(e01.fullPath, geniusE01)
        XCTAssertEqual(e01.dateAdded, "2024-05-01T00:00:00.000")
        XCTAssertEqual(episodes.first { $0.id == "smb://nas" + geniusE02 }?.showId, genius.id)
        XCTAssertEqual(episodes.first { $0.id == "smb://nas" + severanceE01 }?.showId, severance.id)

        // 迁完之后是稳定状态。
        let settled = try await lib.snapshot()
        let again = try await lib.service().repairDumpRootShows()
        XCTAssertEqual(again, 0)
        let afterAgain = try await lib.snapshot()
        XCTAssertEqual(afterAgain, settled)
        await lib.close()
    }

    /// 记录与 Flutter 的差异：Flutter 按「去重后的分集」迁移，撞季集号的分集一轮只能迁走一条，
    /// 而且迁出去的剧集（路径仍在下载目录里）之后每一轮都会被重写一次。
    func testFlutterExactBehaviorNeedsSeveralPassesAndNeverSettles() async throws {
        let lib = try await Library.inMemory()
        try await seedDumpShow(lib)
        let service = lib.service(behavior: .flutterExact)

        let first = try await service.repairDumpRootShows()
        XCTAssertEqual(first, 2)
        let afterFirst = try await lib.shows()
        XCTAssertTrue(afterFirst.contains { $0.id == "tv:smb:scope:aria2-downloads" })

        let second = try await service.repairDumpRootShows()
        XCTAssertGreaterThan(second, 0)
        let third = try await service.repairDumpRootShows()
        XCTAssertGreaterThan(third, 0)
        await lib.close()
    }

    func testRepairDumpRootShowDeletesEmptyShellOnly() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await lib.add(
            // 没有分集的下载目录伪剧集：删掉。
            Media(id: "tv:btsync-data", title: "btsync data", type: .tv,
                  path: "/wd-downloads/btsync-data", fullPath: "/wd-downloads/btsync-data"),
            // 没有分集但不是下载目录的正常剧集：留下。
            Media(id: "tv:sherlock", title: "Sherlock", type: .tv, path: "/tv/Sherlock", fullPath: "/tv/Sherlock",
                  isFavorite: true),
            // 标题像下载目录的电影：这一步只看剧集。
            Media(id: "/m/Downloads.mkv", title: "Downloads", type: .movie,
                  path: "/m/Downloads.mkv", fullPath: "/m/Downloads.mkv")
        )

        let fixed = try await lib.service().repairDumpRootShows()

        XCTAssertEqual(fixed, 1)
        let ids = try await lib.media.allIds().sorted()
        XCTAssertEqual(ids, ["/m/Downloads.mkv", "tv:sherlock"])
        let again = try await lib.service().repairDumpRootShows()
        XCTAssertEqual(again, 0)
        await lib.close()
    }

    /// 真实库里的形态：迁出来的剧集（如 `tv:severance`）路径仍是下载目录，会再次命中「下载目录」判定。
    /// 加固后不再动它；`flutterExact` 记录 Flutter 每轮都清掉它海报的原行为。
    func testRepairDumpRootShowLeavesAlreadyRehomedShowUntouched() async throws {
        let parsed = MediaLibraryEntryFactory.fromLocalPath(severanceE01)
        let showDir = try XCTUnwrap(parsed.media.fullPath)
        XCTAssertTrue(MediaLibraryEntryFactory.isDumpOrInboxFolderName(PathUtil.basename(showDir)), showDir)

        func seed(_ lib: Library) async throws {
            try await lib.add(
                Media(id: parsed.media.id, title: parsed.media.title, type: .tv, path: showDir, fullPath: showDir,
                      posterPath: "https://image.tmdb.org/t/p/w500/severance.jpg", rating: "8.4",
                      detailsJson: #"{"tmdbId":95396,"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}"#,
                      isFavorite: true)
            )
            try await lib.add(
                Episode(id: "smb://nas" + severanceE01, showId: parsed.media.id, seasonNumber: 1, episodeNumber: 1,
                        path: "smb://nas" + severanceE01, fullPath: severanceE01)
            )
        }

        let lib = try await Library.legacyFlutterSchema()
        try await seed(lib)
        let before = try await lib.snapshot()
        let fixed = try await lib.service().repairDumpRootShows()
        XCTAssertEqual(fixed, 0)
        let after = try await lib.snapshot()
        XCTAssertEqual(after, before)
        await lib.close()

        let exact = try await Library.inMemory()
        try await seed(exact)
        let flutterFixed = try await exact.service(behavior: .flutterExact).repairDumpRootShows()
        XCTAssertEqual(flutterFixed, 1)
        let wiped = try await exact.media.findById(parsed.media.id)
        XCTAssertNil(wiped?.posterPath)
        await exact.close()
    }

    func testRepairDumpRootShowKeepsMetadataOfExistingTargetShow() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await seedDumpShow(lib)
        let genius = MediaLibraryEntryFactory.fromLocalPath(geniusE01).media
        // 目标剧集已经在库里，带用户的收藏与 TMDB 匹配。
        try await lib.add(
            Media(id: genius.id, title: "天才", year: "2017", type: .tv, path: "/tv/Genius", fullPath: "/tv/Genius",
                  posterPath: "https://image.tmdb.org/t/p/w500/genius.jpg", rating: "8.2",
                  detailsJson: #"{"tmdbId":66524}"#, isFavorite: true)
        )

        let fixed = try await lib.service().repairDumpRootShows()

        XCTAssertEqual(fixed, 3)
        let targetRow = try await lib.media.findById(genius.id)
        let target = try XCTUnwrap(targetRow)
        XCTAssertEqual(target.title, "天才")
        XCTAssertEqual(target.year, "2017")
        XCTAssertEqual(target.posterPath, "https://image.tmdb.org/t/p/w500/genius.jpg")
        XCTAssertEqual(target.rating, "8.2")
        XCTAssertEqual(target.tmdbId, 66524)
        XCTAssertEqual(target.path, "/tv/Genius")
        XCTAssertTrue(target.isFavorite)
        let geniusEpisodes = try await lib.episodes.fetchEpisodes(showId: genius.id)
        XCTAssertEqual(geniusEpisodes.map(\.episodeNumber), [1, 2])
        let dump = try await lib.media.findById("tv:smb:scope:aria2-downloads")
        XCTAssertNil(dump)
        await lib.close()
    }

    // MARK: 幂等

    /// 把各步骤会处理的脏数据都放进一个旧 schema 的库里：第一轮全部整理完，第二轮必须什么都不做。
    func testSecondRunIsNoOp() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await seedMessyLibrary(lib)

        let first = await lib.service().run(config: AppConfig())

        XCTAssertNil(first.failureMessage)
        XCTAssertTrue(first.hasChanges)
        XCTAssertGreaterThan(first.purgedJunkItems, 0)
        XCTAssertGreaterThan(first.purgedFakeEpisodes, 0)
        XCTAssertGreaterThan(first.repairedEpisodeNumbers, 0)
        XCTAssertGreaterThan(first.removedDuplicateEpisodes, 0)
        XCTAssertGreaterThan(first.retitledDirtyTitles, 0)
        XCTAssertGreaterThan(first.repairedSplitShows, 0)
        XCTAssertGreaterThan(first.repairedDumpShows, 0)
        XCTAssertEqual(
            first.retitledItems,
            first.retitledDirtyTitles + first.purgedJunkItems + first.purgedFakeEpisodes
                + first.repairedEpisodeNumbers + first.removedDuplicateEpisodes
                + first.repairedSplitShows + first.repairedDumpShows
        )
        let settled = try await lib.snapshot()

        for round in 2...3 {
            let next = await lib.service().run(config: AppConfig())
            var expected = LibraryAutoScanResult()
            expected.skipped = true
            XCTAssertEqual(next, expected, "第 \(round) 轮")
            XCTAssertFalse(next.hasChanges, "第 \(round) 轮")
            // 连 last_updated 都不应该变。
            let snapshot = try await lib.snapshot()
            XCTAssertEqual(snapshot, settled, "第 \(round) 轮")
        }
        await lib.close()
    }

    /// 后面的步骤会给前面的步骤「喂」新活：分集从下载目录伪剧集迁进一部已有的空剧集之后，
    /// 这部剧才第一次有路径可以推导标题。同一轮里必须收敛，不能留到下一次启动。
    func testRunSettlesWhenLaterStepsCreateWorkForEarlierOnes() async throws {
        let lib = try await Library.legacyFlutterSchema()
        // 两部剧的分集都直接平铺在下载目录里。
        let geniusFlat = "/wd-downloads/aria2-downloads/Genius.S01E02.1080p.WEB.H264.mkv"
        let wireFlat = "/wd-downloads/aria2-downloads/The.Wire.S01E01.1080p.WEB.H264.mkv"
        let genius = MediaLibraryEntryFactory.fromLocalPath(geniusFlat).media
        let wire = MediaLibraryEntryFactory.fromLocalPath(wireFlat).media
        let severance = MediaLibraryEntryFactory.fromLocalPath(severanceE01).media
        try await lib.add(
            Media(id: "tv:smb:scope:aria2-downloads", title: "aria2 downloads", type: .tv,
                  path: "tv:smb:scope:aria2-downloads", fullPath: "wd-downloads/aria2-downloads",
                  detailsJson: smbSource),
            // 已经在库里的目标剧集：还没有分集，带用户的收藏与 TMDB 匹配，应保留「天才」。
            Media(id: genius.id, title: "天才", year: "2017", type: .tv, path: "/tv/Genius", fullPath: "/tv/Genius",
                  posterPath: "https://image.tmdb.org/t/p/w500/genius.jpg", rating: "8.2",
                  detailsJson: #"{"tmdbId":66524}"#, isFavorite: true),
            // 尚未匹配 TMDB 且标题与路径解析不同的空剧集：迁入分集后应在下一轮改名为路径标题，验证多轮收敛。
            Media(id: wire.id, title: "火线旧标题", year: "2002", type: .tv, path: "/tv/The Wire", fullPath: "/tv/The Wire")
        )
        try await lib.add(
            Episode(id: "smb://nas" + severanceE01, showId: "tv:smb:scope:aria2-downloads",
                    seasonNumber: 1, episodeNumber: 1, path: "smb://nas" + severanceE01, fullPath: severanceE01),
            Episode(id: "smb://nas" + geniusFlat, showId: "tv:smb:scope:aria2-downloads",
                    seasonNumber: 1, episodeNumber: 2, path: "smb://nas" + geniusFlat, fullPath: geniusFlat),
            Episode(id: "smb://nas" + wireFlat, showId: "tv:smb:scope:aria2-downloads",
                    seasonNumber: 1, episodeNumber: 1, path: "smb://nas" + wireFlat, fullPath: wireFlat)
        )
        let recorder = StepRecorder()

        let first = await lib.service().run(config: AppConfig()) { step, count in
            await recorder.record(step, count)
        }

        XCTAssertNil(first.failureMessage)
        XCTAssertEqual(first.repairedDumpShows, 3)
        let shows = try await lib.shows()
        XCTAssertEqual(Set(shows.map(\.id)), [genius.id, wire.id, severance.id])
        // 已匹配 TMDB 的「天才」保留中文标题与海报/收藏；未匹配的「火线旧标题」在迁入分集后改回路径标题。
        guard let target = try await lib.media.findById(genius.id) else {
            return XCTFail("missing genius target")
        }
        XCTAssertEqual(target.title, "天才")
        XCTAssertEqual(target.posterPath, "https://image.tmdb.org/t/p/w500/genius.jpg")
        XCTAssertEqual(target.tmdbId, 66524)
        XCTAssertTrue(target.isFavorite)
        guard let wireAfter = try await lib.media.findById(wire.id) else {
            return XCTFail("missing wire target")
        }
        XCTAssertEqual(wireAfter.title, wire.title)
        let targetEpisodes = try await lib.episodes.fetchEpisodes(showId: genius.id)
        XCTAssertEqual(targetEpisodes.map(\.id), ["smb://nas" + geniusFlat])
        // 整理步骤重复到没有改动为止：第 1 遍迁移，第 2 遍改名（未匹配剧集），第 3 遍确认收敛。
        let passes = await recorder.steps.filter { $0 == .purgeJunk }.count
        XCTAssertEqual(passes, 3)

        let settled = try await lib.snapshot()
        let second = await lib.service().run(config: AppConfig())
        XCTAssertFalse(second.hasChanges)
        let after = try await lib.snapshot()
        XCTAssertEqual(after, settled)
        await lib.close()
    }

    private func seedMessyLibrary(_ lib: Library) async throws {
        // 垃圾行。
        try await lib.add(
            Media(id: "/m/._Dune.2021.mkv", title: "Dune", type: .movie,
                  path: "/m/._Dune.2021.mkv", fullPath: "/m/._Dune.2021.mkv")
        )
        // 脏标题。
        try await lib.add(
            Media(id: "smb://nas/m/drishyam", title: "Drishyam 10bit MNHD FRDS", year: "2015", type: .movie,
                  path: "smb://nas/m/drishyam", fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv")
        )
        // 分集号错误 + AppleDouble 伴生分集 + 精确重复分集。
        let tang = "tv:smb:scope:唐朝诡事录"
        try await lib.add(
            Media(id: tang, title: "唐朝诡事录", type: .tv, path: tang,
                  fullPath: "wd-downloads/aria2-downloads/唐朝诡事录.4K.内封", detailsJson: smbSource)
        )
        try await lib.add(
            Episode(id: "tang-09", showId: tang, seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/09.mkv",
                    fullPath: "/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/09.mkv"),
            Episode(id: "tang-22", showId: tang, seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/22.mkv",
                    fullPath: "/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/22.mkv"),
            Episode(id: "tang-22-dup", showId: tang, seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/22.mkv",
                    fullPath: "/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/22.mkv"),
            Episode(id: "tang-sidecar", showId: tang, seasonNumber: 1, episodeNumber: 9,
                    path: "/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/._09.mkv",
                    fullPath: "/wd-downloads/aria2-downloads/唐朝诡事录.4K.内封/._09.mkv"),
            Episode(id: "\(tang)_s1e1", showId: tang, seasonNumber: 1, episodeNumber: 1, path: tang, fullPath: tang)
        )
        // 按季拆散的剧集。
        try await lib.add(
            Media(id: "tv:smb:scope:s01", title: "S01", type: .tv, path: "tv:smb:scope:s01",
                  fullPath: "btsync-data/生活大爆炸 1-10 季/S01.第一季",
                  posterPath: "https://image.tmdb.org/t/p/w500/wrong.jpg",
                  detailsJson: #"{"tmdbId":999,"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}"#),
            Media(id: "tv:smb:scope:s02", title: "S02", type: .tv, path: "tv:smb:scope:s02",
                  fullPath: "btsync-data/生活大爆炸 1-10 季/S02.第二季", detailsJson: smbSource)
        )
        try await lib.add(
            Episode(id: "bbt-s01e01", showId: "tv:smb:scope:s01", seasonNumber: 1, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/btsync-data/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv",
                    fullPath: "/btsync-data/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv"),
            Episode(id: "bbt-s02e01", showId: "tv:smb:scope:s02", seasonNumber: 2, episodeNumber: 1,
                    path: "smb://nas/wd-downloads/btsync-data/生活大爆炸 1-10 季/S02.第二季/S02E01.mkv",
                    fullPath: "/btsync-data/生活大爆炸 1-10 季/S02.第二季/S02E01.mkv")
        )
        // 下载目录伪剧集（含撞季集号的两部剧）+ 空壳伪剧集。
        try await seedDumpShow(lib)
        try await lib.add(
            Media(id: "tv:btsync-data", title: "btsync data", type: .tv,
                  path: "/wd-downloads/btsync-data", fullPath: "/wd-downloads/btsync-data")
        )
        // 各来源的正常条目 + 收藏 + 播放进度。
        try await seedCleanLibrary(lib)
    }

    // MARK: 不该动的数据

    /// 由各来源的入库工厂生成的正常条目（本地 / SMB / WebDAV / Emby），加上收藏、TMDB 匹配与播放进度：
    /// 自动整理必须一个字段都不动。
    func testCleanLibraryFromEverySourceIsLeftExactlyAsIs() async throws {
        for makeLibrary in [Library.inMemory, Library.legacyFlutterSchema] {
            let lib = try await makeLibrary()
            try await seedCleanLibrary(lib)
            let before = try await lib.snapshot()
            XCTAssertFalse(before.isEmpty)

            let result = await lib.service().run(config: AppConfig())

            XCTAssertNil(result.failureMessage)
            var expected = LibraryAutoScanResult()
            expected.skipped = true
            XCTAssertEqual(result, expected)
            let after = try await lib.snapshot()
            XCTAssertEqual(after, before)
            await lib.close()
        }
    }

    private func seedCleanLibrary(_ lib: Library) async throws {
        // 本地：电影 + 多季剧集。
        for path in [
            "/Volumes/media/Movies/Dune.2021.1080p.mkv",
            "/Volumes/media/TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv",
            "/Volumes/media/TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E02.mkv",
            "/Volumes/media/TV/Breaking Bad (2008)/Season 02/Breaking.Bad.S02E01.mkv",
        ] {
            try await lib.add(MediaLibraryEntryFactory.fromLocalPath(path))
        }
        // SMB：电影 + 中文季目录剧集 + 纯数字文件名的剧集。
        for path in [
            "/wd/电影/Inception.2010.1080p.BluRay.mkv",
            "/wd/电视剧/绝命毒师/S01/Breaking.Bad.S01E01.mkv",
            "/wd/电视剧/绝命毒师/S02/Breaking.Bad.S02E03.mkv",
            "/wd/电视剧/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv",
            "/wd/电视剧/生活大爆炸 1-10 季/S05.第五季/S05E01.mkv",
            "/wd/电视剧/唐朝诡事录.4K.内封/09.mkv",
            "/wd/电视剧/唐朝诡事录.4K.内封/22.mkv",
        ] {
            try await lib.add(
                MediaLibraryEntryFactory.fromSmbFile(host: "nas", domain: "", username: "guest", path: path, share: "wd")
            )
        }
        // WebDAV：电影 + 剧集。
        for path in [
            "/Movies/Arrival.2016.2160p.mkv",
            "/TV/Dark/Season 1/Dark.S01E01.mkv",
            "/TV/Dark/Season 2/Dark.S02E01.mkv",
        ] {
            try await lib.add(
                MediaLibraryEntryFactory.fromWebDavFile(baseUrl: "https://dav.example.com/dav", relativePath: path)
            )
        }
        // Emby：电影 + 带分集的剧集。
        let embyBase = "http://emby.local:8096"
        try await lib.add(
            MediaLibraryEntryFactory.fromEmbyMovieOrShow(
                baseUrl: embyBase, itemId: "501", title: "Interstellar", year: "2014", isSeries: false,
                posterUrl: "http://emby.local:8096/Items/501/Images/Primary", overview: "星际穿越"
            )
        )
        let embyShow = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
            baseUrl: embyBase, itemId: "900", title: "Severance", year: "2022", isSeries: true,
            posterUrl: "http://emby.local:8096/Items/900/Images/Primary"
        )
        try await lib.add(embyShow)
        try await lib.add(
            MediaLibraryEntryFactory.fromEmbyEpisode(
                showId: embyShow.id, itemId: "1001", seasonNumber: 1, episodeNumber: 1, title: "Good News About Hell"
            ),
            MediaLibraryEntryFactory.fromEmbyEpisode(
                showId: embyShow.id, itemId: "1002", seasonNumber: 1, episodeNumber: 2, title: "Half Loop"
            )
        )

        // 收藏 + TMDB 匹配（标题保持入库时的样子）。
        let cleanIds = Set(
            (try await lib.media.fetchAllMedia()).map(\.id).filter { !$0.contains("aria2") && !$0.contains("btsync") }
        )
        for (index, media) in try await lib.media.fetchAllMedia().sorted(by: { $0.id < $1.id }).enumerated()
        where cleanIds.contains(media.id) && seededCleanSources(media) {
            var updated = media
            updated.isFavorite = true
            updated.posterPath = media.posterPath ?? "https://image.tmdb.org/t/p/w500/poster.jpg"
            updated.rating = "8.0"
            updated.detailsJson = LibraryConsolidation.preservingSource(
                from: media.detailsJson,
                // 每个条目一个不同的 TMDB id，避免被当成同一部剧合并。
                into: #"{"tmdbId":\#(70_000 + index),"overview":"简介","genres":["剧情"]}"#
            )
            try await lib.media.upsertMedia(updated)
        }

        // 播放进度与其它配置行。
        try await lib.setConfig("app_config", #"{"tmdbApiKey":""}"#)
        try await lib.setConfig(
            "playback_progress:/Volumes/media/Movies/Dune.2021.1080p.mkv",
            #"{"mediaId":"/Volumes/media/Movies/Dune.2021.1080p.mkv","positionMs":120000,"durationMs":7200000}"#
        )
        try await lib.setConfig(
            "playback_progress:emby-ep|1001",
            #"{"mediaId":"emby-ep|1001","positionMs":60000,"durationMs":3000000}"#
        )
        try await lib.setConfig("tmdb_season:1396:1", #"{"episodes":[]}"#)
    }

    /// `seedCleanLibrary` 自己放进去的条目（按路径前缀识别），用来与脏数据用例里的其它条目区分开。
    private func seededCleanSources(_ media: Media) -> Bool {
        media.id.hasPrefix("/Volumes/media/")
            || media.id == "tv:breaking-bad"
            || media.id.hasPrefix("smb://nas/wd/")
            || media.id.hasPrefix("tv:smb:bmFzfHdk:")
            || media.id.hasPrefix("webdav|")
            || media.id.hasPrefix("tv:webdav:")
            || media.id.hasPrefix("emby|")
    }

    /// 整理过程不碰 `config` 表：播放进度、TMDB 缓存等都原样保留，哪怕对应的条目被合并或删除了。
    func testHygieneNeverTouchesConfigTable() async throws {
        let lib = try await Library.legacyFlutterSchema()
        try await seedMessyLibrary(lib)
        try await lib.setConfig("playback_progress:tv:smb:scope:s02", #"{"mediaId":"tv:smb:scope:s02","positionMs":1}"#)
        try await lib.setConfig("playback_progress:/m/._Dune.2021.mkv", #"{"mediaId":"/m/._Dune.2021.mkv","positionMs":2}"#)
        let before = try await lib.snapshot().filter { $0.hasPrefix("config ") }
        XCTAssertEqual(before.count, 6)

        let result = await lib.service().run(config: AppConfig())

        XCTAssertNil(result.failureMessage)
        XCTAssertTrue(result.hasChanges)
        let after = try await lib.snapshot().filter { $0.hasPrefix("config ") }
        XCTAssertEqual(after, before)
        await lib.close()
    }

    // MARK: 元数据补全分支（aiEntitled）

    func testEnrichmentOnlyRunsWithTmdbKeyAndMissingPosters() async throws {
        let lib = try await Library.inMemory()
        try await lib.add(
            Media(id: "/m/Dune.2021.mkv", title: "Dune", year: "2021", type: .movie,
                  path: "/m/Dune.2021.mkv", fullPath: "/m/Dune.2021.mkv",
                  posterPath: "https://image.tmdb.org/t/p/w500/dune.jpg")
        )
        let recorder = EnrichRecorder()
        let enricher: LibraryAutoScanService.Enricher = { ids, apiKey, llmClient, aiEntitled in
            await recorder.record(
                .init(ids: ids, apiKey: apiKey, llmProviderId: llmClient?.providerId, aiEntitled: aiEntitled)
            )
            return LibraryMetadataSyncResult(requestedItems: ids.count, updatedItems: ids.count, failedItems: 0)
        }
        let service = lib.service(enricher: enricher)

        // 没有 TMDB Key：不补全。
        try await lib.add(
            Media(id: "/m/Arrival.2016.mkv", title: "Arrival", year: "2016", type: .movie,
                  path: "/m/Arrival.2016.mkv", fullPath: "/m/Arrival.2016.mkv"),
            Media(id: "/m/Tenet.2020.mkv", title: "Tenet", year: "2020", type: .movie,
                  path: "/m/Tenet.2020.mkv", fullPath: "/m/Tenet.2020.mkv", posterPath: "")
        )
        let noKey = await service.run(config: AppConfig(tmdbApiKey: "  "))
        XCTAssertEqual(noKey.enrichedItems, 0)
        var calls = await recorder.calls
        XCTAssertTrue(calls.isEmpty)

        // 有 Key：只把缺海报（NULL 或空串）的条目交给补全。
        let withKey = await service.run(config: AppConfig(tmdbApiKey: " key-123 "))
        XCTAssertNil(withKey.failureMessage)
        XCTAssertEqual(withKey.enrichedItems, 2)
        XCTAssertTrue(withKey.hasChanges)
        calls = await recorder.calls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(Set(calls[0].ids), ["/m/Arrival.2016.mkv", "/m/Tenet.2020.mkv"])
        XCTAssertEqual(calls[0].apiKey, "key-123")

        // 都有海报之后不再调用。
        for id in ["/m/Arrival.2016.mkv", "/m/Tenet.2020.mkv"] {
            let mediaRow = try await lib.media.findById(id)
            var media = try XCTUnwrap(mediaRow)
            media.posterPath = "https://image.tmdb.org/t/p/w500/x.jpg"
            try await lib.media.upsertMedia(media)
        }
        let complete = await service.run(config: AppConfig(tmdbApiKey: "key-123"))
        XCTAssertEqual(complete.enrichedItems, 0)
        XCTAssertFalse(complete.hasChanges)
        calls = await recorder.calls
        XCTAssertEqual(calls.count, 1)
        await lib.close()
    }

    func testAiEntitlementDecidesWhichLlmClientReachesEnrichment() async throws {
        let lib = try await Library.inMemory()
        try await lib.add(
            Media(id: "/m/Arrival.2016.mkv", title: "Arrival", year: "2016", type: .movie,
                  path: "/m/Arrival.2016.mkv", fullPath: "/m/Arrival.2016.mkv")
        )
        let recorder = EnrichRecorder()
        let service = lib.service(
            enricher: { ids, apiKey, llmClient, aiEntitled in
                await recorder.record(
                    .init(ids: ids, apiKey: apiKey, llmProviderId: llmClient?.providerId, aiEntitled: aiEntitled)
                )
                return LibraryMetadataSyncResult(requestedItems: ids.count, updatedItems: 0, failedItems: ids.count)
            },
            llmClientProvider: { _ in StubLlm(providerId: "from-config") }
        )
        let config = AppConfig(tmdbApiKey: "key")

        // 未解锁：即使传了客户端、配置里也有模型，也不走 AI 识别。
        _ = await service.run(config: config, llmClient: StubLlm(providerId: "explicit"), aiEntitled: false)
        // 已解锁 + 显式客户端：用显式的。
        _ = await service.run(config: config, llmClient: StubLlm(providerId: "explicit"), aiEntitled: true)
        // 已解锁 + 没传客户端：按配置构建。
        _ = await service.run(config: config, aiEntitled: true)
        // 缺省参数等同于未解锁。
        _ = await service.run(config: config)

        let calls = await recorder.calls
        XCTAssertEqual(calls.map(\.aiEntitled), [false, true, true, false])
        XCTAssertEqual(calls.map(\.llmProviderId), [nil, "explicit", "from-config", nil])
        await lib.close()
    }

    func testEnrichmentFailureKeepsCompletedHygieneCounts() async throws {
        let lib = try await Library.inMemory()
        try await lib.add(
            Media(id: "smb://nas/m/drishyam", title: "Drishyam 10bit MNHD FRDS", year: "2015", type: .movie,
                  path: "smb://nas/m/drishyam", fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv")
        )
        let service = lib.service(enricher: { _, _, _, _ in throw EnrichFailure() })

        let result = await service.run(config: AppConfig(tmdbApiKey: "key"))

        XCTAssertEqual(result.failureMessage, "TMDB 不可用")
        XCTAssertEqual(result.retitledDirtyTitles, 1)
        XCTAssertEqual(result.retitledItems, 1)
        XCTAssertEqual(result.enrichedItems, 0)
        let fixed = try await lib.media.findById("smb://nas/m/drishyam")
        XCTAssertEqual(fixed?.title, "Drishyam")
        await lib.close()
    }

    /// 没有 TMDB Key 时，只有前面确实修复过剧集才会再合并一次（Flutter 的 else-if 分支）。
    func testConsolidatesAgainAfterRepairOnlyWithoutTmdbKey() async throws {
        let lib = try await Library.inMemory()
        try await lib.add(
            Media(id: "tv:btsync-data", title: "btsync data", type: .tv,
                  path: "/wd-downloads/btsync-data", fullPath: "/wd-downloads/btsync-data")
        )
        let recorder = StepRecorder()

        let repaired = await lib.service().run(config: AppConfig()) { step, count in
            await recorder.record(step, count)
        }
        XCTAssertEqual(repaired.repairedDumpShows, 1)
        var steps = await recorder.steps
        XCTAssertEqual(steps.last, .consolidateAfterRepair)

        let idle = StepRecorder()
        _ = await lib.service().run(config: AppConfig()) { step, count in
            await idle.record(step, count)
        }
        steps = await idle.steps
        XCTAssertFalse(steps.contains(.consolidateAfterRepair))
        XCTAssertFalse(steps.contains(.enrichMetadata))
        await lib.close()
    }

    // MARK: 真实数据只读演练

    /// 用真实媒体库的**副本**演练一遍自动整理，并打印每个步骤的改动明细。
    ///
    /// 只在设置了环境变量 `FILMLY_AUTOSCAN_REAL_DB`（旧 Flutter 格式 `open_filmly.sqlite` 的路径）时运行：
    /// 源文件先复制到临时目录，再用 `LegacyDatabaseMigrator` 迁移成原生库，全程不写源文件；
    /// 元数据补全被替换成不联网的空实现。
    ///
    /// 可选环境变量：
    /// - `FILMLY_AUTOSCAN_DUMP_DIR`：把每种行为跑完后的三张表快照写到这个目录（用于和 Flutter 的输出逐行比对）。
    /// - `FILMLY_AUTOSCAN_ROUNDS`：连续跑几轮，缺省 3。
    /// - `FILMLY_AUTOSCAN_NO_TMDB=1`：忽略库里保存的配置，按「未配置 TMDB Key」跑（与 Flutter 对照时用）。
    func testRealLibraryDryRun() async throws {
        guard let source = ProcessInfo.processInfo.environment["FILMLY_AUTOSCAN_REAL_DB"], !source.isEmpty else {
            throw XCTSkip("未设置 FILMLY_AUTOSCAN_REAL_DB，跳过真实数据演练")
        }
        let sourceURL = URL(fileURLWithPath: source)
        XCTAssertFalse(source.contains("/Library/"), "只能对副本演练，不要指向真实库")
        let environment = ProcessInfo.processInfo.environment
        let rounds = max(1, Int(environment["FILMLY_AUTOSCAN_ROUNDS"] ?? "") ?? 3)
        let ignoreStoredConfig = environment["FILMLY_AUTOSCAN_NO_TMDB"] == "1"

        for behavior in [LibraryAutoScanService.Behavior.hardened, .flutterExact] {
            let label = behavior == .hardened ? "hardened" : "flutterExact"
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("filmly_autoscan_dryrun_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: workDir) }

            let legacyCopy = workDir.appendingPathComponent("open_filmly.sqlite")
            try FileManager.default.copyItem(at: sourceURL, to: legacyCopy)
            let db = try await AppDatabase.open(path: workDir.appendingPathComponent("open_filmly.db").path)
            let migration = try await LegacyDatabaseMigrator.migrateIfNeeded(into: db, candidatePaths: [legacyCopy])
            XCTAssertTrue(migration.migrated)
            report("[\(label)] 迁移完成：media=\(migration.mediaCount) episodes=\(migration.episodeCount) "
                + "config=\(migration.configCount)")

            let config = ignoreStoredConfig
                ? AppConfig()
                : try await ConfigRepository(appDatabase: db).loadAppConfig()
            report("[\(label)] 配置：autoScanOnStartup=\(config.autoScanOnStartup) "
                + "selectedFolders=\(config.selectedFolders.count) tmdbKey=\(config.tmdbApiKey.isEmpty ? "无" : "有")")

            let mediaRepo = MediaRepository(appDatabase: db)
            let episodeRepo = EpisodeRepository(appDatabase: db)
            let differ = DryRunDiffer(db: db, label: label)
            try await differ.prime()
            let service = LibraryAutoScanService(
                appDatabase: db,
                // 不联网：只记录会被送去补全的条目数，并像真实实现那样在最后合并一次剧集。
                enricher: { ids, _, _, _ in
                    await differ.note("补全（已替换为空实现）：将请求 \(ids.count) 个缺海报条目")
                    try await mediaRepo.consolidateAllTvShows(episodeRepository: episodeRepo)
                    return LibraryMetadataSyncResult(requestedItems: ids.count, updatedItems: 0, failedItems: 0)
                },
                llmClientProvider: { _ in nil },
                behavior: behavior
            )

            for round in 1...rounds {
                await differ.note("===== 第 \(round) 轮 =====")
                let result = await service.run(config: config) { step, count in
                    await differ.stepFinished(step, count)
                }
                XCTAssertNil(result.failureMessage, "[\(label)] 第 \(round) 轮")
                await differ.note(
                    "第 \(round) 轮汇总：imported=\(result.importedItems) enriched=\(result.enrichedItems) "
                        + "hygiene=\(result.retitledItems) hasChanges=\(result.hasChanges) skipped=\(result.skipped)"
                )
                if behavior == .hardened, round >= 2 {
                    XCTAssertFalse(result.hasChanges, "[hardened] 第 \(round) 轮必须是 no-op")
                    XCTAssertEqual(result.retitledItems, 0)
                }
            }

            let finalMedia = try await db.db.scalarInt("SELECT COUNT(*) FROM media;")
            let finalEpisodes = try await db.db.scalarInt("SELECT COUNT(*) FROM episodes;")
            let finalConfig = try await db.db.scalarInt("SELECT COUNT(*) FROM config;")
            await differ.note("最终：media=\(finalMedia) episodes=\(finalEpisodes) config=\(finalConfig)")
            for line in await differ.lines {
                report(line)
            }
            if let dumpDir = environment["FILMLY_AUTOSCAN_DUMP_DIR"], !dumpDir.isEmpty {
                let lines = try await Library(db: db, media: mediaRepo, episodes: episodeRepo, directory: nil)
                    .snapshot()
                let name = "swift-\(label)\(ignoreStoredConfig ? "-notmdb" : "")-r\(rounds).txt"
                try lines.joined(separator: "\n").write(
                    toFile: dumpDir + "/" + name, atomically: true, encoding: .utf8
                )
            }
            await db.close()
        }
    }

    private func report(_ line: String) {
        print("[autoscan-dryrun] " + line)
    }

    // MARK: 辅助

    private func makeTempFolder(files: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_autoscan_\(UUID().uuidString)", isDirectory: true)
        for relative in files {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            FileManager.default.createFile(atPath: url.path, contents: Data([0x00]))
        }
        return root
    }
}

// MARK: - 演练用的逐步比对

/// 在每个步骤结束时对 `media` / `episodes` / `config` 做快照，并与上一步比对，输出被删除 / 新增 / 改写的行。
private actor DryRunDiffer {
    private let db: AppDatabase
    private let label: String
    private var previous: [String: [String: [String: String]]] = [:]
    private(set) var lines: [String] = []

    init(db: AppDatabase, label: String) {
        self.db = db
        self.label = label
    }

    func prime() async throws {
        previous = try await capture()
    }

    func note(_ text: String) {
        lines.append("[\(label)] " + text)
    }

    func stepFinished(_ step: LibraryAutoScanStep, _ count: Int) async {
        guard let current = try? await capture() else {
            note("\(step.rawValue): 计数 \(count)（快照失败）")
            return
        }
        var changes: [String] = []
        for table in ["media", "episodes", "config"] {
            let old = previous[table] ?? [:]
            let new = current[table] ?? [:]
            for id in old.keys.sorted() where new[id] == nil {
                changes.append("  - 删除 \(table) \(id)  \(summary(table, old[id] ?? [:]))")
            }
            for id in new.keys.sorted() where old[id] == nil {
                changes.append("  + 新增 \(table) \(id)  \(summary(table, new[id] ?? [:]))")
            }
            for id in new.keys.sorted() {
                guard let before = old[id], let after = new[id], before != after else { continue }
                let fields = Set(before.keys).union(after.keys).sorted()
                    .filter { before[$0] != after[$0] && $0 != "last_updated" }
                    .map { "\($0): \(clip(before[$0])) → \(clip(after[$0]))" }
                changes.append("  ~ 改写 \(table) \(id)  " + (fields.isEmpty ? "(仅 last_updated)" : fields.joined(separator: "; ")))
            }
        }
        note("\(step.rawValue): 计数 \(count)，实际变动 \(changes.count) 行")
        for change in changes.prefix(40) {
            lines.append("[\(label)] " + change)
        }
        if changes.count > 40 {
            lines.append("[\(label)]   …其余 \(changes.count - 40) 行省略")
        }
        previous = current
    }

    private func summary(_ table: String, _ row: [String: String]) -> String {
        switch table {
        case "media":
            return "title=\(row["title"] ?? "") type=\(row["type"] ?? "") full_path=\(clip(row["full_path"]))"
        case "episodes":
            return "show=\(clip(row["show_id"])) S\(row["season_number"] ?? "?")E\(row["episode_number"] ?? "?") "
                + "path=\(clip(row["path"]))"
        default:
            return ""
        }
    }

    private func clip(_ value: String?) -> String {
        guard let value else { return "NULL" }
        return value.count > 90 ? String(value.prefix(90)) + "…" : value
    }

    private func capture() async throws -> [String: [String: [String: String]]] {
        var result: [String: [String: [String: String]]] = [:]
        for (table, key) in [("media", "id"), ("episodes", "id"), ("config", "key")] {
            var rows: [String: [String: String]] = [:]
            for row in try await db.db.query("SELECT * FROM \(table);") {
                var fields: [String: String] = [:]
                for (name, value) in row.columns {
                    switch value {
                    case .text(let text): fields[name] = text
                    case .integer(let number): fields[name] = String(number)
                    case .real(let number): fields[name] = String(number)
                    case .blob(let data): fields[name] = "<\(data.count) bytes>"
                    case .null: break
                    }
                }
                rows[row.string(key)] = fields
            }
            result[table] = rows
        }
        return result
    }
}
