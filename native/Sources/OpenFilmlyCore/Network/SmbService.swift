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
        // NEGOTIATE_UNICODE | REQUEST_TARGET | NEGOTIATE_NTLM | NEGOTIATE_EXTENDED_SESSIONSECURITY | NEGOTIATE_ALWAYS_SIGN | NEGOTIATE_56 | NEGOTIATE_128
        let flags: UInt32 = 0x0000_0001 | 0x0000_0004 | 0x0000_0200 | 0x0000_8000 | 0x0008_0000 | 0x2000_0000 | 0x4000_0000
        appendLE32(&msg, flags)
        msg.append(Data(repeating: 0, count: 16))
        return msg
    }

    /// 解析 NTLM Type 2 (Challenge) 消息中的 8 字节 Challenge 与 TargetInfo（支持裸 NTLM 与 SPNEGO 封装）。
    public static func parseChallengeMessage(_ rawData: Data) -> ChallengeMessage? {
        let marker = Data("NTLMSSP\0".utf8)
        let data: Data
        if rawData.starts(with: marker) {
            data = rawData
        } else if let range = rawData.range(of: marker) {
            data = Data(rawData[range.lowerBound...])
        } else {
            return nil
        }
        guard data.count >= 32, readLE32(data, offset: 8) == 2 else {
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
        let effectiveDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        let v2Hash = ntlmV2Hash(username: username, domain: effectiveDomain, password: password)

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

        let domainBytes = effectiveDomain.data(using: .utf16LittleEndian) ?? Data()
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
        appendLE32(&msg, 3)
        msg.append(lmField)
        msg.append(ntField)
        msg.append(domField)
        msg.append(usrField)
        msg.append(wkField)
        msg.append(keyField)
        appendLE32(&msg, 0x0000_0001 | 0x0000_0200 | 0x0008_0000)
        msg.append(Data(repeating: 0, count: 8))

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

// MARK: - SMB2 报文编解码

/// SMB2/3 64 字节固定协议头、指令包构造与 NetBIOS 4 字节封包编解码。
public struct Smb2Header: Equatable, Sendable {
    public static let magic: [UInt8] = [0xFE, 0x53, 0x4D, 0x42] // \xFESMB
    public static let size = 64

    public static let cmdNegotiate: UInt16 = 0x0000
    public static let cmdSessionSetup: UInt16 = 0x0001
    public static let cmdTreeConnect: UInt16 = 0x0003
    public static let cmdCreate: UInt16 = 0x0005
    public static let cmdClose: UInt16 = 0x0006
    public static let cmdRead: UInt16 = 0x0008
    public static let cmdQueryDirectory: UInt16 = 0x000E

    public var creditCharge: UInt16
    public var command: UInt16
    public var credits: UInt16
    public var flags: UInt32
    public var messageId: UInt64
    public var treeId: UInt32
    public var sessionId: UInt64
    public var status: UInt32

    public init(
        command: UInt16,
        creditCharge: UInt16 = 0,
        credits: UInt16 = 32,
        flags: UInt32 = 0,
        messageId: UInt64 = 0,
        treeId: UInt32 = 0,
        sessionId: UInt64 = 0,
        status: UInt32 = 0
    ) {
        self.creditCharge = creditCharge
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
        Self.appendLE16(&out, creditCharge)      // CreditCharge
        Self.appendLE32(&out, status)            // Status
        Self.appendLE16(&out, command)           // Command
        Self.appendLE16(&out, credits)           // CreditRequest/Response
        Self.appendLE32(&out, flags)             // Flags
        Self.appendLE32(&out, 0)                 // NextCommand
        Self.appendLE64(&out, messageId)         // MessageId
        Self.appendLE32(&out, 0)                 // Reserved
        Self.appendLE32(&out, treeId)            // TreeId
        Self.appendLE64(&out, sessionId)         // SessionId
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
            creditCharge: readLE16(data, 6),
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

    /// 构造 SMB2 Negotiate (0x0000) 请求（SMB 2.0.2 + 2.1，支持多 Credit 大包读取且兼容 NAS）。
    public static func buildNegotiatePacket(messageId: UInt64 = 0) -> Data {
        var packet = Smb2Header(command: cmdNegotiate, creditCharge: 0, credits: 32, messageId: messageId).encode()
        appendLE16(&packet, 36)     // StructureSize = 36
        appendLE16(&packet, 2)      // DialectCount = 2
        appendLE16(&packet, 1)      // SecurityMode = Signing enabled
        appendLE16(&packet, 0)      // Reserved
        appendLE32(&packet, 0)      // Capabilities
        packet.append(Data(repeating: 0x42, count: 16)) // ClientGuid
        appendLE64(&packet, 0)      // ClientStartTime
        appendLE16(&packet, 0x0202) // SMB 2.0.2
        appendLE16(&packet, 0x0210) // SMB 2.1
        return packet
    }

    /// 构造 SMB2 TreeConnect (0x0003) 请求（连接如 `\\host\Share`）。
    public static func buildTreeConnectPacket(
        uncPath: String,
        sessionId: UInt64,
        messageId: UInt64
    ) -> Data {
        var packet = Smb2Header(command: cmdTreeConnect, creditCharge: 1, credits: 32, messageId: messageId, sessionId: sessionId).encode()
        let pathBytes = uncPath.data(using: .utf16LittleEndian) ?? Data()
        appendLE16(&packet, 9) // StructureSize = 9
        appendLE16(&packet, 0) // Reserved / Flags
        appendLE16(&packet, UInt16(Smb2Header.size + 8)) // PathOffset = 72
        appendLE16(&packet, UInt16(pathBytes.count))     // PathLength
        packet.append(pathBytes)
        return packet
    }

    /// 构造 SMB2 CREATE (0x0005) 请求（打开只读文件或目录句柄）。
    public static func buildCreatePacket(
        relativeBackslashPath: String,
        isDirectory: Bool,
        treeId: UInt32,
        sessionId: UInt64,
        messageId: UInt64
    ) -> Data {
        var packet = Smb2Header(
            command: cmdCreate,
            creditCharge: 1,
            credits: 32,
            messageId: messageId,
            treeId: treeId,
            sessionId: sessionId
        ).encode()
        let nameBytes = relativeBackslashPath.isEmpty
            ? Data()
            : (relativeBackslashPath.data(using: .utf16LittleEndian) ?? Data())

        let desiredAccess: UInt32 = isDirectory ? 0x0010_0081 : 0x0012_0089
        let fileAttributes: UInt32 = isDirectory ? 0x0000_0010 : 0x0000_0080
        let shareAccess: UInt32 = 0x0000_0007 // READ | WRITE | DELETE
        let createDisposition: UInt32 = 0x0000_0001 // FILE_OPEN
        let createOptions: UInt32 = isDirectory ? 0x0000_0001 : 0x0000_0040

        appendLE16(&packet, 57) // StructureSize = 57
        packet.append(0)        // SecurityFlags
        packet.append(0)        // RequestedOplockLevel
        appendLE32(&packet, 2)  // ImpersonationLevel = Impersonation
        appendLE64(&packet, 0)  // SmbCreateFlags
        appendLE64(&packet, 0)  // Reserved
        appendLE32(&packet, desiredAccess)
        appendLE32(&packet, fileAttributes)
        appendLE32(&packet, shareAccess)
        appendLE32(&packet, createDisposition)
        appendLE32(&packet, createOptions)
        appendLE16(&packet, UInt16(Smb2Header.size + 56)) // NameOffset = 120
        appendLE16(&packet, UInt16(nameBytes.count))      // NameLength
        appendLE32(&packet, 0)  // CreateContextsOffset
        appendLE32(&packet, 0)  // CreateContextsLength
        packet.append(nameBytes.isEmpty ? Data([0x00, 0x00]) : nameBytes)
        return packet
    }

    /// 构造 SMB2 QUERY_DIRECTORY (0x000E) 请求，固定使用 FileIdBothDirectoryInformation(37)。
    public static func buildQueryDirectoryPacket(
        fileId: Data,
        restart: Bool,
        treeId: UInt32,
        sessionId: UInt64,
        messageId: UInt64,
        outputBufferLength: UInt32 = 65_536
    ) -> Data {
        var packet = Smb2Header(
            command: cmdQueryDirectory,
            creditCharge: 1,
            credits: 32,
            messageId: messageId,
            treeId: treeId,
            sessionId: sessionId
        ).encode()
        let patternBytes = "*".data(using: .utf16LittleEndian) ?? Data([0x2A, 0x00])
        appendLE16(&packet, 33) // StructureSize = 33
        packet.append(37)       // FileInformationClass = FileIdBothDirectoryInformation
        packet.append(restart ? 0x01 : 0x00) // Flags: SMB2_RESTART_SCANS
        appendLE32(&packet, 0)  // FileIndex
        packet.append(paddedFileId(fileId))
        appendLE16(&packet, UInt16(Smb2Header.size + 32)) // FileNameOffset = 96
        appendLE16(&packet, UInt16(patternBytes.count))   // FileNameLength
        appendLE32(&packet, outputBufferLength)
        packet.append(patternBytes)
        return packet
    }

    /// 解析 SMB2 QUERY_DIRECTORY 返回体中的目录/文件条目。
    public static func parseDirectoryEntries(
        from response: Data,
        shareName: String,
        parentRelativePath: String
    ) -> [SmbFileEntry] {
        guard response.count >= Smb2Header.size + 8 else { return [] }
        let bufOffset = Int(readLE16(response, Smb2Header.size + 2))
        let bufLength = Int(readLE32(response, Smb2Header.size + 4))
        guard bufOffset >= Smb2Header.size, bufLength > 0, bufOffset + bufLength <= response.count else {
            return []
        }

        var results: [SmbFileEntry] = []
        var cursor = bufOffset
        let endBound = bufOffset + bufLength
        while cursor + 104 <= endBound {
            let nextOffset = Int(readLE32(response, cursor))
            let endOfFile = Int64(bitPattern: readLE64(response, cursor + 40))
            let attrs = readLE32(response, cursor + 56)
            let nameLen = Int(readLE32(response, cursor + 60))
            let nameStart = cursor + 104
            if nameLen > 0, nameStart + nameLen <= endBound {
                let nameData = response.subdata(in: nameStart..<(nameStart + nameLen))
                if let name = String(data: nameData, encoding: .utf16LittleEndian),
                   name != ".", name != ".." {
                    let isDir = (attrs & 0x0000_0010) != 0
                    let joinedRel = parentRelativePath.isEmpty ? name : "\(parentRelativePath)/\(name)"
                    let fullSharePath = "/\(shareName)/\(joinedRel)"
                    results.append(
                        SmbFileEntry(
                            name: name,
                            path: fullSharePath,
                            share: shareName,
                            isDirectory: isDir,
                            sizeBytes: isDir ? 0 : max(0, endOfFile)
                        )
                    )
                }
            }
            if nextOffset == 0 { break }
            cursor += nextOffset
        }
        return results
    }

    /// 构造 SMB2 READ (0x0008) 请求，自动适配 SMB 2.1 多 Credit 计费。
    public static func buildReadPacket(
        fileId: Data,
        offset: UInt64,
        length: UInt32,
        multiCredit: Bool,
        treeId: UInt32,
        sessionId: UInt64,
        messageId: UInt64
    ) -> Data {
        let charge: UInt16 = multiCredit ? UInt16(max(1, (Int(length) + 65_535) / 65_536)) : 0
        let requestCredits = max(charge, 32)
        var packet = Smb2Header(
            command: cmdRead,
            creditCharge: charge,
            credits: requestCredits,
            messageId: messageId,
            treeId: treeId,
            sessionId: sessionId
        ).encode()
        appendLE16(&packet, 49)       // StructureSize = 49
        packet.append(0x50)           // Padding = 80
        packet.append(0)              // Flags
        appendLE32(&packet, length)   // Length
        appendLE64(&packet, offset)   // Offset
        packet.append(paddedFileId(fileId))
        appendLE32(&packet, 0)        // MinimumCount
        appendLE32(&packet, 0)        // Channel
        appendLE32(&packet, 0)        // RemainingBytes
        appendLE16(&packet, 0)        // ReadChannelInfoOffset
        appendLE16(&packet, 0)        // ReadChannelInfoLength
        packet.append(0)              // Buffer placeholder (1 byte)
        return packet
    }

    /// 解析 SMB2 READ 响应体的负载数据。
    public static func parseReadPayload(from response: Data) -> Data {
        guard response.count >= Smb2Header.size + 16 else { return Data() }
        let dataOffset = Int(response[Smb2Header.size + 2])
        let dataLength = Int(readLE32(response, Smb2Header.size + 4))
        guard dataOffset >= Smb2Header.size, dataLength > 0, dataOffset + dataLength <= response.count else {
            return Data()
        }
        return response.subdata(in: dataOffset..<(dataOffset + dataLength))
    }

    /// 构造 SMB2 CLOSE (0x0006) 请求以释放文件/目录句柄。
    public static func buildClosePacket(
        fileId: Data,
        treeId: UInt32,
        sessionId: UInt64,
        messageId: UInt64
    ) -> Data {
        var packet = Smb2Header(
            command: cmdClose,
            creditCharge: 1,
            credits: 32,
            messageId: messageId,
            treeId: treeId,
            sessionId: sessionId
        ).encode()
        appendLE16(&packet, 24) // StructureSize = 24
        appendLE16(&packet, 0)  // Flags
        appendLE32(&packet, 0)  // Reserved
        packet.append(paddedFileId(fileId))
        return packet
    }

    private static func paddedFileId(_ raw: Data) -> Data {
        if raw.count == 16 { return raw }
        var out = Data(raw.prefix(16))
        if out.count < 16 {
            out.append(Data(repeating: 0, count: 16 - out.count))
        }
        return out
    }

    public static func appendLE16(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public static func appendLE32(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public static func appendLE64(_ data: inout Data, _ v: UInt64) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public static func readLE16(_ data: Data, _ o: Int) -> UInt16 {
        UInt16(data[o]) | (UInt16(data[o + 1]) << 8)
    }

    public static func readLE32(_ data: Data, _ o: Int) -> UInt32 {
        UInt32(data[o]) | (UInt32(data[o + 1]) << 8) | (UInt32(data[o + 2]) << 16) | (UInt32(data[o + 3]) << 24)
    }

    public static func readLE64(_ data: Data, _ o: Int) -> UInt64 {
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
///
/// 内置 FIFO 异步互斥锁串行化 TCP 请求-响应往返，防止多路 Range 并发触发 Swift actor 重入导致帧错乱，
/// 同时缓存当前打开的文件句柄以加速流式分块播放。
public actor NetworkSmb2Session: SmbClientSession {
    private static let statusPending: UInt32 = 0x0000_0103
    private static let statusMoreProcessingRequired: UInt32 = 0xC000_0016
    private static let statusEndOfFile: UInt32 = 0xC000_0011
    private static let statusNoMoreFiles: UInt32 = 0x8000_0006
    private static let statusLogonFailure: UInt32 = 0xC000_006D

    private struct CachedOpenFile {
        let shareKey: String
        let subpath: String
        let treeId: UInt32
        let fileId: Data
        let sizeBytes: Int64
    }

    private let config: SmbConfig
    private var connection: NWConnection?
    private var messageId: UInt64 = 0
    private var sessionId: UInt64 = 0
    private var negotiatedDialect: UInt16 = 0x0202
    private var maxReadSize: Int = 65_536
    private var connectedTrees: [String: UInt32] = [:]
    /// 服务端已授予、尚未消耗的 credit 数（SMB 2.1+ 的多 credit 大块读取必须在额度内）。
    private var availableCredits: Int = 1
    /// 已确认不存在 / 无权访问的共享名（小写），避免每次读取都重复探测。
    private var unavailableShares: Set<String> = []
    private var cachedFile: CachedOpenFile?

    private struct SerialIOWaiter {
        let id: UUID
        let gate: OnceGate<Void>
    }

    // 非重入 FIFO 互斥队列（支持等待者取消与跳过已取消节点）
    private var ioBusy = false
    private var ioWaiters: [SerialIOWaiter] = []

    public init(config: SmbConfig) {
        self.config = config
    }

    public func connect() async throws {
        try await withSerialIO {
            try await self.performConnectLocked()
        }
    }

    public func close() async {
        await withSerialIOVoid {
            await self.performCloseLocked()
        }
    }

    public func listShares() async throws -> [SmbFileEntry] {
        try await withSerialIO {
            try await self.ensureConnectedLocked()
            var discovered: [SmbFileEntry] = []
            var seen = Set<String>()
            var candidates: [String] = []
            let cleanConfigShare = config.share.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            if !cleanConfigShare.isEmpty {
                candidates.append(cleanConfigShare)
            }
            for item in SmbService.commonShareNames where seen.insert(item.lowercased()).inserted {
                if candidates.first?.caseInsensitiveCompare(item) != .orderedSame {
                    candidates.append(item)
                }
            }
            for candidate in candidates {
                if let _ = try? await self.ensureTreeConnectedLocked(shareName: candidate) {
                    discovered.append(
                        SmbFileEntry(name: candidate, path: "/\(candidate)", share: candidate, isDirectory: true)
                    )
                }
            }
            return discovered
        }
    }

    public func listDirectory(path: String) async throws -> [SmbFileEntry] {
        try await withReconnectRetry {
            let (shareName, subpath) = await self.resolveShareLocked(path)
            guard !shareName.isEmpty else {
                var discovered: [SmbFileEntry] = []
                for candidate in SmbService.commonShareNames {
                    if let _ = try? await self.ensureTreeConnectedLocked(shareName: candidate) {
                        discovered.append(
                            SmbFileEntry(name: candidate, path: "/\(candidate)", share: candidate, isDirectory: true)
                        )
                    }
                }
                return discovered
            }

            let treeId = try await self.ensureTreeConnectedLocked(shareName: shareName)
            let backslashPath = subpath.replacingOccurrences(of: "/", with: "\\")
            let createPkt = Smb2Header.buildCreatePacket(
                relativeBackslashPath: backslashPath,
                isDirectory: true,
                treeId: treeId,
                sessionId: self.sessionId,
                messageId: self.nextMessageId()
            )
            let createResp = try await self.sendPacketAndReceive(createPkt)
            guard let createHeader = Smb2Header.decode(createResp), createHeader.status == 0 else {
                throw SmbServiceError.fileNotFound(path)
            }
            let dirFileId = createResp.subdata(in: (Smb2Header.size + 64)..<(Smb2Header.size + 80))

            var entries: [SmbFileEntry] = []
            var isFirstQuery = true
            while true {
                let qdPkt = Smb2Header.buildQueryDirectoryPacket(
                    fileId: dirFileId,
                    restart: isFirstQuery,
                    treeId: treeId,
                    sessionId: self.sessionId,
                    messageId: self.nextMessageId()
                )
                isFirstQuery = false
                let qdResp = try await self.sendPacketAndReceive(qdPkt)
                guard let qdHeader = Smb2Header.decode(qdResp) else { break }
                if qdHeader.status == Self.statusNoMoreFiles {
                    break
                }
                guard qdHeader.status == 0 else { break }
                let batch = Smb2Header.parseDirectoryEntries(
                    from: qdResp,
                    shareName: shareName,
                    parentRelativePath: subpath
                )
                entries.append(contentsOf: batch)
                if batch.isEmpty { break }
            }

            await self.closeFileHandleQuietly(fileId: dirFileId, treeId: treeId)
            return entries.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public func fileSize(path: String) async throws -> Int64 {
        try await withReconnectRetry {
            let opened = try await self.openFileCachedLocked(path: path)
            return opened.sizeBytes
        }
    }

    public func readRange(path: String, start: Int64, end: Int64) async throws -> Data {
        guard start >= 0, end >= start else { return Data() }
        return try await withReconnectRetry {
            let opened = try await self.openFileCachedLocked(path: path)
            guard opened.sizeBytes > 0, start < opened.sizeBytes else { return Data() }
            let clampedEnd = min(end, opened.sizeBytes - 1)
            let totalWanted = Int(clampedEnd - start + 1)
            guard totalWanted > 0 else { return Data() }

            let multiCredit = self.negotiatedDialect >= 0x0210
            let perReadCap = multiCredit ? min(self.maxReadSize, 524_288) : min(self.maxReadSize, 65_536)
            var result = Data()
            result.reserveCapacity(totalWanted)
            var offset = start

            while result.count < totalWanted {
                let remaining = totalWanted - result.count
                // 多 credit 读取不能超过服务端当前授予的额度（每 64KB 消耗 1 个 credit）。
                let affordable = multiCredit ? max(1, self.availableCredits) * 65_536 : 65_536
                let requestLen = UInt32(min(remaining, perReadCap, affordable))
                let readPkt = Smb2Header.buildReadPacket(
                    fileId: opened.fileId,
                    offset: UInt64(offset),
                    length: requestLen,
                    multiCredit: multiCredit,
                    treeId: opened.treeId,
                    sessionId: self.sessionId,
                    messageId: self.nextMessageId()
                )
                let resp = try await self.sendPacketAndReceive(readPkt)
                guard let header = Smb2Header.decode(resp) else {
                    throw SmbServiceError.connectionFailed("无效 SMB2 READ 响应头")
                }
                if header.status == Self.statusEndOfFile {
                    break
                }
                guard header.status == 0 else {
                    throw SmbServiceError.connectionFailed(String(format: "SMB2 READ 错误 (0x%08X)", header.status))
                }
                let payload = Smb2Header.parseReadPayload(from: resp)
                if payload.isEmpty { break }
                result.append(payload)
                offset += Int64(payload.count)
            }
            return result
        }
    }

    // MARK: 串行互斥与断线重连

    private func removeWaiter(id: UUID) {
        ioWaiters.removeAll { $0.id == id }
    }

    private func acquireSerialIO(cancellable: Bool) async throws {
        if cancellable {
            try Task.checkCancellation()
        }
        if !ioBusy {
            ioBusy = true
            return
        }
        let waiterId = UUID()
        if !cancellable {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                ioWaiters.append(SerialIOWaiter(id: waiterId, gate: OnceGate(cont)))
            }
            return
        }
        let cancelBox = CancellationActionBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let gate = OnceGate(cont)
                ioWaiters.append(SerialIOWaiter(id: waiterId, gate: gate))
                cancelBox.add { [weak self] in
                    if gate.tryResume(throwing: CancellationError()) {
                        Task { await self?.removeWaiter(id: waiterId) }
                    }
                }
            }
        } onCancel: {
            cancelBox.cancel()
        }
    }

    private func releaseSerialIO() {
        while !ioWaiters.isEmpty {
            let next = ioWaiters.removeFirst()
            if next.gate.tryResume(returning: ()) {
                return
            }
        }
        ioBusy = false
    }

    private func withSerialIO<T>(_ body: () async throws -> T) async throws -> T {
        try await acquireSerialIO(cancellable: true)
        defer { releaseSerialIO() }
        return try await body()
    }

    private func withSerialIOVoid(_ body: () async -> Void) async {
        try? await acquireSerialIO(cancellable: false)
        defer { releaseSerialIO() }
        await body()
    }

    private func withReconnectRetry<T>(_ op: () async throws -> T) async throws -> T {
        try await withSerialIO {
            try await self.ensureConnectedLocked()
            do {
                return try await op()
            } catch SmbServiceError.fileNotFound(let p) {
                throw SmbServiceError.fileNotFound(p)
            } catch SmbServiceError.authenticationFailed {
                throw SmbServiceError.authenticationFailed
            } catch {
                // 传输异常时重连并刷新句柄再重试一次
                await self.performCloseLocked()
                try await self.performConnectLocked()
                return try await op()
            }
        }
    }

    private func ensureConnectedLocked() async throws {
        if connection == nil {
            try await performConnectLocked()
        }
    }

    private func performConnectLocked() async throws {
        await performCloseLocked()
        guard let port = NWEndpoint.Port(rawValue: config.port) else {
            throw SmbServiceError.connectionFailed("无效端口 \(config.port)")
        }
        let conn = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: .tcp)
        self.connection = conn
        let hostLabel = config.host

        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let gate = OnceGate(cont)
                let queue = DispatchQueue(label: "com.openfilmly.smb2")
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        gate.resume(returning: ())
                    case .failed(let error):
                        gate.resume(throwing: SmbServiceError.connectionFailed(error.localizedDescription))
                    case .waiting(let error):
                        // NAS 关机 / 不可达 / 端口拒绝 / 本地网络权限被拒时，NWConnection 只会停在 waiting
                        // 而不会进入 failed。这里必须主动判失败，否则起播会永远卡在加载圈。
                        if conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                            gate.resume(throwing: SmbServiceError.connectionFailed(
                                "系统未允许 Open Filmly 访问本地网络，请在「系统设置 › 隐私与安全性 › 本地网络」中开启后重试"
                            ))
                            return
                        }
                        let detail = error.localizedDescription
                        queue.asyncAfter(deadline: .now() + Self.waitingGraceSeconds) {
                            gate.resume(throwing: SmbServiceError.connectionFailed("无法连接到 \(hostLabel)（\(detail)）"))
                        }
                    case .cancelled:
                        gate.resume(throwing: SmbServiceError.connectionFailed("连接已取消"))
                    default:
                        break
                    }
                }
                conn.start(queue: queue)
                queue.asyncAfter(deadline: .now() + Self.connectTimeoutSeconds) {
                    gate.resume(throwing: SmbServiceError.connectionFailed("连接 \(hostLabel) 超时"))
                }
            }
        } catch {
            conn.stateUpdateHandler = nil
            conn.cancel()
            if self.connection === conn { self.connection = nil }
            throw error
        }
        conn.stateUpdateHandler = { [weak conn] state in
            switch state {
            case .failed, .cancelled:
                conn?.cancel()
            default:
                break
            }
        }

        messageId = 0
        sessionId = 0
        availableCredits = 1
        connectedTrees.removeAll()
        unavailableShares.removeAll()
        cachedFile = nil

        // 1. SMB2 Negotiate
        let neg = Smb2Header.buildNegotiatePacket(messageId: nextMessageId())
        let negResp = try await sendPacketAndReceive(neg)
        guard let negHeader = Smb2Header.decode(negResp), negHeader.status == 0,
              negResp.count >= Smb2Header.size + 40 else {
            throw SmbServiceError.connectionFailed("SMB2 握手协商失败")
        }
        negotiatedDialect = Smb2Header.readLE16(negResp, Smb2Header.size + 4)
        let srvMaxRead = Int(Smb2Header.readLE32(negResp, Smb2Header.size + 32))
        maxReadSize = srvMaxRead > 0 ? srvMaxRead : 65_536

        // 2. NTLMv2 Session Setup Type 1 -> Type 2 -> Type 3
        let type1 = NtlmV2Codec.buildNegotiateMessage()
        let setup1 = Self.buildSessionSetupPacket(token: type1, sessionId: 0, messageId: nextMessageId())
        let setup1Resp = try await sendPacketAndReceive(setup1)
        guard let h1 = Smb2Header.decode(setup1Resp) else {
            throw SmbServiceError.authenticationFailed
        }
        sessionId = h1.sessionId

        if h1.status == Self.statusMoreProcessingRequired,
           let challenge = NtlmV2Codec.parseChallengeMessage(Self.extractSecurityBuffer(from: setup1Resp)) {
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

    private func performCloseLocked() async {
        if let old = cachedFile {
            await closeFileHandleQuietly(fileId: old.fileId, treeId: old.treeId)
            cachedFile = nil
        }
        connection?.cancel()
        connection = nil
        connectedTrees.removeAll()
    }

    private func ensureTreeConnectedLocked(shareName: String) async throws -> UInt32 {
        let key = shareName.lowercased()
        if let tree = connectedTrees[key] {
            return tree
        }
        let unc = "\\\\\(config.host)\\\(shareName)"
        let pkt = Smb2Header.buildTreeConnectPacket(uncPath: unc, sessionId: sessionId, messageId: nextMessageId())
        let resp = try await sendPacketAndReceive(pkt)
        guard let header = Smb2Header.decode(resp), header.status == 0 else {
            throw SmbServiceError.fileNotFound(shareName)
        }
        connectedTrees[key] = header.treeId
        return header.treeId
    }

    /// 解析路径所属的共享。
    ///
    /// 媒体库与播放链路里的路径恒为 `/share/dir/file`，所以路径首段只要是一个能连上的共享就优先采用；
    /// 只有它连不上时，才把整条路径当作 `config.share` 下的相对路径。
    /// （旧实现只要首段不等于默认共享就强行拼到默认共享下，同一会话内切换到另一个共享上的影片必然 404。）
    private func resolveShareLocked(_ path: String) async -> (share: String, subpath: String) {
        let defaultShare = config.share.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let pathFirst = SmbService.splitShareAndSubpath(path, defaultShare: "")
        guard !defaultShare.isEmpty, !pathFirst.share.isEmpty,
              pathFirst.share.caseInsensitiveCompare(defaultShare) != .orderedSame else {
            return SmbService.splitShareAndSubpath(path, defaultShare: defaultShare)
        }
        let key = pathFirst.share.lowercased()
        if connectedTrees[key] != nil { return pathFirst }
        if unavailableShares.contains(key) {
            return SmbService.splitShareAndSubpath(path, defaultShare: defaultShare)
        }
        do {
            _ = try await ensureTreeConnectedLocked(shareName: pathFirst.share)
            return pathFirst
        } catch SmbServiceError.fileNotFound {
            unavailableShares.insert(key)
            return SmbService.splitShareAndSubpath(path, defaultShare: defaultShare)
        } catch {
            // 传输层异常：按路径首段返回，让后续请求抛错并触发重连重试。
            return pathFirst
        }
    }

    private func openFileCachedLocked(path: String) async throws -> CachedOpenFile {
        let (shareName, subpath) = await resolveShareLocked(path)
        guard !shareName.isEmpty, !subpath.isEmpty else {
            throw SmbServiceError.fileNotFound(path)
        }
        let shareKey = shareName.lowercased()
        if let existing = cachedFile, existing.shareKey == shareKey, existing.subpath == subpath {
            return existing
        }

        if let old = cachedFile {
            await closeFileHandleQuietly(fileId: old.fileId, treeId: old.treeId)
            cachedFile = nil
        }

        let treeId = try await ensureTreeConnectedLocked(shareName: shareName)
        let backslashPath = subpath.replacingOccurrences(of: "/", with: "\\")
        let pkt = Smb2Header.buildCreatePacket(
            relativeBackslashPath: backslashPath,
            isDirectory: false,
            treeId: treeId,
            sessionId: sessionId,
            messageId: nextMessageId()
        )
        let resp = try await sendPacketAndReceive(pkt)
        guard let header = Smb2Header.decode(resp) else {
            throw SmbServiceError.connectionFailed("无效 SMB2 CREATE 响应")
        }
        if header.status == Self.statusLogonFailure {
            throw SmbServiceError.authenticationFailed
        }
        guard header.status == 0, resp.count >= Smb2Header.size + 80 else {
            throw SmbServiceError.fileNotFound(path)
        }

        let eof = Int64(bitPattern: Smb2Header.readLE64(resp, Smb2Header.size + 48))
        let fileId = resp.subdata(in: (Smb2Header.size + 64)..<(Smb2Header.size + 80))
        let entry = CachedOpenFile(
            shareKey: shareKey,
            subpath: subpath,
            treeId: treeId,
            fileId: fileId,
            sizeBytes: max(0, eof)
        )
        cachedFile = entry
        return entry
    }

    private func closeFileHandleQuietly(fileId: Data, treeId: UInt32) async {
        guard connection != nil else { return }
        let pkt = Smb2Header.buildClosePacket(
            fileId: fileId,
            treeId: treeId,
            sessionId: sessionId,
            messageId: nextMessageId()
        )
        _ = try? await sendPacketAndReceive(pkt)
    }

    private func nextMessageId() -> UInt64 {
        defer { messageId += 1 }
        return messageId
    }

    /// 单次请求-响应往返的最长等待时间。NAS 休眠盘唤醒通常在 10–20 秒内完成；
    /// 超时后主动断开连接，让上层走「重连 + 重试一次」，而不是让播放器永远卡在缓冲。
    private static let roundTripTimeoutSeconds: TimeInterval = 30
    /// TCP 建连总超时。
    private static let connectTimeoutSeconds: TimeInterval = 10
    /// 进入 waiting 后再等多久判定失败（给刚切换网络的瞬时抖动留余量）。
    private static let waitingGraceSeconds: TimeInterval = 2.5

    private func sendPacketAndReceive(_ payload: Data) async throws -> Data {
        try Task.checkCancellation()
        guard let connection else { throw SmbServiceError.notConnected }
        let cancelBox = CancellationActionBox()
        let watchdog = WatchdogWorkItem { connection.cancel() }
        cancelBox.add {
            watchdog.cancel()
            connection.cancel()
        }
        watchdog.schedule(on: DispatchQueue.global(qos: .utility), after: Self.roundTripTimeoutSeconds)
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            try await sendPacketAndReceiveUnguarded(payload, on: connection)
        } onCancel: {
            cancelBox.cancel()
        }
    }

    private func sendPacketAndReceiveUnguarded(_ payload: Data, on connection: NWConnection) async throws -> Data {
        // SMB 2.1+：CreditCharge 为 N 的请求会占用 N 个连续的 MessageId，下一条请求必须从 MessageId+N 开始。
        // （`nextMessageId()` 在组包时已经前进了 1，这里补上剩余的 N-1。）
        // 旧实现每次只前进 1：第一块 512KB 读取成功后，下一条请求的 MessageId 落在已占用区间内，
        // Samba 会直接断开 TCP，于是每读 512KB 就要整套重连一次，流式播放几乎不可用。
        let charge = (negotiatedDialect >= 0x0210 && payload.count >= Smb2Header.size)
            ? max(1, Int(Smb2Header.readLE16(payload, 6)))
            : 1
        messageId += UInt64(charge - 1)
        availableCredits -= charge

        let framed = Smb2Header.wrapNetBios(payload)
        try Task.checkCancellation()
        let sendCancelBox = CancellationActionBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let gate = OnceGate(cont)
                sendCancelBox.add {
                    connection.cancel()
                    gate.resume(throwing: CancellationError())
                }
                connection.send(content: framed, completion: .contentProcessed { error in
                    if let error {
                        gate.resume(throwing: error)
                    } else {
                        gate.resume(returning: ())
                    }
                })
            }
        } onCancel: {
            sendCancelBox.cancel()
        }

        while true {
            let header4 = try await receiveExact(connection, count: 4)
            guard let len = Smb2Header.netBiosLength(header4), len > 0 else {
                return Data()
            }
            let frame = try await receiveExact(connection, count: len)
            let hdr = Smb2Header.decode(frame)
            // 中间响应与最终响应都可能携带新授予的 credit。
            availableCredits += Int(hdr?.credits ?? 0)
            // 若 NAS 磁盘唤醒中返回 STATUS_PENDING，继续等待真实响应包
            if let hdr,
               hdr.status == Self.statusPending,
               (hdr.flags & 0x0000_0002) != 0 {
                continue
            }
            return frame
        }
    }

    private func receiveExact(_ connection: NWConnection, count: Int) async throws -> Data {
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            try Task.checkCancellation()
            let remaining = count - buffer.count
            let cancelBox = CancellationActionBox()
            let chunk: Data = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    let gate = OnceGate(cont)
                    cancelBox.add {
                        connection.cancel()
                        gate.resume(throwing: CancellationError())
                    }
                    connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { data, _, isComplete, error in
                        if let error {
                            gate.resume(throwing: error)
                            return
                        }
                        if let data, !data.isEmpty {
                            gate.resume(returning: data)
                            return
                        }
                        if isComplete {
                            gate.resume(throwing: SmbServiceError.connectionFailed("SMB TCP 连接已关闭"))
                            return
                        }
                        gate.resume(returning: Data())
                    }
                }
            } onCancel: {
                cancelBox.cancel()
            }
            if chunk.isEmpty { break }
            buffer.append(chunk)
        }
        guard buffer.count == count else {
            throw SmbServiceError.connectionFailed("SMB 响应数据包不完整（期望 \(count) 字节，实际 \(buffer.count) 字节）")
        }
        return buffer
    }

    private static func buildSessionSetupPacket(token: Data, sessionId: UInt64, messageId: UInt64) -> Data {
        var packet = Smb2Header(command: Smb2Header.cmdSessionSetup, creditCharge: 0, credits: 32, messageId: messageId, sessionId: sessionId).encode()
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
        "Music", "music", "Photo", "Photos", "photo", "Public", "public",
        "share", "Share", "shared", "Shared", "Downloads", "Download", "download",
        "Data", "data", "Files", "files", "NAS", "storage", "Volume1", "volume1",
        "wd", "wd-downloads", "home", "homes",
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
        let normalized = normalizePlayPath(path)
        let cleanShare = share.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var candidates: [String] = []
        if !cleanShare.isEmpty {
            let prefix = "/\(cleanShare)"
            if normalized.lowercased().hasPrefix(prefix.lowercased()) {
                let rest = String(normalized.dropFirst(prefix.count))
                candidates.append("/Volumes/\(cleanShare)\(rest)")
            } else {
                candidates.append("/Volumes/\(cleanShare)\(normalized)")
            }
        }
        let parts = normalized.split(separator: "/").map(String.init)
        if !parts.isEmpty {
            candidates.append("/Volumes/\(parts.joined(separator: "/"))")
        }
        for candidate in candidates {
            // 用「可读」而不是「存在」判断：沙盒下挂载点可能看得见却读不了，那种情况应退回 SMB 流式读取。
            if FileManager.default.isReadableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    /// 归一化 SMB 路径（保留完整 UTF-8 中文片段，禁止经过 `URL(string:)` 转码损坏中文）。
    public nonisolated static func normalizePlayPath(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        if clean.lowercased().hasPrefix("smb://"),
           let range = clean.range(of: #"^smb://[^/]*"#, options: [.regularExpression, .caseInsensitive]) {
            clean.removeSubrange(range)
        }
        clean = clean.replacingOccurrences(of: "\\", with: "/")
        if clean.contains("%"), let unescaped = clean.removingPercentEncoding {
            clean = unescaped
        }
        if !clean.hasPrefix("/") {
            clean = "/\(clean)"
        }
        return clean
    }

    public nonisolated static func splitShareAndSubpath(_ rawPath: String, defaultShare: String = "") -> (share: String, subpath: String) {
        let clean = normalizePlayPath(rawPath)
        let cleanDefaultShare = defaultShare.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let parts = clean.split(separator: "/").map(String.init)
        if parts.isEmpty {
            return (cleanDefaultShare, "")
        }
        if !cleanDefaultShare.isEmpty, parts[0].caseInsensitiveCompare(cleanDefaultShare) != .orderedSame {
            return (cleanDefaultShare, parts.joined(separator: "/"))
        }
        let share = parts[0]
        let subpath = parts.dropFirst().joined(separator: "/")
        return (share, subpath)
    }
}
