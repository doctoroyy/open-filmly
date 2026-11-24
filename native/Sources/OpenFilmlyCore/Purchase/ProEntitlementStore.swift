import Foundation
import Observation
import StoreKit

/// Filmly AI Pro 一次性买断权益标识（与 App Store Connect 保持严格一致）。
public let kAiProProductId = "com.openfilmly.openFilmly.ai_pro"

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

public struct ProProductInfo: Equatable, Sendable {
    public let id: String
    public let title: String
    public let description: String
    public let displayPrice: String

    public init(
        id: String = kAiProProductId,
        title: String = "Open Filmly AI Pro",
        description: String = "一次购买，永久解锁多模型接入、字幕智能索引、Ask Filmly 语义搜索、防剧透伴看与 Media Agent 工作台。",
        displayPrice: String = "¥18.00"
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
}

/// 生产级 Apple StoreKit 2 实现（支持 `Product` 查询、购买校验、`Transaction.updates` 监听与恢复购买）。
public final class LiveStoreKit2Gateway: StoreKitGateway, Sendable {
    public init() {}

    public func loadProduct(id: String) async throws -> ProProductInfo? {
        let products = try await Product.products(for: [id])
        guard let product = products.first else { return nil }
        return ProProductInfo(
            id: product.id,
            title: product.displayName,
            description: product.description,
            displayPrice: product.displayPrice
        )
    }

    public func purchase(productId: String) async throws -> ProPurchaseOutcome {
        let products = try await Product.products(for: [productId])
        guard let product = products.first else {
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

/// Filmly AI Pro 权益状态存储（主线程可观察，兼容 StoreKit 2 与 Debug 开发者免付费调试）。
@MainActor
@Observable
public final class ProEntitlementStore {
    public private(set) var product: ProProductInfo = ProProductInfo()
    public private(set) var unlockSource: ProUnlockSource = .none
    public private(set) var isLoading: Bool = false
    public private(set) var isStoreKitPurchased: Bool = false
    public private(set) var lastError: String?

    /// 调试开关（仅 `#if DEBUG` 生效），方便开发者本机联调及付费墙视觉预览。
    public var simulateLockedForDebug: Bool {
        didSet {
            userDefaults.set(simulateLockedForDebug, forKey: Self.simulateLockedKey)
        }
    }

    public var debugDeveloperUnlockEnabled: Bool {
        didSet {
            userDefaults.set(debugDeveloperUnlockEnabled, forKey: Self.debugUnlockKey)
            recalculateSource()
        }
    }

    /// 最终鉴权结果：Debug 下若未开启强制锁定，默认对开发者开启免付费调试，或尊重真实 StoreKit 买断凭证。
    public var isEntitled: Bool {
        #if DEBUG
        if simulateLockedForDebug {
            return false
        }
        if debugDeveloperUnlockEnabled || isStoreKitPurchased {
            return true
        }
        return false
        #else
        return isStoreKitPurchased
        #endif
    }

    private let gateway: StoreKitGateway
    private let userDefaults: UserDefaults
    private var updatesTask: Task<Void, Never>?

    private static let debugUnlockKey = "filmly_ai_pro_debug_unlock_v1"
    private static let simulateLockedKey = "filmly_ai_pro_simulate_locked_v1"

    public init(
        gateway: StoreKitGateway = LiveStoreKit2Gateway(),
        userDefaults: UserDefaults = .standard,
        defaultDebugUnlock: Bool = true
    ) {
        self.gateway = gateway
        self.userDefaults = userDefaults

        let hasStoredUnlock = userDefaults.object(forKey: Self.debugUnlockKey) != nil
        self.debugDeveloperUnlockEnabled = hasStoredUnlock
            ? userDefaults.bool(forKey: Self.debugUnlockKey)
            : defaultDebugUnlock
        self.simulateLockedForDebug = userDefaults.bool(forKey: Self.simulateLockedKey)
        recalculateSource()
    }

    public func startObservingTransactions() {
        updatesTask?.cancel()
        updatesTask = Task { [weak self] in
            guard let self else { return }
            let stream = gateway.transactionUpdates()
            for await ids in stream {
                if Task.isCancelled { break }
                self.isStoreKitPurchased = ids.contains(kAiProProductId)
                self.recalculateSource()
            }
        }
    }

    public func stopObserving() {
        updatesTask?.cancel()
        updatesTask = nil
    }

    /// 刷新商品展示信息与当前 Apple ID 权益状态。
    public func refresh() async {
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        do {
            if let loaded = try await gateway.loadProduct(id: kAiProProductId) {
                product = loaded
            }
            let ids = try await gateway.currentEntitlementIds()
            isStoreKitPurchased = ids.contains(kAiProProductId)
            recalculateSource()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 发起 StoreKit 2 一次性购买。
    @discardableResult
    public func purchase() async -> ProPurchaseOutcome {
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        do {
            let outcome = try await gateway.purchase(productId: kAiProProductId)
            switch outcome {
            case .purchased:
                isStoreKitPurchased = true
                simulateLockedForDebug = false
                recalculateSource()
            case .failed(let msg):
                lastError = msg
            case .pending:
                lastError = "购买正在等待系统批准"
            case .cancelled:
                break
            }
            return outcome
        } catch {
            let msg = error.localizedDescription
            lastError = msg
            return .failed(msg)
        }
    }

    /// 恢复此前已购买的 Non-Consumable 权益。
    @discardableResult
    public func restorePurchases() async -> Bool {
        isLoading = true
        lastError = nil
        defer { isLoading = false }

        do {
            let ids = try await gateway.restorePurchases()
            let unlocked = ids.contains(kAiProProductId)
            isStoreKitPurchased = unlocked
            if unlocked {
                simulateLockedForDebug = false
            }
            recalculateSource()
            if !unlocked {
                lastError = "未在当前 Apple 账户下发现 AI Pro 购买记录"
            }
            return unlocked
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func recalculateSource() {
        if isStoreKitPurchased {
            unlockSource = .storeKitPurchased
        } else {
            #if DEBUG
            unlockSource = (debugDeveloperUnlockEnabled && !simulateLockedForDebug)
                ? .debugDeveloperUnlock
                : .none
            #else
            unlockSource = .none
            #endif
        }
    }
}
