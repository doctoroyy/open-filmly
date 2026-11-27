import OpenFilmlyCore
import SwiftUI

// MARK: - AI Pro 付费墙弹层宿主（对应 Flutter `AiProPaywallSheet.show(context)`）
//
// 用法：
//   1. 壳层根视图挂一次 `.aiProPaywallHost()`（全屏播放器等独立呈现层的根部可再挂一次）。
//   2. 任意页面调用 `appState.requireAiPro { ... }`（已解锁立即执行，否则弹付费墙，买断 / 恢复成功后执行），
//      或 `appState.presentAiProPaywall()` 直接弹出。
//
// 形态与 Flutter 一致：
//   - 手机 / 窄屏：自绘底部弹层（顶部 24pt 圆角 + 拖拽把手，可下拉或点遮罩关闭）；
//   - 非手机且宽度 ≥ 640：居中对话框（最大宽 460，四周留白 24 / 28）；
//   - 遮罩为黑色 62%（深色）/ 38%（浅色）；购买或恢复成功解锁后自动关闭。

public extension View {
    /// 挂载 AI Pro 付费墙弹层宿主。多个宿主同时存在时，仅最后出现（最上层）的宿主负责呈现。
    func aiProPaywallHost() -> some View {
        modifier(AiProPaywallHostModifier())
    }
}

/// 记录当前存活的付费墙宿主，保证弹层只在最上层宿主里渲染一次。
@MainActor
@Observable
final class AiProPaywallHostRegistry {
    static let shared = AiProPaywallHostRegistry()

    private(set) var stack: [UUID] = []

    var top: UUID? { stack.last }

    func register(_ id: UUID) {
        guard !stack.contains(id) else { return }
        stack.append(id)
    }

    func unregister(_ id: UUID) {
        stack.removeAll { $0 == id }
    }
}

private struct AiProPaywallHostModifier: ViewModifier {
    @State private var hostID = UUID()

    func body(content: Content) -> some View {
        content
            .overlay {
                AiProPaywallOverlay(hostID: hostID)
            }
            .onAppear { AiProPaywallHostRegistry.shared.register(hostID) }
            .onDisappear { AiProPaywallHostRegistry.shared.unregister(hostID) }
    }
}

private struct AiProPaywallOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme

    let hostID: UUID

    @State private var dragOffset: CGFloat = 0
    /// 弹层打开时是否尚未解锁：仅这种情况下，解锁成功后自动关闭。
    @State private var openedLocked = false

    /// 弹层自行解析主题 Token，因此宿主挂在环境注入的内外层都能得到正确配色
    /// （播放器内强制深色 Token 时，付费墙仍跟随应用主题，与 Flutter 根导航器弹层一致）。
    private var tokens: FilmlyThemeTokens {
        switch appState.themePreference {
        case .dark: return .cinemaDark
        case .light: return .editorialLight
        case .system: return FilmlyThemeTokens.forScheme(colorScheme)
        }
    }

    /// 对应 Flutter `PlatformCapabilities.isMobile`：iPhone 及 iPad 窄屏为移动分支。
    private var isMobile: Bool {
        #if os(macOS)
        return false
        #else
        return !appState.usesSidebarLayout
        #endif
    }

    private var isVisible: Bool {
        appState.showAiProPaywall && AiProPaywallHostRegistry.shared.top == hostID
    }

    var body: some View {
        let visible = isVisible
        let t = tokens
        GeometryReader { geo in
            let useDialog = !isMobile && geo.size.width >= 640
            ZStack(alignment: useDialog ? .center : .bottom) {
                if visible {
                    Color.black.opacity(t.isDark ? 0.62 : 0.38)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .transition(.opacity)
                        .accessibilityLabel("关闭付费墙")
                        .accessibilityAddTraits(.isButton)
                        .zIndex(0)

                    if useDialog {
                        dialog
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            .zIndex(1)
                    } else {
                        sheet
                            .transition(.move(edge: .bottom))
                            .zIndex(1)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: useDialog ? .center : .bottom)
        }
        .environment(\.filmlyTokens, t)
        .allowsHitTesting(visible)
        .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28), value: visible)
        .onChange(of: visible, initial: true) { _, nowVisible in
            guard nowVisible else { return }
            dragOffset = 0
            let store = appState.entitlementStore
            openedLocked = !store.isEntitled
            if !store.storeAvailable {
                // 启动时未能连上 App Store（离线等）：打开付费墙时再刷新一次商品报价。
                Task { await store.refreshProduct() }
            }
        }
        .onChange(of: appState.entitlementStore.isEntitled) { _, unlocked in
            // 一旦购买或恢复成功解锁，自动关闭弹层并执行调用方的后续动作。
            if unlocked && openedLocked && isVisible {
                close()
            }
        }
        #if os(macOS)
        .onExitCommand {
            if isVisible { close() }
        }
        #endif
    }

    // MARK: 居中对话框

    private var dialog: some View {
        ViewThatFits(in: .vertical) {
            card(isSheet: false)
            ScrollView {
                card(isSheet: false)
                    .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: 460)
        .padding(.horizontal, 24)
        .padding(.vertical, 28)
    }

    // MARK: 底部弹层

    private var sheet: some View {
        ViewThatFits(in: .vertical) {
            card(isSheet: true)
            ScrollView {
                card(isSheet: true)
            }
        }
        .frame(maxWidth: .infinity)
        .offset(y: max(0, dragOffset))
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    if value.translation.height > 120 || value.predictedEndTranslation.height > 320 {
                        close()
                    } else {
                        withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22)) {
                            dragOffset = 0
                        }
                    }
                }
        )
    }

    private func card(isSheet: Bool) -> some View {
        AiProPaywallCard(isSheet: isSheet, showCloseButton: true, onClose: { close() })
            .accessibilityAddTraits(.isModal)
    }

    private func close() {
        guard appState.showAiProPaywall else { return }
        appState.showAiProPaywall = false
        appState.shellPaywallDidDismiss()
    }
}
