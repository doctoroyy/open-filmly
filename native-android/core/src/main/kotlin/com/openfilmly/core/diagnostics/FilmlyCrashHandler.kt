package com.openfilmly.core.diagnostics

/**
 * JVM/Android 通用未捕获崩溃处理器：
 * 链式保留原有默认处理器，崩溃瞬间同步写入 FAULT 日志并落盘 fatal Sentry Envelope 至 `SentryOutbox/`。
 */
object FilmlyCrashHandler {
    private val lock = Any()
    private var installed = false

    fun install() {
        synchronized(lock) {
            if (installed) return
            installed = true
            val previous = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
                runCatching {
                    FilmlyLog.fault(
                        FilmlyLogCategory.APP,
                        "未捕获崩溃(${thread.name}): ${throwable.javaClass.simpleName}: ${throwable.message.orEmpty()}",
                        mapOf(
                            "thread" to thread.name,
                            "exception" to throwable.javaClass.name,
                            "_skipSentry" to "1"
                        )
                    )
                    FilmlyLog.flush()
                    FilmlySentryClient.shared.recordCrashSynchronously(thread.name, throwable)
                }
                previous?.uncaughtException(thread, throwable)
            }
        }
    }
}
