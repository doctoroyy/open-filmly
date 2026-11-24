import OpenFilmlyCore
import SwiftUI

// MARK: - 搜索与 Ask Filmly 语义问答

public struct SearchAndAskView: View {
    public enum Mode: String, CaseIterable, Identifiable {
        case keyword = "search"
        case askAi = "ask"
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .keyword: return "片库快搜"
            case .askAi: return "Ask Filmly 语义"
            }
        }
    }

    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var mode: Mode
    @State private var input: String = ""
    @State private var keywordResults: [Media] = []
    @State private var askResult: AskFilmlyResult?
    @State private var isQuerying = false

    public init(initialMode: Mode = .keyword) {
        self._mode = State(initialValue: initialMode)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode == .keyword ? "全局检索" : "Ask Filmly")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                    Text(mode == .keyword ? "FTS5 全文毫秒直查片名、年份、简介" : "结合字幕台词向量索引进行可引用溯源问答")
                        .font(.system(size: 12.5))
                        .foregroundStyle(t.textSecondary)
                }

                FilmlySegmentedControl(
                    options: Mode.allCases,
                    selection: $mode,
                    idPrefix: "search_mode_picker"
                ) { $0.label }

                searchInputBox

                if mode == .keyword {
                    keywordSection
                } else {
                    askSection
                }
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 108)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        .task(id: input) {
            await runKeywordLookup()
        }
    }

    private var searchInputBox: some View {
        FilmlyCard(radius: 14, padding: 12) {
            HStack(spacing: 10) {
                Image(systemName: mode == .keyword ? "magnifyingglass" : "sparkles")
                    .foregroundStyle(t.accent)
                TextField(
                    mode == .keyword ? "输入片名、导演、年份或简介…" : "提问：比如「谁控制香料」「记忆分离是什么剧情」",
                    text: $input
                )
                .textFieldStyle(.plain)
                .foregroundStyle(t.textPrimary)
                .accessibilityIdentifier("search_input_field")
                .onSubmit {
                    if mode == .askAi {
                        Task { await runAskQuery() }
                    }
                }
                if !input.isEmpty {
                    Button {
                        input = ""
                        askResult = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(t.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                if mode == .askAi {
                    FilmlyButton(isQuerying ? "检索中" : "提问", variant: .accent) {
                        Task { await runAskQuery() }
                    }
                    .accessibilityIdentifier("ask_submit_button")
                }
            }
        }
    }

    @ViewBuilder
    private var keywordSection: some View {
        let items = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? appState.allMedia
            : keywordResults
        if items.isEmpty {
            FilmlyCard {
                FilmlyEmptyState(
                    icon: "magnifyingglass",
                    title: "没有找到相关作品",
                    message: "尝试切换顶部「Ask Filmly 语义」通过模糊台词回忆查找影片。"
                )
            }
        } else {
            LazyVStack(spacing: 10) {
                ForEach(items) { media in
                    Button {
                        appState.pushDestination(.mediaDetail(media.id))
                    } label: {
                        FilmlyCard(radius: 14, padding: 12) {
                            HStack(spacing: 12) {
                                FilmlyPosterImage(media: media, cornerRadius: 9)
                                    .frame(width: 48, height: 72)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(media.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text([media.year, LibraryShelfClassifier.classify(media).label, media.genres.joined(separator: "/")]
                                        .filter { !$0.isEmpty }
                                        .joined(separator: " · "))
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textMuted)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var askSection: some View {
        if !appState.entitlementStore.isEntitled {
            FilmlyCard {
                FilmlyEmptyState(
                    icon: "lock.fill",
                    title: "Ask Filmly 为 AI Pro 专属能力",
                    message: "一次买断即可解锁全库字幕向量检索、台词精准时间戳跳转与跨语言问答。",
                    actionTitle: "解锁 Open Filmly AI Pro"
                ) {
                    appState.pushDestination(.paywall)
                }
            }
        } else {
            if let askResult {
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            FilmlyBadge(askResult.usedRemoteLlm ? "大模型综合回答" : "本地语义直查", tone: .accent)
                            Spacer()
                            FilmlyBadge("\(askResult.citations.count) 条出处")
                        }
                        Text(askResult.answer)
                            .font(.system(size: 14.5))
                            .lineSpacing(4)
                            .foregroundStyle(t.textPrimary)
                    }
                }

                if !askResult.citations.isEmpty {
                    FilmlySectionHeader("可跳转时间戳引用")
                    ForEach(askResult.citations) { cit in
                        Button {
                            if let media = appState.allMedia.first(where: { $0.id == cit.mediaId }) {
                                appState.openPlayer(media: media, offsetMs: cit.timestampMs)
                            }
                        } label: {
                            FilmlyCard(radius: 14, padding: 12) {
                                HStack(spacing: 12) {
                                    FilmlyIconPlate(systemName: "quote.opening", emphasized: true, size: 34)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(cit.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(t.textPrimary)
                                            if let ts = cit.timestampMs {
                                                FilmlyBadge(PlaybackProgress.formatClock(milliseconds: ts), tone: .gold)
                                            }
                                        }
                                        Text(cit.excerpt)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(t.textSecondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.accent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("试试这些问法")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(t.textPrimary)
                        ForEach(["谁控制香料谁就控制宇宙", "记忆分离手术", "2024 高分科幻"], id: \.self) { sample in
                            Button {
                                input = sample
                                Task { await runAskQuery() }
                            } label: {
                                HStack {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 12))
                                        .foregroundStyle(t.accent)
                                    Text(sample)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(t.textSecondary)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 11))
                                        .foregroundStyle(t.textMuted)
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func runKeywordLookup() async {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let mediaRepo = appState.mediaRepo else {
            keywordResults = []
            return
        }
        keywordResults = (try? await mediaRepo.searchMedia(query: trimmed, limit: 40)) ?? []
    }

    private func runAskQuery() async {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isQuerying = true
        defer { isQuerying = false }
        askResult = await appState.askFilmly(query: trimmed)
    }
}

// MARK: - 资源中心（本地目录 / SMB / WebDAV / Emby + 刮削同步）

public struct SourcesView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var activeSheet: SourceSheet?
    @State private var feedbackMessage: String?

    public enum SourceSheet: String, Identifiable {
        case local, smb, webdav, emby
        public var id: String { rawValue }
    }

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("媒体资源源")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(t.textPrimary)
                        Text("本地磁盘、NAS SMB2、WebDAV 与 Emby/Jellyfin 统一挂载")
                            .font(.system(size: 12.5))
                            .foregroundStyle(t.textSecondary)
                    }
                    Spacer()
                }

                if let feedbackMessage {
                    FilmlyCard(radius: 12, padding: 12, backgroundColor: t.surface2) {
                        Text(feedbackMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(t.textPrimary)
                    }
                }

                // 快捷挂载按钮网格
                HStack(spacing: 10) {
                    quickAddTile(title: "本地目录", icon: "folder.fill", sheet: .local)
                    quickAddTile(title: "SMB/NAS", icon: "externaldrive.connected.to.line.below.fill", sheet: .smb)
                    quickAddTile(title: "WebDAV", icon: "cloud.fill", sheet: .webdav)
                    quickAddTile(title: "Emby", icon: "play.tv.fill", sheet: .emby)
                }

                // 扫描与刮削触发条
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            FilmlyIconPlate(systemName: "arrow.triangle.2.circlepath", emphasized: true, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("扫描刷新与 TMDB 刮削")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("已关联 \(appState.config.selectedFolders.count) 个本地目录 · \(appState.allMedia.count) 部条目")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textSecondary)
                            }
                            Spacer()
                        }
                        HStack(spacing: 10) {
                            FilmlyButton("扫描本地目录", systemImage: "folder.badge.gearshape", variant: .secondary, fullWidth: true) {
                                Task { await appState.scanLocalFolders() }
                            }
                            FilmlyButton("同步元数据", systemImage: "sparkles", variant: .accent, fullWidth: true) {
                                Task { await appState.syncTmdbMetadata() }
                            }
                        }
                    }
                }

                FilmlySectionHeader("已配置的资源源", subtitle: "共 \(appState.config.resourceSources.count) 个")

                if appState.config.resourceSources.isEmpty {
                    FilmlyCard {
                        FilmlyEmptyState(
                            icon: "server.rack",
                            title: "尚未添加任何资源源",
                            message: "点击上方任意协议按钮即可添加 NAS 或网络影音库。"
                        )
                    }
                } else {
                    ForEach(appState.config.resourceSources) { source in
                        FilmlyCard(radius: 14, padding: 14) {
                            HStack(spacing: 12) {
                                FilmlyIconPlate(systemName: iconForSource(source.type), emphasized: false, size: 38)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(source.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text(summaryForSource(source))
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(t.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                FilmlyBadge(source.type.rawValue.uppercased(), tone: .accent)
                            }
                        }
                    }
                }
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 108)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        .sheet(item: $activeSheet) { sheet in
            sourceSheetView(sheet)
        }
    }

    private func quickAddTile(title: String, icon: String, sheet: SourceSheet) -> some View {
        Button {
            activeSheet = sheet
        } label: {
            FilmlyCard(radius: 14, padding: 12) {
                VStack(spacing: 8) {
                    FilmlyIconPlate(systemName: icon, emphasized: true, size: 36)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("source_add_\(sheet.rawValue)")
    }

    @ViewBuilder
    private func sourceSheetView(_ sheet: SourceSheet) -> some View {
        NavigationStack {
            SourceEditorSheet(kind: sheet) { msg in
                feedbackMessage = msg
                activeSheet = nil
            }
            .environment(\.filmlyTokens, t)
        }
    }

    private func iconForSource(_ type: ResourceSourceType) -> String {
        switch type {
        case .local: return "folder.fill"
        case .smb: return "externaldrive.connected.to.line.below.fill"
        case .webdav: return "cloud.fill"
        case .emby, .jellyfin: return "play.tv.fill"
        case .cloud: return "icloud.fill"
        }
    }

    private func summaryForSource(_ source: ResourceSource) -> String {
        switch source.type {
        case .local: return source.path
        case .smb:
            let share = source.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return "smb://\(source.endpoint)/\(share)"
        case .webdav, .emby, .jellyfin, .cloud:
            return source.endpoint
        }
    }
}

private struct SourceEditorSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let kind: SourcesView.SourceSheet
    let onDone: (String) -> Void

    @State private var name: String = ""
    @State private var hostOrUrl: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var shareOrPath: String = ""
    @State private var working = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FilmlyCard {
                    VStack(alignment: .leading, spacing: 12) {
                        fieldRow("显示名称", placeholder: "例如：客厅 NAS", text: $name)
                        if kind == .local {
                            fieldRow("本地目录绝对路径", placeholder: "/Users/xiaoyu/Movies", text: $shareOrPath)
                        } else if kind == .smb {
                            fieldRow("服务器主机或 IP", placeholder: "192.168.31.10", text: $hostOrUrl)
                            fieldRow("共享目录（Share）", placeholder: "Media", text: $shareOrPath)
                            fieldRow("用户名", placeholder: "guest", text: $username)
                            secureFieldRow("密码", placeholder: "可留空", text: $password)
                        } else {
                            fieldRow("服务器 URL", placeholder: kind == .emby ? "http://192.168.31.252:8096" : "https://nas.local:5006", text: $hostOrUrl)
                            fieldRow("用户名", placeholder: "xiaoyu", text: $username)
                            secureFieldRow("密码", placeholder: "密码", text: $password)
                        }
                    }
                }

                FilmlyButton(working ? "连接中…" : "连接并导入", variant: .accent, fullWidth: true) {
                    Task {
                        working = true
                        defer { working = false }
                        let resultMsg: String
                        switch kind {
                        case .local:
                            await appState.addLocalFolderAndSave(shareOrPath)
                            resultMsg = "已添加本地目录：\(shareOrPath)"
                        case .smb:
                            resultMsg = await appState.saveSmbSource(
                                SmbConfig(host: hostOrUrl, username: username.isEmpty ? "guest" : username, password: password, share: shareOrPath),
                                displayName: name
                            )
                        case .webdav:
                            resultMsg = await appState.saveWebDavAndImport(
                                WebDavConfig(baseUrl: hostOrUrl, username: username, password: password),
                                displayName: name
                            )
                        case .emby:
                            resultMsg = await appState.saveEmbyAndImport(
                                EmbyConfig(baseUrl: hostOrUrl, username: username, password: password),
                                displayName: name
                            )
                        }
                        onDone(resultMsg)
                    }
                }
            }
            .padding(18)
        }
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle("配置 \(kind.rawValue.uppercased())")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
                    .foregroundStyle(t.accent)
            }
        }
    }

    private func fieldRow(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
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

    private func secureFieldRow(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(t.textSecondary)
            SecureField(placeholder, text: text)
                .textFieldStyle(.plain)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                .foregroundStyle(t.textPrimary)
        }
    }
}
