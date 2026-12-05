package com.openfilmly.core.diagnostics

/**
 * JVM/Android 通用主线程卡顿看门狗：
 * 每 200ms 通过 `uiPoster` 向 UI 线程投递心跳；
 * 若主线程无响应 ≥800ms 上报 warning、≥3000ms 上报 error，并实时抓取 UI 线程堆栈帧写入日志与 Sentry。
 */
object FilmlyHangWatchdog {
    private const val CHECK_INTERVAL_MS = 200L
    private const val SEVERE_THRESHOLD_MS = 3000L
    private const val SUSPEND_TOLERANCE_MS = 1700L

    private val lock = Any()
    private var running = false
    private var warningThresholdMs = 800L
    private var pingSentAtMs: Long? = null
    private var pingToken = 0L
    private var reportedWarning = false
    private var reportedSevere = false
    private var worker: Thread? = null

    fun start(
        uiPoster: (Runnable) -> Unit,
        uiThreadProvider: () -> Thread?,
        warningThresholdMs: Long = 800L
    ) {
        synchronized(lock) {
            this.warningThresholdMs = warningThresholdMs.coerceAtLeast(300L)
            if (running) return
            running = true
            pingSentAtMs = null
            pingToken++
            reportedWarning = false
            reportedSevere = false

            val t = Thread({ runLoop(uiPoster, uiThreadProvider) }, "filmly-hang-watchdog").apply {
                isDaemon = true
            }
            worker = t
            t.start()
        }
        FilmlyLog.info(
            FilmlyLogCategory.HANG,
            "主线程看门狗已启动",
            mapOf("thresholdMs" to this.warningThresholdMs.toString())
        )
    }

    fun stop() {
        val toInterrupt: Thread?
        synchronized(lock) {
            if (!running) return
            running = false
            pingSentAtMs = null
            pingToken++
            reportedWarning = false
            reportedSevere = false
            toInterrupt = worker
            worker = null
        }
        toInterrupt?.interrupt()
        FilmlyLog.info(FilmlyLogCategory.HANG, "主线程看门狗已停止")
    }

    private fun runLoop(uiPoster: (Runnable) -> Unit, uiThreadProvider: () -> Thread?) {
        var lastLoopMs = System.nanoTime() / 1_000_000L

        while (true) {
            try {
                Thread.sleep(CHECK_INTERVAL_MS)
            } catch (_: InterruptedException) {
                if (!isStillRunning()) return
            }

            val nowMs = System.nanoTime() / 1_000_000L
            val delta = nowMs - lastLoopMs
            lastLoopMs = nowMs

            var tokenToDispatch: Long? = null
            var warningElapsed: Long? = null
            var severeElapsed: Long? = null

            synchronized(lock) {
                if (!running) return
                // 休眠或调试器挂起导致 sleep 偏差过大，重置心跳避免误报
                if (delta > SUSPEND_TOLERANCE_MS) {
                    pingSentAtMs = null
                    pingToken++
                    reportedWarning = false
                    reportedSevere = false
                } else {
                    val sentAt = pingSentAtMs
                    if (sentAt == null) {
                        pingSentAtMs = nowMs
                        pingToken++
                        reportedWarning = false
                        reportedSevere = false
                        tokenToDispatch = pingToken
                    } else {
                        val stalled = nowMs - sentAt
                        if (stalled >= SEVERE_THRESHOLD_MS && !reportedSevere) {
                            reportedSevere = true
                            reportedWarning = true
                            severeElapsed = stalled
                        } else if (stalled >= warningThresholdMs && !reportedWarning) {
                            reportedWarning = true
                            warningElapsed = stalled
                        }
                    }
                }
            }

            if (tokenToDispatch != null) {
                val expectedToken = tokenToDispatch!!
                runCatching {
                    uiPoster(Runnable { handlePong(expectedToken) })
                }
            } else if (warningElapsed != null) {
                reportHang(
                    elapsedMs = warningElapsed!!,
                    severe = false,
                    stack = uiThreadProvider()?.stackTrace
                )
            } else if (severeElapsed != null) {
                reportHang(
                    elapsedMs = severeElapsed!!,
                    severe = true,
                    stack = uiThreadProvider()?.stackTrace
                )
            }
        }
    }

    private fun handlePong(token: Long) {
        val recoveredMs: Long?
        synchronized(lock) {
            val sentAt = pingSentAtMs
            if (pingToken != token || sentAt == null) return
            val elapsed = (System.nanoTime() / 1_000_000L) - sentAt
            recoveredMs = if (reportedWarning) elapsed else null
            pingSentAtMs = null
            reportedWarning = false
            reportedSevere = false
        }
        if (recoveredMs != null) {
            FilmlyLog.notice(
                FilmlyLogCategory.HANG,
                "主线程恢复，卡顿总时长 ${recoveredMs}ms",
                mapOf("durationMs" to recoveredMs.toString())
            )
        }
    }

    private fun reportHang(elapsedMs: Long, severe: Boolean, stack: Array<StackTraceElement>?) {
        val topFrames = stack?.take(12)?.joinToString(" <- ") { "${it.className}.${it.methodName}:${it.lineNumber}" }.orEmpty()
        val crumbs = FilmlyLog.recentBreadcrumbs(20).joinToString(" | ")
        val meta = linkedMapOf(
            "elapsedMs" to elapsedMs.toString(),
            "breadcrumbs" to crumbs
        )
        if (topFrames.isNotEmpty()) {
            meta["uiStack"] = topFrames
        }

        if (severe) {
            meta["_skipSentry"] = "1"
            FilmlyLog.error(FilmlyLogCategory.HANG, "疑似卡死：主线程无响应 ≥ ${elapsedMs}ms", meta)
            FilmlySentryClient.shared.captureMessage(
                message = "疑似卡死：主线程无响应 ≥ ${elapsedMs}ms",
                level = FilmlySentryLevel.ERROR,
                category = FilmlyLogCategory.HANG.tag,
                metadata = mapOf("elapsedMs" to elapsedMs.toString(), "uiStack" to topFrames),
                stackTrace = stack,
                fingerprint = "hang:severe"
            )
        } else {
            FilmlyLog.warning(FilmlyLogCategory.HANG, "主线程无响应 ≥ ${elapsedMs}ms", meta)
            FilmlySentryClient.shared.captureMessage(
                message = "主线程无响应 ≥ ${elapsedMs}ms",
                level = FilmlySentryLevel.WARNING,
                category = FilmlyLogCategory.HANG.tag,
                metadata = mapOf("elapsedMs" to elapsedMs.toString(), "uiStack" to topFrames),
                stackTrace = stack,
                fingerprint = "hang:warning"
            )
        }
    }

    private fun isStillRunning(): Boolean = synchronized(lock) { running }
}
