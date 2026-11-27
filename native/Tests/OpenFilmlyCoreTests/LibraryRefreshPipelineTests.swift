import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 媒体库刷新链路的补充测试：
/// - TMDB「匹配失败」记忆与退避（`MetadataMatchMemory` / `LibraryMetadataSyncService.enrich`）；
/// - 自动整理拆成「本地阶段 + 联网补全阶段」之后的行为（`LibraryAutoScanService`）；
/// - 媒体库时间戳与 Flutter 版统一的格式，以及对旧 UTC `Z` 值的一次性修正。

// MARK: - 测试替身

private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start
    }

    var now: Date { lock.withLock { current } }

    func advance(days: Double) {
        lock.withLock { current = current.addingTimeInterval(days * 86_400) }
    }

    func rewind(days: Double) {
        advance(days: -days)
    }
}

/// 假的 TMDB：按片名决定搜不搜得到，并记录收到的请求。
private actor FakeTmdb: HTTPTransport {
    enum Mode: Sendable {
        case normal
        /// 传输层直接抛错（断网）。
        case offline
        /// 所有请求都返回这个状态码（限流 / 服务端故障 / Key 无效）。
        case status(Int)
    }

    /// 片名（搜索词）→ TMDB id。
    private var matches: [String: Int] = [:]
    /// 这些 id 的详情里没有海报。
    private var posterless: Set<Int> = []
    private var mode: Mode = .normal
    private(set) var searchQueries: [String] = []
    private(set) var detailIds: [Int] = []
    private(set) var requestHosts: Set<String> = []
    /// 收到某个搜索词 / 某个详情请求时先执行的钩子（用来模拟联网期间库被别人改动、任务被取消）。
    private var onSearch: [String: @Sendable () async -> Void] = [:]
    private var onDetails: [Int: @Sendable () async -> Void] = [:]

    func match(_ title: String, id: Int, hasPoster: Bool = true) {
        matches[title] = id
        if !hasPoster { posterless.insert(id) }
    }

    func setMode(_ mode: Mode) {
        self.mode = mode
    }

    func hookSearch(_ title: String, _ hook: @escaping @Sendable () async -> Void) {
        onSearch[title] = hook
    }

    func hookDetails(_ id: Int, _ hook: @escaping @Sendable () async -> Void) {
        onDetails[id] = hook
    }

    func resetLog() {
        searchQueries = []
        detailIds = []
    }

    var requestCount: Int { searchQueries.count + detailIds.count }

    func send(_ request: URLRequest) async throws -> HTTPResponseData {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return HTTPResponseData(statusCode: 400)
        }
        requestHosts.insert(url.host ?? "")
        let path = url.path
        let query = components.queryItems?.first { $0.name == "query" }?.value ?? ""
        let isSearch = path.contains("/search/")
        if isSearch {
            searchQueries.append(query)
            if let hook = onSearch[query] { await hook() }
        } else {
            let id = Int(url.lastPathComponent) ?? 0
            detailIds.append(id)
            if let hook = onDetails[id] { await hook() }
        }

        switch mode {
        case .offline:
            throw URLError(.notConnectedToInternet)
        case .status(let code):
            return HTTPResponseData(statusCode: code, body: Data("{}".utf8))
        case .normal:
            break
        }

        if isSearch {
            guard let id = matches[query] else {
                return HTTPResponseData(statusCode: 200, body: Data(#"{"results":[]}"#.utf8))
            }
            let body = #"{"results":[{"id":\#(id),"title":"TMDB \#(id)","name":"TMDB \#(id)"}]}"#
            return HTTPResponseData(statusCode: 200, body: Data(body.utf8))
        }
        let id = Int(url.lastPathComponent) ?? 0
        let poster = posterless.contains(id) ? "null" : #""/poster\#(id).jpg""#
        let body = """
        {"id":\(id),"title":"TMDB \(id)","name":"TMDB \(id)","release_date":"2020-05-06",\
        "first_air_date":"2020-05-06","poster_path":\(poster),"vote_average":8.1,"overview":"简介",\
        "genres":[{"name":"剧情"}]}
        """
        return HTTPResponseData(statusCode: 200, body: Data(body.utf8))
    }
}

private struct Fixture {
    let db: AppDatabase
    let media: MediaRepository
    let episodes: EpisodeRepository
    let tmdb: FakeTmdb
    let clock: ClockBox
    let memory: MetadataMatchMemory
    let directory: URL?

    static let apiKey = "key-123"

    static func make(legacySchema: Bool = false) async throws -> Fixture {
        var directory: URL?
        let db: AppDatabase
        if legacySchema {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("filmly_refresh_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let path = dir.appendingPathComponent("open_filmly.db").path
            let raw = try SQLiteDatabase(path: path)
            try await raw.executeBatch(Self.flutterSchema)
            await raw.close()
            db = try await AppDatabase.open(path: path)
            directory = dir
        } else {
            db = try await AppDatabase.open()
        }
        let clock = ClockBox()
        return Fixture(
            db: db,
            media: MediaRepository(appDatabase: db),
            episodes: EpisodeRepository(appDatabase: db),
            tmdb: FakeTmdb(),
            clock: clock,
            memory: MetadataMatchMemory(appDatabase: db, clock: { clock.now }),
            directory: directory
        )
    }

    /// Flutter（drift）建出来的表结构，与用户真实库一致。
    static let flutterSchema = """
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
    """

    func close() async {
        await db.close()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func sync(
        apiBaseUrl: String? = nil,
        imageBaseUrl: String = TmdbMetadataService.defaultImageBaseUrl
    ) -> LibraryMetadataSyncService {
        LibraryMetadataSyncService(
            mediaRepository: media,
            episodeRepository: episodes,
            tmdb: TmdbMetadataService(
                transport: tmdb,
                baseUri: TmdbMetadataService.normalizeApiBaseUri(apiBaseUrl),
                imageBaseUrl: imageBaseUrl
            ),
            // 不真的去下载海报。
            posterPrefetcher: { _ in }
        )
    }

    func options(
        _ policy: MetadataMatchRetryPolicy = .respectBackoff,
        batchSize: Int = 10,
        maxTransient: Int = 5,
        onBatch: (@Sendable (MetadataEnrichProgress) async -> Void)? = nil
    ) -> MetadataEnrichOptions {
        MetadataEnrichOptions(
            memory: memory,
            retryPolicy: policy,
            batchSize: batchSize,
            onBatch: onBatch,
            throttleNanoseconds: 0,
            maxConsecutiveTransientFailures: maxTransient
        )
    }

    func autoScan() -> LibraryAutoScanService {
        let media = media
        let episodes = episodes
        let tmdb = tmdb
        return LibraryAutoScanService(
            appDatabase: db,
            llmClientProvider: { _ in nil },
            metadataSyncProvider: { config in
                LibraryMetadataSyncService(
                    mediaRepository: media,
                    episodeRepository: episodes,
                    tmdb: TmdbMetadataService(
                        transport: tmdb,
                        baseUri: TmdbMetadataService.normalizeApiBaseUri(config.tmdbApiBaseUrl),
                        imageBaseUrl: config.tmdbImageBaseUrl
                    ),
                    posterPrefetcher: { _ in }
                )
            },
            matchMemory: memory
        )
    }

    /// 用中文片名：TMDB 只搜一种语言，请求数好数。
    @discardableResult
    func addMovie(_ title: String, poster: String? = nil, favorite: Bool = false) async throws -> String {
        let id = "/m/\(title).mkv"
        try await media.upsertMedia(
            Media(id: id, title: title, year: "", type: .movie, path: id, fullPath: id,
                  posterPath: poster, isFavorite: favorite)
        )
        return id
    }

    func row(_ id: String) async throws -> Media? {
        try await media.findById(id)
    }
}

private func cancelCurrentTask() {
    withUnsafeCurrentTask { $0?.cancel() }
}

private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
private let newYork = TimeZone(identifier: "America/New_York")!

// MARK: - 匹配失败记忆

final class MetadataMatchMemoryTests: XCTestCase {
    func testRetryIntervalsBackOffAndCapAtThirtyDays() {
        let day: TimeInterval = 86_400
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: 1), 1 * day)
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: 2), 3 * day)
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: 3), 7 * day)
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: 4), 30 * day)
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: 50), 30 * day)
        // 异常值也落在合法档位上。
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: 0), 1 * day)
        XCTAssertEqual(MetadataMatchMemory.retryInterval(afterAttempts: -3), 1 * day)
    }

    func testFailuresAccumulateAndBecomeDueAfterEachInterval() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("冷门电影")

        var record = try await fx.memory.attempt(mediaId: id)
        XCTAssertNil(record)
        XCTAssertTrue(fx.memory.isDue(nil, fingerprint: "fp"))

        // 1 天 → 3 天 → 7 天 → 30 天 → 30 天。
        for (attempt, waitDays) in [(1, 1.0), (2, 3.0), (3, 7.0), (4, 30.0), (5, 30.0)] {
            let written = try await fx.memory.recordFailure(mediaId: id, fingerprint: "fp")
            XCTAssertEqual(written.attempts, attempt)
            record = try await fx.memory.attempt(mediaId: id)
            XCTAssertEqual(record?.attempts, attempt)
            XCTAssertEqual(record?.lastAttemptAt, fx.clock.now)
            XCTAssertFalse(fx.memory.isDue(record, fingerprint: "fp"), "第 \(attempt) 次失败后立刻重试")

            fx.clock.advance(days: waitDays - 0.01)
            XCTAssertFalse(fx.memory.isDue(record, fingerprint: "fp"), "第 \(attempt) 次失败后不到 \(waitDays) 天")
            fx.clock.advance(days: 0.02)
            XCTAssertTrue(fx.memory.isDue(record, fingerprint: "fp"), "第 \(attempt) 次失败后满 \(waitDays) 天")
        }
        await fx.close()
    }

    func testChangedFingerprintInvalidatesTheRecordAndRestartsTheCount() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("冷门电影")
        _ = try await fx.memory.recordFailure(mediaId: id, fingerprint: "old")
        _ = try await fx.memory.recordFailure(mediaId: id, fingerprint: "old")
        let record = try await fx.memory.attempt(mediaId: id)
        XCTAssertEqual(record?.attempts, 2)

        // 指纹变了：立即可以重试，再失败从 1 重新计。
        XCTAssertTrue(fx.memory.isDue(record, fingerprint: "new"))
        let restarted = try await fx.memory.recordFailure(mediaId: id, fingerprint: "new")
        XCTAssertEqual(restarted.attempts, 1)
        XCTAssertEqual(restarted.fingerprint, "new")
        await fx.close()
    }

    func testFingerprintCoversTitleYearTypePathAndTmdbSettings() {
        let base = Media(id: "a", title: "Dune", year: "2021", type: .movie, path: "/m/Dune.mkv", fullPath: "/m/Dune.mkv")
        func fp(
            _ media: Media, key: String = "k", api: String = "https://api.themoviedb.org/3",
            image: String = "https://image.tmdb.org/t/p"
        ) -> String {
            MetadataMatchMemory.fingerprint(media: media, apiKey: key, apiBaseUrl: api, imageBaseUrl: image)
        }
        let reference = fp(base)
        XCTAssertEqual(reference, fp(base))
        XCTAssertEqual(reference, fp(base, key: "  k \n"), "Key 两端的空白不算变化")

        var changed = base
        changed.title = "Dune Part One"
        XCTAssertNotEqual(reference, fp(changed))
        changed = base
        changed.year = "1984"
        XCTAssertNotEqual(reference, fp(changed))
        changed = base
        changed.type = .tv
        XCTAssertNotEqual(reference, fp(changed))
        changed = base
        changed.path = "/m2/Dune.mkv"
        XCTAssertNotEqual(reference, fp(changed))
        changed = base
        changed.fullPath = "/m2/Dune.mkv"
        XCTAssertNotEqual(reference, fp(changed))

        XCTAssertNotEqual(reference, fp(base, key: "other-key"))
        XCTAssertNotEqual(reference, fp(base, api: "https://tmdb.mirror.example/3"))
        XCTAssertNotEqual(reference, fp(base, image: "https://img.mirror.example/t/p"))

        // 与匹配无关的字段不影响指纹：收藏、海报、评分、详情、时间戳。
        changed = base
        changed.isFavorite = true
        changed.posterPath = "x"
        changed.rating = "9"
        changed.detailsJson = #"{"source":{"kind":"smb"}}"#
        changed.lastUpdated = "2026-01-01T00:00:00.000"
        XCTAssertEqual(reference, fp(changed))

        // 字段之间不会因为拼接而串位。
        let shifted = Media(id: "a", title: "Dune2021", year: "", type: .movie, path: "/m/Dune.mkv", fullPath: "/m/Dune.mkv")
        XCTAssertNotEqual(reference, fp(shifted))
    }

    func testClockMovedBackwardsDoesNotSkipForever() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("冷门电影")
        _ = try await fx.memory.recordFailure(mediaId: id, fingerprint: "fp")
        let record = try await fx.memory.attempt(mediaId: id)

        fx.clock.rewind(days: 400)
        XCTAssertTrue(fx.memory.isDue(record, fingerprint: "fp"))
        await fx.close()
    }

    func testTableIsCreatedLazilyWithoutTouchingFlutterTables() async throws {
        let fx = try await Fixture.make(legacySchema: true)
        func schema(_ table: String) async throws -> String {
            try await fx.db.db.query(
                "SELECT sql FROM sqlite_master WHERE name = ?;", arguments: [.text(table)]
            ).first?.string("sql") ?? ""
        }
        let before = [try await schema("media"), try await schema("episodes"), try await schema("config")]
        var tables = try await fx.db.db.tableNames()
        XCTAssertFalse(tables.contains(MetadataMatchMemory.tableName))

        let id = try await fx.addMovie("冷门电影")
        _ = try await fx.memory.recordFailure(mediaId: id, fingerprint: "fp")

        tables = try await fx.db.db.tableNames()
        XCTAssertTrue(tables.contains(MetadataMatchMemory.tableName))
        let after = [try await schema("media"), try await schema("episodes"), try await schema("config")]
        XCTAssertEqual(after, before)
        let configRows = try await fx.db.db.scalarInt("SELECT COUNT(*) FROM config;")
        XCTAssertEqual(configRows, 0, "记忆不写进 config 表")

        // 数据库被整体替换（恢复备份）后表可能消失：下次使用时重新建表，而不是报错。
        try await fx.db.db.executeBatch("DROP TABLE \(MetadataMatchMemory.tableName);")
        let empty = try await fx.memory.loadAll()
        XCTAssertTrue(empty.isEmpty)
        await fx.close()
    }

    func testClearPruneAndApiKeyIsNeverStoredInPlaintext() async throws {
        let fx = try await Fixture.make()
        let kept = try await fx.addMovie("留下的")
        let removed = try await fx.addMovie("会被删的")
        let mediaStored = try await fx.media.findById(kept)
        let media = try XCTUnwrap(mediaStored)
        let fingerprint = MetadataMatchMemory.fingerprint(
            media: media, apiKey: "super-secret-key", apiBaseUrl: "https://api.themoviedb.org/3",
            imageBaseUrl: "https://image.tmdb.org/t/p"
        )
        _ = try await fx.memory.recordFailure(mediaId: kept, fingerprint: fingerprint)
        _ = try await fx.memory.recordFailure(mediaId: removed, fingerprint: "fp")
        var count = try await fx.memory.count()
        XCTAssertEqual(count, 2)

        let dump = try await fx.db.db.query("SELECT * FROM \(MetadataMatchMemory.tableName);")
            .map { $0.columns.values.map { "\($0)" }.joined(separator: "|") }.joined(separator: "\n")
        XCTAssertFalse(dump.contains("super-secret-key"))

        // 条目从媒体库里删掉后，记录跟着清理。
        try await fx.media.deleteMedia(id: removed)
        let pruned = try await fx.memory.pruneOrphans()
        XCTAssertEqual(pruned, 1)
        let all = try await fx.memory.loadAll()
        XCTAssertEqual(Array(all.keys), [kept])

        try await fx.memory.clear(mediaId: kept)
        count = try await fx.memory.count()
        XCTAssertEqual(count, 0)

        _ = try await fx.memory.recordFailure(mediaId: kept, fingerprint: "fp")
        try await fx.memory.clearAll()
        count = try await fx.memory.count()
        XCTAssertEqual(count, 0)
        await fx.close()
    }

    func testMutationLockSerializesCriticalSections() async {
        let lock = LibraryMutationLock()
        let counter = ClockBox(Date(timeIntervalSince1970: 0))
        let overlaps = ClockBox(Date(timeIntervalSince1970: 0))
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var inside = false
            /// 进入临界区；已经有人在里面时返回 false。
            func enter() -> Bool { lock.withLock { if inside { return false }; inside = true; return true } }
            func leave() { lock.withLock { inside = false } }
        }
        let flag = Flag()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<40 {
                group.addTask {
                    await lock.withLock {
                        if !flag.enter() { overlaps.advance(days: 1) }
                        // 临界区里有挂起点，没有锁的话必然交错。
                        await Task.yield()
                        try? await Task.sleep(nanoseconds: 200_000)
                        counter.advance(days: 1)
                        flag.leave()
                    }
                }
            }
        }
        XCTAssertEqual(counter.now.timeIntervalSince1970, 40 * 86_400)
        XCTAssertEqual(overlaps.now.timeIntervalSince1970, 0)

        // 抛错也会释放锁。
        struct Boom: Error {}
        do {
            try await lock.withLock { () async throws -> Void in throw Boom() }
            XCTFail("应当抛错")
        } catch {}
        let value = await lock.withLock { 7 }
        XCTAssertEqual(value, 7)
    }
}

// MARK: - 带失败记忆的元数据补全

final class MetadataEnrichmentBackoffTests: XCTestCase {
    func testUnmatchedItemsAreRememberedAndSkippedUntilBackoffElapses() async throws {
        let fx = try await Fixture.make(legacySchema: true)
        let found = try await fx.addMovie("能搜到的")
        let missing = try await fx.addMovie("搜不到的")
        await fx.tmdb.match("能搜到的", id: 11)
        let sync = fx.sync()
        let ids = [found, missing]

        // 第一轮：两个都请求；一个匹配上，一个记为失败。
        let first = try await sync.enrich(mediaIds: ids, apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(first, LibraryMetadataSyncResult(requestedItems: 2, updatedItems: 1, failedItems: 1))
        let matched = try await fx.row(found)
        XCTAssertEqual(matched?.title, "TMDB 11")
        XCTAssertEqual(matched?.posterPath, "https://image.tmdb.org/t/p/w500/poster11.jpg")
        XCTAssertEqual(matched?.tmdbId, 11)
        var memory = try await fx.memory.loadAll()
        XCTAssertEqual(Array(memory.keys), [missing])
        XCTAssertEqual(memory[missing]?.attempts, 1)

        // 同一天再跑（等于再启动一次）：仍缺海报的那条在退避期内，一个请求都不发。
        await fx.tmdb.resetLog()
        let second = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(
            second,
            LibraryMetadataSyncResult(requestedItems: 1, updatedItems: 0, failedItems: 0, skippedItems: 1)
        )
        var requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 0)

        // 满 1 天后重试；再失败就要等 3 天。
        fx.clock.advance(days: 1.01)
        let third = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(third.failedItems, 1)
        XCTAssertEqual(third.skippedItems, 0)
        requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 1)
        memory = try await fx.memory.loadAll()
        XCTAssertEqual(memory[missing]?.attempts, 2)

        await fx.tmdb.resetLog()
        fx.clock.advance(days: 2)
        let fourth = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(fourth.skippedItems, 1)
        requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 0)

        // TMDB 后来收录了：到期重试时匹配上，记忆清除。
        fx.clock.advance(days: 1.01)
        await fx.tmdb.match("搜不到的", id: 22)
        let fifth = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(fifth.updatedItems, 1)
        let count = try await fx.memory.count()
        XCTAssertEqual(count, 0)
        await fx.close()
    }

    func testForcePolicyIgnoresMemoryButStillRecordsOutcome() async throws {
        let fx = try await Fixture.make()
        let missing = try await fx.addMovie("搜不到的")
        let sync = fx.sync()
        _ = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options())
        await fx.tmdb.resetLog()

        // 用户显式「重新匹配元数据」：退避期内也照样请求。
        let forced = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options(.force))
        XCTAssertEqual(forced.failedItems, 1)
        XCTAssertEqual(forced.skippedItems, 0)
        let requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 1)
        // 结果照常写回记忆：失败次数累加。
        let record = try await fx.memory.attempt(mediaId: missing)
        XCTAssertEqual(record?.attempts, 2)

        // 强制重试时匹配上了：清除记忆。
        await fx.tmdb.match("搜不到的", id: 5)
        let matched = try await sync.enrich(mediaIds: [missing], apiKey: Fixture.apiKey, options: fx.options(.force))
        XCTAssertEqual(matched.updatedItems, 1)
        let cleared = try await fx.memory.attempt(mediaId: missing)
        XCTAssertNil(cleared)
        await fx.close()
    }

    func testChangedTitlePathOrTmdbSettingsRetryImmediately() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("搜不到的")
        _ = try await fx.sync().enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())

        func retried(_ label: String, using sync: LibraryMetadataSyncService, apiKey: String = Fixture.apiKey) async throws {
            await fx.tmdb.resetLog()
            let result = try await sync.enrich(mediaIds: [id], apiKey: apiKey, options: fx.options())
            XCTAssertEqual(result.skippedItems, 0, label)
            XCTAssertEqual(result.failedItems, 1, label)
            let requests = await fx.tmdb.requestCount
            XCTAssertEqual(requests, 1, label)
            // 指纹变了之后失败次数从 1 重新计。
            let record = try await fx.memory.attempt(mediaId: id)
            XCTAssertEqual(record?.attempts, 1, label)
            // 紧接着用同样的条件再跑一次就被跳过。
            await fx.tmdb.resetLog()
            let again = try await sync.enrich(mediaIds: [id], apiKey: apiKey, options: fx.options())
            XCTAssertEqual(again.skippedItems, 1, label)
            let none = await fx.tmdb.requestCount
            XCTAssertEqual(none, 0, label)
        }

        // 标题变了（用户改名 / 整理步骤重新推导）。
        let mediaStored = try await fx.row(id)
        var media = try XCTUnwrap(mediaStored)
        media.title = "改过的标题"
        try await fx.media.upsertMedia(media)
        try await retried("标题变化", using: fx.sync())

        // 路径变了。
        media.fullPath = "/moved/改过的标题.mkv"
        try await fx.media.upsertMedia(media)
        try await retried("路径变化", using: fx.sync())

        // 换了 TMDB Key。
        try await retried("Key 变化", using: fx.sync(), apiKey: "another-key")

        // 换了接口镜像地址。
        try await retried("接口地址变化", using: fx.sync(apiBaseUrl: "https://tmdb.mirror.example/3"), apiKey: "another-key")
        let hosts = await fx.tmdb.requestHosts
        XCTAssertTrue(hosts.contains("tmdb.mirror.example"))

        // 换了图片镜像地址。
        try await retried(
            "图片地址变化",
            using: fx.sync(apiBaseUrl: "https://tmdb.mirror.example/3", imageBaseUrl: "https://img.mirror.example/t/p"),
            apiKey: "another-key"
        )
        await fx.close()
    }

    func testNetworkErrorsAndRateLimitsAreNotRememberedAsFailures() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("断网时的条目")
        let sync = fx.sync()

        for (label, mode) in [("断网", FakeTmdb.Mode.offline), ("限流 429", .status(429)), ("服务端 503", .status(503))] {
            await fx.tmdb.setMode(mode)
            let result = try await sync.enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())
            XCTAssertEqual(result.failedItems, 1, label)
            XCTAssertEqual(result.updatedItems, 0, label)
            let count = try await fx.memory.count()
            XCTAssertEqual(count, 0, "\(label) 不应记成匹配失败")
        }

        // 网络恢复后立刻重试并匹配上（没有被退避挡住）。
        await fx.tmdb.setMode(.normal)
        await fx.tmdb.match("断网时的条目", id: 9)
        let recovered = try await sync.enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(recovered.updatedItems, 1)
        XCTAssertEqual(recovered.skippedItems, 0)
        await fx.close()
    }

    func testConsecutiveTransientFailuresAbortTheRoundWithoutRecording() async throws {
        let fx = try await Fixture.make()
        var ids: [String] = []
        for index in 1...6 {
            ids.append(try await fx.addMovie("条目\(index)"))
        }
        await fx.tmdb.setMode(.offline)

        let result = try await fx.sync().enrich(
            mediaIds: ids, apiKey: Fixture.apiKey, options: fx.options(maxTransient: 2)
        )

        XCTAssertNotNil(result.abortReason)
        XCTAssertEqual(result.updatedItems, 0)
        XCTAssertEqual(result.failedItems, 6, "没来得及处理的也计入失败")
        // 连续 2 个条目失败就停：后面 4 个根本没请求。
        let queries = Set(await fx.tmdb.searchQueries)
        XCTAssertEqual(queries, ["条目1", "条目2"])
        let count = try await fx.memory.count()
        XCTAssertEqual(count, 0)
        await fx.close()
    }

    func testInvalidApiKeyAbortsImmediatelyAndRecordsNothing() async throws {
        let fx = try await Fixture.make()
        var ids: [String] = []
        for index in 1...5 {
            ids.append(try await fx.addMovie("条目\(index)"))
        }
        await fx.tmdb.setMode(.status(401))

        let result = try await fx.sync().enrich(mediaIds: ids, apiKey: "bad-key", options: fx.options())

        XCTAssertEqual(result.updatedItems, 0)
        XCTAssertEqual(result.failedItems, 5)
        XCTAssertNotNil(result.abortReason)
        let requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 1, "Key 无效时第一个请求之后就不再继续")
        let count = try await fx.memory.count()
        XCTAssertEqual(count, 0, "Key 无效不是条目的问题，不能记成匹配失败")
        await fx.close()
    }

    func testMatchWithoutPosterIsRememberedSoItIsNotRefetchedEveryLaunch() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("没有海报的")
        await fx.tmdb.match("没有海报的", id: 31, hasPoster: false)
        let sync = fx.sync()

        let first = try await sync.enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(first.updatedItems, 1)
        let mediaStored = try await fx.row(id)
        let media = try XCTUnwrap(mediaStored)
        XCTAssertEqual(media.tmdbId, 31)
        XCTAssertNil(media.posterPath)
        // 条目仍然「缺海报」：下次启动会再被挑出来，但在退避期内不再请求。
        let stillMissing = try await fx.media.idsWithoutPoster()
        XCTAssertEqual(stillMissing, [id])
        await fx.tmdb.resetLog()
        let second = try await sync.enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())
        XCTAssertEqual(second.skippedItems, 1)
        let requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 0)
        await fx.close()
    }

    func testMatchKeepsSourceFavoriteAndRowChangesMadeDuringTheRequest() async throws {
        let fx = try await Fixture.make()
        let id = "smb://nas/m/Dune.mkv"
        try await fx.media.upsertMedia(
            Media(id: id, title: "沙丘", type: .movie, path: id, fullPath: "/m/Dune.mkv",
                  detailsJson: #"{"source":{"kind":"smb","host":"nas","share":"m"}}"#,
                  dateAdded: "2024-01-02T03:04:05.678901")
        )
        await fx.tmdb.match("沙丘", id: 438631)
        // 联网期间用户点了收藏。
        let media = fx.media
        await fx.tmdb.hookDetails(438631) {
            try? await media.setFavorite(id: id, isFavorite: true)
        }

        let result = try await fx.sync().enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())

        XCTAssertEqual(result.updatedItems, 1)
        let rowStored = try await fx.row(id)
        let row = try XCTUnwrap(rowStored)
        XCTAssertEqual(row.title, "TMDB 438631")
        XCTAssertTrue(row.isFavorite, "落库前重新读行：期间的收藏不能被覆盖掉")
        XCTAssertEqual(LibraryConsolidation.sourceScope(row), "smb|nas|m")
        XCTAssertEqual(row.path, id)
        XCTAssertEqual(row.fullPath, "/m/Dune.mkv")
        XCTAssertEqual(row.dateAdded, "2024-01-02T03:04:05.678901")
        await fx.close()
    }

    func testRowDeletedDuringTheRequestIsNotResurrected() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("会被整理掉的")
        await fx.tmdb.match("会被整理掉的", id: 77)
        let media = fx.media
        await fx.tmdb.hookDetails(77) {
            try? await media.deleteMedia(id: id)
        }

        let result = try await fx.sync().enrich(mediaIds: [id], apiKey: Fixture.apiKey, options: fx.options())

        XCTAssertEqual(result.updatedItems, 0)
        XCTAssertEqual(result.failedItems, 1)
        let row = try await fx.row(id)
        XCTAssertNil(row)
        let count = try await fx.memory.count()
        XCTAssertEqual(count, 0)
        await fx.close()
    }

    func testProgressIsReportedInBatches() async throws {
        let fx = try await Fixture.make()
        var ids: [String] = []
        for index in 1...7 {
            let title = "条目\(index)"
            ids.append(try await fx.addMovie(title))
            if index % 2 == 1 { await fx.tmdb.match(title, id: index) }
        }
        actor Log {
            var entries: [MetadataEnrichProgress] = []
            func add(_ progress: MetadataEnrichProgress) { entries.append(progress) }
        }
        let log = Log()

        let result = try await fx.sync().enrich(
            mediaIds: ids, apiKey: Fixture.apiKey,
            options: fx.options(batchSize: 3) { await log.add($0) }
        )

        XCTAssertEqual(result.updatedItems, 4)
        XCTAssertEqual(result.failedItems, 3)
        let entries = await log.entries
        // 每 3 个回调一次，收尾再回调一次。
        XCTAssertEqual(entries.map(\.processed), [3, 6, 7])
        XCTAssertEqual(entries.map(\.updated), [2, 3, 4])
        XCTAssertEqual(entries.last, MetadataEnrichProgress(processed: 7, total: 7, updated: 4, failed: 3, skipped: 0))

        // 全部被退避跳过时也会回调一次，调用方据此知道这一轮结束了。
        let quiet = Log()
        let skippedOnly = try await fx.sync().enrich(
            mediaIds: [ids[1]], apiKey: Fixture.apiKey,
            options: fx.options(batchSize: 3) { await quiet.add($0) }
        )
        XCTAssertEqual(skippedOnly.skippedItems, 1)
        let quietEntries = await quiet.entries
        XCTAssertEqual(quietEntries, [MetadataEnrichProgress(processed: 0, total: 1, updated: 0, failed: 0, skipped: 1)])
        await fx.close()
    }

    func testCancellationStopsTheRoundAndKeepsFinishedWork() async throws {
        let fx = try await Fixture.make()
        let first = try await fx.addMovie("第一个")
        let second = try await fx.addMovie("第二个")
        let third = try await fx.addMovie("第三个")
        await fx.tmdb.match("第一个", id: 1)
        // 第二个条目的搜索请求进行到一半时任务被取消（搜索本身返回「没结果」）。
        await fx.tmdb.hookSearch("第二个") { cancelCurrentTask() }

        do {
            _ = try await fx.sync().enrich(
                mediaIds: [first, second, third], apiKey: Fixture.apiKey, options: fx.options()
            )
            XCTFail("取消后应当抛出 CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("意外的错误：\(error)")
        }

        // 已完成的保留；被打断的那条不能记成「匹配失败」；后面的没有请求。
        let done = try await fx.row(first)
        XCTAssertEqual(done?.tmdbId, 1)
        let count = try await fx.memory.count()
        XCTAssertEqual(count, 0)
        let queries = await fx.tmdb.searchQueries
        XCTAssertEqual(queries, ["第一个", "第二个"])
        await fx.close()
    }

    func testLegacyEnrichByIdsNeitherReadsNorWritesMemory() async throws {
        let fx = try await Fixture.make()
        let id = try await fx.addMovie("搜不到的")
        _ = try await fx.memory.recordFailure(mediaId: id, fingerprint: "whatever")
        let tablesBefore = try await fx.memory.count()

        let result = try await fx.sync().enrichByIds(mediaIds: [id, id], apiKey: Fixture.apiKey)

        // 与 Flutter `enrichByIds` 的口径一致：去重后逐个请求。
        XCTAssertEqual(result, LibraryMetadataSyncResult(requestedItems: 1, updatedItems: 0, failedItems: 1))
        let requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 1)
        let tablesAfter = try await fx.memory.count()
        XCTAssertEqual(tablesAfter, tablesBefore)
        let record = try await fx.memory.attempt(mediaId: id)
        XCTAssertEqual(record?.attempts, 1)
        await fx.close()
    }
}

// MARK: - 自动整理：本地阶段 + 联网补全阶段

final class LibraryAutoScanPhasesTests: XCTestCase {
    private func config(
        key: String = Fixture.apiKey, apiBase: String = "", imageBase: String = ""
    ) -> AppConfig {
        var config = AppConfig(tmdbApiKey: key)
        config.tmdbApiBaseUrl = apiBase
        config.tmdbImageBaseUrl = imageBase
        return config
    }

    /// 核心诉求：缺海报的条目不再每次启动都全量请求一遍。
    func testRepeatedRunsDoNotRequestUnmatchableItemsAgain() async throws {
        let fx = try await Fixture.make(legacySchema: true)
        var ids: [String] = []
        for index in 1...8 {
            ids.append(try await fx.addMovie("家庭录像\(index)"))
        }
        await fx.tmdb.match("家庭录像1", id: 1)
        try await fx.addMovie("已有海报", poster: "https://image.tmdb.org/t/p/w500/x.jpg")
        let service = fx.autoScan()

        // 第一次启动：8 个缺海报的条目都请求一遍，1 个匹配上。
        let first = await service.run(config: config())
        XCTAssertNil(first.failureMessage)
        XCTAssertEqual(first.enrichedItems, 1)
        var searched = Set(await fx.tmdb.searchQueries)
        XCTAssertEqual(searched.count, 8)
        XCTAssertFalse(searched.contains("已有海报"))

        // 第二、三次启动：7 个搜不到的都在退避期内，一个请求都不发，也没有任何改动。
        for launch in 2...3 {
            await fx.tmdb.resetLog()
            let next = await service.run(config: config())
            XCTAssertNil(next.failureMessage, "第 \(launch) 次启动")
            XCTAssertFalse(next.hasChanges, "第 \(launch) 次启动")
            let requests = await fx.tmdb.requestCount
            XCTAssertEqual(requests, 0, "第 \(launch) 次启动")
        }

        // 一天后只重试那 7 个。
        fx.clock.advance(days: 1.5)
        await fx.tmdb.resetLog()
        _ = await service.run(config: config())
        searched = Set(await fx.tmdb.searchQueries)
        XCTAssertEqual(searched.count, 7)
        XCTAssertFalse(searched.contains("家庭录像1"))

        // 再过一天：第二次失败后要等 3 天，仍然不请求。
        fx.clock.advance(days: 1.5)
        await fx.tmdb.resetLog()
        _ = await service.run(config: config())
        let requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 0)
        await fx.close()
    }

    func testChangingTmdbKeyOrMirrorMakesEverythingDueAgain() async throws {
        let fx = try await Fixture.make()
        for index in 1...3 {
            try await fx.addMovie("家庭录像\(index)")
        }
        let service = fx.autoScan()
        _ = await service.run(config: config())

        var plan = try await service.planEnrichment(config: config())
        XCTAssertEqual(plan?.dueIds.count, 0)
        XCTAssertEqual(plan?.skippedByBackoff, 3)

        plan = try await service.planEnrichment(config: config(key: "new-key"))
        XCTAssertEqual(plan?.dueIds.count, 3)
        XCTAssertEqual(plan?.skippedByBackoff, 0)

        plan = try await service.planEnrichment(config: config(apiBase: "https://tmdb.mirror.example/3"))
        XCTAssertEqual(plan?.dueIds.count, 3)

        plan = try await service.planEnrichment(config: config(imageBase: "https://img.mirror.example/t/p"))
        XCTAssertEqual(plan?.dueIds.count, 3)

        // 显式要求全量重试时无视记忆。
        plan = try await service.planEnrichment(config: config(), retryPolicy: .force)
        XCTAssertEqual(plan?.dueIds.count, 3)

        // 没配 Key 就没有补全阶段。
        let none = try await service.planEnrichment(config: config(key: "  "))
        XCTAssertNil(none)
        await fx.close()
    }

    func testHygieneRetitleMakesAnItemDueAgain() async throws {
        let fx = try await Fixture.make()
        let id = "smb://nas/m/drishyam"
        // 干净标题下搜不到并记了失败；之后用户把标题改成了带发布名噪音的写法。
        try await fx.media.upsertMedia(
            Media(id: id, title: "误杀瞒天记", year: "2015", type: .movie, path: id,
                  fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv")
        )
        let service = fx.autoScan()
        _ = await service.run(config: config())
        var plan = try await service.planEnrichment(config: config())
        XCTAssertEqual(plan?.dueIds, [])

        let mediaStored = try await fx.row(id)

        var media = try XCTUnwrap(mediaStored)
        media.title = "Drishyam 10bit MNHD FRDS"
        try await fx.media.upsertMedia(media)
        await fx.tmdb.match("Drishyam", id: 352173)

        // 整理步骤把标题重新推导成 "Drishyam" → 指纹变化 → 同一轮里立刻重新匹配。
        let result = await service.run(config: config())
        XCTAssertEqual(result.retitledDirtyTitles, 1)
        XCTAssertEqual(result.enrichedItems, 1)
        let row = try await fx.row(id)
        XCTAssertEqual(row?.tmdbId, 352173)
        plan = try await service.planEnrichment(config: config())
        XCTAssertEqual(plan?.dueIds, [])
        XCTAssertEqual(plan?.skippedByBackoff, 0)
        await fx.close()
    }

    /// 本地阶段（首页刷新要等的部分）完全不联网。
    func testLocalPhaseNeverTouchesTheNetwork() async throws {
        let fx = try await Fixture.make(legacySchema: true)
        for index in 1...5 {
            try await fx.addMovie("家庭录像\(index)")
        }
        try await fx.media.upsertMedia(
            Media(id: "smb://nas/m/drishyam", title: "Drishyam 10bit MNHD FRDS", year: "2015", type: .movie,
                  path: "smb://nas/m/drishyam", fullPath: "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv")
        )
        let service = fx.autoScan()

        let local = await service.runLocalPhase(config: config())

        XCTAssertNil(local.failureMessage)
        XCTAssertEqual(local.retitledDirtyTitles, 1)
        XCTAssertEqual(local.enrichedItems, 0)
        let requests = await fx.tmdb.requestCount
        XCTAssertEqual(requests, 0)
        let memoryRows = try await fx.memory.count()
        XCTAssertEqual(memoryRows, 0)

        // 补全阶段单独调用，分批回报进度。
        let planRow = try await service.planEnrichment(config: config())
        let plan = try XCTUnwrap(planRow)
        XCTAssertEqual(plan.dueIds.count, 6)
        actor Log {
            var processed: [Int] = []
            func add(_ value: Int) { processed.append(value) }
        }
        let log = Log()
        let result = try await service.enrich(plan, config: config(), batchSize: 4) { await log.add($0.processed) }
        XCTAssertEqual(result.requestedItems, 6)
        XCTAssertEqual(result.failedItems, 6)
        let processed = await log.processed
        XCTAssertEqual(processed, [4, 6])
        await fx.close()
    }

    /// 后台补全进行到一半时用户点了刷新：整理照常进行，补全不会把被整理掉的行写回来。
    func testLocalPhaseCanRunWhileEnrichmentIsInFlight() async throws {
        let fx = try await Fixture.make(legacySchema: true)
        let junk = "/m/._Dune.2021.mkv"
        try await fx.media.upsertMedia(
            Media(id: junk, title: "沙丘伴生文件", type: .movie, path: junk, fullPath: junk)
        )
        let normal = try await fx.addMovie("正常电影")
        await fx.tmdb.match("沙丘伴生文件", id: 1)
        await fx.tmdb.match("正常电影", id: 2)
        let service = fx.autoScan()

        // 补全阶段先拿到包含垃圾行的计划（模拟：计划生成之后、请求返回之前，整理阶段跑了一遍）。
        let plan = LibraryEnrichmentPlan(apiKey: Fixture.apiKey, dueIds: [junk, normal], skippedByBackoff: 0)
        let cfg = config()
        await fx.tmdb.hookDetails(1) {
            let local = await service.runLocalPhase(config: cfg)
            XCTAssertEqual(local.purgedJunkItems, 1)
        }

        let result = try await service.enrich(plan, config: cfg)

        XCTAssertEqual(result.updatedItems, 1)
        XCTAssertEqual(result.failedItems, 1)
        let purged = try await fx.row(junk)
        XCTAssertNil(purged, "被整理步骤删掉的垃圾行不能被补全写回来")
        let kept = try await fx.row(normal)
        XCTAssertEqual(kept?.tmdbId, 2)
        await fx.close()
    }
}

// MARK: - 时间戳格式

final class LibraryTimestampTests: XCTestCase {
    private static let dartLocal = try! NSRegularExpression(
        pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}([0-9]{3})?$"#
    )

    private func isDartLocal(_ value: String) -> Bool {
        Self.dartLocal.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
    }

    func testLibraryStringMatchesDartToIso8601String() {
        // 2026-07-19T07:20:49.626063Z
        let micros: Int64 = 1_784_445_649_626_063
        XCTAssertEqual(
            FilmlyDateCoding.dartLocalString(epochMicroseconds: micros, timeZone: shanghai),
            "2026-07-19T15:20:49.626063"
        )
        XCTAssertEqual(
            FilmlyDateCoding.dartLocalString(epochMicroseconds: micros, timeZone: newYork),
            "2026-07-19T03:20:49.626063"
        )
        // Dart 在微秒部分为 0 时只输出三位小数。
        XCTAssertEqual(
            FilmlyDateCoding.dartLocalString(epochMicroseconds: 1_784_445_649_626_000, timeZone: shanghai),
            "2026-07-19T15:20:49.626"
        )
        XCTAssertEqual(
            FilmlyDateCoding.dartLocalString(epochMicroseconds: 1_784_445_649_000_000, timeZone: shanghai),
            "2026-07-19T15:20:49.000"
        )
        XCTAssertEqual(
            FilmlyDateCoding.dartLocalString(epochMicroseconds: 1_784_445_649_000_007, timeZone: shanghai),
            "2026-07-19T15:20:49.000007"
        )
        // 1970 年之前也不会算错。
        XCTAssertEqual(
            FilmlyDateCoding.dartLocalString(epochMicroseconds: -1, timeZone: TimeZone(identifier: "UTC")!),
            "1969-12-31T23:59:59.999999"
        )

        let now = FilmlyDateCoding.libraryString(from: Date())
        XCTAssertTrue(isDartLocal(now), now)
        XCTAssertEqual(
            FilmlyDateCoding.libraryString(from: Date(timeIntervalSince1970: 1_784_445_649.5), timeZone: shanghai),
            "2026-07-19T15:20:49.500"
        )
    }

    func testOnlyLegacyNativeFormatIsConverted() {
        // 原生版早期写入的格式：三位小数 + Z。
        XCTAssertEqual(
            FilmlyDateCoding.normalizedLibraryTimestamp("2026-11-25T00:06:23.094Z", timeZone: shanghai),
            "2026-11-25T08:06:23.094"
        )
        // 跨日 / 负偏移。
        XCTAssertEqual(
            FilmlyDateCoding.normalizedLibraryTimestamp("2026-11-25T20:06:23.000Z", timeZone: shanghai),
            "2026-11-26T04:06:23.000"
        )
        XCTAssertEqual(
            FilmlyDateCoding.normalizedLibraryTimestamp("2026-01-01T02:00:00.999Z", timeZone: newYork),
            "2025-12-31T21:00:00.999"
        )

        // 其它任何写法都不动。
        for untouched in [
            "",
            "2026-07-19T15:20:49.626063",        // Flutter 本地时间
            "2026-07-19T15:20:49.626",
            "2026-07-19T15:20:49",
            "2026-07-19T07:20:49.626063Z",       // Dart 的 UTC 写法（六位小数），不是原生版写的
            "2026-01-01T00:00:00Z",              // 没有小数
            "2026-11-25T00:06:23.094+08:00",
            "2026-11-25 00:06:23.094Z",
            "2026-13-45T99:99:99.999Z",          // 形似但不是合法时间
            "not a date Z",
        ] {
            XCTAssertEqual(
                FilmlyDateCoding.normalizedLibraryTimestamp(untouched, timeZone: shanghai), untouched, untouched
            )
        }
        // 转换结果不会再被转换（幂等）。
        let once = FilmlyDateCoding.normalizedLibraryTimestamp("2026-11-25T00:06:23.094Z", timeZone: shanghai)
        XCTAssertEqual(FilmlyDateCoding.normalizedLibraryTimestamp(once, timeZone: shanghai), once)

        // 播放进度里原生版用的是 JSONEncoder 的 `.iso8601`：没有小数。
        XCTAssertEqual(
            FilmlyDateCoding.normalizedProgressTimestamp("2026-11-25T00:06:23Z", timeZone: shanghai),
            "2026-11-25T08:06:23.000"
        )
        XCTAssertEqual(
            FilmlyDateCoding.normalizedProgressTimestamp("2026-07-18T20:30:48.904577", timeZone: shanghai),
            "2026-07-18T20:30:48.904577"
        )
    }

    func testReadersUnderstandBothFormats() throws {
        // 同一个时间点的两种写法（按本机时区生成 Flutter 写法，测试不依赖机器所在时区）。
        let instant = Date(timeIntervalSince1970: 1_784_445_649.626)
        let native = FilmlyDateCoding.string(from: instant)
        let flutter = FilmlyDateCoding.libraryString(from: instant)
        XCTAssertTrue(native.hasSuffix("Z"))
        XCTAssertTrue(isDartLocal(flutter), flutter)

        XCTAssertEqual(MediaLibraryBrowser.parseDateMillis(native), 1_784_445_649_626)
        XCTAssertEqual(MediaLibraryBrowser.parseDateMillis(flutter), 1_784_445_649_626)
        let fromNative = try XCTUnwrap(FilmlyDateCoding.date(from: native))
        let fromFlutter = try XCTUnwrap(FilmlyDateCoding.date(from: flutter))
        XCTAssertEqual(fromNative.timeIntervalSince1970, 1_784_445_649.626, accuracy: 0.0005)
        XCTAssertEqual(fromFlutter.timeIntervalSince1970, 1_784_445_649.626, accuracy: 0.0005)
        // 六位小数的 Flutter 写法。
        let micro = try XCTUnwrap(FilmlyDateCoding.date(from: flutter + "063"))
        XCTAssertEqual(micro.timeIntervalSince1970, 1_784_445_649.626, accuracy: 0.0005)
        XCTAssertNil(FilmlyDateCoding.date(from: "garbage"))
        XCTAssertNil(FilmlyDateCoding.date(from: ""))
    }

    func testRepositoriesWriteFlutterFormat() async throws {
        let db = try await AppDatabase.open()
        let media = MediaRepository(appDatabase: db)
        let episodes = EpisodeRepository(appDatabase: db)

        // 没给时间的条目：入库时间与更新时间都用 Flutter 的格式。
        try await media.upsertMedia(Media(id: "a", title: "A", type: .tv, path: "/a"))
        let rowStored = try await media.findById("a")
        var row = try XCTUnwrap(rowStored)
        XCTAssertTrue(isDartLocal(row.dateAdded), row.dateAdded)
        XCTAssertTrue(isDartLocal(row.lastUpdated), row.lastUpdated)

        // 调用方传进来的旧式 UTC `Z` 值在落库前转换；Flutter 写法原样保留。
        try await media.upsertMedia(
            Media(id: "b", title: "B", type: .movie, path: "/b",
                  dateAdded: "2026-11-25T00:06:23.094Z", lastUpdated: "2026-07-19T15:20:49.626063")
        )
        let rowReloaded1 = try await media.findById("b")
        row = try XCTUnwrap(rowReloaded1)
        XCTAssertEqual(row.dateAdded, FilmlyDateCoding.normalizedLibraryTimestamp("2026-11-25T00:06:23.094Z"))
        XCTAssertTrue(isDartLocal(row.dateAdded), row.dateAdded)
        XCTAssertEqual(
            MediaLibraryBrowser.parseDateMillis(row.dateAdded),
            MediaLibraryBrowser.parseDateMillis("2026-11-25T00:06:23.094Z")
        )
        XCTAssertEqual(row.lastUpdated, "2026-07-19T15:20:49.626063")

        try await media.setFavorite(id: "b", isFavorite: true)
        let rowReloaded2 = try await media.findById("b")
        row = try XCTUnwrap(rowReloaded2)
        XCTAssertTrue(isDartLocal(row.lastUpdated), row.lastUpdated)

        try await episodes.upsertEpisodes([
            Episode(id: "e1", showId: "a", seasonNumber: 1, episodeNumber: 1, path: "/a/1.mkv"),
            Episode(id: "e2", showId: "a", seasonNumber: 1, episodeNumber: 2, path: "/a/2.mkv",
                    dateAdded: "2026-11-25T00:06:23.094Z"),
        ])
        let stored = try await episodes.fetchEpisodes(showId: "a")
        XCTAssertTrue(stored.allSatisfy { isDartLocal($0.dateAdded) }, "\(stored.map(\.dateAdded))")
        await db.close()
    }

    func testPlaybackProgressIsStoredExactlyLikeFlutter() async throws {
        let progress = PlaybackProgress(
            mediaId: "smb://nas/m/Dune.mkv", positionMs: 252_410, durationMs: 2_896_416,
            updatedAt: Date(timeIntervalSince1970: 1_784_445_649.626), completed: false
        )
        // Flutter：{"positionMs":252410,"durationMs":2896416,"updatedAt":"2026-07-18T20:30:48.904577","completed":false}
        XCTAssertEqual(
            progress.flutterCompatibleJson(timeZone: shanghai),
            #"{"positionMs":252410,"durationMs":2896416,"updatedAt":"2026-07-19T15:20:49.626","completed":false}"#
        )

        let db = try await AppDatabase.open()
        let repo = PlaybackProgressRepository(appDatabase: db)
        try await repo.upsertProgress(progress)
        let raw = try await db.db.query(
            "SELECT value FROM config WHERE key = ?;",
            arguments: [.text("playback_progress:smb://nas/m/Dune.mkv")]
        ).first?.string("value")
        XCTAssertEqual(raw, progress.flutterCompatibleJson())
        XCTAssertFalse(raw?.contains("mediaId") ?? true, "mediaId 由键承载，与 Flutter 一致")

        // 换一个仓库实例（相当于重启）读回来：时间点不变。
        let reloaded = try await PlaybackProgressRepository(appDatabase: db).getProgress(mediaId: progress.mediaId)
        XCTAssertEqual(reloaded?.positionMs, 252_410)
        XCTAssertEqual(reloaded?.durationMs, 2_896_416)
        XCTAssertEqual(reloaded?.completed, false)
        XCTAssertEqual(reloaded?.updatedAt.timeIntervalSince1970 ?? 0, 1_784_445_649.626, accuracy: 0.0005)
        await db.close()
    }

    /// 两种写法混在一起时，「最近播放」仍按真实时间先后排序。
    func testContinueWatchingOrdersMixedFormatsByInstant() async throws {
        let db = try await AppDatabase.open()
        let media = MediaRepository(appDatabase: db)
        let base = Date(timeIntervalSince1970: 1_784_445_649)
        var expected: [String] = []
        // 相邻两条只差 1 小时，写法交替：按字符串排序的话，UTC 与本地时间之间的时区偏移会把顺序打乱。
        for index in 0..<6 {
            let id = "m\(index)"
            try await media.upsertMedia(Media(id: id, title: id, type: .movie, path: "/\(id).mkv"))
            let instant = base.addingTimeInterval(Double(index) * 3600)
            let value: String
            if index % 2 == 0 {
                // 原生版早期的写法。
                let stamp = ISO8601DateFormatter().string(from: instant)
                value = #"{"completed":false,"durationMs":600000,"mediaId":"\#(id)","positionMs":60000,"updatedAt":"\#(stamp)"}"#
            } else {
                value = PlaybackProgress(
                    mediaId: id, positionMs: 60_000, durationMs: 600_000, updatedAt: instant
                ).flutterCompatibleJson()
            }
            try await db.db.execute(
                "INSERT INTO config (key, value) VALUES (?, ?);",
                arguments: [.text("playback_progress:\(id)"), .text(value)]
            )
            expected.insert(id, at: 0)
        }

        let items = try await PlaybackProgressRepository(appDatabase: db)
            .fetchContinueWatching(mediaRepository: media)
        XCTAssertEqual(items.map(\.media.id), expected)
        await db.close()
    }
}

// MARK: - 一次性修正

final class LibraryTimestampNormalizerTests: XCTestCase {
    private func seed(_ db: AppDatabase) async throws {
        try await db.db.executeBatch("""
        INSERT INTO media (id, title, type, path, date_added, last_updated) VALUES
            ('flutter', 'F', 'movie', '/f', '2026-07-19T15:20:49.626063', '2026-07-19T15:20:52.245903'),
            ('native-touched', 'N', 'movie', '/n', '2026-07-19T15:21:01.402880', '2026-11-25T00:06:23.094Z'),
            ('native-new', 'NN', 'tv', '/nn', '2026-11-25T00:04:03.776Z', '2026-11-25T00:04:03.778Z'),
            ('odd', 'O', 'movie', '/o', '2026-01-01T00:00:00Z', 'not a date Z');
        INSERT INTO episodes (id, show_id, season_number, episode_number, path, date_added) VALUES
            ('ep-flutter', 'native-new', 1, 1, '/nn/1.mkv', '2026-07-19T15:20:49.626063'),
            ('ep-native', 'native-new', 1, 2, '/nn/2.mkv', '2026-11-25T00:14:33.295Z');
        INSERT INTO config (key, value) VALUES
            ('playback_progress:flutter',
             '{"positionMs":252410,"durationMs":2896416,"updatedAt":"2026-07-18T20:30:48.904577","completed":false}'),
            ('playback_progress:native-touched',
             '{"completed":true,"durationMs":600000,"mediaId":"native-touched","positionMs":600000,"updatedAt":"2026-11-25T00:06:23Z"}'),
            ('playback_progress:mismatch',
             '{"completed":false,"durationMs":1,"mediaId":"someone-else","positionMs":1,"updatedAt":"2026-11-25T00:06:23Z"}'),
            ('playback_progress:broken', 'not json Z"'),
            ('tmdb_season:1:1', '{"updatedAt":"2026-11-25T00:06:23Z","episodes":[]}'),
            ('app_config', '{"tmdbApiKey":"endsWithZ"}');
        """)
    }

    private func dump(_ db: AppDatabase) async throws -> [String] {
        var lines: [String] = []
        for (table, key) in [("media", "id"), ("episodes", "id"), ("config", "key")] {
            for row in try await db.db.query("SELECT * FROM \(table) ORDER BY \(key);") {
                lines.append(table + "|" + row.columns.keys.sorted().map { "\($0)=\(row.string($0))" }
                    .joined(separator: "|"))
            }
        }
        return lines
    }

    func testConvertsOnlyLegacyNativeValuesAndIsIdempotent() async throws {
        let db = try await AppDatabase.open()
        try await seed(db)
        let before = try await dump(db)

        let report = try await LibraryTimestampNormalizer.normalize(db, timeZone: shanghai)

        var expected = LibraryTimestampNormalizer.Report()
        expected.mediaDateAdded = 1
        expected.mediaLastUpdated = 2
        expected.episodeDateAdded = 1
        expected.playbackProgress = 1
        XCTAssertEqual(report, expected)
        XCTAssertEqual(report.total, 5)

        func media(_ id: String) async throws -> (String, String) {
            let row = try await db.db.query(
                "SELECT date_added, last_updated FROM media WHERE id = ?;", arguments: [.text(id)]
            )[0]
            return (row.string("date_added"), row.string("last_updated"))
        }
        // Flutter 写的行原样不动。
        var value = try await media("flutter")
        XCTAssertEqual(value.0, "2026-07-19T15:20:49.626063")
        XCTAssertEqual(value.1, "2026-07-19T15:20:52.245903")
        // 原生版改过的行：只有 last_updated 是 Z。
        value = try await media("native-touched")
        XCTAssertEqual(value.0, "2026-07-19T15:21:01.402880")
        XCTAssertEqual(value.1, "2026-11-25T08:06:23.094")
        value = try await media("native-new")
        XCTAssertEqual(value.0, "2026-11-25T08:04:03.776")
        XCTAssertEqual(value.1, "2026-11-25T08:04:03.778")
        // 不是原生版写法的值一律不碰。
        value = try await media("odd")
        XCTAssertEqual(value.0, "2026-01-01T00:00:00Z")
        XCTAssertEqual(value.1, "not a date Z")

        let episodeDates = try await db.db.query("SELECT id, date_added FROM episodes ORDER BY id;")
            .map { $0.string("date_added") }
        XCTAssertEqual(episodeDates, ["2026-07-19T15:20:49.626063", "2026-11-25T08:14:33.295"])

        func config(_ key: String) async throws -> String {
            try await db.db.query("SELECT value FROM config WHERE key = ?;", arguments: [.text(key)])[0]
                .string("value")
        }
        let converted = try await config("playback_progress:native-touched")
        XCTAssertEqual(
            converted,
            #"{"positionMs":600000,"durationMs":600000,"updatedAt":"2026-11-25T08:06:23.000","completed":true}"#
        )
        // 其余 config 行逐字节不变。
        let untouchedKeys = [
            "playback_progress:flutter", "playback_progress:mismatch", "playback_progress:broken",
            "tmdb_season:1:1", "app_config",
        ]
        let after = try await dump(db)
        for key in untouchedKeys {
            let old = before.first { $0.contains("key=\(key)|") }
            let new = after.first { $0.contains("key=\(key)|") }
            XCTAssertNotNil(old, key)
            XCTAssertEqual(new, old, key)
        }

        // 幂等：再跑一次一行都不改。
        let again = try await LibraryTimestampNormalizer.normalize(db, timeZone: shanghai)
        XCTAssertEqual(again, LibraryTimestampNormalizer.Report())
        let afterAgain = try await dump(db)
        XCTAssertEqual(afterAgain, after)
        await db.close()
    }

    /// 只换表示法，不改变时间点（用本机时区转换，再按本机时区解析回来）。
    func testConversionPreservesInstants() async throws {
        let db = try await AppDatabase.open()
        try await seed(db)
        func instants() async throws -> [String: Int64] {
            var result: [String: Int64] = [:]
            for row in try await db.db.query("SELECT id, date_added, last_updated FROM media;") {
                result[row.string("id") + ".added"] = MediaLibraryBrowser.parseDateMillis(row.string("date_added"))
                result[row.string("id") + ".updated"] = MediaLibraryBrowser.parseDateMillis(row.string("last_updated"))
            }
            for row in try await db.db.query("SELECT id, date_added FROM episodes;") {
                result[row.string("id")] = MediaLibraryBrowser.parseDateMillis(row.string("date_added"))
            }
            return result
        }
        let before = try await instants()
        let progressBefore = try await PlaybackProgressRepository(appDatabase: db).getAllProgress()

        let report = try await LibraryTimestampNormalizer.normalize(db)

        XCTAssertEqual(report.total, 5)
        let after = try await instants()
        XCTAssertEqual(after, before)
        let progressAfter = try await PlaybackProgressRepository(appDatabase: db).getAllProgress()
        XCTAssertEqual(progressAfter.keys.sorted(), progressBefore.keys.sorted())
        for (id, old) in progressBefore {
            let new = try XCTUnwrap(progressAfter[id])
            XCTAssertEqual(new.updatedAt.timeIntervalSince1970, old.updatedAt.timeIntervalSince1970, accuracy: 0.0005, id)
            XCTAssertEqual(new.positionMs, old.positionMs, id)
            XCTAssertEqual(new.durationMs, old.durationMs, id)
            XCTAssertEqual(new.completed, old.completed, id)
        }
        await db.close()
    }

    /// 修正之后，同一列按字符串排序就是按时间排序（修正之前会差出一个时区偏移）。
    func testStringOrderMatchesChronologicalOrderAfterNormalization() async throws {
        let db = try await AppDatabase.open()
        let base: Int64 = 1_795_000_000_000
        var chronological: [String] = []
        for index in 0..<8 {
            let id = "m\(index)"
            let millis = base + Int64(index) * 3_600_000
            let instant = Date(timeIntervalSince1970: Double(millis) / 1000)
            // 交替使用两种写法；相邻两条只差 1 小时，小于东八区的偏移。
            let stamp = index % 2 == 0
                ? FilmlyDateCoding.string(from: instant)
                : FilmlyDateCoding.dartLocalString(epochMicroseconds: millis * 1000, timeZone: shanghai)
            try await db.db.execute(
                "INSERT INTO media (id, title, type, path, date_added, last_updated) VALUES (?, ?, 'movie', ?, ?, ?);",
                arguments: [.text(id), .text(id), .text("/\(id)"), .text(stamp), .text(stamp)]
            )
            chronological.append(id)
        }
        func byString() async throws -> [String] {
            try await db.db.query("SELECT id FROM media ORDER BY last_updated ASC;").map { $0.string("id") }
        }
        let mixed = try await byString()
        XCTAssertNotEqual(mixed, chronological, "混排时字符串顺序是乱的（这正是要修的问题）")

        let report = try await LibraryTimestampNormalizer.normalize(db, timeZone: shanghai)

        XCTAssertEqual(report.mediaDateAdded, 4)
        XCTAssertEqual(report.mediaLastUpdated, 4)
        let fixed = try await byString()
        XCTAssertEqual(fixed, chronological)
        await db.close()
    }

    func testWorksOnFlutterSchemaAndOnEmptyDatabase() async throws {
        let empty = try await AppDatabase.open()
        let nothing = try await LibraryTimestampNormalizer.normalize(empty)
        XCTAssertEqual(nothing.total, 0)
        await empty.close()

        let fx = try await Fixture.make(legacySchema: true)
        try await seed(fx.db)
        let report = try await LibraryTimestampNormalizer.normalize(fx.db, timeZone: shanghai)
        XCTAssertEqual(report.total, 5)
        // FTS 索引等其它表不受影响，库仍然可以正常读写。
        let all = try await fx.media.fetchAllMedia()
        XCTAssertEqual(all.count, 4)
        await fx.close()
    }

    /// 真实数据演练：只在设置了环境变量时运行，全程只动临时副本。
    ///
    /// - `FILMLY_AUTOSCAN_REAL_DB`：旧 Flutter 格式的 `open_filmly.sqlite`，先复制再用 `LegacyDatabaseMigrator` 迁移成原生库；
    /// - `FILMLY_TIMESTAMP_DRILL_NATIVE_DB`（可选）：一份已经被原生版写过的库的**副本**，直接在它的再一份副本上演练。
    func testRealLibraryTimestampDrill() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let legacy = environment["FILMLY_AUTOSCAN_REAL_DB"], !legacy.isEmpty else {
            throw XCTSkip("未设置 FILMLY_AUTOSCAN_REAL_DB，跳过真实数据演练")
        }
        XCTAssertFalse(legacy.contains("/Library/"), "只能对副本演练，不要指向真实库")
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_timestamp_drill_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        func drill(_ label: String, _ db: AppDatabase) async throws {
            let zBefore = try await db.db.scalarInt(
                "SELECT (SELECT COUNT(*) FROM media WHERE date_added LIKE '%Z')"
                    + " + (SELECT COUNT(*) FROM media WHERE last_updated LIKE '%Z')"
                    + " + (SELECT COUNT(*) FROM episodes WHERE date_added LIKE '%Z');"
            )
            let before = try await dump(db)
            let report = try await LibraryTimestampNormalizer.normalize(db)
            let after = try await dump(db)
            let changed = zip(before, after).filter { $0 != $1 }
            print("[timestamp-drill] [\(label)] 行数 media/episodes/config 合计 \(before.count)；"
                + "修正前带 Z 的列值 \(zBefore) 个")
            print("[timestamp-drill] [\(label)] 修正：media.date_added \(report.mediaDateAdded) 行，"
                + "media.last_updated \(report.mediaLastUpdated) 行，episodes.date_added \(report.episodeDateAdded) 行，"
                + "播放进度 \(report.playbackProgress) 条；实际变动 \(changed.count) 行")
            for (old, new) in changed.prefix(8) {
                print("[timestamp-drill] [\(label)]   - \(old.prefix(160))")
                print("[timestamp-drill] [\(label)]   + \(new.prefix(160))")
            }
            XCTAssertEqual(before.count, after.count)
            let again = try await LibraryTimestampNormalizer.normalize(db)
            XCTAssertEqual(again.total, 0, "[\(label)] 第二次运行必须是 no-op")
            let remaining = try await db.db.scalarInt(
                "SELECT (SELECT COUNT(*) FROM media WHERE date_added LIKE '%Z' OR last_updated LIKE '%Z')"
                    + " + (SELECT COUNT(*) FROM episodes WHERE date_added LIKE '%Z');"
            )
            print("[timestamp-drill] [\(label)] 第二次运行改动 \(again.total) 行；修正后仍带 Z 的行 \(remaining)")
        }

        // 1. 旧 Flutter 库 → 迁移成原生库。
        let legacyCopy = workDir.appendingPathComponent("open_filmly.sqlite")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: legacy), to: legacyCopy)
        let migrated = try await AppDatabase.open(path: workDir.appendingPathComponent("migrated.db").path)
        let migration = try await LegacyDatabaseMigrator.migrateIfNeeded(into: migrated, candidatePaths: [legacyCopy])
        XCTAssertTrue(migration.migrated)
        try await drill("迁移库", migrated)

        // 2. 整理阶段在真实数据上要多久（首页刷新按钮要等的时间）。
        let service = LibraryAutoScanService(
            appDatabase: migrated,
            enricher: { ids, _, _, _ in
                LibraryMetadataSyncResult(requestedItems: ids.count, updatedItems: 0, failedItems: 0)
            },
            llmClientProvider: { _ in nil }
        )
        let config = try await ConfigRepository(appDatabase: migrated).loadAppConfig()
        let started = Date()
        let local = await service.runLocalPhase(config: config)
        let localSeconds = Date().timeIntervalSince(started)
        let planStarted = Date()
        let plan = try await service.planEnrichment(config: config)
        let planSeconds = Date().timeIntervalSince(planStarted)
        XCTAssertNil(local.failureMessage)
        print(String(
            format: "[timestamp-drill] [迁移库] 整理阶段 %.2f 秒（改动 %d 项），挑选待匹配条目 %.2f 秒（待匹配 %d，退避跳过 %d）",
            localSeconds, local.retitledItems, planSeconds, plan?.dueIds.count ?? 0, plan?.skippedByBackoff ?? 0
        ))
        await migrated.close()

        // 3. 已经被原生版写过的库。
        if let native = environment["FILMLY_TIMESTAMP_DRILL_NATIVE_DB"], !native.isEmpty {
            XCTAssertFalse(native.contains("/Library/"), "只能对副本演练，不要指向真实库")
            let nativeCopy = workDir.appendingPathComponent("native.db")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: native), to: nativeCopy)
            let db = try await AppDatabase.open(path: nativeCopy.path)
            try await drill("原生写过的库", db)
            await db.close()
        }
    }
}
