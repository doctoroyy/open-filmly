package com.openfilmly.core

import com.openfilmly.core.database.InMemorySecretStore
import com.openfilmly.core.purchase.BillingEntitlementQuery
import com.openfilmly.core.purchase.BillingPurchaseOutcome
import com.openfilmly.core.purchase.ProAccessSource
import com.openfilmly.core.purchase.ProEntitlementStatus
import com.openfilmly.core.purchase.ProEntitlementStore
import com.openfilmly.core.purchase.ProProductConstants
import com.openfilmly.core.purchase.StubBillingGateway
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProEntitlementTests {

    @Test
    fun `pro entitlement covers locked developer bypass purchase cancellation and restore`() = runTest {
        val secrets = InMemorySecretStore()
        val gateway = StubBillingGateway(priceLabel = "¥68 永久版", hasRestorablePurchase = true)
        val store = ProEntitlementStore(secrets, gateway)

        val initial = store.load()
        assertFalse(initial.isUnlocked)
        assertEquals(ProEntitlementStatus.LOCKED, initial.status)
        assertEquals(ProAccessSource.LOCKED, initial.accessSource)
        assertEquals("¥68 永久版", initial.displayPrice)
        assertTrue(initial.storeAvailable)

        // 开发者调试免付费模式
        val bypassed = store.setDeveloperBypass(true)
        assertTrue(bypassed.isUnlocked)
        assertEquals(ProEntitlementStatus.UNLOCKED, bypassed.status)
        assertEquals(ProAccessSource.DEVELOPER_BYPASS, bypassed.accessSource)
        store.setDeveloperBypass(false)
        assertFalse(store.isProUnlocked)

        // 用户取消支付
        gateway.nextPurchaseOutcome = BillingPurchaseOutcome.Cancelled
        val cancelOutcome = store.purchaseLifetime()
        assertEquals(BillingPurchaseOutcome.Cancelled, cancelOutcome)
        assertFalse(store.isProUnlocked)
        assertEquals(ProEntitlementStatus.LOCKED, store.state.value.status)

        // 成功完成 Google Play 一次性买断
        gateway.nextPurchaseOutcome = BillingPurchaseOutcome.Success(ProAccessSource.PURCHASED, "GPA.1234-5678")
        val okOutcome = store.purchaseLifetime()
        assertTrue(okOutcome is BillingPurchaseOutcome.Success)
        assertTrue(store.isProUnlocked)
        assertEquals(ProEntitlementStatus.UNLOCKED, store.state.value.status)
        assertEquals(ProAccessSource.PURCHASED, store.state.value.accessSource)

        // 重置并校验恢复购买
        store.resetEntitlementForTesting()
        assertFalse(store.isProUnlocked)
        assertTrue(store.restorePurchases())
        assertTrue(store.isProUnlocked)
        assertEquals(ProAccessSource.RESTORED, store.state.value.accessSource)
        assertEquals(ProProductConstants.LIFETIME_PRODUCT_ID, store.state.value.productId)
    }

    @Test
    fun `debug build defaults to unlocked and in-memory simulateLocked resets on reload`() = runTest {
        val secrets = InMemorySecretStore()
        val gateway = StubBillingGateway(priceLabel = "¥18")
        val debugStore = ProEntitlementStore(secrets, gateway, defaultDebugUnlock = true)

        assertTrue(debugStore.isProUnlocked)
        assertEquals(ProEntitlementStatus.UNLOCKED, debugStore.state.value.status)
        assertEquals(ProAccessSource.DEVELOPER_BYPASS, debugStore.state.value.accessSource)

        val loaded = debugStore.load()
        assertTrue(loaded.isUnlocked)
        assertTrue(loaded.isDeveloperUnlock)
        assertFalse(loaded.simulateLocked)

        // 开启「模拟未购买」（仅内存态）
        val simulated = debugStore.setSimulateLocked(true)
        assertFalse(simulated.isUnlocked)
        assertTrue(simulated.simulateLocked)
        assertEquals(ProEntitlementStatus.LOCKED, simulated.status)

        // 重建实例（模拟重启 App）：内存态开关复原，Debug 构建继续默认解锁
        val restartedStore = ProEntitlementStore(secrets, gateway, defaultDebugUnlock = true)
        assertTrue(restartedStore.load().isUnlocked)
        assertFalse(restartedStore.state.value.simulateLocked)
    }

    @Test
    fun `pending purchase, error recovery and async settlement work properly`() = runTest {
        val secrets = InMemorySecretStore()
        val updates = MutableSharedFlow<BillingPurchaseOutcome>(extraBufferCapacity = 4)
        val gateway = object : StubBillingGateway(priceLabel = "¥18", available = true) {
            override fun purchaseUpdates(): Flow<BillingPurchaseOutcome> = updates
        }
        val store = ProEntitlementStore(secrets, gateway, defaultDebugUnlock = false)
        store.startObservingTransactions(backgroundScope)
        assertEquals(1, updates.subscriptionCount.value)
        store.load()

        // 1. 支付错误态 -> refreshProduct 恢复 LOCKED
        gateway.nextPurchaseOutcome = BillingPurchaseOutcome.Error("网络错误")
        val errOutcome = store.purchaseLifetime()
        assertTrue(errOutcome is BillingPurchaseOutcome.Error)
        assertEquals(ProEntitlementStatus.ERROR, store.state.value.status)
        assertEquals("网络错误", store.state.value.errorMessage)

        store.refreshProduct()
        assertEquals(ProEntitlementStatus.LOCKED, store.state.value.status)
        assertNull(store.state.value.errorMessage)

        // 2. Pending -> 异步审批通过变成 UNLOCKED
        gateway.nextPurchaseOutcome = BillingPurchaseOutcome.Pending("等待确认")
        store.purchaseLifetime()
        assertEquals(ProEntitlementStatus.PENDING, store.state.value.status)
        assertFalse(store.isProUnlocked)

        assertTrue(updates.tryEmit(BillingPurchaseOutcome.Success(ProAccessSource.PURCHASED, "GPA.9999")))
        testScheduler.advanceUntilIdle()
        testScheduler.runCurrent()
        assertEquals(ProEntitlementStatus.UNLOCKED, store.state.value.status)
        assertTrue(store.isProUnlocked)

        // 3. 新实例从本地缓存离线恢复
        val offlineGateway = StubBillingGateway(available = false, initialEntitlement = BillingEntitlementQuery.None)
        val cachedStore = ProEntitlementStore(secrets, offlineGateway, defaultDebugUnlock = false)
        val offlineLoaded = cachedStore.load()
        assertTrue(offlineLoaded.isUnlocked)
        assertEquals(ProEntitlementStatus.UNLOCKED, offlineLoaded.status)
    }
}
