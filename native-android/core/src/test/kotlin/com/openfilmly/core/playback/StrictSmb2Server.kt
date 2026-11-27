package com.openfilmly.core.playback

import com.openfilmly.core.network.Smb2Header
import java.io.DataInputStream
import java.io.EOFException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * 环回上的最小 SMB 2.1 服务端，按 Samba 的规则校验 MessageId 序列窗口与 CreditCharge：
 * 一旦客户端用了已占用 / 未授予的 MessageId，或大块读取的 CreditCharge 不足，就像 Samba 一样直接断开 TCP。
 *
 * 用来回归「多 credit 读取后 MessageId 只前进 1」的问题——那个问题会让每读 512KB 就整套重连一次，
 * SMB 流式播放基本不可用，而单次 64KB 的读取测试完全测不出来。
 *
 * [files] 的键是 `/共享名/子路径`；共享名取自所有键的首段。
 */
internal class StrictSmb2Server(
    private val files: Map<String, ByteArray>,
    /** 存在但拒绝访问的共享（TREE_CONNECT 返回 STATUS_ACCESS_DENIED）。 */
    private val deniedShares: Set<String> = emptySet(),
    /** SESSION_SETUP 直接返回 STATUS_LOGON_FAILURE。 */
    private val rejectLogon: Boolean = false,
    /** 接受连接但对任何请求都不回应（NAS 假死 / 防火墙黑洞）。 */
    private val silent: Boolean = false,
    /** 从第几次 READ 开始不再回应（从 1 计数；0 表示不启用）。 */
    private val stallReadsFrom: Int = 0
) {
    private val server = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
    private val sockets = Collections.synchronizedList(mutableListOf<Socket>())
    private val connections = AtomicInteger(0)
    private val reads = AtomicInteger(0)
    private val maxRead = AtomicInteger(0)
    private val violationLog = CopyOnWriteArrayList<String>()
    private val treeConnectLog = CopyOnWriteArrayList<String>()

    val port: Int get() = server.localPort
    val connectionCount: Int get() = connections.get()
    val violations: List<String> get() = violationLog.toList()
    val maxReadLength: Int get() = maxRead.get()
    val readCount: Int get() = reads.get()

    /** 客户端尝试挂载过的共享名（按顺序）。 */
    val treeConnects: List<String> get() = treeConnectLog.toList()

    private val shares: List<String> = files.keys.map { it.trim('/').substringBefore('/') }.distinct()

    init {
        Thread({
            while (!server.isClosed) {
                val socket = runCatching { server.accept() }.getOrNull() ?: break
                connections.incrementAndGet()
                sockets += socket
                Thread({ serve(socket) }, "strict-smb2-conn").apply { isDaemon = true }.start()
            }
        }, "strict-smb2-accept").apply { isDaemon = true }.start()
    }

    fun stop() {
        runCatching { server.close() }
        synchronized(sockets) { sockets.forEach { runCatching { it.close() } } }
    }

    private class ConnectionState {
        /** 已授予的 MessageId 上界（不含）。客户端起始只有 1 个 credit。 */
        var grantedUpperBound = 1L
        val usedIds = HashSet<Long>()
        val treeShareById = HashMap<Int, String>()
        val handles = HashMap<Int, Handle>()
        var nextTreeId = 7
        var nextHandle = 1
    }

    private class Handle(val path: String, val isDirectory: Boolean) {
        var enumerated = false
    }

    private fun serve(socket: Socket) {
        val state = ConnectionState()
        try {
            socket.use { conn ->
                val input = DataInputStream(conn.getInputStream())
                val output = conn.getOutputStream()
                while (true) {
                    val lengthHeader = ByteArray(4)
                    input.readFully(lengthHeader)
                    val length = Smb2Header.netBiosLength(lengthHeader)
                    if (length <= 0) return
                    val frame = ByteArray(length)
                    input.readFully(frame)
                    if (silent) continue
                    // 协议违规：与 Samba 一致，直接断开。
                    val response = handle(frame, state) ?: return
                    if (response.isEmpty()) continue // 故意不回应
                    output.write(Smb2Header.wrapNetBios(response))
                    output.flush()
                }
            }
        } catch (_: EOFException) {
        } catch (_: Exception) {
        }
    }

    private fun handle(frame: ByteArray, state: ConnectionState): ByteArray? {
        val header = Smb2Header.decode(frame) ?: return null
        val charge = maxOf(1, header.creditCharge.toInt() and 0xFFFF).toLong()

        // 序列窗口校验：占用 [MessageId, MessageId + charge)，每个 id 都必须已授予且未被用过。
        for (id in header.messageId until header.messageId + charge) {
            if (id >= state.grantedUpperBound) {
                violationLog += "MessageId $id 超出已授予额度 ${state.grantedUpperBound}（cmd=${header.command}）"
                return null
            }
            if (!state.usedIds.add(id)) {
                violationLog += "MessageId $id 被重复使用（cmd=${header.command}）"
                return null
            }
        }
        // 按请求量授予 credit。
        val granted = maxOf(1, header.credits.toInt() and 0xFFFF)
        state.grantedUpperBound += granted.toLong()

        fun responseHeader(status: Int = 0, treeId: Int = header.treeId): ByteArray = Smb2Header(
            command = header.command,
            creditCharge = header.creditCharge,
            credits = granted.toShort(),
            flags = 0x00000001,
            messageId = header.messageId,
            treeId = treeId,
            sessionId = 0x4242L,
            status = status
        ).encode()

        fun errorResponse(status: Int): ByteArray = responseHeader(status) + ByteArray(9)

        val body = ByteBuffer.wrap(frame).order(ByteOrder.LITTLE_ENDIAN)
        val base = Smb2Header.SIZE

        return when (header.command) {
            Smb2Header.CMD_NEGOTIATE -> {
                val out = ByteBuffer.allocate(64).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(65)
                out.putShort(1)
                out.putShort(0x0210) // SMB 2.1 → 允许多 credit
                out.putShort(0)
                out.put(ByteArray(16) { 0x11 })
                out.putInt(0x00000004) // LARGE_MTU
                out.putInt(8_388_608)
                out.putInt(8_388_608) // MaxReadSize
                out.putInt(8_388_608)
                out.putLong(0)
                out.putLong(0)
                out.putShort(0)
                out.putShort(0)
                out.putInt(0)
                responseHeader() + out.array()
            }

            Smb2Header.CMD_SESSION_SETUP -> {
                if (rejectLogon) return errorResponse(Smb2Header.STATUS_LOGON_FAILURE)
                val out = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(9)
                out.putShort(0)
                out.putShort(0)
                out.putShort(0)
                responseHeader() + out.array()
            }

            Smb2Header.CMD_TREE_CONNECT -> {
                val pathOffset = body.getShort(base + 4).toInt() and 0xFFFF
                val pathLength = body.getShort(base + 6).toInt() and 0xFFFF
                val unc = String(frame, pathOffset, pathLength, Charsets.UTF_16LE)
                val shareName = unc.substringAfterLast('\\')
                treeConnectLog += shareName
                if (deniedShares.any { it.equals(shareName, ignoreCase = true) }) {
                    return errorResponse(0xC0000022.toInt()) // STATUS_ACCESS_DENIED
                }
                val known = shares.firstOrNull { it.equals(shareName, ignoreCase = true) }
                    ?: return errorResponse(0xC00000CC.toInt()) // STATUS_BAD_NETWORK_NAME
                val treeId = state.nextTreeId++
                state.treeShareById[treeId] = known
                val out = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(16)
                out.putShort(1)
                out.putInt(0)
                out.putInt(0)
                out.putInt(0x001F01FF)
                responseHeader(treeId = treeId) + out.array()
            }

            Smb2Header.CMD_CREATE -> {
                val share = state.treeShareById[header.treeId] ?: return errorResponse(0xC00000C9.toInt())
                val createOptions = body.getInt(base + 40)
                val nameOffset = body.getShort(base + 44).toInt() and 0xFFFF
                val nameLength = body.getShort(base + 46).toInt() and 0xFFFF
                val relative = if (nameLength > 0) {
                    String(frame, nameOffset, nameLength, Charsets.UTF_16LE).replace('\\', '/')
                } else {
                    ""
                }
                val fullPath = if (relative.isEmpty()) "/$share" else "/$share/$relative"
                val wantsDirectory = (createOptions and 0x1) != 0
                val data = files[fullPath]
                val isDirectory = data == null && files.keys.any { it.startsWith("$fullPath/") }
                if ((wantsDirectory && !isDirectory) || (!wantsDirectory && data == null)) {
                    return errorResponse(0xC0000034.toInt()) // STATUS_OBJECT_NAME_NOT_FOUND
                }
                val handleId = state.nextHandle++
                state.handles[handleId] = Handle(fullPath, isDirectory)
                val size = (data?.size ?: 0).toLong()
                val out = ByteBuffer.allocate(88).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(89)
                out.put(0)
                out.put(0)
                out.putInt(1)
                repeat(4) { out.putLong(0) } // 四个时间戳
                out.putLong(size) // AllocationSize
                out.putLong(size) // EndOfFile
                out.putInt(if (isDirectory) 0x10 else 0x80)
                out.putInt(0)
                out.put(fileId(handleId))
                out.putInt(0)
                out.putInt(0)
                responseHeader() + out.array()
            }

            Smb2Header.CMD_QUERY_DIRECTORY -> {
                val handleId = body.getInt(base + 8)
                val handle = state.handles[handleId]?.takeIf { it.isDirectory }
                    ?: return errorResponse(0xC0000008.toInt())
                val restart = (frame[base + 3].toInt() and 0x1) != 0
                if (handle.enumerated && !restart) return errorResponse(Smb2Header.STATUS_NO_MORE_FILES)
                handle.enumerated = true
                val children = LinkedHashMap<String, Long?>()
                for ((path, data) in files) {
                    if (!path.startsWith(handle.path + "/")) continue
                    val rest = path.substring(handle.path.length + 1)
                    val name = rest.substringBefore('/')
                    children[name] = if (rest.contains('/')) null else data.size.toLong()
                }
                val buffer = encodeDirectoryEntries(children)
                val out = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(9)
                out.putShort((base + 8).toShort())
                out.putInt(buffer.size)
                responseHeader() + out.array() + buffer
            }

            Smb2Header.CMD_READ -> {
                val length = body.getInt(base + 4)
                val offset = body.getLong(base + 8)
                val handleId = body.getInt(base + 16)
                maxRead.accumulateAndGet(length) { a, b -> maxOf(a, b) }
                val neededCharge = maxOf(1, (length + 65_535) / 65_536).toLong()
                if (charge < neededCharge) {
                    violationLog += "READ $length 字节需要 CreditCharge $neededCharge，实际 $charge"
                    return null
                }
                val index = reads.incrementAndGet()
                if (stallReadsFrom in 1..index) return ByteArray(0)
                val handle = state.handles[handleId] ?: return errorResponse(0xC0000008.toInt())
                val payload = files[handle.path] ?: return errorResponse(0xC0000008.toInt())
                if (offset >= payload.size) return errorResponse(0xC0000011.toInt()) // STATUS_END_OF_FILE
                val end = minOf(payload.size.toLong(), offset + length).toInt()
                val slice = payload.copyOfRange(offset.toInt(), end)
                val out = ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(17)
                out.put((base + 16).toByte())
                out.put(0)
                out.putInt(slice.size)
                out.putInt(0)
                out.putInt(0)
                responseHeader() + out.array() + slice
            }

            Smb2Header.CMD_CLOSE -> {
                state.handles.remove(body.getInt(base + 8))
                val out = ByteBuffer.allocate(60).order(ByteOrder.LITTLE_ENDIAN)
                out.putShort(60)
                responseHeader() + out.array()
            }

            else -> errorResponse(0xC00000BB.toInt())
        }
    }

    private fun fileId(handleId: Int): ByteArray =
        ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN).putInt(handleId).array()

    /** FileIdBothDirectoryInformation 列表（名称从第 104 字节开始）。 */
    private fun encodeDirectoryEntries(children: Map<String, Long?>): ByteArray {
        val encoded = children.entries.map { (name, size) ->
            val nameBytes = name.toByteArray(Charsets.UTF_16LE)
            val padded = (104 + nameBytes.size + 7) / 8 * 8
            val entry = ByteBuffer.allocate(padded).order(ByteOrder.LITTLE_ENDIAN)
            entry.putInt(0, padded)
            entry.putLong(40, size ?: 0L)
            entry.putLong(48, size ?: 0L)
            entry.putInt(56, if (size == null) 0x10 else 0x80)
            entry.putInt(60, nameBytes.size)
            entry.position(104)
            entry.put(nameBytes)
            entry.array()
        }
        if (encoded.isEmpty()) return ByteArray(0)
        // 最后一项的 NextEntryOffset 为 0。
        ByteBuffer.wrap(encoded.last()).order(ByteOrder.LITTLE_ENDIAN).putInt(0, 0)
        return encoded.fold(ByteArray(0)) { acc, bytes -> acc + bytes }
    }
}
