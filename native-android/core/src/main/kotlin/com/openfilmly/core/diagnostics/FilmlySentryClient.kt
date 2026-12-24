package com.openfilmly.core.diagnostics

import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.JdkHttpTransport
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.File
import java.net.URI
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.Executors

/**
 * 解析后的 Sentry DSN，支持标准地址与带端口/子路径的自托管实例。
 */
data class FilmlySentryDsn(
    val raw: String,
    val publicKey: String,
    val projectId: String,
    val envelopeUrl: String
) {
    companion object {
        fun parse(raw: String): FilmlySentryDsn? {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
            if (scheme != "http" && scheme != "https") return null
            val host = uri.host?.takeIf { it.isNotBlank() } ?: return null
            val publicKey = uri.userInfo?.substringBefore(':')?.takeIf { it.isNotBlank() } ?: return null
            val segments = (uri.path ?: "").split('/').filter { it.isNotEmpty() }
            val projectId = segments.lastOrNull()?.takeIf { it.isNotBlank() } ?: return null
            val basePath = if (segments.size > 1) {
                "/" + segments.dropLast(1).joinToString("/")
            } else {
                ""
            }
            val portPart = if (uri.port > 0) ":${uri.port}" else ""
            val envelopeUrl = "$scheme://$host$portPart$basePath/api/$projectId/envelope/"
            return FilmlySentryDsn(
                raw = trimmed,
                publicKey = publicKey,
                projectId = projectId,
                envelopeUrl = envelopeUrl
            )
        }
    }
}

enum class FilmlySentryLevel(val rawValue: String) {
    WARNING("warning"),
    ERROR("error"),
    FATAL("fatal")
}

/**
 * 零外部依赖的 Sentry Envelope v7 客户端（Android 与 Windows Desktop 共用）。
 */
class FilmlySentryClient(
    initialOutboxDir: File = FilmlyLog.sentryOutboxDirectory,
    private val transport: HttpTransport = JdkHttpTransport(),
    private val envLookup: (String) -> String? = { System.getenv(it) },
    private val propLookup: (String) -> String? = { System.getProperty(it) }
) {
    companion object {
        val shared = FilmlySentryClient()

        private const val SDK_CLIENT_HEADER = "open-filmly/2.0.0"

        /**
         * Open Filmly 官方 Sentry 项目的内置默认 DSN（open-filmly.sentry.io）。
         * DSN 仅含公开写入密钥，用于匿名崩溃、错误与卡顿诊断上报；用户可在设置中关闭上报或填写自有 DSN。
         */
        const val BUILT_IN_DEFAULT_DSN =
            "https://439bb46082e2d0885d8e3bdc41d6decb@o4512655152906240.ingest.us.sentry.io/4512657584816128"
        private const val MAX_OUTBOX_FILES = 30
        private const val DEDUPE_WINDOW_MS = 60_000L
        private const val MAX_EVENTS_PER_MINUTE = 20
        private const val MAX_BREADCRUMBS = 40

        private val SENSITIVE_KEY_KEYWORDS = listOf(
            "password", "passwd", "token", "secret", "apikey", "api_key", "authorization"
        )
        private val URL_CRED_REGEX = Regex("://[^/\\s:@]+:[^/\\s@]+@")
        private val QUERY_SECRET_REGEX = Regex("(?i)\\b(sign|token|api_key|apikey|password|passwd|secret)=[^&\\s]+")

        fun buildAuthHeader(publicKey: String): String =
            "Sentry sentry_version=7, sentry_key=$publicKey, sentry_client=$SDK_CLIENT_HEADER"

        fun sanitizeString(raw: String): String {
            var text = URL_CRED_REGEX.replace(raw, "://[REDACTED]@")
            text = QUERY_SECRET_REGEX.replace(text) { m -> "${m.groupValues[1]}=[REDACTED]" }
            return text
        }

        fun sanitizeMetadata(metadata: Map<String, String>): Map<String, String> {
            val out = linkedMapOf<String, String>()
            for ((k, v) in metadata) {
                if (k.startsWith("_")) continue
                val lower = k.lowercase(Locale.ROOT)
                out[k] = if (SENSITIVE_KEY_KEYWORDS.any { lower.contains(it) }) {
                    "[REDACTED]"
                } else {
                    sanitizeString(v)
                }
            }
            return out
        }

        fun serializeStackFrames(elements: Array<StackTraceElement>): JsonArray = buildJsonArray {
            // Sentry 规范要求栈帧从最旧（栈底）到最新（栈顶）排列
            elements.reversed().forEach { el ->
                add(buildJsonObject {
                    put("module", el.className)
                    put("function", el.methodName)
                    if (!el.fileName.isNullOrBlank()) {
                        put("filename", el.fileName)
                    }
                    if (el.lineNumber > 0) {
                        put("lineno", el.lineNumber)
                    }
                    put("in_app", el.className.startsWith("com.openfilmly"))
                })
            }
        }
    }

    private val lock = Any()
    private val sendExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "filmly-sentry-sender").apply { isDaemon = true }
    }

    @Volatile
    private var outboxDir: File = initialOutboxDir

    @Volatile
    private var platformTag: String = "jvm"

    @Volatile
    private var enabled: Boolean = true

    @Volatile
    private var resolvedDsn: FilmlySentryDsn? = null

    private val lastSentByFingerprint = HashMap<String, Long>()
    private val recentEventTimestamps = ArrayDeque<Long>()

    fun setRuntimeContext(outboxDir: File, platformTag: String) {
        this.outboxDir = outboxDir
        this.platformTag = platformTag
    }

    /**
     * 配置上报开关与 DSN，优先级：显式配置 → 环境变量 → JVM 系统属性 → 内置默认 DSN。
     */
    fun configure(dsn: String, enabled: Boolean) {
        val effectiveRaw = resolveEffectiveDsnRaw(dsn)
        val parsed = effectiveRaw?.let { FilmlySentryDsn.parse(it) }
        synchronized(lock) {
            this.enabled = enabled
            this.resolvedDsn = parsed
        }
        if (enabled && parsed != null) {
            sendExecutor.execute {
                runBlocking { flushOutbox() }
            }
        }
    }

    val activeDsn: FilmlySentryDsn?
        get() = synchronized(lock) { if (enabled) resolvedDsn else null }

    fun resolveEffectiveDsnRaw(
        configured: String,
        builtInDefault: String? = null,
        unitTestRuntime: Boolean = isUnitTestRuntime()
    ): String? {
        val trimmed = configured.trim()
        if (trimmed.isNotEmpty()) return trimmed
        listOf("FILMLY_SENTRY_DSN", "SENTRY_DSN").forEach { key ->
            val v = envLookup(key)?.trim()
            if (!v.isNullOrEmpty()) return v
        }
        propLookup("filmly.sentry.dsn")?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }

        if (builtInDefault != null) return builtInDefault

        // 单元测试进程不启用内置默认 DSN，避免测试把错误日志真实发送到 Sentry。
        if (unitTestRuntime) return null

        return BUILT_IN_DEFAULT_DSN
    }

    /** 判断当前进程是否为 Gradle/JUnit 单元测试进程。 */
    fun isUnitTestRuntime(): Boolean {
        if (propLookup("org.gradle.test.worker") != null) return true
        val loader = FilmlySentryClient::class.java.classLoader
        return listOf("org.junit.jupiter.api.Test", "org.junit.Test").any { name ->
            runCatching { Class.forName(name, false, loader) }.isSuccess
        }
    }

    fun captureMessage(
        message: String,
        level: FilmlySentryLevel = FilmlySentryLevel.ERROR,
        category: String = "app",
        metadata: Map<String, String> = emptyMap(),
        stackTrace: Array<StackTraceElement>? = null,
        fingerprint: String? = null
    ) {
        val dsn = activeDsn ?: return
        val fp = fingerprint ?: "$category:${level.rawValue}:${message.take(120)}"
        if (!allowEvent(fp)) return

        val envelope = buildEnvelopeBytes(
            dsn = dsn,
            level = level,
            category = category,
            message = message,
            throwable = null,
            explicitStack = stackTrace,
            metadata = metadata,
            breadcrumbs = FilmlyLog.recentBreadcrumbs(MAX_BREADCRUMBS)
        )
        enqueueDelivery(envelope, dsn)
    }

    fun captureException(
        throwable: Throwable,
        level: FilmlySentryLevel = FilmlySentryLevel.ERROR,
        category: String = "app",
        metadata: Map<String, String> = emptyMap()
    ) {
        val dsn = activeDsn ?: return
        val fp = "$category:${throwable.javaClass.name}:${(throwable.message ?: "").take(120)}"
        if (!allowEvent(fp)) return

        val envelope = buildEnvelopeBytes(
            dsn = dsn,
            level = level,
            category = category,
            message = null,
            throwable = throwable,
            explicitStack = null,
            metadata = metadata,
            breadcrumbs = FilmlyLog.recentBreadcrumbs(MAX_BREADCRUMBS)
        )
        enqueueDelivery(envelope, dsn)
    }

    /**
     * 崩溃处理器专用：同步写入致命事件到 `SentryOutbox/`，绝不等待网络返回。
     */
    fun recordCrashSynchronously(threadName: String, throwable: Throwable) {
        val dsn = activeDsn ?: return
        val envelope = buildEnvelopeBytes(
            dsn = dsn,
            level = FilmlySentryLevel.FATAL,
            category = "crash",
            message = null,
            throwable = throwable,
            explicitStack = null,
            metadata = mapOf(
                "thread" to threadName,
                "mechanism" to "UncaughtExceptionHandler"
            ),
            breadcrumbs = FilmlyLog.recentBreadcrumbs(MAX_BREADCRUMBS)
        )
        writeToOutbox(envelope)
    }

    /**
     * 顺序重放离线 Outbox 中的 Envelope，投递成功后删除对应文件。
     */
    suspend fun flushOutbox() {
        val dsn = activeDsn ?: return
        val files = listOutboxFiles()
        for (file in files) {
            val bytes = runCatching { file.readBytes() }.getOrNull()
            if (bytes == null) {
                file.delete()
                continue
            }
            if (sendEnvelope(bytes, dsn)) {
                file.delete()
            } else {
                break
            }
        }
    }

    internal fun buildEnvelopeBytes(
        dsn: FilmlySentryDsn,
        level: FilmlySentryLevel,
        category: String,
        message: String?,
        throwable: Throwable?,
        explicitStack: Array<StackTraceElement>?,
        metadata: Map<String, String>,
        breadcrumbs: List<String>
    ): ByteArray {
        val eventId = UUID.randomUUID().toString().replace("-", "").lowercase(Locale.ROOT)
        val sentAt = isoNowUtc()
        val cleanMeta = sanitizeMetadata(metadata)
        val cleanCrumbs = breadcrumbs.takeLast(MAX_BREADCRUMBS)

        val eventJson: JsonObject = buildJsonObject {
            put("event_id", eventId)
            put("timestamp", sentAt)
            put("platform", "java")
            put("level", level.rawValue)
            put("logger", "filmly.$category")
            put("release", "com.openfilmly.openFilmly@2.0.0")
            put("environment", "production")
            put("tags", buildJsonObject {
                put("platform", platformTag)
                put("category", category)
            })
            put("contexts", buildJsonObject {
                put("os", buildJsonObject {
                    put("name", System.getProperty("os.name", "unknown"))
                    put("version", System.getProperty("os.version", "unknown"))
                })
                put("runtime", buildJsonObject {
                    put("name", "JVM")
                    put("version", System.getProperty("java.version", "unknown"))
                })
            })
            if (cleanMeta.isNotEmpty()) {
                put("extra", buildJsonObject {
                    cleanMeta.forEach { (k, v) -> put(k, v) }
                })
            }
            if (!message.isNullOrBlank()) {
                put("message", buildJsonObject {
                    put("formatted", sanitizeString(message))
                })
            }
            if (throwable != null) {
                val chain = mutableListOf<Throwable>()
                var cur: Throwable? = throwable
                while (cur != null && chain.size < 8) {
                    chain.add(cur)
                    cur = cur.cause
                }
                put("exception", buildJsonObject {
                    put("values", buildJsonArray {
                        // Sentry 规范：cause 链按外到内逆序或根因优先，此处由根因到外层排列
                        chain.reversed().forEach { ex ->
                            add(buildJsonObject {
                                put("type", ex.javaClass.name)
                                put("value", sanitizeString(ex.message ?: ex.javaClass.simpleName))
                                put("stacktrace", buildJsonObject {
                                    put("frames", serializeStackFrames(ex.stackTrace))
                                })
                            })
                        }
                    })
                })
            } else if (!explicitStack.isNullOrEmpty()) {
                put("threads", buildJsonObject {
                    put("values", buildJsonArray {
                        add(buildJsonObject {
                            put("id", 1)
                            put("name", "main")
                            put("crashed", false)
                            put("current", true)
                            put("stacktrace", buildJsonObject {
                                put("frames", serializeStackFrames(explicitStack))
                            })
                        })
                    })
                })
            }
            put("breadcrumbs", buildJsonObject {
                put("values", buildJsonArray {
                    cleanCrumbs.forEach { line ->
                        add(buildJsonObject {
                            put("category", "filmly.log")
                            put("message", sanitizeString(line))
                        })
                    }
                })
            })
        }

        val headerJson = buildJsonObject {
            put("event_id", eventId)
            put("sent_at", sentAt)
            put("dsn", dsn.raw)
        }
        val itemHeaderJson = buildJsonObject {
            put("type", "event")
            put("content_type", "application/json")
        }

        val content = buildString {
            append(headerJson.toString())
            append('\n')
            append(itemHeaderJson.toString())
            append('\n')
            append(eventJson.toString())
            append('\n')
        }
        return content.toByteArray(Charsets.UTF_8)
    }

    private fun allowEvent(fingerprint: String): Boolean {
        val now = System.currentTimeMillis()
        synchronized(lock) {
            while (recentEventTimestamps.isNotEmpty() && now - recentEventTimestamps.first() >= 60_000L) {
                recentEventTimestamps.removeFirst()
            }
            if (recentEventTimestamps.size >= MAX_EVENTS_PER_MINUTE) return false
            val last = lastSentByFingerprint[fingerprint]
            if (last != null && now - last < DEDUPE_WINDOW_MS) return false
            lastSentByFingerprint[fingerprint] = now
            recentEventTimestamps.addLast(now)
            return true
        }
    }

    private fun enqueueDelivery(envelope: ByteArray, dsn: FilmlySentryDsn) {
        sendExecutor.execute {
            runBlocking {
                val ok = sendEnvelope(envelope, dsn)
                if (ok) {
                    flushOutbox()
                } else {
                    writeToOutbox(envelope)
                }
            }
        }
    }

    private suspend fun sendEnvelope(envelope: ByteArray, dsn: FilmlySentryDsn): Boolean {
        val req = HttpRequest(
            url = dsn.envelopeUrl,
            method = "POST",
            headers = mapOf(
                "Content-Type" to "application/x-sentry-envelope",
                "X-Sentry-Auth" to buildAuthHeader(dsn.publicKey)
            ),
            body = envelope,
            connectTimeoutMs = 10_000,
            readTimeoutMs = 15_000
        )
        return runCatching {
            transport.execute(req).isSuccessful
        }.getOrDefault(false)
    }

    private fun writeToOutbox(envelope: ByteArray) {
        runCatching {
            val dir = outboxDir
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, "env-${UUID.randomUUID().toString().lowercase(Locale.ROOT)}.envelope")
            file.writeBytes(envelope)
            pruneOutboxIfNeeded()
        }
    }

    private fun listOutboxFiles(): List<File> {
        val dir = outboxDir
        if (!dir.exists() || !dir.isDirectory) return emptyList()
        return dir.listFiles()
            ?.filter { it.isFile && it.name.endsWith(".envelope") }
            ?.sortedBy { it.lastModified() }
            ?: emptyList()
    }

    private fun pruneOutboxIfNeeded() {
        val files = listOutboxFiles()
        if (files.size <= MAX_OUTBOX_FILES) return
        files.take(files.size - MAX_OUTBOX_FILES).forEach { it.delete() }
    }

    private fun isoNowUtc(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date())
    }
}
