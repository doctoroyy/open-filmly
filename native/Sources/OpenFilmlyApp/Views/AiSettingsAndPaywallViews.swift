import OpenFilmlyCore
import SwiftUI

// MARK: - 多 Provider AI 服务配置页（对应 Flutter `AiProviderSettingsPage`，路由 `/config/ai`）

/// 支持切换全部 11 个预设服务商（Gemini、OpenAI、Anthropic、DeepSeek、OpenRouter、
/// 通义千问、Moonshot、智谱、硅基流动、Ollama 本地与自定义 OpenAI 兼容），
/// 提供凭证表单、快捷模型选择、「测试连接」与「保存并设为当前模型」。
public struct AiProviderSettingsView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    /// 可选初始选中的服务商 ID；未传时默认聚焦当前激活服务商。
    private let initialProviderId: String?

    @State private var apiKeyText = ""
    @State private var baseUrlText = ""
    @State private var modelText = ""

    /// 每个服务商未落盘的表单草稿，切换服务商时保留当前已编辑内容。
    @State private var drafts: [String: LlmProviderConfig] = [:]

    @State private var initialized = false
    @State private var obscureApiKey = true
    @State private var saving = false
    @State private var selectedProviderId = LlmProviderPresets.gemini.id

    @State private var testPhase: ConnectionTestPhase = .idle
    @State private var testMessage = ""
    @State private var testLatencyMs: Int?
    @State private var testRequestSeq = 0

    @State private var embeddedModelReady = EmbeddedModelManager.isDownloaded(.qwen35_0_8b)
    @State private var embeddedDownloading = false
    @State private var embeddedDownloadProgress: EmbeddedModelDownloadProgress?
    @State private var embeddedDownloadError: String?
    @State private var embeddedDownloadTask: Task<Void, Never>?

    @FocusState private var focusedField: FormField?

    private enum ConnectionTestPhase { case idle, testing, success, failure }

    fileprivate enum FormField: Hashable { case apiKey, baseUrl, model }

    public init(initialProviderId: String? = nil) {
        self.initialProviderId = initialProviderId
    }

    // MARK: 平台 / 布局分支

    /// 对应 Flutter `PlatformCapabilities.isMobile`：iPhone 及 iPad 窄屏走移动分支，macOS 与 iPad 宽屏走桌面分支。
    private var isMobile: Bool {
        #if os(macOS)
        return false
        #else
        return !appState.usesSidebarLayout
        #endif
    }

    private var hPad: CGFloat { isMobile ? 16 : 28 }

    private var selectedPreset: LlmProviderPreset {
        LlmProviderPresets.byIdOrCustom(selectedProviderId)
    }

    private var persistedLlm: LlmSettings {
        appState.config.effectiveLlmSettings
    }

    public var body: some View {
        ZStack {
            t.canvas.ignoresSafeArea()
            if initialized {
                GeometryReader { geo in
                    if geo.size.width >= 760 {
                        wideBody
                    } else {
                        narrowBody
                    }
                }
            } else {
                AiSetLoadingIndicator()
            }
        }
        .onChange(of: appState.isReady, initial: true) { _, ready in
            if ready { initFromConfig() }
        }
        .onDisappear {
            // 离开页面后丢弃仍在途的连接测试结果
            testRequestSeq += 1
            embeddedDownloadTask?.cancel()
        }
    }

    // MARK: - 宽屏：左侧服务商列表 + 右侧表单

    private var wideBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Spacer().frame(height: 20)
            HStack(alignment: .top, spacing: 20) {
                wideProviderList
                    .frame(width: 268)
                ScrollView {
                    formPanel
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(EdgeInsets(top: 24, leading: hPad, bottom: 24, trailing: hPad))
        .frame(maxWidth: 980)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 窄屏：上下流式布局，兼顾横竖屏及键盘弹出避让

    private var narrowBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer().frame(height: 18)
                narrowProviderSelector
                Spacer().frame(height: 16)
                formPanel
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(EdgeInsets(top: isMobile ? 12 : 20, leading: hPad, bottom: 28, trailing: hPad))
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var header: some View {
        AiSetPageHeader(
            title: "AI 服务",
            subtitle: "配置模型服务商凭证、端点与默认模型，支持即测即用。",
            isMobile: isMobile,
            onBack: goBack
        )
    }

    /// 对应 Flutter `context.canPop() ? context.pop() : context.go('/config')`。
    private func goBack() {
        focusedField = nil
        if appState.shellCanPop {
            appState.shellGoBack()
        } else {
            appState.shellGo(.settings)
        }
    }

    // MARK: - 服务商列表（宽屏）

    private var wideProviderList: some View {
        AiSetCard(radius: 18, padding: EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)) {
            ViewThatFits(in: .vertical) {
                wideProviderRows
                ScrollView {
                    wideProviderRows
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_provider_list")
    }

    private var wideProviderRows: some View {
        let llm = persistedLlm
        return VStack(spacing: 2) {
            ForEach(LlmProviderPresets.all) { preset in
                let isConfigured = llm.isProviderConfigured(preset.id)
                AiSetWideProviderRow(
                    preset: preset,
                    protocolLabel: protocolLabel(preset.kind),
                    selected: preset.id == selectedProviderId,
                    isActive: llm.activeProviderId == preset.id && isConfigured,
                    isConfigured: isConfigured
                ) {
                    selectProvider(preset.id)
                }
            }
        }
    }

    // MARK: - 服务商选择（窄屏）

    private var narrowProviderSelector: some View {
        let llm = persistedLlm
        return VStack(alignment: .leading, spacing: 0) {
            AiSetSectionHeader(title: "选择模型服务商")
            AiSetCard(radius: 18, padding: EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)) {
                AiSetFlowLayout(spacing: 8, runSpacing: 8) {
                    ForEach(LlmProviderPresets.all) { preset in
                        let isConfigured = llm.isProviderConfigured(preset.id)
                        AiSetNarrowProviderChip(
                            preset: preset,
                            selected: preset.id == selectedProviderId,
                            isActive: llm.activeProviderId == preset.id && isConfigured,
                            isConfigured: isConfigured
                        ) {
                            selectProvider(preset.id)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ai_provider_list")
        }
    }

    // MARK: - 表单面板

    private var formPanel: some View {
        let preset = selectedPreset
        let llm = persistedLlm
        let isSaved = llm.providers[preset.id] != nil
        let isConfigured = llm.isProviderConfigured(preset.id)
        let isActive = llm.activeProviderId == preset.id && isConfigured
        let currentModelText = modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isTesting = testPhase == .testing

        return AiSetCard(radius: 18, padding: EdgeInsets(top: 18, leading: 18, bottom: 18, trailing: 18)) {
            VStack(alignment: .leading, spacing: 0) {
                // 标题行：服务商名称 + 状态徽标 + 清除配置
                HStack(alignment: .center, spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            AiSetLine(preset.displayName, 18, .bold, color: t.textPrimary, tracking: -0.3)
                            if isActive {
                                AiSetStatusPill(text: "当前激活", active: true)
                                    .fixedSize()
                            } else if isConfigured {
                                AiSetStatusPill(text: "已配置", active: false)
                                    .fixedSize()
                            }
                        }
                        AiSetParagraph(protocolSubtitle(preset), 12, color: t.textMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isSaved {
                        AiSetButton(
                            label: "清除配置",
                            variant: .ghost,
                            height: 30,
                            horizontalPadding: 10,
                            action: saving ? nil : { Task { await clearProvider() } }
                        )
                        .fixedSize()
                        .accessibilityIdentifier("ai_provider_clear_button")
                    }
                }

                Spacer().frame(height: 18)

                if preset.id == LlmProviderPresets.llamacpp.id {
                    embeddedModelCard
                        .padding(.bottom, 14)
                } else if !preset.requiresApiKey {
                    HStack(alignment: .center, spacing: 8) {
                        AiSetIcon(systemName: "server.rack", pointSize: 11, box: 16, weight: .regular, color: t.textSecondary)
                        AiSetParagraph("本地服务无需 API Key，确保本机或局域网服务已启动即可直接测试连接与保存。", 12.5, color: t.textSecondary, height: 1.4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(t.surface2))
                    .padding(.bottom, 14)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("ai_provider_no_key_notice")
                }

                // API Key
                formFieldLabel(preset.requiresApiKey ? "API Key" : "API Key（可选）")
                Spacer().frame(height: 8)
                AiSetInputBox(
                    text: userEditBinding($apiKeyText),
                    hint: preset.requiresApiKey ? "输入服务商提供的 API Key" : "本地服务通常留空即可",
                    obscure: obscureApiKey,
                    identifier: "ai_apikey_field",
                    contentKind: .secret,
                    focus: $focusedField,
                    field: .apiKey
                ) {
                    Button {
                        let wasFocused = focusedField == .apiKey
                        obscureApiKey.toggle()
                        if wasFocused {
                            // 明文 / 密文输入框切换会重建底层控件，下一帧恢复焦点
                            DispatchQueue.main.async { focusedField = .apiKey }
                        }
                    } label: {
                        AiSetIcon(
                            systemName: obscureApiKey ? "eye.fill" : "eye.slash.fill",
                            pointSize: 12.5,
                            box: 20,
                            weight: .regular,
                            color: t.textMuted
                        )
                        .frame(width: isMobile ? 48 : 40, height: isMobile ? 48 : 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AiSetPlainTapStyle())
                    .aiSetPointer()
                    .help(obscureApiKey ? "显示明文" : "隐藏密钥")
                    .accessibilityLabel(obscureApiKey ? "显示明文" : "隐藏密钥")
                    .accessibilityIdentifier("ai_provider_toggle_obscure")
                }
                Spacer().frame(height: 14)

                // Base URL
                HStack(spacing: 0) {
                    formFieldLabel("Base URL")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !preset.defaultBaseUrl.isEmpty,
                       baseUrlText.trimmingCharacters(in: .whitespacesAndNewlines) != preset.defaultBaseUrl {
                        Button {
                            baseUrlText = preset.defaultBaseUrl
                            commitCurrentDraft()
                            resetTestFeedback()
                        } label: {
                            AiSetLine("恢复默认地址", 12, .medium, color: t.accent)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AiSetPlainTapStyle())
                        .aiSetPointer()
                        .accessibilityIdentifier("ai_provider_reset_base_url")
                    }
                }
                Spacer().frame(height: 8)
                AiSetInputBox(
                    text: userEditBinding($baseUrlText),
                    hint: preset.defaultBaseUrl.isEmpty ? "例如：https://api.example.com/v1" : preset.defaultBaseUrl,
                    identifier: "ai_baseurl_field",
                    contentKind: .url,
                    focus: $focusedField,
                    field: .baseUrl
                ) { EmptyView() }
                Spacer().frame(height: 14)

                // 模型名称 + 快捷模型
                formFieldLabel("模型名称")
                if !preset.suggestedModels.isEmpty {
                    Spacer().frame(height: 8)
                    AiSetFlowLayout(spacing: 8, runSpacing: 8) {
                        ForEach(preset.suggestedModels, id: \.self) { suggested in
                            AiSetModelQuickChip(label: suggested, selected: currentModelText == suggested) {
                                modelText = suggested
                                commitCurrentDraft()
                                resetTestFeedback()
                            }
                            .accessibilityIdentifier("ai_provider_model_chip_\(suggested)")
                        }
                    }
                }
                Spacer().frame(height: 8)
                AiSetInputBox(
                    text: userEditBinding($modelText),
                    hint: preset.defaultModel.isEmpty ? "输入模型标识，例如 gpt-4o-mini" : preset.defaultModel,
                    identifier: "ai_model_field",
                    contentKind: .plain,
                    focus: $focusedField,
                    field: .model
                ) { EmptyView() }

                if testPhase != .idle {
                    Spacer().frame(height: 14)
                    testStatusBanner
                }

                Spacer().frame(height: 18)

                AiSetFlowLayout(spacing: 10, runSpacing: 10, alignment: .trailing) {
                    AiSetButton(
                        label: isTesting ? "测试中…" : "测试连接",
                        variant: .secondary,
                        icon: isTesting ? nil : "wifi",
                        iconPointSize: 12.5,
                        loading: isTesting,
                        horizontalPadding: isMobile ? 14 : 18,
                        action: (isTesting || saving) ? nil : { testConnection() }
                    )
                    .accessibilityIdentifier("ai_test_button")

                    AiSetButton(
                        label: saving ? "保存中…" : (isMobile ? "保存并启用" : "保存并设为当前模型"),
                        variant: .primary,
                        icon: saving ? nil : "checkmark",
                        iconPointSize: 12.5,
                        loading: saving,
                        horizontalPadding: isMobile ? 14 : 18,
                        action: saving ? nil : { Task { await saveAndActivate() } }
                    )
                    .accessibilityIdentifier("ai_save_button")
                }

                Spacer().frame(height: 12)

                AiSetParagraph("API Key 仅保存在本地应用配置中，请求直连所选服务商，不经过任何第三方中转服务器。", 11.5, color: t.textMuted, height: 1.45)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .animation(.easeInOut(duration: 0.16), value: testPhase)
    }

    private func formFieldLabel(_ text: String) -> some View {
        AiSetLine(text, 13, .medium, color: t.textSecondary)
    }

    /// 内置端侧模型（Qwen3.5-0.8B Q4_K_M）一键下载与离线状态管理卡片。
    private var embeddedModelCard: some View {
        let spec = EmbeddedModelSpec.qwen35_0_8b
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                AiSetIcon(systemName: "cpu", pointSize: 13, box: 18, weight: .medium, color: t.accent)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        AiSetLine("内置端侧模型（设备离线运行）", 13.5, .semibold, color: t.textPrimary)
                        AiSetStatusPill(
                            text: embeddedModelReady ? "已就绪" : (embeddedDownloading ? "下载中" : "未下载"),
                            active: embeddedModelReady,
                            muted: !embeddedModelReady && !embeddedDownloading
                        )
                        .fixedSize()
                    }
                    AiSetParagraph("\(spec.displayName) · 无需外部服务与 API Key，下完永久离线可用。", 11.5, color: t.textMuted, height: 1.35)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if embeddedDownloading, let progress = embeddedDownloadProgress {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress.fraction)
                        .tint(t.accent)
                    let doneMB = Double(progress.downloadedBytes) / 1_048_576.0
                    let totalMB = Double(progress.totalBytes) / 1_048_576.0
                    let speedMB = progress.bytesPerSecond / 1_048_576.0
                    let speedText = speedMB >= 0.05 ? String(format: " · %.1f MB/s", speedMB) : ""
                    AiSetLine(String(format: "正在下载：%.1f MB / %.1f MB (%.0f%%)%@", doneMB, totalMB, progress.fraction * 100, speedText), 11.5, color: t.textSecondary)
                }
            }

            if let err = embeddedDownloadError, !err.isEmpty {
                AiSetParagraph(err, 11.5, color: t.danger, height: 1.35)
            }

            HStack(spacing: 8) {
                if embeddedDownloading {
                    AiSetButton(label: "取消下载", variant: .secondary, height: 32, horizontalPadding: 12) {
                        embeddedDownloadTask?.cancel()
                        embeddedDownloading = false
                    }
                } else if embeddedModelReady {
                    AiSetButton(label: "删除模型释放空间", variant: .ghost, height: 32, horizontalPadding: 10) {
                        try? EmbeddedModelManager.delete(spec)
                        embeddedModelReady = EmbeddedModelManager.isDownloaded(spec)
                        Task { await EmbeddedLlamaRuntime.shared.unload() }
                        appState.showToast("已删除内置端侧模型")
                    }
                } else {
                    AiSetButton(label: "一键下载内置模型", variant: .primary, icon: "arrow.down.circle", iconPointSize: 12.5, height: 34, horizontalPadding: 14) {
                        startEmbeddedModelDownload()
                    }
                    .accessibilityIdentifier("ai_embedded_download_button")
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(t.surface2))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(embeddedModelReady ? t.accent.opacity(0.35) : t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .accessibilityIdentifier("ai_embedded_model_card")
    }

    private func startEmbeddedModelDownload() {
        guard !embeddedDownloading else { return }
        embeddedDownloading = true
        embeddedDownloadError = nil
        embeddedDownloadProgress = EmbeddedModelDownloadProgress(downloadedBytes: 0, totalBytes: EmbeddedModelSpec.qwen35_0_8b.estimatedBytes)
        embeddedDownloadTask = Task {
            do {
                _ = try await EmbeddedModelManager.download(.qwen35_0_8b) { progress in
                    Task { @MainActor in
                        embeddedDownloadProgress = progress
                    }
                }
                await MainActor.run {
                    embeddedDownloading = false
                    embeddedModelReady = EmbeddedModelManager.isDownloaded(.qwen35_0_8b)
                    appState.showToast("内置端侧模型已就绪，可离线使用 AI 助手")
                }
            } catch is CancellationError {
                await MainActor.run {
                    embeddedDownloading = false
                    embeddedDownloadProgress = nil
                }
            } catch {
                await MainActor.run {
                    embeddedDownloading = false
                    embeddedDownloadError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - 连接测试状态条

    private var testStatusBanner: some View {
        let style: (bg: Color, border: Color, fg: Color, icon: String?)
        switch testPhase {
        case .success:
            style = (t.successSoft, t.success.opacity(0.35), t.success, "checkmark.circle")
        case .failure:
            style = (t.dangerSoft, t.danger.opacity(0.35), t.danger, "exclamationmark.circle")
        case .testing, .idle:
            style = (t.surface2, t.borderSubtle, t.textSecondary, nil)
        }

        let message: String
        if let latency = testLatencyMs, testPhase == .success {
            message = "连接成功 · \(latency) ms"
        } else {
            message = testMessage
        }

        return HStack(alignment: .center, spacing: 0) {
            if testPhase == .testing {
                AiSetLoadingIndicator(radius: 7)
            } else if let icon = style.icon {
                AiSetIcon(systemName: icon, pointSize: 13, box: 16, weight: .medium, color: style.fg)
            }
            Spacer().frame(width: 8)
            AiSetParagraph(message, 12.5, .medium, color: style.fg, height: 1.35)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12 + FilmlyThemeTokens.borderWidth)
        .padding(.vertical, 10 + FilmlyThemeTokens.borderWidth)
        .background(RoundedRectangle(cornerRadius: 11).fill(style.bg))
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(style.border, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai_provider_test_status")
    }

    // MARK: - 状态与草稿

    private func initFromConfig() {
        guard !initialized else { return }
        let effective = appState.config.effectiveLlmSettings
        let initialId = initialProviderId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetId = initialId.isEmpty
            ? effective.activeProviderId.trimmingCharacters(in: .whitespacesAndNewlines)
            : initialId
        selectedProviderId = LlmProviderPresets.findById(targetId)?.id ?? LlmProviderPresets.gemini.id

        for (key, value) in effective.providers {
            drafts[key] = value
        }
        applyDraftToFields(selectedProviderId)
        initialized = true
    }

    private func currentFormCredential() -> LlmProviderConfig {
        LlmProviderConfig(
            apiKey: apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines),
            baseUrl: baseUrlText.trimmingCharacters(in: .whitespacesAndNewlines),
            model: modelText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func commitCurrentDraft() {
        drafts[selectedProviderId] = currentFormCredential()
    }

    private func applyDraftToFields(_ providerId: String) {
        let preset = LlmProviderPresets.byIdOrCustom(providerId)
        let savedOrDraft = drafts[providerId]
        apiKeyText = savedOrDraft?.apiKey ?? ""
        if let draft = savedOrDraft, !draft.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            baseUrlText = draft.baseUrl
        } else {
            baseUrlText = preset.defaultBaseUrl
        }
        if let draft = savedOrDraft, !draft.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            modelText = draft.model
        } else {
            modelText = preset.defaultModel
        }
    }

    private func selectProvider(_ providerId: String) {
        guard selectedProviderId != providerId else { return }
        commitCurrentDraft()
        testRequestSeq += 1
        selectedProviderId = providerId
        obscureApiKey = true
        testPhase = .idle
        testMessage = ""
        testLatencyMs = nil
        applyDraftToFields(providerId)
    }

    private func resetTestFeedback() {
        if testPhase != .idle || !testMessage.isEmpty {
            // 作废仍在途的测试请求，避免旧表单的结果回填到已修改的表单上
            testRequestSeq += 1
            testPhase = .idle
            testMessage = ""
            testLatencyMs = nil
        }
    }

    /// 仅在用户实际编辑输入框时触发草稿提交与测试反馈复位（对应 Flutter `TextField.onChanged`）；
    /// 切换服务商、点击快捷模型等程序化赋值直接写 `@State`，不会经过这里。
    private func userEditBinding(_ source: Binding<String>) -> Binding<String> {
        Binding(
            get: { source.wrappedValue },
            set: { newValue in
                guard source.wrappedValue != newValue else { return }
                source.wrappedValue = newValue
                commitCurrentDraft()
                resetTestFeedback()
            }
        )
    }

    // MARK: - 校验 / 测试 / 保存 / 清除

    private func validateForm(_ preset: LlmProviderPreset, _ cred: LlmProviderConfig) -> String? {
        if preset.id == LlmProviderPresets.llamacpp.id {
            if cred.model.isEmpty {
                return "请先填写或选择一个模型名称"
            }
            return nil
        }
        if preset.requiresApiKey && cred.apiKey.isEmpty {
            return "请先填写 \(preset.displayName) 的 API Key"
        }
        if cred.baseUrl.isEmpty {
            return "请先填写 Base URL"
        }
        let components = URLComponents(string: cred.baseUrl)
        let scheme = components?.scheme?.lowercased() ?? ""
        let host = components?.host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if components == nil || (scheme != "http" && scheme != "https") || host.isEmpty {
            return "Base URL 格式不正确，请使用 http:// 或 https:// 开头的地址"
        }
        if cred.model.isEmpty {
            return "请先填写或选择一个模型名称"
        }
        return nil
    }

    private func showValidationFailure(_ message: String) {
        testRequestSeq += 1
        testPhase = .failure
        testMessage = message
        testLatencyMs = nil
    }

    /// 用当前（未落盘的）表单凭证真实发起一次轻量补全请求，验证凭证与连通性。
    private func testConnection() {
        let preset = selectedPreset
        let draft = currentFormCredential()
        commitCurrentDraft()

        if let validationError = validateForm(preset, draft) {
            showValidationFailure(validationError)
            return
        }

        testRequestSeq += 1
        let requestSeq = testRequestSeq
        testPhase = .testing
        testMessage = "正在连接 \(preset.displayName)…"
        testLatencyMs = nil

        Task {
            do {
                let latency = try await LlmConnectionTester.test(providerId: preset.id, credential: draft)
                guard requestSeq == testRequestSeq else { return }
                testPhase = .success
                testLatencyMs = latency
                testMessage = "连接成功 · \(latency) ms"
            } catch let error as LlmException {
                guard requestSeq == testRequestSeq else { return }
                testPhase = .failure
                testLatencyMs = nil
                testMessage = error.message
            } catch {
                guard requestSeq == testRequestSeq else { return }
                let safe = LlmHttpSupport.sanitizeErrorText(error.localizedDescription, apiKey: draft.apiKey)
                testPhase = .failure
                testLatencyMs = nil
                testMessage = safe.isEmpty ? "连接失败，请检查网络或配置" : "连接失败：\(safe)"
            }
        }
    }

    private func saveAndActivate() async {
        let preset = selectedPreset
        let draft = currentFormCredential()
        commitCurrentDraft()

        if let validationError = validateForm(preset, draft) {
            showValidationFailure(validationError)
            return
        }

        saving = true
        defer { saving = false }
        do {
            try await appState.saveLlmCredentialAndActivate(providerId: preset.id, credential: draft)
            appState.showToast("已保存并切换至 \(preset.displayName)（\(draft.model)）")
        } catch {
            let safe = LlmHttpSupport.sanitizeErrorText(error.localizedDescription, apiKey: draft.apiKey)
            appState.showToast("保存失败：\(safe)")
        }
    }

    private func clearProvider() async {
        let preset = selectedPreset
        saving = true
        defer { saving = false }
        do {
            try await appState.clearLlmProviderCredential(providerId: preset.id)
            testRequestSeq += 1
            drafts.removeValue(forKey: preset.id)
            if selectedProviderId == preset.id {
                applyDraftToFields(preset.id)
                testPhase = .idle
                testMessage = ""
                testLatencyMs = nil
            }
            appState.showToast("已清除 \(preset.displayName) 配置")
        } catch {
            let safe = LlmHttpSupport.sanitizeErrorText(error.localizedDescription)
            appState.showToast("清除失败：\(safe)")
        }
    }

    // MARK: - 协议文案

    private func protocolLabel(_ kind: LlmProviderKind) -> String {
        switch kind {
        case .gemini: return "Gemini API"
        case .openaiCompatible: return "OpenAI 兼容"
        case .anthropic: return "Anthropic API"
        }
    }

    private func protocolSubtitle(_ preset: LlmProviderPreset) -> String {
        switch preset.kind {
        case .gemini: return "Google Gemini REST / SSE 流式协议"
        case .anthropic: return "Anthropic Messages 流式协议"
        case .openaiCompatible:
            return preset.requiresApiKey ? "OpenAI Chat Completions 兼容协议" : "本地 OpenAI 兼容协议（免 Key）"
        }
    }
}

// MARK: - 状态小徽标（对应 Flutter `_statusPill`）

private struct AiSetStatusPill: View {
    @Environment(\.filmlyTokens) private var t

    let text: String
    let active: Bool
    var muted = false

    var body: some View {
        let bg = active ? t.accentSoft : (muted ? t.surface2 : t.successSoft)
        let fg = active ? t.accent : (muted ? t.textMuted : t.success)
        AiSetLine(text, 10.5, .semibold, color: fg)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 6).fill(bg))
    }
}

// MARK: - 宽屏服务商行

private struct AiSetWideProviderRow: View {
    @Environment(\.filmlyTokens) private var t

    let preset: LlmProviderPreset
    let protocolLabel: String
    let selected: Bool
    let isActive: Bool
    let isConfigured: Bool
    let onTap: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 0) {
                Circle()
                    .fill(isActive ? t.accent : (isConfigured ? t.success : t.surface3))
                    .frame(width: 7, height: 7)
                Spacer().frame(width: 10)
                VStack(alignment: .leading, spacing: 1) {
                    AiSetLine(preset.displayName, 13.5, selected ? .bold : .medium, color: selected ? t.accent : t.textPrimary)
                    AiSetLine(protocolLabel, 10.5, color: t.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isActive {
                    AiSetStatusPill(text: "当前", active: true).fixedSize()
                } else if isConfigured {
                    AiSetStatusPill(text: "已配置", active: false).fixedSize()
                } else if !preset.requiresApiKey {
                    AiSetStatusPill(text: "本地", active: false, muted: true).fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(selected ? t.accentSoft : (hovered ? t.surface2.opacity(0.55) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(AiSetPlainTapStyle())
        .onHover { hovered = $0 }
        .aiSetPointer()
        .animation(.easeInOut(duration: 0.14), value: hovered)
        .accessibilityIdentifier("ai_provider_pill_\(preset.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 窄屏服务商胶囊

private struct AiSetNarrowProviderChip: View {
    @Environment(\.filmlyTokens) private var t

    let preset: LlmProviderPreset
    let selected: Bool
    let isActive: Bool
    let isConfigured: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 0) {
                if isActive || isConfigured {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                    Spacer().frame(width: 6)
                }
                AiSetLine(preset.displayName, 12.5, selected ? .bold : .medium, color: selected ? t.onPrimary : t.textPrimary)
                    .fixedSize(horizontal: true, vertical: false)
                if isActive {
                    Spacer().frame(width: 5)
                    AiSetLine("当前", 10.5, .bold, color: selected ? t.onPrimary.opacity(0.85) : t.accent)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 11 + FilmlyThemeTokens.borderWidth)
            .padding(.vertical, 8 + FilmlyThemeTokens.borderWidth)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? t.primary : t.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? t.primary : t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(AiSetPlainTapStyle())
        .aiSetPointer()
        .animation(.easeInOut(duration: 0.16), value: selected)
        .accessibilityIdentifier("ai_provider_pill_\(preset.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var dotColor: Color {
        if selected {
            return isActive ? t.onPrimary : t.success
        }
        return isActive ? t.accent : t.success
    }
}

// MARK: - 快捷模型胶囊（对应 Flutter `_ModelQuickChip`）

private struct AiSetModelQuickChip: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            AiSetLine(label, 12, selected ? .semibold : .medium, color: selected ? t.accent : t.textSecondary)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 11 + FilmlyThemeTokens.borderWidth)
                .padding(.vertical, 6 + FilmlyThemeTokens.borderWidth)
                .background(Capsule().fill(selected ? t.accentSoft : t.surface2))
                .overlay(
                    AiSetCapsuleOutline(lineWidth: FilmlyThemeTokens.borderWidth)
                        .stroke(
                            selected ? t.accent.opacity(0.45) : t.borderSubtle,
                            lineWidth: FilmlyThemeTokens.borderWidth
                        )
                )
                .contentShape(Capsule())
        }
        .buttonStyle(AiSetPlainTapStyle())
        .aiSetPointer()
        .animation(.easeInOut(duration: 0.14), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 内嵌输入框（对应 Flutter `_formInputBox`）

private struct AiSetInputBox<Suffix: View>: View {
    enum ContentKind { case plain, url, secret }

    @Environment(\.filmlyTokens) private var t

    @Binding var text: String
    let hint: String
    var obscure = false
    let identifier: String
    var contentKind: ContentKind = .plain
    var focus: FocusState<AiProviderSettingsView.FormField?>.Binding
    let field: AiProviderSettingsView.FormField
    @ViewBuilder var suffix: () -> Suffix

    /// Flutter `TextField` 继承 M3 `bodyLarge`：行高 1.5、字距 0.5。
    private static var lineHeight: CGFloat { 14.5 * 1.5 }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    AiSetTypography.text(hint, size: 13.5, tracking: 0.5)
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                inputField
                    .textFieldStyle(.plain)
                    .font(.system(size: 14.5))
                    .foregroundStyle(t.textPrimary)
                    .tint(t.accent)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(contentKind == .url ? .URL : .asciiCapable)
                    .submitLabel(.done)
                    #endif
                    .focused(focus, equals: field)
                    .accessibilityLabel(hint)
                    .accessibilityIdentifier(identifier)
            }
            .frame(height: Self.lineHeight)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)

            suffix()
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 12).fill(t.surface2))
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture {
            focus.wrappedValue = field
        }
    }

    @ViewBuilder
    private var inputField: some View {
        if obscure {
            SecureField("", text: $text)
        } else {
            TextField("", text: $text)
        }
    }
}
