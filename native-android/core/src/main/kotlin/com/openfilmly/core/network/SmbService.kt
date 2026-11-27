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

// MARK: - 错误模型

/**
 * SMB 访问错误（消息均为可直接展示给用户的中文）。
 *
 * 继承 [java.io.IOException]：旧调用方按通用异常 `runCatching` / `catch (e: Exception)` 处理不受影响。
 */
sealed class SmbServiceException(message: String, cause: Throwable? = null) : java.io.IOException(message, cause) {
    class NotConnected : SmbServiceException("尚未连接到 SMB 服务器")
    class ConnectionFailed(val detail: String, cause: Throwable? = null) :
        SmbServiceException("SMB 连接失败：$detail", cause)
    class AuthenticationFailed : SmbServiceException("SMB 认证失败，请检查用户名或密码")
    class AccessDenied(val path: String) : SmbServiceException("没有权限访问 SMB 共享：$path，请检查该账号的共享权限")
    class FileNotFound(val path: String) : SmbServiceException("找不到 SMB 文件：$path")
}

/** 可注入的 SMB 会话抽象：生产环境是 [NetworkSmb2Session]，单测可用内存桩。 */
interface SmbClientSession {
    suspend fun close()
    suspend fun listShares(): List<SmbFileEntry>
    suspend fun listDirectory(path: String): List<SmbFileEntry>
    suspend fun fileSize(path: String): Long
    suspend fun readRange(path: String, startInclusive: Long, endInclusive: Long): ByteArray
}

// MARK: - 网络 SMB2 会话实现

private data class CachedOpenFile(
    val shareKey: String,
    val subpath: String,
    val treeId: Int,
    val fileId: ByteArray,
    val sizeBytes: Long
)

/**
 * 生产级 SMB2 客户端会话（阻塞 Socket + 协程互斥锁串行化请求-响应往返）。
 *
 * 与 Swift `NetworkSmb2Session` 的最终实现保持一致，修掉了旧版的三个播放链路问题：
 * 1. SMB 2.1 多 credit 读取后 MessageId 只前进 1（应前进 CreditCharge）——真实 NAS（Samba）会直接断开 TCP，
 *    每读 512KB 就整套重连一次；
 * 2. 建连 / 读写没有可感知的超时与中文错误，NAS 不可达时起播一直转圈；
 * 3. 路径首段不等于默认共享就强行拼到默认共享下，同一会话先后播放两个共享上的影片必然 404。
 */
/** SMB 会话的各级超时（毫秒）。默认值面向真实 NAS；单测可缩短。 */
data class SmbTimeouts(
    /** TCP 建连总超时。 */
    val connectMs: Int = NetworkSmb2Session.CONNECT_TIMEOUT_MS,
    /** 握手阶段单次往返超时。 */
    val handshakeMs: Int = NetworkSmb2Session.HANDSHAKE_TIMEOUT_MS,
    /** 握手完成后单次请求-响应往返超时。 */
    val roundTripMs: Int = NetworkSmb2Session.ROUND_TRIP_TIMEOUT_MS
)

class NetworkSmb2Session(
    private val config: SmbConfig,
    private val timeouts: SmbTimeouts = SmbTimeouts()
) : SmbClientSession {
    companion object {
        /** TCP 建连总超时。 */
        const val CONNECT_TIMEOUT_MS = 10_000

        /** 握手阶段单次往返超时（NAS 已可达，握手不该慢）。 */
        const val HANDSHAKE_TIMEOUT_MS = 12_000

        /**
         * 单次请求-响应往返的最长等待时间。NAS 休眠盘唤醒通常在 10–20 秒内完成；
         * 超时后断开连接走「重连 + 重试一次」，而不是让播放器永远卡在缓冲。
         */
        const val ROUND_TRIP_TIMEOUT_MS = 30_000

        /** 主机名解析超时（纯 IP 不走 DNS）。 */
        const val DNS_TIMEOUT_MS = 8_000L

        /** 多 credit 单次读取上限（每 64KB 消耗 1 个 credit）。 */
        const val MAX_MULTI_CREDIT_READ = 524_288

        private const val STATUS_END_OF_FILE = 0xC0000011.toInt()
        private const val STATUS_ACCESS_DENIED = 0xC0000022.toInt()
        private const val STATUS_NETWORK_ACCESS_DENIED = 0xC00000CA.toInt()
        private const val STATUS_ACCOUNT_RESTRICTION = 0xC000006E.toInt()
        private const val STATUS_PASSWORD_EXPIRED = 0xC0000071.toInt()
        private const val STATUS_ACCOUNT_DISABLED = 0xC0000072.toInt()

        private val dnsExecutor = java.util.concurrent.Executors.newCachedThreadPool { runnable ->
            Thread(runnable, "filmly-smb-dns").apply { isDaemon = true }
        }

        private fun isAuthStatus(status: Int): Boolean =
            status == Smb2Header.STATUS_LOGON_FAILURE || status == STATUS_ACCOUNT_RESTRICTION ||
                status == STATUS_PASSWORD_EXPIRED || status == STATUS_ACCOUNT_DISABLED

        private fun isAccessDenied(status: Int): Boolean =
            status == STATUS_ACCESS_DENIED || status == STATUS_NETWORK_ACCESS_DENIED

        private fun le16(data: ByteArray, offset: Int): Int =
            (data[offset].toInt() and 0xFF) or ((data[offset + 1].toInt() and 0xFF) shl 8)
    }

    private val ioMutex = Mutex()

    @Volatile
    private var socket: Socket? = null
    private var input: BufferedInputStream? = null
    private var output: OutputStream? = null
    private var sessionId: Long = 0L
    private var messageId: Long = 0L
    private var negotiatedDialect: Int = 0x0202
    private var maxReadSize: Int = 65_536

    /** 服务端已授予、尚未消耗的 credit 数（SMB 2.1+ 的多 credit 大块读取必须在额度内）。 */
    private var availableCredits: Int = 1
    private val connectedTrees = mutableMapOf<String, Int>()

    /** 已确认不存在的共享名（小写），避免每次读取都重复探测。 */
    private val unavailableShares = mutableSetOf<String>()
    private var cachedFile: CachedOpenFile? = null

    /** 会话已被显式关闭：进行中的读取不要再自动重连。 */
    @Volatile
    private var closed = false

    suspend fun connect() = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            connectLocked()
        }
    }

    override suspend fun close() {
        // 先直接关 Socket 打断可能正阻塞在读取上的请求，再排队做清理。
        closed = true
        runCatching { socket?.close() }
        withContext(Dispatchers.IO) {
            ioMutex.withLock {
                closeLocked(graceful = false)
            }
        }
    }

    override suspend fun fileSize(path: String): Long = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            runWithReconnect {
                openFileCachedLocked(path).sizeBytes
            }
        }
    }

    override suspend fun readRange(path: String, startInclusive: Long, endInclusive: Long): ByteArray {
        if (startInclusive < 0L || endInclusive < startInclusive) return ByteArray(0)
        return withContext(Dispatchers.IO) {
            ioMutex.withLock {
                runWithReconnect {
                    val entry = openFileCachedLocked(path)
                    if (entry.sizeBytes <= 0L || startInclusive >= entry.sizeBytes) return@runWithReconnect ByteArray(0)
                    val safeEnd = minOf(entry.sizeBytes - 1L, endInclusive)
                    val totalWanted = (safeEnd - startInclusive + 1L).toInt()
                    if (totalWanted <= 0) return@runWithReconnect ByteArray(0)

                    val multiCredit = negotiatedDialect >= 0x0210
                    val perReadCap = if (multiCredit) minOf(maxReadSize, MAX_MULTI_CREDIT_READ) else minOf(maxReadSize, 65_536)
                    val out = ByteArrayOutputStream(totalWanted)
                    var cursor = startInclusive
                    while (out.size() < totalWanted) {
                        val remaining = totalWanted - out.size()
                        // 多 credit 读取不能超过服务端当前授予的额度（每 64KB 消耗 1 个 credit）。
                        val affordable = if (multiCredit) maxOf(1, availableCredits).toLong() * 65_536L else 65_536L
                        val reqLen = minOf(remaining.toLong(), perReadCap.toLong(), affordable).toInt()
                        val readPkt = Smb2Header.buildReadPacket(
                            fileId = entry.fileId,
                            offset = cursor,
                            length = reqLen,
                            multiCredit = multiCredit,
                            treeId = entry.treeId,
                            sessionId = sessionId,
                            messageId = nextMessageId()
                        )
                        val resp = sendAndReceiveLocked(readPkt)
                        val header = Smb2Header.decode(resp)
                            ?: throw SmbServiceException.ConnectionFailed("无效 SMB2 READ 响应头")
                        if (header.status == STATUS_END_OF_FILE) break
                        if (header.status != 0) {
                            throw SmbServiceException.ConnectionFailed(
                                "SMB2 READ 错误 (0x%08X)".format(Locale.ROOT, header.status)
                            )
                        }
                        val payload = Smb2Header.parseReadPayload(resp)
                        if (payload.isEmpty()) break
                        out.write(payload)
                        cursor += payload.size.toLong()
                    }
                    out.toByteArray()
                }
            }
        }
    }

    /** 探测常见共享名并返回可访问的共享列表（SMB2 没有免 RPC 的共享枚举）。 */
    override suspend fun listShares(): List<SmbFileEntry> = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            runWithReconnect { discoverSharesLocked() }
        }
    }

    override suspend fun listDirectory(path: String): List<SmbFileEntry> = withContext(Dispatchers.IO) {
        ioMutex.withLock {
            runWithReconnect {
                val (shareName, subpath) = resolveShareLocked(path)
                if (shareName.isBlank()) return@runWithReconnect discoverSharesLocked()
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
                val hdr = Smb2Header.decode(createResp)
                    ?: throw SmbServiceException.ConnectionFailed("无效 SMB2 CREATE 响应")
                if (isAccessDenied(hdr.status)) throw SmbServiceException.AccessDenied(path)
                if (hdr.status != 0 || createResp.size < Smb2Header.SIZE + 80) {
                    throw SmbServiceException.FileNotFound(path)
                }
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

    private fun discoverSharesLocked(): List<SmbFileEntry> {
        val candidates = mutableListOf<String>()
        val seen = mutableSetOf<String>()
        val cleanConfigShare = config.share.trim('/', ' ')
        if (cleanConfigShare.isNotEmpty() && seen.add(cleanConfigShare.lowercase(Locale.ROOT))) {
            candidates += cleanConfigShare
        }
        for (name in SmbService.commonShareNames) {
            if (seen.add(name.lowercase(Locale.ROOT))) candidates += name
        }
        val discovered = mutableListOf<SmbFileEntry>()
        for (candidate in candidates) {
            val ok = try {
                ensureTreeConnectedLocked(candidate)
                true
            } catch (_: SmbServiceException.FileNotFound) {
                false
            } catch (_: SmbServiceException.AccessDenied) {
                false
            }
            if (ok) discovered += SmbFileEntry(name = candidate, path = "/$candidate", share = candidate, isDirectory = true)
        }
        return discovered
    }

    /** 传输异常时重连并刷新句柄再重试一次；「文件不存在 / 认证失败 / 无权限」不重试。 */
    private fun <T> runWithReconnect(block: () -> T): T {
        if (closed) throw SmbServiceException.NotConnected()
        if (socket == null || socket?.isClosed == true) {
            connectLocked()
        }
        return try {
            block()
        } catch (e: SmbServiceException.FileNotFound) {
            throw e
        } catch (e: SmbServiceException.AuthenticationFailed) {
            throw e
        } catch (e: SmbServiceException.AccessDenied) {
            throw e
        } catch (first: Exception) {
            if (closed) throw SmbServiceException.NotConnected()
            closeLocked(graceful = false)
            connectLocked()
            try {
                block()
            } catch (e: SmbServiceException) {
                throw e
            } catch (e: java.io.IOException) {
                closeLocked(graceful = false)
                throw SmbServiceException.ConnectionFailed(describeIoFailure(e), e)
            }
        }
    }

    private fun describeIoFailure(error: Throwable): String = when (error) {
        is java.net.SocketTimeoutException -> "${config.host} 响应超时，请检查 NAS 是否在线"
        else -> "与 ${config.host} 的连接已中断（${error.message ?: error.javaClass.simpleName}）"
    }

    private fun resolveHostAddress(): java.net.InetAddress {
        val host = config.host.trim()
        if (host.isEmpty()) throw SmbServiceException.ConnectionFailed("未填写 SMB 主机地址")
        val looksNumeric = host.all { it.isDigit() || it == '.' } || host.contains(':')
        if (looksNumeric) {
            return runCatching { java.net.InetAddress.getByName(host) }
                .getOrElse { throw SmbServiceException.ConnectionFailed("无效的主机地址 $host", it) }
        }
        val future = dnsExecutor.submit<java.net.InetAddress> { java.net.InetAddress.getByName(host) }
        return try {
            future.get(DNS_TIMEOUT_MS, java.util.concurrent.TimeUnit.MILLISECONDS)
        } catch (e: java.util.concurrent.TimeoutException) {
            future.cancel(true)
            throw SmbServiceException.ConnectionFailed("解析主机名 $host 超时", e)
        } catch (e: Exception) {
            throw SmbServiceException.ConnectionFailed("找不到主机 $host，请检查地址是否正确", e)
        }
    }

    private fun connectLocked() {
        closeLocked(graceful = false)
        if (closed) throw SmbServiceException.NotConnected()
        val host = config.host.trim()
        val address = resolveHostAddress()
        val s = Socket()
        try {
            s.tcpNoDelay = true
            s.soTimeout = timeouts.handshakeMs
            s.connect(InetSocketAddress(address, config.port), timeouts.connectMs)
        } catch (e: Exception) {
            runCatching { s.close() }
            val detail = when (e) {
                is java.net.SocketTimeoutException ->
                    "连接 $host 超时，请确认 NAS 已开机且与本设备处于同一网络"
                is java.net.ConnectException, is java.net.NoRouteToHostException ->
                    "无法连接到 $host（${e.message ?: "网络不可达"}），请确认 NAS 已开机且已开启 SMB 服务"
                is SecurityException ->
                    "系统未允许 Open Filmly 访问本地网络，请在系统设置中开启后重试"
                else -> "无法连接到 $host（${e.message ?: e.javaClass.simpleName}）"
            }
            throw SmbServiceException.ConnectionFailed(detail, e)
        }
        socket = s
        input = BufferedInputStream(s.getInputStream(), 65_536)
        output = s.getOutputStream()
        sessionId = 0L
        messageId = 0L
        availableCredits = 1
        negotiatedDialect = 0x0202
        connectedTrees.clear()
        unavailableShares.clear()
        cachedFile = null

        try {
            val negResp = sendAndReceiveLocked(Smb2Header.buildNegotiatePacket(nextMessageId()))
            val negHdr = Smb2Header.decode(negResp)
            if (negHdr == null || negHdr.status != 0 || negResp.size < Smb2Header.SIZE + 36) {
                throw SmbServiceException.ConnectionFailed("SMB2 握手协商失败，对端可能不是 SMB2 服务或只支持 SMB1")
            }
            val bb = ByteBuffer.wrap(negResp).order(ByteOrder.LITTLE_ENDIAN)
            negotiatedDialect = bb.getShort(Smb2Header.SIZE + 4).toInt() and 0xFFFF
            val serverMaxRead = bb.getInt(Smb2Header.SIZE + 32)
            maxReadSize = if (serverMaxRead > 0) serverMaxRead else 65_536

            val type1 = NtlmV2Codec.buildNegotiateMessage()
            val setup1Resp = sendAndReceiveLocked(Smb2Header.buildSessionSetupPacket(type1, 0L, nextMessageId()))
            val h1 = Smb2Header.decode(setup1Resp) ?: throw SmbServiceException.AuthenticationFailed()
            sessionId = h1.sessionId
            if (h1.status == Smb2Header.STATUS_MORE_PROCESSING_REQUIRED) {
                val secBuf = Smb2Header.extractSecurityBuffer(setup1Resp)
                val challenge = NtlmV2Codec.parseChallengeMessage(secBuf)
                    ?: throw SmbServiceException.AuthenticationFailed()
                val type3 = NtlmV2Codec.buildAuthenticateMessage(
                    username = config.username,
                    domain = config.domain,
                    password = config.password,
                    challenge = challenge
                )
                val setup2Resp = sendAndReceiveLocked(Smb2Header.buildSessionSetupPacket(type3, sessionId, nextMessageId()))
                val h2 = Smb2Header.decode(setup2Resp)
                if (h2 == null || h2.status != 0) throw SmbServiceException.AuthenticationFailed()
                sessionId = h2.sessionId
            } else if (h1.status != 0) {
                throw SmbServiceException.AuthenticationFailed()
            }
            s.soTimeout = timeouts.roundTripMs
        } catch (e: SmbServiceException) {
            closeLocked(graceful = false)
            throw e
        } catch (e: java.io.IOException) {
            closeLocked(graceful = false)
            val detail = if (e is java.net.SocketTimeoutException) {
                "$host 握手超时，请检查 NAS 的 SMB 服务是否正常"
            } else {
                "与 $host 握手失败（${e.message ?: e.javaClass.simpleName}）"
            }
            throw SmbServiceException.ConnectionFailed(detail, e)
        }
    }

    private fun closeLocked(graceful: Boolean) {
        val current = socket
        if (graceful && current != null && !current.isClosed) {
            cachedFile?.let { file ->
                runCatching {
                    current.soTimeout = 2_000
                    closeHandleQuietly(file.fileId, file.treeId)
                }
            }
        }
        cachedFile = null
        connectedTrees.clear()
        runCatching { current?.close() }
        socket = null
        input = null
        output = null
    }

    private fun ensureTreeConnectedLocked(shareName: String): Int {
        val key = shareName.lowercase(Locale.ROOT)
        connectedTrees[key]?.let { return it }
        val unc = "\\\\${config.host}\\$shareName"
        val resp = sendAndReceiveLocked(Smb2Header.buildTreeConnectPacket(unc, sessionId, nextMessageId()))
        val hdr = Smb2Header.decode(resp) ?: throw SmbServiceException.ConnectionFailed("无效 TreeConnect 响应")
        if (isAuthStatus(hdr.status)) throw SmbServiceException.AuthenticationFailed()
        if (isAccessDenied(hdr.status)) throw SmbServiceException.AccessDenied("/$shareName")
        if (hdr.status != 0) throw SmbServiceException.FileNotFound("/$shareName")
        connectedTrees[key] = hdr.treeId
        return hdr.treeId
    }

    /**
     * 解析路径所属的共享。
     *
     * 媒体库与播放链路里的路径恒为 `/share/dir/file`，所以路径首段只要是一个能连上的共享就优先采用；
     * 只有它连不上时，才把整条路径当作 `config.share` 下的相对路径。
     * （旧实现只要首段不等于默认共享就强行拼到默认共享下，同一会话内切换到另一个共享上的影片必然 404。）
     */
    private fun resolveShareLocked(path: String): Pair<String, String> {
        val defaultShare = config.share.trim('/', ' ')
        val pathFirst = SmbService.splitShareAndSubpath(path, "")
        if (defaultShare.isEmpty() || pathFirst.first.isEmpty() ||
            pathFirst.first.equals(defaultShare, ignoreCase = true)
        ) {
            return SmbService.splitShareAndSubpath(path, defaultShare)
        }
        val key = pathFirst.first.lowercase(Locale.ROOT)
        if (connectedTrees.containsKey(key)) return pathFirst
        if (key in unavailableShares) return SmbService.splitShareAndSubpath(path, defaultShare)
        return try {
            ensureTreeConnectedLocked(pathFirst.first)
            pathFirst
        } catch (_: SmbServiceException.FileNotFound) {
            unavailableShares += key
            SmbService.splitShareAndSubpath(path, defaultShare)
        }
    }

    private fun openFileCachedLocked(path: String): CachedOpenFile {
        val (shareName, subpath) = resolveShareLocked(path)
        if (shareName.isBlank() || subpath.isBlank()) throw SmbServiceException.FileNotFound(path)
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
        val hdr = Smb2Header.decode(resp) ?: throw SmbServiceException.ConnectionFailed("无效 SMB2 CREATE 响应")
        if (isAuthStatus(hdr.status)) throw SmbServiceException.AuthenticationFailed()
        if (isAccessDenied(hdr.status)) throw SmbServiceException.AccessDenied(path)
        if (hdr.status != 0 || resp.size < Smb2Header.SIZE + 80) throw SmbServiceException.FileNotFound(path)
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
        val out = output ?: throw SmbServiceException.NotConnected()
        val inp = input ?: throw SmbServiceException.NotConnected()

        // SMB 2.1+：CreditCharge 为 N 的请求会占用 N 个连续的 MessageId，下一条请求必须从 MessageId+N 开始。
        // （`nextMessageId()` 在组包时已经前进了 1，这里补上剩余的 N-1。）
        // 旧实现每次只前进 1：第一块 512KB 读取成功后，下一条请求的 MessageId 落在已占用区间内，
        // Samba 会直接断开 TCP，于是每读 512KB 就要整套重连一次，流式播放几乎不可用。
        val charge = if (negotiatedDialect >= 0x0210 && payload.size >= Smb2Header.SIZE) {
            maxOf(1, le16(payload, 6))
        } else {
            1
        }
        messageId += (charge - 1).toLong()
        availableCredits -= charge

        out.write(Smb2Header.wrapNetBios(payload))
        out.flush()

        while (true) {
            val lenHdr = readExact(inp, 4)
            val len = Smb2Header.netBiosLength(lenHdr)
            if (len <= 0) return ByteArray(0)
            val frame = readExact(inp, len)
            val hdr = Smb2Header.decode(frame)
            // 中间响应与最终响应都可能携带新授予的 credit。
            if (hdr != null) availableCredits += (hdr.credits.toInt() and 0xFFFF)
            // NAS 磁盘唤醒中会先返回 STATUS_PENDING，继续等待真实响应包。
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
            if (read < 0) throw SmbServiceException.ConnectionFailed("与 ${config.host} 的 SMB TCP 连接已关闭")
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

    /** 挂起版长度查询：出错时向上抛出（代理据此返回 500，而不是一个 0 字节的 200）。 */
    override suspend fun resolveLength(): Long {
        if (cachedLength >= 0L) return cachedLength
        return smbService.length(path).also { cachedLength = it }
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

class SmbService(
    private val sessionFactory: (suspend (SmbConfig) -> SmbClientSession)? = null
) {
    private val lifecycleMutex = Mutex()

    @Volatile
    private var session: SmbClientSession? = null

    @Volatile
    var currentConfig: SmbConfig? = null
        private set

    /** 与 Swift / Flutter 同名的别名。 */
    val config: SmbConfig? get() = currentConfig

    val isConnected: Boolean get() = session != null

    suspend fun connect(config: SmbConfig) {
        lifecycleMutex.withLock {
            session?.close()
            session = null
            val created = sessionFactory?.invoke(config)
                ?: NetworkSmb2Session(config).also { it.connect() }
            session = created
            currentConfig = config
        }
    }

    suspend fun disconnect() {
        lifecycleMutex.withLock {
            session?.close()
            session = null
        }
    }

    suspend fun listShares(): List<SmbFileEntry> {
        val s = session ?: throw SmbServiceException.NotConnected()
        return s.listShares()
    }

    suspend fun listDirectory(path: String): List<SmbFileEntry> {
        val s = session ?: throw SmbServiceException.NotConnected()
        return s.listDirectory(path)
    }

    suspend fun length(path: String): Long {
        val s = session ?: throw SmbServiceException.NotConnected()
        return s.fileSize(path)
    }

    suspend fun readRange(path: String, startInclusive: Long, endInclusive: Long): ByteArray {
        val s = session ?: throw SmbServiceException.NotConnected()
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
        /** SMB2 没有免 RPC 的共享枚举，这里探测常见共享名（与 Swift 侧一致）。 */
        val commonShareNames: List<String> = listOf(
            "Media", "media", "Movies", "movies", "Movie", "Video", "video",
            "Videos", "videos", "TV", "TVShows", "Series", "multimedia", "Multimedia",
            "Music", "music", "Photo", "Photos", "photo", "Public", "public",
            "share", "Share", "shared", "Shared", "Downloads", "Download", "download",
            "Data", "data", "Files", "files", "NAS", "storage", "Volume1", "volume1",
            "wd", "wd-downloads", "home", "homes"
        )

        /** 归一化 SMB 路径（保留完整 UTF-8 中文片段；已被百分号编码的片段会解码）。 */
        fun normalizePlayPath(raw: String): String {
            var clean = raw.trim()
            if (clean.isEmpty()) return ""
            if (clean.lowercase(Locale.ROOT).startsWith("smb://")) {
                clean = clean.replace(Regex("(?i)^smb://[^/]*"), "")
            }
            clean = clean.replace("\\", "/")
            if (clean.contains('%')) {
                clean = percentDecodeOrSelf(clean)
            }
            if (!clean.startsWith("/")) clean = "/$clean"
            return clean
        }

        /** 只解码合法的 `%XX` 序列（`+` 保持原样）；出现非法转义时原样返回。 */
        private fun percentDecodeOrSelf(text: String): String {
            val out = ByteArrayOutputStream(text.length)
            var i = 0
            while (i < text.length) {
                val c = text[i]
                if (c == '%') {
                    if (i + 2 >= text.length) return text
                    val hi = Character.digit(text[i + 1], 16)
                    val lo = Character.digit(text[i + 2], 16)
                    if (hi < 0 || lo < 0) return text
                    out.write((hi shl 4) or lo)
                    i += 3
                } else {
                    val bytes = c.toString().let { single ->
                        if (Character.isHighSurrogate(c) && i + 1 < text.length) {
                            i += 1
                            (single + text[i]).toByteArray(Charsets.UTF_8)
                        } else {
                            single.toByteArray(Charsets.UTF_8)
                        }
                    }
                    out.write(bytes)
                    i += 1
                }
            }
            val decoded = runCatching {
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(out.toByteArray()))
                    .toString()
            }.getOrNull()
            return decoded ?: text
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
