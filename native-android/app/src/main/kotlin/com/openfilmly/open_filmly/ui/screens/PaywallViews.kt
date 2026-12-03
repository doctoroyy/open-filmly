package com.openfilmly.open_filmly.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircleOutline
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.openfilmly.core.purchase.ProAccessSource
import com.openfilmly.core.purchase.ProEntitlementStatus
import com.openfilmly.open_filmly.BuildConfig
import com.openfilmly.open_filmly.state.AppState
import com.openfilmly.open_filmly.state.AppUiSnapshot
import com.openfilmly.open_filmly.ui.design.FilmlyBadge
import com.openfilmly.open_filmly.ui.design.FilmlyButton
import com.openfilmly.open_filmly.ui.design.FilmlyButtonVariant
import com.openfilmly.open_filmly.ui.design.FilmlyCard
import com.openfilmly.open_filmly.ui.design.FilmlyCircleButton
import com.openfilmly.open_filmly.ui.design.FilmlyColors
import com.openfilmly.open_filmly.ui.design.FilmlyLoadingIndicator
import com.openfilmly.open_filmly.ui.design.FilmlySectionDivider
import com.openfilmly.open_filmly.ui.design.FilmlySwitchTile
import com.openfilmly.open_filmly.ui.design.FilmlyTheme
import com.openfilmly.open_filmly.ui.design.filmlyClickable
import com.openfilmly.open_filmly.ui.design.filmlyBouncingOverscroll
import com.openfilmly.open_filmly.ui.design.filmlyInsetDecoration
import com.openfilmly.open_filmly.ui.design.filmlyShadow
import com.openfilmly.open_filmly.ui.design.filmlyTag
import com.openfilmly.open_filmly.ui.design.filmlyTextStyle

private data class PaywallFeatureItem(
    val title: String,
    val detail: String,
)

private val PaywallFeatures = listOf(
    PaywallFeatureItem(
        title = "多模型自由切换",
        detail = "支持 Gemini、OpenAI、Anthropic、DeepSeek、通义千问及 Ollama 本地服务",
    ),
    PaywallFeatureItem(
        title = "自然语言找片与库体检",
        detail = "一句话定位对白场景，自动识别重复文件与缺失海报元数据",
    ),
    PaywallFeatureItem(
        title = "安全审批整理",
        detail = "智能合集、命名整理与字幕生成先预览后执行，每一步均可回溯",
    ),
    PaywallFeatureItem(
        title = "AI 字幕伴看",
        detail = "观影过程中随时提问剧情脉络与台词背景，秒级跳转对应片段",
    ),
)

/**
 * 壳层付费墙弹层内容宿主（对应 Flutter `AiProPaywallSheet` 内的 `_AiProPaywallCard`）。
 * 外层遮罩、滑入/下拉手势与自动关闭由壳层 `ShellAiProPaywallHost` 统一管理。
 */
@Composable
fun AiProPaywallHost(
    state: AppState,
    ui: AppUiSnapshot,
    onClose: () -> Unit = { state.shell.dismissAiProPaywall() },
    isDialog: Boolean = false,
) {
    LaunchedEffect(Unit) {
        if (!ui.proState.storeAvailable) {
            state.refreshProProduct()
        }
    }

    val modifier = if (isDialog) {
        Modifier
            .widthIn(max = 460.dp)
            .verticalScroll(rememberScrollState())
    } else {
        Modifier
            .fillMaxWidth()
            .widthIn(max = if (FilmlyTheme.isMobileLayout) 640.dp else 460.dp)
            .verticalScroll(rememberScrollState())
    }

    Box(modifier = modifier) {
        AiProPaywallCard(
            state = state,
            ui = ui,
            isSheet = !isDialog && FilmlyTheme.isMobileLayout,
            showCloseButton = true,
            onClose = onClose,
        )
    }
}

/**
 * 直接访问 `/agent` 但尚未解锁 AI Pro 时的整页买断门控视图（对应 Flutter `AiProGateView`）。
 */
@Composable
fun AiProGateView(
    state: AppState,
    ui: AppUiSnapshot,
) {
    val c = FilmlyTheme.colors
    LaunchedEffect(Unit) {
        if (!ui.proState.storeAvailable) {
            state.refreshProProduct()
        }
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(c.canvas)
            .windowInsetsPadding(WindowInsets.systemBars.union(WindowInsets.displayCutout))
            .filmlyTag("ai_pro_gate_view")
            .filmlyBouncingOverscroll()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 24.dp),
        contentAlignment = Alignment.Center
    ) {
        Box(modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth()) {
            AiProPaywallCard(
                state = state,
                ui = ui,
                isSheet = false,
                showCloseButton = state.shellCanPop,
                onClose = { state.shellGoBack() },
            )
        }
    }
}

/** AI Pro 买断权益整页视图（保留旧入口名以兼容既有引用）。 */
@Composable
fun AiProPaywallScreen(
    state: AppState,
    ui: AppUiSnapshot,
) {
    AiProGateView(state = state, ui = ui)
}

/**
 * AI 路由守卫（对应 Flutter `_AiProRouteGuard`）：未解锁时展示整页买断门控，
 * 加载中显示加载指示，解锁后立即呈现目标页面。
 */
@Composable
fun AiProRouteGuard(
    state: AppState,
    ui: AppUiSnapshot,
    content: @Composable () -> Unit,
) {
    val c = FilmlyTheme.colors
    when {
        ui.proState.isUnlocked -> content()
        !ui.isReady || ui.proState.status == ProEntitlementStatus.LOADING -> {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(c.canvas),
                contentAlignment = Alignment.Center
            ) {
                FilmlyLoadingIndicator()
            }
        }
        else -> AiProGateView(state = state, ui = ui)
    }
}

/**
 * 开发者内购调试区段（对应 Flutter `DeveloperPurchaseDebugSection`）：
 * 仅在 Debug 构建且处于开发者解锁模式时挂载于设置页底部；
 * 开关「模拟未购买」仅存内存，重启 App 后自动恢复默认解锁。
 */
@Composable
fun DeveloperPurchaseDebugSection(
    state: AppState,
    ui: AppUiSnapshot,
) {
    if (!BuildConfig.DEBUG || !ui.proState.isDeveloperUnlock) return
    val c = FilmlyTheme.colors
    val simulateLocked = ui.proState.simulateLocked
    val price = ui.proState.displayPrice

    FilmlyCard(
        radius = 16.dp,
        padding = PaddingValues(start = 16.dp, top = 14.dp, end = 16.dp, bottom = 10.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = "开发者：AI Pro 内购调试",
                color = c.textPrimary,
                style = filmlyTextStyle(15, FontWeight.Bold),
                modifier = Modifier.weight(1f),
            )
            Spacer(Modifier.width(8.dp))
            FilmlyBadge(label = "DEBUG 解锁构建", accent = true)
        }
        Spacer(Modifier.height(6.dp))
        Text(
            text = "当前为 Debug / 开发者解锁构建，默认可直接体验全部 AI 功能；正式 Release 构建将强制走真实 Google Play 买断验证。",
            color = c.textSecondary,
            style = filmlyTextStyle(12.5, lineHeight = 1.45),
        )
        Spacer(Modifier.height(10.dp))
        FilmlySectionDivider(indent = 0.dp)
        FilmlySwitchTile(
            title = "开发者：模拟未购买（测试付费墙）",
            subtitle = if (simulateLocked) {
                "已开启模拟锁住 · 商店报价 $price"
            } else {
                "当前处于开发者默认已解锁 · 商店报价 $price"
            },
            checked = simulateLocked,
            onCheckedChange = { state.setProSimulateLocked(it) },
            padding = PaddingValues(vertical = 10.dp),
            tag = "dev_simulate_locked_switch",
        )
        Box(
            modifier = Modifier.fillMaxWidth(),
            contentAlignment = Alignment.CenterEnd
        ) {
            FilmlyButton(
                text = "立即预览付费墙",
                variant = FilmlyButtonVariant.GHOST,
                foregroundColor = c.accent,
                height = 34.dp,
                contentPadding = PaddingValues(horizontal = 10.dp),
                tag = "dev_preview_paywall_button",
                onClick = {
                    if (!simulateLocked) {
                        state.setProSimulateLocked(true)
                    }
                    state.presentAiProPaywall()
                }
            )
        }
    }
}

@Composable
private fun AiProPaywallCard(
    state: AppState,
    ui: AppUiSnapshot,
    isSheet: Boolean,
    showCloseButton: Boolean,
    onClose: (() -> Unit)? = null,
) {
    val c = FilmlyTheme.colors
    val entitlement = ui.proState
    val status = entitlement.status
    val unlocked = entitlement.isUnlocked
    val isBusy = status == ProEntitlementStatus.PURCHASING || status == ProEntitlementStatus.PENDING
    val isLoadingPrice = status == ProEntitlementStatus.LOADING
    val isPending = status == ProEntitlementStatus.PENDING
    val errorText = entitlement.errorMessage?.trim().orEmpty()
    val hasError = status == ProEntitlementStatus.ERROR || errorText.isNotEmpty()

    val shape = if (isSheet) {
        RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp)
    } else {
        RoundedCornerShape(22.dp)
    }

    val cardModifier = Modifier
        .fillMaxWidth()
        .semantics { testTag = "ai_pro_paywall_sheet" }
        .filmlyShadow(c.floatingShadow, shape)
        .background(c.surface1, shape)
        .then(
            if (isSheet) {
                val borderColor = c.borderSubtle
                Modifier.drawBehind {
                    drawLine(
                        color = borderColor,
                        start = Offset(24.dp.toPx(), 0f),
                        end = Offset(size.width - 24.dp.toPx(), 0f),
                        strokeWidth = FilmlyColors.borderWidth.toPx(),
                    )
                }
            } else {
                Modifier.border(FilmlyColors.borderWidth, c.borderSubtle, shape)
            }
        )
        .then(if (isSheet) Modifier.navigationBarsPadding() else Modifier)
        .padding(start = 22.dp, top = if (isSheet) 12.dp else 22.dp, end = 22.dp, bottom = 20.dp)

    Column(modifier = cardModifier) {
        if (isSheet) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 14.dp),
                contentAlignment = Alignment.Center
            ) {
                Box(
                    modifier = Modifier
                        .width(38.dp)
                        .height(4.dp)
                        .background(c.surface3, RoundedCornerShape(2.dp))
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically
        ) {
            FilmlyBadge(
                label = "FILMLY AI PRO",
                accent = true,
                icon = Icons.Outlined.AutoAwesome,
                padding = PaddingValues(horizontal = 10.dp, vertical = 5.dp),
            )
            Spacer(Modifier.weight(1f))
            if (showCloseButton && onClose != null) {
                FilmlyCircleButton(
                    icon = Icons.Rounded.Close,
                    contentDescription = "关闭",
                    tag = "paywall_close_button",
                    size = 32.dp,
                    iconSize = 17.dp,
                    circle = true,
                    onClick = onClose,
                )
            }
        }

        Spacer(Modifier.height(14.dp))

        Text(
            text = entitlement.productTitle,
            color = c.textPrimary,
            style = filmlyTextStyle(22, FontWeight.ExtraBold, letterSpacing = -0.5),
        )
        Spacer(Modifier.height(4.dp))
        Text(
            text = "一次买断，永久解锁全端 AI 智能能力，无订阅焦虑",
            color = c.textSecondary,
            style = filmlyTextStyle(13.5, lineHeight = 1.4),
        )

        Spacer(Modifier.height(16.dp))

        // 4 条核心权益卖点
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyInsetDecoration(radius = 14.dp)
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(11.dp)
        ) {
            PaywallFeatures.forEach { feature ->
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.Top
                ) {
                    Box(
                        modifier = Modifier
                            .padding(top = 1.dp)
                            .size(20.dp)
                            .background(c.iconPlateAccentBg, RoundedCornerShape(6.dp)),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(
                            imageVector = Icons.Rounded.Check,
                            contentDescription = null,
                            tint = c.iconPlateAccentFg,
                            modifier = Modifier.size(13.5.dp),
                        )
                    }
                    Spacer(Modifier.width(10.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = feature.title,
                            color = c.textPrimary,
                            style = filmlyTextStyle(13.5, FontWeight.SemiBold),
                        )
                        Spacer(Modifier.height(2.dp))
                        Text(
                            text = feature.detail,
                            color = c.textSecondary,
                            style = filmlyTextStyle(12, lineHeight = 1.38),
                        )
                    }
                }
            }
        }

        Spacer(Modifier.height(14.dp))

        // 价格区（含加载骨架屏）
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .filmlyInsetDecoration(radius = 12.dp)
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "一次性买断 · 永久使用",
                    color = c.textPrimary,
                    style = filmlyTextStyle(13.5, FontWeight.SemiBold),
                )
                Spacer(Modifier.height(2.dp))
                Text(
                    text = "支持同 Google Play 账号设备恢复购买",
                    color = c.textMuted,
                    style = filmlyTextStyle(11.5),
                )
            }
            if (isLoadingPrice) {
                Box(
                    modifier = Modifier
                        .padding(end = 6.dp)
                        .size(width = 44.dp, height = 22.dp)
                        .filmlyTag("paywall_price_skeleton")
                        .background(c.surface3, RoundedCornerShape(6.dp))
                )
            }
            Text(
                text = entitlement.displayPrice,
                color = c.textPrimary,
                style = filmlyTextStyle(21, FontWeight.ExtraBold, letterSpacing = -0.4, tabularFigures = true),
                modifier = Modifier.filmlyTag("paywall_price_text"),
            )
        }

        if (unlocked) {
            Spacer(Modifier.height(12.dp))
            PaywallUnlockedBanner(source = entitlement.accessSource)
        } else if (isPending) {
            Spacer(Modifier.height(12.dp))
            PaywallPendingBanner()
        } else if (hasError) {
            Spacer(Modifier.height(12.dp))
            PaywallErrorBanner(
                message = errorText.ifEmpty { "购买未能完成，请稍后重试" },
                isBusy = isBusy,
                onRetry = {
                    if (entitlement.storeAvailable) {
                        state.purchaseProLifetime()
                    } else {
                        state.refreshProProduct()
                    }
                },
            )
        }

        Spacer(Modifier.height(16.dp))

        val purchaseLabel = when {
            unlocked -> "已解锁 Filmly AI Pro"
            status == ProEntitlementStatus.PURCHASING -> "正在确认购买…"
            status == ProEntitlementStatus.PENDING -> "等待 Google Play 确认…"
            else -> "立即解锁（一次性买断）"
        }
        FilmlyButton(
            text = purchaseLabel,
            variant = FilmlyButtonVariant.PRIMARY,
            height = 48.dp,
            radius = 13.dp,
            expanded = true,
            loading = status == ProEntitlementStatus.PURCHASING && !unlocked,
            enabled = !isBusy && !unlocked,
            tag = "paywall_purchase_button",
            onClick = { state.purchaseProLifetime() },
        )

        Spacer(Modifier.height(8.dp))

        Box(modifier = Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            FilmlyButton(
                text = "恢复购买",
                variant = FilmlyButtonVariant.GHOST,
                height = 36.dp,
                contentPadding = PaddingValues(horizontal = 16.dp),
                enabled = !isBusy,
                tag = "paywall_restore_button",
                onClick = { state.restoreProPurchases() },
            )
        }

        Spacer(Modifier.height(4.dp))

        val uriHandler = LocalUriHandler.current
        Text(
            text = "自带 API Key 直连模型服务商，Filmly 不收集你的聊天或媒体库数据",
            color = c.textMuted,
            style = filmlyTextStyle(11.5, lineHeight = 1.4),
            textAlign = TextAlign.Center,
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(8.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically
        ) {
            PaywallLegalLink("隐私政策") {
                runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/privacy") }
            }
            Text(" · ", color = c.textMuted, style = filmlyTextStyle(11.5))
            PaywallLegalLink("使用条款 (EULA)") {
                runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/terms") }
            }
            Text(" · ", color = c.textMuted, style = filmlyTextStyle(11.5))
            PaywallLegalLink("技术支持") {
                runCatching { uriHandler.openUri("https://filmly.doctoroyy.net/support") }
            }
        }
    }
}

@Composable
private fun PaywallLegalLink(label: String, onClick: () -> Unit) {
    val c = FilmlyTheme.colors
    Text(
        text = label,
        color = c.accent,
        style = filmlyTextStyle(11.5, FontWeight.Medium),
        modifier = Modifier
            .filmlyClickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = 4.dp, vertical = 2.dp)
    )
}

@Composable
private fun PaywallPendingBanner() {
    val c = FilmlyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("paywall_pending_banner")
            .background(c.accentSoft, RoundedCornerShape(10.dp))
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        FilmlyLoadingIndicator(radius = 7.dp, color = c.accent)
        Spacer(Modifier.width(8.dp))
        Text(
            text = "购买请求已提交，正在等待家长控制或 Google Play 确认，通过后将自动解锁。",
            color = c.accent,
            style = filmlyTextStyle(12, lineHeight = 1.38),
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun PaywallErrorBanner(
    message: String,
    isBusy: Boolean,
    onRetry: () -> Unit,
) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(10.dp)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("paywall_error_banner")
            .background(c.dangerSoft, shape)
            .border(FilmlyColors.borderWidth, c.danger.copy(alpha = 0.35f), shape)
            .padding(start = 12.dp, top = 9.dp, end = 8.dp, bottom = 9.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = Icons.Rounded.ErrorOutline,
            contentDescription = null,
            tint = c.danger,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = message,
            color = c.danger,
            style = filmlyTextStyle(12, lineHeight = 1.35),
            modifier = Modifier.weight(1f),
        )
        FilmlyButton(
            text = "重试",
            variant = FilmlyButtonVariant.GHOST,
            foregroundColor = c.accent,
            height = 30.dp,
            contentPadding = PaddingValues(horizontal = 8.dp),
            enabled = !isBusy,
            tag = "paywall_retry_button",
            onClick = onRetry,
        )
    }
}

@Composable
private fun PaywallUnlockedBanner(source: ProAccessSource) {
    val c = FilmlyTheme.colors
    val shape = RoundedCornerShape(10.dp)
    val message = when (source) {
        ProAccessSource.DEVELOPER_BYPASS -> "当前为开发者解锁构建，已默认解锁全部 AI 功能。"
        ProAccessSource.PURCHASED, ProAccessSource.RESTORED, ProAccessSource.LOCKED ->
            "已通过 Google Play 买断解锁，全部 AI 功能可永久使用。"
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .filmlyTag("paywall_unlocked_banner")
            .background(c.successSoft, shape)
            .border(FilmlyColors.borderWidth, c.success.copy(alpha = 0.35f), shape)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = Icons.Rounded.CheckCircleOutline,
            contentDescription = null,
            tint = c.success,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = message,
            color = c.success,
            style = filmlyTextStyle(12, lineHeight = 1.38),
            modifier = Modifier.weight(1f),
        )
    }
}
