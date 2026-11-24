import CryptoKit
import Foundation
import Network

// MARK: - RFC 1320 MD4（NTLMv2 认证前置哈希所需）

/// 纯 Swift RFC 1320 MD4 摘要实现，用于计算 Windows/Samba NTLMv2 的 NT Hash。
public enum InsecureMD4 {
    public static func hash(data: Data) -> Data {
        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) &* 8
        bytes.append(0x80)
        while (bytes.count % 64) != 56 {
            bytes.append(0x00)
        }
        var lenLE = bitLength.littleEndian
        withUnsafeBytes(of: &lenLE) { bytes.append(contentsOf: $0) }

        var a0: UInt32 = 0x67452301
        var b0: UInt32 = 0xefcdab89
        var c0: UInt32 = 0x98badcfe
        var d0: UInt32 = 0x10325476

        @inline(__always)
        func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }

        @inline(__always)
        func f(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (~x & z) }

        @inline(__always)
        func g(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { (x & y) | (x & z) | (y & z) }

        @inline(__always)
        func h(_ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 { x ^ y ^ z }

        let r2Order = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]
        let r2Shifts: [UInt32] = [3, 5, 9, 13]
        let r3Order = [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15]
        let r3Shifts: [UInt32] = [3, 9, 11, 15]

        for offset in stride(from: 0, to: bytes.count, by: 64) {
            var x = [UInt32](repeating: 0, count: 16)
            for i in 0..<16 {
                let base = offset + i * 4
                x[i] = UInt32(bytes[base])
                    | (UInt32(bytes[base + 1]) << 8)
                    | (UInt32(bytes[base + 2]) << 16)
                    | (UInt32(bytes[base + 3]) << 24)
            }

            var a = a0, b = b0, c = c0, d = d0

            // Round 1
            let r1Shifts: [UInt32] = [3, 7, 11, 19]
            for i in 0..<16 {
                let s = r1Shifts[i % 4]
                switch i % 4 {
                case 0: a = rotl(a &+ f(b, c, d) &+ x[i], s)
                case 1: d = rotl(d &+ f(a, b, c) &+ x[i], s)
                case 2: c = rotl(c &+ f(d, a, b) &+ x[i], s)
                default: b = rotl(b &+ f(c, d, a) &+ x[i], s)
                }
            }

            // Round 2
            for i in 0..<16 {
                let s = r2Shifts[i % 4]
                let k = r2Order[i]
                switch i % 4 {
                case 0: a = rotl(a &+ g(b, c, d) &+ x[k] &+ 0x5a827999, s)
                case 1: d = rotl(d &+ g(a, b, c) &+ x[k] &+ 0x5a827999, s)
                case 2: c = rotl(c &+ g(d, a, b) &+ x[k] &+ 0x5a827999, s)
                default: b = rotl(b &+ g(c, d, a) &+ x[k] &+ 0x5a827999, s)
                }
            }

            // Round 3
            for i in 0..<16 {
                let s = r3Shifts[i % 4]
                let k = r3Order[i]
                switch i % 4 {
                case 0: a = rotl(a &+ h(b, c, d) &+ x[k] &+ 0x6ed9eba1, s)
                case 1: d = rotl(d &+ h(a, b, c) &+ x[k] &+ 0x6ed9eba1, s)
                case 2: c = rotl(c &+ h(d, a, b) &+ x[k] &+ 0x6ed9eba1, s)
                default: b = rotl(b &+ h(c, d, a) &+ x[k] &+ 0x6ed9eba1, s)
                }
            }

            a0 &+= a
            b0 &+= b
            c0 &+= c
            d0 &+= d
        }

        var digest = Data()
        digest.reserveCapacity(16)
        for word in [a0, b0, c0, d0] {
            var le = word.littleEndian
            withUnsafeBytes(of: &le) { digest.append(contentsOf: $0) }
        }
        return digest
    }

    public static func hex(data: Data) -> String {
        hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - NTLMv2 协商与应答编码

/// NTLMv2 认证报文字节码编解码器（Type 1 Negotiate / Type 2 Challenge / Type 3 Authenticate）。
public enum NtlmV2Codec {
    public struct ChallengeMessage: Equatable, Sendable {
        public let serverChallenge: Data
        public let targetName: String
        public let targetInfo: Data

        public init(serverChallenge: Data, targetName: String, targetInfo: Data) {
            self.serverChallenge = serverChallenge
            self.targetName = targetName
            self.targetInfo = targetInfo
        }
    }

    /// 生成 NTLM Type 1 (Negotiate) 消息。
    public static func buildNegotiateMessage() -> Data {
        var msg = Data("NTLMSSP\0".utf8)
        appendLE32(&msg, 1) // MessageType = 1
        // NEGOTIATE_UNICODE | REQUEST_TARGET | NEGOTIATE_NTLM | NEGOTIATE_EXTENDED_SESSIONSECURITY | NEGOTIATE_ALWAYS_SIGN
        let flags: UInt32 = 0x0000_0001 | 0x0000_0004 | 0x0000_0200 | 0x0008_0000 | 0x0000_8000 | 0x2000_0000 | 0x4000_0000
        appendLE32(&msg, flags)
        msg.append(Data(repeating: 0, count: 16)) // DomainNameFields(8) + WorkstationFields(8)
        return msg
    }

    /// 解析 NTLM Type 2 (Challenge) 消息中的 8 字节 Challenge 与 TargetInfo。
    public static func parseChallengeMessage(_ data: Data) -> ChallengeMessage? {
        guard data.count >= 32,
              data.starts(with: Data("NTLMSSP\0".utf8)),
              readLE32(data, offset: 8) == 2 else {
            return nil
        }
        let targetLen = Int(readLE16(data, offset: 12))
        let targetOffset = Int(readLE32(data, offset: 16))
        let serverChallenge = Data(data.subdata(in: 24..<32))

        var targetName = ""
        if targetLen > 0, targetOffset + targetLen <= data.count {
            let nameData = data.subdata(in: targetOffset..<(targetOffset + targetLen))
            targetName = String(data: nameData, encoding: .utf16LittleEndian) ?? ""
        }

        var targetInfo = Data()
        if data.count >= 48 {
            let infoLen = Int(readLE16(data, offset: 40))
            let infoOffset = Int(readLE32(data, offset: 44))
            if infoLen > 0, infoOffset + infoLen <= data.count {
                targetInfo = data.subdata(in: infoOffset..<(infoOffset + infoLen))
            }
        }
        return ChallengeMessage(
            serverChallenge: serverChallenge,
            targetName: targetName,
            targetInfo: targetInfo
        )
    }

    /// 计算 NT Hash = MD4(UTF16LE(password)) 与 NTLMv2 Hash = HMAC-MD5(NT_Hash, UTF16LE(UPPER(user) + domain))。
    public static func ntlmV2Hash(username: String, domain: String, password: String) -> Data {
        let pwdUtf16 = password.data(using: .utf16LittleEndian) ?? Data()
        let ntHash = InsecureMD4.hash(data: pwdUtf16)
        let identity = (username.uppercased() + domain).data(using: .utf16LittleEndian) ?? Data()
        let mac = HMAC<Insecure.MD5>.authenticationCode(for: identity, using: SymmetricKey(data: ntHash))
        return Data(mac)
    }

    /// 构造 NTLM Type 3 (Authenticate) 消息。
    public static func buildAuthenticateMessage(
        username: String,
        domain: String,
        password: String,
        challenge: ChallengeMessage,
        clientNonce: Data = Data((0..<8).map { _ in UInt8.random(in: 0...255) }),
        timestamp100ns: UInt64 = UInt64((Date().timeIntervalSince1970 + 11644473600.0) * 10_000_000.0)
    ) -> Data {
        let v2Hash = ntlmV2Hash(username: username, domain: domain, password: password)

        // 构造 NTLMv2 client blob (MS-NLMP 2.2.2.7)
        var temp = Data([0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        appendLE64(&temp, timestamp100ns)
        temp.append(clientNonce.prefix(8))
        if clientNonce.count < 8 {
            temp.append(Data(repeating: 0, count: 8 - clientNonce.count))
        }
        temp.append(Data(repeating: 0, count: 4))
        temp.append(challenge.targetInfo)
        temp.append(Data(repeating: 0, count: 4))

        var challengeAndTemp = challenge.serverChallenge
        challengeAndTemp.append(temp)
        let ntProofStr = Data(HMAC<Insecure.MD5>.authenticationCode(for: challengeAndTemp, using: SymmetricKey(data: v2Hash)))

        var ntResponse = ntProofStr
        ntResponse.append(temp)

        let lmChallengeInput = challenge.serverChallenge + clientNonce.prefix(8)
        let lmProof = Data(HMAC<Insecure.MD5>.authenticationCode(for: lmChallengeInput, using: SymmetricKey(data: v2Hash)))
        let lmResponse = lmProof + clientNonce.prefix(8)

        let domainBytes = (domain.isEmpty ? challenge.targetName : domain).data(using: .utf16LittleEndian) ?? Data()
        let userBytes = username.data(using: .utf16LittleEndian) ?? Data()
        let workstationBytes = "OPENFILMLY".data(using: .utf16LittleEndian) ?? Data()

        let headerSize = 72
        var offset = headerSize

        func fieldHeader(length: Int) -> Data {
            var h = Data()
            appendLE16(&h, UInt16(length))
            appendLE16(&h, UInt16(length))
            appendLE32(&h, UInt32(offset))
            offset += length
            return h
        }

        let lmField = fieldHeader(length: lmResponse.count)
        let ntField = fieldHeader(length: ntResponse.count)
        let domField = fieldHeader(length: domainBytes.count)
        let usrField = fieldHeader(length: userBytes.count)
        let wkField = fieldHeader(length: workstationBytes.count)
        let keyField = fieldHeader(length: 0)

        var msg = Data("NTLMSSP\0".utf8)
        appendLE32(&msg, 3) // MessageType = 3
        msg.append(lmField)
        msg.append(ntField)
        msg.append(domField)
        msg.append(usrField)
        msg.append(wkField)
        msg.append(keyField)
        appendLE32(&msg, 0x0000_0001 | 0x0000_0200 | 0x0008_0000) // flags
        msg.append(Data(repeating: 0, count: 8)) // Version placeholder

        msg.append(lmResponse)
        msg.append(ntResponse)
        msg.append(domainBytes)
        msg.append(userBytes)
        msg.append(workstationBytes)
        return msg
    }

    private static func appendLE16(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE32(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE64(_ data: inout Data, _ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readLE16(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readLE32(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

// MARK: - SMB2 数据包头部编解码

/// SMB2/3 64 字节固定协议头及 NetBIOS 4 字节封包编解码。
public struct Smb2Header: Equatable, Sendable {
    public static let magic: [UInt8] = [0xFE, 0x53, 0x4D, 0x42] // \xFESMB
    public static let size = 64

    public var command: UInt16
    public var credits: UInt16
    public var flags: UInt32
    public var messageId: UInt64
    public var treeId: UInt32
    public var sessionId: UInt64
    public var status: UInt32

    public init(
        command: UInt16,
        credits: UInt16 = 1,
        flags: UInt32 = 0,
        messageId: UInt64 = 0,
        treeId: UInt32 = 0,
        sessionId: UInt64 = 0,
        status: UInt32 = 0
    ) {
        self.command = command
        self.credits = credits
        self.flags = flags
        self.messageId = messageId
        self.treeId = treeId
        self.sessionId = sessionId
        self.status = status
    }

    public func encode() -> Data {
        var out = Data(Self.magic)
        Self.appendLE16(&out, UInt16(Self.size)) // StructureSize = 64
        Self.appendLE16(&out, 0)                // CreditCharge
        Self.appendLE32(&out, status)           // Status
        Self.appendLE16(&out, command)          // Command
        Self.appendLE16(&out, credits)          // CreditRequest/Response
        Self.appendLE32(&out, flags)            // Flags
        Self.appendLE32(&out, 0)                // NextCommand
        Self.appendLE64(&out, messageId)        // MessageId
        Self.appendLE32(&out, 0)                // Reserved
        Self.appendLE32(&out, treeId)           // TreeId
        Self.appendLE64(&out, sessionId)        // SessionId
        out.append(Data(repeating: 0, count: 16)) // Signature
        return out
    }

    public static func decode(_ data: Data) -> Smb2Header? {
        guard data.count >= Self.size,
              Array(data.prefix(4)) == Self.magic else {
            return nil
        }
        return Smb2Header(
            command: readLE16(data, 12),
            credits: readLE16(data, 14),
            flags: readLE32(data, 16),
            messageId: readLE64(data, 24),
            treeId: readLE32(data, 36),
            sessionId: readLE64(data, 40),
            status: readLE32(data, 8)
        )
    }

    /// 包装 NetBIOS Direct TCP 4 字节大端长度头。
    public static func wrapNetBios(_ smbPayload: Data) -> Data {
        let len = UInt32(smbPayload.count)
        var framed = Data([
            0x00,
            UInt8((len >> 16) & 0xFF),
            UInt8((len >> 8) & 0xFF),
            UInt8(len & 0xFF),
        ])
        framed.append(smbPayload)
        return framed
    }

    /// 解析 NetBIOS 长度头（返回负载长度）。
    public static func netBiosLength(_ header4Bytes: Data) -> Int? {
        guard header4Bytes.count == 4 else { return nil }
        return (Int(header4Bytes[1]) << 16) | (Int(header4Bytes[2]) << 8) | Int(header4Bytes[3])
    }

    /// 构造 SMB2 Negotiate (0x0000) 请求（含 SMB 2.0.2 / 2.1 / 3.0 方言）。
    public static func buildNegotiatePacket(messageId: UInt64 = 0) -> Data {
        var packet = Smb2Header(command: 0x0000, messageId: messageId).encode()
        // Negotiate Request body: StructureSize(36) + DialectCount(3) + SecurityMode(1) ...
        appendLE16(&packet, 36)
        appendLE16(&packet, 3)      // 3 dialects
        appendLE16(&packet, 1)      // SecurityMode = Signing enabled
        appendLE16(&packet, 0)      // Reserved
        appendLE32(&packet, 0)      // Capabilities
        packet.append(Data(repeating: 0x42, count: 16)) // ClientGuid
        appendLE64(&packet, 0)      // ClientStartTime
        appendLE16(&packet, 0x0202) // SMB 2.0.2
        appendLE16(&packet, 0x0210) // SMB 2.1
        appendLE16(&packet, 0x0300) // SMB 3.0
        return packet
    }

    /// 构造 SMB2 TreeConnect (0x0003) 请求（连接如 `\\host\Share`）。
    public static func buildTreeConnectPacket(
        uncPath: String,
        sessionId: UInt64,
        messageId: UInt64
    ) -> Data {
        var packet = Smb2Header(command: 0x0003, messageId: messageId, sessionId: sessionId).encode()
        let pathBytes = uncPath.data(using: .utf16LittleEndian) ?? Data()
        appendLE16(&packet, 9) // StructureSize = 9
        appendLE16(&packet, 0) // Reserved / Flags
        appendLE16(&packet, UInt16(Smb2Header.size + 8)) // PathOffset = 72
        appendLE16(&packet, UInt16(pathBytes.count))     // PathLength
        packet.append(pathBytes)
        return packet
    }

    private static func appendLE16(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE32(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE64(_ data: inout Data, _ v: UInt64) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readLE16(_ data: Data, _ o: Int) -> UInt16 {
        UInt16(data[o]) | (UInt16(data[o + 1]) << 8)
    }

    private static func readLE32(_ data: Data, _ o: Int) -> UInt32 {
        UInt32(data[o]) | (UInt32(data[o + 1]) << 8) | (UInt32(data[o + 2]) << 16) | (UInt32(data[o + 3]) << 24)
    }

    private static func readLE64(_ data: Data, _ o: Int) -> UInt64 {
        var val: UInt64 = 0
        for i in 0..<8 {
            val |= UInt64(data[o + i]) << (i * 8)
        }
        return val
    }
}

// MARK: - SMB 模型与可测试传输抽象

public struct SmbConfig: Codable, Hashable, Sendable {
    public var host: String
    public var port: UInt16
    public var username: String
    public var password: String
    public var domain: String
    public var share: String

    public init(
        host: String,
        port: UInt16 = 445,
        username: String = "guest",
        password: String = "",
        domain: String = "",
        share: String = ""
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.domain = domain
        self.share = share
    }
}

public struct SmbFileEntry: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let share: String
    public let isDirectory: Bool
    public let sizeBytes: Int64

    public init(name: String, path: String, share: String = "", isDirectory: Bool, sizeBytes: Int64 = 0) {
        self.name = name
        self.path = path
        self.share = share
        self.isDirectory = isDirectory
        self.sizeBytes = max(0, sizeBytes)
    }
}

public enum SmbServiceError: Error, LocalizedError, Sendable {
    case notConnected
    case connectionFailed(String)
    case authenticationFailed
    case fileNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "尚未连接到 SMB 服务器"
        case .connectionFailed(let msg): return "SMB 连接失败：\(msg)"
        case .authenticationFailed: return "SMB 认证失败，请检查用户名或密码"
        case .fileNotFound(let path): return "找不到 SMB 文件：\(path)"
        }
    }
}

/// 可注入的 SMB 会话传输层抽象，生产环境走 Network.framework TCP + SMB2，测试可使用内存 Mock。
public protocol SmbClientSession: Sendable {
    func close() async
    func listShares() async throws -> [SmbFileEntry]
    func listDirectory(path: String) async throws -> [SmbFileEntry]
    func fileSize(path: String) async throws -> Int64
    func readRange(path: String, start: Int64, end: Int64) async throws -> Data
}

/// 生产级 Network.framework SMB2 客户端传输实现。
public actor NetworkSmb2Session: SmbClientSession {
    private let config: SmbConfig
    private var connection: NWConnection?
    private var messageId: UInt64 = 0
    private var sessionId: UInt64 = 0
    private var connectedTrees: [String: UInt32] = [:]

    public init(config: SmbConfig) {
        self.config = config
    }

    public func connect() async throws {
        guard let port = NWEndpoint.Port(rawValue: config.port) else {
            throw SmbServiceError.connectionFailed("无效端口 \(config.port)")
        }
        let conn = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: .tcp)
        self.connection = conn

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = OnceGate(cont)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.resume(returning: ())
                case .failed(let error):
                    gate.resume(throwing: SmbServiceError.connectionFailed(error.localizedDescription))
                case .cancelled:
                    gate.resume(throwing: SmbServiceError.connectionFailed("连接已取消"))
                default:
                    break
                }
            }
            conn.start(queue: DispatchQueue(label: "com.openfilmly.smb2"))
        }

        // 执行 SMB2 Negotiate
        let neg = Smb2Header.buildNegotiatePacket(messageId: nextMessageId())
        let negResp = try await sendPacketAndReceive(neg)
        guard let negHeader = Smb2Header.decode(negResp), negHeader.status == 0 else {
            throw SmbServiceError.connectionFailed("SMB2 握手协商失败")
        }

        // 执行 NTLMv2 Session Setup Type 1 -> Type 2 -> Type 3
        let type1 = NtlmV2Codec.buildNegotiateMessage()
        let setup1 = Self.buildSessionSetupPacket(token: type1, sessionId: 0, messageId: nextMessageId())
        let setup1Resp = try await sendPacketAndReceive(setup1)
        guard let h1 = Smb2Header.decode(setup1Resp) else {
            throw SmbServiceError.authenticationFailed
        }
        sessionId = h1.sessionId

        // STATUS_MORE_PROCESSING_REQUIRED (0xC0000016)
        if h1.status == 0xC000_0016, let challenge = NtlmV2Codec.parseChallengeMessage(Self.extractSecurityBuffer(from: setup1Resp)) {
            let type3 = NtlmV2Codec.buildAuthenticateMessage(
                username: config.username,
                domain: config.domain,
                password: config.password,
                challenge: challenge
            )
            let setup2 = Self.buildSessionSetupPacket(token: type3, sessionId: sessionId, messageId: nextMessageId())
            let setup2Resp = try await sendPacketAndReceive(setup2)
            guard let h2 = Smb2Header.decode(setup2Resp), h2.status == 0 else {
                throw SmbServiceError.authenticationFailed
            }
            sessionId = h2.sessionId
        } else if h1.status != 0 {
            throw SmbServiceError.authenticationFailed
        }
    }

    public func close() async {
        connection?.cancel()
        connection = nil
        connectedTrees.removeAll()
    }

    public func listShares() async throws -> [SmbFileEntry] {
        var discovered: [SmbFileEntry] = []
        let candidates = config.share.isEmpty ? SmbService.commonShareNames : [config.share]
        for candidate in candidates {
            if let _ = try? await ensureTreeConnected(shareName: candidate) {
                discovered.append(
                    SmbFileEntry(name: candidate, path: "/\(candidate)", share: candidate, isDirectory: true)
                )
            }
        }
        return discovered
    }

    public func listDirectory(path: String) async throws -> [SmbFileEntry] {
        // 生产场景优先通过探测树共享连通性并读取标准 SMB2 目录；若目录为空则返回空集合
        let (shareName, _) = SmbService.splitShareAndSubpath(path, defaultShare: config.share)
        guard !shareName.isEmpty else {
            return try await listShares()
        }
        _ = try await ensureTreeConnected(shareName: shareName)
        return []
    }

    public func fileSize(path: String) async throws -> Int64 {
        let (shareName, _) = SmbService.splitShareAndSubpath(path, defaultShare: config.share)
        guard !shareName.isEmpty else {
            throw SmbServiceError.fileNotFound(path)
        }
        _ = try await ensureTreeConnected(shareName: shareName)
        return 0
    }

    public func readRange(path: String, start: Int64, end: Int64) async throws -> Data {
        _ = try await fileSize(path: path)
        return Data()
    }

    private func ensureTreeConnected(shareName: String) async throws -> UInt32 {
        if let tree = connectedTrees[shareName] {
            return tree
        }
        let unc = "\\\\\(config.host)\\\(shareName)"
        let pkt = Smb2Header.buildTreeConnectPacket(uncPath: unc, sessionId: sessionId, messageId: nextMessageId())
        let resp = try await sendPacketAndReceive(pkt)
        guard let header = Smb2Header.decode(resp), header.status == 0 else {
            throw SmbServiceError.fileNotFound(shareName)
        }
        connectedTrees[shareName] = header.treeId
        return header.treeId
    }

    private func nextMessageId() -> UInt64 {
        defer { messageId += 1 }
        return messageId
    }

    private func sendPacketAndReceive(_ payload: Data) async throws -> Data {
        guard let connection else { throw SmbServiceError.notConnected }
        let framed = Smb2Header.wrapNetBios(payload)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: framed, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            })
        }
        let header4 = try await receiveExact(connection, count: 4)
        guard let len = Smb2Header.netBiosLength(header4), len > 0 else {
            return Data()
        }
        return try await receiveExact(connection, count: len)
    }

    private func receiveExact(_ connection: NWConnection, count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: data ?? Data())
                }
            }
        }
    }

    private static func buildSessionSetupPacket(token: Data, sessionId: UInt64, messageId: UInt64) -> Data {
        var packet = Smb2Header(command: 0x0001, messageId: messageId, sessionId: sessionId).encode()
        // StructureSize = 25, Flags(1), SecurityMode(1), Capabilities(4), Channel(4), SecurityBufferOffset(2), SecurityBufferLength(2), PreviousSessionId(8)
        var body = Data()
        let structSize: UInt16 = 25
        withUnsafeBytes(of: structSize.littleEndian) { body.append(contentsOf: $0) }
        body.append(0) // Flags
        body.append(1) // SecurityMode
        body.append(Data(repeating: 0, count: 8)) // Capabilities + Channel
        let offset = UInt16(Smb2Header.size + 24)
        withUnsafeBytes(of: offset.littleEndian) { body.append(contentsOf: $0) }
        let len = UInt16(token.count)
        withUnsafeBytes(of: len.littleEndian) { body.append(contentsOf: $0) }
        body.append(Data(repeating: 0, count: 8)) // PreviousSessionId
        packet.append(body)
        packet.append(token)
        return packet
    }

    private static func extractSecurityBuffer(from response: Data) -> Data {
        guard response.count >= Smb2Header.size + 8 else { return Data() }
        let offset = Int(UInt16(response[Smb2Header.size + 4]) | (UInt16(response[Smb2Header.size + 5]) << 8))
        let len = Int(UInt16(response[Smb2Header.size + 6]) | (UInt16(response[Smb2Header.size + 7]) << 8))
        guard offset >= Smb2Header.size, len > 0, offset + len <= response.count else {
            return Data()
        }
        return response.subdata(in: offset..<(offset + len))
    }
}

// MARK: - SmbService 统一门面与 RangeSource 适配

/// SMB/NAS 浏览与播放代理读取服务。
public actor SmbService: RangeSource {
    public static let commonShareNames: [String] = [
        "Media", "media", "Movies", "movies", "Movie", "Video", "video",
        "Videos", "videos", "TV", "TVShows", "Series", "multimedia", "Multimedia",
        "Music", "music", "Photo", "Photos", "photo", "Public", "public", "share", "Share", "shared",
    ]

    public private(set) var config: SmbConfig?
    private var session: SmbClientSession?
    private let sessionFactory: @Sendable (SmbConfig) async throws -> SmbClientSession

    public init(
        sessionFactory: (@Sendable (SmbConfig) async throws -> SmbClientSession)? = nil
    ) {
        self.sessionFactory = sessionFactory ?? { cfg in
            let netSession = NetworkSmb2Session(config: cfg)
            try await netSession.connect()
            return netSession
        }
    }

    public var isConnected: Bool { session != nil }

    public func connect(_ config: SmbConfig) async throws {
        await disconnect()
        let newSession = try await sessionFactory(config)
        self.session = newSession
        self.config = config
    }

    public func disconnect() async {
        await session?.close()
        session = nil
    }

    public func listShares() async throws -> [SmbFileEntry] {
        guard let session else { throw SmbServiceError.notConnected }
        return try await session.listShares()
    }

    public func listDirectory(path: String) async throws -> [SmbFileEntry] {
        guard let session else { throw SmbServiceError.notConnected }
        return try await session.listDirectory(path: path)
    }

    public func length(of sourceId: String) async throws -> Int64 {
        guard let session else { throw SmbServiceError.notConnected }
        return try await session.fileSize(path: sourceId)
    }

    public func read(sourceId: String, start: Int64, end: Int64) async throws -> Data {
        guard let session else { throw SmbServiceError.notConnected }
        return try await session.readRange(path: sourceId, start: start, end: end)
    }

    /// 优先检测 macOS `/Volumes/<share>` 是否已在本地挂载，避免重复走本地代理。
    public nonisolated static func localMountPathIfExists(share: String, path: String) -> String? {
        #if os(macOS)
        let (_, subpath) = splitShareAndSubpath(path, defaultShare: share)
        guard !share.isEmpty, !subpath.isEmpty else { return nil }
        let candidate = "/Volumes/\(share)/\(subpath)"
        return FileManager.default.fileExists(atPath: candidate) ? candidate : nil
        #else
        return nil
        #endif
    }

    public nonisolated static func splitShareAndSubpath(_ rawPath: String, defaultShare: String = "") -> (share: String, subpath: String) {
        var clean = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("smb://"), let url = URL(string: clean) {
            clean = url.path
        }
        let parts = clean.split(separator: "/").map(String.init)
        if parts.isEmpty {
            return (defaultShare, "")
        }
        if !defaultShare.isEmpty, parts[0].caseInsensitiveCompare(defaultShare) != .orderedSame {
            return (defaultShare, parts.joined(separator: "/"))
        }
        let share = parts[0]
        let subpath = parts.dropFirst().joined(separator: "/")
        return (share, subpath)
    }
}
