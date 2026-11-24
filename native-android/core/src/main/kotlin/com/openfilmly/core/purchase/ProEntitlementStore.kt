package com.openfilmly.core.purchase

import com.openfilmly.core.database.SecretStore
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Open Filmly AI Pro 一次性买断权益标识与商品常量。
 */
object ProProductConstants {
    const val LIFETIME_PRODUCT_ID = "com.openfilmly.ai.pro.lifetime"
    const val DEFAULT_PRICE_LABEL = "¥68 永久买断"
}

enum class ProAccessSource(val label: String) {
    LOCKED("未解锁"),
    PURCHASED("Google Play 永久买断已激活"),
    RESTORED("已从 Google Play 恢复购买"),
    DEVELOPER_BYPASS("开发者调试免付费模式")
}

data class ProEntitlementState(
    val isUnlocked: Boolean = false,
    val accessSource: ProAccessSource = ProAccessSource.LOCKED,
    val developerBypassEnabled: Boolean = false,
    val productId: String = ProProductConstants.LIFETIME_PRODUCT_ID,
    val displayPrice: String = ProProductConstants.DEFAULT_PRICE_LABEL,
    val lastStatusMessage: String = ""
)

sealed interface BillingPurchaseOutcome {
    data class Success(val source: ProAccessSource, val transactionId: String? = null) : BillingPurchaseOutcome
    data object Cancelled : BillingPurchaseOutcome
    data class Pending(val message: String) : BillingPurchaseOutcome
    data class Error(val message: String) : BillingPurchaseOutcome
}

/**
 * 支付网关抽象接口：
 * - Android 正式环境对接 Google Play Billing Library v7（一次性买断非消耗型商品）
 * - 测试环境可注入可控的 Fake 网关验证购买、取消、失败与恢复购买全链路
 */
interface BillingGateway {
    suspend fun fetchPriceLabel(productId: String): String?
    suspend fun purchaseLifetime(productId: String): BillingPurchaseOutcome
    suspend fun restorePurchases(productId: String): Boolean
}

/**
 * 单元测试与离线演示网关。
 */
class StubBillingGateway(
    var priceLabel: String = ProProductConstants.DEFAULT_PRICE_LABEL,
    var nextPurchaseOutcome: BillingPurchaseOutcome = BillingPurchaseOutcome.Success(ProAccessSource.PURCHASED, "stub-tx-001"),
    var hasRestorablePurchase: Boolean = false
) : BillingGateway {
    override suspend fun fetchPriceLabel(productId: String): String = priceLabel
    override suspend fun purchaseLifetime(productId: String): BillingPurchaseOutcome = nextPurchaseOutcome
    override suspend fun restorePurchases(productId: String): Boolean = hasRestorablePurchase
}

/**
 * AI Pro 付费权益状态仓库（一次性买断制 + 开发者调试开关）。
 */
class ProEntitlementStore(
    private val secretStore: SecretStore,
    private val billingGateway: BillingGateway
) {
    companion object {
        private const val KEY_PURCHASED = "filmly.pro.purchased"
        private const val KEY_DEV_BYPASS = "filmly.pro.dev_bypass"
        private const val KEY_SOURCE = "filmly.pro.source"
    }

    private val _state = MutableStateFlow(ProEntitlementState())
    val state: StateFlow<ProEntitlementState> = _state.asStateFlow()

    val isProUnlocked: Boolean
        get() = _state.value.isUnlocked

    suspend fun load(): ProEntitlementState {
        val purchased = secretStore.getSecret(KEY_PURCHASED) == "1"
        val devBypass = secretStore.getSecret(KEY_DEV_BYPASS) == "1"
        val storedSource = runCatching {
            ProAccessSource.valueOf(secretStore.getSecret(KEY_SOURCE) ?: "")
        }.getOrNull()

        val remotePrice = runCatching {
            billingGateway.fetchPriceLabel(ProProductConstants.LIFETIME_PRODUCT_ID)
        }.getOrNull()

        val source = when {
            devBypass -> ProAccessSource.DEVELOPER_BYPASS
            purchased -> storedSource ?: ProAccessSource.PURCHASED
            else -> ProAccessSource.LOCKED
        }

        val updated = ProEntitlementState(
            isUnlocked = purchased || devBypass,
            accessSource = source,
            developerBypassEnabled = devBypass,
            displayPrice = remotePrice?.takeIf { it.isNotBlank() } ?: ProProductConstants.DEFAULT_PRICE_LABEL,
            lastStatusMessage = if (purchased || devBypass) source.label else ""
        )
        _state.value = updated
        return updated
    }

    suspend fun setDeveloperBypass(enabled: Boolean): ProEntitlementState {
        secretStore.setSecret(KEY_DEV_BYPASS, if (enabled) "1" else null)
        return load()
    }

    suspend fun purchaseLifetime(): BillingPurchaseOutcome {
        val outcome = billingGateway.purchaseLifetime(ProProductConstants.LIFETIME_PRODUCT_ID)
        when (outcome) {
            is BillingPurchaseOutcome.Success -> {
                secretStore.setSecret(KEY_PURCHASED, "1")
                secretStore.setSecret(KEY_SOURCE, outcome.source.name)
                load()
                _state.value = _state.value.copy(
                    lastStatusMessage = "感谢支持！AI Pro 永久版已解锁。"
                )
            }
            BillingPurchaseOutcome.Cancelled -> {
                _state.value = _state.value.copy(lastStatusMessage = "已取消购买。")
            }
            is BillingPurchaseOutcome.Pending -> {
                _state.value = _state.value.copy(lastStatusMessage = outcome.message)
            }
            is BillingPurchaseOutcome.Error -> {
                _state.value = _state.value.copy(lastStatusMessage = outcome.message)
            }
        }
        return outcome
    }

    suspend fun restorePurchases(): Boolean {
        val restored = runCatching {
            billingGateway.restorePurchases(ProProductConstants.LIFETIME_PRODUCT_ID)
        }.getOrDefault(false)

        if (restored) {
            secretStore.setSecret(KEY_PURCHASED, "1")
            secretStore.setSecret(KEY_SOURCE, ProAccessSource.RESTORED.name)
            load()
            _state.value = _state.value.copy(lastStatusMessage = "已成功恢复 AI Pro 永久权益。")
        } else {
            _state.value = _state.value.copy(lastStatusMessage = "未检测到可恢复的已购记录。")
        }
        return restored
    }

    suspend fun resetEntitlementForTesting() {
        secretStore.removeSecret(KEY_PURCHASED)
        secretStore.removeSecret(KEY_DEV_BYPASS)
        secretStore.removeSecret(KEY_SOURCE)
        load()
    }
}
