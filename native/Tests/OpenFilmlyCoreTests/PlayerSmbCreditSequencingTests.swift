import Foundation
import Network
import XCTest
@testable import OpenFilmlyCore

/// 环回上的最小 SMB 2.1 服务端，按 Samba 的规则校验 MessageId 序列窗口与 CreditCharge：
/// 一旦客户端用了已占用 / 未授予的 MessageId，或大块读取的 CreditCharge 不足，就像 Samba 一样直接断开 TCP。
///
/// 用来回归「多 credit 读取后 MessageId 只前进 1」的问题——那个问题会让每读 512KB 就整套重连一次，
/// SMB 流式播放基本不可用，而单次 64KB 的读取测试完全测不出来。
private final class StrictSmb2Server: @unchecked Sendable {
    private let lock = NSLock()
    private let payload: Data
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "strict-smb2-server")

    private var _connectionCount = 0
    private var _violations: [String] = []
    private var _maxReadLength = 0

    var connectionCount: Int { lock.withLock { _connectionCount } }
    var violations: [String] { lock.withLock { _violations } }
    var maxReadLength: Int { lock.withLock { _maxReadLength } }

    init(payload: Data) {
        self.payload = payload
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        let nwListener = try NWListener(using: params, on: .any)
        listener = nwListener
        nwListener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let gate = OnceGate(continuation)
            nwListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = nwListener.port?.rawValue { gate.resume(returning: port) }
                case .failed(let error):
                    gate.resume(throwing: error)
                default:
                    break
                }
            }
            nwListener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: 连接处理

    /// 只在服务端的串行队列上访问。
    private final class ConnectionState: @unchecked Sendable {
        /// 已授予的 MessageId 上界（不含）。客户端起始只有 1 个 credit。
        var grantedUpperBound: UInt64 = 1
        var usedIds = Set<UInt64>()
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { _connectionCount += 1 }
        connection.start(queue: queue)
        readFrame(connection, state: ConnectionState())
    }

    private func readFrame(_ connection: NWConnection, state: ConnectionState) {
        receiveExact(connection, count: 4) { [weak self] header in
            guard let self, let header, let length = Smb2Header.netBiosLength(header), length > 0 else {
                connection.cancel()
                return
            }
            self.receiveExact(connection, count: length) { frame in
                guard let frame else {
                    connection.cancel()
                    return
                }
                guard let response = self.handle(frame, state: state) else {
                    // 协议违规：与 Samba 一致，直接断开。
                    connection.cancel()
                    return
                }
                connection.send(content: Smb2Header.wrapNetBios(response), completion: .contentProcessed { _ in
                    self.readFrame(connection, state: state)
                })
            }
        }
    }

    private func receiveExact(_ connection: NWConnection, count: Int, completion: @escaping @Sendable (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            guard error == nil, let data, data.count == count else {
                completion(nil)
                return
            }
            completion(data)
        }
    }

    private func violation(_ text: String) {
        lock.withLock { _violations.append(text) }
    }

    private func handle(_ frame: Data, state: ConnectionState) -> Data? {
        guard let header = Smb2Header.decode(frame) else { return nil }
        let charge = UInt64(max(1, header.creditCharge))

        // 序列窗口校验：占用 [MessageId, MessageId + charge)，每个 id 都必须已授予且未被用过。
        for id in header.messageId..<(header.messageId + charge) {
            if id >= state.grantedUpperBound {
                violation("MessageId \(id) 超出已授予额度 \(state.grantedUpperBound)（cmd=\(header.command)）")
                return nil
            }
            if !state.usedIds.insert(id).inserted {
                violation("MessageId \(id) 被重复使用（cmd=\(header.command)）")
                return nil
            }
        }
        // 按请求量授予 credit。
        let granted = UInt16(max(1, header.credits))
        state.grantedUpperBound += UInt64(granted)

        func responseHeader(status: UInt32 = 0, treeId: UInt32 = 0) -> Data {
            Smb2Header(
                command: header.command,
                creditCharge: header.creditCharge,
                credits: granted,
                flags: 0x0000_0001,
                messageId: header.messageId,
                treeId: treeId,
                sessionId: 0x0000_0000_0000_4242,
                status: status
            ).encode()
        }

        switch header.command {
        case Smb2Header.cmdNegotiate:
            var out = responseHeader()
            Smb2Header.appendLE16(&out, 65)
            Smb2Header.appendLE16(&out, 1)
            Smb2Header.appendLE16(&out, 0x0210) // SMB 2.1 → 允许多 credit
            Smb2Header.appendLE16(&out, 0)
            out.append(Data(repeating: 0x11, count: 16))
            Smb2Header.appendLE32(&out, 0x0000_0004) // LARGE_MTU
            Smb2Header.appendLE32(&out, 8_388_608)
            Smb2Header.appendLE32(&out, 8_388_608)   // MaxReadSize
            Smb2Header.appendLE32(&out, 8_388_608)
            Smb2Header.appendLE64(&out, 0)
            Smb2Header.appendLE64(&out, 0)
            Smb2Header.appendLE16(&out, 0)
            Smb2Header.appendLE16(&out, 0)
            Smb2Header.appendLE32(&out, 0)
            return out

        case Smb2Header.cmdSessionSetup:
            var out = responseHeader()
            Smb2Header.appendLE16(&out, 9)
            Smb2Header.appendLE16(&out, 0)
            Smb2Header.appendLE16(&out, 0)
            Smb2Header.appendLE16(&out, 0)
            return out

        case Smb2Header.cmdTreeConnect:
            var out = responseHeader(treeId: 7)
            Smb2Header.appendLE16(&out, 16)
            Smb2Header.appendLE16(&out, 1)
            Smb2Header.appendLE32(&out, 0)
            Smb2Header.appendLE32(&out, 0)
            Smb2Header.appendLE32(&out, 0x001F_01FF)
            return out

        case Smb2Header.cmdCreate:
            var out = responseHeader(treeId: 7)
            Smb2Header.appendLE16(&out, 89)
            out.append(contentsOf: [0, 0])
            Smb2Header.appendLE32(&out, 1)
            for _ in 0..<4 { Smb2Header.appendLE64(&out, 0) }         // 四个时间戳
            Smb2Header.appendLE64(&out, UInt64(payload.count))         // AllocationSize
            Smb2Header.appendLE64(&out, UInt64(payload.count))         // EndOfFile
            Smb2Header.appendLE32(&out, 0x80)
            Smb2Header.appendLE32(&out, 0)
            out.append(Data(repeating: 0xAB, count: 16))               // FileId
            Smb2Header.appendLE32(&out, 0)
            Smb2Header.appendLE32(&out, 0)
            return out

        case Smb2Header.cmdRead:
            let length = Int(Smb2Header.readLE32(frame, Smb2Header.size + 4))
            let offset = Int(Smb2Header.readLE64(frame, Smb2Header.size + 8))
            lock.withLock { _maxReadLength = max(_maxReadLength, length) }
            let neededCharge = UInt64(max(1, (length + 65_535) / 65_536))
            if charge < neededCharge {
                violation("READ \(length) 字节需要 CreditCharge \(neededCharge)，实际 \(charge)")
                return nil
            }
            guard offset < payload.count else {
                return responseHeader(status: 0xC000_0011, treeId: 7) + Data(repeating: 0, count: 9)
            }
            let end = min(payload.count, offset + length)
            let slice = payload.subdata(in: offset..<end)
            var out = responseHeader(treeId: 7)
            Smb2Header.appendLE16(&out, 17)
            out.append(UInt8(Smb2Header.size + 16))
            out.append(0)
            Smb2Header.appendLE32(&out, UInt32(slice.count))
            Smb2Header.appendLE32(&out, 0)
            Smb2Header.appendLE32(&out, 0)
            out.append(slice)
            return out

        case Smb2Header.cmdClose:
            var out = responseHeader(treeId: 7)
            Smb2Header.appendLE16(&out, 60)
            out.append(Data(repeating: 0, count: 58))
            return out

        default:
            return responseHeader(status: 0xC000_00BB, treeId: 7) + Data(repeating: 0, count: 9)
        }
    }
}

final class PlayerSmbCreditSequencingTests: XCTestCase {
    private func makePayload(_ size: Int) -> Data {
        var data = Data(count: size)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for index in 0..<size {
                base[index] = UInt8((index &* 131 &+ 17) & 0xFF)
            }
        }
        return data
    }

    /// 连续多块大读取（播放器顺序拉流的真实形态）必须全程复用同一条 TCP 连接。
    func testMultiCreditReadsAdvanceMessageIdAndKeepOneConnection() async throws {
        let payload = makePayload(3 * 1024 * 1024 + 12_345)
        let server = StrictSmb2Server(payload: payload)
        let port = try await server.start()
        defer { server.stop() }

        let smb = SmbService()
        try await smb.connect(SmbConfig(host: "127.0.0.1", port: port, username: "guest"))
        let path = "/share/movie.mkv"

        let size = try await smb.length(of: path)
        XCTAssertEqual(size, Int64(payload.count))

        // 一次调用内跨越多个 512KB 读取。
        let big = try await smb.read(sourceId: path, start: 100_000, end: 100_000 + 2_000_000 - 1)
        XCTAssertEqual(big, payload.subdata(in: 100_000..<2_100_000))

        // 再模拟代理按 512KB 分块的顺序拉流 + 末尾的索引读取。
        var cursor: Int64 = 0
        var assembled = Data()
        while cursor < size {
            let end = min(size - 1, cursor + 524_288 - 1)
            let chunk = try await smb.read(sourceId: path, start: cursor, end: end)
            XCTAssertFalse(chunk.isEmpty)
            assembled.append(chunk)
            cursor += Int64(chunk.count)
        }
        XCTAssertEqual(assembled, payload)
        let tail = try await smb.read(sourceId: path, start: size - 4096, end: size - 1)
        XCTAssertEqual(tail, payload.suffix(4096))

        XCTAssertEqual(server.violations, [], "服务端不应检测到任何序列 / credit 违规")
        XCTAssertEqual(server.connectionCount, 1, "不应因为协议违规而反复重连")
        XCTAssertGreaterThan(server.maxReadLength, 65_536, "SMB 2.1 下应当使用多 credit 大块读取")
        await smb.disconnect()
    }

    /// 经本地 Range 代理并发取流（探测索引与顺序读同时发生）时同样不能触发重连。
    func testProxyStreamingOverStrictServer() async throws {
        let payload = makePayload(2 * 1024 * 1024 + 777)
        let server = StrictSmb2Server(payload: payload)
        let port = try await server.start()
        defer { server.stop() }

        let smb = SmbService()
        try await smb.connect(SmbConfig(host: "127.0.0.1", port: port, username: "guest"))
        let proxy = LocalHttpRangeProxyServer(source: smb)
        try await proxy.start()
        defer { Task { await proxy.stop() } }

        let raw = await proxy.urlFor(sourceId: "/share/movie.mkv", displayName: "movie.mkv")
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(raw)))

        var tailRequest = URLRequest(url: url)
        tailRequest.setValue("bytes=-65536", forHTTPHeaderField: "Range")
        var midRequest = URLRequest(url: url)
        midRequest.setValue("bytes=600000-1500000", forHTTPHeaderField: "Range")

        async let full = URLSession.shared.data(from: url)
        async let tail = URLSession.shared.data(for: tailRequest)
        async let mid = URLSession.shared.data(for: midRequest)
        let (fullResult, tailResult, midResult) = try await (full, tail, mid)

        XCTAssertEqual(fullResult.0, payload)
        XCTAssertEqual(tailResult.0, payload.suffix(65_536))
        XCTAssertEqual(midResult.0, payload.subdata(in: 600_000..<1_500_001))
        XCTAssertEqual(server.violations, [])
        XCTAssertEqual(server.connectionCount, 1)
        await smb.disconnect()
    }
}
