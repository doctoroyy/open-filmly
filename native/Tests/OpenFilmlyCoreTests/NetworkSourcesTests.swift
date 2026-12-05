import Foundation
import XCTest
@testable import OpenFilmlyCore

private actor MockSmbSession: SmbClientSession {
    private let files: [String: Data]

    init(files: [String: Data]) {
        self.files = files
    }

    func close() async {}

    func listShares() async throws -> [SmbFileEntry] {
        [SmbFileEntry(name: "Movies", path: "/Movies", share: "Movies", isDirectory: true)]
    }

    func listDirectory(path: String) async throws -> [SmbFileEntry] {
        files.keys.sorted().map {
            SmbFileEntry(name: URL(fileURLWithPath: $0).lastPathComponent, path: $0, share: "Movies", isDirectory: false, sizeBytes: Int64(files[$0]?.count ?? 0))
        }
    }

    func fileSize(path: String) async throws -> Int64 {
        guard let data = files[path] else { throw SmbServiceError.fileNotFound(path) }
        return Int64(data.count)
    }

    func readRange(path: String, start: Int64, end: Int64) async throws -> Data {
        guard let data = files[path] else { throw SmbServiceError.fileNotFound(path) }
        guard start >= 0, start <= end, Int(end) < data.count else { return Data() }
        return Data(data[Int(start)...Int(end)])
    }
}

final class NetworkSourcesTests: XCTestCase {
    func testWebDavPropfindAndRangeReads() async throws {
        let propfindXml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/dav/Movies/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/Interstellar.mkv</D:href>
            <D:propstat><D:prop>
              <D:displayname>Interstellar.mkv</D:displayname>
              <D:getcontentlength>1024</D:getcontentlength>
              <D:getcontenttype>video/x-matroska</D:getcontenttype>
            </D:prop></D:propstat>
          </D:response>
        </D:multistatus>
        """

        let transport = MockHTTPTransport { req in
            let method = req.httpMethod ?? "GET"
            XCTAssertTrue(req.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
            if method == "PROPFIND" {
                return HTTPResponseData(statusCode: 207, body: Data(propfindXml.utf8))
            }
            if method == "HEAD" {
                return HTTPResponseData(statusCode: 200, headers: ["Content-Length": "10"])
            }
            if method == "GET", req.value(forHTTPHeaderField: "Range") == "bytes=2-5" {
                return HTTPResponseData(statusCode: 206, body: Data("2345".utf8))
            }
            return HTTPResponseData(statusCode: 404)
        }

        let dav = WebDavService(
            config: WebDavConfig(baseUrl: "https://nas.local/dav/", username: "xiaoyu", password: "secret"),
            transport: transport
        )
        let entries = try await dav.listDirectory(path: "/Movies/")
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.name, "Interstellar.mkv")
        XCTAssertEqual(entries.first?.sizeBytes, 1024)

        let total = try await dav.length(of: "/Movies/Interstellar.mkv")
        let chunk = try await dav.read(sourceId: "/Movies/Interstellar.mkv", start: 2, end: 5)
        XCTAssertEqual(total, 10)
        XCTAssertEqual(String(data: chunk, encoding: .utf8), "2345")
    }

    func testEmbyAuthFoldersItemsAndStreamUrls() async throws {
        let transport = MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("/Users/AuthenticateByName") {
                return HTTPResponseData(statusCode: 200, body: Data("""
                {"AccessToken":"tok-abc","User":{"Id":"usr-1"},"SessionInfo":{"ServerId":"emby-srv"}}
                """.utf8))
            }
            if url.contains("/Users/usr-1/Views") {
                return HTTPResponseData(statusCode: 200, body: Data("""
                {"Items":[{"Id":"lib-1","Name":"电影库","CollectionType":"movies"}]}
                """.utf8))
            }
            if url.contains("/Users/usr-1/Items") {
                return HTTPResponseData(statusCode: 200, body: Data("""
                {"Items":[{"Id":"item-9","Name":"奥本海默","Type":"Movie","ProductionYear":2023,"Genres":["历史"]}]}
                """.utf8))
            }
            return HTTPResponseData(statusCode: 404)
        }

        let emby = EmbyService(transport: transport)
        let session = try await emby.authenticate(EmbyConfig(baseUrl: "http://192.168.1.50:8096/", username: "demo"))
        XCTAssertEqual(session.accessToken, "tok-abc")

        let folders = try await emby.fetchLibraryFolders(session: session)
        XCTAssertEqual(folders.first?.name, "电影库")

        let items = try await emby.fetchItems(session: session, parentId: "lib-1")
        XCTAssertEqual(items.first?.id, "item-9")
        XCTAssertEqual(
            emby.streamUrl(session: session, itemId: "item-9"),
            "http://192.168.1.50:8096/Videos/item-9/stream?static=true&MediaSourceId=item-9&api_key=tok-abc"
        )
    }

    func testMd4Rfc1320VectorsNtlmV2AndSmb2Codec() async throws {
        // RFC 1320 官方标准测试向量
        XCTAssertEqual(InsecureMD4.hex(data: Data()), "31d6cfe0d16ae931b73c59d7e0c089c0")
        XCTAssertEqual(InsecureMD4.hex(data: Data("abc".utf8)), "a448017aaf21d8525fc10ae87aa6729d")
        XCTAssertEqual(InsecureMD4.hex(data: Data("message digest".utf8)), "d9130a8164549fe818874806e1c7014b")

        let type1 = NtlmV2Codec.buildNegotiateMessage()
        XCTAssertTrue(type1.starts(with: Data("NTLMSSP\0".utf8)))

        let challenge = NtlmV2Codec.ChallengeMessage(
            serverChallenge: Data([1, 2, 3, 4, 5, 6, 7, 8]),
            targetName: "WORKGROUP",
            targetInfo: Data([0, 0, 0, 0])
        )
        let type3 = NtlmV2Codec.buildAuthenticateMessage(
            username: "xiaoyu",
            domain: "WORKGROUP",
            password: "pass",
            challenge: challenge
        )
        XCTAssertTrue(type3.starts(with: Data("NTLMSSP\0".utf8)))
        XCTAssertGreaterThan(type3.count, 72)

        // SMB2 头及 NetBIOS 打包解码校验
        let negotiate = Smb2Header.buildNegotiatePacket(messageId: 7)
        let wrapped = Smb2Header.wrapNetBios(negotiate)
        XCTAssertEqual(Smb2Header.netBiosLength(Data(wrapped.prefix(4))), negotiate.count)
        let decodedHeader = Smb2Header.decode(negotiate)
        XCTAssertEqual(decodedHeader?.command, 0x0000)
        XCTAssertEqual(decodedHeader?.messageId, 7)

        // Mock SMB 会话 RangeSource 测试
        let smb = SmbService { _ in
            MockSmbSession(files: ["/Movies/sample.mkv": Data("0123456789ABCDEF".utf8)])
        }
        try await smb.connect(SmbConfig(host: "nas.local"))
        let isConnected = await smb.isConnected
        XCTAssertTrue(isConnected)
        let size = try await smb.length(of: "/Movies/sample.mkv")
        let part = try await smb.read(sourceId: "/Movies/sample.mkv", start: 4, end: 7)
        XCTAssertEqual(size, 16)
        XCTAssertEqual(String(data: part, encoding: .utf8), "4567")
    }

    func testLocalHttpRangeProxyServerHead200PartialSuffix416AndSubtitles() async throws {
        let payload = Data("0123456789ABCDEFGHIJ".utf8) // 20 bytes
        let source = InMemoryRangeSource(entries: ["/movies/demo.mkv": payload])
        let proxy = LocalHttpRangeProxyServer(source: source)
        try await proxy.start()
        let isRunning = await proxy.isRunning
        XCTAssertTrue(isRunning)

        let urlStr = await proxy.urlFor(sourceId: "/movies/demo.mkv", displayName: "demo.mkv")
        let url = try XCTUnwrap(urlStr.flatMap(URL.init(string:)))

        // 1. HEAD 请求
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        let (headData, headResp) = try await URLSession.shared.data(for: headReq)
        let httpHead = try XCTUnwrap(headResp as? HTTPURLResponse)
        XCTAssertEqual(httpHead.statusCode, 200)
        XCTAssertEqual(httpHead.value(forHTTPHeaderField: "Accept-Ranges"), "bytes")
        XCTAssertEqual(httpHead.value(forHTTPHeaderField: "Content-Length"), "20")
        XCTAssertTrue(headData.isEmpty)

        // 2. 全量 200 OK（不强制截断）
        let (fullData, fullResp) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((fullResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fullData, payload)

        // 3. 指定范围 206 Partial Content
        var rangeReq = URLRequest(url: url)
        rangeReq.setValue("bytes=10-14", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await URLSession.shared.data(for: rangeReq)
        let httpRange = try XCTUnwrap(rangeResp as? HTTPURLResponse)
        XCTAssertEqual(httpRange.statusCode, 206)
        XCTAssertEqual(httpRange.value(forHTTPHeaderField: "Content-Range"), "bytes 10-14/20")
        XCTAssertEqual(String(data: rangeData, encoding: .utf8), "ABCDE")

        // 4. 后缀范围 bytes=-4
        var suffixReq = URLRequest(url: url)
        suffixReq.setValue("bytes=-4", forHTTPHeaderField: "Range")
        let (suffixData, suffixResp) = try await URLSession.shared.data(for: suffixReq)
        XCTAssertEqual((suffixResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(String(data: suffixData, encoding: .utf8), "GHIJ")

        // 5. 越界范围 416 Range Not Satisfiable
        var invalidReq = URLRequest(url: url)
        invalidReq.setValue("bytes=99-120", forHTTPHeaderField: "Range")
        let (_, invalidResp) = try await URLSession.shared.data(for: invalidReq)
        let http416 = try XCTUnwrap(invalidResp as? HTTPURLResponse)
        XCTAssertEqual(http416.statusCode, 416)
        XCTAssertEqual(http416.value(forHTTPHeaderField: "Content-Range"), "bytes */20")

        // 6. 内存 UTF-8 字幕映射
        let subText = "1\n00:00:01,000 --> 00:00:02,000\n中文字幕测试\n"
        let subUrlStr = await proxy.urlForBytes(Data(subText.utf8), displayName: "demo.chs.srt")
        let subUrl = try XCTUnwrap(subUrlStr.flatMap(URL.init(string:)))
        let (subData, subResp) = try await URLSession.shared.data(from: subUrl)
        XCTAssertEqual((subResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(data: subData, encoding: .utf8), subText)

        await proxy.stop()
    }

    func testOpenListAuthModesReauthImportAndPlaybackResolution() async throws {
        final class RecorderBox: @unchecked Sendable {
            private let lock = NSLock()
            var loginCalls = 0
            var capturedAuthHeaders: [String] = []
            func recordAuth(_ auth: String?) {
                guard let auth else { return }
                lock.lock()
                capturedAuthHeaders.append(auth)
                lock.unlock()
            }
            func nextLoginCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                loginCalls += 1
                return loginCalls
            }
            func getLoginCalls() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return loginCalls
            }
            func containsAuth(_ val: String) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return capturedAuthHeaders.contains(val)
            }
        }
        let box = RecorderBox()
        let firstVal = "sess-v1"
        let secondVal = "sess-v2"
        let directVal = "direct-hdr-val"

        let transport = MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            box.recordAuth(req.value(forHTTPHeaderField: "Authorization"))
            if url.hasSuffix("/api/auth/login") {
                let count = box.nextLoginCount()
                let val = count == 1 ? firstVal : secondVal
                return HTTPResponseData(statusCode: 200, body: Data("{\"code\":200,\"data\":{\"token\":\"\(val)\"}}".utf8))
            }
            if url.hasSuffix("/api/fs/list") {
                if req.value(forHTTPHeaderField: "Authorization") == firstVal {
                    return HTTPResponseData(statusCode: 200, body: Data("{\"code\":401,\"message\":\"expired\"}".utf8))
                }
                return HTTPResponseData(statusCode: 200, body: Data("""
                {
                  "code": 200,
                  "data": {
                    "content": [
                      {"name": "SciFi", "is_dir": true, "size": 0},
                      {"name": "Dune.Part.Two.2024.2160p.mkv", "is_dir": false, "size": 2048000, "sign": "s1"},
                      {"name": "Dune.Part.Two.2024.2160p.zh.srt", "is_dir": false, "size": 1024, "sign": "s2"}
                    ]
                  }
                }
                """.utf8))
            }
            if url.hasSuffix("/api/fs/get") {
                return HTTPResponseData(statusCode: 200, body: Data("""
                {
                  "code": 200,
                  "data": {
                    "name": "Dune.Part.Two.2024.2160p.mkv",
                    "raw_url": "https://cdn.example.invalid/dune.mkv?sign=live123",
                    "sign": "live123",
                    "size": 2048000,
                    "header": {
                      "Referer": ["https://www.aliyundrive.com/"],
                      "User-Agent": "OpenListPlayer/1.0"
                    }
                  }
                }
                """.utf8))
            }
            return HTTPResponseData(statusCode: 404)
        }

        let openList = OpenListService(
            config: OpenListConfig(baseUrl: "http://openlist.local:5244", username: "admin", password: "pw"),
            transport: transport
        )
        let entries = try await openList.listDir("/")
        XCTAssertEqual(box.getLoginCalls(), 2)
        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[0].path, "/SciFi/")

        let fileInfo = try await openList.getFileInfo("/Dune.Part.Two.2024.2160p.mkv")
        XCTAssertEqual(fileInfo.rawUrl, "https://cdn.example.invalid/dune.mkv?sign=live123")
        XCTAssertEqual(fileInfo.headers["Referer"], "https://www.aliyundrive.com/")
        XCTAssertEqual(fileInfo.headers["User-Agent"], "OpenListPlayer/1.0")

        let loginCountBefore = box.getLoginCalls()
        let staticService = OpenListService(
            config: OpenListConfig(baseUrl: "http://openlist.local:5244", username: "", password: directVal),
            transport: transport
        )
        _ = try await staticService.listDir("/")
        XCTAssertEqual(box.getLoginCalls(), loginCountBefore)
        XCTAssertTrue(box.containsAuth(directVal))
    }
}
