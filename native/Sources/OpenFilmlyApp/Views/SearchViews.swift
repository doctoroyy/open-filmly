import OpenFilmlyCore
import SwiftUI

// MARK: - 搜索页（对应 Flutter `lib/features/home/search_page.dart`）

/// 独立搜索页：单色标签探索 + 海报墙推荐；
/// 搜索态展示带 2:3 缩略海报与品牌评分徽标的结果列表。
public struct SearchAndAskView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @FocusState private var fieldFocused: Bool

    public init() {}

    private struct Shortcut: Identifiable {
        let label: String
        let icon: String
        let identifier: String?
        let open: @MainActor (AppState) -> Void
        var id: String { label }
    }

    /// 「快速探索」入口，顺序与 Flutter 一致；「问 Filmly」对应路由 `/ask` → `/agent?prompt=/find`。
    private static let shortcuts: [Shortcut] = [
        Shortcut(label: "电影", icon: "movieclapper", identifier: "search_shortcut_movie") { $0.shellPush(.shelfGrid(.movie)) },
        Shortcut(label: "电视剧", icon: "tv", identifier: "search_shortcut_tv") { $0.shellPush(.shelfGrid(.tv)) },
        Shortcut(label: "动漫", icon: "circle.circle", identifier: "search_shortcut_anime") { $0.shellPush(.shelfGrid(.anime)) },
        Shortcut(label: "纪录片", icon: "book", identifier: "search_shortcut_documentary") { $0.shellPush(.shelfGrid(.documentary)) },
        Shortcut(label: "问 Filmly", icon: "sparkles", identifier: "search_mode_picker_ask") { $0.openAskFilmly() },
    ]

    private var trimmedQuery: String {
        appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        @Bindable var state = appState
        let hPad = SmcMetrics.horizontalPadding
        let trimmed = trimmedQuery
        // 对应 `mediaSearchProvider(query)`：全库多词 AND 匹配，按入库时间倒序取前 24 条。
        let results = trimmed.isEmpty
            ? []
            : appState.librarySnapshot.browse(searchTerm: trimmed, sort: .recentlyAdded, limit: 24)

        VStack(alignment: .leading, spacing: 0) {
            Text("搜索")
                .font(.system(size: 30, weight: .heavy))
                .smcMetrics(30, tracking: -0.9)
                .foregroundStyle(t.textPrimary)
                .padding(EdgeInsets(top: 12, leading: hPad, bottom: 10, trailing: hPad))

            FilmlySearchField(
                text: $state.searchQuery,
                placeholder: "搜索影片、剧集、演员或简介…",
                focused: $fieldFocused,
                fieldIdentifier: "search_input_field"
            )
            .padding(EdgeInsets(top: 0, leading: hPad, bottom: 12, trailing: hPad))

            Group {
                if trimmed.isEmpty {
                    emptyBrowse(hPad: hPad)
                } else if results.isEmpty {
                    noResults(query: trimmed)
                } else {
                    resultsList(results, hPad: hPad)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(t.canvas.ignoresSafeArea())
        .smcExtendsUnderBottomSafeArea()
    }

    private func openMedia(_ media: Media) {
        fieldFocused = false
        appState.shellPush(.mediaDetail(media.id))
    }

    // MARK: 空查询：快速探索 + 最近入库

    private func emptyBrowse(hPad: CGFloat) -> some View {
        // 对应 `recentMediaProvider`（全库按入库时间倒序前 12 条），页面只展示前 9 条。
        let recent = Array(appState.librarySnapshot.recentlyAdded.prefix(9))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                FilmlySectionHeader("快速探索", style: .index, padding: EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
                SmcFlowLayout(spacing: 8, runSpacing: 8) {
                    ForEach(Self.shortcuts) { item in
                        shortcutChip(item)
                    }
                }

                if !recent.isEmpty {
                    FilmlySectionHeader("最近入库", style: .index, padding: EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                        .padding(.top, 22)

                    LazyVGrid(columns: recentColumns, alignment: .leading, spacing: 14) {
                        ForEach(recent) { media in
                            MediaPosterCard(media: media, identifierPrefix: "search_recent_") {
                                openMedia(media)
                            }
                        }
                    }
                } else {
                    Text("输入片名开始搜索")
                        .font(.system(size: 14))
                        .smcMetrics(14)
                        .foregroundStyle(t.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 72)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 4, leading: hPad, bottom: SmcMetrics.bottomClearance, trailing: hPad))
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder
    private func shortcutChip(_ item: Shortcut) -> some View {
        let chip = FilmlyChip(item.label, systemImage: item.icon) {
            FilmlyHaptics.selectionClick()
            fieldFocused = false
            item.open(appState)
        }
        if let identifier = item.identifier {
            chip.accessibilityIdentifier(identifier)
        } else {
            chip
        }
    }

    /// 「最近入库」网格：手机为固定 3 列（列距 12、行距 14，单元宽高比 0.54 ≈ 2:3 海报 + 两行文字）。
    /// Flutter 版在宽屏上仍是 3 列，海报会被放大到失真；宽屏（iPad 常规宽度 / macOS）改为自适应列宽。
    private var recentColumns: [GridItem] {
        if SmcMetrics.isMobile, horizontalSizeClass != .regular {
            return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3)
        }
        return [GridItem(.adaptive(minimum: 132, maximum: 176), spacing: 12, alignment: .top)]
    }

    // MARK: 无结果

    private func noResults(query: String) -> some View {
        VStack(spacing: 0) {
            FilmlyCard(radius: 20, padding: 18) {
                FilmlyIcon("exclamationmark.magnifyingglass", size: 28)
                    .foregroundStyle(t.textMuted)
            }
            // verbatim：用户输入里的 * 或 _ 不应被当作 Markdown 解析。
            Text(verbatim: "没有找到与「\(query)」匹配的内容")
                .font(.system(size: 14))
                .smcMetrics(14)
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
        }
        .padding(.horizontal, SmcMetrics.horizontalPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    // MARK: 结果列表

    private func resultsList(_ results: [Media], hPad: CGFloat) -> some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(results) { media in
                    SearchResultRow(media: media) { openMedia(media) }
                }
            }
            .padding(EdgeInsets(top: 4, leading: hPad, bottom: SmcMetrics.bottomClearance, trailing: hPad))
        }
        .scrollDismissesKeyboard(.interactively)
    }
}

/// 搜索结果行：44×64 缩略海报 + 片名 + 类型徽标 / 年份 / 评分 + 箭头。
private struct SearchResultRow: View {
    @Environment(\.filmlyTokens) private var t

    let media: Media
    let onTap: () -> Void

    var body: some View {
        let rating = MediaLibraryBrowser.formatRating(media.rating)
        FilmlyCard(radius: 14, padding: 10, onTap: onTap) {
            HStack(spacing: 0) {
                SearchMiniPoster(media: media)
                    .padding(.trailing, 12)

                VStack(alignment: .leading, spacing: 6) {
                    Text(media.title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .smcMetrics(15, tracking: -0.2)

                    SmcFlowLayout(spacing: 6, runSpacing: 4) {
                        SmcCompactBadge(label: media.type == .tv ? "电视剧" : "电影", accent: true)
                        if !media.year.isEmpty {
                            Text(media.year)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .smcMetrics(12)
                                .foregroundStyle(t.textSecondary)
                        }
                        if let rating, !rating.isEmpty {
                            HStack(spacing: 2) {
                                FilmlyIcon("star.fill", size: 13)
                                    .foregroundStyle(t.ratingGold)
                                Text(rating)
                                    .font(.system(size: 12, weight: .semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .smcMetrics(12)
                                    .foregroundStyle(t.textSecondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                SmcChevron(size: 20)
            }
        }
        .accessibilityIdentifier("search_result_\(media.id)")
    }
}

/// 结果行里的 44×64 缩略海报（圆角 8）。无海报 / 加载失败时为暗夜微渐变 + 类型图标。
private struct SearchMiniPoster: View {
    @Environment(AppState.self) private var appState

    let media: Media

    var body: some View {
        LibraryArtworkImage(
            candidates: [
                LibraryArtworkSource.resolve(
                    media.posterPath,
                    size: .w500,
                    imageBaseUrl: appState.config.tmdbImageBaseUrl
                ),
            ],
            // 与海报卡、详情页小海报共用同一档解码尺寸，命中同一份缓存。
            maxPixelSize: 600,
            placeholder: { placeholder },
            failure: { placeholder }
        )
        .frame(width: 44, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color(argb: 0xFF1A_1D28), Color(argb: 0xFF10_1218)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            FilmlyIcon(media.type == .tv ? "tv.fill" : "movieclapper.fill", size: 18)
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}

// MARK: - 「问 Filmly」页（对应 Flutter `lib/features/intelligence/ask_filmly_page.dart`）

/// 自然语言对白与场景语义检索页。
///
/// 接入 AI Pro 权益门控：未解锁时展示引导解锁卡片；
/// 已解锁后区分未配置模型与检索异常，并提供前往 AI 设置或一键重试。
///
/// 注：Flutter 路由里 `/ask`、`/ask-filmly` 会重定向到 `/agent?prompt=/find …`，
/// 各处「问 Filmly」入口都走 `appState.openAskFilmly()` 进入 Agent；本页与 Flutter 的
/// `AskFilmlyPage` 组件一一对应，供需要独立检索页的场景直接使用。
public struct AskFilmlyView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private let initialQuery: String?

    @State private var query = ""
    @State private var phase: Phase = .loaded([])
    @State private var retrySerial = 0
    @State private var didApplyInitialQuery = false
    @FocusState private var fieldFocused: Bool

    private enum Phase {
        case loading
        case loaded([LibraryQuickSearchResult])
        case failed(Error)
    }

    private struct SearchKey: Hashable {
        let query: String
        let unlocked: Bool
        let retry: Int
    }

    public init(initialQuery: String? = nil) {
        self.initialQuery = initialQuery
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isUnlocked: Bool { appState.entitlementStore.isEntitled }

    public var body: some View {
        let isMobile = SmcMetrics.isMobile
        let hPad = SmcMetrics.horizontalPadding
        let trimmed = trimmedQuery

        VStack(alignment: .leading, spacing: 0) {
            FilmlyPageHeader(title: "问 Filmly", onBack: { appState.shellGoBack() })

            Text("描述一个场景、对白、人物或主题，直接跳到影片中的对应时刻。")
                .font(.system(size: 14))
                .smcMetrics(14)
                .foregroundStyle(t.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .padding(.bottom, 18)

            if !isUnlocked {
                proGateView
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                if appState.configAiAccess == .notConfigured {
                    notConfiguredHint
                        .padding(.bottom, 12)
                }
                inputField
                    .padding(.bottom, 18)
                resultsView(query: trimmed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(EdgeInsets(top: isMobile ? 14 : 28, leading: hPad, bottom: 24, trailing: hPad))
        .frame(maxWidth: 860, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(t.canvas.ignoresSafeArea())
        .onAppear {
            if !didApplyInitialQuery {
                didApplyInitialQuery = true
                let initial = initialQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !initial.isEmpty { query = initial }
            }
            if isUnlocked { fieldFocused = true }
        }
        .task(id: SearchKey(query: trimmed, unlocked: isUnlocked, retry: retrySerial)) {
            await runSearch(trimmed)
        }
    }

    private func runSearch(_ trimmed: String) async {
        guard isUnlocked, !trimmed.isEmpty else {
            phase = .loaded([])
            return
        }
        phase = .loading
        // 连续输入时合并请求，避免每敲一个字都整库检索一遍。
        try? await Task.sleep(nanoseconds: 220_000_000)
        if Task.isCancelled { return }
        do {
            let items = try await appState.configAskFilmlySearch(trimmed)
            if Task.isCancelled { return }
            phase = .loaded(items)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error)
        }
    }

    // MARK: Pro 门控

    private var proGateView: some View {
        FilmlyCard(radius: 20, padding: 22, glowAccent: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    FilmlyIcon("sparkles", size: 20)
                        .foregroundStyle(t.accent)
                    Text("解锁 Filmly AI Pro")
                        .font(.system(size: 17, weight: .bold))
                        .smcMetrics(17)
                        .foregroundStyle(t.textPrimary)
                }
                Text("一次性买断即可启用自然语言场景检索、跨库对白精准定位与全套 Filmly Agent 工具。")
                    .font(.system(size: 13.5))
                    .smcMetrics(13.5, height: 1.5)
                    .foregroundStyle(t.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                FilmlyButton("解锁 AI Pro", variant: .accent, fullWidth: true) {
                    appState.presentAiProPaywall()
                }
                .accessibilityIdentifier("ask_filmly_unlock_pro_button")
                .padding(.top, 18)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: 440)
        .accessibilityIdentifier("ask_filmly_pro_gate")
    }

    // MARK: 未配置模型提示

    private var notConfiguredHint: some View {
        HStack(spacing: 10) {
            Text("尚未配置 AI 模型，当前使用本地语义索引检索；配置模型可启用更深入的自然语言理解。")
                .font(.system(size: 12.5))
                .smcMetrics(12.5, height: 1.4)
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                appState.shellPush(.aiSettings)
            } label: {
                Text("前往设置")
                    .font(.system(size: 12.5, weight: .semibold))
                    // 按钮文字继承 M3 labelLarge：行高 1.43、字距 0.1。
                    .smcMetrics(12.5, tracking: 0.1)
                    .foregroundStyle(t.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityIdentifier("ask_filmly_open_ai_settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .filmlyCardDecoration(radius: 12, withShadow: false)
        .accessibilityIdentifier("ask_filmly_not_configured_banner")
    }

    // MARK: 输入框

    private var inputField: some View {
        HStack(spacing: 0) {
            // Material `prefixIcon`：48 宽的图标位，图标 24。
            FilmlyIcon("sparkles", size: 24)
                .foregroundStyle(t.accent)
                .frame(width: 48)
            TextField(
                "",
                text: $query,
                prompt: Text("例如：找所有雨夜等待、纽约夜景或关于时间的对白")
                    .font(.system(size: 15))
                    .tracking(SmcTypography.inputTracking)
                    .foregroundStyle(t.textMuted)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .tracking(SmcTypography.inputTracking)
            .foregroundStyle(t.textPrimary)
            .tint(t.accent)
            // 输入文字行盒 16 × 1.5 = 24，加上下各 14 的内边距，输入框总高 52。
            .frame(minHeight: 16 * SmcTypography.inputHeight)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($fieldFocused)
            .onSubmit { retrySerial += 1 }
            .padding(.vertical, 14)
            .padding(.trailing, 14)
            .accessibilityIdentifier("ask_filmly_search_input")
        }
        .filmlyCardDecoration(radius: 16)
    }

    // MARK: 结果区

    @ViewBuilder
    private func resultsView(query: String) -> some View {
        switch phase {
        case .loading:
            VStack(spacing: 12) {
                FilmlyLoadingIndicator()
                Text("正在检索影视库与字幕索引…")
                    .font(.system(size: 13))
                    .smcMetrics(13)
                    .foregroundStyle(t.textMuted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        case .failed(let error):
            errorStateView(error)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        case .loaded(let items):
            if query.isEmpty {
                emptyQueryView
            } else if items.isEmpty {
                VStack(spacing: 10) {
                    Text("暂时没有找到匹配内容")
                        .font(.system(size: 13))
                        .smcMetrics(13)
                        .foregroundStyle(t.textSecondary)
                    FilmlyButton("去索引本地字幕旁车", variant: .ghost, height: 36) {
                        appState.shellPush(.intelligenceHub)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { item in
                            resultTile(item)
                        }
                    }
                    // 给卡片投影留出空间，避免被滚动容器裁掉。
                    .padding(.bottom, 12)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private static let examples = ["雨夜 长安", "宫崎骏", "关于时间的对白", "赛博朋克但不沉重"]

    private var emptyQueryView: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("输入自然语言开始搜索你的影视库")
                    .font(.system(size: 13))
                    .smcMetrics(13)
                    .foregroundStyle(t.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 28)

                SmcFlowLayout(spacing: 8, runSpacing: 8, alignment: .center) {
                    ForEach(Self.examples, id: \.self) { example in
                        FilmlyChip(example) { query = example }
                    }
                }
                .padding(.top, 18)

                FilmlyButton(
                    "还没有字幕结果？先建立媒体智能引擎索引",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    variant: .ghost,
                    height: 36
                ) {
                    appState.shellPush(.intelligenceHub)
                }
                .padding(.top, 22)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: 错误态

    private func errorStateView(_ error: Error) -> some View {
        var title = "搜索失败"
        var message = LlmHttpSupport.sanitizeErrorText(error.localizedDescription)
        var needsConfig = false

        if let llmError = error as? LlmException {
            message = llmError.message
            needsConfig = llmError.kind == .auth || llmError.kind == .notConfigured
            title = needsConfig ? "模型配置无效或未填写" : "模型服务暂不可用"
        } else if let urlError = error as? URLError, urlError.code == .timedOut {
            title = "请求超时"
            message = "连接超时，请检查网络或代理设置后重试。"
        } else if error is URLError {
            title = "网络连接异常"
            message = "无法连接到网络或模型服务，请检查网络后重试。"
        } else {
            let lower = message.lowercased()
            if lower.contains("api key") || lower.contains("not configured") || lower.contains("未配置") {
                title = "尚未配置 AI 服务"
                message = "请先在 AI 服务设置中填写有效的凭证或连接本地服务。"
                needsConfig = true
            } else if message.isEmpty {
                message = "检索发生异常，请稍后重试。"
            }
        }

        return FilmlyCard(radius: 18, padding: 20) {
            VStack(spacing: 0) {
                FilmlyIcon("exclamationmark.circle", size: 28)
                    .foregroundStyle(t.danger)
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .smcMetrics(16)
                    .foregroundStyle(t.textPrimary)
                    .padding(.top, 10)
                Text(message)
                    .font(.system(size: 13))
                    .smcMetrics(13, height: 1.45)
                    .foregroundStyle(t.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                SmcFlowLayout(spacing: 10, runSpacing: 8, alignment: .center) {
                    if needsConfig {
                        FilmlyButton("前往 AI 设置", variant: .accent) {
                            appState.shellPush(.aiSettings)
                        }
                        .accessibilityIdentifier("ask_filmly_error_settings_button")
                    }
                    FilmlyButton("重试", variant: needsConfig ? .secondary : .accent) {
                        retrySerial += 1
                    }
                    .accessibilityIdentifier("ask_filmly_error_retry_button")
                }
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 440)
        .accessibilityIdentifier("ask_filmly_error_card")
    }

    // MARK: 结果行

    private func resultTile(_ result: LibraryQuickSearchResult) -> some View {
        let timestamp = result.startMs.map(Self.formatTimestamp) ?? ""
        let footnote = ([result.reason] + (timestamp.isEmpty ? [] : [timestamp])).joined(separator: " · ")
        return FilmlyCard(radius: 16, padding: 16, onTap: {
            fieldFocused = false
            Task { await appState.configOpenAskResult(result) }
        }) {
            HStack(spacing: 0) {
                FilmlyIcon(result.isScene ? "play.circle" : "movieclapper", size: 30)
                    .foregroundStyle(t.accent)
                    .padding(.trailing, 14)

                VStack(alignment: .leading, spacing: 0) {
                    Text(result.title)
                        .font(.system(size: 13, weight: .bold))
                        .smcMetrics(13)
                        .foregroundStyle(t.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !result.snippet.isEmpty {
                        Text(result.snippet)
                            .font(.system(size: 13))
                            .smcMetrics(13)
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .padding(.top, 5)
                    }
                    Text(footnote)
                        .font(.system(size: 12))
                        .smcMetrics(12)
                        .foregroundStyle(t.textMuted)
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if result.isScene {
                    SmcChevron(size: 24)
                }
            }
        }
    }

    /// `HH:mm:ss`（小时不封顶）。
    private static func formatTimestamp(_ milliseconds: Int) -> String {
        let totalSeconds = max(0, milliseconds) / 1000
        return String(
            format: "%02d:%02d:%02d",
            totalSeconds / 3600,
            (totalSeconds / 60) % 60,
            totalSeconds % 60
        )
    }
}
