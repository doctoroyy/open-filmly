import OpenFilmlyCore
import SwiftUI

// MARK: - 「我的」个人中心（1:1 对齐 Flutter me_page.dart）

public struct MeView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    private var moviesCount: Int { appState.mediaForShelf(.movie).count }
    private var tvCount: Int { appState.mediaForShelf(.tv).count }
    private var favCount: Int { appState.favoriteMedia.count }
    private var sourcesCount: Int { appState.config.resourceSources.count + appState.config.selectedFolders.count }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("我的")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(t.textPrimary)

                // 品牌统计卡
                FilmlyCard(radius: 18, padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            FilmlyBrandIcon(size: 46)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Open Filmly")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(t.textPrimary)
                                Text("私人智能影音库 · 无广告纯净观影")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textMuted)
                            }
                            Spacer()
                            if appState.entitlementStore.isEntitled {
                                FilmlyBadge("PRO", tone: .gold)
                            }
                        }

                        Divider().overlay(t.divider)

                        HStack(spacing: 0) {
                            statCell(value: moviesCount, label: "电影") {
                                appState.pushDestination(.shelfGrid(.movie))
                            }
                            statCell(value: tvCount, label: "剧集") {
                                appState.pushDestination(.shelfGrid(.tv))
                            }
                            statCell(value: favCount, label: "收藏") {
                                appState.pushDestination(.favorites)
                            }
                            statCell(value: sourcesCount, label: "文件源") {
                                #if os(iOS)
                                appState.selectedDockTab = .sources
                                #else
                                appState.selectMacSidebar(.sources)
                                #endif
                            }
                        }
                    }
                }

                // 影音与智能
                FilmlySection("影音与智能") {
                    FilmlyListTile(
                        systemName: "heart.fill",
                        title: "收藏",
                        trailingText: favCount > 0 ? "\(favCount)" : nil,
                        emphasized: false
                    ) {
                        appState.pushDestination(.favorites)
                    }

                    Divider().overlay(t.divider).padding(.leading, 58)

                    FilmlyListTile(
                        systemName: "sparkles",
                        title: "Filmly Agent",
                        subtitle: appState.entitlementStore.isEntitled ? "全能片库管家 · 批处理与回滚" : "Open Filmly AI Pro 专属能力",
                        badgeText: "PRO",
                        emphasized: true
                    ) {
                        if appState.entitlementStore.isEntitled {
                            appState.pushDestination(.agentWorkbench)
                        } else {
                            appState.pushDestination(.paywall)
                        }
                    }
                    .accessibilityIdentifier("me_agent_card")

                    Divider().overlay(t.divider).padding(.leading, 58)

                    FilmlyListTile(
                        systemName: "text.magnifyingglass",
                        title: "问 Filmly · 语义剧情检索",
                        badgeText: "PRO",
                        emphasized: false
                    ) {
                        appState.pushDestination(.askFilmly)
                    }
                }

                // 浏览分类
                let browseShelves: [LibraryShelf] = [.anime, .variety, .concert, .documentary, .other]
                FilmlySection("浏览分类") {
                    ForEach(browseShelves.indices, id: \.self) { idx in
                        let shelf = browseShelves[idx]
                        let count = appState.mediaForShelf(shelf).count
                        FilmlyListTile(
                            systemName: iconForShelf(shelf),
                            title: shelf.label,
                            trailingText: count > 0 ? "\(count)" : nil,
                            emphasized: false
                        ) {
                            appState.pushDestination(.shelfGrid(shelf))
                        }
                        if idx < browseShelves.count - 1 {
                            Divider().overlay(t.divider).padding(.leading, 58)
                        }
                    }
                }

                // 应用
                FilmlySection("应用") {
                    FilmlyListTile(
                        systemName: "gearshape.fill",
                        title: "设置",
                        subtitle: "主题、TMDB、SMB 默认连接与 AI 服务",
                        emphasized: false
                    ) {
                        appState.pushDestination(.config)
                    }
                    .accessibilityIdentifier("me_config_card")
                }
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 106)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private func statCell(value: Int, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text("\(value)")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(t.textMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    private func iconForShelf(_ shelf: LibraryShelf) -> String {
        switch shelf {
        case .movie: return "film"
        case .tv: return "tv"
        case .anime: return "sparkles.tv"
        case .variety: return "music.mic"
        case .concert: return "music.note.list"
        case .documentary: return "globe.asia.australia"
        case .other: return "square.grid.2x2"
        }
    }
}

// MARK: - 系统设置页（1:1 对齐 Flutter config_page.dart，居中 640pt 分组布局）

public struct ConfigView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var tmdbApiKey = ""
    @State private var tmdbApiBaseUrl = ""
    @State private var tmdbImageBaseUrl = ""
    @State private var smbHost = ""
    @State private var smbShare = ""
    @State private var smbUsername = ""
    @State private var smbPassword = ""
    @State private var autoScanOnStartup = true
    @State private var aiMemoryEnabled = true
    @State private var savedToast: String?

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                #if os(macOS)
                Text("设置")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                #endif

                // 1. 外观主题
                FilmlySection("外观主题") {
                    VStack(alignment: .leading, spacing: 10) {
                        FilmlySegmentedControl(
                            options: FilmlyThemePreference.allCases,
                            selection: Binding(
                                get: { appState.themePreference },
                                set: { newPref in Task { await appState.setTheme(newPref) } }
                            ),
                            idPrefix: "theme_segment"
                        ) { $0.label }
                    }
                    .padding(14)
                }

                // 2. 媒体库
                FilmlySection("媒体库") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("启动时自动扫描目录")
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(t.textPrimary)
                            Text("启动后自动发现新增影片与外挂字幕")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        Spacer()
                        FilmlySwitch(isOn: $autoScanOnStartup)
                    }
                    .padding(14)

                    Divider().overlay(t.divider).padding(.leading, 14)

                    FilmlyListTile(
                        systemName: "arrow.triangle.2.circlepath",
                        title: "立即扫描本地目录",
                        trailingText: "\(appState.config.selectedFolders.count) 目录"
                    ) {
                        Task { await appState.scanLocalFolders() }
                    }
                }

                // 3. AI 服务与权益
                let activeLlmId = appState.config.effectiveLlmSettings.activeProviderId
                let activeLlmName = LlmProviderPresets.byIdOrCustom(activeLlmId).displayName
                FilmlySection("AI 服务与权益") {
                    FilmlyListTile(
                        systemName: "cpu",
                        title: "AI 服务",
                        subtitle: "11 家大模型预设与自定义 OpenAI 兼容端点",
                        trailingText: activeLlmName,
                        emphasized: true
                    ) {
                        appState.pushDestination(.aiSettings)
                    }
                    .accessibilityIdentifier("config_ai_settings_row")

                    Divider().overlay(t.divider).padding(.leading, 58)

                    FilmlyListTile(
                        systemName: "crown.fill",
                        title: "Open Filmly AI Pro",
                        subtitle: "一次买断终身解锁，包含调试与恢复购买",
                        trailingText: appState.entitlementStore.isEntitled ? "已解锁" : appState.entitlementStore.product.displayPrice,
                        badgeText: appState.entitlementStore.isEntitled ? "PRO" : nil,
                        emphasized: true
                    ) {
                        appState.pushDestination(.paywall)
                    }
                    .accessibilityIdentifier("config_paywall_row")

                    Divider().overlay(t.divider).padding(.leading, 58)

                    FilmlyListTile(
                        systemName: "brain.head.profile",
                        title: "智能索引与片库体检中心",
                        emphasized: false
                    ) {
                        appState.pushDestination(.intelligenceHub)
                    }
                }

                // 4. 元数据 API
                FilmlySection("元数据 API") {
                    VStack(alignment: .leading, spacing: 12) {
                        configField("TMDB API Key", placeholder: "输入 TMDB v3 API Key", text: $tmdbApiKey, isSecure: true)
                        configField("TMDB API 镜像基址（可选）", placeholder: TmdbMetadataService.defaultApiBaseUrl, text: $tmdbApiBaseUrl)
                        configField("TMDB 图片 CDN 镜像（可选）", placeholder: TmdbMetadataService.defaultImageBaseUrl, text: $tmdbImageBaseUrl)

                        FilmlyButton("立即同步 TMDB 元数据", systemImage: "sparkles", variant: .secondary, fullWidth: true) {
                            Task { await appState.syncTmdbMetadata() }
                        }
                        .accessibilityIdentifier("config_sync_tmdb_button")
                    }
                    .padding(14)
                }

                // 5. NAS / SMB 默认连接
                FilmlySection("NAS / SMB 默认连接", footer: "当已入库作品未显式保存账号密码时，将回退使用此处默认凭证连接 SMB。") {
                    VStack(alignment: .leading, spacing: 12) {
                        configField("主机 / IP", placeholder: "192.168.31.252", text: $smbHost)
                        configField("默认共享名", placeholder: "wd", text: $smbShare)
                        configField("用户名", placeholder: "guest", text: $smbUsername)
                        configField("密码", placeholder: "留空使用匿名或无密码登录", text: $smbPassword, isSecure: true)
                    }
                    .padding(14)
                }

                // 6. AI 媒体理解
                FilmlySection("AI 媒体理解") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("启用个人观影记忆")
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(t.textPrimary)
                            Text("纯本地记录题材偏好，不上传原片与隐私密钥")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        Spacer()
                        FilmlySwitch(isOn: $aiMemoryEnabled)
                    }
                    .padding(14)
                }

                // 7. 缓存管理
                FilmlySection("缓存管理") {
                    HStack {
                        FilmlyIconPlate(systemName: "internaldrive", emphasized: false, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("海报与图片磁盘缓存")
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(t.textPrimary)
                            Text("当前占用 \(ByteCountFormatter.string(fromByteCount: appState.imageCacheBytes, countStyle: .file))")
                                .font(.system(size: 12))
                                .foregroundStyle(t.textSecondary)
                        }
                        Spacer()
                        FilmlyButton("清理缓存", variant: .secondary) {
                            Task { await appState.clearImageCache() }
                        }
                    }
                    .padding(14)
                }

                if let savedToast {
                    Text(savedToast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(t.success)
                }

                FilmlyButton("保存设置", variant: .accent, fullWidth: true) {
                    Task {
                        var updated = appState.config
                        updated.tmdbApiKey = tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.tmdbApiBaseUrl = tmdbApiBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.tmdbImageBaseUrl = tmdbImageBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.smbHost = smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.smbShare = smbShare.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.smbUsername = smbUsername.trimmingCharacters(in: .whitespacesAndNewlines)
                        updated.smbPassword = smbPassword
                        updated.autoScanOnStartup = autoScanOnStartup
                        updated.aiMemoryEnabled = aiMemoryEnabled
                        await appState.saveConfig(updated)
                        savedToast = "设置已保存"
                    }
                }
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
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
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            tmdbApiKey = appState.config.tmdbApiKey
            tmdbApiBaseUrl = appState.config.tmdbApiBaseUrl
            tmdbImageBaseUrl = appState.config.tmdbImageBaseUrl
            smbHost = appState.config.smbHost
            smbShare = appState.config.smbShare
            smbUsername = appState.config.smbUsername
            smbPassword = appState.config.smbPassword
            autoScanOnStartup = appState.config.autoScanOnStartup
            aiMemoryEnabled = appState.config.aiMemoryEnabled
        }
    }

    private func configField(_ label: String, placeholder: String, text: Binding<String>, isSecure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(t.textSecondary)
            Group {
                if isSecure {
                    SecureField(placeholder, text: text)
                } else {
                    TextField(placeholder, text: text)
                }
            }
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
