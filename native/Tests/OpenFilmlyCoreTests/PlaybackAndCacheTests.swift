import Foundation
import XCTest
@testable import OpenFilmlyCore

@MainActor
private final class MockPlaybackEngine: PlaybackEngineProtocol {
    var state = PlaybackState()
    private(set) var openedSource: PlaybackSource?
    private(set) var openedStartMs: Int = 0
    private(set) var playCallCount = 0

    func open(source: PlaybackSource, startPositionMs: Int) async throws {
        openedSource = source
        openedStartMs = startPositionMs
        state.positionMs = startPositionMs
        state.durationMs = 7_200_000
    }

    func play() async {
        playCallCount += 1
        state.isPlaying = true
    }

    func pause() async {
        state.isPlaying = false
    }

    func seek(toMs positionMs: Int) async {
        state.positionMs = positionMs
    }

    func setRate(_ rate: Double) async {
        state.rate = rate
    }

    func setVolume(_ volume: Int) async {
        state.volume = min(100, max(0, volume))
    }

    func selectAudioTrack(id: String) async {
        state.selectedAudioId = id
    }

    func selectSubtitle(id: String?) async {
        state.selectedSubtitleId = id
    }

    func addExternalSubtitle(uri: String, title: String) async {
        let track = PlaybackTrack(id: uri, index: state.subtitleTracks.count + 1, title: title, isExternal: true)
        state.subtitleTracks.append(track)
        state.selectedSubtitleId = track.id
    }

    func stop() async {
        state.isPlaying = false
    }
}

final class PlaybackAndCacheTests: XCTestCase {
    func testPlaybackSourceResolverCoversAllSourceKinds() async throws {
        let proxy = LocalHttpRangeProxyServer(source: InMemoryRangeSource())
        let embyTransport = MockHTTPTransport { _ in HTTPResponseData(statusCode: 200) }
        let embyService = EmbyService(transport: embyTransport)
        let embySession = EmbySession(baseUrl: "http://emby.local:8096", userId: "u1", accessToken: "t1")

        let resolver = PlaybackSourceResolver(
            proxyServer: proxy,
            webDavConfigProvider: { WebDavConfig(baseUrl: "https://dav.local/media", username: "u", password: "p") },
            embyService: embyService,
            embySessionProvider: { embySession }
        )

        // 1. Emby 流式解析
        let embyMedia = Media(id: "e1", title: "Emby Film", type: .movie, path: "emby://9988")
        let embySrc = try await resolver.resolve(media: embyMedia)
        XCTAssertEqual(embySrc.sourceKind, .emby)
        XCTAssertTrue(embySrc.uri.contains("/Videos/9988/stream"))
        XCTAssertTrue(embySrc.uri.contains("api_key=t1"))

        // 2. WebDAV 流式解析 + Authorization 头
        let davMedia = Media(id: "d1", title: "DAV Film", type: .movie, path: "webdav:///Movies/Arrival.mkv")
        let davSrc = try await resolver.resolve(media: davMedia)
        XCTAssertEqual(davSrc.sourceKind, .webdav)
        XCTAssertEqual(davSrc.uri, "https://dav.local/media/Movies/Arrival.mkv")
        XCTAssertTrue(davSrc.httpHeaders["Authorization"]?.hasPrefix("Basic ") == true)
        XCTAssertTrue(davSrc.prefersVlcEngine)

        // 3. SMB 代理流式解析
        let smbMedia = Media(id: "s1", title: "SMB Film", type: .movie, path: "smb://192.168.1.10/Media/Dune.mkv")
        let smbSrc = try await resolver.resolve(media: smbMedia)
        XCTAssertEqual(smbSrc.sourceKind, .smb)
        XCTAssertTrue(smbSrc.uri.hasPrefix("http://127.0.0.1:"))

        await proxy.stop()
    }

    @MainActor
    func testPlaybackCoordinatorResumesSelectsChineseSubAndPersistsEvents() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_play_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let videoFile = tempDir.appendingPathComponent("Dune.mp4")
        let chsSub = tempDir.appendingPathComponent("Dune.chs.srt")
        let enSub = tempDir.appendingPathComponent("Dune.en.srt")
        FileManager.default.createFile(atPath: videoFile.path, contents: Data("mp4".utf8))
        FileManager.default.createFile(atPath: chsSub.path, contents: Data("1\n00:00:01,000 --> 00:00:02,000\n你好\n".utf8))
        FileManager.default.createFile(atPath: enSub.path, contents: Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8))

        let appDb = try await AppDatabase.open()
        let intel = try await IntelligenceStore.open()
        let progressRepo = PlaybackProgressRepository(appDatabase: appDb)
        let proxy = LocalHttpRangeProxyServer(source: InMemoryRangeSource())
        let resolver = PlaybackSourceResolver(proxyServer: proxy)

        let media = Media(id: "m-local", title: "Dune", type: .movie, path: videoFile.path)
        _ = try await progressRepo.saveProgress(mediaId: "m-local", positionMs: 180_000, durationMs: 7_200_000)

        let coordinator = PlaybackCoordinator(
            progressRepository: progressRepo,
            watchEventRepository: intel.watchEvents,
            resolver: resolver
        )
        let engine = MockPlaybackEngine()
        let prepared = try await coordinator.prepareAndOpen(media: media, using: engine)

        XCTAssertEqual(prepared.resumeMs, 180_000)
        XCTAssertEqual(engine.openedStartMs, 180_000)
        XCTAssertEqual(engine.playCallCount, 1)
        XCTAssertEqual(prepared.source.subtitles.count, 2)
        XCTAssertEqual(engine.state.selectedSubtitleId, prepared.source.subtitles.first?.id)

        // 节流内不写入，强制保存写入，接近完播写入完成事件
        try await coordinator.persistProgress(media: media, positionMs: 181_000, durationMs: 7_200_000)
        let afterThrottle = try await progressRepo.getProgress(mediaId: "m-local")
        XCTAssertEqual(afterThrottle?.positionMs, 180_000)

        try await coordinator.persistProgress(media: media, positionMs: 7_000_000, durationMs: 7_200_000, force: true)
        let afterComplete = try await progressRepo.getProgress(mediaId: "m-local")
        XCTAssertTrue(afterComplete?.completed ?? false)

        let events = try await intel.watchEvents.fetchForMedia("m-local")
        XCTAssertEqual(Set(events.map(\.kind)), Set([.resumed, .completed]))

        await proxy.stop()
        await appDb.close()
        await intel.database.close()
    }

    func testFilmlyImageCacheMemoryDiskHitAndClear() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_imgcache_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tinyPngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        let pngData = Data(base64Encoded: tinyPngBase64)!

        let transport = MockHTTPTransport { _ in
            HTTPResponseData(statusCode: 200, body: pngData)
        }
        let cache = FilmlyImageCache(directory: tempDir, transport: transport, maxDiskBytes: 1024 * 1024)
        let url = URL(string: "https://img.example/poster.png")!

        let firstLoad = try await cache.loadImageData(from: url, maxPixelSize: nil)
        XCTAssertEqual(firstLoad, pngData)
        let reqCount1 = await transport.recordedRequests.count
        XCTAssertEqual(reqCount1, 1)

        // 第二次命中缓存，不再发起网络请求
        let secondLoad = try await cache.loadImageData(from: url, maxPixelSize: nil)
        XCTAssertEqual(secondLoad, pngData)
        let reqCount2 = await transport.recordedRequests.count
        XCTAssertEqual(reqCount2, 1)
        let usage = await cache.diskUsageBytes()
        XCTAssertGreaterThan(usage, 0)

        await cache.clearAll()
        let usageAfterClear = await cache.diskUsageBytes()
        XCTAssertEqual(usageAfterClear, 0)
    }
}
