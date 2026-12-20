import Foundation
import OpenFilmlyCore
import SwiftUI

/// 首次使用第三方 AI 服务的知情同意弹窗（支持亮/暗双主题）。
struct AiPrivacyConsentModal: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.openURL) private var openURL

    let access: LlmContentAccess
    private var providerName: String { access.recipient }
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
                    bullet("根据所用功能，可能发送问题、必要的对话上下文、媒体文件名、片库资料或当前进度前的字幕摘录，用于回答、生成会话标题或补全片库信息。")
                    bullet("请求由本机直接发往「\(providerName)」。会话和观看记录保存在设备上。")
                    bullet("不同意也可继续播放和管理片库，或在 AI 设置中切换至本机模型。")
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
                        access.accept()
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
