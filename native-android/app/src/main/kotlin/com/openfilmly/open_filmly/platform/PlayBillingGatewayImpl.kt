package com.openfilmly.open_filmly.platform

import android.app.Activity
import android.content.Context
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.android.billingclient.api.queryProductDetails
import com.android.billingclient.api.queryPurchasesAsync
import com.openfilmly.core.purchase.BillingGateway
import com.openfilmly.core.purchase.BillingPurchaseOutcome
import com.openfilmly.core.purchase.ProAccessSource
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import java.lang.ref.WeakReference
import kotlin.coroutines.resume

/**
 * Google Play Billing Library v7 一次性买断支付网关实现。
 * 持有当前前台 Activity 弱引用以拉起 Google Play 支付弹窗，并在购买成功后自动确认 (Acknowledge)。
 */
class PlayBillingGatewayImpl(
    context: Context
) : BillingGateway, PurchasesUpdatedListener {

    private val appContext = context.applicationContext
    private var activityRef: WeakReference<Activity>? = null
    private var pendingPurchaseDeferred: CompletableDeferred<BillingPurchaseOutcome>? = null

    private val billingClient: BillingClient = BillingClient.newBuilder(appContext)
        .setListener(this)
        .enablePendingPurchases(
            PendingPurchasesParams.newBuilder()
                .enableOneTimeProducts()
                .build()
        )
        .build()

    fun attachActivity(activity: Activity?) {
        activityRef = activity?.let { WeakReference(it) }
    }

    override suspend fun fetchPriceLabel(productId: String): String? {
        if (!ensureConnected()) return null
        val productList = listOf(
            QueryProductDetailsParams.Product.newBuilder()
                .setProductId(productId)
                .setProductType(BillingClient.ProductType.INAPP)
                .build()
        )
        val params = QueryProductDetailsParams.newBuilder().setProductList(productList).build()
        val result = billingClient.queryProductDetails(params)
        val details = result.productDetailsList?.firstOrNull() ?: return null
        return details.oneTimePurchaseOfferDetails?.formattedPrice
    }

    override suspend fun purchaseLifetime(productId: String): BillingPurchaseOutcome {
        val activity = activityRef?.get()
            ?: return BillingPurchaseOutcome.Error("当前页面尚未绑定活动窗口，请稍后重试或开启开发者调试免付费模式。")

        if (!ensureConnected()) {
            return BillingPurchaseOutcome.Error("当前设备未接入 Google Play 商店服务。")
        }

        val productList = listOf(
            QueryProductDetailsParams.Product.newBuilder()
                .setProductId(productId)
                .setProductType(BillingClient.ProductType.INAPP)
                .build()
        )
        val queryParams = QueryProductDetailsParams.newBuilder().setProductList(productList).build()
        val detailsResult = billingClient.queryProductDetails(queryParams)
        val details = detailsResult.productDetailsList?.firstOrNull()
            ?: return BillingPurchaseOutcome.Error("尚未从 Google Play 拉取到商品信息 ($productId)。")

        val offerParams = BillingFlowParams.ProductDetailsParams.newBuilder()
            .setProductDetails(details)
            .build()
        val flowParams = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(offerParams))
            .build()

        val deferred = CompletableDeferred<BillingPurchaseOutcome>()
        pendingPurchaseDeferred = deferred

        val launchResult = withContext(Dispatchers.Main) {
            billingClient.launchBillingFlow(activity, flowParams)
        }
        if (launchResult.responseCode != BillingClient.BillingResponseCode.OK) {
            pendingPurchaseDeferred = null
            return if (launchResult.responseCode == BillingClient.BillingResponseCode.USER_CANCELED) {
                BillingPurchaseOutcome.Cancelled
            } else {
                BillingPurchaseOutcome.Error("拉起 Google Play 收银台失败 (${launchResult.responseCode})")
            }
        }

        return deferred.await()
    }

    override suspend fun restorePurchases(productId: String): Boolean {
        if (!ensureConnected()) return false
        val params = QueryPurchasesParams.newBuilder()
            .setProductType(BillingClient.ProductType.INAPP)
            .build()
        val result = billingClient.queryPurchasesAsync(params)
        if (result.billingResult.responseCode != BillingClient.BillingResponseCode.OK) {
            return false
        }
        val matched = result.purchasesList.firstOrNull { purchase ->
            purchase.products.contains(productId) &&
                purchase.purchaseState == Purchase.PurchaseState.PURCHASED
        } ?: return false

        acknowledgeIfNeeded(matched)
        return true
    }

    override fun onPurchasesUpdated(billingResult: BillingResult, purchases: MutableList<Purchase>?) {
        val deferred = pendingPurchaseDeferred ?: return
        pendingPurchaseDeferred = null

        when (billingResult.responseCode) {
            BillingClient.BillingResponseCode.OK -> {
                val purchased = purchases?.firstOrNull {
                    it.purchaseState == Purchase.PurchaseState.PURCHASED
                }
                if (purchased != null) {
                    acknowledgeIfNeededAsync(purchased)
                    deferred.complete(
                        BillingPurchaseOutcome.Success(
                            source = ProAccessSource.PURCHASED,
                            transactionId = purchased.orderId
                        )
                    )
                } else {
                    deferred.complete(BillingPurchaseOutcome.Pending("订单正在处理中，请稍候确认。"))
                }
            }
            BillingClient.BillingResponseCode.USER_CANCELED ->
                deferred.complete(BillingPurchaseOutcome.Cancelled)
            BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED ->
                deferred.complete(
                    BillingPurchaseOutcome.Success(
                        source = ProAccessSource.RESTORED,
                        transactionId = "already-owned"
                    )
                )
            else ->
                deferred.complete(
                    BillingPurchaseOutcome.Error("支付失败 (${billingResult.responseCode}): ${billingResult.debugMessage}")
                )
        }
    }

    private fun acknowledgeIfNeededAsync(purchase: Purchase) {
        if (purchase.isAcknowledged) return
        val params = AcknowledgePurchaseParams.newBuilder()
            .setPurchaseToken(purchase.purchaseToken)
            .build()
        billingClient.acknowledgePurchase(params) { }
    }

    private suspend fun acknowledgeIfNeeded(purchase: Purchase) {
        if (purchase.isAcknowledged) return
        val params = AcknowledgePurchaseParams.newBuilder()
            .setPurchaseToken(purchase.purchaseToken)
            .build()
        suspendCancellableCoroutine { cont ->
            billingClient.acknowledgePurchase(params) {
                if (cont.isActive) cont.resume(Unit)
            }
        }
    }

    private suspend fun ensureConnected(): Boolean {
        if (billingClient.isReady) return true
        return suspendCancellableCoroutine { cont ->
            billingClient.startConnection(object : BillingClientStateListener {
                override fun onBillingSetupFinished(result: BillingResult) {
                    if (cont.isActive) {
                        cont.resume(result.responseCode == BillingClient.BillingResponseCode.OK)
                    }
                }

                override fun onBillingServiceDisconnected() {
                    if (cont.isActive) cont.resume(false)
                }
            })
        }
    }
}
