import OpenFilmlyCore
import SwiftUI

// MARK: - 「我的」个人中心与功能枢纽

public struct MeView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("我的影院")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                    Text("AI 能力工作台、个人观影偏好与系统外观设置")
                        .font(.system(size: 12.5))
                        .foregroundStyle(t.textSecondary)
                }

                proBannerCard

                FilmlySectionHeader("AI 智能工作流")
                VStack(spacing: 10) {
                    navRow(
                        icon: "sparkles",
                        title: "Media Agent 工作台",
                        subtitle: "多轮对话巡检、可审批重命名与一键回滚",
                        emphasized: true,
                        id: "me_agent_card"
                    ) { appState.pushDestination(.agentWorkbench) }

                    navRow(
                        icon: "text.magnifyingglass",
                        title: "Ask Filmly 语义检索",
                        subtitle: "基于字幕台词向量寻找名场面并直达时间轴",
                        emphasized: false,
                        id: "me_ask_card"
                    ) { appState.pushDestination(.askFilmly) }

                    navRow(
                        icon: "cpu",
                        title: "智能合集、健康体检与记忆",
                        subtitle: "管理 \(appState.smartCollections.count) 个智能影单与观影画像",
                        emphasized: false,
                        id: "me_intel_card"
                    ) { appState.pushDestination(.intelligenceHub) }
                }

                FilmlySectionHeader("片库与系统")
                VStack(spacing: 10) {
                    navRow(
                        icon: "heart.fill",
                        title: "我的收藏",
                        subtitle: "\(appState.favoriteMedia.count) 部心选影片",
                        emphasized: false,
                        id: "me_favorites_card"
                    ) { appState.pushDestination(.favorites) }

                    navRow(
                        icon: "clock.fill",
                        title: "最近播放",
                        subtitle: "\(appState.recentPlayed.count) 条播放足迹",
                        emphasized: false,
                        id: "me_recent_card"
                    ) { appState.pushDestination(.recentPlayed) }

                    navRow(
                        icon: "brain.head.profile",
                        title: "多模型 AI 接口设置（11 家服务商）",
                        subtitle: "当前：\(LlmProviderPresets.byIdOrCustom(appState.config.effectiveLlmSettings.activeProviderId).displayName)",
                        emphasized: false,
                        id: "me_ai_settings_card"
                    ) { appState.pushDestination(.aiSettings) }

                    navRow(
                        icon: "slider.horizontal.3",
                        title: "外观主题与系统设置",
                        subtitle: "双主题切换 · TMDB 反代 · 备份与缓存",
                        emphasized: true,
                        id: "me_config_card"
                    ) { appState.pushDestination(.config) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 108)
        }
        .background(t.canvas.ignoresSafeArea())
    }

    private var proBannerCard: some View {
        Button {
            appState.pushDestination(.paywall)
        } label: {
            FilmlyCard(radius: 18, padding: 16, backgroundColor: t.surface1) {
                HStack(spacing: 14) {
                    FilmlyIconPlate(systemName: appState.entitlementStore.isEntitled ? "crown.fill" : "lock.open.fill", emphasized: true, size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Open Filmly AI Pro")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(t.textPrimary)
                            FilmlyBadge(
                                appState.entitlementStore.isEntitled ? "已解锁" : appState.entitlementStore.product.displayPrice,
                                tone: appState.entitlementStore.isEntitled ? .success : .gold
                            )
                        }
                        Text(appState.entitlementStore.isEntitled
                             ? appState.entitlementStore.unlockSource.displayLabel
                             : "一次性买断解锁 11 家 AI 服务商、防剧透伴看与智能 Agent")
                        .font(.system(size: 12.5))
                        .foregroundStyle(t.textSecondary)
                        .lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12))
                        .foregroundStyle(t.textMuted)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("me_paywall_card")
    }

    private func navRow(
        icon: String,
        title: String,
        subtitle: String,
        emphasized: Bool,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            FilmlyCard(radius: 14, padding: 13) {
                HStack(spacing: 12) {
                    FilmlyIconPlate(systemName: icon, emphasized: emphasized, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(t.textPrimary)
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12))
                        .foregroundStyle(t.textMuted)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

// MARK: - 系统设置页面（主题切换 / TMDB / 缓存与 AI 入口）

public struct ConfigView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var tmdbApiKey = ""
    @State private var tmdbApiBaseUrl = ""
    @State private var tmdbImageBaseUrl = ""
    @State private var autoScanOnStartup = true
    @State private var aiMemoryEnabled = true
    @State private var savedToast: String?

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 1. 外观与主题切换
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            FilmlyIconPlate(systemName: "paintpalette.fill", emphasized: true, size: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("视觉主题风格")
                                    .font(.system(size: 15.5, weight: .bold))
                                    .foregroundStyle(t.textPrimary)
                                Text("暗夜影院 · 胶片琥珀 / 暖纸杂志 · 焦糖墨色")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textSecondary)
                            }
                        }

                        FilmlySegmentedControl(
                            options: FilmlyThemePreference.allCases,
                            selection: Binding(
                                get: { appState.themePreference },
                                set: { newPref in
                                    Task { await appState.setTheme(newPref) }
                                }
                            ),
                            idPrefix: "theme_segment"
                        ) { $0.label }
                    }
                }

                // 2. AI 服务商与权益管理
                FilmlyCard {
                    VStack(spacing: 12) {
                        Button {
                            appState.pushDestination(.aiSettings)
                        } label: {
                            HStack(spacing: 12) {
                                FilmlyIconPlate(systemName: "brain.head.profile", emphasized: true, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("多模型 AI 服务商配置")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text("当前：\(LlmProviderPresets.byIdOrCustom(appState.config.effectiveLlmSettings.activeProviderId).displayName)")
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textMuted)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("config_ai_settings_row")

                        Divider().overlay(t.divider)

                        Button {
                            appState.pushDestination(.paywall)
                        } label: {
                            HStack(spacing: 12) {
                                FilmlyIconPlate(systemName: "crown.fill", emphasized: false, size: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Open Filmly AI Pro 会员权益")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text(appState.entitlementStore.unlockSource.displayLabel)
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.textSecondary)
                                }
                                Spacer()
                                FilmlyBadge(appState.entitlementStore.isEntitled ? "已解锁" : "立即升级", tone: appState.entitlementStore.isEntitled ? .success : .gold)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("config_paywall_row")
                    }
                }

                // 3. 常规行为开关（使用自研 FilmlySwitch）
                FilmlyCard {
                    VStack(spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启动时自动扫描目录")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("启动后自动发现新增影片与外挂字幕")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                            FilmlySwitch(isOn: $autoScanOnStartup)
                        }
                        Divider().overlay(t.divider)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用个人观影记忆")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("本地归纳题材偏好，提升推荐与伴看上下文精度")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                            FilmlySwitch(isOn: $aiMemoryEnabled)
                        }
                    }
                }

                // 4. TMDB 与刮削设置
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("TMDB 元数据与反代")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(t.textPrimary)

                        configTextField("TMDB API Key", placeholder: "输入 v3 API Key", text: $tmdbApiKey)
                        configTextField("TMDB API 基址（可选反代）", placeholder: TmdbMetadataService.defaultApiBaseUrl, text: $tmdbApiBaseUrl)
                        configTextField("TMDB 图片 CDN 基址（可选反代）", placeholder: TmdbMetadataService.defaultImageBaseUrl, text: $tmdbImageBaseUrl)

                        HStack(spacing: 10) {
                            FilmlyButton("保存设置", variant: .primary, fullWidth: true) {
                                Task {
                                    var updated = appState.config
                                    updated.tmdbApiKey = tmdbApiKey
                                    updated.tmdbApiBaseUrl = tmdbApiBaseUrl
                                    updated.tmdbImageBaseUrl = tmdbImageBaseUrl
                                    updated.autoScanOnStartup = autoScanOnStartup
                                    updated.aiMemoryEnabled = aiMemoryEnabled
                                    await appState.saveConfig(updated)
                                    savedToast = "系统设置已保存"
                                }
                            }
                            FilmlyButton("同步元数据", variant: .secondary) {
                                Task { await appState.syncTmdbMetadata() }
                            }
                            .accessibilityIdentifier("config_sync_tmdb_button")
                        }
                        if let savedToast {
                            Text(savedToast)
                                .font(.system(size: 12.5))
                                .foregroundStyle(t.success)
                        }
                    }
                }

                // 5. 缓存管理
                FilmlyCard {
                    HStack {
                        FilmlyIconPlate(systemName: "internaldrive", emphasized: false, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("图片与海报磁盘缓存")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(t.textPrimary)
                            Text("当前占用：\(ByteCountFormatter.string(fromByteCount: appState.imageCacheBytes, countStyle: .file))")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        Spacer()
                        FilmlyButton("清理缓存", variant: .secondary) {
                            Task { await appState.clearImageCache() }
                        }
                    }
                }
            }
            #if os(iOS)
            .padding(18)
            .padding(.bottom, 108)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle("系统设置")
        #endif
        .onAppear {
            tmdbApiKey = appState.config.tmdbApiKey
            tmdbApiBaseUrl = appState.config.tmdbApiBaseUrl
            tmdbImageBaseUrl = appState.config.tmdbImageBaseUrl
            autoScanOnStartup = appState.config.autoScanOnStartup
            aiMemoryEnabled = appState.config.aiMemoryEnabled
        }
    }

    private func configTextField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(t.textSecondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                .foregroundStyle(t.textPrimary)
        }
    }
}

// MARK: - 11 家 AI 服务商管理页面

public struct AiProviderSettingsView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var selectedProviderId: String = "gemini"
    @State private var apiKeyInput: String = ""
    @State private var baseUrlInput: String = ""
    @State private var modelInput: String = ""
    @State private var testStatusMessage: String?
    @State private var testSucceeded: Bool?
    @State private var isTesting = false

    public init() {}

    private var selectedPreset: LlmProviderPreset {
        LlmProviderPresets.byIdOrCustom(selectedProviderId)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("选择并配置任意一家兼容大模型，作为 Ask Filmly 与 Media Agent 的核心驱动。")
                    .font(.system(size: 13))
                    .foregroundStyle(t.textSecondary)

                // 11 家服务商选择网格
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], spacing: 8) {
                    ForEach(LlmProviderPresets.all) { preset in
                        let active = preset.id == selectedProviderId
                        let isGlobalActive = preset.id == appState.config.effectiveLlmSettings.activeProviderId
                        Button {
                            selectProvider(preset.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Text(preset.id == "custom" ? "自定义端点" : preset.displayName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(active ? t.accent : t.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    if active {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(t.accent)
                                    }
                                }
                                Text(isGlobalActive ? "当前默认" : preset.kind.rawValue)
                                    .font(.system(size: 10))
                                    .foregroundStyle(active ? t.accent.opacity(0.85) : t.textMuted)
                                    .lineLimit(1)
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 11).fill(active ? t.accentSoft : t.surface1))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11)
                                    .strokeBorder(active ? t.accent : t.borderSubtle, lineWidth: active ? 1.1 : FilmlyThemeTokens.borderWidth)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("ai_provider_pill_\(preset.id)")
                    }
                }

                // 当前选中服务商参数卡片
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text(selectedPreset.displayName)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(t.textPrimary)
                            Spacer()
                            FilmlyBadge(selectedPreset.requiresApiKey ? "需 API Key" : "本地免 Key", tone: .accent)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("API Key")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(t.textSecondary)
                            SecureField(selectedPreset.requiresApiKey ? "粘贴 \(selectedPreset.displayName) API Key" : "本地 Ollama 可留空", text: $apiKeyInput)
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                                .foregroundStyle(t.textPrimary)
                                .accessibilityIdentifier("ai_apikey_field")
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            Text("Base URL")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(t.textSecondary)
                            TextField(selectedPreset.defaultBaseUrl.isEmpty ? "https://api.example.com/v1" : selectedPreset.defaultBaseUrl, text: $baseUrlInput)
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                                .foregroundStyle(t.textPrimary)
                                .accessibilityIdentifier("ai_baseurl_field")
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("模型名称（Model）")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(t.textSecondary)
                            TextField(selectedPreset.defaultModel.isEmpty ? "输入模型 ID" : selectedPreset.defaultModel, text: $modelInput)
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                                .foregroundStyle(t.textPrimary)
                                .accessibilityIdentifier("ai_model_field")

                            if !selectedPreset.suggestedModels.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(selectedPreset.suggestedModels, id: \.self) { m in
                                            Button {
                                                modelInput = m
                                            } label: {
                                                Text(m)
                                                    .font(.system(size: 11, weight: .medium))
                                                    .foregroundStyle(modelInput == m ? t.onAccent : t.textSecondary)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 5)
                                                    .background(Capsule().fill(modelInput == m ? t.accent : t.surface2))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }

                        HStack(spacing: 10) {
                            FilmlyButton("保存并设为默认", variant: .accent, fullWidth: true) {
                                Task { await persistSelection() }
                            }
                            .accessibilityIdentifier("ai_save_button")

                            FilmlyButton(isTesting ? "检测中" : "测试连接", variant: .secondary) {
                                Task { await runConnectivityTest() }
                            }
                            .accessibilityIdentifier("ai_test_button")
                        }

                        if let testStatusMessage {
                            Text(testStatusMessage)
                                .font(.system(size: 12.5))
                                .foregroundStyle(testSucceeded == true ? t.success : t.danger)
                        }
                    }
                }
            }
            #if os(iOS)
            .padding(18)
            .padding(.bottom, 108)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle("多模型 AI 配置")
        #endif
        .onAppear {
            selectProvider(appState.config.effectiveLlmSettings.activeProviderId)
        }
    }

    private func selectProvider(_ id: String) {
        selectedProviderId = id
        let preset = LlmProviderPresets.byIdOrCustom(id)
        let saved = appState.config.effectiveLlmSettings.providers[id]
        apiKeyInput = saved?.apiKey ?? ""
        baseUrlInput = (saved?.baseUrl.isEmpty == false) ? (saved?.baseUrl ?? "") : preset.defaultBaseUrl
        modelInput = (saved?.model.isEmpty == false) ? (saved?.model ?? "") : preset.defaultModel
        testStatusMessage = nil
    }

    private func persistSelection() async {
        let cfg = LlmProviderConfig(
            apiKey: apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines),
            baseUrl: baseUrlInput.trimmingCharacters(in: .whitespacesAndNewlines),
            model: modelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        await appState.updateLlmProvider(providerId: selectedProviderId, providerConfig: cfg, activate: true)
    }

    private func runConnectivityTest() async {
        isTesting = true
        defer { isTesting = false }
        await persistSelection()
        let result = await appState.testLlmConnection(providerId: selectedProviderId)
        testSucceeded = result.ok
        testStatusMessage = result.message
    }
}

// MARK: - Open Filmly AI Pro 付费墙（StoreKit 2 买断 + Debug 调试面板）

public struct AiProPaywallView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public init() {}

    private let features: [(icon: String, title: String, detail: String)] = [
        ("sparkles", "Media Agent 全能片库管家", "支持斜杠命令与自然语言编排、批量规范命名与快照一键回滚"),
        ("text.magnifyingglass", "Ask Filmly 语义台词检索", "直接用回忆中的台词或剧情寻找作品并精确跳转到帧时间戳"),
        ("eye.slash.fill", "播放器内防剧透伴看守卫", "强制锁定已看时间线进度过滤未看剧本，放心聊细节与伏笔"),
        ("cpu", "11 家大模型接入与本机直连", "支持 Gemini、OpenAI、Claude、DeepSeek、Ollama 及任意兼容端点"),
        ("rectangle.stack.fill", "智能动态合集与片库体检", "自动识别 4K/HDR/编码兼容性并生成可持久化精选合集"),
        ("heart.text.square.fill", "本地优先个人观影记忆", "不上传影视原片与密钥，纯本地 SQLite 记录喜好与观影风格"),
    ]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Hero Showcase
                FilmlyCard(radius: 22, padding: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            FilmlyBadge("ONE-TIME UNLOCK · 永久买断", tone: .gold)
                            Spacer()
                            if appState.entitlementStore.isEntitled {
                                FilmlyBadge("已激活", tone: .success)
                            }
                        }

                        Text("Open Filmly AI Pro")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(t.textPrimary)

                        Text("一次付费永久拥有全部智能体验。无订阅捆绑，支持家庭同账号恢复购买。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(t.textSecondary)

                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(appState.entitlementStore.product.displayPrice)
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(t.accent)
                            Text("非消耗型终身授权 · 支持 iOS 与 macOS")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textMuted)
                        }
                        .padding(.top, 4)
                    }
                }

                // Capabilities List
                FilmlyCard {
                    VStack(spacing: 14) {
                        ForEach(features.indices, id: \.self) { idx in
                            let item = features[idx]
                            HStack(alignment: .top, spacing: 12) {
                                FilmlyIconPlate(systemName: item.icon, emphasized: true, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text(item.detail)
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.textSecondary)
                                }
                                Spacer()
                            }
                            if idx < features.count - 1 {
                                Divider().overlay(t.divider)
                            }
                        }
                    }
                }

                // StoreKit CTA
                VStack(spacing: 10) {
                    if appState.entitlementStore.isEntitled {
                        FilmlyCard(radius: 14, padding: 14, backgroundColor: t.successSoft) {
                            HStack {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(t.success)
                                Text(appState.entitlementStore.unlockSource.displayLabel)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Spacer()
                            }
                        }
                    }

                    FilmlyButton(
                        appState.entitlementStore.isStoreKitPurchased
                            ? "您已拥有终身 AI Pro 权限"
                            : "立即一次性解锁 · \(appState.entitlementStore.product.displayPrice)",
                        systemImage: "crown.fill",
                        variant: .accent,
                        fullWidth: true
                    ) {
                        Task { _ = await appState.entitlementStore.purchase() }
                    }
                    .accessibilityIdentifier("paywall_purchase_button")

                    FilmlyButton("恢复此前已购项目", variant: .secondary, fullWidth: true) {
                        Task { _ = await appState.entitlementStore.restorePurchases() }
                    }
                    .accessibilityIdentifier("paywall_restore_button")

                    if let err = appState.entitlementStore.lastError {
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(t.danger)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                }

                #if DEBUG
                // 开发者调试面板（仅 DEBUG 构建可见）
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            FilmlyBadge("DEBUG DEVELOPER CONTROLS", tone: .gold)
                            Spacer()
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("开发者免付费调试解锁")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("开启后直接放行全部 AI 工具、语义搜索与伴看")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                            FilmlySwitch(
                                isOn: Binding(
                                    get: { appState.entitlementStore.debugDeveloperUnlockEnabled },
                                    set: { appState.entitlementStore.debugDeveloperUnlockEnabled = $0 }
                                )
                            )
                            .accessibilityIdentifier("paywall_debug_unlock_switch")
                        }

                        Divider().overlay(t.divider)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("模拟未解锁预览付费墙")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("强制视为未付费，便于验收付费墙与锁态 UI")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                            FilmlySwitch(
                                isOn: Binding(
                                    get: { appState.entitlementStore.simulateLockedForDebug },
                                    set: { appState.entitlementStore.simulateLockedForDebug = $0 }
                                )
                            )
                            .accessibilityIdentifier("paywall_debug_lock_switch")
                        }
                    }
                }
                #endif
            }
            #if os(iOS)
            .padding(18)
            .padding(.bottom, 108)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle("AI Pro 会员中心")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .foregroundStyle(t.accent)
                    .accessibilityIdentifier("paywall_close_button")
            }
        }
        #endif
    }
}
