import CoreFoundation
import Foundation
import XCTest
@testable import OpenFilmlyCore

// MARK: - 测试桩

/// 记录连接配置并按路径提供文件的 SMB 会话桩（目录列举按父目录过滤）。
private actor PlayerMockSmbSession: SmbClientSession {
    let files: [String: Data]

    init(files: [String: Data]) {
        self.files = files
    }

    func close() async {}

    func listShares() async throws -> [SmbFileEntry] { [] }

    func listDirectory(path: String) async throws -> [SmbFileEntry] {
        let dir = path.hasSuffix("/") ? String(path.dropLast()) : path
        return files.keys
            .filter { ($0 as NSString).deletingLastPathComponent == dir }
            .sorted()
            .map { SmbFileEntry(name: ($0 as NSString).lastPathComponent, path: $0, isDirectory: false, sizeBytes: Int64(files[$0]?.count ?? 0)) }
    }

    func fileSize(path: String) async throws -> Int64 {
        guard let data = files[path] else { throw SmbServiceError.fileNotFound(path) }
        return Int64(data.count)
    }

    func readRange(path: String, start: Int64, end: Int64) async throws -> Data {
        guard let data = files[path] else { throw SmbServiceError.fileNotFound(path) }
        let lower = max(0, Int(start))
        let upper = min(data.count - 1, Int(end))
        guard upper >= lower else { return Data() }
        return data.subdata(in: lower..<(upper + 1))
    }
}

private actor ConnectRecorder {
    private(set) var configs: [SmbConfig] = []
    func record(_ config: SmbConfig) { configs.append(config) }
}

private func gb18030(_ text: String) -> Data {
    let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
    return (text as NSString).data(using: encoding)!
}

private let mkvMagic = Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x02, 0x03, 0x04])

// MARK: - 片源解析

/// 片源解析规则测试。媒体行的格式取自真实迁移库（旧 Flutter SQLite 写入的 `path` / `full_path` / `details.source`）。
final class PlayerSourceResolverTests: XCTestCase {
    private func makeSmbStack(
        files: [String: Data],
        recorder: ConnectRecorder = ConnectRecorder()
    ) async throws -> (SmbService, LocalHttpRangeProxyServer) {
        let session = PlayerMockSmbSession(files: files)
        let service = SmbService { config in
            await recorder.record(config)
            return session
        }
        let proxy = LocalHttpRangeProxyServer(source: service)
        return (service, proxy)
    }

    private func storedSmbConfig() -> SmbConfig {
        SmbConfig(host: "192.168.31.252", username: "xiaoyu", password: "pw")
    }

    // 迁移库里的 SMB 电影：path 是 smb:// 直链，full_path 与 details.source.path 以共享名开头。
    func testSmbMovieRowResolvesToProxyUrlWithNormalizedCjkSubtitle() async throws {
        let moviePath = "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv"
        let subtitleText = "1\n00:00:01,000 --> 00:00:03,000\n我想玩个游戏\n"
        let recorder = ConnectRecorder()
        let (service, proxy) = try await makeSmbStack(
            files: [
                moviePath: mkvMagic,
                "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.chs.srt": gb18030(subtitleText),
                "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.en.srt": Data("1\n00:00:01,000 --> 00:00:03,000\nI want to play a game\n".utf8),
                "/wd/电影/Saw I-VII/Saw.2.1080p.BluRay.x265-n0m1.chs.srt": Data("other".utf8),
            ],
            recorder: recorder
        )
        defer { Task { await proxy.stop() } }
        let stored = storedSmbConfig()
        let resolver = PlaybackSourceResolver(smbService: service, proxyServer: proxy, smbConfigProvider: { stored })

        let media = Media(
            id: "smb://192.168.31.252\(moviePath)",
            title: "电锯惊魂",
            type: .movie,
            path: "smb://192.168.31.252\(moviePath)",
            fullPath: moviePath,
            detailsJson: #"{"source":{"kind":"smb","host":"192.168.31.252","path":"/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv","share":"wd","domain":"","username":"xiaoyu"}}"#
        )
        let source = try await resolver.resolve(media: media)

        XCTAssertEqual(source.sourceKind, .smb)
        XCTAssertTrue(source.uri.hasPrefix("http://127.0.0.1:"))
        XCTAssertTrue(source.uri.hasSuffix("/Saw.1080p.BluRay.x265-n0m1.mkv"))
        XCTAssertTrue(source.httpHeaders.isEmpty)

        // 连接时不绑定默认共享，凭据来自已保存配置。
        let configs = await recorder.configs
        XCTAssertEqual(configs.count, 1)
        XCTAssertEqual(configs.first?.host, "192.168.31.252")
        XCTAssertEqual(configs.first?.username, "xiaoyu")
        XCTAssertEqual(configs.first?.password, "pw")
        XCTAssertEqual(configs.first?.share, "")

        // 视频经代理可按 Range 读取。
        var request = URLRequest(url: try XCTUnwrap(URL(string: source.uri)))
        request.setValue("bytes=0-3", forHTTPHeaderField: "Range")
        let (head, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(head, mkvMagic.prefix(4))

        // 只匹配同名字幕，简体中文排在最前；GBK 内容被转成 UTF-8 后以内存资源提供。
        XCTAssertEqual(source.subtitles.map(\.language), ["chs", "en"])
        XCTAssertEqual(source.subtitles.first?.title, "外挂 · 简体中文 (Saw.1080p.BluRay.x265-n0m1.chs.srt)")
        let subtitleUrl = try XCTUnwrap(URL(string: try XCTUnwrap(source.subtitles.first?.uri)))
        XCTAssertTrue(subtitleUrl.absoluteString.contains("/stream/memory-"))
        let (subtitleBody, subtitleResponse) = try await URLSession.shared.data(from: subtitleUrl)
        XCTAssertEqual(String(data: subtitleBody, encoding: .utf8), subtitleText)
        XCTAssertEqual(
            (subtitleResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
            "application/x-subrip; charset=utf-8"
        )
    }

    // 迁移库里的 SMB 剧集：剧的 source.path 是不带前导斜杠的目录，分集 path 是 smb:// 直链。
    func testSmbEpisodeInheritsShowSourceAndPlaysEpisodeFile() async throws {
        let episodePath = "/wd/电视剧/绝命毒师/S05.第五季/S05E02.Madrigal.mkv"
        let (service, proxy) = try await makeSmbStack(files: [episodePath: mkvMagic])
        defer { Task { await proxy.stop() } }
        let stored = storedSmbConfig()
        let resolver = PlaybackSourceResolver(smbService: service, proxyServer: proxy, smbConfigProvider: { stored })

        let show = Media(
            id: "tv:smb:MTkyLjE2OC4zMS4yNTJ8d2Q:绝命毒师",
            title: "绝命毒师",
            type: .tv,
            path: "tv:smb:MTkyLjE2OC4zMS4yNTJ8d2Q:绝命毒师",
            fullPath: "wd/电视剧/绝命毒师",
            detailsJson: #"{"source":{"kind":"smb","host":"192.168.31.252","path":"wd/电视剧/绝命毒师","share":"wd","domain":"","username":"xiaoyu"}}"#
        )
        let episode = Episode(
            id: "smb://192.168.31.252\(episodePath)",
            showId: show.id,
            seasonNumber: 5,
            episodeNumber: 2,
            title: "Madrigal",
            path: "smb://192.168.31.252\(episodePath)",
            fullPath: episodePath
        )

        let source = try await resolver.resolve(media: show, episode: episode)
        XCTAssertEqual(source.sourceKind, .smb)
        let (body, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: source.uri)))
        XCTAssertEqual(body, mkvMagic)

        // 只给剧本身（没有选定分集）时不能把 `tv:` 占位 id 当文件播放。
        do {
            _ = try await PlaybackSourceResolver().resolve(
                media: Media(id: "tv:怪奇物语", title: "怪奇物语", type: .tv, path: "tv:怪奇物语")
            )
            XCTFail("tv: 占位路径应当报错")
        } catch let error as PlaybackResolverError {
            guard case .noEpisodes = error else { return XCTFail("错误类型不符：\(error)") }
        }
    }

    // 同一会话先后播放两个共享上的影片：不重复连接，且两个都能取到流。
    func testSwitchingBetweenSharesInOneSessionKeepsWorking() async throws {
        let first = "/wd/电影/A.mkv"
        let second = "/wd-downloads/aria2-downloads/B.mkv"
        let recorder = ConnectRecorder()
        let (service, proxy) = try await makeSmbStack(
            files: [first: Data("AAAA".utf8), second: Data("BBBB".utf8)],
            recorder: recorder
        )
        defer { Task { await proxy.stop() } }
        let stored = storedSmbConfig()
        let resolver = PlaybackSourceResolver(smbService: service, proxyServer: proxy, smbConfigProvider: { stored })

        func media(_ path: String, share: String) -> Media {
            Media(
                id: "smb://192.168.31.252\(path)",
                title: path,
                type: .movie,
                path: "smb://192.168.31.252\(path)",
                fullPath: path,
                detailsJson: #"{"source":{"kind":"smb","host":"192.168.31.252","path":"\#(path)","share":"\#(share)"}}"#
            )
        }
        let a = try await resolver.resolve(media: media(first, share: "wd"))
        let b = try await resolver.resolve(media: media(second, share: "wd-downloads"))
        XCTAssertNotEqual(a.uri, b.uri)
        let (bodyA, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: a.uri)))
        let (bodyB, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: b.uri)))
        XCTAssertEqual(String(data: bodyA, encoding: .utf8), "AAAA")
        XCTAssertEqual(String(data: bodyB, encoding: .utf8), "BBBB")

        let configs = await recorder.configs
        XCTAssertEqual(configs.count, 1, "同一主机只应连接一次")
        XCTAssertEqual(configs.first?.share, "")
    }

    func testSmbErrorsAreSpecific() async throws {
        let (service, proxy) = try await makeSmbStack(files: [:])
        defer { Task { await proxy.stop() } }
        let media = Media(
            id: "m",
            title: "缺失",
            type: .movie,
            path: "smb://192.168.31.252/wd/电影/missing.mkv",
            detailsJson: #"{"source":{"kind":"smb","host":"192.168.31.252","path":"/wd/电影/missing.mkv","share":"wd"}}"#
        )

        // 1. 没有任何已保存凭据。
        do {
            _ = try await PlaybackSourceResolver(smbService: service, proxyServer: proxy).resolve(media: media)
            XCTFail("未配置凭据应当报错")
        } catch let error as PlaybackResolverError {
            guard case .smbNotConfigured = error else { return XCTFail("错误类型不符：\(error)") }
        }

        // 2. 已保存的凭据属于另一台 NAS：不能悄悄拿去登录。
        let other = SmbConfig(host: "10.0.0.9", username: "someone", password: "secret")
        do {
            _ = try await PlaybackSourceResolver(smbService: service, proxyServer: proxy, smbConfigProvider: { other })
                .resolve(media: media)
            XCTFail("主机不一致应当报错")
        } catch let error as PlaybackResolverError {
            guard case .smbNotConfigured(let message) = error else { return XCTFail("错误类型不符：\(error)") }
            XCTAssertTrue(message.contains("192.168.31.252"))
            XCTAssertTrue(message.contains("10.0.0.9"))
            XCTAssertFalse(message.contains("secret"))
        }
        let connectedAfterMismatch = await service.isConnected
        XCTAssertFalse(connectedAfterMismatch)

        // 3. 按主机查到正确凭据后能连上，但文件不存在 → 明确的「找不到文件」。
        let right = storedSmbConfig()
        let resolver = PlaybackSourceResolver(
            smbService: service,
            proxyServer: proxy,
            smbConfigProvider: { other },
            smbConfigForHost: { host in host == "192.168.31.252" ? right : nil }
        )
        do {
            _ = try await resolver.resolve(media: media)
            XCTFail("文件不存在应当报错")
        } catch let error as PlaybackResolverError {
            guard case .smbFileNotFound(let path) = error else { return XCTFail("错误类型不符：\(error)") }
            XCTAssertEqual(path, "/wd/电影/missing.mkv")
        }
    }

    // 跨设备迁移来的 `/Volumes/<share>/…` 本地路径在本机不存在时，改走 SMB 流。
    func testMissingVolumesPathFallsBackToSmbStream() async throws {
        let volumePath = "/Volumes/__filmly_test_share__/IMDB TOP 250/001.肖申克的救赎/Shawshank.mkv"
        let smbPath = "/__filmly_test_share__/IMDB TOP 250/001.肖申克的救赎/Shawshank.mkv"
        let (service, proxy) = try await makeSmbStack(files: [smbPath: mkvMagic])
        defer { Task { await proxy.stop() } }
        let stored = storedSmbConfig()
        let resolver = PlaybackSourceResolver(smbService: service, proxyServer: proxy, smbConfigProvider: { stored })

        let media = Media(id: volumePath, title: "肖申克的救赎", type: .movie, path: volumePath, fullPath: volumePath)
        let source = try await resolver.resolve(media: media)
        XCTAssertEqual(source.sourceKind, .smb)
        let (body, _) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: source.uri)))
        XCTAssertEqual(body, mkvMagic)

        // 没有 SMB 能力时保持本地文件地址，由播放器报「找不到媒体文件」。
        let plain = try await PlaybackSourceResolver().resolve(media: media)
        XCTAssertEqual(plain.sourceKind, .local)
        XCTAssertTrue(plain.uri.hasPrefix("file:///Volumes/"))
    }

    func testLocalFileKeepsRawSidecarUrisWithFlutterLabels() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("filmly_resolver_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let video = dir.appendingPathComponent("沙丘 2.mkv")
        let chs = dir.appendingPathComponent("沙丘 2.chs.srt")
        let plain = dir.appendingPathComponent("沙丘 2.srt")
        try mkvMagic.write(to: video)
        try gb18030("1\n00:00:01,000 --> 00:00:02,000\n香料必须流动\n").write(to: chs)
        try Data("1\n00:00:01,000 --> 00:00:02,000\nThe spice must flow\n".utf8).write(to: plain)

        let source = try await PlaybackSourceResolver().resolve(
            media: Media(id: "local", title: "沙丘 2", type: .movie, path: video.path, fullPath: video.path)
        )
        XCTAssertEqual(source.sourceKind, .local)
        func resolved(_ path: String?) -> String? {
            path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        }
        XCTAssertEqual(resolved(URL(string: source.uri)?.path), resolved(video.path))
        XCTAssertEqual(source.subtitles.count, 2)
        XCTAssertEqual(source.subtitles[0].title, "外挂 · 简体中文 (沙丘 2.chs.srt)")
        XCTAssertEqual(source.subtitles[1].title, "外挂 · 沙丘 2.srt")
        // 保持原始文件地址（编码归一化在挂载时做），而不是代理地址。
        XCTAssertEqual(resolved(URL(string: source.subtitles[0].uri)?.path), resolved(chs.path))
        XCTAssertTrue(source.subtitles.allSatisfy { $0.uri.hasPrefix("file://") })
    }

    func testWebDavDetailsSourceEncodesPathAndFindsSubtitles() async throws {
        let subtitleText = "1\n00:00:01,000 --> 00:00:02,000\n降临\n"
        let propfind = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>8</D:getcontentlength></D:prop></D:propstat></D:response>
          <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.chs.srt</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>40</D:getcontentlength></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let subtitleBytes = gb18030(subtitleText)
        let transport = MockHTTPTransport { request in
            let url = request.url?.absoluteString ?? ""
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic dTpw")
            if request.httpMethod == "PROPFIND" {
                return HTTPResponseData(statusCode: 207, body: Data(propfind.utf8))
            }
            if url.hasSuffix(".chs.srt") {
                if request.httpMethod == "HEAD" {
                    return HTTPResponseData(statusCode: 200, headers: ["Content-Length": "\(subtitleBytes.count)"])
                }
                return HTTPResponseData(statusCode: 206, body: subtitleBytes)
            }
            return HTTPResponseData(statusCode: 404)
        }
        let proxy = LocalHttpRangeProxyServer(source: InMemoryRangeSource())
        defer { Task { await proxy.stop() } }
        let resolver = PlaybackSourceResolver(
            proxyServer: proxy,
            webDavConfigProvider: { WebDavConfig(baseUrl: "https://nas.example.com/dav", username: "u", password: "p") },
            webDavServiceFactory: { WebDavService(config: $0, transport: transport) }
        )

        let media = Media(
            id: "webdav|https://old.example.com/dav|/电影/Arrival 2016.mkv",
            title: "降临",
            type: .movie,
            path: "webdav|https://old.example.com/dav|/电影/Arrival 2016.mkv",
            fullPath: "/电影/Arrival 2016.mkv",
            detailsJson: #"{"source":{"kind":"webdav","base":"https://old.example.com/dav","path":"/电影/Arrival 2016.mkv"}}"#
        )
        let source = try await resolver.resolve(media: media)

        // 用当前配置的根地址 + 逐段百分号编码。
        XCTAssertEqual(source.sourceKind, .webdav)
        XCTAssertEqual(source.uri, "https://nas.example.com/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv")
        XCTAssertEqual(source.httpHeaders["Authorization"], "Basic dTpw")

        XCTAssertEqual(source.subtitles.count, 1)
        XCTAssertEqual(source.subtitles.first?.title, "外挂 · 简体中文 (Arrival 2016.chs.srt)")
        let subtitleUrl = try XCTUnwrap(URL(string: try XCTUnwrap(source.subtitles.first?.uri)))
        XCTAssertEqual(subtitleUrl.host, "127.0.0.1")
        let (body, _) = try await URLSession.shared.data(from: subtitleUrl)
        XCTAssertEqual(String(data: body, encoding: .utf8), subtitleText)

        // 凭据被清空：回退到入库时记录的根地址，不带鉴权头，也不去列目录。
        let anonymous = try await PlaybackSourceResolver(proxyServer: proxy).resolve(media: media)
        XCTAssertEqual(anonymous.uri, "https://old.example.com/dav/%E7%94%B5%E5%BD%B1/Arrival%202016.mkv")
        XCTAssertTrue(anonymous.httpHeaders.isEmpty)
        XCTAssertTrue(anonymous.subtitles.isEmpty)
    }

    func testDirectHttpLinkOnlyGetsCredentialsUnderConfiguredWebDavRoot() async throws {
        let resolver = PlaybackSourceResolver(
            webDavConfigProvider: { WebDavConfig(baseUrl: "https://nas.example.com/dav", username: "u", password: "p") }
        )
        let inside = try await resolver.resolve(
            media: Media(id: "a", title: "a", type: .movie, path: "https://nas.example.com/dav/Movies/a.mkv")
        )
        XCTAssertEqual(inside.httpHeaders["Authorization"], "Basic dTpw")

        let outside = try await resolver.resolve(
            media: Media(id: "b", title: "b", type: .movie, path: "https://cdn.other.example/video/b.mp4")
        )
        XCTAssertEqual(outside.uri, "https://cdn.other.example/video/b.mp4")
        XCTAssertTrue(outside.httpHeaders.isEmpty, "不能把 WebDAV 账号发给无关主机")

        let sibling = try await resolver.resolve(
            media: Media(id: "c", title: "c", type: .movie, path: "https://nas.example.com/davx/c.mp4")
        )
        XCTAssertTrue(sibling.httpHeaders.isEmpty)
    }

    func testEmbyDetailsSourceBuildsStreamUrlOrFailsClearly() async throws {
        let media = Media(
            id: "emby|http://emby.local:8096|9988",
            title: "Emby Film",
            type: .movie,
            path: "emby|http://emby.local:8096|9988",
            fullPath: "9988",
            detailsJson: #"{"source":{"kind":"emby","base":"http://emby.local:8096","itemId":"9988"}}"#
        )
        let session = EmbySession(baseUrl: "http://emby.local:8096", userId: "u1", accessToken: "tok")
        let connected = PlaybackSourceResolver(
            embyService: EmbyService(transport: MockHTTPTransport { _ in HTTPResponseData(statusCode: 200) }),
            embySessionProvider: { session }
        )
        let source = try await connected.resolve(media: media)
        XCTAssertEqual(source.sourceKind, .emby)
        XCTAssertTrue(source.uri.hasPrefix("http://emby.local:8096/Videos/9988/stream?"))
        XCTAssertTrue(source.uri.contains("static=true"))
        XCTAssertTrue(source.uri.contains("api_key=tok"))

        // 未登录时不能把 `emby|…` 当成本地文件路径去播。
        do {
            _ = try await PlaybackSourceResolver().resolve(media: media)
            XCTFail("未登录 Emby 应当报错")
        } catch let error as PlaybackResolverError {
            guard case .embyNotConnected = error else { return XCTFail("错误类型不符：\(error)") }
        }
    }
}

// MARK: - 本地 Range 代理

final class PlayerRangeProxyTests: XCTestCase {
    private func status(_ response: URLResponse) -> Int? { (response as? HTTPURLResponse)?.statusCode }

    func testRangeSemanticsForStreamedAndMemoryResources() async throws {
        let payload = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let source = InMemoryRangeSource(entries: ["/share/目录/影片 [1080p].mkv": payload])
        let proxy = LocalHttpRangeProxyServer(source: source)
        try await proxy.start()
        defer { Task { await proxy.stop() } }

        let raw = await proxy.urlFor(sourceId: "/share/目录/影片 [1080p].mkv", displayName: "影片 [1080p]'s cut.mkv")
        let urlString = try XCTUnwrap(raw)
        // 文件名里的中文、空格、方括号、撇号都必须被编码。
        let lastComponent = try XCTUnwrap(urlString.split(separator: "/").last)
        XCTAssertNil(lastComponent.rangeOfCharacter(from: CharacterSet(charactersIn: " []'")))
        XCTAssertTrue(lastComponent.hasSuffix(".mkv"))
        let url = try XCTUnwrap(URL(string: urlString))

        // 同一路径重复注册返回同一地址。
        let again = await proxy.urlFor(sourceId: "/share/目录/影片 [1080p].mkv", displayName: "影片 [1080p]'s cut.mkv")
        XCTAssertEqual(again, urlString)

        // 无 Range → 200 全量。
        let (full, fullResponse) = try await URLSession.shared.data(from: url)
        XCTAssertEqual(status(fullResponse), 200)
        XCTAssertEqual(full, payload)
        XCTAssertEqual((fullResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")

        func ranged(_ range: String, method: String = "GET") async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue(range, forHTTPHeaderField: "Range")
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, try XCTUnwrap(response as? HTTPURLResponse))
        }

        let (middle, middleResponse) = try await ranged("bytes=100-199")
        XCTAssertEqual(middleResponse.statusCode, 206)
        XCTAssertEqual(middleResponse.value(forHTTPHeaderField: "Content-Range"), "bytes 100-199/4096")
        XCTAssertEqual(middle, payload.subdata(in: 100..<200))

        let (openEnded, openResponse) = try await ranged("bytes=4000-")
        XCTAssertEqual(openResponse.statusCode, 206)
        XCTAssertEqual(openEnded, payload.subdata(in: 4000..<4096))

        // 结尾越界的请求被截断到文件末尾。
        let (clamped, clampedResponse) = try await ranged("bytes=4090-9999")
        XCTAssertEqual(clampedResponse.value(forHTTPHeaderField: "Content-Range"), "bytes 4090-4095/4096")
        XCTAssertEqual(clamped.count, 6)

        // 后缀 Range（MKV 索引 / MP4 moov 常在文件末尾）。
        let (suffix, suffixResponse) = try await ranged("bytes=-16")
        XCTAssertEqual(suffixResponse.statusCode, 206)
        XCTAssertEqual(suffix, payload.suffix(16))

        let (_, unsatisfiable) = try await ranged("bytes=5000-6000")
        XCTAssertEqual(unsatisfiable.statusCode, 416)
        XCTAssertEqual(unsatisfiable.value(forHTTPHeaderField: "Content-Range"), "bytes */4096")

        let (headBody, headResponse) = try await ranged("bytes=0-9", method: "HEAD")
        XCTAssertEqual(headResponse.statusCode, 206)
        XCTAssertTrue(headBody.isEmpty)

        // 内存资源（转码后的字幕）。
        let memoryRaw = await proxy.urlForBytes(Data("你好".utf8), displayName: "中文 字幕.ass")
        let memoryUrl = try XCTUnwrap(URL(string: try XCTUnwrap(memoryRaw)))
        let (memoryBody, memoryResponse) = try await URLSession.shared.data(from: memoryUrl)
        XCTAssertEqual(String(data: memoryBody, encoding: .utf8), "你好")
        XCTAssertEqual(
            (memoryResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
            "text/x-ssa; charset=utf-8"
        )

        // 未注册的 token。
        let port = await proxy.port
        let unknown = try XCTUnwrap(URL(string: "http://127.0.0.1:\(try XCTUnwrap(port))/stream/999/x.mkv"))
        let (_, unknownResponse) = try await URLSession.shared.data(from: unknown)
        XCTAssertEqual(status(unknownResponse), 404)
    }

    func testSourceErrorSurfacesAs500InsteadOfHanging() async throws {
        let proxy = LocalHttpRangeProxyServer(source: InMemoryRangeSource())
        try await proxy.start()
        defer { Task { await proxy.stop() } }
        let raw = await proxy.urlFor(sourceId: "/share/missing.mkv", displayName: "missing.mkv")
        let (_, response) = try await URLSession.shared.data(from: try XCTUnwrap(URL(string: try XCTUnwrap(raw))))
        XCTAssertEqual(status(response), 500)
    }

    func testRestartKeepsPreviouslyIssuedUrlsValid() async throws {
        let source = InMemoryRangeSource(entries: ["/a.mkv": Data("payload".utf8)])
        let proxy = LocalHttpRangeProxyServer(source: source)

        // 并发启动只绑定一个监听端口。
        async let first: Void = proxy.start()
        async let second: Void = proxy.start()
        _ = try await (first, second)
        let portBefore = await proxy.port
        XCTAssertNotNil(portBefore)

        let raw = await proxy.urlFor(sourceId: "/a.mkv", displayName: "a.mkv")
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(raw)))

        // 模拟监听被系统回收（iOS 进后台）后重新起播。
        await proxy.stop()
        let running = await proxy.isRunning
        XCTAssertFalse(running)
        try await proxy.start()
        let portAfter = await proxy.port
        XCTAssertEqual(portAfter, portBefore, "重启后应复用原端口")

        let session = URLSession(configuration: .ephemeral)
        let (body, response) = try await session.data(from: url)
        XCTAssertEqual(status(response), 200)
        XCTAssertEqual(String(data: body, encoding: .utf8), "payload")
        await proxy.stop()
    }
}

// MARK: - 播放器纯逻辑

final class PlayerSupportTests: XCTestCase {
    func testSubtitlePreferencePrefersSimplifiedThenChineseThenAnySidecar() {
        let english = PlaybackTrack(id: "2", index: 2, title: "English", language: "eng")
        let traditional = PlaybackTrack(id: "3", index: 3, title: "繁體", language: "chi")
        let simplified = PlaybackTrack(id: "4", index: 4, title: "简体中文", language: nil)
        let disabled = PlaybackTrack(id: "-1", index: -1, title: "Disable")
        let sidecarEnglish = PlaybackSubtitleSource(uri: "file:///m.en.srt", title: "外挂 · English (m.en.srt)", language: "en")
        let sidecarChinese = PlaybackSubtitleSource(uri: "file:///m.chs.srt", title: "外挂 · 简体中文 (m.chs.srt)", language: "chs")

        // 简体外挂 > 简体内嵌。
        XCTAssertEqual(
            SubtitlePreference.choose(embedded: [english, simplified], external: [sidecarEnglish, sidecarChinese]),
            .external(sidecarChinese)
        )
        // 简体内嵌 > 任意语言外挂。
        XCTAssertEqual(
            SubtitlePreference.choose(embedded: [disabled, english, traditional, simplified], external: [sidecarEnglish]),
            .embedded(simplified)
        )
        // 只有繁体内嵌时选繁体。
        XCTAssertEqual(SubtitlePreference.choose(embedded: [english, traditional], external: []), .embedded(traditional))
        // 没有中文时：有外挂就加载外挂，否则不替换播放器默认选择。
        XCTAssertEqual(SubtitlePreference.choose(embedded: [english], external: [sidecarEnglish]), .external(sidecarEnglish))
        XCTAssertNil(SubtitlePreference.choose(embedded: [disabled, english], external: []))
        // 外挂添加后在轨道列表里出现的那条不参与内嵌打分。
        let slave = PlaybackTrack(id: "9", index: 9, title: "简体中文", language: nil, isExternal: true)
        XCTAssertNil(SubtitlePreference.choose(embedded: [slave], external: []))

        XCTAssertEqual(PreferredSubtitleSelection.embedded(simplified).key, "embedded:4")
        XCTAssertEqual(PreferredSubtitleSelection.external(sidecarChinese).key, "external:file:///m.chs.srt")
    }

    func testFormatting() {
        XCTAssertEqual(PlayerFormatting.formatRate(1.0), "1x")
        XCTAssertEqual(PlayerFormatting.formatRate(2.0), "2x")
        XCTAssertEqual(PlayerFormatting.formatRate(1.25), "1.25x")
        XCTAssertEqual(PlayerFormatting.formatRate(0.5), "0.50x")
        XCTAssertEqual(PlayerFormatting.clampRate(9), 4.0)
        XCTAssertEqual(PlayerFormatting.clampRate(0.01), 0.25)
        XCTAssertEqual(PlayerFormatting.clampRate(1.0 + 0.1 + 0.1 + 0.1), 1.3)

        XCTAssertEqual(PlayerFormatting.formatDuration(milliseconds: 65_000), "01:05")
        XCTAssertEqual(PlayerFormatting.formatDuration(milliseconds: 3_725_000), "1:02:05")
        XCTAssertEqual(PlayerFormatting.formatLongClock(milliseconds: 65_000), "00:01:05")

        XCTAssertEqual(PlayerFormatting.formatTransferRate(bytesPerSecond: 3 * 1024 * 1024, showZero: false), "3.0 MB/s")
        XCTAssertEqual(PlayerFormatting.formatTransferRate(bytesPerSecond: 512 * 1024, showZero: false), "512 KB/s")
        XCTAssertEqual(PlayerFormatting.formatTransferRate(bytesPerSecond: 512, showZero: false), "0.5 KB/s")
        XCTAssertEqual(PlayerFormatting.formatTransferRate(bytesPerSecond: 0, showZero: true), "0 KB/s")
        XCTAssertEqual(PlayerFormatting.formatTransferRate(bytesPerSecond: 0, showZero: false), "")

        let episode = Episode(id: "e", showId: "s", seasonNumber: 1, episodeNumber: 3, title: "Pilot", path: "/p")
        XCTAssertEqual(PlayerFormatting.episodeLabel(episode), "S01E03 - Pilot")
        XCTAssertEqual(PlayerFormatting.displayEpisodeTitle(episode, tmdbName: "试播集"), "试播集")
        XCTAssertEqual(PlayerFormatting.displayEpisodeTitle(episode, tmdbName: nil), "Pilot")
        let noisy = Episode(id: "n", showId: "s", seasonNumber: 1, episodeNumber: 7, title: "Show S01E07 1080p AMZN WEB-DL", path: "/p")
        XCTAssertEqual(PlayerFormatting.displayEpisodeTitle(noisy, tmdbName: ""), "第7集")
        let untitled = Episode(id: "u", showId: "s", seasonNumber: 1, episodeNumber: 9, title: "  ", path: "/p")
        XCTAssertEqual(PlayerFormatting.displayEpisodeTitle(untitled, tmdbName: nil), "第9集")
        XCTAssertEqual(PlayerFormatting.episodeLabel(Episode(id: "x", showId: "s", seasonNumber: 12, episodeNumber: 1, path: "/p")), "S12E01")

        XCTAssertEqual(
            PlayerFormatting.trackLabel(PlaybackTrack(id: "1", index: 1, title: "DTS-HD MA 5.1", language: "eng"), fallbackPrefix: "音轨"),
            "DTS-HD MA 5.1 (eng)"
        )
        XCTAssertEqual(PlayerFormatting.trackLabel(PlaybackTrack(id: "3", index: 3, title: ""), fallbackPrefix: "字幕"), "字幕 3")
        XCTAssertEqual(PlayerFormatting.trackLabel(PlaybackTrack(id: "-1", index: -1, title: "Disable"), fallbackPrefix: "字幕"), "关闭")
    }

    func testUriClassifier() {
        XCTAssertTrue(PlaybackUriClassifier.isNetworkUri("http://127.0.0.1:5000/stream/1/a.mkv"))
        XCTAssertTrue(PlaybackUriClassifier.isNetworkUri("smb://nas/share/a.mkv"))
        XCTAssertFalse(PlaybackUriClassifier.isNetworkUri("/Volumes/wd/a.mkv"))
        XCTAssertFalse(PlaybackUriClassifier.isNetworkUri("file:///Volumes/wd/a.mkv"))

        XCTAssertEqual(PlaybackUriClassifier.localFilePath("/Volumes/wd/电影/a b.mkv"), "/Volumes/wd/电影/a b.mkv")
        XCTAssertEqual(
            PlaybackUriClassifier.localFilePath(URL(fileURLWithPath: "/Volumes/wd/电影/a b.mkv").absoluteString),
            "/Volumes/wd/电影/a b.mkv"
        )
        XCTAssertNil(PlaybackUriClassifier.localFilePath("http://127.0.0.1/a.mkv"))
        XCTAssertNil(PlaybackUriClassifier.localFilePath("smb://nas/share/a.mkv"))
        XCTAssertNil(PlaybackUriClassifier.localFilePath("  "))
    }

    func testTransferRateEstimatorSmoothsAndDecays() {
        var estimator = TransferRateEstimator()
        let start = Date(timeIntervalSince1970: 1_000)
        estimator.sample(now: start, bufferMs: 0, positionMs: 0, isPlaying: false, isBuffering: true, isOpening: true)
        XCTAssertEqual(estimator.bytesPerSecond, 0)

        // 0.8s 内缓冲前沿推进 1.6s → 8 Mbps 名义码率的 2 倍速 = 2,000,000 B/s。
        estimator.sample(now: start.addingTimeInterval(0.8), bufferMs: 1_600, positionMs: 0, isPlaying: false, isBuffering: true, isOpening: true)
        XCTAssertEqual(estimator.bytesPerSecond, 2_000_000, accuracy: 1)

        // 平稳播放（缓冲不再增长）按播放时长推进估算 1,000,000 B/s，并与上一值做指数平滑。
        estimator.sample(now: start.addingTimeInterval(1.6), bufferMs: 1_600, positionMs: 800, isPlaying: true, isBuffering: false, isOpening: false)
        XCTAssertEqual(estimator.bytesPerSecond, 2_000_000 * 0.55 + 1_000_000 * 0.45, accuracy: 1)

        // 暂停时保留上一次读数。
        let held = estimator.bytesPerSecond
        estimator.sample(now: start.addingTimeInterval(2.4), bufferMs: 1_600, positionMs: 800, isPlaying: false, isBuffering: false, isOpening: false)
        XCTAssertEqual(estimator.bytesPerSecond, held)

        // 缓冲中卡住超过 1.5s 才归零。
        estimator.sample(now: start.addingTimeInterval(3.0), bufferMs: 1_600, positionMs: 800, isPlaying: false, isBuffering: true, isOpening: false)
        XCTAssertEqual(estimator.bytesPerSecond, held)
        estimator.sample(now: start.addingTimeInterval(5.0), bufferMs: 1_600, positionMs: 800, isPlaying: false, isBuffering: true, isOpening: false)
        XCTAssertEqual(estimator.bytesPerSecond, 0)
    }

    func testEpisodePanelPagesByEpisodeNumber() {
        func episode(_ season: Int, _ number: Int) -> Episode {
            Episode(id: "s\(season)e\(number)", showId: "show", seasonNumber: season, episodeNumber: number, path: "/p")
        }
        // 第 1 季 24 集（乱序入参），第 2 季 3 集且集号从 5 开始。
        let episodes = (1...24).reversed().map { episode(1, $0) } + [episode(2, 5), episode(2, 6), episode(2, 12)]

        let first = PlayerEpisodePanelLayout(episodes: episodes, requestedSeason: 1, requestedPage: 0)
        XCTAssertEqual(first.seasonNumbers, [1, 2])
        XCTAssertEqual(first.seasonEpisodes.count, 24)
        XCTAssertEqual(first.pageCount, 3)
        XCTAssertEqual(first.pageEpisodes.map(\.episodeNumber), Array(1...10))
        XCTAssertEqual((0..<3).map(first.pageLabel), ["1-10", "11-20", "21-24"])

        let last = PlayerEpisodePanelLayout(episodes: episodes, requestedSeason: 1, requestedPage: 9)
        XCTAssertEqual(last.page, 2, "越界页码被夹到最后一页")
        XCTAssertEqual(last.pageEpisodes.map(\.episodeNumber), [21, 22, 23, 24])

        // 按集号分页而不是按下标：第 2 季的 E12 在第二页。
        let second = PlayerEpisodePanelLayout(episodes: episodes, requestedSeason: 2, requestedPage: 1)
        XCTAssertEqual(second.pageCount, 2)
        XCTAssertEqual(second.pageEpisodes.map(\.episodeNumber), [12])
        XCTAssertEqual(PlayerEpisodePanelLayout(episodes: episodes, requestedSeason: 2, requestedPage: 0).pageEpisodes.map(\.episodeNumber), [5, 6])

        // 请求不存在的季时回退到第一季。
        XCTAssertEqual(PlayerEpisodePanelLayout(episodes: episodes, requestedSeason: 7, requestedPage: 0).panelSeason, 1)
        XCTAssertTrue(PlayerEpisodePanelLayout(episodes: [], requestedSeason: 1, requestedPage: 0).seasonNumbers.isEmpty)

        XCTAssertEqual(PlayerEpisodePanelLayout.pageIndex(forEpisodeNumber: 1), 0)
        XCTAssertEqual(PlayerEpisodePanelLayout.pageIndex(forEpisodeNumber: 10), 0)
        XCTAssertEqual(PlayerEpisodePanelLayout.pageIndex(forEpisodeNumber: 11), 1)
        XCTAssertEqual(PlayerEpisodePanelLayout.pageIndex(forEpisodeNumber: 0), 0)
    }

    func testSmartSkipMarkers() {
        let segments = [
            ContentSegment(mediaId: "m", kind: "intro", startMs: 10_000, endMs: 70_000, title: "片头"),
            ContentSegment(mediaId: "m", kind: "scene", startMs: 70_000, endMs: 600_000, title: "Opening heist"),
            ContentSegment(mediaId: "m", kind: "scene", startMs: 600_000, endMs: 900_000, title: "正片"),
            ContentSegment(mediaId: "m", kind: "credits", startMs: 2_400_000, endMs: 2_520_000, title: "End Credits"),
        ]
        let markers = PlayerSmartSkipMarker.markers(from: segments)
        XCTAssertEqual(markers.map(\.kind), ["intro", "intro", "outro"])
        XCTAssertEqual(markers.map(\.label), ["跳过片头", "跳过片头", "跳过片尾"])

        XCTAssertNil(PlayerSmartSkipMarker.active(in: markers, positionMs: 5_000))
        XCTAssertEqual(PlayerSmartSkipMarker.active(in: markers, positionMs: 10_000)?.endMs, 70_000)
        // 区间末尾 1.5s 内不再提示。
        XCTAssertNil(PlayerSmartSkipMarker.active(in: [markers[0]], positionMs: 68_600))
        XCTAssertNil(PlayerSmartSkipMarker.active(in: markers, positionMs: 700_000))
        XCTAssertEqual(PlayerSmartSkipMarker.active(in: markers, positionMs: 2_450_000)?.label, "跳过片尾")
    }

    func testEpisodeToOpenPicksMostRecentlyWatched() {
        func episode(_ number: Int) -> Episode {
            Episode(id: "e\(number)", showId: "show", seasonNumber: 1, episodeNumber: number, path: "/p\(number)")
        }
        let episodes = [episode(1), episode(2), episode(3)]
        XCTAssertNil(PlayerEpisodeSelection.episodeToOpen(episodes: [], progressByMediaId: [:]))

        let untouched = PlayerEpisodeSelection.episodeToOpen(episodes: episodes, progressByMediaId: [:])
        XCTAssertEqual(untouched?.episode.id, "e1")
        XCTAssertNil(untouched?.resumeMs)

        let older = PlaybackProgress(mediaId: "e1", positionMs: 600_000, durationMs: 2_400_000, updatedAt: Date(timeIntervalSince1970: 100))
        let newer = PlaybackProgress(mediaId: "e2", positionMs: 300_000, durationMs: 2_400_000, updatedAt: Date(timeIntervalSince1970: 200))
        let resumed = PlayerEpisodeSelection.episodeToOpen(episodes: episodes, progressByMediaId: ["e1": older, "e2": newer])
        XCTAssertEqual(resumed?.episode.id, "e2")
        XCTAssertEqual(resumed?.resumeMs, 300_000)

        // 最近看的一集已看完：仍打开它，但从头开始。
        let finished = PlaybackProgress(mediaId: "e3", positionMs: 2_400_000, durationMs: 2_400_000, updatedAt: Date(timeIntervalSince1970: 300), completed: true)
        let replay = PlayerEpisodeSelection.episodeToOpen(episodes: episodes, progressByMediaId: ["e2": newer, "e3": finished])
        XCTAssertEqual(replay?.episode.id, "e3")
        XCTAssertNil(replay?.resumeMs)
    }

    func testSubtitleFileNormalizerWritesUtf8CopyOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("filmly_subnorm_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let text = "1\n00:00:01,000 --> 00:00:03,000\n你好，世界\n"
        let source = dir.appendingPathComponent("电影.chs.srt")
        try gb18030(text).write(to: source)

        let normalizer = SubtitleFileNormalizer(directory: dir.appendingPathComponent("out"))
        let copy = try normalizer.normalizedCopy(of: source)
        XCTAssertNotEqual(copy.path, source.path)
        XCTAssertTrue(copy.lastPathComponent.hasSuffix("电影.chs.srt"), "保留原文件名以便播放器按扩展名识别格式")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), text)
        // 原文件不被改动。
        XCTAssertEqual(try Data(contentsOf: source), gb18030(text))
        XCTAssertEqual(try normalizer.normalizedCopy(of: source), copy)

        // 已经是 UTF-8（带 BOM）的文件去掉 BOM 后内容不变。
        let utf8Source = dir.appendingPathComponent("b.srt")
        try (Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)).write(to: utf8Source)
        XCTAssertEqual(try String(contentsOf: try normalizer.normalizedCopy(of: utf8Source), encoding: .utf8), text)

        normalizer.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertThrowsError(try normalizer.normalizedCopy(of: dir.appendingPathComponent("missing.srt")))
    }
}

// MARK: - 伴看问答

private struct StubCompanionLlm: LlmClient {
    let providerId = "stub"
    let modelName = "stub-model"
    let reply: @Sendable (LlmRequest) throws -> String

    func complete(_ request: LlmRequest) async throws -> LlmResponse {
        LlmResponse(text: try reply(request))
    }

    func streamComplete(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamDelta, Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func streamEvents(_ request: LlmRequest) async throws -> AsyncThrowingStream<LlmStreamEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

private final class PromptBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = ""
    var value: String {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

final class PlayerCompanionServiceTests: XCTestCase {
    private func seededStore() async throws -> IntelligenceStore {
        let store = try await IntelligenceStore.open()
        try await store.transcripts.replaceSegments(mediaId: "asset", segments: [
            TranscriptSegment(mediaId: "asset", sequence: 1, startMs: 10_000, endMs: 14_000, text: "保罗是厄崔迪家族的继承人", language: "zh"),
            TranscriptSegment(mediaId: "asset", sequence: 2, startMs: 60_000, endMs: 64_000, text: "香料只产于厄拉科斯", language: "zh"),
            TranscriptSegment(mediaId: "asset", sequence: 3, startMs: 118_000, endMs: 122_000, text: "这句话跨过了当前进度", language: "zh"),
            TranscriptSegment(mediaId: "asset", sequence: 4, startMs: 3_000_000, endMs: 3_004_000, text: "结局：保罗成为皇帝", language: "zh"),
        ])
        return store
    }

    func testOnlyUsesSubtitlesThatEndedBeforeCurrentPosition() async throws {
        let store = try await seededStore()
        let service = PlayerCompanionService(intelligenceStore: store)

        let answer = try await service.answer(assetId: "asset", question: "保罗是谁？", positionMs: 120_000)
        XCTAssertTrue(answer.text.hasPrefix("根据你已经看到的内容："))
        XCTAssertTrue(answer.text.contains("继承人"))
        XCTAssertFalse(answer.text.contains("皇帝"), "不能剧透当前进度之后的内容")
        XCTAssertFalse(answer.citations.contains { $0.text.contains("跨过") }, "还没播完的那一句也不能用")
        XCTAssertEqual(answer.citations.first?.startMs, 10_000)

        // 问题里没有任何命中词时，退回最近看过的几句。
        let fallback = try await service.answer(assetId: "asset", question: "xyz", positionMs: 120_000)
        XCTAssertEqual(fallback.citations.map(\.startMs), [10_000, 60_000])

        // 进度之前没有任何字幕。
        let early = try await service.answer(assetId: "asset", question: "保罗是谁？", positionMs: 5_000)
        XCTAssertEqual(early.text, PlayerCompanionService.emptyContextText)
        XCTAssertTrue(early.citations.isEmpty)
        let unknown = try await service.answer(assetId: "missing", question: "保罗是谁？", positionMs: 120_000)
        XCTAssertTrue(unknown.citations.isEmpty)
        await store.database.close()
    }

    func testModelGetsOnlySafeContextAndErrorsPropagate() async throws {
        let store = try await seededStore()
        let service = PlayerCompanionService(intelligenceStore: store)
        let prompt = PromptBox()

        let modelAnswer = try await service.answer(
            assetId: "asset",
            question: "香料从哪里来？",
            positionMs: 120_000,
            llmClient: StubCompanionLlm { request in
                prompt.value = request.messages.first?.text ?? ""
                return "  来自厄拉科斯。 "
            }
        )
        XCTAssertEqual(modelAnswer.text, "来自厄拉科斯。")
        XCTAssertTrue(prompt.value.contains("用户当前播放到 00:02:00"))
        XCTAssertTrue(prompt.value.contains("[00:01:00-00:01:04] 香料只产于厄拉科斯"))
        XCTAssertTrue(prompt.value.contains("用户问题：香料从哪里来？"))
        XCTAssertFalse(prompt.value.contains("皇帝"), "发给模型的上下文同样不能包含未看内容")

        // 模型返回空文本 → 摘录式回答。
        let emptyReply = try await service.answer(
            assetId: "asset", question: "香料", positionMs: 120_000, llmClient: StubCompanionLlm { _ in "   " }
        )
        XCTAssertTrue(emptyReply.text.hasPrefix("根据你已经看到的内容："))

        // 模型报错 → 原样抛出，由面板给出「前往设置 / 重试」。
        do {
            _ = try await service.answer(
                assetId: "asset",
                question: "香料",
                positionMs: 120_000,
                llmClient: StubCompanionLlm { _ in throw LlmException(kind: .auth, message: "API Key 无效") }
            )
            XCTFail("模型错误应当抛出")
        } catch let error as LlmException {
            XCTAssertEqual(error.kind, .auth)
        }

        // 进度之前没有内容时根本不调用模型。
        let untouched = try await service.answer(
            assetId: "asset", question: "香料", positionMs: 1_000,
            llmClient: StubCompanionLlm { _ in XCTFail("不应调用模型"); return "" }
        )
        XCTAssertEqual(untouched.text, PlayerCompanionService.emptyContextText)
        await store.database.close()
    }

    func testQuestionTermsAndSrtExport() throws {
        XCTAssertEqual(PlayerCompanionService.terms(from: "他是谁？ Who is Paul"), ["他是谁", "他", "是", "谁", "who", "is", "paul"])
        XCTAssertTrue(PlayerCompanionService.terms(from: " ？！ ").isEmpty)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("filmly_srt_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let segments = [
            TranscriptSegment(mediaId: "a", sequence: 2, startMs: 3_661_500, endMs: 3_663_000, text: "第二句"),
            TranscriptSegment(mediaId: "a", sequence: 1, startMs: 1_000, endMs: 2_500, text: " 第一句 "),
            TranscriptSegment(mediaId: "a", sequence: 3, startMs: 5_000, endMs: 6_000, text: "   "),
        ]
        let file = try XCTUnwrap(
            try PlayerTranscriptSubtitleExporter.writeSrt(segments: segments, assetId: "smb://nas/共享/a b.mkv", directory: dir)
        )
        XCTAssertTrue(file.lastPathComponent.hasSuffix(".ai.srt"))
        XCTAssertFalse(file.lastPathComponent.contains("/"))
        XCTAssertEqual(
            try String(contentsOf: file, encoding: .utf8),
            "1\n00:00:01,000 --> 00:00:02,500\n第一句\n\n2\n01:01:01,500 --> 01:01:03,000\n第二句\n\n"
        )
        XCTAssertNil(try PlayerTranscriptSubtitleExporter.writeSrt(segments: [], assetId: "a", directory: dir))
    }
}
