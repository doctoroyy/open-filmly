package com.openfilmly.core

import com.openfilmly.core.database.InMemorySecretStore
import com.openfilmly.core.purchase.BillingPurchaseOutcome
import com.openfilmly.core.purchase.ProAccessSource
import com.openfilmly.core.purchase.ProEntitlementStore
import com.openfilmly.core.purchase.ProProductConstants
import com.openfilmly.core.purchase.StubBillingGateway
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
        assertEquals(ProAccessSource.LOCKED, initial.accessSource)
        assertEquals("¥68 永久版", initial.displayPrice)

        // 开发者调试免付费模式
        val bypassed = store.setDeveloperBypass(true)
        assertTrue(bypassed.isUnlocked)
        assertEquals(ProAccessSource.DEVELOPER_BYPASS, bypassed.accessSource)
        store.setDeveloperBypass(false)
        assertFalse(store.isProUnlocked)

        // 用户取消支付
        gateway.nextPurchaseOutcome = BillingPurchaseOutcome.Cancelled
        val cancelOutcome = store.purchaseLifetime()
        assertEquals(BillingPurchaseOutcome.Cancelled, cancelOutcome)
        assertFalse(store.isProUnlocked)

        // 成功完成 Google Play 一次性买断
        gateway.nextPurchaseOutcome = BillingPurchaseOutcome.Success(ProAccessSource.PURCHASED, "GPA.1234-5678")
        val okOutcome = store.purchaseLifetime()
        assertTrue(okOutcome is BillingPurchaseOutcome.Success)
        assertTrue(store.isProUnlocked)
        assertEquals(ProAccessSource.PURCHASED, store.state.value.accessSource)

        // 重置并校验恢复购买
        store.resetEntitlementForTesting()
        assertFalse(store.isProUnlocked)
        assertTrue(store.restorePurchases())
        assertTrue(store.isProUnlocked)
        assertEquals(ProAccessSource.RESTORED, store.state.value.accessSource)
        assertEquals(ProProductConstants.LIFETIME_PRODUCT_ID, store.state.value.productId)
    }
}
