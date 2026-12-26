import Foundation

/// 解析后的 Sentry DSN 结构，支持标准 SaaS 与带子路径的自托管实例。
public struct FilmlySentryDSN: Sendable, Equatable {
    public let raw: String
    public let publicKey: String
    public let projectId: String
    public let envelopeURL: URL

    /// 解析形如 `https://<publicKey>@<host>[:port][/<basePath>]/<projectId>` 的 DSN。
    public static func parse(_ raw: String) -> FilmlySentryDSN? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host, !host.isEmpty,
              let publicKey = components.user, !publicKey.isEmpty else {
            return nil
        }

        let segments = components.path
            .split(separator: "/")
            .map(String.init)
            .filter { !$0.isEmpty }
        guard let projectId = segments.last, !projectId.isEmpty else {
            return nil
        }

        let baseSegments = segments.dropLast()
        let basePath = baseSegments.isEmpty ? "" : "/" + baseSegments.joined(separator: "/")
        var target = URLComponents()
        target.scheme = scheme
        target.host = host
        target.port = components.port
        target.path = "\(basePath)/api/\(projectId)/envelope/"

        guard let envelopeURL = target.url else { return nil }
        return FilmlySentryDSN(
            raw: trimmed,
            publicKey: publicKey,
            projectId: projectId,
            envelopeURL: envelopeURL
        )
    }
}

/// Sentry 事件严重级别。
public enum FilmlySentryLevel: String, Sendable {
    case warning
    case error
    case fatal
}

/// Sentry 事件关联用户信息（默认绑定本机持久化匿名安装 ID，不含敏感凭据）。
public struct FilmlySentryUser: Sendable, Equatable {
    public let id: String
    public let username: String?
    public let email: String?

    public init(id: String, username: String? = nil, email: String? = nil) {
        self.id = id
        self.username = username
        self.email = email
    }

    func toSentryDictionary() -> [String: String] {
        var dict: [String: String] = ["id": FilmlySentryClient.sanitizeString(id)]
        if let username, !username.isEmpty {
            dict["username"] = FilmlySentryClient.sanitizeString(username)
        }
        if let email, !email.isEmpty {
            dict["email"] = FilmlySentryClient.sanitizeString(email)
        }
        return dict
    }
}

/// 零外部依赖的官方 Sentry Envelope v7 客户端。
///
/// 功能涵盖：
/// - 标准 3 行 Envelope 序列化与 `X-Sentry-Auth` 认证头；
/// - 凭据与敏感参数自动脱敏；
/// - 60 秒指纹去重与每分钟 20 条限流；
/// - 离线 `Diagnostics/SentryOutbox/` 持久化与后台串行重放；
/// - `NSException` 未捕获崩溃同步落盘。
public final class FilmlySentryClient: @unchecked Sendable {
    public static let shared = FilmlySentryClient()

    private static let sdkClientHeader = "open-filmly/2.0.2"

    /// Open Filmly 官方 Sentry 项目的内置默认 DSN（open-filmly.sentry.io）。
    /// DSN 仅含公开写入密钥，用于匿名崩溃、错误与卡顿诊断上报；用户可在设置中关闭上报或填写自有 DSN。
    public static let builtInDefaultDSN = "https://439bb46082e2d0885d8e3bdc41d6decb@o4512655152906240.ingest.us.sentry.io/4512657584816128"
    private static let maxOutboxFiles = 30
    private static let dedupeWindowSeconds: TimeInterval = 60
    private static let maxEventsPerMinute = 20
    private static let maxBreadcrumbs = 40

    private static let sensitiveKeyKeywords = [
        "password", "passwd", "token", "secret", "apikey", "api_key", "authorization",
    ]

    private let lock = NSLock()
    private let sendQueue = DispatchQueue(label: "filmly.sentry.send", qos: .utility)
    private let outboxDirectory: URL
    private let transportProvider: () -> any HTTPTransport

    private var enabled: Bool = true
    private var configuredDsnRaw: String = ""
    private var resolvedDsn: FilmlySentryDSN?
    private var lastSentByFingerprint: [String: TimeInterval] = [:]
    private var recentEventTimestamps: [TimeInterval] = []
    private var isFlushingOutbox = false
    private var configuredUser: FilmlySentryUser?

    private nonisolated(unsafe) static var previousExceptionHandler: (@convention(c) (NSException) -> Void)?
    private nonisolated(unsafe) static var crashHandlerInstalled = false
    private static let crashHandlerLock = NSLock()

    public init(
        outboxDirectory: URL? = nil,
        transport: (any HTTPTransport)? = nil
    ) {
        self.outboxDirectory = outboxDirectory ?? FilmlyLog.diagnosticsDirectory.appendingPathComponent("SentryOutbox", isDirectory: true)
        if let transport {
            self.transportProvider = { transport }
        } else {
            self.transportProvider = { URLSessionHTTPTransport.shared }
        }
    }

    /// 配置上报开关与 DSN，优先级：显式配置 → 环境变量 → Info.plist → 内置默认 DSN。
    public func configure(dsn: String, enabled: Bool) {
        let effectiveRaw = Self.resolveEffectiveDsnRaw(configured: dsn)
        let parsed = effectiveRaw.flatMap { FilmlySentryDSN.parse($0) }

        lock.lock()
        self.enabled = enabled
        self.configuredDsnRaw = dsn
        self.resolvedDsn = parsed
        lock.unlock()

        if enabled && parsed != nil {
            scheduleOutboxFlush()
        }
    }

    /// 设置当前上报关联的 Sentry 用户标识；传 `nil` 时回退到本机持久化匿名安装 ID。
    public func setUser(_ user: FilmlySentryUser?) {
        lock.lock()
        configuredUser = user
        lock.unlock()
    }

    /// 当前生效的 Sentry 用户信息（始终保证携带稳定的 `id`）。
    public var currentUser: FilmlySentryUser {
        lock.lock()
        let explicit = configuredUser
        lock.unlock()
        if let explicit, !explicit.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicit
        }
        return FilmlySentryUser(id: FilmlyUserIdentity.shared.userId)
    }

    /// 当前解析出的有效 DSN（若未开启或无有效 DSN 返回 nil）。
    public var activeDSN: FilmlySentryDSN? {
        lock.lock()
        defer { lock.unlock() }
        return enabled ? resolvedDsn : nil
    }

    /// 注册 `NSException` 未捕获崩溃处理器（链式保留原有处理器）。
    public func installCrashHandler() {
        Self.crashHandlerLock.lock()
        defer { Self.crashHandlerLock.unlock() }
        guard !Self.crashHandlerInstalled else { return }
        Self.crashHandlerInstalled = true
        Self.previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            FilmlySentryClient.shared.recordUncaughtExceptionSynchronously(exception)
            if let prev = FilmlySentryClient.previousExceptionHandler {
                prev(exception)
            }
        }
    }

    /// 异步上报一般告警、卡顿或错误消息（默认附带调用栈与 Mach-O 镜像元信息以支持源码符号化）。
    public func captureMessage(
        _ message: String,
        level: FilmlySentryLevel = .error,
        category: String = "app",
        metadata: [String: String] = [:],
        fingerprint: String? = nil,
        attachStacktrace: Bool = true,
        stackFrames: [FilmlyStackFrame]? = nil,
        exceptionType: String? = nil,
        threadName: String? = nil
    ) {
        guard let dsn = activeDSN else { return }
        let fp = fingerprint ?? "\(category):\(level.rawValue):\(message.prefix(120))"
        guard allowEvent(fingerprint: fp) else { return }

        let frames: [FilmlyStackFrame]?
        if let stackFrames {
            frames = stackFrames
        } else if attachStacktrace {
            frames = FilmlyBacktrace.captureCurrentThread(skipFrames: 2)
        } else {
            frames = nil
        }
        let debugImages = frames.flatMap { list in
            list.isEmpty ? nil : FilmlyBacktrace.collectDebugImages(forAddresses: list.map(\.instructionAddr))
        }

        guard let envelopeData = Self.buildEnvelopeData(
            dsn: dsn,
            level: level,
            category: category,
            message: exceptionType == nil ? message : nil,
            exceptionType: exceptionType,
            exceptionValue: exceptionType == nil ? nil : message,
            stackSymbols: nil,
            stackFrames: frames,
            debugImages: debugImages,
            user: currentUser,
            threadName: threadName,
            metadata: metadata,
            breadcrumbs: FilmlyLog.recentBreadcrumbs(Self.maxBreadcrumbs)
        ) else { return }

        enqueueDelivery(envelopeData: envelopeData, dsn: dsn)
    }

    /// 异步上报结构化异常（含指令地址栈帧与 Mach-O 镜像元信息）。
    public func captureException(
        type: String,
        value: String,
        stackSymbols: [String] = [],
        stackFrames: [FilmlyStackFrame]? = nil,
        level: FilmlySentryLevel = .error,
        category: String = "app",
        metadata: [String: String] = [:]
    ) {
        guard let dsn = activeDSN else { return }
        let fp = "\(category):\(type):\(value.prefix(120))"
        guard allowEvent(fingerprint: fp) else { return }

        let frames = stackFrames ?? (stackSymbols.isEmpty ? FilmlyBacktrace.captureCurrentThread(skipFrames: 2) : nil)
        let debugImages = frames.flatMap { list in
            list.isEmpty ? nil : FilmlyBacktrace.collectDebugImages(forAddresses: list.map(\.instructionAddr))
        }

        guard let envelopeData = Self.buildEnvelopeData(
            dsn: dsn,
            level: level,
            category: category,
            message: nil,
            exceptionType: type,
            exceptionValue: value,
            stackSymbols: stackSymbols,
            stackFrames: frames,
            debugImages: debugImages,
            user: currentUser,
            metadata: metadata,
            breadcrumbs: FilmlyLog.recentBreadcrumbs(Self.maxBreadcrumbs)
        ) else { return }

        enqueueDelivery(envelopeData: envelopeData, dsn: dsn)
    }

    /// 同步将未捕获崩溃写入离线 Outbox（供崩溃处理器调用，绝不阻塞网络）。
    public func recordUncaughtExceptionSynchronously(_ exception: NSException) {
        let name = exception.name.rawValue
        let reason = exception.reason ?? "Unknown NSException"
        let symbols = exception.callStackSymbols
        let returnAddresses = exception.callStackReturnAddresses.map(\.uint64Value)
        let frames = returnAddresses.isEmpty
            ? FilmlyBacktrace.captureCurrentThread(skipFrames: 1)
            : FilmlyBacktrace.frames(fromAddresses: returnAddresses)
        let debugImages = frames.isEmpty
            ? nil
            : FilmlyBacktrace.collectDebugImages(forAddresses: frames.map(\.instructionAddr))

        FilmlyLog.fault(.app, "捕获未处理 NSException: \(name)", [
            "reason": Self.sanitizeString(reason),
            "frames": "\(max(symbols.count, frames.count))",
            "_skipSentry": "1",
        ])
        FilmlyLog.flush()

        guard let dsn = activeDSN else { return }
        guard let envelopeData = Self.buildEnvelopeData(
            dsn: dsn,
            level: .fatal,
            category: "crash",
            message: nil,
            exceptionType: name,
            exceptionValue: reason,
            stackSymbols: symbols,
            stackFrames: frames,
            debugImages: debugImages,
            user: currentUser,
            metadata: ["mechanism": "NSUncaughtExceptionHandler"],
            breadcrumbs: FilmlyLog.recentBreadcrumbs(Self.maxBreadcrumbs)
        ) else { return }

        writeToOutbox(envelopeData)
    }

    /// 触发离线队列重放并等待完成（主要用于测试与手动同步）。
    public func flushOutbox() async {
        guard let dsn = activeDSN else { return }
        let files = listOutboxFiles()
        guard !files.isEmpty else { return }
        let transport = transportProvider()
        for fileURL in files {
            guard let data = try? Data(contentsOf: fileURL) else {
                try? FileManager.default.removeItem(at: fileURL)
                continue
            }
            if await sendEnvelope(data, dsn: dsn, transport: transport) {
                try? FileManager.default.removeItem(at: fileURL)
            } else {
                break
            }
        }
    }

    // MARK: - Envelope 构造与脱敏（internal 便于单测直测）

    static func resolveEffectiveDsnRaw(
        configured: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        builtInDefault: String? = nil
    ) -> String? {
        let trimmedConfig = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedConfig.isEmpty { return trimmedConfig }

        for key in ["FILMLY_SENTRY_DSN", "SENTRY_DSN"] {
            if let val = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                return val
            }
        }

        if let plistDsn = infoDictionary?["FilmlySentryDSN"] as? String {
            let trimmed = plistDsn.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        // 单元测试进程不启用内置默认 DSN，避免测试把错误日志真实发送到 Sentry。
        if let builtInDefault { return builtInDefault }
        if isRunningUnitTests(environment: environment) { return nil }

        return builtInDefaultDSN
    }

    /// 判断当前进程是否为 XCTest 单元测试进程。
    static func isRunningUnitTests(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil {
            return true
        }
        return NSClassFromString("XCTestCase") != nil || NSClassFromString("XCTest") != nil
    }

    static func buildAuthHeader(publicKey: String) -> String {
        "Sentry sentry_version=7, sentry_key=\(publicKey), sentry_client=\(sdkClientHeader)"
    }

    static func sanitizeString(_ raw: String) -> String {
        var text = raw
        // 脱敏 URL 中的 user:pass@ 凭据
        text = text.replacingOccurrences(
            of: #"://[^/\s:@]+:[^/\s@]+@"#,
            with: "://[REDACTED]@",
            options: .regularExpression
        )
        // 脱敏常见查询参数中的 sign=xxx / token=xxx / api_key=xxx
        text = text.replacingOccurrences(
            of: #"(?i)\b(sign|token|api_key|apikey|password|passwd|secret)=[^&\s]+"#,
            with: "$1=[REDACTED]",
            options: .regularExpression
        )
        return text
    }

    static func sanitizeMetadata(_ metadata: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in metadata {
            if key.hasPrefix("_") { continue }
            let lower = key.lowercased()
            if sensitiveKeyKeywords.contains(where: { lower.contains($0) }) {
                result[key] = "[REDACTED]"
            } else {
                result[key] = sanitizeString(value)
            }
        }
        return result
    }

    static func buildEnvelopeData(
        dsn: FilmlySentryDSN,
        level: FilmlySentryLevel,
        category: String,
        message: String?,
        exceptionType: String?,
        exceptionValue: String?,
        stackSymbols: [String]?,
        stackFrames: [FilmlyStackFrame]? = nil,
        debugImages: [FilmlyDebugImage]? = nil,
        user: FilmlySentryUser? = nil,
        threadName: String? = nil,
        metadata: [String: String],
        breadcrumbs: [String]
    ) -> Data? {
        let eventId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let isoNow = iso8601UTCString(Date())

        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "2.0.0"
        let buildNumber = info?["CFBundleVersion"] as? String ?? "1"
        let release = "com.openfilmly.openFilmly@\(shortVersion)+\(buildNumber)"

        #if DEBUG
        let environment = "debug"
        #else
        let environment = "production"
        #endif

        #if os(iOS)
        let platformTag = "ios"
        let osName = "iOS"
        #elseif os(macOS)
        let platformTag = "macos"
        let osName = "macOS"
        #else
        let platformTag = "apple"
        let osName = "Apple"
        #endif

        let cleanMeta = sanitizeMetadata(metadata)
        let cleanBreadcrumbs: [[String: Any]] = breadcrumbs.suffix(maxBreadcrumbs).map { line in
            [
                "category": "filmly.log",
                "message": sanitizeString(line),
            ]
        }

        var event: [String: Any] = [
            "event_id": eventId,
            "timestamp": isoNow,
            "platform": "cocoa",
            "level": level.rawValue,
            "logger": "filmly.\(category)",
            "release": release,
            "environment": environment,
            "tags": [
                "platform": platformTag,
                "category": category,
            ],
            "contexts": [
                "os": [
                    "name": osName,
                    "version": ProcessInfo.processInfo.operatingSystemVersionString,
                ],
                "device": [
                    "model": deviceModelIdentifier(),
                ],
                "app": [
                    "app_identifier": "com.openfilmly.openFilmly",
                    "app_version": shortVersion,
                    "app_build": buildNumber,
                ],
            ],
            "breadcrumbs": ["values": cleanBreadcrumbs],
        ]

        if !cleanMeta.isEmpty {
            event["extra"] = cleanMeta
        }

        let effectiveUser = user ?? FilmlySentryUser(id: FilmlyUserIdentity.shared.userId)
        event["user"] = effectiveUser.toSentryDictionary()

        if let message, !message.isEmpty {
            event["message"] = ["formatted": sanitizeString(message)]
        }

        let sentryFrames: [[String: Any]]?
        if let stackFrames, !stackFrames.isEmpty {
            sentryFrames = stackFrames.reversed().map { $0.toSentryDictionary() }
        } else if let stackSymbols, !stackSymbols.isEmpty {
            sentryFrames = stackSymbols.reversed().map { sym in
                [
                    "function": sanitizeString(sym),
                    "in_app": sym.contains("OpenFilmly"),
                ]
            }
        } else {
            sentryFrames = nil
        }

        if let exceptionType {
            var exDict: [String: Any] = [
                "type": sanitizeString(exceptionType),
                "value": sanitizeString(exceptionValue ?? ""),
            ]
            if let sentryFrames {
                exDict["stacktrace"] = ["frames": sentryFrames]
            }
            event["exception"] = ["values": [exDict]]
        } else if let sentryFrames {
            event["threads"] = [
                "values": [
                    [
                        "id": 0,
                        "name": threadName ?? "main",
                        "current": true,
                        "crashed": false,
                        "stacktrace": ["frames": sentryFrames],
                    ],
                ],
            ]
        }

        if let debugImages, !debugImages.isEmpty {
            event["debug_meta"] = [
                "images": debugImages.map { $0.toSentryDictionary() },
            ]
        }

        let envelopeHeader: [String: Any] = [
            "event_id": eventId,
            "sent_at": isoNow,
            "dsn": dsn.raw,
        ]
        let itemHeader: [String: Any] = [
            "type": "event",
            "content_type": "application/json",
        ]

        guard let headerJSON = try? JSONSerialization.data(withJSONObject: envelopeHeader, options: []),
              let itemJSON = try? JSONSerialization.data(withJSONObject: itemHeader, options: []),
              let payloadJSON = try? JSONSerialization.data(withJSONObject: event, options: []) else {
            return nil
        }

        var combined = Data()
        combined.append(headerJSON)
        combined.append(0x0A)
        combined.append(itemJSON)
        combined.append(0x0A)
        combined.append(payloadJSON)
        combined.append(0x0A)
        return combined
    }

    // MARK: - 限流、发送与离线队列

    private func allowEvent(fingerprint: String) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }

        // 清理超过 60s 的滑窗计数
        recentEventTimestamps.removeAll { now - $0 >= 60 }
        guard recentEventTimestamps.count < Self.maxEventsPerMinute else {
            return false
        }

        if let lastSent = lastSentByFingerprint[fingerprint],
           now - lastSent < Self.dedupeWindowSeconds {
            return false
        }

        lastSentByFingerprint[fingerprint] = now
        recentEventTimestamps.append(now)
        return true
    }

    private func enqueueDelivery(envelopeData: Data, dsn: FilmlySentryDSN) {
        let transport = transportProvider()
        sendQueue.async { [weak self] in
            guard let self else { return }
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                let ok = await self.sendEnvelope(envelopeData, dsn: dsn, transport: transport)
                if ok {
                    await self.flushOutbox()
                } else {
                    self.writeToOutbox(envelopeData)
                }
                semaphore.signal()
            }
            semaphore.wait()
        }
    }

    private func scheduleOutboxFlush() {
        lock.lock()
        guard !isFlushingOutbox else {
            lock.unlock()
            return
        }
        isFlushingOutbox = true
        lock.unlock()

        sendQueue.async { [weak self] in
            guard let self else { return }
            let semaphore = DispatchSemaphore(value: 0)
            Task {
                await self.flushOutbox()
                self.finishOutboxFlushFlag()
                semaphore.signal()
            }
            semaphore.wait()
        }
    }

    private func finishOutboxFlushFlag() {
        lock.lock()
        isFlushingOutbox = false
        lock.unlock()
    }

    private func sendEnvelope(_ data: Data, dsn: FilmlySentryDSN, transport: any HTTPTransport) async -> Bool {
        var request = URLRequest(url: dsn.envelopeURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.buildAuthHeader(publicKey: dsn.publicKey), forHTTPHeaderField: "X-Sentry-Auth")
        request.httpBody = data

        do {
            let resp = try await transport.send(request)
            return (200..<300).contains(resp.statusCode)
        } catch {
            return false
        }
    }

    private func writeToOutbox(_ data: Data) {
        let fm = FileManager.default
        try? fm.createDirectory(at: outboxDirectory, withIntermediateDirectories: true)
        let filename = "env-\(UUID().uuidString.lowercased()).envelope"
        let target = outboxDirectory.appendingPathComponent(filename)
        try? data.write(to: target, options: [.atomic])
        pruneOutboxIfNeeded()
    }

    private func listOutboxFiles() -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: outboxDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension == "envelope" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate < rDate
            }
    }

    private func pruneOutboxIfNeeded() {
        let files = listOutboxFiles()
        guard files.count > Self.maxOutboxFiles else { return }
        for url in files.prefix(files.count - Self.maxOutboxFiles) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func iso8601UTCString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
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
}
