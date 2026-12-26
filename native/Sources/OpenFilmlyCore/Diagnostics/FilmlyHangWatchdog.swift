import Darwin
import Foundation

/// 主线程卡顿看门狗：在后台轻量线程周期性向主队列发送心跳 ping，
/// 当主线程无响应超过阈值时采样主线程真实调用栈、记录卡顿告警及最近 25 条日志面包屑。
public final class FilmlyHangWatchdog: @unchecked Sendable {
    public static let shared = FilmlyHangWatchdog()

    private static let checkInterval: TimeInterval = 0.2
    private static let severeThreshold: TimeInterval = 3.0
    private static let suspendTolerance: TimeInterval = 1.5

    private let lock = NSLock()
    private var isRunning = false
    private var isForegroundActive = true
    private var threshold: TimeInterval = 0.8
    private var pingSentAt: TimeInterval?
    private var pingToken: UInt64 = 0
    private var reportedWarning = false
    private var reportedSevere = false
    private var mainMachThread: thread_t = thread_t(MACH_PORT_NULL)
    private var workerThread: Thread?

    private init() {}

    /// 启动看门狗监听；重复调用仅更新阈值。
    public func start(threshold: TimeInterval = 0.8) {
        lock.lock()
        self.threshold = max(0.3, threshold)
        guard !isRunning else {
            lock.unlock()
            return
        }
        isRunning = true
        pingSentAt = nil
        pingToken &+= 1
        reportedWarning = false
        reportedSevere = false

        let thread = Thread { [weak self] in
            self?.runLoop()
        }
        thread.name = "com.openfilmly.hang-watchdog"
        thread.qualityOfService = .utility
        self.workerThread = thread
        lock.unlock()

        // 记录主线程 Mach 句柄，卡顿时可在后台安全采样主线程真实栈帧
        DispatchQueue.main.async { [weak self] in
            self?.recordMainThreadPort()
        }

        thread.start()
        FilmlyLog.info(.hang, "主线程看门狗已启动", ["thresholdMs": "\(Int((max(0.3, threshold) * 1000).rounded()))"])
    }

    /// 随前台生命周期暂停/恢复监测，避免 App 进入非活跃或后台挂起阶段产生误报。
    public func setForegroundActive(_ active: Bool) {
        lock.lock()
        let changed = (isForegroundActive != active)
        isForegroundActive = active
        if !active || changed {
            pingSentAt = nil
            pingToken &+= 1
            reportedWarning = false
            reportedSevere = false
        }
        lock.unlock()
    }

    /// 停止看门狗并清理当前待响应心跳。
    public func stop() {
        lock.lock()
        guard isRunning else {
            lock.unlock()
            return
        }
        isRunning = false
        pingSentAt = nil
        pingToken &+= 1
        reportedWarning = false
        reportedSevere = false
        let thread = workerThread
        workerThread = nil
        lock.unlock()

        thread?.cancel()
        FilmlyLog.info(.hang, "主线程看门狗已停止")
    }

    private func recordMainThreadPort() {
        let port = mach_thread_self()
        lock.lock()
        mainMachThread = port
        lock.unlock()
    }

    private func runLoop() {
        var lastLoopAt = ProcessInfo.processInfo.systemUptime

        while true {
            Thread.sleep(forTimeInterval: Self.checkInterval)
            let now = ProcessInfo.processInfo.systemUptime
            let stepDelta = now - lastLoopAt
            lastLoopAt = now

            enum Action {
                case exit
                case dispatchPing(token: UInt64)
                case reportWarning(elapsedMs: Int, mainThread: thread_t)
                case reportSevere(elapsedMs: Int, mainThread: thread_t)
                case none
            }

            let action: Action = {
                lock.lock()
                defer { lock.unlock() }

                guard isRunning, !Thread.current.isCancelled else {
                    return .exit
                }

                // 非活跃/后台阶段不检测主线程响应，防止系统节流或挂起引发误报。
                guard isForegroundActive else {
                    pingSentAt = nil
                    reportedWarning = false
                    reportedSevere = false
                    return .none
                }

                // 若后台 sleep 超出正常间隔过多，说明进程曾被系统挂起或调试器暂停，重置状态避免误报。
                if stepDelta > Self.checkInterval + Self.suspendTolerance {
                    pingSentAt = nil
                    pingToken &+= 1
                    reportedWarning = false
                    reportedSevere = false
                    return .none
                }

                guard let sentAt = pingSentAt else {
                    pingSentAt = now
                    pingToken &+= 1
                    reportedWarning = false
                    reportedSevere = false
                    return .dispatchPing(token: pingToken)
                }

                let stalled = now - sentAt
                let elapsedMs = Int((stalled * 1000).rounded())

                if stalled >= Self.severeThreshold && !reportedSevere {
                    reportedSevere = true
                    if !reportedWarning {
                        reportedWarning = true
                    }
                    return .reportSevere(elapsedMs: elapsedMs, mainThread: mainMachThread)
                }

                if stalled >= threshold && !reportedWarning {
                    reportedWarning = true
                    return .reportWarning(elapsedMs: elapsedMs, mainThread: mainMachThread)
                }

                return .none
            }()

            switch action {
            case .exit:
                return
            case .dispatchPing(let token):
                DispatchQueue.main.async { [weak self] in
                    self?.handlePong(token: token)
                }
            case .reportWarning(let elapsedMs, let mainThread):
                let mainFrames = FilmlyBacktrace.captureThread(mainThread)
                let crumbs = FilmlyLog.recentBreadcrumbs(25).joined(separator: " | ")
                FilmlyLog.warning(.hang, "主线程无响应 ≥ \(elapsedMs)ms", [
                    "elapsedMs": "\(elapsedMs)",
                    "frames": "\(mainFrames.count)",
                    "breadcrumbs": crumbs,
                ])
                FilmlySentryClient.shared.captureMessage(
                    "主线程无响应 ≥ \(elapsedMs)ms",
                    level: .warning,
                    category: FilmlyLogCategory.hang.rawValue,
                    metadata: ["elapsedMs": "\(elapsedMs)"],
                    fingerprint: "hang:warning",
                    attachStacktrace: !mainFrames.isEmpty,
                    stackFrames: mainFrames.isEmpty ? nil : mainFrames,
                    exceptionType: mainFrames.isEmpty ? nil : "AppHangWarning",
                    threadName: "main"
                )
            case .reportSevere(let elapsedMs, let mainThread):
                let mainFrames = FilmlyBacktrace.captureThread(mainThread)
                let crumbs = FilmlyLog.recentBreadcrumbs(25).joined(separator: " | ")
                FilmlyLog.error(.hang, "疑似卡死：主线程无响应 ≥ \(elapsedMs)ms", [
                    "elapsedMs": "\(elapsedMs)",
                    "frames": "\(mainFrames.count)",
                    "breadcrumbs": crumbs,
                    "_skipSentry": "1",
                ])
                FilmlySentryClient.shared.captureMessage(
                    "疑似卡死：主线程无响应 ≥ \(elapsedMs)ms",
                    level: .error,
                    category: FilmlyLogCategory.hang.rawValue,
                    metadata: ["elapsedMs": "\(elapsedMs)"],
                    fingerprint: "hang:severe",
                    attachStacktrace: !mainFrames.isEmpty,
                    stackFrames: mainFrames.isEmpty ? nil : mainFrames,
                    exceptionType: "AppHang",
                    threadName: "main"
                )
            case .none:
                break
            }
        }
    }

    private func handlePong(token: UInt64) {
        let recoveredDurationMs: Int?
        let currentPort = mach_thread_self()
        lock.lock()
        if mainMachThread == thread_t(MACH_PORT_NULL) {
            mainMachThread = currentPort
        }
        guard pingToken == token, let sentAt = pingSentAt else {
            lock.unlock()
            return
        }
        let durationMs = Int(((ProcessInfo.processInfo.systemUptime - sentAt) * 1000).rounded())
        let shouldReportRecovery = reportedWarning
        pingSentAt = nil
        reportedWarning = false
        reportedSevere = false
        lock.unlock()

        recoveredDurationMs = shouldReportRecovery ? durationMs : nil
        if let recoveredDurationMs {
            FilmlyLog.notice(.hang, "主线程恢复，卡顿总时长 \(recoveredDurationMs)ms", [
                "durationMs": "\(recoveredDurationMs)",
            ])
        }
    }
}
