package com.openfilmly.core.purchase

import com.openfilmly.core.database.SecretStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.launch

/**
 * Open Filmly AI Pro 一次性买断权益标识与商品常量（与 Flutter `kAiProProductId` 对齐）。
 */
object ProProductConstants {
    const val LIFETIME_PRODUCT_ID = "com.openfilmly.openFilmly.ai_pro"
    const val DEFAULT_PRICE_LABEL = "¥18"
    const val DEFAULT_PRODUCT_TITLE = "Filmly AI Pro"
    const val DEFAULT_PRODUCT_DESCRIPTION =
        "一次性买断解锁 Filmly Agent、多模型自由切换、库体检整理与 AI 字幕伴看"
}

/**
 * AI Pro 买断权益状态枚举（对应 Flutter `ProEntitlementStatus`）。
 */
enum class ProEntitlementStatus {
    LOADING,
    LOCKED,
    PURCHASING,
    PENDING,
    UNLOCKED,
    ERROR,
}

enum class ProAccessSource(val label: String) {
    LOCKED("未解锁"),
    PURCHASED("Google Play 永久买断已激活"),
    RESTORED("已从 Google Play 恢复购买"),
    DEVELOPER_BYPASS("开发者调试免付费模式"),
}

data class ProEntitlementState(
    val status: ProEntitlementStatus = ProEntitlementStatus.LOCKED,
    val isUnlocked: Boolean = false,
    val accessSource: ProAccessSource = ProAccessSource.LOCKED,
    val developerBypassEnabled: Boolean = false,
    val isDeveloperUnlock: Boolean = false,
    val simulateLocked: Boolean = false,
    val storeAvailable: Boolean = false,
    val productId: String = ProProductConstants.LIFETIME_PRODUCT_ID,
    val productTitle: String = ProProductConstants.DEFAULT_PRODUCT_TITLE,
    val productDescription: String = ProProductConstants.DEFAULT_PRODUCT_DESCRIPTION,
    val displayPrice: String = ProProductConstants.DEFAULT_PRICE_LABEL,
    val errorMessage: String? = null,
    val lastStatusMessage: String = "",
)

/** 商店商品详情快照。 */
data class BillingProductInfo(
    val id: String,
    val title: String,
    val description: String,
    val formattedPrice: String,
)

/** 启动时查询到的商店有效订单状态。 */
sealed interface BillingEntitlementQuery {
    data object None : BillingEntitlementQuery
    data object Purchased : BillingEntitlementQuery
    data object Pending : BillingEntitlementQuery
}

sealed interface BillingPurchaseOutcome {
    data class Success(val source: ProAccessSource, val transactionId: String? = null) : BillingPurchaseOutcome
    data object Cancelled : BillingPurchaseOutcome
    data class Pending(val message: String) : BillingPurchaseOutcome
    data class Error(val message: String) : BillingPurchaseOutcome
}

/**
 * 支付网关抽象接口：
 * - Android 正式环境对接 Google Play Billing Library v7（一次性买断非消耗型商品）
 * - 测试环境可注入可控的 Fake 网关验证购买、取消、失败、Pending 与恢复购买全链路
 */
interface BillingGateway {
    suspend fun isAvailable(): Boolean = true
    suspend fun fetchPriceLabel(productId: String): String?
    suspend fun fetchProductDetails(productId: String): BillingProductInfo? =
        fetchPriceLabel(productId)?.let {
            BillingProductInfo(
                id = productId,
                title = ProProductConstants.DEFAULT_PRODUCT_TITLE,
                description = ProProductConstants.DEFAULT_PRODUCT_DESCRIPTION,
                formattedPrice = it,
            )
        }
    suspend fun queryEntitlement(productId: String): BillingEntitlementQuery = BillingEntitlementQuery.None
    suspend fun purchaseLifetime(productId: String): BillingPurchaseOutcome
    suspend fun restorePurchases(productId: String): Boolean
    fun purchaseUpdates(): Flow<BillingPurchaseOutcome> = emptyFlow()
}

/**
 * 单元测试与离线演示网关。
 */
open class StubBillingGateway(
    var priceLabel: String = ProProductConstants.DEFAULT_PRICE_LABEL,
    var nextPurchaseOutcome: BillingPurchaseOutcome = BillingPurchaseOutcome.Success(ProAccessSource.PURCHASED, "stub-tx-001"),
    var hasRestorablePurchase: Boolean = false,
    var available: Boolean = true,
    var productTitle: String = ProProductConstants.DEFAULT_PRODUCT_TITLE,
    var productDescription: String = ProProductConstants.DEFAULT_PRODUCT_DESCRIPTION,
    var initialEntitlement: BillingEntitlementQuery = BillingEntitlementQuery.None,
) : BillingGateway {
    override suspend fun isAvailable(): Boolean = available
    override suspend fun fetchPriceLabel(productId: String): String = priceLabel
    override suspend fun fetchProductDetails(productId: String): BillingProductInfo? =
        if (!available) null
        else BillingProductInfo(
            id = productId,
            title = productTitle,
            description = productDescription,
            formattedPrice = priceLabel,
        )

    override suspend fun queryEntitlement(productId: String): BillingEntitlementQuery =
        if (hasRestorablePurchase && initialEntitlement == BillingEntitlementQuery.None) {
            BillingEntitlementQuery.None
        } else {
            initialEntitlement
        }

    override suspend fun purchaseLifetime(productId: String): BillingPurchaseOutcome = nextPurchaseOutcome
    override suspend fun restorePurchases(productId: String): Boolean = hasRestorablePurchase
}

/**
 * AI Pro 付费权益状态仓库（一次性买断制 + 开发者默认解锁与内存模拟未购买开关）。
 *
 * 状态机对齐 Flutter `ProEntitlementNotifier` 与 Swift `ProEntitlementStore`：
 * - Debug 开发者构建（`defaultDebugUnlock = true`）默认直接解锁；可通过 `setSimulateLocked(true)`
 *   仅在内存中模拟未购买态预览付费墙，重启后自动恢复；
 * - 正式构建走真实 Google Play Billing：`LOADING -> LOCKED -> PURCHASING -> PENDING / UNLOCKED / ERROR`；
 * - 已购买结果持久化在加密 `SecretStore`，离线启动即时生效。
 */
class ProEntitlementStore(
    private val secretStore: SecretStore,
    private val billingGateway: BillingGateway,
    private val defaultDebugUnlock: Boolean = false,
) {
    companion object {
        private const val KEY_PURCHASED = "filmly.pro.purchased"
        private const val KEY_DEV_BYPASS = "filmly.pro.dev_bypass"
        private const val KEY_SOURCE = "filmly.pro.source"
    }

    private var cachedPurchased = false
    private var cachedSource: ProAccessSource? = null
    private var devBypassStored = false
    private var simulateLockedInMemory = false
    private var hasPendingTransaction = false
    private var updatesJob: Job? = null

    private val _state = MutableStateFlow(
        if (defaultDebugUnlock) {
            ProEntitlementState(
                status = ProEntitlementStatus.UNLOCKED,
                isUnlocked = true,
                accessSource = ProAccessSource.DEVELOPER_BYPASS,
                developerBypassEnabled = true,
                isDeveloperUnlock = true,
                simulateLocked = false,
                lastStatusMessage = ProAccessSource.DEVELOPER_BYPASS.label,
            )
        } else {
            ProEntitlementState(status = ProEntitlementStatus.LOADING)
        }
    )
    val state: StateFlow<ProEntitlementState> = _state.asStateFlow()

    val isProUnlocked: Boolean
        get() = _state.value.isUnlocked

    /** 监听异步购买状态推送（如家长控制或延迟到账的 PENDING 订单最终完成）。 */
    fun startObservingTransactions(scope: CoroutineScope) {
        updatesJob?.cancel()
        updatesJob = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            billingGateway.purchaseUpdates().collect { outcome ->
                applyPurchaseOutcome(outcome)
            }
        }
    }

    suspend fun load(): ProEntitlementState {
        cachedPurchased = secretStore.getSecret(KEY_PURCHASED) == "1"
        devBypassStored = secretStore.getSecret(KEY_DEV_BYPASS) == "1"
        cachedSource = runCatching {
            ProAccessSource.valueOf(secretStore.getSecret(KEY_SOURCE) ?: "")
        }.getOrNull()

        if (cachedPurchased && !simulateLockedInMemory) {
            _state.value = buildSnapshot(statusOverride = ProEntitlementStatus.UNLOCKED)
        }

        loadStoreAndProduct(clearError = false)
        syncPassiveEntitlement()

        val updated = buildSnapshot()
        _state.value = updated
        return updated
    }

    /** 刷新商店可用性与商品报价（对应 Flutter `refreshProduct`）。 */
    suspend fun refreshProduct(): ProEntitlementState {
        loadStoreAndProduct(clearError = true)
        syncPassiveEntitlement()
        val updated = buildSnapshot(
            statusOverride = if (_state.value.status == ProEntitlementStatus.ERROR && !effectiveUnlocked()) {
                ProEntitlementStatus.LOCKED
            } else {
                null
            },
            errorMessage = null,
        )
        _state.value = updated
        return updated
    }

    /**
     * 仅保存在内存中的「模拟未购买」开关（对应 Flutter `setSimulateLocked`），
     * 重启后恢复默认开发者解锁状态。
     */
    fun setSimulateLocked(locked: Boolean): ProEntitlementState {
        if (locked) {
            if (!isDeveloperModeActive()) return _state.value
            simulateLockedInMemory = true
            hasPendingTransaction = false
            val updated = buildSnapshot(
                statusOverride = if (cachedPurchased) ProEntitlementStatus.UNLOCKED else ProEntitlementStatus.LOCKED,
                errorMessage = null,
                lastStatusMessage = "",
            )
            _state.value = updated
            return updated
        }

        simulateLockedInMemory = false
        hasPendingTransaction = false
        val updated = buildSnapshot(
            statusOverride = if (effectiveUnlocked()) ProEntitlementStatus.UNLOCKED else ProEntitlementStatus.LOCKED,
            errorMessage = null,
        )
        _state.value = updated
        return updated
    }

    suspend fun setDeveloperBypass(enabled: Boolean): ProEntitlementState {
        if (defaultDebugUnlock) {
            // Debug 默认解锁构建下，关闭免付费等价于开启内存级「模拟未购买」以便测试或 UI 截图。
            return setSimulateLocked(!enabled)
        }
        secretStore.setSecret(KEY_DEV_BYPASS, if (enabled) "1" else null)
        return load()
    }

    suspend fun purchaseLifetime(): BillingPurchaseOutcome {
        _state.value = _state.value.copy(
            status = ProEntitlementStatus.PURCHASING,
            errorMessage = null,
            lastStatusMessage = "",
        )
        val outcome = runCatching {
            billingGateway.purchaseLifetime(ProProductConstants.LIFETIME_PRODUCT_ID)
        }.getOrElse { error ->
            BillingPurchaseOutcome.Error(error.message?.takeIf { it.isNotBlank() } ?: "购买请求异常，请稍后重试")
        }
        applyPurchaseOutcome(outcome)
        return outcome
    }

    suspend fun restorePurchases(): Boolean {
        _state.value = _state.value.copy(
            status = ProEntitlementStatus.PURCHASING,
            errorMessage = null,
            lastStatusMessage = "",
        )
        val available = runCatching { billingGateway.isAvailable() }.getOrDefault(true)
        if (!available) {
            if (!effectiveUnlocked()) {
                val msg = "当前设备暂不可用 Google Play 服务，请稍后重试"
                _state.value = buildSnapshot(
                    statusOverride = ProEntitlementStatus.ERROR,
                    storeAvailableOverride = false,
                    errorMessage = msg,
                    lastStatusMessage = msg,
                )
            } else {
                _state.value = buildSnapshot(storeAvailableOverride = false)
            }
            return false
        }

        val restored = runCatching {
            billingGateway.restorePurchases(ProProductConstants.LIFETIME_PRODUCT_ID)
        }.getOrDefault(false)

        if (restored) {
            secretStore.setSecret(KEY_PURCHASED, "1")
            secretStore.setSecret(KEY_SOURCE, ProAccessSource.RESTORED.name)
            cachedPurchased = true
            cachedSource = ProAccessSource.RESTORED
            hasPendingTransaction = false
            simulateLockedInMemory = false
            _state.value = buildSnapshot(
                statusOverride = ProEntitlementStatus.UNLOCKED,
                errorMessage = null,
                lastStatusMessage = "已成功恢复 AI Pro 永久权益。",
            )
        } else {
            val notFoundMsg = "未检测到可恢复的 Filmly AI Pro 购买记录"
            _state.value = buildSnapshot(
                statusOverride = if (effectiveUnlocked()) ProEntitlementStatus.UNLOCKED else ProEntitlementStatus.LOCKED,
                errorMessage = if (effectiveUnlocked()) null else notFoundMsg,
                lastStatusMessage = "未检测到可恢复的已购记录。",
            )
        }
        return restored
    }

    suspend fun resetEntitlementForTesting() {
        secretStore.removeSecret(KEY_PURCHASED)
        secretStore.removeSecret(KEY_DEV_BYPASS)
        secretStore.removeSecret(KEY_SOURCE)
        cachedPurchased = false
        cachedSource = null
        devBypassStored = false
        simulateLockedInMemory = false
        hasPendingTransaction = false
        load()
    }

    private suspend fun applyPurchaseOutcome(outcome: BillingPurchaseOutcome) {
        when (outcome) {
            is BillingPurchaseOutcome.Success -> {
                secretStore.setSecret(KEY_PURCHASED, "1")
                secretStore.setSecret(KEY_SOURCE, outcome.source.name)
                cachedPurchased = true
                cachedSource = outcome.source
                hasPendingTransaction = false
                simulateLockedInMemory = false
                _state.value = buildSnapshot(
                    statusOverride = ProEntitlementStatus.UNLOCKED,
                    errorMessage = null,
                    lastStatusMessage = "感谢支持！AI Pro 永久版已解锁。",
                )
            }
            BillingPurchaseOutcome.Cancelled -> {
                hasPendingTransaction = false
                _state.value = buildSnapshot(
                    statusOverride = if (effectiveUnlocked()) ProEntitlementStatus.UNLOCKED else ProEntitlementStatus.LOCKED,
                    errorMessage = null,
                    lastStatusMessage = "已取消购买。",
                )
            }
            is BillingPurchaseOutcome.Pending -> {
                hasPendingTransaction = true
                _state.value = buildSnapshot(
                    statusOverride = ProEntitlementStatus.PENDING,
                    errorMessage = null,
                    lastStatusMessage = outcome.message,
                )
            }
            is BillingPurchaseOutcome.Error -> {
                hasPendingTransaction = false
                if (effectiveUnlocked()) {
                    _state.value = buildSnapshot(errorMessage = null, lastStatusMessage = outcome.message)
                } else {
                    _state.value = buildSnapshot(
                        statusOverride = ProEntitlementStatus.ERROR,
                        errorMessage = outcome.message,
                        lastStatusMessage = outcome.message,
                    )
                }
            }
        }
    }

    private suspend fun loadStoreAndProduct(clearError: Boolean) {
        val available = runCatching { billingGateway.isAvailable() }.getOrDefault(false)
        if (!available) {
            _state.value = _state.value.copy(
                storeAvailable = false,
                errorMessage = if (clearError) null else _state.value.errorMessage,
            )
            return
        }

        val info = runCatching {
            billingGateway.fetchProductDetails(ProProductConstants.LIFETIME_PRODUCT_ID)
        }.getOrNull()

        val current = _state.value
        _state.value = current.copy(
            storeAvailable = true,
            productTitle = info?.title?.takeIf { it.isNotBlank() } ?: current.productTitle,
            productDescription = info?.description?.takeIf { it.isNotBlank() } ?: current.productDescription,
            displayPrice = info?.formattedPrice?.takeIf { it.isNotBlank() } ?: current.displayPrice,
            errorMessage = if (clearError) null else current.errorMessage,
        )
    }

    /**
     * 被动核对当前账号已购或待确认订单（只做升级，不因离线或商店未就绪而误锁本地缓存）。
     */
    private suspend fun syncPassiveEntitlement() {
        if (simulateLockedInMemory) return
        val queried = runCatching {
            billingGateway.queryEntitlement(ProProductConstants.LIFETIME_PRODUCT_ID)
        }.getOrDefault(BillingEntitlementQuery.None)

        when (queried) {
            BillingEntitlementQuery.Purchased -> {
                if (!cachedPurchased) {
                    secretStore.setSecret(KEY_PURCHASED, "1")
                    secretStore.setSecret(KEY_SOURCE, ProAccessSource.PURCHASED.name)
                }
                cachedPurchased = true
                cachedSource = cachedSource ?: ProAccessSource.PURCHASED
                hasPendingTransaction = false
            }
            BillingEntitlementQuery.Pending -> {
                if (!cachedPurchased) {
                    hasPendingTransaction = true
                }
            }
            BillingEntitlementQuery.None -> Unit
        }
    }

    private fun isDeveloperModeActive(): Boolean = defaultDebugUnlock || devBypassStored

    private fun effectiveUnlocked(): Boolean {
        if (isDeveloperModeActive() && !simulateLockedInMemory) return true
        if (simulateLockedInMemory) return cachedPurchased
        return cachedPurchased
    }

    private fun buildSnapshot(
        statusOverride: ProEntitlementStatus? = null,
        storeAvailableOverride: Boolean? = null,
        errorMessage: String? = _state.value.errorMessage,
        lastStatusMessage: String? = null,
    ): ProEntitlementState {
        val current = _state.value
        val unlocked = effectiveUnlocked()
        val devUnlock = isDeveloperModeActive()
        val activeBypass = devUnlock && !simulateLockedInMemory

        val source = when {
            cachedPurchased && (!simulateLockedInMemory || !devUnlock) -> cachedSource ?: ProAccessSource.PURCHASED
            activeBypass -> ProAccessSource.DEVELOPER_BYPASS
            cachedPurchased -> cachedSource ?: ProAccessSource.PURCHASED
            else -> ProAccessSource.LOCKED
        }

        val resolvedStatus = statusOverride ?: when {
            unlocked -> ProEntitlementStatus.UNLOCKED
            hasPendingTransaction -> ProEntitlementStatus.PENDING
            current.status == ProEntitlementStatus.ERROR -> ProEntitlementStatus.ERROR
            else -> ProEntitlementStatus.LOCKED
        }

        val resolvedMessage = lastStatusMessage ?: when {
            unlocked -> source.label
            hasPendingTransaction -> current.lastStatusMessage.ifBlank { "购买请求已提交，正在等待 Google Play 确认。" }
            else -> ""
        }

        return current.copy(
            status = resolvedStatus,
            isUnlocked = unlocked,
            accessSource = source,
            developerBypassEnabled = activeBypass,
            isDeveloperUnlock = devUnlock,
            simulateLocked = simulateLockedInMemory,
            storeAvailable = storeAvailableOverride ?: current.storeAvailable,
            errorMessage = errorMessage,
            lastStatusMessage = resolvedMessage,
        )
    }
}
