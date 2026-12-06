import OpenFilmlyCore
import SwiftUI

// MARK: - 播放器内防剧透 AI 伴看面板（1:1 移植 Flutter `CompanionSheet`）
//
// 接入 Pro 权益门控：未解锁时引导打开付费墙；已解锁后区分模型配置状态、加载态与
// 网络 / 鉴权异常，并提供直达 AI 设置的修复入口。

public struct CompanionSheetView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let assetId: String
    public let positionMs: Int
    public let title: String
    private let onJumpTo: ((Int) -> Void)?
    private let onOpenAiSettings: () -> Void

    @State private var question = ""
    @State private var response: PlayerCompanionAnswer?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var errorKind: LlmErrorKind?
    @State private var lastQuestion = ""
    @State private var pendingConsentQuestion: String?
    @FocusState private var inputFocused: Bool

    private static let starters = ["他是谁？", "前面发生了什么？", "这里为什么这样说？"]

    public init(
        assetId: String,
        positionMs: Int,
        title: String,
        onJumpTo: ((Int) -> Void)? = nil,
        onOpenAiSettings: @escaping () -> Void = {}
    ) {
        self.assetId = assetId
        self.positionMs = positionMs
        self.title = title
        self.onJumpTo = onJumpTo
        self.onOpenAiSettings = onOpenAiSettings
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    Capsule()
                        .fill(t.surface3)
                        .frame(width: 36, height: 4)
                    Spacer(minLength: 0)
                }
                .padding(.bottom, 12)

                Text("AI Companion · \(title)")
                    .filmlyText(size: 16, weight: .bold)
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                Text("仅基于当前播放进度之前的内容回答，严防剧透 · \(PlayerFormatting.formatLongClock(milliseconds: positionMs))")
                    .filmlyText(size: 12)
                    .foregroundStyle(t.textMuted)
                    .padding(.top, 4)
                    .padding(.bottom, 14)

                if !appState.entitlementStore.isEntitled {
                    proGateCard
                } else {
                    unlockedContent
                }
            }
            .padding(EdgeInsets(top: 12, leading: 18, bottom: 18, trailing: 18))
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { inputFocused = true }
        .overlay {
            if let pendingQuestion = pendingConsentQuestion {
                AiPrivacyConsentModal(
                    providerName: AiPrivacyConsent.activeProviderDisplayName(appState: appState),
                    onDecline: { pendingConsentQuestion = nil },
                    onAccept: {
                        pendingConsentQuestion = nil
                        ask(pendingQuestion)
                    }
                )
            }
        }
    }

    // MARK: 已解锁内容

    @ViewBuilder
    private var unlockedContent: some View {
        if appState.configAiAccess == .notConfigured {
            notConfiguredBanner
        }
        PlayerWrapLayout(spacing: 8, runSpacing: 8) {
            ForEach(Self.starters, id: \.self) { starter in
                FilmlyChip(starter) {
                    guard !loading else { return }
                    ask(starter)
                }
                .opacity(loading ? 0.5 : 1)
            }
        }
        .padding(.bottom, 12)

        HStack(spacing: 0) {
            TextField(
                "",
                text: $question,
                prompt: Text("他是谁？前面发生了什么？")
                    .font(.system(size: 13.5))
                    .kerning(FilmlyTypography.inputKerning)
                    .foregroundStyle(t.textMuted)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14.5))
            .kerning(FilmlyTypography.inputKerning)
            .foregroundStyle(t.textPrimary)
            .tint(t.accent)
            .focused($inputFocused)
            .submitLabel(.send)
            .onSubmit { ask(nil) }
            .frame(minHeight: 48)
            .accessibilityIdentifier("companion_question_input")

            Button {
                ask(nil)
            } label: {
                Group {
                    if loading {
                        FilmlyLoadingIndicator(radius: 8)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(t.accent)
                    }
                }
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            .accessibilityIdentifier("companion_send_button")
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .filmlyInsetDecoration(radius: 14)

        if loading {
            HStack(spacing: 8) {
                FilmlyLoadingIndicator(radius: 7)
                Text("正在结合已看过的情节与字幕思考…")
                    .filmlyText(size: 12.5)
                    .foregroundStyle(t.textMuted)
            }
            .padding(.top, 12)
            .accessibilityIdentifier("companion_loading_indicator")
        }

        if errorMessage != nil {
            errorBanner.padding(.top, 12)
        }

        if let response {
            AgentMarkdownView(data: response.text, selectable: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .filmlyInsetDecoration(radius: 14)
                .padding(.top, 14)

            if !response.citations.isEmpty {
                Text("可回看依据")
                    .filmlyText(size: 11.5, weight: .bold)
                    .foregroundStyle(t.textMuted)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                ForEach(response.citations) { citation in
                    Button {
                        onJumpTo?(citation.startMs)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "play.circle")
                                .font(.system(size: 21))
                                .foregroundStyle(t.accent)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(citation.text)
                                    .filmlyText(size: 13, lineHeight: 1.5, kerning: 0.5)
                                    .foregroundStyle(t.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(PlayerFormatting.formatLongClock(milliseconds: citation.startMs))
                                    .filmlyText(size: 11.5)
                                    .monospacedDigit()
                                    .foregroundStyle(t.textMuted)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(onJumpTo == nil)
                }
            }
        }
    }

    // MARK: 未解锁门控

    private var proGateCard: some View {
        FilmlyCard(radius: 16, padding: 16, glowAccent: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(t.accent)
                    Text("解锁 Filmly AI Pro 伴看")
                        .filmlyText(size: 15, weight: .bold)
                        .foregroundStyle(t.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("一次性买断即可在播放中随时提问剧情脉络与人物关系，严格屏蔽未观看片段，不剧透。")
                    .filmlyText(size: 13, lineHeight: 1.45)
                    .foregroundStyle(t.textSecondary)
                    .padding(.top, 8)
                FilmlyButton("解锁 AI Pro", variant: .accent, fullWidth: true) {
                    appState.presentAiProPaywall()
                }
                .accessibilityIdentifier("companion_unlock_pro_button")
                .padding(.top, 14)
            }
        }
        .accessibilityIdentifier("companion_pro_gate")
    }

    // MARK: 提示条

    private var notConfiguredBanner: some View {
        HStack(spacing: 8) {
            Text("尚未配置模型服务，当前使用本地字幕摘录回答")
                .filmlyText(size: 12)
                .foregroundStyle(t.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            inlineLink("去配置", identifier: "companion_open_ai_settings", action: onOpenAiSettings)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .filmlyInsetDecoration(radius: 11)
        .padding(.bottom, 12)
        .accessibilityIdentifier("companion_not_configured_banner")
    }

    private var errorBanner: some View {
        let needsSettings = errorKind == .auth || errorKind == .notConfigured
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 14))
                .foregroundStyle(t.danger)
            Text(errorMessage ?? "")
                .filmlyText(size: 12.5, lineHeight: 1.35)
                .foregroundStyle(t.danger)
                .frame(maxWidth: .infinity, alignment: .leading)
            if needsSettings {
                inlineLink("前往设置", identifier: "companion_error_settings_button", action: onOpenAiSettings)
            } else if !lastQuestion.isEmpty {
                inlineLink("重试", identifier: "companion_error_retry_button") {
                    ask(lastQuestion)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.dangerSoft))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(t.danger.opacity(0.35), lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .accessibilityIdentifier("companion_error_card")
    }

    private func inlineLink(_ text: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .filmlyText(size: 12, weight: .semibold, kerning: 0.1)
                .foregroundStyle(t.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    // MARK: 提问

    private func ask(_ override: String?) {
        let text = (override ?? question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !loading else { return }
        if AiPrivacyConsent.needsCloudConsent(appState: appState) {
            pendingConsentQuestion = text
            return
        }
        if let override { question = override }
        lastQuestion = text
        loading = true
        errorMessage = nil
        errorKind = nil

        Task {
            defer { loading = false }
            do {
                response = try await appState.playerCompanionAnswer(
                    assetId: assetId,
                    question: text,
                    positionMs: positionMs
                )
            } catch let error as LlmException {
                errorMessage = error.message
                errorKind = error.kind
            } catch let error as URLError where error.code == .timedOut {
                errorMessage = "连接模型服务超时，请检查网络或代理设置后重试。"
                errorKind = .timeout
            } catch is URLError {
                errorMessage = "网络不可达，无法连接到模型服务，请检查网络后重试。"
                errorKind = .network
            } catch {
                let mapped = LlmHttpSupport.mapTransportError(error)
                if mapped.kind != .unknown {
                    errorMessage = mapped.message
                    errorKind = mapped.kind
                    return
                }
                let safe = LlmHttpSupport.sanitizeErrorText(error.localizedDescription)
                let lower = safe.lowercased()
                let missingKey = lower.contains("api key") || lower.contains("not configured") || lower.contains("未配置")
                errorKind = missingKey ? .notConfigured : .unknown
                errorMessage = missingKey
                    ? "尚未配置可用的 AI 服务 Key，请前往 AI 设置完成配置。"
                    : (safe.isEmpty ? "伴看回答生成失败，请稍后重试。" : "生成失败：\(safe)")
            }
        }
    }
}

// MARK: - 播放器里的底部弹层宿主（Flutter `showModalBottomSheet(isScrollControlled: true)`）

/// 伴看面板的底部弹层：半透明遮罩 + 顶部 22pt 圆角面板（最大宽 640），点遮罩或下拉把手关闭。
/// 面板跟随应用主题（而不是播放器的强制深色），与 Flutter 由根导航器弹出的行为一致。
struct PlayerCompanionOverlay: View {
    let model: PlayerSessionModel
    let request: PlayerCompanionRequest

    @Environment(\.colorScheme) private var systemScheme
    @State private var dragOffset: CGFloat = 0
    @State private var appeared = false

    private var tokens: FilmlyThemeTokens {
        switch model.appState.themePreference {
        case .dark: return .cinemaDark
        case .light: return .editorialLight
        case .system: return FilmlyThemeTokens.forScheme(systemScheme)
        }
    }

    var body: some View {
        let t = tokens
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.54)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { model.dismissCompanion() }

                CompanionSheetView(
                    assetId: request.assetId,
                    positionMs: request.positionMs,
                    title: request.title,
                    onJumpTo: { model.jumpFromCompanion(toMs: $0) },
                    onOpenAiSettings: { model.openAiSettingsFromCompanion() }
                )
                .environment(\.filmlyTokens, t)
                .environment(\.colorScheme, t.isDark ? .dark : .light)
                .frame(maxWidth: 640)
                .frame(maxHeight: max(240, geo.size.height - 24))
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                        .fill(t.surface1)
                        .ignoresSafeArea(edges: .bottom)
                )
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                        .allowsHitTesting(false)
                }
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
                .overlay(alignment: .top) {
                    // 顶部把手区域：下拉关闭。
                    Color.clear
                        .frame(height: 28)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 4)
                                .onChanged { dragOffset = max(0, $0.translation.height) }
                                .onEnded { value in
                                    if value.translation.height > 80 {
                                        model.dismissCompanion()
                                    } else {
                                        withAnimation(.easeOut(duration: 0.18)) { dragOffset = 0 }
                                    }
                                }
                        )
                }
                .offset(y: appeared ? dragOffset : geo.size.height)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onAppear {
            withAnimation(.playerEaseOutCubic(0.25)) { appeared = true }
        }
    }
}
