import OpenFilmlyCore
import SwiftUI

// MARK: - Filmly AI Pro 一次性买断付费墙卡片（对应 Flutter `_AiProPaywallCard`）

/// 付费墙主体卡片：权益卖点、价格、购买 / 恢复购买、等待确认与错误态。
/// 同时被底部弹层 / 居中对话框（`aiProPaywallHost()`）与整页门控（`AiProGateView`）复用。
struct AiProPaywallCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.openURL) private var openURL
    @Environment(AppState.self) private var appState

    /// `true` 为底部弹层形态（仅顶部 24pt 圆角 + 拖拽把手），`false` 为对话框 / 整页卡片形态（22pt 圆角）。
    let isSheet: Bool
    let showCloseButton: Bool
    var onClose: (() -> Void)?

    private static let features: [(title: String, detail: String)] = [
        ("多模型自由切换", "支持 Gemini、OpenAI、Anthropic、DeepSeek、通义千问及 Ollama 本地服务"),
        ("自然语言找片与库体检", "一句话定位对白场景，自动识别重复文件与缺失海报元数据"),
        ("安全审批整理", "智能合集、命名整理与字幕生成先预览后执行，每一步均可回溯"),
        ("AI 字幕伴看", "观影过程中随时提问剧情脉络与台词背景，秒级跳转对应片段"),
    ]

    var body: some View {
        let store = appState.entitlementStore
        let status = store.status
        let unlocked = store.isEntitled
        let isBusy = status == .purchasing || status == .pending
        let isLoadingPrice = status == .loading
        let isPending = status == .pending
        let errorText = store.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasError = status == .error || !errorText.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            if isSheet {
                RoundedRectangle(cornerRadius: 2)
                    .fill(t.surface3)
                    .frame(width: 38, height: 4)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 14)
                    .accessibilityHidden(true)
            }

            HStack(alignment: .center, spacing: 0) {
                AiSetBadge(
                    label: "FILMLY AI PRO",
                    accent: true,
                    icon: "sparkles",
                    horizontalPadding: 10,
                    verticalPadding: 5
                )
                Spacer(minLength: 8)
                if showCloseButton {
                    AiSetCircleButton(
                        systemName: "xmark",
                        size: 32,
                        iconPointSize: 11,
                        circle: true,
                        action: onClose
                    )
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("paywall_close_button")
                }
            }

            Spacer().frame(height: 14)

            AiSetLine(store.productTitle, 22, .heavy, color: t.textPrimary, tracking: -0.5)

            Spacer().frame(height: 4)

            AiSetParagraph("一次买断，永久解锁全端 AI 智能能力，无订阅焦虑", 13.5, color: t.textSecondary, height: 1.4)

            Spacer().frame(height: 16)

            featureList

            Spacer().frame(height: 14)

            priceRow(price: store.localizedPrice, isLoadingPrice: isLoadingPrice)

            if unlocked {
                Spacer().frame(height: 12)
                unlockedBanner(source: store.unlockSource)
            } else if isPending {
                Spacer().frame(height: 12)
                pendingBanner
            } else if hasError {
                Spacer().frame(height: 12)
                errorBanner(
                    message: errorText.isEmpty ? "购买未能完成，请稍后重试" : errorText,
                    isBusy: isBusy,
                    storeAvailable: store.storeAvailable
                )
            }

            Spacer().frame(height: 16)

            AiSetButton(
                label: purchaseLabel(status: status, unlocked: unlocked),
                variant: .primary,
                loading: status == .purchasing && !unlocked,
                expanded: true,
                height: 48,
                radius: 13,
                action: (isBusy || unlocked) ? nil : { Task { await store.purchase() } }
            )
            .accessibilityIdentifier("paywall_purchase_button")

            Spacer().frame(height: 8)

            AiSetButton(
                label: "恢复购买",
                variant: .ghost,
                height: 36,
                horizontalPadding: 16,
                action: isBusy ? nil : { Task { await store.restorePurchases() } }
            )
            .fixedSize()
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("paywall_restore_button")

            Spacer().frame(height: 4)

            AiSetParagraph("自带 API Key 直连模型服务商，Filmly 不收集你的聊天或媒体库数据", 11.5, color: t.textMuted, height: 1.4, alignment: .center)
                .frame(maxWidth: .infinity)

            HStack(spacing: 10) {
                legalLinkButton("隐私政策", url: "https://filmly.doctoroyy.net/privacy")
                Text("·").font(.system(size: 11)).foregroundStyle(t.textMuted)
                legalLinkButton("使用条款 (EULA)", url: "https://filmly.doctoroyy.net/terms")
                Text("·").font(.system(size: 11)).foregroundStyle(t.textMuted)
                legalLinkButton("技术支持", url: "https://filmly.doctoroyy.net/support")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        }
        .padding(EdgeInsets(top: isSheet ? 12 : 22, leading: 22, bottom: 20, trailing: 22))
        .background { cardBackground }
        .animation(.easeInOut(duration: 0.18), value: status)
        .animation(.easeInOut(duration: 0.18), value: unlocked)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_pro_paywall_sheet")
    }

    // MARK: 卡片底板

    @ViewBuilder
    private var cardBackground: some View {
        let shadow = t.aiSetFloatingShadow
        if isSheet {
            // 底部弹层：仅顶部圆角与顶部描边，表面色一直延伸到屏幕底缘（覆盖 Home 指示条区域）。
            let shape = UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24, style: .circular)
            ZStack(alignment: .top) {
                shape
                    .fill(t.surface1)
                    .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
                shape
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                    .mask(alignment: .top) { Rectangle().frame(height: 24) }
            }
            .ignoresSafeArea(edges: .bottom)
        } else {
            let shape = RoundedRectangle(cornerRadius: 22)
            ZStack {
                shape
                    .fill(t.surface1)
                    .shadow(color: shadow.color, radius: shadow.radius, x: 0, y: shadow.y)
                shape
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            }
        }
    }

    // MARK: 权益卖点

    private var featureList: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(Self.features.enumerated()), id: \.offset) { _, feature in
                HStack(alignment: .top, spacing: 10) {
                    AiSetIcon(systemName: "checkmark", pointSize: 9.5, box: 20, weight: .bold, color: t.iconPlateAccentFg)
                        .background(RoundedRectangle(cornerRadius: 6).fill(t.iconPlateAccentBg))
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        AiSetLine(feature.title, 13.5, .semibold, color: t.textPrimary)
                        AiSetParagraph(feature.detail, 12, color: t.textSecondary, height: 1.38)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(t.surface2))
    }

    // MARK: 价格

    private func priceRow(price: String, isLoadingPrice: Bool) -> some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                AiSetLine("一次性买断 · 永久使用", 13.5, .semibold, color: t.textPrimary)
                AiSetLine("支持同 Apple ID 设备恢复购买", 11.5, color: t.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isLoadingPrice {
                RoundedRectangle(cornerRadius: 6)
                    .fill(t.surface3)
                    .frame(width: 44, height: 22)
                    .padding(.trailing, 6)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("paywall_price_skeleton")
            }

            AiSetLine(price, 21, .heavy, color: t.textPrimary, tracking: -0.4, monospacedDigit: true)
                .fixedSize()
                .accessibilityIdentifier("paywall_price_text")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(t.surface2))
    }

    // MARK: 状态横幅

    private var pendingBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            AiSetLoadingIndicator(radius: 7, color: t.accent)
            AiSetParagraph("购买请求已提交，正在等待家长控制或 App Store 确认，通过后将自动解锁。", 12, color: t.accent, height: 1.38)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(t.accentSoft))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("paywall_pending_banner")
    }

    private func errorBanner(message: String, isBusy: Bool, storeAvailable: Bool) -> some View {
        let store = appState.entitlementStore
        return HStack(alignment: .center, spacing: 0) {
            AiSetIcon(systemName: "exclamationmark.circle", pointSize: 13, box: 16, weight: .medium, color: t.danger)
            Spacer().frame(width: 8)
            AiSetParagraph(message, 12, color: t.danger, height: 1.35)
                .frame(maxWidth: .infinity, alignment: .leading)
            AiSetButton(
                label: "重试",
                variant: .ghost,
                height: 30,
                horizontalPadding: 8,
                foregroundColor: t.accent,
                action: isBusy ? nil : {
                    Task {
                        if storeAvailable {
                            await store.purchase()
                        } else {
                            await store.refreshProduct()
                        }
                    }
                }
            )
            .fixedSize()
            .accessibilityIdentifier("paywall_retry_button")
        }
        .padding(EdgeInsets(
            top: 9 + FilmlyThemeTokens.borderWidth,
            leading: 12 + FilmlyThemeTokens.borderWidth,
            bottom: 9 + FilmlyThemeTokens.borderWidth,
            trailing: 8 + FilmlyThemeTokens.borderWidth
        ))
        .background(RoundedRectangle(cornerRadius: 10).fill(t.dangerSoft))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(t.danger.opacity(0.35), lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("paywall_error_banner")
    }

    /// 已解锁态提示（原生补充：Flutter 弹层在已解锁时不会出现；整页形态下已解锁时用它说明当前权益来源）。
    private func unlockedBanner(source: ProUnlockSource) -> some View {
        let message: String
        switch source {
        case .debugDeveloperUnlock:
            message = "当前为开发者解锁构建，已默认解锁全部 AI 功能。"
        case .storeKitPurchased, .none:
            message = "已通过 App Store 买断解锁，全部 AI 功能可永久使用。"
        }
        return HStack(alignment: .center, spacing: 8) {
            AiSetIcon(systemName: "checkmark.circle", pointSize: 13, box: 16, weight: .medium, color: t.success)
            AiSetParagraph(message, 12, color: t.success, height: 1.38)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12 + FilmlyThemeTokens.borderWidth)
        .padding(.vertical, 10 + FilmlyThemeTokens.borderWidth)
        .background(RoundedRectangle(cornerRadius: 10).fill(t.successSoft))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(t.success.opacity(0.35), lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("paywall_unlocked_banner")
    }

    private func legalLinkButton(_ label: String, url: String) -> some View {
        Button {
            if let parsed = URL(string: url) { openURL(parsed) }
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(t.textSecondary)
                .underline(true, color: t.textMuted.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .buttonStyle(.plain)
    }

    private func purchaseLabel(status: ProEntitlementStatus, unlocked: Bool) -> String {
        if unlocked { return "已解锁 Filmly AI Pro" }
        switch status {
        case .purchasing: return "正在确认购买…"
        case .pending: return "等待 App Store 确认…"
        default: return "立即解锁（一次性买断）"
        }
    }
}

// MARK: - 整页 AI Pro 门控视图（对应 Flutter `AiProGateView`）

/// 直接访问 AI 页面但尚未解锁时的整页买断门控：画布居中一张最大 460pt 宽的付费墙卡片。
public struct AiProGateView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    public var body: some View {
        GeometryReader { geo in
            ScrollView {
                AiProPaywallCard(
                    isSheet: false,
                    // 存在上一页时提供关闭键返回（Flutter 仅能依赖系统返回手势，这里补上显式出口）。
                    showCloseButton: appState.shellCanPop,
                    onClose: { appState.shellGoBack() }
                )
                .frame(maxWidth: 460)
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .background(t.canvas.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_pro_gate_view")
    }
}

/// AI Pro 买断权益页（侧边栏根页 / 压栈目的地）。弹层形态请使用 `appState.requireAiPro { ... }`
/// 或 `appState.presentAiProPaywall()`，由 `aiProPaywallHost()` 负责呈现。
public struct AiProPaywallView: View {
    public init() {}

    public var body: some View {
        AiProGateView()
    }
}

/// AI 路由守卫（对应 Flutter `_AiProRouteGuard`）：未解锁时展示整页买断门控，
/// 权益仍在加载时展示加载指示，解锁后立即呈现目标页面。
public struct AiProRouteGuard<Content: View>: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        let store = appState.entitlementStore
        if store.isEntitled {
            content()
        } else if store.status == .loading {
            ZStack {
                t.canvas.ignoresSafeArea()
                AiSetLoadingIndicator()
            }
        } else {
            AiProGateView()
        }
    }
}

// MARK: - 开发者调试区段（对应 Flutter `DeveloperPurchaseDebugSection`）

/// 仅在开发者解锁构建（Debug / `FILMLY_DEV_UNLOCK`）下显示，挂载于设置页底部，
/// 用于模拟未购买状态以测试付费墙与购买流程；Release 构建下渲染为空。
public struct DeveloperPurchaseDebugSection: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    public var body: some View {
        #if DEBUG || FILMLY_DEV_UNLOCK
        let store = appState.entitlementStore
        if kDevUnlockBuild && store.debugDeveloperUnlockEnabled {
            AiSetCard(radius: 16, padding: EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 16)) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 8) {
                        AiSetLine("开发者：AI Pro 内购调试", 15, .bold, color: t.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        AiSetBadge(label: "DEBUG 解锁构建", accent: true)
                            .fixedSize()
                    }

                    Spacer().frame(height: 6)

                    AiSetParagraph("当前为 Debug / 开发者解锁构建，默认可直接体验全部 AI 功能；上传 TestFlight 与 App Store 的 Release 构建将强制走真实 StoreKit 买断验证。", 12.5, color: t.textSecondary, height: 1.45)

                    Spacer().frame(height: 10)

                    Rectangle()
                        .fill(t.divider)
                        .frame(height: 0.5)

                    simulateLockedTile(store: store)

                    AiSetButton(
                        label: "立即预览付费墙",
                        variant: .ghost,
                        height: 34,
                        horizontalPadding: 10,
                        foregroundColor: t.accent,
                        action: {
                            if !store.simulateLocked {
                                store.setSimulateLocked(true)
                            }
                            appState.presentAiProPaywall()
                        }
                    )
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("dev_preview_paywall_button")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        #else
        EmptyView()
        #endif
    }

    /// 对应 Flutter `FilmlySwitchTile`：点击整行即可切换。
    private func simulateLockedTile(store: ProEntitlementStore) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                AiSetParagraph("开发者：模拟未购买（测试付费墙）", 15, .semibold, color: t.textPrimary, tracking: -0.2)
                AiSetParagraph(store.simulateLocked ? "已开启模拟锁住 · 商店报价 \(store.localizedPrice)" : "当前处于开发者默认已解锁 · 商店报价 \(store.localizedPrice)", 12, color: t.textMuted, height: 1.35)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            AiSetSwitch(value: store.simulateLocked) { newValue in
                store.setSimulateLocked(newValue)
            }
            .accessibilityLabel("开发者：模拟未购买（测试付费墙）")
            .accessibilityIdentifier("paywall_debug_lock_switch")
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture {
            AiSetHaptics.selectionClick()
            store.setSimulateLocked(!store.simulateLocked)
        }
    }
}
