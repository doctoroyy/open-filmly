import Foundation
import Network
import XCTest
@testable import OpenFilmlyCore

private actor MultiChunkMockRangeSource: RangeSource {
    let payload: Data
    private(set) var maxSingleReadBytes: Int64 = 0
    private(set) var readCallCount: Int = 0

    init(sizeBytes: Int) {
        var data = Data(count: sizeBytes)
        data.withUnsafeMutableBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for idx in 0..<sizeBytes {
                ptr[idx] = UInt8((idx * 31 + 7) & 0xFF)
            }
        }
        self.payload = data
    }

    func length(of sourceId: String) async throws -> Int64 {
        Int64(payload.count)
    }

    func read(sourceId: String, start: Int64, end: Int64) async throws -> Data {
        readCallCount += 1
        let clampedStart = max(0, Int(start))
        let clampedEnd = min(payload.count - 1, Int(end))
        guard clampedEnd >= clampedStart else { return Data() }
        let span = Int64(clampedEnd - clampedStart + 1)
        if span > maxSingleReadBytes {
            maxSingleReadBytes = span
        }
        return payload.subdata(in: clampedStart..<(clampedEnd + 1))
    }
}

private actor SlowBlockingRangeSource: RangeSource {
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var didStart = false

    func length(of sourceId: String) async throws -> Int64 {
        1_048_576
    }

    func waitUntilReadEntered() async {
        if didStart { return }
        await withCheckedContinuation { cont in
            startedContinuation = cont
        }
    }

    func read(sourceId: String, start: Int64, end: Int64) async throws -> Data {
        didStart = true
        startedContinuation?.resume()
        startedContinuation = nil
        // 模拟远程 SMB 卡死；如果上层 stop() 取消了 Task，应当瞬间抛出 CancellationError 退出。
        try await Task.sleep(nanoseconds: 15_000_000_000)
        return Data(repeating: 0x41, count: 64)
    }
}

private actor MockSmbSessionForResolver: SmbClientSession {
    let files: [String: Data]

    init(files: [String: Data]) {
        self.files = files
    }

    func listShares() async throws -> [SmbFileEntry] {
        [SmbFileEntry(name: "wd", path: "/wd", share: "wd", isDirectory: true)]
    }

    func listDirectory(path: String) async throws -> [SmbFileEntry] {
        []
    }

    func fileSize(path: String) async throws -> Int64 {
        Int64(files[path]?.count ?? 0)
    }

    func readRange(path: String, start: Int64, end: Int64) async throws -> Data {
        guard let data = files[path] else { return Data() }
        let s = max(0, Int(start))
        let e = min(data.count - 1, Int(end))
        guard e >= s else { return Data() }
        return data.subdata(in: s..<(e + 1))
    }

    func close() async {}
}

final class SmbAndStreamingPlaybackTests: XCTestCase {
    func testSmb2CreateQueryDirectoryReadClosePackets() {
        let createDir = Smb2Header.buildCreatePacket(
            relativeBackslashPath: "电影\\测试目录",
            isDirectory: true,
            treeId: 0x0000_0007,
            sessionId: 0x0000_0000_0000_1234,
            messageId: 5
        )
        let createHeader = Smb2Header.decode(createDir)
        XCTAssertEqual(createHeader?.command, Smb2Header.cmdCreate)
        XCTAssertEqual(createHeader?.treeId, 7)
        XCTAssertEqual(createHeader?.sessionId, 0x1234)
        XCTAssertEqual(Smb2Header.readLE16(createDir, Smb2Header.size), 57)

        let query = Smb2Header.buildQueryDirectoryPacket(
            fileId: Data(repeating: 0xAA, count: 16),
            restart: true,
            treeId: 7,
            sessionId: 0x1234,
            messageId: 6
        )
        XCTAssertEqual(Smb2Header.decode(query)?.command, Smb2Header.cmdQueryDirectory)
        XCTAssertEqual(query[Smb2Header.size + 2], 37) // FileIdBothDirectoryInformation
        XCTAssertEqual(query[Smb2Header.size + 3], 1)  // SMB2_RESTART_SCANS

        // 构造两条合成 FileIdBothDirectoryInformation 响应记录，验证目录与 CJK 文件解析。
        let dirEntry = makeMockDirInfo(name: "电影", isDirectory: true, size: 0, isLast: false)
        let fileEntry = makeMockDirInfo(name: "电锯惊魂.mkv", isDirectory: false, size: 2_496_838_170, isLast: true)
        var qdResp = Smb2Header(command: Smb2Header.cmdQueryDirectory, messageId: 6, treeId: 7, sessionId: 0x1234).encode()
        let totalBuf = dirEntry + fileEntry
        Smb2Header.appendLE16(&qdResp, 9) // StructureSize
        Smb2Header.appendLE16(&qdResp, UInt16(Smb2Header.size + 8))
        Smb2Header.appendLE32(&qdResp, UInt32(totalBuf.count))
        qdResp.append(totalBuf)

        let parsed = Smb2Header.parseDirectoryEntries(from: qdResp, shareName: "wd", parentRelativePath: "")
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].path, "/wd/电影")
        XCTAssertTrue(parsed[0].isDirectory)
        XCTAssertEqual(parsed[1].name, "电锯惊魂.mkv")
        XCTAssertEqual(parsed[1].path, "/wd/电锯惊魂.mkv")
        XCTAssertEqual(parsed[1].sizeBytes, 2_496_838_170)

        let readPkt = Smb2Header.buildReadPacket(
            fileId: Data(repeating: 0xBB, count: 16),
            offset: 4096,
            length: 1_048_576,
            multiCredit: true,
            treeId: 7,
            sessionId: 0x1234,
            messageId: 7
        )
        let readHeader = Smb2Header.decode(readPkt)
        XCTAssertEqual(readHeader?.command, Smb2Header.cmdRead)
        XCTAssertEqual(readHeader?.creditCharge, 16)

        var readResp = Smb2Header(command: Smb2Header.cmdRead, messageId: 7, treeId: 7, sessionId: 0x1234).encode()
        let fakePayload = Data([0x1A, 0x45, 0xDF, 0xA3])
        Smb2Header.appendLE16(&readResp, 17)
        readResp.append(UInt8(Smb2Header.size + 16))
        readResp.append(0)
        Smb2Header.appendLE32(&readResp, UInt32(fakePayload.count))
        Smb2Header.appendLE32(&readResp, 0)
        Smb2Header.appendLE32(&readResp, 0)
        readResp.append(fakePayload)
        XCTAssertEqual(Smb2Header.parseReadPayload(from: readResp), fakePayload)

        let closePkt = Smb2Header.buildClosePacket(
            fileId: Data(repeating: 0xBB, count: 16),
            treeId: 7,
            sessionId: 0x1234,
            messageId: 8
        )
        XCTAssertEqual(Smb2Header.decode(closePkt)?.command, Smb2Header.cmdClose)
        XCTAssertEqual(Smb2Header.readLE16(closePkt, Smb2Header.size), 24)
    }

    func testSmbPathNormalizationPreservesCJK() {
        let raw = "smb://192.168.31.252/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv"
        XCTAssertEqual(
            SmbService.normalizePlayPath(raw),
            "/wd/电影/Saw I-VII/Saw.1080p.BluRay.x265-n0m1.mkv"
        )
        let split = SmbService.splitShareAndSubpath("/wd/电影/电锯惊魂.mkv", defaultShare: "wd")
        XCTAssertEqual(split.share, "wd")
        XCTAssertEqual(split.subpath, "电影/电锯惊魂.mkv")

        let encoded = "smb://192.168.31.252/wd/%E7%94%B5%E5%BD%B1/%E6%B5%8B%E8%AF%95.mkv"
        XCTAssertEqual(SmbService.normalizePlayPath(encoded), "/wd/电影/测试.mkv")
    }

    func testMediaSourceMetadataAndEpisodeInheritance() {
        let showJson = #"{"source":{"kind":"smb","host":"192.168.31.252","path":"/wd/电视剧/风骚律师/S01/E01.mkv","share":"wd","username":"xiaoyu"}}"#
        let show = Media(
            id: "show_1",
            title: "风骚律师",
            type: .tv,
            path: "tv:tmdb:60059",
            detailsJson: showJson
        )
        let smbSource = MediaSourceMetadata.smbSourceFor(show)
        XCTAssertEqual(smbSource?.host, "192.168.31.252")
        XCTAssertEqual(smbSource?.share, "wd")

        let ep = Episode(
            id: "ep_1",
            showId: "show_1",
            seasonNumber: 1,
            episodeNumber: 2,
            title: "第2集",
            path: "smb://192.168.31.252/wd/电视剧/风骚律师/S01/E02.mkv"
        )
        let playable = MediaSourceMetadata.episodePlayableMedia(episode: ep, show: show)
        let epSmb = MediaSourceMetadata.smbSourceFor(playable)
        XCTAssertEqual(epSmb?.host, "192.168.31.252")
        XCTAssertEqual(epSmb?.share, "wd")
        XCTAssertEqual(epSmb?.path, "/wd/电视剧/风骚律师/S01/E02.mkv")
        XCTAssertEqual(playable.path, "smb://192.168.31.252/wd/电视剧/风骚律师/S01/E02.mkv")
    }

    func testStreamingRangeProxyReusesChunksForOverlappingRange() async throws {
        let totalSize = 1_310_720 // 1.25 MiB
        let source = MultiChunkMockRangeSource(sizeBytes: totalSize)
        let proxy = LocalHttpRangeProxyServer(source: source)
        try await proxy.start()
        defer { Task { await proxy.stop() } }

        guard let streamUrlString = await proxy.urlFor(sourceId: "/wd/电影/big.mkv", displayName: "big.mkv"),
              let url = URL(string: streamUrlString) else {
            XCTFail("代理地址生成失败")
            return
        }

        // 1) 完整下载需要一个 1 MiB 分块和一个尾块。
        let (fullData, fullResp) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((fullResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(fullData, source.payload)

        let initialCalls = await source.readCallCount
        XCTAssertEqual(initialCalls, 2)

        // 2) 跨越 1 MiB 边界的 206 请求应完整命中这两个缓存块。
        var rangeReq = URLRequest(url: url)
        rangeReq.setValue("bytes=500000-1150000", forHTTPHeaderField: "Range")
        let (rangeData, rangeResp) = try await URLSession.shared.data(for: rangeReq)
        let httpRange = try XCTUnwrap(rangeResp as? HTTPURLResponse)
        XCTAssertEqual(httpRange.statusCode, 206)
        XCTAssertEqual(httpRange.value(forHTTPHeaderField: "Content-Range"), "bytes 500000-1150000/\(totalSize)")
        XCTAssertEqual(rangeData, source.payload.subdata(in: 500_000..<1_150_001))

        let maxRead = await source.maxSingleReadBytes
        XCTAssertLessThanOrEqual(maxRead, LocalHttpRangeProxyServer.streamChunkSize)
        let calls = await source.readCallCount
        XCTAssertEqual(calls, initialCalls)
    }

    func testProxyStopCancelsActiveSlowStreamingConnectionImmediately() async throws {
        let slowSource = SlowBlockingRangeSource()
        let proxy = LocalHttpRangeProxyServer(source: slowSource)
        try await proxy.start()

        guard let urlString = await proxy.urlFor(sourceId: "/slow/stream.mkv", displayName: "stream.mkv"),
              let url = URL(string: urlString) else {
            XCTFail("代理地址生成失败")
            return
        }

        let fetchTask = Task {
            try await URLSession.shared.data(from: url)
        }

        await slowSource.waitUntilReadEntered()

        let stopBegan = Date()
        await proxy.stop()
        let stopElapsed = Date().timeIntervalSince(stopBegan)
        XCTAssertLessThan(stopElapsed, 1.0, "proxy.stop() 不应被慢速在途连接阻塞")

        let outcome = await Task {
            do {
                _ = try await fetchTask.value
                return true
            } catch {
                return false
            }
        }.value
        XCTAssertFalse(outcome, "stop() 后在途慢连接应当被主动中断而不是一直挂死")
    }

    func testResolverLazyConnectsSmbWhenConfigProviderPresent() async throws {
        let smbPath = "/wd/电影/测试中文.mkv"
        let mockSession = MockSmbSessionForResolver(files: [smbPath: Data([0x1A, 0x45, 0xDF, 0xA3])])
        let smbService = SmbService { _ in mockSession }
        let proxy = LocalHttpRangeProxyServer(source: smbService)
        try await proxy.start()
        defer { Task { await proxy.stop() } }

        let resolver = PlaybackSourceResolver(
            smbService: smbService,
            proxyServer: proxy,
            smbConfigProvider: {
                SmbConfig(host: "192.168.31.252", username: "xiaoyu", password: "pw", share: "wd")
            }
        )

        let media = Media(
            id: "m_smb_1",
            title: "测试中文",
            type: .movie,
            path: "smb://192.168.31.252\(smbPath)",
            detailsJson: #"{"source":{"kind":"smb","host":"192.168.31.252","path":"/wd/电影/测试中文.mkv","share":"wd"}}"#
        )

        let resolved = try await resolver.resolve(media: media, episode: nil)
        let connected = await smbService.isConnected
        XCTAssertTrue(connected)
        XCTAssertEqual(resolved.sourceKind, ResourceSourceType.smb)
        XCTAssertTrue(resolved.uri.hasPrefix("http://127.0.0.1:"))
    }

    /// 真实局域网 NAS 冒烟测试：凭据只从环境变量读取，缺省时跳过（仓库内不保存任何密码）。
    ///
    /// - `FILMLY_LIVE_SMB_HOST` / `FILMLY_LIVE_SMB_PORT` / `FILMLY_LIVE_SMB_USER` / `FILMLY_LIVE_SMB_PASS`
    /// - `FILMLY_LIVE_SMB_FILE`：形如 `/share/dir/file.mkv` 的共享内绝对路径（需为 MKV）
    func testLiveLanSmb2ReadMkvHeaderAndProxyStream() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["FILMLY_LIVE_SMB_HOST"], !host.isEmpty,
              let password = env["FILMLY_LIVE_SMB_PASS"],
              let targetPath = env["FILMLY_LIVE_SMB_FILE"], !targetPath.isEmpty else {
            throw XCTSkip("未设置 FILMLY_LIVE_SMB_HOST / FILMLY_LIVE_SMB_PASS / FILMLY_LIVE_SMB_FILE，跳过真实 NAS 冒烟测试")
        }
        let port = UInt16(env["FILMLY_LIVE_SMB_PORT"] ?? "") ?? 445
        let username = env["FILMLY_LIVE_SMB_USER"] ?? "guest"
        let share = targetPath.split(separator: "/").first.map(String.init) ?? ""

        let reachable = await canConnectTcp(host: host, port: port, timeoutSec: 2.0)
        try XCTSkipIf(!reachable, "LAN SMB \(host):\(port) 当前不可达，跳过真机网络冒烟测试")

        let smbService = SmbService()
        try await smbService.connect(
            SmbConfig(host: host, port: port, username: username, password: password, share: share)
        )
        defer { Task { await smbService.disconnect() } }

        let parentDir = (targetPath as NSString).deletingLastPathComponent
        let entries = try await smbService.listDirectory(path: parentDir)
        XCTAssertFalse(entries.isEmpty, "应能列出 \(parentDir) 目录")

        let size = try await smbService.length(of: targetPath)
        XCTAssertGreaterThan(size, 1_000_000)

        let headerBytes = try await smbService.read(sourceId: targetPath, start: 0, end: 15)
        XCTAssertEqual(Array(headerBytes.prefix(4)), [0x1A, 0x45, 0xDF, 0xA3], "MKV 文件应返回 EBML 魔数头")

        let proxy = LocalHttpRangeProxyServer(source: smbService)
        try await proxy.start()
        defer { Task { await proxy.stop() } }

        let rawStreamUrl = await proxy.urlFor(sourceId: targetPath, displayName: (targetPath as NSString).lastPathComponent)
        let streamUrl = try XCTUnwrap(rawStreamUrl)
        var req = URLRequest(url: try XCTUnwrap(URL(string: streamUrl)))
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let (proxiedData, resp) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(proxiedData.count, 65_536)
        XCTAssertEqual(Array(proxiedData.prefix(4)), [0x1A, 0x45, 0xDF, 0xA3])
    }

    private func makeMockDirInfo(name: String, isDirectory: Bool, size: Int64, isLast: Bool) -> Data {
        let nameBytes = name.data(using: .utf16LittleEndian) ?? Data()
        let rawSize = 104 + nameBytes.count
        let paddedSize = (rawSize + 7) & ~7
        var buf = Data(repeating: 0, count: paddedSize)
        if !isLast {
            var leNext = UInt32(paddedSize).littleEndian
            withUnsafeBytes(of: &leNext) { buf.replaceSubrange(0..<4, with: $0) }
        }
        var leEOF = UInt64(bitPattern: size).littleEndian
        withUnsafeBytes(of: &leEOF) { buf.replaceSubrange(40..<48, with: $0) }
        var leAttr = UInt32(isDirectory ? 0x10 : 0x80).littleEndian
        withUnsafeBytes(of: &leAttr) { buf.replaceSubrange(56..<60, with: $0) }
        var leNameLen = UInt32(nameBytes.count).littleEndian
        withUnsafeBytes(of: &leNameLen) { buf.replaceSubrange(60..<64, with: $0) }
        buf.replaceSubrange(104..<(104 + nameBytes.count), with: nameBytes)
        return buf
    }

    private func canConnectTcp(host: String, port: UInt16, timeoutSec: TimeInterval) async -> Bool {
        await withCheckedContinuation { continuation in
            let conn = NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port)!,
                using: .tcp
            )
            let gate = TcpProbeGate(conn: conn, continuation: continuation)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: gate.complete(true)
                case .failed, .cancelled: gate.complete(false)
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSec) {
                gate.complete(false)
            }
        }
    }
}

private final class TcpProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let conn: NWConnection
    private let continuation: CheckedContinuation<Bool, Never>

    init(conn: NWConnection, continuation: CheckedContinuation<Bool, Never>) {
        self.conn = conn
        self.continuation = continuation
    }

    func complete(_ ok: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        conn.cancel()
        continuation.resume(returning: ok)
    }
}
