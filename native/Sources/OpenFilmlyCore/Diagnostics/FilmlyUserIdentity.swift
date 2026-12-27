import Foundation

/// 持久化匿名安装标识（与 Sentry `user.id` 及用户活跃心跳共享同一 ID，不含任何个人隐私信息）。
public final class FilmlyUserIdentity: @unchecked Sendable {
    public static let shared = FilmlyUserIdentity()

    public static let defaultsKey = "com.openfilmly.anonymous_user_id"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var cachedId: String?

    public init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
    }

    /// 获取或生成当前设备/安装的稳定匿名用户 ID（跨重启保持一致）。
    public var userId: String {
        lock.lock()
        defer { lock.unlock() }
        if let cachedId, !cachedId.isEmpty {
            return cachedId
        }
        if let existing = defaults.string(forKey: Self.defaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            cachedId = existing
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        defaults.set(generated, forKey: Self.defaultsKey)
        cachedId = generated
        return generated
    }
}

/// 轻量级匿名用户活跃心跳上报（用于统计总用户数与日新增用户，全程后台异步、静默容错，绝不阻塞主线程）。
public final class FilmlyUserHeartbeat: @unchecked Sendable {
    public static let shared = FilmlyUserHeartbeat()

    public static let defaultEndpoint = URL(string: "https://api.filmly.doctoroyy.net/api/users/heartbeat")!
    public static let lastSentDefaultsKey = "com.openfilmly.last_heartbeat_at"
    public static let minIntervalSeconds: TimeInterval = 3600

    private let lock = NSLock()
    private let identity: FilmlyUserIdentity
    private let defaults: UserDefaults
    private let transport: any HTTPTransport
    private let endpoint: URL
    private let skipInUnitTests: Bool
    private var isInFlight = false

    public init(
        identity: FilmlyUserIdentity = .shared,
        userDefaults: UserDefaults = .standard,
        transport: any HTTPTransport = URLSessionHTTPTransport.shared,
        endpoint: URL = FilmlyUserHeartbeat.defaultEndpoint,
        skipInUnitTests: Bool = true
    ) {
        self.identity = identity
        self.defaults = userDefaults
        self.transport = transport
        self.endpoint = endpoint
        self.skipInUnitTests = skipInUnitTests
    }

    /// 构造心跳上报 JSON 载荷（`internal` 便于单元测试校验字段结构）。
    func buildPayload(
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        localeIdentifier: String = Locale.current.identifier
    ) -> [String: String] {
        let appVersion = (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.2"
        let appBuild = (infoDictionary?["CFBundleVersion"] as? String) ?? "11"
        #if os(iOS)
        let platform = "ios"
        #elseif os(macOS)
        let platform = "macos"
        #else
        let platform = "apple"
        #endif
        return [
            "userId": identity.userId,
            "platform": platform,
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "appVersion": appVersion,
            "appBuild": appBuild,
            "locale": localeIdentifier,
        ]
    }

    /// 按 1 小时节流窗口在后台发送一次心跳（Fire-and-forget，失败静默忽略）。
    public func sendHeartbeatIfNeeded(force: Bool = false) {
        if skipInUnitTests && FilmlySentryClient.isRunningUnitTests() {
            return
        }
        guard beginIfEligible(force: force) else { return }
        let payload = buildPayload()
        let url = endpoint
        let httpTransport = transport

        Task.detached(priority: .utility) { [weak self] in
            let succeeded = await Self.post(payload: payload, to: url, using: httpTransport)
            self?.finishAttempt(succeeded: succeeded)
        }
    }

    /// 等待完成版本（供单元测试确定性验证）。
    @discardableResult
    public func sendHeartbeatAndWait(force: Bool = false) async -> Bool {
        if skipInUnitTests && FilmlySentryClient.isRunningUnitTests() {
            return false
        }
        guard beginIfEligible(force: force) else { return false }
        let payload = buildPayload()
        let succeeded = await Self.post(payload: payload, to: endpoint, using: transport)
        finishAttempt(succeeded: succeeded)
        return succeeded
    }

    private func beginIfEligible(force: Bool) -> Bool {
        let now = Date().timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        if isInFlight { return false }
        if !force {
            let last = defaults.double(forKey: Self.lastSentDefaultsKey)
            if last > 0 && (now - last) < Self.minIntervalSeconds {
                return false
            }
        }
        isInFlight = true
        return true
    }

    private func finishAttempt(succeeded: Bool) {
        let now = Date().timeIntervalSince1970
        lock.lock()
        isInFlight = false
        if succeeded {
            defaults.set(now, forKey: Self.lastSentDefaultsKey)
        }
        lock.unlock()
    }

    private static func post(
        payload: [String: String],
        to url: URL,
        using transport: any HTTPTransport
    ) async -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return false
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        do {
            let response = try await transport.send(request)
            return (200..<300).contains(response.statusCode)
        } catch {
            return false
        }
    }
}
