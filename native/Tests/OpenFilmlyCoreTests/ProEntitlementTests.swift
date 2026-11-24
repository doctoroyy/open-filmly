import Foundation
import XCTest
@testable import OpenFilmlyCore

private actor MockStoreKitGateway: StoreKitGateway {
    private var entitledIds: Set<String>
    private var nextPurchaseOutcome: ProPurchaseOutcome

    init(
        entitledIds: Set<String> = [],
        nextPurchaseOutcome: ProPurchaseOutcome = .purchased
    ) {
        self.entitledIds = entitledIds
        self.nextPurchaseOutcome = nextPurchaseOutcome
    }

    func setNextPurchaseOutcome(_ outcome: ProPurchaseOutcome) {
        nextPurchaseOutcome = outcome
    }

    func setEntitled(_ ids: Set<String>) {
        entitledIds = ids
    }

    func loadProduct(id: String) async throws -> ProProductInfo? {
        ProProductInfo(id: id, title: "Open Filmly AI Pro", description: "终身 AI 权益", displayPrice: "¥18.00")
    }

    func purchase(productId: String) async throws -> ProPurchaseOutcome {
        if case .purchased = nextPurchaseOutcome {
            entitledIds.insert(productId)
        }
        return nextPurchaseOutcome
    }

    func restorePurchases() async throws -> Set<String> {
        entitledIds
    }

    func currentEntitlementIds() async throws -> Set<String> {
        entitledIds
    }

    nonisolated func transactionUpdates() -> AsyncStream<Set<String>> {
        AsyncStream { $0.finish() }
    }
}

final class ProEntitlementTests: XCTestCase {
    @MainActor
    func testPurchaseRestoreAndDebugControls() async throws {
        let suiteName = "filmly.pro.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gateway = MockStoreKitGateway(entitledIds: [])
        let store = ProEntitlementStore(
            gateway: gateway,
            userDefaults: defaults,
            defaultDebugUnlock: false
        )

        // 1. 初始未解锁，refresh 后应仍未解锁
        await store.refresh()
        XCTAssertEqual(store.product.displayPrice, "¥18.00")
        XCTAssertFalse(store.isEntitled)
        XCTAssertEqual(store.unlockSource, .none)

        // 2. 开启开发者免付费调试
        store.debugDeveloperUnlockEnabled = true
        XCTAssertTrue(store.isEntitled)
        XCTAssertEqual(store.unlockSource, .debugDeveloperUnlock)

        // 3. 开启强制模拟锁定预览付费墙
        store.simulateLockedForDebug = true
        XCTAssertFalse(store.isEntitled)

        // 4. 关闭调试模拟，测试 StoreKit 2 购买流程
        store.debugDeveloperUnlockEnabled = false
        store.simulateLockedForDebug = false
        let outcome = await store.purchase()
        XCTAssertEqual(outcome, .purchased)
        XCTAssertTrue(store.isEntitled)
        XCTAssertEqual(store.unlockSource, .storeKitPurchased)

        // 5. 模拟重置本地状态后恢复购买
        let store2 = ProEntitlementStore(
            gateway: gateway,
            userDefaults: UserDefaults(suiteName: "\(suiteName).2")!,
            defaultDebugUnlock: false
        )
        let restored = await store2.restorePurchases()
        XCTAssertTrue(restored)
        XCTAssertTrue(store2.isEntitled)
        XCTAssertEqual(store2.unlockSource, .storeKitPurchased)
    }
}
