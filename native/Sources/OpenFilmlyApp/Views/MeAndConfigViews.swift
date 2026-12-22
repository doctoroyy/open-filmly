import OpenFilmlyCore
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - 「我的」页（对应 Flutter `lib/features/home/me_page.dart`）

/// 「我的」页：极简单色组件 + 双主题卡片。
/// 顶部展示品牌身份与实时媒体库统计，下方为单色分组导航列表。
public struct MeView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.openURL) private var openURL
    @Environment(AppState.self) private var appState

    @State private var showOpenSourceSheet = false

    public init() {}

    private static let browse: [(shelf: LibraryShelf, icon: String)] = [
        (.anime, "circle.circle"),
        (.variety, "play.tv"),
        (.concert, "music.note"),
        (.documentary, "book.fill"),
        (.other, "ellipsis"),
    ]

    public var body: some View {
        let hPad = SmcMetrics.horizontalPadding
        // 与侧边栏 / 海报墙同口径：互斥货架计数（电影 / 电视剧必须已匹配 TMDB）、同剧去重。
        let snapshot = appState.librarySnapshot
        let movieCount = snapshot.count(for: .movie)
        let tvCount = snapshot.count(for: .tv)
        let favoriteCount = snapshot.favorites.count
        let sourceCount = appState.config.resourceSources.filter(\.enabled).count
        let isUnlocked = appState.entitlementStore.isEntitled

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("我的")
                    .font(.system(size: 30, weight: .heavy))
                    .smcMetrics(30, tracking: -0.9)
                    .foregroundStyle(t.textPrimary)
                    .padding(.bottom, 16)

                brandCard(
                    movieCount: movieCount,
                    tvCount: tvCount,
                    favoriteCount: favoriteCount,
                    sourceCount: sourceCount
                )

                FilmlySectionHeader("影音与智能", style: .index)
                    .padding(.top, 22)
                FilmlySection(dividerIndent: 58) {
                    SmcListTile(
                        icon: "heart",
                        title: "收藏",
                        trailingText: favoriteCount > 0 ? "\(favoriteCount)" : nil
                    ) {
                        appState.shellPush(.favorites)
                    }
                    .accessibilityIdentifier("me_favorites_entry")

                    SmcListTile(
                        icon: "sparkles",
                        title: "Filmly Agent",
                        subtitle: "找片、体检与媒体库整理",
                        trailingText: isUnlocked ? "已解锁" : "需买断",
                        accentIcon: true,
                        onTap: {
                            // 未解锁 AI Pro 时先弹出一次性买断付费墙，解锁后再进入 Agent 工作台。
                            appState.requireAiPro {
                                appState.openAgent()
                            }
                        },
                        badge: {
                            SmcCompactBadge(label: "PRO", accent: isUnlocked)
                        }
                    )
                    .accessibilityIdentifier("me_agent_card")
                }

                FilmlySectionHeader("浏览分类", style: .index)
                    .padding(.top, 22)
                FilmlySection(dividerIndent: 58) {
                    ForEach(Self.browse, id: \.shelf) { item in
                        let count = snapshot.count(for: item.shelf)
                        SmcListTile(
                            icon: item.icon,
                            title: item.shelf.label,
                            trailingText: count > 0 ? "\(count)" : nil
                        ) {
                            appState.shellPush(.shelfGrid(item.shelf))
                        }
                        .accessibilityIdentifier("me_shelf_\(item.shelf.rawValue)")
                    }
                }

                FilmlySectionHeader("应用", style: .index)
                    .padding(.top, 22)
                FilmlySection(dividerIndent: 58) {
                    SmcListTile(icon: "gearshape", title: "设置") {
                        appState.shellPush(.config)
                    }
                    .accessibilityIdentifier("me_config_card")
                    SmcListTile(icon: "hand.raised", title: "隐私政策") {
                        if let url = URL(string: "https://filmly.doctoroyy.net/privacy") { openURL(url) }
                    }
                    SmcListTile(icon: "doc.text", title: "使用条款与 EULA") {
                        if let url = URL(string: "https://filmly.doctoroyy.net/terms") { openURL(url) }
                    }
                    SmcListTile(icon: "questionmark.circle", title: "技术支持") {
                        if let url = URL(string: "https://filmly.doctoroyy.net/support") { openURL(url) }
                    }
                    SmcListTile(icon: "chevron.left.forwardslash.chevron.right", title: "开源组件声明") {
                        showOpenSourceSheet = true
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 12, leading: hPad, bottom: SmcMetrics.bottomClearance, trailing: hPad))
        }
        .background(t.canvas.ignoresSafeArea())
        .smcExtendsUnderBottomSafeArea()
        .sheet(isPresented: $showOpenSourceSheet) {
            OpenSourceLicensesSheet()
                .environment(\.filmlyTokens, t)
        }
    }

    /// 品牌身份与实时媒体库统计卡片。
    private func brandCard(movieCount: Int, tvCount: Int, favoriteCount: Int, sourceCount: Int) -> some View {
        FilmlyCard(radius: 18, padding: 18, glowAccent: true) {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    FilmlyBrandIcon(size: 52, cornerRadius: 14)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Open Filmly")
                            .font(.system(size: 18, weight: .heavy))
                            .smcMetrics(18, tracking: -0.4)
                            .foregroundStyle(t.textPrimary)
                        Text("私人智能影音库 · 无广告纯净观影")
                            .font(.system(size: 12.5))
                            .smcMetrics(12.5)
                            .foregroundStyle(t.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    FilmlyCircleButton(systemName: "slider.horizontal.3", size: 36, iconSize: 18, circle: false) {
                        appState.shellPush(.config)
                    }
                    .accessibilityIdentifier("me_brand_settings_button")
                    .accessibilityLabel("设置")
                }

                Rectangle()
                    .fill(t.divider)
                    .frame(height: 0.5)
                    .padding(.top, 16)
                    .padding(.bottom, 14)

                HStack(spacing: 0) {
                    statCell(label: "电影", value: movieCount) {
                        appState.shellPush(.shelfGrid(.movie))
                    }
                    statCell(label: "剧集", value: tvCount) {
                        appState.shellPush(.shelfGrid(.tv))
                    }
                    statCell(label: "收藏", value: favoriteCount) {
                        appState.shellPush(.favorites)
                    }
                    statCell(label: "文件源", value: sourceCount) {
                        appState.shellGo(.sources)
                    }
                }
            }
        }
    }

    private func statCell(label: String, value: Int, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(spacing: 3) {
                // verbatim：避免按本地化数字格式显示成「2,278」。
                Text(verbatim: "\(value)")
                    .font(.system(size: 19, weight: .heavy))
                    .monospacedDigit()
                    .smcMetrics(19, tracking: -0.4)
                    .foregroundStyle(t.textPrimary)
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .smcMetrics(11.5)
                    .foregroundStyle(t.textMuted)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("me_stat_\(label)")
    }
}

// MARK: - 设置页（对应 Flutter `lib/features/config/config_page.dart`）

/// 分组设置页：外观主题、媒体库扫描、AI 服务、元数据 API、NAS / SMB 默认连接、
/// AI 媒体理解、缓存管理与数据迁移。经 `AppState.configSave` 持久化。
public struct ConfigView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.openURL) private var openURL
    @Environment(AppState.self) private var appState

    // 表单字段
    @State private var host = ""
    @State private var username = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var share = ""
    @State private var tmdb = ""
    @State private var tmdbApiBaseUrl = ""
    @State private var tmdbImageBaseUrl = ""
    @State private var folders = ""
    @State private var aiWorker = ""
    @State private var aiModelDirectory = ""
    @State private var aiIndexDirectory = ""
    @State private var aiModel = ""
    @State private var aiTargetLanguage = ""
    @State private var autoScan = true
    @State private var aiAllowRemoteText = false
    @State private var aiMemoryEnabled = true
    @State private var crashReportingEnabled = true
    @State private var sentryDsn = ""

    // 页面状态
    @State private var filled = false
    @State private var obscurePass = true
    @State private var obscureTmdb = true
    @State private var saving = false
    @State private var scanning = false
    @State private var clearingCache = false
    @State private var transferring = false
    @State private var aiWorking = false
    @State private var showManualFolderEditor = false
    @State private var showOpenSourceSheet = false
    @State private var exportingDiagnostics = false
    @State private var diagnosticsShareItem: DiagnosticsArchiveItem?

    // 数据迁移
    @State private var showImportPicker = false
    @State private var pendingImport: PendingImport?
    @State private var showExportPicker = false
    @State private var exportDocument: ConfigDatabaseDocument?

    public init() {}

    fileprivate struct PendingImport: Equatable {
        let path: String
        let displayName: String
        let isStaged: Bool
    }

    public var body: some View {
        ZStack {
            if appState.isReady {
                formBody
            } else {
                FilmlyLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let pending = pendingImport, !transferring {
                ConfigImportConfirmDialog(
                    pending: pending,
                    onCancel: { cancelPendingImport() },
                    onConfirm: { Task { await runImport(pending) } }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: pendingImport)
        .background(t.canvas.ignoresSafeArea())
        .smcExtendsUnderBottomSafeArea()
        .onAppear {
            fillIfNeeded()
            consumePendingDatabaseImportIfNeeded()
        }
        .onChange(of: appState.isReady) { _, _ in
            fillIfNeeded()
            consumePendingDatabaseImportIfNeeded()
        }
        .onChange(of: appState.pendingOpenDatabaseImport) { _, _ in
            consumePendingDatabaseImportIfNeeded()
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: ConfigDatabaseDocument.importableTypes,
            allowsMultipleSelection: false
        ) { result in
            handleImportSelection(result)
        }
        .fileExporter(
            isPresented: $showExportPicker,
            document: exportDocument,
            contentType: ConfigDatabaseDocument.sqliteType,
            defaultFilename: "open_filmly-backup.sqlite"
        ) { result in
            handleExportCompletion(result)
        }
        .sheet(isPresented: $showOpenSourceSheet) {
            OpenSourceLicensesSheet()
                .environment(\.filmlyTokens, t)
        }
        .sheet(item: $diagnosticsShareItem) { item in
            #if os(iOS)
            DiagnosticsActivityShareSheet(activityItems: [item.url])
            #else
            DiagnosticsExportSheet(url: item.url)
                .environment(\.filmlyTokens, t)
            #endif
        }
    }

    // MARK: 表单

    private var formBody: some View {
        let isMobile = SmcMetrics.isMobile
        let hPad = SmcMetrics.horizontalPadding
        let showBack = isMobile || appState.shellCanPop
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                FilmlyPageHeader(
                    title: "设置",
                    subtitle: "管理外观主题、媒体库、元数据来源与缓存。",
                    onBack: showBack ? { appState.shellGoBack() } : nil
                )
                .padding(.bottom, isMobile ? 20 : 28)

                themeSection
                librarySection(isMobile: isMobile).padding(.top, 20)
                aiServiceSection.padding(.top, 20)
                metadataSection(isMobile: isMobile).padding(.top, 20)
                smbSection.padding(.top, 20)
                aiUnderstandingSection(isMobile: isMobile).padding(.top, 20)
                cacheSection.padding(.top, 24)
                migrationSection.padding(.top, 24)
                diagnosticsSection.padding(.top, 24)
                aboutAndLegalSection.padding(.top, 24)

                FilmlyButton(
                    saving ? "保存中…" : "应用并保存全部设置",
                    systemImage: "checkmark",
                    variant: .primary,
                    fullWidth: true,
                    isLoading: saving
                ) {
                    Task { await save() }
                }
                .accessibilityIdentifier("config_save_button")
                .padding(.top, 28)

                #if DEBUG || FILMLY_DEV_UNLOCK
                if kDevUnlockBuild {
                    DeveloperPurchaseDebugSection()
                        .padding(.top, 24)
                }
                #endif
            }
            .padding(
                EdgeInsets(
                    top: isMobile ? 12 : 28,
                    leading: hPad,
                    bottom: SmcMetrics.bottomClearance,
                    trailing: hPad
                )
            )
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            FilmlySectionHeader(title, style: .index)
            FilmlyCard(radius: 18, padding: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: 外观主题

    private var themeSection: some View {
        section("外观主题") {
            FilmlySegmentedControl(
                options: [FilmlyThemePreference.dark, .light, .system],
                selection: Binding(
                    get: { appState.themePreference },
                    set: { preference in Task { await appState.configSetTheme(preference) } }
                ),
                idPrefix: "theme_segment",
                icon: { preference in
                    switch preference {
                    case .dark: return "moon"
                    case .light: return "sun.max"
                    case .system: return "a.circle"
                    }
                },
                label: { $0.label }
            )
        }
    }

    // MARK: 媒体库

    private var parsedFolders: [String] {
        folders
            .split(whereSeparator: \.isNewline)
            .map { Self.trimmed(String($0)) }
            .filter { !$0.isEmpty }
    }

    private func librarySection(isMobile: Bool) -> some View {
        section("媒体库") {
            if !isMobile {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        Text("本地扫描目录")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(t.textSecondary)
                        Spacer(minLength: 0)
                        FilmlyButton("手动路径", variant: .ghost, height: 28, horizontalPadding: 8) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showManualFolderEditor.toggle()
                            }
                        }
                        #if os(macOS)
                        FilmlyButton("添加目录", systemImage: "folder.badge.plus", variant: .secondary, height: 30, horizontalPadding: 12) {
                            pickDesktopFolder()
                        }
                        .accessibilityIdentifier("config_add_folder_button")
                        #endif
                    }

                    if parsedFolders.isEmpty {
                        Text("暂未添加本地目录，点击右上角「添加目录」通过访达选择。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(t.textMuted)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .filmlyInsetDecoration(radius: 10)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(parsedFolders, id: \.self) { folder in
                                HStack(spacing: 10) {
                                    FilmlyIcon("folder.fill", size: 15)
                                        .foregroundStyle(t.accent)
                                    Text(folder)
                                        .font(.system(size: 13))
                                        .foregroundStyle(t.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button {
                                        removeDesktopFolder(folder)
                                    } label: {
                                        FilmlyIcon("xmark", size: 12, weight: .semibold)
                                            .foregroundStyle(t.textMuted)
                                            .frame(width: 26, height: 26)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("移除此目录")
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .filmlyInsetDecoration(radius: 10)
                            }
                        }
                    }

                    if showManualFolderEditor {
                        field(
                            $folders,
                            label: "高级：每行一个绝对路径",
                            hint: "/Volumes/Media/Movies\n/Volumes/Media/TV",
                            lines: 3,
                            identifier: "config_folders_field"
                        )
                        .padding(.top, 4)
                    }
                }
                .padding(.bottom, 14)
            }
            toggleRow(
                title: "启动时自动扫描",
                subtitle: "打开应用时增量扫描已配置来源并补全元数据",
                isOn: $autoScan,
                identifier: "config_auto_scan_switch"
            )
            if !isMobile {
                FilmlyButton(
                    scanning ? "扫描中…" : "保存并立即扫描",
                    systemImage: "text.magnifyingglass",
                    variant: .secondary,
                    isLoading: scanning
                ) {
                    Task { await scanLibrary() }
                }
                .accessibilityIdentifier("config_scan_button")
                .padding(.top, 4)
            }
        }
    }

    // MARK: AI 服务

    private var aiServiceSection: some View {
        let llm = appState.config.effectiveLlmSettings
        let activeId = llm.activeProviderId
        let isConfigured = llm.isProviderConfigured(activeId)
        let preset = LlmProviderPresets.byIdOrCustom(activeId)
        let resolvedModel = llm.resolveCredential(activeId)?.model
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let activeModel = resolvedModel.isEmpty ? preset.defaultModel : resolvedModel
        let statusText = isConfigured ? "\(preset.displayName) · \(activeModel)" : "未配置，点击设置"

        return section("AI 服务") {
            ConfigAiServiceEntry(statusText: statusText, isConfigured: isConfigured) {
                appState.shellPush(.aiSettings)
            }
            .accessibilityIdentifier("config_ai_settings_row")
        }
    }

    // MARK: 元数据 API

    private func metadataSection(isMobile: Bool) -> some View {
        section("元数据 API") {
            field(
                $tmdb,
                label: "TMDB API Key（可选）",
                hint: "留空自动使用 Open Filmly 公共缓存代理",
                obscure: $obscureTmdb,
                identifier: "config_tmdb_api_key"
            )
            field(
                $tmdbApiBaseUrl,
                label: "TMDB API 镜像地址（可选）",
                hint: "留空默认走公共代理或 https://api.themoviedb.org/3",
                identifier: "config_tmdb_api_base_url"
            )
            field(
                $tmdbImageBaseUrl,
                label: "TMDB 图片镜像地址（可选）",
                hint: "留空默认 https://image.tmdb.org/t/p",
                identifier: "config_tmdb_image_base_url"
            )
            Text(isMobile ? "配置完成后点击保存即可立即生效。" : "API 设置可以单独保存，不需要先填写扫描目录。")
                .font(.system(size: 12))
                .smcMetrics(12, height: 1.45)
                .foregroundStyle(t.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
            FilmlyButton(
                saving ? "保存中…" : "保存元数据设置",
                systemImage: "square.and.arrow.down",
                variant: .secondary,
                isLoading: saving
            ) {
                Task { await save() }
            }
            .accessibilityIdentifier("config_save_metadata_button")
        }
    }

    // MARK: NAS / SMB 默认连接

    private var smbSection: some View {
        section("NAS / SMB 默认连接") {
            field($host, label: "主机地址", hint: "192.168.1.100", identifier: "config_smb_host")
            field($username, label: "用户名", identifier: "config_smb_username")
            field($password, label: "密码", obscure: $obscurePass, identifier: "config_smb_password")
            field($domain, label: "域 / 工作组（可选）", hint: "WORKGROUP", identifier: "config_smb_domain")
            field($share, label: "默认共享（可选）", identifier: "config_smb_share")
        }
    }

    // MARK: AI 媒体理解

    private func aiUnderstandingSection(isMobile: Bool) -> some View {
        section("AI 媒体理解") {
            if !isMobile {
                field(
                    $aiWorker,
                    label: "本地 Worker 路径（可选）",
                    hint: "/Applications/Open Filmly.app/.../ai-worker",
                    identifier: "config_ai_worker_path"
                )
                field(
                    $aiModelDirectory,
                    label: "本地模型目录（可选）",
                    hint: "/Users/你/Models",
                    identifier: "config_ai_model_directory"
                )
                field($aiModel, label: "默认模型", hint: "tiny", identifier: "config_ai_model")
                field($aiTargetLanguage, label: "字幕目标语言", hint: "zh-CN", identifier: "config_ai_target_language")
                field(
                    $aiIndexDirectory,
                    label: "AI 索引目录（可选）",
                    hint: "留空使用应用支持目录",
                    identifier: "config_ai_index_directory"
                )
            }
            toggleRow(
                title: "允许云端处理文本片段",
                subtitle: "默认关闭；不会自动上传视频文件",
                isOn: $aiAllowRemoteText,
                identifier: "config_ai_remote_text_switch"
            )
            toggleRow(
                title: "记录本地观看记忆",
                subtitle: "用于观看回顾和本地推荐；关闭后不再写入观看事件",
                isOn: $aiMemoryEnabled,
                identifier: "config_ai_memory_switch"
            )
            Text("AI 索引与媒体库数据库分开保存，删除或重建 AI 索引不会影响媒体、收藏和播放进度。")
                .font(.system(size: 12))
                .smcMetrics(12, height: 1.45)
                .foregroundStyle(t.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
                .padding(.bottom, 10)
            FilmlyButton(
                saving ? "保存中…" : "保存 AI 设置",
                systemImage: "sparkles",
                variant: .secondary,
                isLoading: saving
            ) {
                Task { await save() }
            }
            .accessibilityIdentifier("config_save_ai_button")
            #if os(macOS)
            FilmlyButton(
                aiWorking ? "AI 转录中…" : "选择视频生成 AI 字幕",
                systemImage: "captions.bubble",
                variant: .secondary,
                isLoading: aiWorking
            ) {
                generateAiSubtitle()
            }
            .accessibilityIdentifier("config_generate_ai_subtitle_button")
            .padding(.top, 10)
            #endif
        }
    }

    // MARK: 缓存管理

    private var cacheSection: some View {
        section("缓存管理") {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("清除海报缓存")
                        .font(.system(size: 15, weight: .medium))
                        .smcMetrics(15)
                        .foregroundStyle(t.textPrimary)
                    Text("删除本地缓存的海报图片，下次将重新下载")
                        .font(.system(size: 12))
                        .smcMetrics(12)
                        .foregroundStyle(t.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                FilmlyButton(
                    clearingCache ? "清除中…" : "清除",
                    variant: .secondary,
                    isLoading: clearingCache
                ) {
                    Task { await clearImageCache() }
                }
                .accessibilityIdentifier("config_clear_cache_button")
            }
        }
    }

    // MARK: 数据迁移

    private var migrationSection: some View {
        section("数据迁移") {
            Text("覆盖安装不会自动复制其他设备的数据。导出数据库后，可通过 AirDrop、文件共享或“文件”App 放到另一台设备再导入。导入前会自动备份当前设备数据。")
                .font(.system(size: 12))
                .smcMetrics(12, height: 1.5)
                .foregroundStyle(t.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)
            FilmlyButton(
                transferring ? "处理中…" : "导入数据库",
                systemImage: "arrow.down.to.line",
                variant: .secondary,
                isLoading: transferring
            ) {
                beginImport()
            }
            .accessibilityIdentifier("config_import_database_button")
            FilmlyButton(
                transferring ? "处理中…" : "导出数据库",
                systemImage: "arrow.up.to.line",
                variant: .secondary,
                isLoading: transferring
            ) {
                Task { await beginExport() }
            }
            .accessibilityIdentifier("config_export_database_button")
            .padding(.top, 10)
        }
    }

    // MARK: 诊断与错误上报

    private var diagnosticsSection: some View {
        section("诊断与错误上报") {
            toggleRow(
                title: "自动上报崩溃与卡顿 (Sentry)",
                subtitle: "仅上报匿名崩溃堆栈、主线程卡顿与错误摘要，自动脱敏凭据",
                isOn: $crashReportingEnabled,
                identifier: "config_crash_reporting_switch"
            )
            field(
                $sentryDsn,
                label: "Sentry DSN（可选）",
                hint: "留空时回退环境变量或构建默认配置",
                identifier: "config_sentry_dsn"
            )
        }
    }

    // MARK: 法律与关于

    private var aboutAndLegalSection: some View {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0.0"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "5"
        return section("关于与合规") {
            VStack(spacing: 0) {
                legalLinkRow(icon: "hand.raised", title: "隐私政策", url: "https://filmly.doctoroyy.net/privacy")
                dividerHairline
                legalLinkRow(icon: "doc.text", title: "使用条款与 EULA", url: "https://filmly.doctoroyy.net/terms")
                dividerHairline
                legalLinkRow(icon: "questionmark.circle", title: "技术支持", url: "https://filmly.doctoroyy.net/support")
                dividerHairline
                Button {
                    exportDiagnosticsArchive()
                } label: {
                    HStack(spacing: 12) {
                        FilmlyIcon("ladybug", size: 15)
                            .foregroundStyle(t.textSecondary)
                        Text(exportingDiagnostics ? "正在打包诊断日志…" : "导出诊断日志")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(t.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if exportingDiagnostics {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            SmcChevron(size: 16)
                        }
                    }
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(exportingDiagnostics)
                .accessibilityIdentifier("config_export_diagnostics_button")
                dividerHairline
                Button {
                    showOpenSourceSheet = true
                } label: {
                    HStack(spacing: 12) {
                        FilmlyIcon("chevron.left.forwardslash.chevron.right", size: 15)
                            .foregroundStyle(t.textSecondary)
                        Text("开源组件许可 (VLCKit / LibVLC)")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(t.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SmcChevron(size: 16)
                    }
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                dividerHairline
                HStack {
                    Text("应用版本")
                        .font(.system(size: 13.5))
                        .foregroundStyle(t.textSecondary)
                    Spacer()
                    Text("v\(shortVersion) (\(buildNumber))")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(t.textMuted)
                }
                .padding(.top, 11)
            }
        }
    }

    private var dividerHairline: some View {
        Rectangle().fill(t.divider).frame(height: 0.5)
    }

    private func exportDiagnosticsArchive() {
        guard !exportingDiagnostics else { return }
        exportingDiagnostics = true
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try FilmlyLog.exportArchive()
                }.value
                FilmlyLog.info(.app, "用户触发导出诊断日志", ["file": url.lastPathComponent])
                diagnosticsShareItem = DiagnosticsArchiveItem(url: url)
            } catch {
                FilmlyLog.warning(.app, "导出诊断日志失败", ["error": error.localizedDescription])
                appState.showToast("导出诊断日志失败：\(error.localizedDescription)")
            }
            exportingDiagnostics = false
        }
    }

    private func legalLinkRow(icon: String, title: String, url: String) -> some View {
        Button {
            if let parsed = URL(string: url) { openURL(parsed) }
        } label: {
            HStack(spacing: 12) {
                FilmlyIcon(icon, size: 15)
                    .foregroundStyle(t.textSecondary)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(t.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SmcChevron(size: 16)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    #if os(macOS)
    private func pickDesktopFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "添加目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let msg = await appState.sourcesAddLocalFolder(url)
            folders = appState.config.selectedFolders.joined(separator: "\n")
            appState.showToast(msg)
        }
    }
    #endif

    private func removeDesktopFolder(_ path: String) {
        let remaining = parsedFolders.filter { $0 != path }
        folders = remaining.joined(separator: "\n")
        Task {
            await appState.sourcesRemoveLocalFolder(path)
            appState.showToast("已移除目录")
        }
    }

    // MARK: 表单行

    private func field(
        _ text: Binding<String>,
        label: String,
        hint: String = "",
        obscure: Binding<Bool>? = nil,
        lines: Int = 1,
        identifier: String? = nil
    ) -> some View {
        SmcTextField(
            label: label,
            text: text,
            hint: hint,
            isSecure: obscure?.wrappedValue ?? false,
            lines: lines,
            identifier: identifier
        ) {
            if let obscure {
                // Material `IconButton`：48×48 点击区，图标 19。
                Button {
                    obscure.wrappedValue.toggle()
                } label: {
                    FilmlyIcon(obscure.wrappedValue ? "eye.fill" : "eye.slash.fill", size: 19)
                        .foregroundStyle(t.textMuted)
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(obscure.wrappedValue ? "显示" : "隐藏")
            }
        }
        .padding(.bottom, 14)
    }

    private func toggleRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        identifier: String
    ) -> some View {
        FilmlySwitchTile(
            title: title,
            subtitle: subtitle,
            isOn: isOn,
            padding: EdgeInsets(top: 0, leading: 0, bottom: 14, trailing: 0)
        )
        .accessibilityIdentifier(identifier)
    }

    // MARK: 取值 / 组装

    private func fillIfNeeded() {
        guard !filled, appState.isReady else { return }
        let c = appState.config
        host = c.smbHost
        username = c.smbUsername
        password = c.smbPassword
        domain = c.smbDomain
        share = c.smbShare
        tmdb = c.tmdbApiKey
        tmdbApiBaseUrl = c.tmdbApiBaseUrl
        tmdbImageBaseUrl = c.tmdbImageBaseUrl
        folders = c.selectedFolders.joined(separator: "\n")
        aiWorker = c.aiWorkerPath
        aiModelDirectory = c.aiModelDirectory
        aiIndexDirectory = c.aiIndexDirectory
        aiModel = c.aiModel
        aiTargetLanguage = c.aiTargetLanguage
        aiAllowRemoteText = c.aiAllowRemoteText
        aiMemoryEnabled = c.aiMemoryEnabled
        autoScan = c.autoScanOnStartup
        crashReportingEnabled = c.crashReportingEnabled
        sentryDsn = c.sentryDsn
        filled = true
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 以当前已持久化的配置为底（保留主题、AI 服务商、文件来源等本页不编辑的字段），覆盖表单字段。
    private func buildConfig() -> AppConfig {
        var next = appState.config
        let user = Self.trimmed(username)
        next.smbHost = Self.trimmed(host)
        next.smbUsername = user.isEmpty ? "guest" : user
        next.smbPassword = password
        next.smbDomain = Self.trimmed(domain)
        next.smbShare = Self.trimmed(share)
        next.tmdbApiKey = Self.trimmed(tmdb)
        next.tmdbApiBaseUrl = Self.trimmed(tmdbApiBaseUrl)
        next.tmdbImageBaseUrl = Self.trimmed(tmdbImageBaseUrl)
        next.aiAllowRemoteText = aiAllowRemoteText
        next.aiMemoryEnabled = aiMemoryEnabled
        next.autoScanOnStartup = autoScan
        next.crashReportingEnabled = crashReportingEnabled
        next.sentryDsn = Self.trimmed(sentryDsn)
        // 扫描目录与本地 Worker 相关字段只在桌面端可编辑；移动端保持已存值不动。
        if !SmcMetrics.isMobile {
            next.selectedFolders = folders
                .split(whereSeparator: \.isNewline)
                .map { Self.trimmed(String($0)) }
                .filter { !$0.isEmpty }
            next.aiWorkerPath = Self.trimmed(aiWorker)
            next.aiModelDirectory = Self.trimmed(aiModelDirectory)
            next.aiIndexDirectory = Self.trimmed(aiIndexDirectory)
            let model = Self.trimmed(aiModel)
            next.aiModel = model.isEmpty ? "tiny" : model
            let language = Self.trimmed(aiTargetLanguage)
            next.aiTargetLanguage = language.isEmpty ? "zh-CN" : language
        }
        return next
    }

    // MARK: 动作

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await appState.configSave(buildConfig())
            appState.showToast("设置已保存")
        } catch {
            appState.showToast("保存失败：\(error.localizedDescription)")
        }
    }

    private func scanLibrary() async {
        guard !scanning else { return }
        let config = buildConfig()
        if config.selectedFolders.isEmpty {
            appState.showToast("请先填写至少一个扫描目录")
            return
        }
        scanning = true
        defer { scanning = false }
        do {
            let message = try await appState.configScanLibrary(config)
            appState.showToast(message)
        } catch {
            appState.showToast("扫描失败：\(error.localizedDescription)")
        }
    }

    private func clearImageCache() async {
        guard !clearingCache else { return }
        clearingCache = true
        defer { clearingCache = false }
        await appState.configClearImageCache()
        appState.showToast("海报缓存已清除")
    }

    #if os(macOS)
    private func generateAiSubtitle() {
        guard !aiWorking else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["mkv", "mp4", "mov", "m4v", "avi", "webm", "ts", "m2ts"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.message = "视频文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if Self.trimmed(appState.config.aiWorkerPath).isEmpty {
            appState.showToast("请先填写本地 Worker 路径")
            return
        }
        aiWorking = true
        Task {
            defer { aiWorking = false }
            do {
                let message = try await appState.configGenerateAiSubtitle(videoPath: url.path)
                appState.showToast(message)
            } catch {
                appState.showToast("AI 转录失败：\(error.localizedDescription)")
            }
        }
    }
    #endif

    // MARK: 数据迁移动作

    private func discardExportSnapshot() {
        if let document = exportDocument {
            try? FileManager.default.removeItem(at: document.url.deletingLastPathComponent())
        }
        exportDocument = nil
    }

    private func beginExport() async {
        guard !transferring else { return }
        transferring = true
        defer { transferring = false }
        // 上一次导出若在保存面板里被取消，临时快照还留着：先清掉。
        discardExportSnapshot()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_export_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent("open_filmly-backup.sqlite")
            _ = try await appState.configExportDatabase(toPath: target.path)
            exportDocument = ConfigDatabaseDocument(url: target)
            // 快照已备好，交给系统保存面板选择位置并写出。
            showExportPicker = true
        } catch {
            try? FileManager.default.removeItem(at: directory)
            appState.showToast("导出失败：\(error.localizedDescription)")
        }
    }

    private func handleExportCompletion(_ result: Result<URL, Error>) {
        discardExportSnapshot()
        switch result {
        case .success(let url):
            appState.showToast("已导出数据库：\(url.lastPathComponent)")
        case .failure(let error):
            // 用户在保存面板里点了取消：与 Flutter 一致，静默结束。
            if (error as? CocoaError)?.code == .userCancelled { return }
            appState.showToast("导出失败：\(error.localizedDescription)")
        }
    }

    private func consumePendingDatabaseImportIfNeeded() {
        guard appState.isReady, appState.pendingOpenDatabaseImport else { return }
        appState.pendingOpenDatabaseImport = false
        beginImport()
    }

    private func beginImport() {
        guard !transferring else { return }
        if let staged = appState.configStagedMigrationPath() {
            pendingImport = PendingImport(
                path: staged,
                displayName: URL(fileURLWithPath: staged).lastPathComponent,
                isStaged: true
            )
        } else {
            showImportPicker = true
        }
    }

    private func handleImportSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            appState.showToast("导入失败：\(error.localizedDescription)")
        case .success(let urls):
            guard let url = urls.first else { return }
            // 选中的文件在沙盒外：趁安全作用域有效先拷到临时目录，再让 SQLite 只读打开副本。
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("filmly_import_\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let copy = directory.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
                pendingImport = PendingImport(path: copy.path, displayName: url.lastPathComponent, isStaged: false)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                appState.showToast("导入失败：\(error.localizedDescription)")
            }
        }
    }

    private func cleanupTemporaryImport(_ pending: PendingImport) {
        guard !pending.isStaged else { return }
        try? FileManager.default.removeItem(
            at: URL(fileURLWithPath: pending.path).deletingLastPathComponent()
        )
    }

    private func cancelPendingImport() {
        if let pending = pendingImport { cleanupTemporaryImport(pending) }
        pendingImport = nil
    }

    private func runImport(_ pending: PendingImport) async {
        guard !transferring else { return }
        transferring = true
        pendingImport = nil
        defer {
            cleanupTemporaryImport(pending)
            transferring = false
        }
        do {
            let result = try await appState.configImportDatabase(fromPath: pending.path, isStaged: pending.isStaged)
            // 导入会带来对方设备的配置：用最新配置重新填充表单。
            filled = false
            fillIfNeeded()
            appState.showToast(
                "导入完成：媒体 \(result.mediaRows) 条，剧集 \(result.episodeRows) 条；当前数据备份已保存在 App 文档目录。"
            )
        } catch {
            appState.showToast("导入失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 设置页：AI 服务入口行

/// 「AI 服务与模型」入口：36×36 强调色图标槽 + 标题 + 状态点与当前模型 + 箭头。
private struct ConfigAiServiceEntry: View {
    @Environment(\.filmlyTokens) private var t

    let statusText: String
    let isConfigured: Bool
    let onTap: () -> Void

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: onTap) {
            HStack(spacing: 0) {
                FilmlyIcon("sparkles", size: 19)
                    .foregroundStyle(t.iconPlateAccentFg)
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(t.iconPlateAccentBg)
                    )
                    .padding(.trailing, 12)

                VStack(alignment: .leading, spacing: 3) {
                    Text("AI 服务与模型")
                        .font(.system(size: 15, weight: .semibold))
                        .smcMetrics(15)
                        .foregroundStyle(t.textPrimary)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isConfigured ? t.success : t.textMuted)
                            .frame(width: 6, height: 6)
                        Text(statusText)
                            .font(.system(size: 12.5))
                            .smcMetrics(12.5)
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                SmcChevron(size: 20)
                    .padding(.leading, 8)
            }
            .padding(.vertical, 4)
            .background(shape.fill(hovered ? t.surface2.opacity(0.55) : Color.clear))
            .contentShape(shape)
            .animation(.easeOut(duration: 0.14), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

// MARK: - 设置页：导入确认对话框

/// 「导入媒体库数据？」确认对话框（对应 Flutter 自定义样式的 `AlertDialog`）：
/// surface1 底、圆角 18、0.6px 描边；黑色 54% 遮罩，点遮罩等同取消。
private struct ConfigImportConfirmDialog: View {
    @Environment(\.filmlyTokens) private var t

    let pending: ConfigView.PendingImport
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ZStack {
            Color.black.opacity(0.54)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onCancel)

            VStack(alignment: .leading, spacing: 0) {
                Text("导入媒体库数据？")
                    .font(.system(size: 24, weight: .bold))
                    // AlertDialog 标题继承 M3 headlineSmall：24 / 32、字距 0。
                    .smcMetrics(24, height: 1.33, tracking: 0)
                    .foregroundStyle(t.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                // verbatim：文件名里的下划线 / 星号不应被当作 Markdown 解析。
                Text(
                    verbatim: pending.isStaged
                        ? "检测到从电脑放入的 Open Filmly 数据库，将合并导入当前设备。当前数据不会被删除。"
                        : "将把 \(pending.displayName) 合并到当前设备。当前数据不会被删除，同一媒体的收藏会保留，播放进度取较新的记录。"
                )
                .font(.system(size: 13.5))
                .smcMetrics(13.5)
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    FilmlyButton("取消", variant: .ghost, height: 36, horizontalPadding: 14, action: onCancel)
                        .accessibilityIdentifier("config_import_cancel_button")
                    FilmlyButton("开始导入", variant: .primary, height: 36, horizontalPadding: 16, action: onConfirm)
                        .accessibilityIdentifier("config_import_confirm_button")
                }
                .padding(.top, 24)
            }
            .padding(24)
            .frame(minWidth: 280, maxWidth: 560, alignment: .leading)
            .background(shape.fill(t.surface1))
            .overlay(shape.strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
            .shadow(color: Color.black.opacity(0.3), radius: 24, x: 0, y: 12)
            .padding(.horizontal, 40)
            .padding(.vertical, 24)
            .accessibilityAddTraits(.isModal)
        }
    }
}

// MARK: - 设置页：数据库导出文档

/// 交给系统保存面板写出的 SQLite 快照（内容来自已导出到临时目录的文件）。
struct ConfigDatabaseDocument: FileDocument {
    static let sqliteType = UTType(filenameExtension: "sqlite") ?? .data
    static let importableTypes: [UTType] = {
        var types: [UTType] = [sqliteType]
        if let db = UTType(filenameExtension: "db"), !types.contains(db) { types.append(db) }
        if !types.contains(.database) { types.append(.database) }
        return types
    }()

    static var readableContentTypes: [UTType] { [sqliteType] }

    let url: URL

    init(url: URL) {
        self.url = url
    }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: .immediate)
    }
}

// MARK: - 开源许可说明弹窗

private struct OpenSourceLicensesSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("开源组件与许可声明")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                    Spacer()
                    FilmlyCircleButton(systemName: "xmark", size: 32, iconSize: 13) {
                        dismiss()
                    }
                }

                licenseCard(
                    title: "MobileVLCKit / VLCKit / LibVLC / FFmpeg",
                    license: "LGPL v2.1 or later",
                    detail: "Open Filmly 通过动态链接库集成上述媒体引擎。依据 LGPL 协议，您可从 VideoLAN 官方仓库获取完整对应源码：https://code.videolan.org/videolan/VLCKit"
                )
                licenseCard(
                    title: "Noto Sans SC (思源黑体)",
                    license: "SIL Open Font License 1.1",
                    detail: "用于嵌入式 CJK 字幕排版与无方块乱码渲染。"
                )
                licenseCard(
                    title: "SQLite",
                    license: "Public Domain",
                    detail: "用于设备本地高性能影视索引与断点记录存储。"
                )

                FilmlyButton("查看完整网页许可列表", systemImage: "arrow.up.right.square", variant: .secondary, fullWidth: true) {
                    if let url = URL(string: "https://filmly.doctoroyy.net/licenses") { openURL(url) }
                }
                .padding(.top, 4)
            }
            .padding(22)
        }
        .frame(minWidth: 320, minHeight: 360)
        .background(t.canvas.ignoresSafeArea())
    }

    private func licenseCard(title: String, license: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(t.textPrimary)
                Spacer()
                Text(license)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(t.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(t.accentSoft))
            }
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.surface1))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
    }
}

private struct DiagnosticsArchiveItem: Identifiable {
    let id = UUID()
    let url: URL
}

#if os(iOS)
private struct DiagnosticsActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#elseif os(macOS)
private struct DiagnosticsExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.filmlyTokens) private var t

    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                FilmlyIcon("ladybug", size: 17)
                    .foregroundStyle(t.accent)
                Text("诊断日志已就绪")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(t.textSecondary)
            }

            Text(url.lastPathComponent)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(t.textSecondary)
                .lineLimit(2)

            HStack(spacing: 10) {
                ShareLink("分享诊断日志包", item: url)
                    .buttonStyle(.borderedProminent)
                FilmlyButton("在访达中显示", systemImage: "folder", variant: .secondary) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
        .padding(20)
        .frame(minWidth: 360)
        .background(t.canvas)
    }
}
#endif
