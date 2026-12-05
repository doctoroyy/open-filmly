import Foundation

#if canImport(MetricKit)
import MetricKit

/// MetricKit 线上诊断与性能指标收集器：
/// 将系统回传的卡顿（Hang）与崩溃（Crash）载荷保存至 `Diagnostics/MetricKit/` 并记录摘要日志。
public final class FilmlyMetricKitReporter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    public static let shared = FilmlyMetricKitReporter()

    private let lock = NSLock()
    private var isStarted = false

    private override init() {
        super.init()
    }

    /// 向系统 `MXMetricManager` 注册诊断接收器（幂等）。
    public func start() {
        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true
        lock.unlock()

        MXMetricManager.shared.add(self)
        FilmlyLog.info(.app, "MetricKit 诊断接收器已注册")
    }

    nonisolated public func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard !payloads.isEmpty else { return }
        let directory = FilmlyLog.diagnosticsDirectory.appendingPathComponent("MetricKit", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())

        for (index, payload) in payloads.enumerated() {
            let fileURL = directory.appendingPathComponent("diag-\(stamp)-\(index).json")
            let data = payload.jsonRepresentation()
            try? data.write(to: fileURL, options: [.atomic])

            let hangCount = payload.hangDiagnostics?.count ?? 0
            let crashCount = payload.crashDiagnostics?.count ?? 0
            let cpuCount = payload.cpuExceptionDiagnostics?.count ?? 0
            let diskCount = payload.diskWriteExceptionDiagnostics?.count ?? 0

            let meta = [
                "hang": "\(hangCount)",
                "crash": "\(crashCount)",
                "cpuException": "\(cpuCount)",
                "diskWrite": "\(diskCount)",
                "file": fileURL.lastPathComponent,
                "_skipSentry": "1",
            ]
            FilmlyLog.error(.hang, "收到 MetricKit 诊断载荷", meta)
            if crashCount > 0 || hangCount > 0 {
                FilmlySentryClient.shared.captureMessage(
                    "MetricKit 诊断报告: crash=\(crashCount), hang=\(hangCount)",
                    level: crashCount > 0 ? .fatal : .error,
                    category: "metrickit",
                    metadata: meta,
                    fingerprint: "metrickit:\(stamp):\(index)"
                )
            }
        }
    }

    nonisolated public func didReceive(_ payloads: [MXMetricPayload]) {
        guard !payloads.isEmpty else { return }
        FilmlyLog.info(.app, "收到 MetricKit 性能指标汇总", [
            "payloadCount": "\(payloads.count)",
        ])
    }
}
#endif
