import OpenFilmlyCore
import SwiftUI

// MARK: - 命令面板状态

/// ⌘K 命令面板的状态与行为（对应 Flutter `_MediaCommandPaletteSheetState`）。
/// 搜索直接打开媒体库目的地；只有显式移交才会开启 Filmly 持久对话。
@MainActor
@Observable
final class ShellCommandPaletteModel {
    enum Action: Equatable {
        case openResult(LibraryQuickSearchResult)
        case askAll
        case continueConversation
    }

    enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
        case loaded([LibraryQuickSearchResult])
    }

    var query: String = "" {
        didSet {
            guard query != oldValue else { return }
            selectedIndex = 0
        }
    }

    var selectedIndex: Int = 0
    private(set) var phase: Phase = .idle
    private(set) var recent: [LibraryQuickSearchResult] = []

    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var service: LibraryQuickSearchService?

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func attach(_ appState: AppState) {
        self.appState = appState
    }

    /// 面板每次打开时重置输入并准备「最近」目的地。
    func prepareForPresentation() {
        query = ""
        selectedIndex = 0
        phase = .idle
        guard let appState else { return }
        recent = appState.shellRecentDestinations(limit: 3).map { media in
            let overview = media.overview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return LibraryQuickSearchResult(
                id: "recent-\(media.id)",
                title: media.title,
                snippet: overview.isEmpty ? (media.type == .tv ? "TV series" : "Movie") : overview,
                reason: "Recent destination",
                score: 1,
                mediaId: media.id,
                year: media.year.isEmpty ? nil : media.year
            )
        }
        if let mediaRepo = appState.mediaRepo, let store = appState.intelligenceStore {
            service = LibraryQuickSearchService(mediaRepository: mediaRepo, intelligenceStore: store)
        } else {
            service = nil
        }
    }

    // MARK: 条目

    /// 最多 5 条作品命中。
    var mediaMatches: [LibraryQuickSearchResult] {
        guard case .loaded(let items) = phase else { return [] }
        return Array(items.filter { !$0.isScene }.prefix(5))
    }

    /// 最多 5 条片段命中。
    var momentMatches: [LibraryQuickSearchResult] {
        guard case .loaded(let items) = phase else { return [] }
        return Array(items.filter(\.isScene).prefix(5))
    }

    /// 键盘可遍历的条目序列（顺序与界面一致）。
    var entries: [Action] {
        if trimmedQuery.isEmpty {
            return recent.map(Action.openResult) + [.continueConversation]
        }
        switch phase {
        case .idle, .loading:
            return []
        case .failed:
            return [.continueConversation]
        case .loaded(let items):
            if items.isEmpty {
                return [.askAll, .continueConversation]
            }
            return mediaMatches.map(Action.openResult)
                + momentMatches.map(Action.openResult)
                + [.continueConversation]
        }
    }

    var effectiveSelectedIndex: Int {
        let count = entries.count
        guard count > 0 else { return 0 }
        return min(max(0, selectedIndex), count - 1)
    }

    func moveSelection(_ delta: Int) {
        let count = entries.count
        guard count > 0 else { return }
        selectedIndex = (effectiveSelectedIndex + delta + count) % count
    }

    // MARK: 检索

    func runSearch() async {
        let term = trimmedQuery
        guard !term.isEmpty else {
            phase = .idle
            return
        }
        // 已有结果时保留旧列表直到新结果返回，避免逐键在加载圈与结果间跳动。
        if case .loaded = phase {} else { phase = .loading }
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard !Task.isCancelled else { return }
        guard let service else {
            phase = .failed("媒体库尚未就绪")
            return
        }
        do {
            // 片名命中走 `librarySnapshot`，与首页 / 全局搜索同一口径（同一剧集多来源已去重）。
            let mediaMatches = try await appState?.shellSearchMedia(term)
            let items = try await service.search(term, mediaMatches: mediaMatches)
            guard !Task.isCancelled, term == trimmedQuery else { return }
            phase = .loaded(items)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: 行为

    func close() {
        appState?.showCommandPalette = false
    }

    /// 回车：打开当前选中条目；没有条目时，空查询进入 Agent，否则交给问 Filmly。
    func activateSelected() {
        guard let appState, appState.showCommandPalette else { return }
        let items = entries
        guard !items.isEmpty else {
            if trimmedQuery.isEmpty { openAgent() } else { openAskFilmly() }
            return
        }
        activate(items[effectiveSelectedIndex])
    }

    func activate(_ action: Action) {
        switch action {
        case .openResult(let result): openResult(result)
        case .askAll: openAskFilmly()
        case .continueConversation: openAgent()
        }
    }

    func openResult(_ result: LibraryQuickSearchResult) {
        guard let appState, appState.showCommandPalette else { return }
        close()
        if result.isScene, let mediaId = result.mediaId, let startMs = result.startMs {
            let episodeId = result.episodeId
            Task { @MainActor in
                var media = appState.allMedia.first { $0.id == mediaId }
                if media == nil {
                    media = try? await appState.mediaRepo?.findById(mediaId)
                }
                guard let media else { return }
                var episode: Episode?
                if let episodeId {
                    episode = try? await appState.episodeRepo?.findById(episodeId)
                }
                appState.openPlayer(media: media, episode: episode, offsetMs: startMs)
            }
            return
        }
        if let mediaId = result.mediaId {
            appState.shellPush(.mediaDetail(mediaId))
        }
    }

    /// 「Continue in Filmly」/ ⇧↵：携带当前输入进入 Filmly Agent（未解锁先弹付费墙）。
    func openAgent() {
        guard let appState, appState.showCommandPalette else { return }
        let prompt = trimmedQuery
        close()
        appState.requireAiPro {
            appState.openAgent(prompt: prompt.isEmpty ? nil : prompt)
        }
    }

    /// 「Search all in Ask Filmly」：等价 `/ask?q=`，重定向为 Agent 的 `/find` 指令。
    func openAskFilmly() {
        guard let appState, appState.showCommandPalette else { return }
        let term = trimmedQuery
        close()
        appState.requireAiPro {
            appState.openAskFilmly(query: term)
        }
    }
}

// MARK: - 命令面板视图

/// ⌘K 命令面板（桌面优先）。
///
/// 对应 Flutter `lib/widgets/media_command_palette.dart`：34% 黑色遮罩；面板距顶 12% 屏高、
/// 左右 20、底 24，最大 720×640，圆角 16 浮层装饰；180ms easeOutCubic 淡入 + 自顶部 0.985 缩放。
/// ↑↓ 切换、↵ 打开、⇧↵ 继续对话、Esc / ⌘K 关闭。
struct ShellCommandPaletteView: View {
    @Environment(\.filmlyTokens) private var t
    @Bindable var model: ShellCommandPaletteModel

    @FocusState private var fieldFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let topInset = geo.size.height * 0.12
            let available = geo.size.height - topInset - 24
            VStack(spacing: 0) {
                inputBar
                divider
                content
                divider
                footer
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .filmlyFloatingDecoration(radius: 16, color: t.surface1)
            .frame(maxWidth: 720)
            .frame(maxHeight: max(220, min(640, available)), alignment: .top)
            .accessibilityIdentifier("media_command_palette")
            .padding(EdgeInsets(top: topInset, leading: 20, bottom: 24, trailing: 20))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container, edges: .top)
        .task(id: model.trimmedQuery) { await model.runSearch() }
        .onAppear {
            // 浮层插入视图树后的下一帧再聚焦，避免首帧聚焦请求被丢弃。
            fieldFocused = true
            DispatchQueue.main.async { fieldFocused = true }
        }
        #if os(macOS)
        .onExitCommand { model.close() }
        #endif
    }

    private var divider: some View {
        Rectangle()
            .fill(t.divider)
            .frame(height: 0.5)
            .padding(.vertical, 0.25)
    }

    // MARK: 输入栏

    private var inputBar: some View {
        HStack(spacing: 0) {
            FilmlyIcon("magnifyingglass", size: 20)
                .foregroundStyle(t.textMuted)
                .padding(.trailing, 12)
            TextField(
                "",
                text: $model.query,
                prompt: Text("Search your library")
                    .font(.system(size: 17))
                    .kerning(-0.2)
                    .foregroundStyle(t.textMuted)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 17, weight: .medium))
            .kerning(-0.2)
            .foregroundStyle(t.textPrimary)
            .tint(t.accent)
            .autocorrectionDisabled()
            .focused($fieldFocused)
            .onSubmit { model.activateSelected() }
            .onKeyPress(.escape) {
                model.close()
                return .handled
            }
            .onKeyPress(.downArrow) {
                guard !model.entries.isEmpty else { return .ignored }
                model.moveSelection(1)
                return .handled
            }
            .onKeyPress(.upArrow) {
                guard !model.entries.isEmpty else { return .ignored }
                model.moveSelection(-1)
                return .handled
            }
            .onKeyPress(keys: [.return], phases: .down) { press in
                if press.modifiers.contains(.shift) {
                    model.openAgent()
                } else {
                    model.activateSelected()
                }
                return .handled
            }
            .accessibilityIdentifier("media_command_palette_field")

            if model.query.isEmpty {
                ShellKeyHint(label: "ESC")
                    .padding(.leading, 8)
            } else {
                ShellOverlayIconButton(systemName: "xmark", iconSize: 19, tooltip: "Clear") {
                    model.query = ""
                    fieldFocused = true
                }
                .frame(height: 24)
            }
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 15, trailing: 14))
    }

    // MARK: 主体

    @ViewBuilder
    private var content: some View {
        if model.trimmedQuery.isEmpty {
            emptyState
        } else {
            switch model.phase {
            case .idle, .loading:
                FilmlySpinner(size: 36, lineWidth: 2, color: t.accent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 230)
            case .failed(let message):
                notice(
                    icon: "icloud.slash",
                    title: "Search is temporarily unavailable",
                    detail: message
                )
            case .loaded(let items):
                if items.isEmpty {
                    scrollable { noMatches }
                } else {
                    scrollable { matches }
                }
            }
        }
    }

    /// 内容少时随内容收缩，超出最大高度后滚动；键盘切换时保持选中行可见。
    private func scrollable<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        let stack = VStack(alignment: .leading, spacing: 0) { inner() }
            .padding(EdgeInsets(top: 14, leading: 18, bottom: 12, trailing: 18))
            .frame(maxWidth: .infinity, alignment: .leading)
        return ViewThatFits(in: .vertical) {
            stack
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) { stack }
                    .onChange(of: model.selectedIndex) { _, _ in
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(model.effectiveSelectedIndex, anchor: .center)
                        }
                    }
            }
        }
    }

    private var emptyState: some View {
        let selected = model.effectiveSelectedIndex
        return VStack(alignment: .leading, spacing: 0) {
            ShellSectionLabel("SEARCH YOUR LIBRARY")
            Text("Type a title, a person, a line, or the moment you remember.")
                .filmlyText(size: 13, lineHeight: 1.45)
                .foregroundStyle(t.textSecondary)
                .padding(.top, 9)
            Text("e.g. 唐朝诡事录 · 雨夜 长安 · 宫崎骏")
                .filmlyText(size: 12)
                .foregroundStyle(t.textMuted.opacity(0.9))
                .padding(.top, 10)

            if !model.recent.isEmpty {
                ShellSectionLabel("RECENT")
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                ForEach(Array(model.recent.enumerated()), id: \.element.id) { index, result in
                    resultRow(result, resultIndex: index, selected: index == selected)
                }
            }

            commandRow(
                identifier: "media_command_palette_continue_conversation",
                icon: "arrow.up.right",
                title: "Continue in Filmly",
                subtitle: "Use a durable conversation for a question or a safe plan",
                outcome: "Ask",
                selected: model.recent.count == selected
            ) {
                model.openAgent()
            }
            .padding(.top, 12)
        }
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var noMatches: some View {
        let selected = model.effectiveSelectedIndex
        ShellSectionLabel("NO LOCAL MATCHES")
        Text("Try a title, a person, or describe a moment you remember.")
            .filmlyText(size: 13, lineHeight: 1.4)
            .foregroundStyle(t.textSecondary)
            .padding(.top, 10)
        ShellSectionLabel("ASK")
            .padding(.top, 14)
            .padding(.bottom, 6)
        commandRow(
            identifier: "media_command_palette_ask_all",
            icon: "sparkle.magnifyingglass",
            title: "Search all in Ask Filmly",
            subtitle: "Open the full search workspace with this query",
            outcome: "Open",
            selected: selected == 0
        ) {
            model.openAskFilmly()
        }
        .id(0)
        commandRow(
            identifier: "media_command_palette_continue_conversation",
            icon: "bubble.left.and.bubble.right",
            title: "Continue in Filmly",
            subtitle: "Ask a follow-up or prepare a safe plan",
            outcome: "Ask",
            selected: selected == 1
        ) {
            model.openAgent()
        }
        .id(1)
    }

    @ViewBuilder
    private var matches: some View {
        let selected = model.effectiveSelectedIndex
        let media = model.mediaMatches
        let moments = model.momentMatches

        if !media.isEmpty {
            ShellSectionLabel("BEST MATCH")
                .padding(.bottom, 6)
            ForEach(Array(media.enumerated()), id: \.element.id) { index, result in
                resultRow(result, resultIndex: index, selected: index == selected)
                    .id(index)
            }
        }

        if !moments.isEmpty {
            ShellSectionLabel("MOMENTS")
                .padding(.top, media.isEmpty ? 0 : 10)
                .padding(.bottom, 6)
            ForEach(Array(moments.enumerated()), id: \.element.id) { offset, result in
                let index = media.count + offset
                resultRow(result, resultIndex: index, selected: index == selected)
                    .id(index)
            }
        }

        ShellSectionLabel("ASK")
            .padding(.top, 10)
            .padding(.bottom, 6)
        commandRow(
            identifier: "media_command_palette_continue_conversation",
            icon: "bubble.left.and.bubble.right",
            title: "Continue in Filmly",
            subtitle: "Ask a follow-up or prepare a safe plan",
            outcome: "Ask",
            selected: media.count + moments.count == selected
        ) {
            model.openAgent()
        }
        .id(media.count + moments.count)
    }

    // MARK: 行

    private func resultRow(_ result: LibraryQuickSearchResult, resultIndex: Int, selected: Bool) -> some View {
        let outcome: String = {
            guard result.isScene else { return "Open" }
            guard let startMs = result.startMs else { return "Play" }
            return "Play \(ShellFormat.timestamp(milliseconds: startMs))"
        }()
        return ShellPaletteRow(selected: selected) {
            model.openResult(result)
        } label: {
            HStack(spacing: 0) {
                FilmlyIcon(result.isScene ? "play.fill" : "movieclapper", size: result.isScene ? 20 : 24)
                    .foregroundStyle(result.isScene ? t.accent : t.textSecondary)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(result.isScene ? t.accentSoft : t.surface2)
                    )
                    .padding(.trailing, 12)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(result.title)
                            .filmlyText(size: 13, weight: .semibold)
                            .foregroundStyle(t.textPrimary)
                            .lineLimit(1)
                        if let year = result.year, !year.isEmpty {
                            Text(year)
                                .filmlyText(size: 12)
                                .foregroundStyle(t.textMuted)
                                .layoutPriority(1)
                        }
                    }
                    if !result.snippet.isEmpty {
                        Text(result.snippet)
                            .filmlyText(size: 12)
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(1)
                            .padding(.top, 3)
                    }
                    Text(result.reason)
                        .filmlyText(size: 11)
                        .foregroundStyle(t.textMuted)
                        .padding(.top, 5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(outcome)
                    .filmlyText(size: 11, weight: .bold)
                    .monospacedDigit()
                    .foregroundStyle(result.isScene ? t.accent : t.textSecondary)
                    .padding(.leading, 10)
            }
        }
        .accessibilityIdentifier(
            selected ? "media_command_result_\(resultIndex)_selected" : "media_command_result_\(resultIndex)"
        )
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func commandRow(
        identifier: String,
        icon: String,
        title: String,
        subtitle: String,
        outcome: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        ShellPaletteRow(selected: selected, action: action) {
            HStack(spacing: 0) {
                FilmlyIcon(icon, size: 20)
                    .foregroundStyle(t.textSecondary)
                    .padding(.trailing, 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .filmlyText(size: 13, weight: .semibold)
                        .foregroundStyle(t.textPrimary)
                    Text(subtitle)
                        .filmlyText(size: 12)
                        .foregroundStyle(t.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(outcome)
                    .filmlyText(size: 11, weight: .bold)
                    .foregroundStyle(t.textSecondary)
            }
        }
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func notice(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 0) {
            FilmlyIcon(icon, size: 28)
                .foregroundStyle(t.textMuted)
            Text(title)
                .filmlyText(size: 13, weight: .semibold)
                .foregroundStyle(t.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
            Text(detail)
                .filmlyText(size: 12)
                .foregroundStyle(t.textMuted)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(.top, 5)
        }
        .padding(.horizontal, 42)
        .frame(maxWidth: .infinity)
        .frame(height: 220)
    }

    // MARK: 页脚

    private var footer: some View {
        HStack(spacing: 8) {
            ShellKeyHint(label: "↑↓ Navigate")
            ShellKeyHint(label: "↵ Open")
            ShellKeyHint(label: "⇧↵ Continue")
            Spacer(minLength: 8)
            ShellKeyHint(label: "Esc")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }
}

// MARK: - 子组件

/// 面板行容器：圆角 10，选中时 `accentSoft` 底 + 左侧 2px 强调色描边（120ms easeOut），悬停浅底。
private struct ShellPaletteRow<Label: View>: View {
    @Environment(\.filmlyTokens) private var t

    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: Label

    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            label
                .padding(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    shape
                        .fill(selected ? t.accentSoft : (hovered ? t.surface2.opacity(0.55) : Color.clear))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(selected ? t.accent : Color.clear)
                                .frame(width: 2)
                        }
                        .clipShape(shape)
                )
                .contentShape(shape)
                .animation(.easeOut(duration: 0.12), value: selected)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

private struct ShellSectionLabel: View {
    @Environment(\.filmlyTokens) private var t
    let label: String

    init(_ label: String) {
        self.label = label
    }

    var body: some View {
        Text(label)
            .filmlyText(size: 10, weight: .heavy, kerning: 1.05)
            .foregroundStyle(t.textMuted)
    }
}

/// 键位提示小标签：内边距 7×3、圆角 5、surface2 + 0.6px 描边、10pt w600。
struct ShellKeyHint: View {
    @Environment(\.filmlyTokens) private var t
    let label: String

    var body: some View {
        Text(label)
            .filmlyText(size: 10, weight: .semibold)
            .foregroundStyle(t.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(t.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
    }
}
