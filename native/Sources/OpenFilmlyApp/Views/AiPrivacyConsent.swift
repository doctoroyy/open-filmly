import Foundation
import OpenFilmlyCore
import SwiftUI

/// AI 第三方服务传输知情同意管理（App Store 5.1.2(i) 合规）：
/// 当用户使用自带的云端 AI 服务（非本地 Ollama）进行 Agent 对话、语义检索或播放器伴看时，
/// 在首次向第三方大模型服务商发送请求前，必须明确披露数据去向并获得用户同意。
@MainActor
enum AiPrivacyConsent {
    private static let storageKey = "filmly.ai_third_party_consent.v1"

    /// 当前配置是否即将向第三方云端 LLM 发送数据且尚未获得用户同意。
    static func needsCloudConsent(appState: AppState) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return false
        }
        #endif
        guard appState.entitlementStore.isEntitled else { return false }
        let llm = appState.config.effectiveLlmSettings
        let activeId = llm.activeProviderId
        guard llm.isProviderConfigured(activeId) else { return false }
        // 本地 Ollama / llama.cpp 服务不上传数据到第三方，免弹窗。
        if LlmProviderPresets.isLocalProvider(activeId) {
            return false
        }
        return !UserDefaults.standard.bool(forKey: storageKey)
    }

    static func markConsented() {
        UserDefaults.standard.set(true, forKey: storageKey)
    }

    #if DEBUG
    static func resetConsentForDebug() {
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
    #endif

    static func activeProviderDisplayName(appState: AppState) -> String {
        let activeId = appState.config.effectiveLlmSettings.activeProviderId
        return LlmProviderPresets.byIdOrCustom(activeId).displayName
    }
}

/// 首次使用第三方 AI 服务的知情同意弹窗（支持亮/暗双主题）。
struct AiPrivacyConsentModal: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.openURL) private var openURL

    let providerName: String
    let onDecline: () -> Void
    let onAccept: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        ZStack {
            Color.black.opacity(0.56)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDecline)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    FilmlyIcon("hand.raised.fill", size: 18)
                        .foregroundStyle(t.accent)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.accentSoft))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("第三方 AI 服务数据说明")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(t.textPrimary)
                        Text("当前将使用您自行配置的「\(providerName)」")
                            .font(.system(size: 12))
                            .foregroundStyle(t.textMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 8) {
                    bullet("传输内容：仅包含您的提问文本，以及回答所需的片名、简介或当前进度前的字幕摘录。")
                    bullet("直连机制：请求直接使用您填写的 API Key 发往「\(providerName)」，Open Filmly 不设中转服务器，也不保存聊天与观影隐私。")
                    bullet("拒绝影响：如不同意，您仍可正常使用完整本地、SMB/WebDAV/Emby 播放与库管理功能，或在 AI 设置中切换本地 Ollama 模型。")
                }
                .padding(.top, 14)

                Button {
                    if let url = URL(string: "https://filmly.doctoroyy.net/privacy") {
                        openURL(url)
                    }
                } label: {
                    Text("查看完整《隐私政策》")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(t.accent)
                        .padding(.top, 12)
                }
                .buttonStyle(.plain)

                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    FilmlyButton("暂不开启", variant: .ghost, height: 38, horizontalPadding: 16, action: onDecline)
                        .accessibilityIdentifier("ai_consent_decline_button")
                    FilmlyButton("同意并继续", variant: .primary, height: 38, horizontalPadding: 18) {
                        AiPrivacyConsent.markConsented()
                        onAccept()
                    }
                    .accessibilityIdentifier("ai_consent_accept_button")
                }
                .padding(.top, 18)
            }
            .padding(22)
            .frame(maxWidth: 460)
            .background(shape.fill(t.surface1))
            .overlay(shape.strokeBorder(t.borderStrong, lineWidth: FilmlyThemeTokens.borderWidth))
            .shadow(color: t.floatingShadowColor, radius: 22, x: 0, y: 10)
            .padding(.horizontal, 24)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ai_privacy_consent_dialog")
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(t.accent)
                .frame(width: 5, height: 5)
                .padding(.top, 7)
            Text(text)
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
