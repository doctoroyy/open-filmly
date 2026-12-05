import CoreFoundation
import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 可编程 Mock HTTP 传输实现（Actor 并发安全）。
actor MockHTTPTransport: HTTPTransport {
    typealias SendHandler = @Sendable (URLRequest) throws -> HTTPResponseData
    typealias StreamHandler = @Sendable (URLRequest) throws -> (Int, [String: String], [Data])

    private let handler: SendHandler
    private let streamHandler: StreamHandler?
    private(set) var recordedRequests: [URLRequest] = []

    init(
        handler: @escaping SendHandler,
        streamHandler: StreamHandler? = nil
    ) {
        self.handler = handler
        self.streamHandler = streamHandler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponseData {
        recordedRequests.append(request)
        return try handler(request)
    }

    func stream(_ request: URLRequest) async throws -> (statusCode: Int, headers: [String: String], chunks: AsyncThrowingStream<Data, Error>) {
        recordedRequests.append(request)
        if let streamHandler {
            let (status, headers, frames) = try streamHandler(request)
            let stream = AsyncThrowingStream<Data, Error> { cont in
                for frame in frames {
                    cont.yield(frame)
                }
                cont.finish()
            }
            return (status, headers, stream)
        }
        let resp = try handler(request)
        let stream = AsyncThrowingStream<Data, Error> { cont in
            if !resp.body.isEmpty { cont.yield(resp.body) }
            cont.finish()
        }
        return (resp.statusCode, resp.headers, stream)
    }
}

final class MediaPipelineTests: XCTestCase {
    func testTitleCleanupJunkFilteringAndPathParsing() {
        XCTAssertTrue(TitleCleanup.isJunkOrSamplePath("/Movies/._Interstellar.mkv"))
        XCTAssertTrue(TitleCleanup.isJunkOrSamplePath("/Movies/Interstellar-sample.mkv"))
        XCTAssertTrue(TitleCleanup.isJunkOrSamplePath("/Media/@eaDir/video.mp4"))
        XCTAssertFalse(TitleCleanup.isImportableVideo("/Movies/.DS_Store"))
        XCTAssertTrue(TitleCleanup.isImportableVideo("/Movies/Oppenheimer.2023.2160p.WEB-DL.x265.HDR.mkv"))

        XCTAssertEqual(TitleCleanup.cleanTitle("Oppenheimer.2023.2160p.UHD.BluRay.x265.10bit.HDR-WiKi"), "Oppenheimer")
        XCTAssertEqual(TitleCleanup.extractYear(from: "Oppenheimer.2023.1080p.mkv"), "2023")

        let tvEntry = TitleCleanup.parseLocalPath("/Media/TV/Severance/Season 1/Severance.S01E03.1080p.mkv")
        XCTAssertEqual(tvEntry.media.type, .tv)
        XCTAssertEqual(tvEntry.media.title, "Severance")
        XCTAssertEqual(tvEntry.episode?.seasonNumber, 1)
        XCTAssertEqual(tvEntry.episode?.episodeNumber, 3)

        // 中文字幕打包目录 `S01.第一季` + `02-夜宴.mkv`
        let cnShow = TitleCleanup.parseLocalPath("/电视剧/繁花/S01.第一季/02-夜宴.mkv")
        XCTAssertEqual(cnShow.media.type, .tv)
        XCTAssertEqual(cnShow.media.title, "繁花")
        XCTAssertEqual(cnShow.episode?.episodeNumber, 2)
    }

    func testLibraryShelfClassifierRules() {
        let unmatchedMovie = Media(id: "u1", title: "Random", type: .movie, path: "/Movies/random.mkv")
        XCTAssertEqual(LibraryShelfClassifier.classify(unmatchedMovie), .other)

        let animeByFolder = Media(id: "a1", title: "葬送的芙莉莲", type: .tv, path: "/Anime/Frieren/S01E01.mkv")
        XCTAssertEqual(LibraryShelfClassifier.classify(animeByFolder), .anime)

        let matchedDoc = Media(id: "d1", title: "Planet Earth", type: .tv, path: "/TV/pe", genres: ["Documentary"], tmdbId: 1044)
        XCTAssertEqual(LibraryShelfClassifier.classify(matchedDoc), .documentary)

        // 与 Flutter `library_shelf.dart` 的 `_titleConcert`（演唱会|concert|live (in|at|tour)|巡演|live album）对齐。
        let matchedConcert = Media(id: "c1", title: "Taylor Swift The Eras Tour Concert", type: .movie, path: "/Movies/eras.mkv", genres: ["音乐"], tmdbId: 1160164)
        XCTAssertEqual(LibraryShelfClassifier.classify(matchedConcert), .concert)

        // 仅有「Tour Live」而不含上述关键词的音乐片，Flutter 规则下落入电影货架。
        let musicFilmWithoutConcertKeyword = Media(id: "c2", title: "Taylor Swift The Eras Tour Live", type: .movie, path: "/Movies/eras.mkv", genres: ["音乐"], tmdbId: 1160164)
        XCTAssertEqual(LibraryShelfClassifier.classify(musicFilmWithoutConcertKeyword), .movie)

        let matchedMovie = Media(id: "m1", title: "Dune Part Two", type: .movie, path: "/Movies/dune2.mkv", genres: ["Sci-Fi"], tmdbId: 693134)
        XCTAssertEqual(LibraryShelfClassifier.classify(matchedMovie), .movie)

        let lessonNoise = Media(id: "l1", title: "第1课 Swift 并发模型", type: .movie, path: "/Movies/lesson1.mp4", genres: ["Sci-Fi"], tmdbId: 999)
        XCTAssertEqual(LibraryShelfClassifier.classify(lessonNoise), .other)
    }

    func testLibraryScannerScansTempFoldersAndSkipsJunk() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_scan_\(UUID().uuidString)")
        let tvDir = tempRoot.appendingPathComponent("Andor/Season 1")
        let movieDir = tempRoot.appendingPathComponent("Movies")
        try FileManager.default.createDirectory(at: tvDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: movieDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        FileManager.default.createFile(atPath: tvDir.appendingPathComponent("Andor.S01E01.mkv").path, contents: Data("v1".utf8))
        FileManager.default.createFile(atPath: tvDir.appendingPathComponent("Andor.S01E02.mkv").path, contents: Data("v2".utf8))
        FileManager.default.createFile(atPath: tvDir.appendingPathComponent("._Andor.S01E01.mkv").path, contents: Data("junk".utf8))
        FileManager.default.createFile(atPath: movieDir.appendingPathComponent("Arrival.2016.2160p.x265.mkv").path, contents: Data("m1".utf8))

        let db = try await AppDatabase.open()
        let mediaRepo = MediaRepository(appDatabase: db)
        let episodeRepo = EpisodeRepository(appDatabase: db)
        let scanner = LibraryScannerService(mediaRepository: mediaRepo, episodeRepository: episodeRepo)

        let result = try await scanner.scanFolders([tempRoot.path, tempRoot.appendingPathComponent("missing").path])
        XCTAssertEqual(result.scannedFiles, 3)
        XCTAssertEqual(result.movieCount, 1)
        XCTAssertEqual(result.tvShowCount, 1)
        XCTAssertEqual(result.episodeCount, 2)
        XCTAssertEqual(result.missingFolders, 1)

        let all = try await mediaRepo.fetchAllMedia()
        XCTAssertEqual(all.count, 2)
        await db.close()
    }

    func testSubtitleNormalizerAndExternalFinder() throws {
        let sample = "1\n00:00:01,000 --> 00:00:03,000\n你好，星际穿越\n"
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let gbkData = (sample as NSString).data(using: gbEncoding)!
        let normalizedUtf8 = SubtitleTextNormalizer.toUtf8Data(gbkData)
        XCTAssertEqual(String(data: normalizedUtf8, encoding: .utf8), sample)

        // UTF-16 LE BOM 测试
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(sample.data(using: .utf16LittleEndian)!)
        XCTAssertEqual(SubtitleTextNormalizer.decodeToString(utf16), sample)

        let found = ExternalSubtitleFinder.findAmongSiblings(
            mediaPath: "/Movies/Dune.2024.mkv",
            siblingPaths: [
                "/Movies/Dune.2024.en.srt",
                "/Movies/Dune.2024.chs.ass",
                "/Movies/Dune.2024.cht.srt",
                "/Movies/Other.chs.srt",
            ]
        )
        XCTAssertEqual(found.count, 3)
        XCTAssertEqual(found.first?.languageHint, "chs")
        XCTAssertEqual(found[1].languageHint, "cht")
        XCTAssertEqual(found[2].languageHint, "en")
    }

    func testTmdbMetadataServiceSearchDetailsCreditsAndEnrich() async throws {
        let transport = MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("search/movie") {
                let json = """
                {"results":[{"id":693134,"title":"沙丘2","overview":"保罗崛起","poster_path":"/d2.jpg","release_date":"2024-03-01"}]}
                """
                return HTTPResponseData(statusCode: 200, body: Data(json.utf8))
            }
            if url.contains("/movie/693134/credits") {
                let json = """
                {"cast":[{"name":"Timothée Chalamet","character":"Paul Atreides","profile_path":"/tc.jpg"}]}
                """
                return HTTPResponseData(statusCode: 200, body: Data(json.utf8))
            }
            if url.contains("/movie/693134") {
                let json = """
                {"id":693134,"title":"沙丘2","overview":"史诗终章","poster_path":"/d2.jpg","backdrop_path":"/d2bg.jpg","release_date":"2024-03-01","vote_average":8.4,"genres":[{"name":"科幻"},{"name":"冒险"}]}
                """
                return HTTPResponseData(statusCode: 200, body: Data(json.utf8))
            }
            return HTTPResponseData(statusCode: 404)
        }

        let tmdb = TmdbMetadataService(
            transport: transport,
            baseUri: TmdbMetadataService.normalizeApiBaseUri("https://tmdb-proxy.example/3/"),
            imageBaseUrl: "https://tmdb-img.example/t/p/"
        )
        XCTAssertEqual(tmdb.imageBaseUrl, "https://tmdb-img.example/t/p")

        let results = try await tmdb.search(query: "沙丘2", type: .movie, apiKey: "test-key")
        XCTAssertEqual(results.first?.id, 693134)

        let rawMovie = Media(id: "m1", title: "Dune Part Two", year: "2024", type: .movie, path: "/Movies/dune2.mkv")
        let enriched = try await tmdb.enrichMedia(rawMovie, apiKey: "test-key")
        XCTAssertEqual(enriched.title, "沙丘2")
        XCTAssertEqual(enriched.rating, "8.4")
        XCTAssertEqual(enriched.tmdbId, 693134)
        XCTAssertEqual(enriched.posterPath, "https://tmdb-img.example/t/p/w500/d2.jpg")
        XCTAssertEqual(LibraryShelfClassifier.classify(enriched), .movie)

        let credits = try await tmdb.fetchCredits(tmdbId: 693134, type: .movie, apiKey: "test-key")
        XCTAssertEqual(credits.first?.name, "Timothée Chalamet")
    }

    func testOfflineMetadataCatalogFreeFallbackAndLocalLlamaConfig() async throws {
        // 1. 离线 SQLite 元数据库（内存库）：零 Key、离线毫秒级匹配
        let catalog = try OfflineMetadataCatalog(path: ":memory:")
        try await catalog.upsert(
            OfflineCatalogEntry(
                tmdbId: 157336,
                mediaType: .movie,
                title: "星际穿越",
                originalTitle: "Interstellar",
                year: "2014",
                overview: "穿越虫洞寻找人类新家园。",
                posterPath: "/interstellar.jpg",
                rating: "8.7",
                genres: ["科幻", "剧情"]
            ),
            popularity: 120.0
        )
        let count = try await catalog.entryCount()
        XCTAssertEqual(count, 1)

        let db = try await AppDatabase.open()
        let mediaRepo = MediaRepository(appDatabase: db)
        let raw = Media(id: "m-offline", title: "Interstellar", year: "2014", type: .movie, path: "/Movies/interstellar.mkv")
        try await mediaRepo.upsertMedia(raw)

        // 2. 免 Key 公开源兜底（Mock TVMaze）
        let freeTransport = MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("api.tvmaze.com") {
                return HTTPResponseData(
                    statusCode: 200,
                    body: Data("""
                    [{"show":{"id":77,"name":"人生切割术","premiered":"2022-02-18","summary":"<p>记忆分割</p>","genres":["悬疑"],"rating":{"average":8.9},"image":{"original":"https://img.example.invalid/sev.jpg"}}}]
                    """.utf8)
                )
            }
            return HTTPResponseData(statusCode: 404)
        }
        let freeProvider = FreePublicMetadataProvider(transport: freeTransport)
        let tvRaw = Media(id: "tv-free", title: "Severance", year: "2022", type: .tv, path: "/TV/severance.mkv")
        try await mediaRepo.upsertMedia(tvRaw)

        let sync = LibraryMetadataSyncService(
            mediaRepository: mediaRepo,
            tmdb: TmdbMetadataService(transport: freeTransport),
            offlineCatalog: catalog,
            freeFallbackProvider: freeProvider,
            posterPrefetcher: { _ in }
        )
        let res = try await sync.enrichByIds(mediaIds: ["m-offline", "tv-free"], apiKey: "")
        XCTAssertEqual(res.updatedItems, 2)
        let enrichedMovie = try await mediaRepo.findById("m-offline")
        XCTAssertEqual(enrichedMovie?.title, "星际穿越")
        XCTAssertEqual(enrichedMovie?.tmdbId, 157336)
        let enrichedTv = try await mediaRepo.findById("tv-free")
        XCTAssertEqual(enrichedTv?.title, "人生切割术")
        await catalog.close()
        await db.close()

        // 3. llama.cpp 预设与启动参数校验（含 --lora）
        XCTAssertFalse(LlmProviderPresets.llamacpp.requiresApiKey)
        XCTAssertTrue(LlmProviderPresets.isLocalProvider(LlmProviderPresets.llamacpp.id))
        XCTAssertTrue(LlmProviderPresets.isCompactLocalModel(providerId: LlmProviderPresets.llamacpp.id, model: "qwen3.5-0.8b-instruct"))
        let args = LocalLlamaServerManager.buildArguments(
            for: LocalLlamaServerConfig(modelPath: "/tmp/qwen.gguf", loraPath: "/tmp/filmly-lora.gguf", port: 8080)
        )
        XCTAssertTrue(args.contains("-m"))
        XCTAssertTrue(args.contains("--lora"))
        XCTAssertTrue(args.contains("/tmp/filmly-lora.gguf"))
    }
}
