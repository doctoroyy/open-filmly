package com.openfilmly.core.network

import com.openfilmly.core.models.ResourceSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.SecureRandom
import java.util.Locale
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

// MARK: - RFC 1320 MD4（NTLMv2 认证所需）

/**
 * 纯 Kotlin RFC 1320 MD4 摘要实现，用于计算 NTLMv2 NT Hash。
 */
object InsecureMD4 {
    fun hash(input: ByteArray): ByteArray {
        val bitLen = input.size.toLong() * 8L
        val padLen = ((56 - (input.size + 1) % 64) + 64) % 64
        val padded = ByteArray(input.size + 1 + padLen + 8)
        System.arraycopy(input, 0, padded, 0, input.size)
        padded[input.size] = 0x80.toByte()
        ByteBuffer.wrap(padded, padded.size - 8, 8).order(ByteOrder.LITTLE_ENDIAN).putLong(bitLen)

        var a0 = 0x67452301
        var b0 = 0xefcdab89.toInt()
        var c0 = 0x98badcfe.toInt()
        var d0 = 0x10325476

        fun rotl(x: Int, n: Int): Int = (x shl n) or (x ushr (32 - n))
        fun f(x: Int, y: Int, z: Int): Int = (x and y) or (x.inv() and z)
        fun g(x: Int, y: Int, z: Int): Int = (x and y) or (x and z) or (y and z)
        fun h(x: Int, y: Int, z: Int): Int = x xor y xor z

        val r1Shifts = intArrayOf(3, 7, 11, 19)
        val r2Order = intArrayOf(0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15)
        val r2Shifts = intArrayOf(3, 5, 9, 13)
        val r3Order = intArrayOf(0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15)
        val r3Shifts = intArrayOf(3, 9, 11, 15)

        val x = IntArray(16)
        val bb = ByteBuffer.wrap(padded).order(ByteOrder.LITTLE_ENDIAN)
        for (offset in padded.indices step 64) {
            for (i in 0 until 16) {
                x[i] = bb.getInt(offset + i * 4)
            }
            var a = a0
            var b = b0
            var c = c0
            var d = d0

            for (i in 0 until 16) {
                val s = r1Shifts[i % 4]
                when (i % 4) {
                    0 -> a = rotl(a + f(b, c, d) + x[i], s)
                    1 -> d = rotl(d + f(a, b, c) + x[i], s)
                    2 -> c = rotl(c + f(d, a, b) + x[i], s)
                    else -> b = rotl(b + f(c, d, a) + x[i], s)
                }
            }
            for (i in 0 until 16) {
                val s = r2Shifts[i % 4]
                val k = r2Order[i]
                when (i % 4) {
                    0 -> a = rotl(a + g(b, c, d) + x[k] + 0x5a827999, s)
                    1 -> d = rotl(d + g(a, b, c) + x[k] + 0x5a827999, s)
                    2 -> c = rotl(c + g(d, a, b) + x[k] + 0x5a827999, s)
                    else -> b = rotl(b + g(c, d, a) + x[k] + 0x5a827999, s)
                }
            }
            for (i in 0 until 16) {
                val s = r3Shifts[i % 4]
                val k = r3Order[i]
                when (i % 4) {
                    0 -> a = rotl(a + h(b, c, d) + x[k] + 0x6ed9eba1, s)
                    1 -> d = rotl(d + h(a, b, c) + x[k] + 0x6ed9eba1, s)
                    2 -> c = rotl(c + h(d, a, b) + x[k] + 0x6ed9eba1, s)
                    else -> b = rotl(b + h(c, d, a) + x[k] + 0x6ed9eba1, s)
                }
            }

            a0 += a
            b0 += b
            c0 += c
            d0 += d
        }

        return ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
            .putInt(a0).putInt(b0).putInt(c0).putInt(d0).array()
    }
}

// MARK: - NTLMv2 认证编解码器（支持原始 NTLMSSP 与 SPNEGO 封装）

data class NtlmChallenge(
    val serverChallenge: ByteArray,
    val targetInfo: ByteArray
)

object NtlmV2Codec {
    private val signature = "NTLMSSP\u0000".toByteArray(Charsets.US_ASCII)
    private const val NEGOTIATE_UNICODE = 0x00000001
    private const val REQUEST_TARGET = 0x00000004
    private const val NEGOTIATE_NTLM = 0x00000200
    private const val NEGOTIATE_ALWAYS_SIGN = 0x00008000
    private const val NEGOTIATE_EXTENDED_SECURITY = 0x00080000
    private const val NEGOTIATE_TARGET_INFO = 0x00800000
    private const val NEGOTIATE_128 = 0x20000000
    private const val NEGOTIATE_56 = 0x80000000.toInt()

    fun buildNegotiateMessage(): ByteArray {
        val flags = NEGOTIATE_UNICODE or REQUEST_TARGET or NEGOTIATE_NTLM or
            NEGOTIATE_ALWAYS_SIGN or NEGOTIATE_EXTENDED_SECURITY or NEGOTIATE_128 or NEGOTIATE_56
        val bb = ByteBuffer.allocate(40).order(ByteOrder.LITTLE_ENDIAN)
        bb.put(signature)
        bb.putInt(1)
        bb.putInt(flags)
        bb.putShort(0); bb.putShort(0); bb.putInt(0) // Domain
        bb.putShort(0); bb.putShort(0); bb.putInt(0) // Workstation
        bb.putLong(0) // Version placeholder
        return bb.array()
    }

    fun parseChallengeMessage(securityBuffer: ByteArray): NtlmChallenge? {
        val offset = findNtlmSspOffset(securityBuffer) ?: return null
        val msg = securityBuffer.copyOfRange(offset, securityBuffer.size)
        if (msg.size < 56) return null
        val bb = ByteBuffer.wrap(msg).order(ByteOrder.LITTLE_ENDIAN)
        val msgType = bb.getInt(8)
        if (msgType != 2) return null

        val serverChallenge = msg.copyOfRange(24, 32)
        val tiLen = bb.getShort(40).toInt() and 0xFFFF
        val tiOff = bb.getInt(44)
        val targetInfo = if (tiLen > 0 && tiOff >= 0 && tiOff + tiLen <= msg.size) {
            msg.copyOfRange(tiOff, tiOff + tiLen)
        } else {
            ByteArray(0)
        }
        return NtlmChallenge(serverChallenge = serverChallenge, targetInfo = targetInfo)
    }

    fun buildAuthenticateMessage(
        username: String,
        domain: String,
        password: String,
        challenge: NtlmChallenge,
        clientChallengeOverride: ByteArray? = null,
        timestampOverride: Long? = null
    ): ByteArray {
        val upperUser = username.uppercase(Locale.ROOT)
        val upperDomain = domain.uppercase(Locale.ROOT)
        val pwUtf16 = password.toByteArray(Charsets.UTF_16LE)
        val ntHash = InsecureMD4.hash(pwUtf16)

        val userDomainBytes = (upperUser + upperDomain).toByteArray(Charsets.UTF_16LE)
        val ntlmV2Hash = hmacMd5(ntHash, userDomainBytes)

        val clientNonce = clientChallengeOverride?.takeIf { it.size == 8 }?.copyOf()
            ?: ByteArray(8).also { SecureRandom().nextBytes(it) }

        val winEpochTicks = timestampOverride ?: ((System.currentTimeMillis() + 11644473600000L) * 10_000L)

        val tempStream = ByteArrayOutputStream()
        fun writeLeInt(v: Int) {
            tempStream.write(v and 0xFF)
            tempStream.write((v ushr 8) and 0xFF)
            tempStream.write((v ushr 16) and 0xFF)
            tempStream.write((v ushr 24) and 0xFF)
        }
        fun writeLeLong(v: Long) {
            val bytes = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(v).array()
            tempStream.write(bytes)
        }

        tempStream.write(byteArrayOf(1, 1, 0, 0)) // RespType, HiRespType
        writeLeInt(0)
        writeLeLong(winEpochTicks)
        tempStream.write(clientNonce)
        writeLeInt(0)
        tempStream.write(challenge.targetInfo)
        writeLeInt(0)
        val temp = tempStream.toByteArray()

        val ntProofStr = hmacMd5(ntlmV2Hash, challenge.serverChallenge + temp)
        val ntChallengeResponse = ntProofStr + temp
        val lmChallengeResponse = hmacMd5(ntlmV2Hash, challenge.serverChallenge + clientNonce) + clientNonce

        val domainBytes = domain.toByteArray(Charsets.UTF_16LE)
        val userBytes = username.toByteArray(Charsets.UTF_16LE)
        val workstationBytes = "OPENFILMLY".toByteArray(Charsets.UTF_16LE)

        val flags = NEGOTIATE_UNICODE or REQUEST_TARGET or NEGOTIATE_NTLM or
            NEGOTIATE_ALWAYS_SIGN or NEGOTIATE_EXTENDED_SECURITY or NEGOTIATE_TARGET_INFO or
            NEGOTIATE_128 or NEGOTIATE_56

        var payloadCursor = 72
        val header = ByteBuffer.allocate(72).order(ByteOrder.LITTLE_ENDIAN)
        header.put(signature)
        header.putInt(3)

        fun writeSecBuf(len: Int) {
            header.putShort(len.toShort())
            header.putShort(len.toShort())
            header.putInt(payloadCursor)
            payloadCursor += len
        }

        writeSecBuf(lmChallengeResponse.size)
        writeSecBuf(ntChallengeResponse.size)
        writeSecBuf(domainBytes.size)
        writeSecBuf(userBytes.size)
        writeSecBuf(workstationBytes.size)
        writeSecBuf(0) // EncryptedRandomSessionKey
        header.putInt(flags)
        header.putLong(0) // Version

        return ByteArrayOutputStream().apply {
            write(header.array())
            write(lmChallengeResponse)
            write(ntChallengeResponse)
            write(domainBytes)
            write(userBytes)
            write(workstationBytes)
        }.toByteArray()
    }

    private fun findNtlmSspOffset(data: ByteArray): Int? {
        for (i in 0..(data.size - signature.size)) {
            var matched = true
            for (j in signature.indices) {
                if (data[i + j] != signature[j]) {
                    matched = false
                    break
                }
            }
            if (matched) return i
        }
        return null
    }

    private fun hmacMd5(key: ByteArray, msg: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacMD5")
        mac.init(SecretKeySpec(key, "HmacMD5"))
        return mac.doFinal(msg)
    }
}

// MARK: - SMB2 数据包编解码器

data class SmbConfig(
    val host: String,
    val port: Int = 445,
    val username: String = "guest",
    val password: String = "",
    val domain: String = "",
    val share: String = ""
)

data class SmbFileEntry(
    val name: String,
    val path: String,
    val share: String,
    val isDirectory: Boolean,
    val sizeBytes: Long = 0L
) {
    val id: String get() = path
}

data class Smb2Header(
    val command: Short,
    val creditCharge: Short = 0,
    val credits: Short = 32,
    val flags: Int = 0,
    val messageId: Long = 0L,
    val treeId: Int = 0,
    val sessionId: Long = 0L,
    val status: Int = 0
) {
    fun encode(): ByteArray {
        val bb = ByteBuffer.allocate(SIZE).order(ByteOrder.LITTLE_ENDIAN)
        bb.put(MAGIC)
        bb.putShort(SIZE.toShort())
        bb.putShort(creditCharge)
        bb.putInt(status)
        bb.putShort(command)
        bb.putShort(credits)
        bb.putInt(flags)
        bb.putInt(0) // NextCommand
        bb.putLong(messageId)
        bb.putInt(0) // Reserved
        bb.putInt(treeId)
        bb.putLong(sessionId)
        bb.put(ByteArray(16)) // Signature
        return bb.array()
    }

    companion object {
        const val SIZE = 64
        val MAGIC = byteArrayOf(0xFE.toByte(), 0x53, 0x4D, 0x42)

        const val CMD_NEGOTIATE: Short = 0x0000
        const val CMD_SESSION_SETUP: Short = 0x0001
        const val CMD_TREE_CONNECT: Short = 0x0003
        const val CMD_CREATE: Short = 0x0005
        const val CMD_CLOSE: Short = 0x0006
        const val CMD_READ: Short = 0x0008
        const val CMD_QUERY_DIRECTORY: Short = 0x000E

        const val STATUS_PENDING = 0x00000103
        const val STATUS_MORE_PROCESSING_REQUIRED = 0xC0000016.toInt()
        const val STATUS_NO_MORE_FILES = 0x80000006.toInt()
        const val STATUS_LOGON_FAILURE = 0xC000006D.toInt()

        fun decode(data: ByteArray): Smb2Header? {
            if (data.size < SIZE) return null
            for (i in 0..3) if (data[i] != MAGIC[i]) return null
            val bb = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
            return Smb2Header(
                command = bb.getShort(12),
                creditCharge = bb.getShort(6),
                credits = bb.getShort(14),
                flags = bb.getInt(16),
                messageId = bb.getLong(24),
                treeId = bb.getInt(36),
                sessionId = bb.getLong(40),
                status = bb.getInt(8)
            )
        }

        fun wrapNetBios(smbPayload: ByteArray): ByteArray {
            val len = smbPayload.size
            val out = ByteArray(4 + len)
            out[0] = 0
            out[1] = ((len ushr 16) and 0xFF).toByte()
            out[2] = ((len ushr 8) and 0xFF).toByte()
            out[3] = (len and 0xFF).toByte()
            System.arraycopy(smbPayload, 0, out, 4, len)
            return out
        }

        fun netBiosLength(header4: ByteArray): Int {
            if (header4.size < 4) return 0
            return ((header4[1].toInt() and 0xFF) shl 16) or
                ((header4[2].toInt() and 0xFF) shl 8) or
                (header4[3].toInt() and 0xFF)
        }

        fun buildNegotiatePacket(messageId: Long = 0L): ByteArray {
            val header = Smb2Header(CMD_NEGOTIATE, creditCharge = 0, credits = 32, messageId = messageId).encode()
            val body = ByteBuffer.allocate(40).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(36) // StructureSize
            body.putShort(2)  // DialectCount
            body.putShort(1)  // SecurityMode
            body.putShort(0)  // Reserved
            body.putInt(0)    // Capabilities
            body.put(ByteArray(16) { 0x42 }) // ClientGuid
            body.putLong(0L)  // ClientStartTime
            body.putShort(0x0202) // SMB 2.0.2
            body.putShort(0x0210) // SMB 2.1
            return header + body.array()
        }

        fun buildSessionSetupPacket(token: ByteArray, sessionId: Long, messageId: Long): ByteArray {
            val header = Smb2Header(
                CMD_SESSION_SETUP,
                creditCharge = 0,
                credits = 32,
                messageId = messageId,
                sessionId = sessionId
            ).encode()
            val body = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(25) // StructureSize
            body.put(0)       // Flags
            body.put(1)       // SecurityMode
            body.putInt(0)    // Capabilities
            body.putInt(0)    // Channel
            body.putShort((SIZE + 24).toShort())
            body.putShort(token.size.toShort())
            body.putLong(0L)  // PreviousSessionId
            return header + body.array() + token
        }

        fun extractSecurityBuffer(response: ByteArray): ByteArray {
            if (response.size < SIZE + 8) return ByteArray(0)
            val bb = ByteBuffer.wrap(response).order(ByteOrder.LITTLE_ENDIAN)
            val off = bb.getShort(SIZE + 4).toInt() and 0xFFFF
            val len = bb.getShort(SIZE + 6).toInt() and 0xFFFF
            if (off < SIZE || len <= 0 || off + len > response.size) return ByteArray(0)
            return response.copyOfRange(off, off + len)
        }

        fun buildTreeConnectPacket(uncPath: String, sessionId: Long, messageId: Long): ByteArray {
            val pathBytes = uncPath.toByteArray(Charsets.UTF_16LE)
            val header = Smb2Header(
                CMD_TREE_CONNECT,
                creditCharge = 1,
                credits = 32,
                messageId = messageId,
                sessionId = sessionId
            ).encode()
            val body = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(9)
            body.putShort(0)
            body.putShort((SIZE + 8).toShort())
            body.putShort(pathBytes.size.toShort())
            return header + body.array() + pathBytes
        }

        fun buildCreatePacket(
            relativeBackslashPath: String,
            isDirectory: Boolean,
            treeId: Int,
            sessionId: Long,
            messageId: Long
        ): ByteArray {
            val nameBytes = if (relativeBackslashPath.isEmpty()) {
                byteArrayOf(0, 0)
            } else {
                relativeBackslashPath.toByteArray(Charsets.UTF_16LE)
            }
            val header = Smb2Header(
                CMD_CREATE,
                creditCharge = 1,
                credits = 32,
                messageId = messageId,
                treeId = treeId,
                sessionId = sessionId
            ).encode()
            val body = ByteBuffer.allocate(56).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(57)
            body.put(0) // SecurityFlags
            body.put(0) // RequestedOplockLevel
            body.putInt(2) // Impersonation
            body.putLong(0L)
            body.putLong(0L)
            body.putInt(if (isDirectory) 0x00100081 else 0x00120089) // DesiredAccess
            body.putInt(if (isDirectory) 0x00000010 else 0x00000080) // FileAttributes
            body.putInt(0x00000007) // ShareAccess
            body.putInt(0x00000001) // FILE_OPEN
            body.putInt(if (isDirectory) 0x00000001 else 0x00000040) // CreateOptions
            body.putShort((SIZE + 56).toShort())
            body.putShort(if (relativeBackslashPath.isEmpty()) 0 else nameBytes.size.toShort())
            body.putInt(0)
            body.putInt(0)
            return header + body.array() + nameBytes
        }

        fun buildQueryDirectoryPacket(
            fileId: ByteArray,
            restart: Boolean,
            treeId: Int,
            sessionId: Long,
            messageId: Long,
            outputBufferLength: Int = 65_536
        ): ByteArray {
            val patternBytes = "*".toByteArray(Charsets.UTF_16LE)
            val header = Smb2Header(
                CMD_QUERY_DIRECTORY,
                creditCharge = 1,
                credits = 32,
                messageId = messageId,
                treeId = treeId,
                sessionId = sessionId
            ).encode()
            val body = ByteBuffer.allocate(32).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(33)
            body.put(37) // FileIdBothDirectoryInformation
            body.put(if (restart) 1 else 0)
            body.putInt(0)
            body.put(paddedFileId(fileId))
            body.putShort((SIZE + 32).toShort())
            body.putShort(patternBytes.size.toShort())
            body.putInt(outputBufferLength)
            return header + body.array() + patternBytes
        }

        fun parseDirectoryEntries(
            response: ByteArray,
            shareName: String,
            parentRelativePath: String
        ): List<SmbFileEntry> {
            if (response.size < SIZE + 8) return emptyList()
            val bb = ByteBuffer.wrap(response).order(ByteOrder.LITTLE_ENDIAN)
            val bufOffset = bb.getShort(SIZE + 2).toInt() and 0xFFFF
            val bufLength = bb.getInt(SIZE + 4)
            if (bufOffset < SIZE || bufLength <= 0 || bufOffset + bufLength > response.size) return emptyList()

            val out = mutableListOf<SmbFileEntry>()
            var cursor = bufOffset
            val endBound = bufOffset + bufLength
            while (cursor + 104 <= endBound) {
                val nextOffset = bb.getInt(cursor)
                val endOfFile = bb.getLong(cursor + 40)
                val attrs = bb.getInt(cursor + 56)
                val nameLen = bb.getInt(cursor + 60)
                val nameStart = cursor + 104
                if (nameLen > 0 && nameStart + nameLen <= endBound) {
                    val name = String(response, nameStart, nameLen, Charsets.UTF_16LE)
                    if (name != "." && name != "..") {
                        val isDir = (attrs and 0x00000010) != 0
                        val joinedRel = if (parentRelativePath.isEmpty()) name else "$parentRelativePath/$name"
                        val fullPath = "/$shareName/$joinedRel"
                        out += SmbFileEntry(
                            name = name,
                            path = fullPath,
                            share = shareName,
                            isDirectory = isDir,
                            sizeBytes = if (isDir) 0L else maxOf(0L, endOfFile)
                        )
                    }
                }
                if (nextOffset == 0) break
                cursor += nextOffset
            }
            return out
        }

        fun buildReadPacket(
            fileId: ByteArray,
            offset: Long,
            length: Int,
            multiCredit: Boolean,
            treeId: Int,
            sessionId: Long,
            messageId: Long
        ): ByteArray {
            val charge = if (multiCredit) maxOf(1, (length + 65_535) / 65_536).toShort() else 0
            val credits = maxOf(charge.toInt(), 32).toShort()
            val header = Smb2Header(
                CMD_READ,
                creditCharge = charge,
                credits = credits,
                messageId = messageId,
                treeId = treeId,
                sessionId = sessionId
            ).encode()
            val body = ByteBuffer.allocate(49).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(49)
            body.put(0x50) // Padding
            body.put(0)
            body.putInt(length)
            body.putLong(offset)
            body.put(paddedFileId(fileId))
            body.putInt(0)
            body.putInt(0)
            body.putInt(0)
            body.putShort(0)
            body.putShort(0)
            body.put(0)
            return header + body.array()
        }

        fun parseReadPayload(response: ByteArray): ByteArray {
            if (response.size < SIZE + 16) return ByteArray(0)
            val bb = ByteBuffer.wrap(response).order(ByteOrder.LITTLE_ENDIAN)
            val dataOffset = response[SIZE + 2].toInt() and 0xFF
            val dataLength = bb.getInt(SIZE + 4)
            if (dataOffset < SIZE || dataLength <= 0 || dataOffset + dataLength > response.size) {
                return ByteArray(0)
            }
            return response.copyOfRange(dataOffset, dataOffset + dataLength)
        }

        fun buildClosePacket(
            fileId: ByteArray,
            treeId: Int,
            sessionId: Long,
            messageId: Long
        ): ByteArray {
            val header = Smb2Header(
                CMD_CLOSE,
                creditCharge = 1,
                credits = 32,
                messageId = messageId,
                treeId = treeId,
                sessionId = sessionId
            ).encode()
            val body = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN)
            body.putShort(24)
            body.putShort(0)
            body.putInt(0)
            body.put(paddedFileId(fileId))
            return header + body.array()
        }

        private fun paddedFileId(raw: ByteArray): ByteArray {
            if (raw.size == 16) return raw
            return raw.copyOf(16)
        }
    }
}

// MARK: - 网络 SMB2 会话实现

private data class CachedOpenFile(
    val shareKey: String,
    val subpath: String,
    val treeId: Int,
    val fileId: ByteArray,
    val sizeBytes: Long
)

class NetworkSmb2Session(private val config: SmbConfig) {
    private val ioMutex = Mutex()
    private var socket: Socket? = null
    private var input: BufferedInputStream? = null
    private var output: OutputStream? = null
    private var sessionId: Long = 0L
    private var messageId: Long = 0L
    private var supportsMultiCredit: Boolean = false
    private var maxReadSize: Int = 65_536
    private val connectedTrees = mutableMapOf<String, Int>()
    private var cachedFile: CachedOpenFile? = null

    suspend fun connect() = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            connectLocked()
        }
    }

    suspend fun close() = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            closeLocked()
        }
    }

    suspend fun fileSize(path: String): Long = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            runWithReconnect {
                openFileCachedLocked(path).sizeBytes
            }
        }
    }

    suspend fun readRange(path: String, startInclusive: Long, endInclusive: Long): ByteArray = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            runWithReconnect {
                val entry = openFileCachedLocked(path)
                val safeStart = maxOf(0L, startInclusive)
                val safeEnd = minOf(entry.sizeBytes - 1L, endInclusive)
                if (entry.sizeBytes <= 0L || safeEnd < safeStart) return@runWithReconnect ByteArray(0)

                val totalWanted = (safeEnd - safeStart + 1L).toInt()
                val chunkMax = minOf(maxReadSize, 1_048_576)
                val out = ByteArrayOutputStream(totalWanted)
                var cursor = safeStart
                while (cursor <= safeEnd) {
                    val reqLen = minOf(chunkMax.toLong(), safeEnd - cursor + 1L).toInt()
                    val readPkt = Smb2Header.buildReadPacket(
                        fileId = entry.fileId,
                        offset = cursor,
                        length = reqLen,
                        multiCredit = supportsMultiCredit,
                        treeId = entry.treeId,
                        sessionId = sessionId,
                        messageId = nextMessageId()
                    )
                    val resp = sendAndReceiveLocked(readPkt)
                    val header = Smb2Header.decode(resp) ?: break
                    if (header.status != 0) break
                    val payload = Smb2Header.parseReadPayload(resp)
                    if (payload.isEmpty()) break
                    out.write(payload)
                    cursor += payload.size.toLong()
                }
                out.toByteArray()
            }
        }
    }

    suspend fun listDirectory(path: String): List<SmbFileEntry> = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            runWithReconnect {
                val (shareName, subpath) = SmbService.splitShareAndSubpath(path, config.share)
                if (shareName.isBlank()) return@runWithReconnect emptyList()
                val treeId = ensureTreeConnectedLocked(shareName)
                val backslash = subpath.replace("/", "\\")
                val createPkt = Smb2Header.buildCreatePacket(
                    relativeBackslashPath = backslash,
                    isDirectory = true,
                    treeId = treeId,
                    sessionId = sessionId,
                    messageId = nextMessageId()
                )
                val createResp = sendAndReceiveLocked(createPkt)
                val hdr = Smb2Header.decode(createResp) ?: return@runWithReconnect emptyList()
                if (hdr.status != 0 || createResp.size < Smb2Header.SIZE + 80) return@runWithReconnect emptyList()
                val dirId = createResp.copyOfRange(Smb2Header.SIZE + 64, Smb2Header.SIZE + 80)

                val all = mutableListOf<SmbFileEntry>()
                try {
                    var restart = true
                    while (true) {
                        val qdPkt = Smb2Header.buildQueryDirectoryPacket(
                            fileId = dirId,
                            restart = restart,
                            treeId = treeId,
                            sessionId = sessionId,
                            messageId = nextMessageId()
                        )
                        val qdResp = sendAndReceiveLocked(qdPkt)
                        val qHdr = Smb2Header.decode(qdResp) ?: break
                        if (qHdr.status == Smb2Header.STATUS_NO_MORE_FILES) break
                        if (qHdr.status != 0) break
                        val batch = Smb2Header.parseDirectoryEntries(qdResp, shareName, subpath)
                        if (batch.isEmpty()) break
                        all += batch
                        restart = false
                    }
                } finally {
                    closeHandleQuietly(dirId, treeId)
                }
                all.sortedWith(compareBy<SmbFileEntry> { !it.isDirectory }.thenBy { it.name.lowercase(Locale.ROOT) })
            }
        }
    }

    private fun <T> runWithReconnect(block: () -> T): T {
        return try {
            if (socket == null || socket?.isClosed == true) {
                connectLocked()
            }
            block()
        } catch (first: Exception) {
            closeLocked()
            connectLocked()
            block()
        }
    }

    private fun connectLocked() {
        closeLocked()
        val s = Socket()
        s.soTimeout = 15_000
        s.connect(InetSocketAddress(config.host, config.port), 6_000)
        socket = s
        input = BufferedInputStream(s.getInputStream())
        output = s.getOutputStream()
        sessionId = 0L
        messageId = 0L

        val negResp = sendAndReceiveLocked(Smb2Header.buildNegotiatePacket(nextMessageId()))
        val negHdr = Smb2Header.decode(negResp) ?: error("无效 SMB2 Negotiate 响应")
        if (negHdr.status != 0 || negResp.size < Smb2Header.SIZE + 64) {
            error("SMB2 握手失败: status=0x${negHdr.status.toString(16)}")
        }
        val bb = ByteBuffer.wrap(negResp).order(ByteOrder.LITTLE_ENDIAN)
        val dialect = bb.getShort(Smb2Header.SIZE + 4).toInt() and 0xFFFF
        val serverMaxRead = bb.getInt(Smb2Header.SIZE + 32)
        supportsMultiCredit = dialect >= 0x0210
        maxReadSize = if (supportsMultiCredit && serverMaxRead > 65_536) {
            minOf(serverMaxRead, 1_048_576)
        } else {
            65_536
        }

        val type1 = NtlmV2Codec.buildNegotiateMessage()
        val setup1Resp = sendAndReceiveLocked(Smb2Header.buildSessionSetupPacket(type1, 0L, nextMessageId()))
        val h1 = Smb2Header.decode(setup1Resp) ?: error("无效 SMB2 SessionSetup1 响应")
        sessionId = h1.sessionId
        if (h1.status == Smb2Header.STATUS_MORE_PROCESSING_REQUIRED) {
            val secBuf = Smb2Header.extractSecurityBuffer(setup1Resp)
            val challenge = NtlmV2Codec.parseChallengeMessage(secBuf) ?: error("无法解析 NTLMv2 Challenge")
            val type3 = NtlmV2Codec.buildAuthenticateMessage(
                username = config.username,
                domain = config.domain,
                password = config.password,
                challenge = challenge
            )
            val setup2Resp = sendAndReceiveLocked(Smb2Header.buildSessionSetupPacket(type3, sessionId, nextMessageId()))
            val h2 = Smb2Header.decode(setup2Resp) ?: error("无效 SMB2 SessionSetup2 响应")
            if (h2.status != 0) error("SMB NTLMv2 认证失败 (status=0x${h2.status.toString(16)})")
            sessionId = h2.sessionId
        } else if (h1.status != 0) {
            error("SMB 登录失败 (status=0x${h1.status.toString(16)})")
        }
    }

    private fun closeLocked() {
        cachedFile?.let {
            runCatching { closeHandleQuietly(it.fileId, it.treeId) }
        }
        cachedFile = null
        connectedTrees.clear()
        runCatching { socket?.close() }
        socket = null
        input = null
        output = null
    }

    private fun ensureTreeConnectedLocked(shareName: String): Int {
        val key = shareName.lowercase(Locale.ROOT)
        connectedTrees[key]?.let { return it }
        val unc = "\\\\${config.host}\\$shareName"
        val resp = sendAndReceiveLocked(Smb2Header.buildTreeConnectPacket(unc, sessionId, nextMessageId()))
        val hdr = Smb2Header.decode(resp) ?: error("无效 TreeConnect 响应")
        if (hdr.status != 0) error("无法挂载共享目录 $shareName")
        connectedTrees[key] = hdr.treeId
        return hdr.treeId
    }

    private fun openFileCachedLocked(path: String): CachedOpenFile {
        val (shareName, subpath) = SmbService.splitShareAndSubpath(path, config.share)
        if (shareName.isBlank() || subpath.isBlank()) error("无效 SMB 文件路径: $path")
        val shareKey = shareName.lowercase(Locale.ROOT)
        cachedFile?.let {
            if (it.shareKey == shareKey && it.subpath == subpath) return it
            closeHandleQuietly(it.fileId, it.treeId)
            cachedFile = null
        }

        val treeId = ensureTreeConnectedLocked(shareName)
        val backslash = subpath.replace("/", "\\")
        val resp = sendAndReceiveLocked(
            Smb2Header.buildCreatePacket(backslash, isDirectory = false, treeId = treeId, sessionId = sessionId, messageId = nextMessageId())
        )
        val hdr = Smb2Header.decode(resp) ?: error("无效 CREATE 响应")
        if (hdr.status != 0 || resp.size < Smb2Header.SIZE + 80) error("SMB 文件不存在: $path")
        val eof = ByteBuffer.wrap(resp).order(ByteOrder.LITTLE_ENDIAN).getLong(Smb2Header.SIZE + 48)
        val fileId = resp.copyOfRange(Smb2Header.SIZE + 64, Smb2Header.SIZE + 80)
        return CachedOpenFile(shareKey, subpath, treeId, fileId, maxOf(0L, eof)).also {
            cachedFile = it
        }
    }

    private fun closeHandleQuietly(fileId: ByteArray, treeId: Int) {
        if (socket == null || socket?.isClosed == true) return
        runCatching {
            sendAndReceiveLocked(Smb2Header.buildClosePacket(fileId, treeId, sessionId, nextMessageId()))
        }
    }

    private fun sendAndReceiveLocked(payload: ByteArray): ByteArray {
        val out = output ?: error("SMB 未连接")
        val inp = input ?: error("SMB 未连接")
        out.write(Smb2Header.wrapNetBios(payload))
        out.flush()

        while (true) {
            val lenHdr = readExact(inp, 4)
            val len = Smb2Header.netBiosLength(lenHdr)
            if (len <= 0) return ByteArray(0)
            val frame = readExact(inp, len)
            val hdr = Smb2Header.decode(frame)
            if (hdr != null && hdr.status == Smb2Header.STATUS_PENDING && (hdr.flags and 0x2) != 0) {
                continue
            }
            return frame
        }
    }

    private fun readExact(inp: InputStream, count: Int): ByteArray {
        val buf = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = inp.read(buf, offset, count - offset)
            if (read < 0) error("SMB Socket 提前断开")
            offset += read
        }
        return buf
    }

    private fun nextMessageId(): Long {
        val id = messageId
        messageId += 1L
        return id
    }
}

// MARK: - RangeSource 适配

class SmbRangeSource(
    private val smbService: SmbService,
    private val path: String,
    override val contentType: String = "video/x-matroska"
) : RangeSource {
    @Volatile
    private var cachedLength: Long = -1L

    override val contentLength: Long
        get() {
            if (cachedLength >= 0L) return cachedLength
            val computed = kotlinx.coroutines.runBlocking {
                runCatching { smbService.length(path) }.getOrDefault(0L)
            }
            cachedLength = computed
            return computed
        }

    override suspend fun readRange(startInclusive: Long, endInclusive: Long): ByteArray {
        return smbService.readRange(path, startInclusive, endInclusive)
    }
}

// MARK: - SmbService 统一门面（完全兼容既有 parseTarget / buildSmbUri / testTcpReachability）

data class SmbTarget(
    val host: String,
    val port: Int,
    val share: String,
    val subPath: String,
    val domain: String,
    val username: String
)

class SmbService {
    @Volatile
    private var session: NetworkSmb2Session? = null

    @Volatile
    var currentConfig: SmbConfig? = null
        private set

    val isConnected: Boolean get() = session != null

    suspend fun connect(config: SmbConfig) {
        disconnect()
        val s = NetworkSmb2Session(config)
        s.connect()
        session = s
        currentConfig = config
    }

    suspend fun disconnect() {
        session?.close()
        session = null
    }

    suspend fun listDirectory(path: String): List<SmbFileEntry> {
        val s = session ?: error("SMB 尚未连接")
        return s.listDirectory(path)
    }

    suspend fun length(path: String): Long {
        val s = session ?: error("SMB 尚未连接")
        return s.fileSize(path)
    }

    suspend fun readRange(path: String, startInclusive: Long, endInclusive: Long): ByteArray {
        val s = session ?: error("SMB 尚未连接")
        return s.readRange(path, startInclusive, endInclusive)
    }

    fun parseTarget(source: ResourceSource): SmbTarget {
        val cleanedHost = source.endpoint
            .removePrefix("smb://")
            .substringBefore('/')
            .substringBefore(':')
            .trim()
        val portInt = source.port.trim().toIntOrNull() ?: 0
        val effectivePort = if (portInt > 0) portInt else 445

        val rawPath = source.path.trim('/')
        val share = rawPath.substringBefore('/').trim()
        val subPath = if (rawPath.contains('/')) rawPath.substringAfter('/') else ""

        return SmbTarget(
            host = cleanedHost,
            port = effectivePort,
            share = share,
            subPath = subPath,
            domain = source.domain.ifBlank { "WORKGROUP" },
            username = source.username
        )
    }

    fun buildSmbUri(source: ResourceSource, relativeFilePath: String = ""): String {
        val target = parseTarget(source)
        val auth = if (target.username.isNotBlank()) {
            val userPart = if (source.domain.isNotBlank()) "${source.domain};${target.username}" else target.username
            "$userPart@"
        } else ""
        val segments = listOf(target.share, target.subPath, relativeFilePath.trim('/'))
            .filter { it.isNotBlank() }
            .joinToString("/")
        return "smb://$auth${target.host}:${target.port}/$segments"
    }

    suspend fun testTcpReachability(host: String, port: Int = 445, timeoutMs: Int = 3000): Boolean =
        withContext(Dispatchers.IO) {
            if (host.isBlank()) return@withContext false
            runCatching {
                Socket().use { socket ->
                    socket.connect(InetSocketAddress(host, port), timeoutMs)
                    socket.isConnected
                }
            }.getOrDefault(false)
        }

    companion object {
        fun normalizePlayPath(raw: String): String {
            var clean = raw.trim()
            if (clean.isEmpty()) return ""
            if (clean.lowercase(Locale.ROOT).startsWith("smb://")) {
                clean = clean.replace(Regex("(?i)^smb://[^/]*"), "")
            }
            clean = clean.replace("\\", "/")
            if (!clean.startsWith("/")) clean = "/$clean"
            return clean
        }

        fun splitShareAndSubpath(rawPath: String, defaultShare: String = ""): Pair<String, String> {
            val clean = normalizePlayPath(rawPath)
            val cleanDefault = defaultShare.trim('/', ' ')
            val parts = clean.split('/').filter { it.isNotEmpty() }
            if (parts.isEmpty()) return cleanDefault to ""
            if (cleanDefault.isNotEmpty() && !parts[0].equals(cleanDefault, ignoreCase = true)) {
                return cleanDefault to parts.joinToString("/")
            }
            return parts[0] to parts.drop(1).joinToString("/")
        }
    }
}
