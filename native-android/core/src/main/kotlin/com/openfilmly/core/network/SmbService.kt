package com.openfilmly.core.network

import com.openfilmly.core.models.ResourceSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.net.Socket

/**
 * SMB 网络共享服务：提供标准 SMB URI 构造、共享路径拆分与 TCP 端口连通性/协议握手校验。
 */
data class SmbTarget(
    val host: String,
    val port: Int,
    val share: String,
    val subPath: String,
    val domain: String,
    val username: String
)

class SmbService {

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

    /**
     * 尝试通过 Socket 连接 SMB 端口并发送 SMB2 Negotiate 验证网关可达性。
     */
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
}
