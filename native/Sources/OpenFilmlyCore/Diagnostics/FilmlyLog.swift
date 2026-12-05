import Foundation
import OSLog

/// 日志功能域分类。
public enum FilmlyLogCategory: String, Sendable, CaseIterable {
    case app
    case lifecycle
    case navigation
    case orientation
    case playback
    case hang
    case data
    case network
    case agent
    case ui
}

/// 日志严重级别。
public enum FilmlyLogLevel: String, Sendable {
    case debug
    case info
    case notice
    case warning
    case error
    case fault

    fileprivate var tag: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO"
        case .notice: "NOTICE"
        case .warning: "WARN"
        case .error: "ERROR"
        case .fault: "FAULT"
        }
    }
}

/// 进程级结构化诊断日志器。
///
/// 约定：严禁向 message 或 metadata 写入密码、token、API key、SMB 凭据或带鉴权参数的 URL。
public enum FilmlyLog {
    private static let subsystem = "com.openfilmly.openFilmly"
    private static let maxFileBytes: UInt64 = 2 * 1024 * 1024
    private static let maxTotalBytes: UInt64 = 20 * 1024 * 1024
    private static let maxRetentionSeconds: TimeInterval = 7 * 24 * 60 * 60
    private static let maxBreadcrumbs = 300

    private static let storage = Storage()

    /// 供 `MetricKit` 等模块复用的诊断根目录（`Application Support/Diagnostics`）。
    public static var diagnosticsDirectory: URL { storage.diagnosticsDirectory }

    /// 滚动日志文件所在目录（`Application Support/Diagnostics/Logs`）。
    public static var logDirectory: URL { storage.logDirectory }

    /// 初始化诊断日志系统（全局仅执行一次）：创建目录、清理过期文件并写入启动环境信息。
    public static func bootstrap() {
        _ = bootstrapOnce
    }

    private static let bootstrapOnce: Void = {
        storage.prepareDirectories()
        let meta = collectLaunchMetadata()
        storage.enqueueCleanup()
        info(.app, "诊断日志系统已启动", meta)
    }()

    public static func debug(
        _ category: FilmlyLogCategory,
        _ message: @autoclosure () -> String,
        _ metadata: [String: String] = [:]
    ) {
        record(level: .debug, category: category, message: message(), metadata: metadata)
    }

    public static func info(
        _ category: FilmlyLogCategory,
        _ message: @autoclosure () -> String,
        _ metadata: [String: String] = [:]
    ) {
        record(level: .info, category: category, message: message(), metadata: metadata)
    }

    public static func notice(
        _ category: FilmlyLogCategory,
        _ message: @autoclosure () -> String,
        _ metadata: [String: String] = [:]
    ) {
        record(level: .notice, category: category, message: message(), metadata: metadata)
    }

    public static func warning(
        _ category: FilmlyLogCategory,
        _ message: @autoclosure () -> String,
        _ metadata: [String: String] = [:]
    ) {
        record(level: .warning, category: category, message: message(), metadata: metadata)
    }

    public static func error(
        _ category: FilmlyLogCategory,
        _ message: @autoclosure () -> String,
        _ metadata: [String: String] = [:]
    ) {
        record(level: .error, category: category, message: message(), metadata: metadata)
    }

    public static func fault(
        _ category: FilmlyLogCategory,
        _ message: @autoclosure () -> String,
        _ metadata: [String: String] = [:]
    ) {
        record(level: .fault, category: category, message: message(), metadata: metadata)
    }

    /// 测量异步操作耗时；超出 `threshold` 秒时自动升级为 `warning`。
    public static func measure<T>(
        _ category: FilmlyLogCategory,
        _ name: String,
        threshold: Double = 0.3,
        isolation: isolated (any Actor)? = #isolation,
        body: () async throws -> T
    ) async rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let result = try await body()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let ms = Int((elapsed * 1000).rounded())
            let meta = ["op": name, "elapsedMs": "\(ms)"]
            if elapsed >= threshold {
                warning(category, "操作耗时过长: \(name)", meta)
            } else {
                info(category, "操作完成: \(name)", meta)
            }
            return result
        } catch {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let ms = Int((elapsed * 1000).rounded())
            warning(category, "操作失败: \(name)", [
                "op": name,
                "elapsedMs": "\(ms)",
                "error": error.localizedDescription,
            ])
            throw error
        }
    }

    /// 返回最近 `n` 条日志面包屑（按时间从旧到新）。
    public static func recentBreadcrumbs(_ n: Int) -> [String] {
        guard n > 0 else { return [] }
        return storage.recentBreadcrumbs(n)
    }

    /// 阻塞等待所有待写入磁盘的日志落盘（用于测试或导出前刷新）。
    public static func flush() {
        storage.flush()
    }

    /// 将 `Diagnostics` 目录打包为临时 zip 文件供系统分享或导出。
    public static func exportArchive() throws -> URL {
        _ = bootstrapOnce
        flush()
        storage.prepareDirectories()

        let stamp = storage.archiveTimestampString()
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenFilmly-Diagnostics-\(stamp).zip")
        try? FileManager.default.removeItem(at: destination)

        let box = ArchiveResultBox()
        var coordError: NSError?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            readingItemAt: storage.diagnosticsDirectory,
            options: [.forUploading],
            error: &coordError
        ) { zippedURL in
            do {
                try FileManager.default.copyItem(at: zippedURL, to: destination)
                box.url = destination
            } catch {
                box.error = error
            }
        }

        if let error = box.error ?? coordError {
            throw error
        }
        guard let url = box.url else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    // MARK: - 内部实现

    private static func record(
        level: FilmlyLogLevel,
        category: FilmlyLogCategory,
        message: String,
        metadata: [String: String]
    ) {
        let timestamp = storage.timestampString(for: Date())
        let suffix = formatMetadata(metadata)
        let line = suffix.isEmpty
            ? "\(timestamp) [\(level.tag)] [\(category.rawValue)] \(message)"
            : "\(timestamp) [\(level.tag)] [\(category.rawValue)] \(message) \(suffix)"

        storage.appendBreadcrumb(line)
        storage.logToSystem(level: level, category: category, line: message + (suffix.isEmpty ? "" : " " + suffix))
        storage.enqueueLine(line)

        if (level == .error || level == .fault), metadata["_skipSentry"] == nil {
            FilmlySentryClient.shared.captureMessage(
                message,
                level: level == .fault ? .fatal : .error,
                category: category.rawValue,
                metadata: metadata
            )
        }
    }

    private static func formatMetadata(_ metadata: [String: String]) -> String {
        guard !metadata.isEmpty else { return "" }
        return metadata.keys.sorted().map { key in
            let sanitized = (metadata[key] ?? "")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return "\(key)=\(sanitized)"
        }.joined(separator: " ")
    }

    private static func collectLaunchMetadata() -> [String: String] {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildNumber = info?["CFBundleVersion"] as? String ?? "unknown"
        let model = deviceModelIdentifier()
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let language = Locale.preferredLanguages.first ?? "unknown"
        #if DEBUG
        let buildType = "DEBUG"
        #else
        let buildType = "RELEASE"
        #endif
        return [
            "version": "\(shortVersion)(\(buildNumber))",
            "model": model,
            "os": osVersion,
            "lang": language,
            "build": buildType,
        ]
    }

    private static func deviceModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafePointer(to: &systemInfo.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { cString in
                String(cString: cString)
            }
        }
    }

    private final class ArchiveResultBox: @unchecked Sendable {
        var url: URL?
        var error: Error?
    }

    private final class Storage: @unchecked Sendable {
        let diagnosticsDirectory: URL
        let logDirectory: URL
        let metricKitDirectory: URL

        private let loggers: [FilmlyLogCategory: Logger]
        private let fileQueue = DispatchQueue(label: "filmly.log.file", qos: .utility)
        private let lock = NSLock()
        private var breadcrumbs: [String] = []

        private let timestampFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
            return formatter
        }()

        private let dayFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter
        }()

        private let archiveFormatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            return formatter
        }()

        init() {
            let baseSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            self.diagnosticsDirectory = baseSupport.appendingPathComponent("Diagnostics", isDirectory: true)
            self.logDirectory = diagnosticsDirectory.appendingPathComponent("Logs", isDirectory: true)
            self.metricKitDirectory = diagnosticsDirectory.appendingPathComponent("MetricKit", isDirectory: true)

            var map: [FilmlyLogCategory: Logger] = [:]
            for category in FilmlyLogCategory.allCases {
                map[category] = Logger(subsystem: FilmlyLog.subsystem, category: category.rawValue)
            }
            self.loggers = map
        }

        func prepareDirectories() {
            let fm = FileManager.default
            try? fm.createDirectory(at: diagnosticsDirectory, withIntermediateDirectories: true)
            try? fm.createDirectory(at: logDirectory, withIntermediateDirectories: true)
            try? fm.createDirectory(at: metricKitDirectory, withIntermediateDirectories: true)
        }

        func timestampString(for date: Date) -> String {
            lock.lock()
            let text = timestampFormatter.string(from: date)
            lock.unlock()
            return text
        }

        func archiveTimestampString() -> String {
            lock.lock()
            let text = archiveFormatter.string(from: Date())
            lock.unlock()
            return text
        }

        func appendBreadcrumb(_ line: String) {
            lock.lock()
            breadcrumbs.append(line)
            if breadcrumbs.count > FilmlyLog.maxBreadcrumbs {
                breadcrumbs.removeFirst(breadcrumbs.count - FilmlyLog.maxBreadcrumbs)
            }
            lock.unlock()
        }

        func recentBreadcrumbs(_ n: Int) -> [String] {
            lock.lock()
            let slice = Array(breadcrumbs.suffix(n))
            lock.unlock()
            return slice
        }

        func logToSystem(level: FilmlyLogLevel, category: FilmlyLogCategory, line: String) {
            guard let logger = loggers[category] else { return }
            switch level {
            case .debug:
                logger.debug("\(line, privacy: .public)")
            case .info:
                logger.info("\(line, privacy: .public)")
            case .notice:
                logger.notice("\(line, privacy: .public)")
            case .warning:
                logger.warning("\(line, privacy: .public)")
            case .error:
                logger.error("\(line, privacy: .public)")
            case .fault:
                logger.fault("\(line, privacy: .public)")
            }
        }

        func enqueueLine(_ line: String) {
            let dayString: String
            lock.lock()
            dayString = dayFormatter.string(from: Date())
            lock.unlock()

            fileQueue.async { [self] in
                appendToRollingFile(line: line, dayString: dayString)
            }
        }

        func enqueueCleanup() {
            fileQueue.async { [self] in
                cleanupOldLogs()
            }
        }

        func flush() {
            fileQueue.sync {}
        }

        private func appendToRollingFile(line: String, dayString: String) {
            let fm = FileManager.default
            if !fm.fileExists(atPath: logDirectory.path) {
                try? fm.createDirectory(at: logDirectory, withIntermediateDirectories: true)
            }

            let targetURL = activeLogFileURL(dayString: dayString)
            guard let data = (line + "\n").data(using: .utf8) else { return }

            if !fm.fileExists(atPath: targetURL.path) {
                fm.createFile(atPath: targetURL.path, contents: data)
                return
            }

            if let handle = try? FileHandle(forWritingTo: targetURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }

        private func activeLogFileURL(dayString: String) -> URL {
            let fm = FileManager.default
            var index = 0
            while true {
                let name = index == 0 ? "filmly-\(dayString).log" : "filmly-\(dayString)-\(index).log"
                let url = logDirectory.appendingPathComponent(name)
                guard fm.fileExists(atPath: url.path) else {
                    return url
                }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) } ?? 0
                if size < FilmlyLog.maxFileBytes {
                    return url
                }
                index += 1
            }
        }

        private func cleanupOldLogs() {
            let fm = FileManager.default
            let cutoff = Date().addingTimeInterval(-FilmlyLog.maxRetentionSeconds)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]

            var retainedFiles: [(url: URL, modDate: Date, size: UInt64)] = []
            for directory in [logDirectory, metricKitDirectory] {
                guard let urls = try? fm.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                ) else {
                    continue
                }
                for url in urls {
                    guard let values = try? url.resourceValues(forKeys: keys),
                          values.isRegularFile == true else {
                        continue
                    }
                    let modDate = values.contentModificationDate ?? .distantPast
                    let size = UInt64(max(0, values.fileSize ?? 0))
                    if modDate < cutoff {
                        try? fm.removeItem(at: url)
                    } else {
                        retainedFiles.append((url: url, modDate: modDate, size: size))
                    }
                }
            }

            var totalBytes = retainedFiles.reduce(UInt64(0)) { $0 + $1.size }
            guard totalBytes > FilmlyLog.maxTotalBytes else { return }

            let sortedOldestFirst = retainedFiles.sorted { $0.modDate < $1.modDate }
            for entry in sortedOldestFirst {
                guard totalBytes > FilmlyLog.maxTotalBytes else { break }
                try? fm.removeItem(at: entry.url)
                totalBytes = totalBytes >= entry.size ? (totalBytes - entry.size) : 0
            }
        }
    }
}
