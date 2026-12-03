package com.openfilmly.desktop.platform

import com.openfilmly.core.purchase.BillingEntitlementQuery
import com.openfilmly.core.purchase.BillingGateway
import com.openfilmly.core.purchase.BillingProductInfo
import com.openfilmly.core.purchase.BillingPurchaseOutcome
import com.openfilmly.core.purchase.ProAccessSource
import com.openfilmly.core.purchase.ProProductConstants

/**
 * Windows 桌面端商店计费网关。
 *
 * 按当前「免费上架先」产品策略：Windows Microsoft Store 与官网分发版默认解锁全部 AI 功能；
 * 后续若接入 Microsoft Store Add-on，仅需在此替换 `Windows.Services.Store.StoreContext` 桥接调用。
 */
class DesktopBillingGateway(
    private val freeEditionUnlocked: Boolean = true
) : BillingGateway {
    override suspend fun isAvailable(): Boolean = true

    override suspend fun fetchPriceLabel(productId: String): String =
        if (freeEditionUnlocked) "免费开放" else ProProductConstants.DEFAULT_PRICE_LABEL

    override suspend fun fetchProductDetails(productId: String): BillingProductInfo =
        BillingProductInfo(
            id = productId,
            title = ProProductConstants.DEFAULT_PRODUCT_TITLE,
            description = ProProductConstants.DEFAULT_PRODUCT_DESCRIPTION,
            formattedPrice = fetchPriceLabel(productId)
        )

    override suspend fun queryEntitlement(productId: String): BillingEntitlementQuery =
        if (freeEditionUnlocked) BillingEntitlementQuery.Purchased else BillingEntitlementQuery.None

    override suspend fun purchaseLifetime(productId: String): BillingPurchaseOutcome =
        BillingPurchaseOutcome.Success(ProAccessSource.PURCHASED, transactionId = "win-free-edition")

    override suspend fun restorePurchases(productId: String): Boolean = freeEditionUnlocked
}
