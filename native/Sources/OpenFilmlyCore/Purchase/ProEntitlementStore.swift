import Foundation
import Observation
import StoreKit

/// Filmly AI Pro 一次性买断权益标识（与 App Store Connect 保持严格一致）。
public let kAiProProductId = "com.openfilmly.openFilmly.ai_pro"

/// 开发者默认解锁开关：Debug 构建或显式传入编译条件 `FILMLY_DEV_UNLOCK` 时生效。
/// Release Archive（如 TestFlight 分发）不带该条件，强制走真实 StoreKit 校验。
/// 对应 Flutter `kDevUnlockBuild`。
public let kDevUnlockBuild: Bool = {
    #if DEBUG || FILMLY_DEV_UNLOCK
    return true
    #else
    return false
    #endif
}()

public enum ProUnlockSource: String, Codable, Sendable {
    case none
    case storeKitPurchased = "storekit_purchased"
    case debugDeveloperUnlock = "debug_developer_unlock"

    public var displayLabel: String {
        switch self {
        case .none: return "未解锁"
        case .storeKitPurchased: return "App Store 终身买断已激活"
        case .debugDeveloperUnlock: return "开发者调试模式免付费解锁"
        }
    }
}

/// AI Pro 买断权益状态枚举（对应 Flutter `ProEntitlementStatus`）。
public enum ProEntitlementStatus: String, Sendable {
    case loading
    case locked
    case purchasing
    case pending
    case unlocked
    case error
}

public struct ProProductInfo: Equatable, Sendable {
    public let id: String
    public let title: String
    public let description: String
    public let displayPrice: String

    public init(
        id: String = kAiProProductId,
        title: String = "Filmly AI Pro",
        description: String = "一次性买断解锁 Filmly Agent、多模型自由切换、库体检整理与 AI 字幕伴看",
        displayPrice: String = "¥18"
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.displayPrice = displayPrice
    }
}

public enum ProPurchaseOutcome: Equatable, Sendable {
    case purchased
    case pending
    case cancelled
    case failed(String)
}

/// 可注入的 StoreKit 2 网关协议：生产环境使用官方 `StoreKit`，单元测试注入内存模拟器。
public protocol StoreKitGateway: Sendable {
    func loadProduct(id: String) async throws -> ProProductInfo?
    func purchase(productId: String) async throws -> ProPurchaseOutcome
    func restorePurchases() async throws -> Set<String>
    func currentEntitlementIds() async throws -> Set<String>
    func transactionUpdates() -> AsyncStream<Set<String>>
    /// 当前设备是否允许发起 App Store 内购（对应 Flutter `InAppPurchase.isAvailable()`）。
    func isAvailable() async -> Bool
}

public extension StoreKitGateway {
    /// 默认视为可用，便于单测 Mock 无需额外实现。
    func isAvailable() async -> Bool { true }
}

/// 生产级 Apple StoreKit 2 实现（支持 `Product` 查询、购买校验、`Transaction.updates` 监听与恢复购买）。
public final class LiveStoreKit2Gateway: StoreKitGateway, Sendable {
    public init() {}

    public func isAvailable() async -> Bool {
        AppStore.canMakePayments
    }

    public func loadProduct(id: String) async throws -> ProProductInfo? {
        let products = try await Product.products(for: [id])
        guard let product = products.first(where: { $0.id == id }) else { return nil }
        return ProProductInfo(
            id: product.id,
            title: product.displayName,
            description: product.description,
            displayPrice: product.displayPrice
        )
    }

    public func purchase(productId: String) async throws -> ProPurchaseOutcome {
        let products = try await Product.products(for: [productId])
        guard let product = products.first(where: { $0.id == productId }) else {
            return .failed("App Store 尚未配置商品 \(productId)")
        }
        let result = try await product.purchase()
        switch result {
        case .success(let verification):
            switch verification {
            case .verified(let transaction):
                await transaction.finish()
                return .purchased
            case .unverified(_, let error):
                return .failed("收据校验未通过：\(error.localizedDescription)")
            }
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .failed("未知购买结果")
        }
    }

    public func restorePurchases() async throws -> Set<String> {
        try await AppStore.sync()
        return try await currentEntitlementIds()
    }

    public func currentEntitlementIds() async throws -> Set<String> {
        var ids: Set<String> = []
        for await result in Transaction.currentEntitlements {
            if case .verified(let tx) = result, tx.revocationDate == nil {
                ids.insert(tx.productID)
            }
        }
        return ids
    }

    public func transactionUpdates() -> AsyncStream<Set<String>> {
        AsyncStream { continuation in
            let task = Task {
                for await result in Transaction.updates {
                    if case .verified(let tx) = result {
                        await tx.finish()
                        if let ids = try? await self.currentEntitlementIds() {
                            continuation.yield(ids)
                        }
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Filmly AI Pro 买断权益状态管理器（主线程可观察）。
///
/// 状态机与 Flutter `ProEntitlementNotifier` 对齐：
/// - 开发者解锁构建（Debug / `FILMLY_DEV_UNLOCK`）默认直接解锁，可用 `setSimulateLocked(true)` 模拟未购买以测试付费墙；
/// - 非开发者构建走真实 StoreKit：`loading → locked → purchasing → pending / unlocked / error`；
/// - 购买或恢复成功后写入本地缓存，离线启动时可立即恢复已购买权益。
@MainActor
@Observable
public final class ProEntitlementStore {
    // MARK: 可观察状态（对应 Flutter `ProEntitlementState`）

    public private(set) var product: ProProductInfo = ProProductInfo()
    public private(set) var status: ProEntitlementStatus
    public private(set) var errorMessage: String?
    public private(set) var storeAvailable: Bool = false

    /// 真实 StoreKit 购买已确认（Flutter `_storeUnlocked`）。
    public private(set) var isStoreKitPurchased: Bool = false

    /// 开发者「模拟未购买」开关当前值（仅保存在内存中，重启后恢复默认已解锁，与 Flutter 一致）。
    public private(set) var simulateLocked: Bool = false

    /// 是否启用开发者免付费解锁（默认随构造参数；对应 Flutter `developerUnlockEnabledProvider`）。
    /// 仅在 `kDevUnlockBuild` 为真的构建中生效。
    public var debugDeveloperUnlockEnabled: Bool {
        didSet {
            guard oldValue != debugDeveloperUnlockEnabled else { return }
            if status == .error { status = .locked }
            syncEffectiveState()
        }
    }

    /// 兼容旧 API：读写「模拟未购买」开关，写入等价于 `setSimulateLocked(_:)`。
    public var simulateLockedForDebug: Bool {
        get { simulateLocked }
        set { setSimulateLocked(newValue) }
    }

    // MARK: 派生状态

    /// 当前是否处于开发者默认解锁模式（Flutter `isDeveloperUnlock`）。
    public var isDeveloperUnlock: Bool {
        kDevUnlockBuild && debugDeveloperUnlockEnabled
    }

    /// 最终鉴权结果（Flutter `isUnlocked`）。
    public var isEntitled: Bool {
        if isDeveloperUnlock && !simulateLocked { return true }
        if simulateLocked { return isStoreKitPurchased }
        return cachedUnlocked || isStoreKitPurchased
    }

    /// 与 Flutter 字段同名的别名。
    public var isUnlocked: Bool { isEntitled }

    public var unlockSource: ProUnlockSource {
        guard isEntitled else { return .none }
        if isStoreKitPurchased || (cachedUnlocked && !simulateLocked) {
            return .storeKitPurchased
        }
        return .debugDeveloperUnlock
    }

    public var localizedPrice: String { product.displayPrice }
    public var productTitle: String { product.title }
    public var productDescription: String { product.description }

    /// 兼容旧 API：最近一次错误文案。
    public var lastError: String? { errorMessage }

    /// 兼容旧 API：是否处于加载或购买处理中。
    public var isLoading: Bool { status == .loading || status == .purchasing }

    // MARK: 内部状态

    private var cachedUnlocked: Bool
    private var hasPendingTransaction = false
    private var isPurchasing = false
    private var isRestoring = false
    private var productLoaded = false

    private let gateway: StoreKitGateway
    private let userDefaults: UserDefaults
    private var updatesTask: Task<Void, Never>?

    /// 本地解锁缓存键（与 Flutter Drift 缓存键同名）。
    private static let cacheKey = "ai_pro_entitlement_v1"

    public init(
        gateway: StoreKitGateway = LiveStoreKit2Gateway(),
        userDefaults: UserDefaults = .standard,
        defaultDebugUnlock: Bool = true
    ) {
        self.gateway = gateway
        self.userDefaults = userDefaults
        self.debugDeveloperUnlockEnabled = defaultDebugUnlock

        let cached = Self.readCache(userDefaults)
        self.cachedUnlocked = cached
        if kDevUnlockBuild && defaultDebugUnlock {
            self.status = .unlocked
        } else if cached {
            self.status = .unlocked
        } else {
            self.status = .loading
        }
    }

    // MARK: - 交易监听

    public func startObservingTransactions() {
        updatesTask?.cancel()
        let stream = gateway.transactionUpdates()
        updatesTask = Task { [weak self] in
            for await ids in stream {
                if Task.isCancelled { break }
                guard let self else { break }
                self.handleTransactionUpdate(owned: ids.contains(kAiProProductId))
            }
        }
    }

    public func stopObserving() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    /// `Transaction.updates` 推送：新购买 / 家长批准通过 / 退款撤销。
    private func handleTransactionUpdate(owned: Bool) {
        if owned {
            markStoreUnlocked()
            return
        }
        // 权益被撤销（退款等）：清除真实购买与本地缓存。
        isStoreKitPurchased = false
        cachedUnlocked = false
        Self.writeCache(userDefaults, unlocked: false)
        hasPendingTransaction = false
        syncEffectiveState()
    }

    // MARK: - 初始化 / 刷新

    /// 启动时初始化：读取本地缓存、刷新商品展示信息并核对当前 Apple ID 权益（Flutter `_initialize`）。
    public func refresh() async {
        cachedUnlocked = Self.readCache(userDefaults)
        if cachedUnlocked && !isDeveloperUnlock && !simulateLocked {
            status = .unlocked
        }

        await loadStoreAndProduct(clearError: false)
        await loadCurrentEntitlements()
        syncEffectiveState()
    }

    /// 刷新 StoreKit 商品价格与可用性（Flutter `refreshProduct`）。
    public func refreshProduct() async {
        await loadStoreAndProduct(clearError: true)
        if status == .error && !isEntitled {
            status = .locked
            errorMessage = nil
        } else {
            syncEffectiveState()
        }
    }

    private func loadStoreAndProduct(clearError: Bool) async {
        let available = await gateway.isAvailable()
        guard available else {
            storeAvailable = false
            if clearError { errorMessage = nil }
            return
        }

        do {
            let loaded = try await gateway.loadProduct(id: kAiProProductId)
            if let loaded {
                let price = loaded.displayPrice.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = loaded.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = loaded.description.trimmingCharacters(in: .whitespacesAndNewlines)
                product = ProProductInfo(
                    id: loaded.id,
                    title: title.isEmpty ? product.title : title,
                    description: desc.isEmpty ? product.description : desc,
                    displayPrice: price.isEmpty ? product.displayPrice : price
                )
                productLoaded = true
            } else {
                productLoaded = false
            }
            storeAvailable = true
            if clearError { errorMessage = nil }
        } catch {
            productLoaded = false
            storeAvailable = false
            errorMessage = isEntitled ? nil : Self.formatError(error)
        }
    }

    /// 被动核对当前权益：只做「升级」（发现已购 → 解锁并写缓存），不因查询为空而降级本地缓存，
    /// 以保证离线 / 沙盒抖动时已购用户不被误锁（与 Flutter 缓存语义一致）。
    private func loadCurrentEntitlements() async {
        guard !simulateLocked else { return }
        guard let ids = try? await gateway.currentEntitlementIds() else { return }
        if ids.contains(kAiProProductId) {
            isStoreKitPurchased = true
            cachedUnlocked = true
            hasPendingTransaction = false
            Self.writeCache(userDefaults, unlocked: true)
        }
    }

    // MARK: - 购买 / 恢复

    /// 发起 Filmly AI Pro 一次性买断购买（Flutter `purchase`）。
    @discardableResult
    public func purchase() async -> ProPurchaseOutcome {
        isPurchasing = true
        hasPendingTransaction = false
        status = .purchasing
        errorMessage = nil

        let available = await gateway.isAvailable()
        guard available else {
            let message = "当前设备暂不支持 App Store 内购，请检查网络或系统设置"
            isPurchasing = false
            storeAvailable = false
            status = .error
            errorMessage = message
            return .failed(message)
        }

        if !productLoaded {
            await loadStoreAndProduct(clearError: true)
        }
        guard productLoaded else {
            let message = "未获取到 App Store 商品信息，请稍后重试"
            isPurchasing = false
            status = .error
            errorMessage = message
            return .failed(message)
        }

        do {
            let outcome = try await gateway.purchase(productId: kAiProProductId)
            isPurchasing = false
            switch outcome {
            case .purchased:
                markStoreUnlocked()
            case .pending:
                hasPendingTransaction = true
                status = .pending
                errorMessage = nil
            case .cancelled:
                if isEntitled {
                    syncEffectiveState()
                } else {
                    status = .locked
                    errorMessage = nil
                }
            case .failed(let raw):
                if isEntitled {
                    syncEffectiveState()
                } else {
                    let msg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    status = .error
                    errorMessage = msg.isEmpty ? "购买未能完成，请稍后重试" : "购买失败：\(msg)"
                }
            }
            return outcome
        } catch {
            isPurchasing = false
            if Self.isUserCancelled(error) {
                status = .locked
                errorMessage = nil
                return .cancelled
            }
            let message = Self.formatError(error)
            status = .error
            errorMessage = message
            return .failed(message)
        }
    }

    /// 从 App Store 恢复此前已买断的 Filmly AI Pro 权益（Flutter `restore`）。
    @discardableResult
    public func restorePurchases() async -> Bool {
        isRestoring = true
        status = .purchasing
        errorMessage = nil

        let available = await gateway.isAvailable()
        guard available else {
            isRestoring = false
            if isEntitled {
                syncEffectiveState()
                return true
            }
            storeAvailable = false
            status = .error
            errorMessage = "当前设备暂不可用 App Store 服务，请稍后重试"
            return false
        }

        do {
            let ids = try await gateway.restorePurchases()
            isRestoring = false
            if ids.contains(kAiProProductId) {
                markStoreUnlocked()
                return true
            }
            if hasPendingTransaction {
                status = .pending
                return false
            }
            if isEntitled {
                syncEffectiveState()
                return false
            }
            status = .locked
            errorMessage = "未检测到可恢复的 Filmly AI Pro 购买记录"
            return false
        } catch {
            isRestoring = false
            if isEntitled {
                syncEffectiveState()
                return false
            }
            if Self.isUserCancelled(error) {
                status = .locked
                errorMessage = nil
                return false
            }
            status = .error
            errorMessage = Self.formatError(error)
            return false
        }
    }

    /// Flutter 同名别名。
    @discardableResult
    public func restore() async -> Bool {
        await restorePurchases()
    }

    // MARK: - 开发者调试

    /// 仅在开发者解锁构建下可开启：模拟未购买状态以测试付费墙及购买流（Flutter `setSimulateLocked`）。
    public func setSimulateLocked(_ value: Bool) {
        if value {
            guard isDeveloperUnlock else { return }
            isStoreKitPurchased = false
            hasPendingTransaction = false
            isPurchasing = false
            isRestoring = false
            simulateLocked = true
            status = .locked
            errorMessage = nil
            return
        }

        hasPendingTransaction = false
        isPurchasing = false
        isRestoring = false
        simulateLocked = false
        errorMessage = nil
        if status == .error || status == .loading { status = .locked }
        syncEffectiveState()
    }

    // MARK: - 状态同步

    private func markStoreUnlocked() {
        isStoreKitPurchased = true
        cachedUnlocked = true
        hasPendingTransaction = false
        isPurchasing = false
        isRestoring = false
        Self.writeCache(userDefaults, unlocked: true)
        simulateLocked = false
        errorMessage = nil
        status = .unlocked
    }

    /// 对应 Flutter `_syncEffectiveState`。
    private func syncEffectiveState() {
        if isDeveloperUnlock && !simulateLocked {
            status = .unlocked
            return
        }
        if isStoreKitPurchased || (!simulateLocked && cachedUnlocked) {
            status = .unlocked
            simulateLocked = false
            errorMessage = nil
            return
        }
        if hasPendingTransaction {
            status = .pending
            return
        }
        if isPurchasing || isRestoring {
            status = .purchasing
            return
        }
        if status == .error {
            return
        }
        status = .locked
    }

    // MARK: - 本地缓存与错误格式化

    private static func readCache(_ defaults: UserDefaults) -> Bool {
        guard let dict = defaults.dictionary(forKey: cacheKey) else { return false }
        return (dict["unlocked"] as? Bool) == true && (dict["productId"] as? String) == kAiProProductId
    }

    private static func writeCache(_ defaults: UserDefaults, unlocked: Bool) {
        guard unlocked else {
            defaults.removeObject(forKey: cacheKey)
            return
        }
        defaults.set(
            [
                "unlocked": true,
                "productId": kAiProProductId,
                "updatedAt": ISO8601DateFormatter().string(from: Date()),
            ] as [String: Any],
            forKey: cacheKey
        )
    }

    private static func formatError(_ error: Error) -> String {
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "内购请求异常，请稍后重试" }
        return "内购请求失败：\(text)"
    }

    private static func isUserCancelled(_ error: Error) -> Bool {
        if let storeError = error as? StoreKitError, case .userCancelled = storeError {
            return true
        }
        if error is CancellationError { return true }
        let lower = String(describing: error).lowercased()
        return lower.contains("cancel")
    }
}
