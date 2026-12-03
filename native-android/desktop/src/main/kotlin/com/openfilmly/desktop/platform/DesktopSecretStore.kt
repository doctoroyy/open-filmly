package com.openfilmly.desktop.platform

import com.openfilmly.core.database.SecretStore
import com.sun.jna.platform.win32.Crypt32Util
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermission
import java.util.Base64

/**
 * 桌面端凭据安全存储（Windows 使用 DPAPI 硬件用户密钥加密，macOS / Linux 开发测试期使用 0600 私有文件隔离）。
 */
class DesktopSecretStore(
    private val storeFile: File = File(DesktopSqlDriver.defaultAppDataDirectory(), "secrets.vault.json"),
    private val isWindowsOverride: Boolean? = null
) : SecretStore {
    private val mutex = Mutex()
    private val json = Json { prettyPrint = false; ignoreUnknownKeys = true }
    private val isWindows: Boolean
        get() = isWindowsOverride ?: System.getProperty("os.name").orEmpty().lowercase().contains("win")

    companion object {
        private const val DPAPI_PREFIX = "dpapi:"
        private const val PLAIN_B64_PREFIX = "b64:"
    }

    override suspend fun getSecret(key: String): String? = withContext(Dispatchers.IO) {
        mutex.withLock {
            val map = readStoreLocked()
            val raw = map[key] ?: return@withLock null
            decodeValue(raw)
        }
    }

    override suspend fun setSecret(key: String, value: String?) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val map = readStoreLocked().toMutableMap()
            if (value.isNullOrEmpty()) {
                if (map.remove(key) != null) writeStoreLocked(map)
                return@withLock
            }
            map[key] = encodeValue(value)
            writeStoreLocked(map)
        }
    }

    override suspend fun removeSecret(key: String) = withContext(Dispatchers.IO) {
        mutex.withLock {
            val map = readStoreLocked().toMutableMap()
            if (map.remove(key) != null) {
                writeStoreLocked(map)
            }
        }
    }

    private fun readStoreLocked(): Map<String, String> {
        if (!storeFile.isFile) return emptyMap()
        return runCatching {
            val raw = storeFile.readText(Charsets.UTF_8)
            if (raw.isBlank()) emptyMap() else json.decodeFromString<Map<String, String>>(raw)
        }.getOrDefault(emptyMap())
    }

    private fun writeStoreLocked(map: Map<String, String>) {
        storeFile.parentFile?.mkdirs()
        storeFile.writeText(json.encodeToString(map), Charsets.UTF_8)
        if (!isWindows) {
            runCatching {
                Files.setPosixFilePermissions(
                    storeFile.toPath(),
                    setOf(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE)
                )
            }
        }
    }

    private fun encodeValue(plaintext: String): String {
        val bytes = plaintext.toByteArray(Charsets.UTF_8)
        if (isWindows) {
            val encrypted = runCatching { Crypt32Util.cryptProtectData(bytes) }.getOrNull()
            if (encrypted != null) {
                return DPAPI_PREFIX + Base64.getEncoder().encodeToString(encrypted)
            }
        }
        return PLAIN_B64_PREFIX + Base64.getEncoder().encodeToString(bytes)
    }

    private fun decodeValue(encoded: String): String? {
        return when {
            encoded.startsWith(DPAPI_PREFIX) -> {
                if (!isWindows) return null
                runCatching {
                    val cipher = Base64.getDecoder().decode(encoded.removePrefix(DPAPI_PREFIX))
                    String(Crypt32Util.cryptUnprotectData(cipher), Charsets.UTF_8)
                }.getOrNull()
            }
            encoded.startsWith(PLAIN_B64_PREFIX) -> runCatching {
                String(Base64.getDecoder().decode(encoded.removePrefix(PLAIN_B64_PREFIX)), Charsets.UTF_8)
            }.getOrNull()
            else -> encoded
        }
    }
}
