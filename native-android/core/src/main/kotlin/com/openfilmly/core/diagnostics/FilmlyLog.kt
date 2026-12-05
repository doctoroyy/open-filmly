package com.openfilmly.core.diagnostics

import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * 诊断日志功能域分类（与 Apple 端 `FilmlyLogCategory` 严格对齐）。
 */
enum class FilmlyLogCategory(val tag: String) {
    APP("app"),
    LIFECYCLE("lifecycle"),
    NAVIGATION("navigation"),
    ORIENTATION("orientation"),
    PLAYBACK("playback"),
    HANG("hang"),
    DATA("data"),
    NETWORK("network"),
    AGENT("agent"),
    UI("ui")
}

/**
 * 诊断日志级别。
 */
enum class FilmlyLogLevel(val tag: String) {
    DEBUG("DEBUG"),
    INFO("INFO"),
    NOTICE("NOTICE"),
    WARNING("WARN"),
    ERROR("ERROR"),
    FAULT("FAULT")
}

/**
 * 全端统一结构化滚动诊断日志器（Android / Windows Desktop 共用）。
 *
 * 约定：严禁向 message 或 metadata 写入明文密码、API Key、Token 或带鉴权参数的 URL。
 */
object FilmlyLog {
    private const val MAX_FILE_BYTES: Long = 2L * 1024L * 1024L
    private const val MAX_TOTAL_BYTES: Long = 20L * 1024L * 1024L
    private const val MAX_RETENTION_MS: Long = 7L * 24L * 60L * 60L * 1000L
    private const val MAX_BREADCRUMBS = 300

    private val lock = Any()
    private val breadcrumbs = ArrayDeque<String>(MAX_BREADCRUMBS)
    private val fileExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "filmly-log-writer").apply { isDaemon = true }
    }

    @Volatile
    private var diagnosticsDir: File = File(System.getProperty("java.io.tmpdir", "."), "OpenFilmlyDiagnostics")

    @Volatile
    private var platformTag: String = "jvm"

    @Volatile
    private var consoleSink: ((FilmlyLogLevel, FilmlyLogCategory, String) -> Unit)? = null

    val diagnosticsDirectory: File
        get() = diagnosticsDir

    val logDirectory: File
        get() = File(diagnosticsDir, "Logs")

    val sentryOutboxDirectory: File
        get() = File(diagnosticsDir, "SentryOutbox")

    /**
     * 初始化诊断日志根目录、平台标识与控制台输出委托。
     */
    fun bootstrap(
        directory: File,
        platformTag: String = "jvm",
        consoleSink: ((FilmlyLogLevel, FilmlyLogCategory, String) -> Unit)? = null
    ) {
        this.diagnosticsDir = directory
        this.platformTag = platformTag
        this.consoleSink = consoleSink

        logDirectory.mkdirs()
        sentryOutboxDirectory.mkdirs()
        FilmlySentryClient.shared.setRuntimeContext(
            outboxDir = sentryOutboxDirectory,
            platformTag = platformTag
        )
        fileExecutor.execute { cleanupOldLogs() }
        info(
            FilmlyLogCategory.APP,
            "诊断日志系统已启动",
            mapOf(
                "platform" to platformTag,
                "os" to "${System.getProperty("os.name", "unknown")} ${System.getProperty("os.version", "")}".trim(),
                "jvm" to System.getProperty("java.version", "unknown")
            )
        )
    }

    fun debug(category: FilmlyLogCategory, message: String, metadata: Map<String, String> = emptyMap()) =
        record(FilmlyLogLevel.DEBUG, category, message, metadata)

    fun info(category: FilmlyLogCategory, message: String, metadata: Map<String, String> = emptyMap()) =
        record(FilmlyLogLevel.INFO, category, message, metadata)

    fun notice(category: FilmlyLogCategory, message: String, metadata: Map<String, String> = emptyMap()) =
        record(FilmlyLogLevel.NOTICE, category, message, metadata)

    fun warning(category: FilmlyLogCategory, message: String, metadata: Map<String, String> = emptyMap()) =
        record(FilmlyLogLevel.WARNING, category, message, metadata)

    fun error(category: FilmlyLogCategory, message: String, metadata: Map<String, String> = emptyMap()) =
        record(FilmlyLogLevel.ERROR, category, message, metadata)

    fun fault(category: FilmlyLogCategory, message: String, metadata: Map<String, String> = emptyMap()) =
        record(FilmlyLogLevel.FAULT, category, message, metadata)

    /**
     * 测量挂起操作耗时；超过 `thresholdMs` 毫秒时自动升级为 `WARNING`。
     */
    suspend fun <T> measure(
        category: FilmlyLogCategory,
        name: String,
        thresholdMs: Long = 300L,
        block: suspend () -> T
    ): T {
        val startNs = System.nanoTime()
        return try {
            val result = block()
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L
            val meta = mapOf("op" to name, "elapsedMs" to elapsedMs.toString())
            if (elapsedMs >= thresholdMs) {
                warning(category, "操作耗时过长: $name", meta)
            } else {
                info(category, "操作完成: $name", meta)
            }
            result
        } catch (t: Throwable) {
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L
            warning(
                category,
                "操作失败: $name",
                mapOf(
                    "op" to name,
                    "elapsedMs" to elapsedMs.toString(),
                    "error" to (t.message ?: t.javaClass.simpleName)
                )
            )
            throw t
        }
    }

    /**
     * 返回最近 `n` 条日志面包屑（从旧到新）。
     */
    fun recentBreadcrumbs(n: Int): List<String> {
        if (n <= 0) return emptyList()
        synchronized(lock) {
            val count = minOf(n, breadcrumbs.size)
            val start = breadcrumbs.size - count
            return breadcrumbs.toList().subList(start, breadcrumbs.size)
        }
    }

    /**
     * 阻塞等待所有待写磁盘的日志落盘完成。
     */
    fun flush() {
        runCatching {
            fileExecutor.submit { }.get()
        }
    }

    /**
     * 将 `Logs/` 与 `SentryOutbox/` 打包为 zip 归档写入 `destZip`。
     */
    fun exportArchive(destZip: File): File {
        flush()
        destZip.parentFile?.mkdirs()
        ZipOutputStream(BufferedOutputStream(FileOutputStream(destZip))).use { zos ->
            listOf("Logs" to logDirectory, "SentryOutbox" to sentryOutboxDirectory).forEach { (prefix, dir) ->
                if (!dir.exists() || !dir.isDirectory) return@forEach
                dir.listFiles()
                    ?.filter { it.isFile }
                    ?.sortedBy { it.name }
                    ?.forEach { file ->
                        val entry = ZipEntry("$prefix/${file.name}")
                        zos.putNextEntry(entry)
                        file.inputStream().use { it.copyTo(zos) }
                        zos.closeEntry()
                    }
            }
        }
        return destZip
    }

    private fun record(
        level: FilmlyLogLevel,
        category: FilmlyLogCategory,
        message: String,
        metadata: Map<String, String>
    ) {
        val ts = formatTimestamp(Date())
        val suffix = formatMetadata(metadata)
        val body = if (suffix.isEmpty()) message else "$message $suffix"
        val line = "$ts [${level.tag}] [${category.tag}] $body"

        synchronized(lock) {
            breadcrumbs.addLast(line)
            while (breadcrumbs.size > MAX_BREADCRUMBS) {
                breadcrumbs.removeFirst()
            }
        }

        runCatching { consoleSink?.invoke(level, category, body) }
        val day = formatDay(Date())
        fileExecutor.execute { appendToRollingFile(line, day) }

        if ((level == FilmlyLogLevel.ERROR || level == FilmlyLogLevel.FAULT) && !metadata.containsKey("_skipSentry")) {
            FilmlySentryClient.shared.captureMessage(
                message = message,
                level = if (level == FilmlyLogLevel.FAULT) FilmlySentryLevel.FATAL else FilmlySentryLevel.ERROR,
                category = category.tag,
                metadata = metadata
            )
        }
    }

    private fun formatMetadata(metadata: Map<String, String>): String {
        val visible = metadata.filterKeys { !it.startsWith("_") }
        if (visible.isEmpty()) return ""
        return visible.keys.sorted().joinToString(" ") { key ->
            val clean = (visible[key] ?: "").replace('\r', ' ').replace('\n', ' ')
            "$key=$clean"
        }
    }

    private fun appendToRollingFile(line: String, day: String) {
        runCatching {
            val dir = logDirectory
            if (!dir.exists()) dir.mkdirs()
            val target = activeLogFile(dir, day)
            FileOutputStream(target, true).use { fos ->
                fos.write((line + "\n").toByteArray(Charsets.UTF_8))
            }
        }
    }

    private fun activeLogFile(dir: File, day: String): File {
        var idx = 0
        while (true) {
            val name = if (idx == 0) "filmly-$day.log" else "filmly-$day-$idx.log"
            val file = File(dir, name)
            if (!file.exists() || file.length() < MAX_FILE_BYTES) {
                return file
            }
            idx++
        }
    }

    private fun cleanupOldLogs() {
        runCatching {
            val dir = logDirectory
            if (!dir.exists()) return
            val cutoff = System.currentTimeMillis() - MAX_RETENTION_MS
            val kept = mutableListOf<File>()
            dir.listFiles()?.filter { it.isFile }?.forEach { file ->
                if (file.lastModified() < cutoff) {
                    file.delete()
                } else {
                    kept.add(file)
                }
            }
            var total = kept.sumOf { it.length() }
            if (total <= MAX_TOTAL_BYTES) return
            kept.sortedBy { it.lastModified() }.forEach { file ->
                if (total <= MAX_TOTAL_BYTES) return
                val len = file.length()
                if (file.delete()) {
                    total = (total - len).coerceAtLeast(0L)
                }
            }
        }
    }

    private fun formatTimestamp(date: Date): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(date)
    }

    private fun formatDay(date: Date): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.US)
        return fmt.format(date)
    }
}
