import OpenFilmlyCore
import SwiftUI

// MARK: - 搜索页与快速探索 / Ask Filmly（1:1 对齐 search_page.dart）

public struct SearchAndAskView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var showAskInline = false
    @State private var askInput: String = ""
    @State private var askResult: AskFilmlyResult?
    @State private var isAsking = false

    public init() {}

    private var trimmedQuery: String {
        appState.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredMedia: [Media] {
        guard !trimmedQuery.isEmpty else { return [] }
        let q = trimmedQuery.lowercased()
        return appState.allMedia.filter {
            $0.title.lowercased().contains(q)
                || ($0.overview?.lowercased().contains(q) ?? false)
                || $0.genres.contains { $0.lowercased().contains(q) }
                || $0.year.contains(q)
        }
    }

    public var body: some View {
        @Bindable var state = appState

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("搜索")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(t.textPrimary)

                // 搜索框保留 search_input_field 标识
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5))
                        .foregroundStyle(t.textMuted)
                    TextField("搜索电影、剧集、台词或年份…", text: $state.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(t.textPrimary)
                        .accessibilityIdentifier("search_input_field")
                    if !state.searchQuery.isEmpty {
                        Button {
                            state.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(t.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.surface1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )

                // 快速探索 + 「问 Filmly」胶囊条
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilmlyChip("电影", systemImage: "film") {
                            appState.pushDestination(.shelfGrid(.movie))
                        }
                        FilmlyChip("电视剧", systemImage: "tv") {
                            appState.pushDestination(.shelfGrid(.tv))
                        }
                        FilmlyChip("动漫", systemImage: "sparkles.tv") {
                            appState.pushDestination(.shelfGrid(.anime))
                        }
                        FilmlyChip("纪录片", systemImage: "globe.asia.australia") {
                            appState.pushDestination(.shelfGrid(.documentary))
                        }
                        FilmlyChip("问 Filmly", systemImage: "sparkles", selected: showAskInline) {
                            showAskInline.toggle()
                            if showAskInline && askInput.isEmpty {
                                askInput = trimmedQuery.isEmpty ? "谁控制香料" : trimmedQuery
                            }
                        }
                        .accessibilityIdentifier("search_mode_picker_ask")
                    }
                }

                if showAskInline {
                    askInlineCard
                }

                if trimmedQuery.isEmpty {
                    recentAddedSection
                } else {
                    searchResultsSection
                }
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 106)
            #else
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 32)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private var askInlineCard: some View {
        FilmlyCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    FilmlyIconPlate(systemName: "sparkles", emphasized: true, size: 30)
                    Text("问 Filmly · 语义剧情与台词检索")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                    Spacer()
                }

                HStack(spacing: 8) {
                    TextField("描述一段记忆中的画面或台词…", text: $askInput)
                        .textFieldStyle(.plain)
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                        .foregroundStyle(t.textPrimary)

                    FilmlyButton(isAsking ? "检索中" : "提问", variant: .accent) {
                        let q = askInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !q.isEmpty else { return }
                        Task {
                            isAsking = true
                            defer { isAsking = false }
                            askResult = await appState.askFilmly(query: q)
                        }
                    }
                    .accessibilityIdentifier("ask_submit_button")
                }

                if let askResult {
                    Text(askResult.answer)
                        .font(.system(size: 13.5))
                        .foregroundStyle(t.textSecondary)

                    ForEach(askResult.citations) { cit in
                        Button {
                            appState.pushDestination(.mediaDetail(cit.mediaId))
                        } label: {
                            HStack(spacing: 8) {
                                Text(PlaybackProgress.formatClock(milliseconds: cit.timestampMs ?? 0))
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(t.accent)
                                Text(cit.excerpt)
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textPrimary)
                                    .lineLimit(2)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11))
                                    .foregroundStyle(t.textMuted)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8).fill(t.surface2))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var recentAddedSection: some View {
        let recentItems = Array(appState.allMedia.prefix(9))
        return VStack(alignment: .leading, spacing: 12) {
            Text("最近入库")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(t.textPrimary)

            if recentItems.isEmpty {
                FilmlyEmptyState(
                    icon: "magnifyingglass",
                    title: "片库尚无作品",
                    message: "先在「资源」挂载 SMB、WebDAV 或本地目录吧。"
                )
            } else {
                #if os(macOS)
                let cols = [GridItem(.adaptive(minimum: 140, maximum: 168), spacing: 16)]
                #else
                let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
                #endif
                LazyVGrid(columns: cols, spacing: 16) {
                    ForEach(recentItems) { media in
                        MediaPosterCard(media: media, identifierPrefix: "search_recent_")
                    }
                }
            }
        }
    }

    private var searchResultsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("匹配结果（\(filteredMedia.count)）")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(t.textMuted)

            if filteredMedia.isEmpty {
                FilmlyEmptyState(
                    icon: "magnifyingglass",
                    title: "未找到“\(trimmedQuery)”",
                    message: "试试切换为「问 Filmly」通过台词与情节找片。"
                )
            } else {
                FilmlySection {
                    ForEach(filteredMedia.indices, id: \.self) { idx in
                        let media = filteredMedia[idx]
                        Button {
                            appState.pushDestination(.mediaDetail(media.id))
                        } label: {
                            HStack(spacing: 12) {
                                FilmlyPosterImage(
                                    media: media,
                                    cornerRadius: 8,
                                    tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
                                )
                                .frame(width: 44, height: 64)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(media.title)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        FilmlyBadge(LibraryShelfClassifier.classify(media).label, tone: .neutral)
                                        if !media.year.isEmpty {
                                            Text(media.year)
                                                .font(.system(size: 12))
                                                .foregroundStyle(t.textMuted)
                                        }
                                        if let rating = media.rating, !rating.isEmpty, rating != "0.0" {
                                            HStack(spacing: 2) {
                                                Image(systemName: "star.fill")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(t.ratingGold)
                                                Text(rating)
                                                    .font(.system(size: 11.5, weight: .medium))
                                                    .foregroundStyle(t.textSecondary)
                                            }
                                        }
                                    }
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(t.textMuted)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < filteredMedia.count - 1 {
                            Divider().overlay(t.divider).padding(.leading, 70)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 独立「问 Filmly」工作页（macOS 侧边栏直达）

public struct AskFilmlyView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var query = ""
    @State private var result: AskFilmlyResult?
    @State private var isLoading = false

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("问 Filmly")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                Text("基于本地语义向量与字幕索引查找任意片段、台词或影片，不向外部云端上传片源。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(t.textSecondary)

                HStack(spacing: 8) {
                    FilmlySearchField(text: $query, placeholder: "例如：沙丘里谁控制了香料？") {
                        Task { await submit() }
                    }
                    FilmlyButton(isLoading ? "检索中" : "提问", variant: .accent) {
                        Task { await submit() }
                    }
                }

                if let result {
                    FilmlyCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(result.answer)
                                .font(.system(size: 14))
                                .foregroundStyle(t.textPrimary)
                            ForEach(result.citations) { cit in
                                Button {
                                    appState.pushDestination(.mediaDetail(cit.mediaId))
                                } label: {
                                    HStack {
                                        Text(PlaybackProgress.formatClock(milliseconds: cit.timestampMs ?? 0))
                                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(t.accent)
                                        Text(cit.excerpt)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(t.textSecondary)
                                        Spacer()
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
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
        }
        .background(t.canvas.ignoresSafeArea())
    }

    private func submit() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        result = await appState.askFilmly(query: q)
    }
}

// MARK: - 资源库页（1:1 对齐 sources_page.dart）

public struct SourcesView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var showAddSheet = false
    @State private var initialSourceType: ResourceSourceType = .smb

    public init() {}

    private var webdavSources: [ResourceSource] {
        appState.config.resourceSources.filter { $0.type == .webdav }
    }

    private var smbSources: [ResourceSource] {
        appState.config.resourceSources.filter { $0.type == .smb }
    }

    private var mediaServerSources: [ResourceSource] {
        appState.config.resourceSources.filter { $0.type == .emby || $0.type == .jellyfin }
    }

    private var hasInlineQuickAddSmb: Bool {
        smbSources.isEmpty
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("资源库")
                            .font(.system(size: 30, weight: .bold))
                            .tracking(-0.6)
                            .foregroundStyle(t.textPrimary)
                        Text("管理你的本地与网络文件源")
                            .font(.system(size: 13))
                            .foregroundStyle(t.textMuted)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        FilmlyCircleButton(systemName: "arrow.clockwise") {
                            Task { await appState.scanLocalFolders() }
                        }
                        FilmlyCircleButton(systemName: "plus") {
                            initialSourceType = .smb
                            showAddSheet = true
                        }
                    }
                }

                // 1. 本地存储
                FilmlySection("本地存储") {
                    FilmlyListTile(
                        systemName: "folder.fill",
                        title: "本地下载与挂载目录",
                        subtitle: appState.config.selectedFolders.isEmpty
                            ? "尚未绑定本地文件夹"
                            : "已挂载 \(appState.config.selectedFolders.count) 个目录",
                        trailingText: "\(appState.config.selectedFolders.count)",
                        emphasized: true
                    ) {
                        appState.pushDestination(.localFolders)
                    }
                }

                // 2. 快速添加（未配置 SMB / WebDAV 时呈现）
                if webdavSources.isEmpty || smbSources.isEmpty {
                    FilmlySection("快速添加") {
                        if webdavSources.isEmpty {
                            FilmlyListTile(
                                systemName: "cloud",
                                title: "添加 WebDAV",
                                subtitle: "支持 Alist / 坚果云 / 网盘挂载",
                                emphasized: false
                            ) {
                                initialSourceType = .webdav
                                showAddSheet = true
                            }
                            if smbSources.isEmpty {
                                Divider().overlay(t.divider).padding(.leading, 58)
                            }
                        }

                        if smbSources.isEmpty {
                            FilmlyListTile(
                                systemName: "externaldrive.connected.to.line.below",
                                title: "添加 SMB / NAS",
                                subtitle: "极空间 / 群晖 / 飞牛 / 树莓派共享",
                                emphasized: true
                            ) {
                                initialSourceType = .smb
                                showAddSheet = true
                            }
                            .accessibilityIdentifier("source_add_smb")
                        }
                    }
                }

                // 3. WebDAV 列表
                if !webdavSources.isEmpty {
                    sourceGroupSection(title: "WebDAV", sources: webdavSources, icon: "cloud.fill") { src in
                        appState.pushDestination(.webDavBrowser(src))
                    }
                }

                // 4. SMB / NAS 列表
                if !smbSources.isEmpty {
                    sourceGroupSection(title: "SMB / NAS", sources: smbSources, icon: "server.rack") { src in
                        appState.pushDestination(.smbBrowser(src))
                    }
                }

                // 5. Emby / Jellyfin 媒体服务器
                if !mediaServerSources.isEmpty {
                    sourceGroupSection(title: "媒体服务器", sources: mediaServerSources, icon: "play.tv") { src in
                        appState.pushDestination(.embyBrowser(src))
                    }
                }

                // 6. 添加新文件源
                FilmlyButton("+ 添加新文件源", variant: .secondary, fullWidth: true) {
                    initialSourceType = .smb
                    showAddSheet = true
                }
                .accessibilityIdentifier(hasInlineQuickAddSmb ? "source_add_more" : "source_add_smb")
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 106)
            #else
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 32)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .sheet(isPresented: $showAddSheet) {
            AddSourceSheet(initialType: initialSourceType)
                .environment(appState)
                .environment(\.filmlyTokens, t)
        }
    }

    private func sourceGroupSection(
        title: String,
        sources: [ResourceSource],
        icon: String,
        onTap: @escaping (ResourceSource) -> Void
    ) -> some View {
        FilmlySection(title) {
            ForEach(sources.indices, id: \.self) { idx in
                let src = sources[idx]
                HStack(spacing: 0) {
                    FilmlyListTile(
                        systemName: icon,
                        title: src.name.isEmpty ? src.displayEndpoint : src.name,
                        subtitle: src.displayEndpoint,
                        trailingText: src.importedPaths.isEmpty ? nil : "\(src.importedPaths.count) 目录",
                        emphasized: true
                    ) {
                        onTap(src)
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            Task { await appState.removeResourceSource(id: src.id) }
                        } label: {
                            Label("移除该文件源", systemImage: "trash")
                        }
                    }
                }
                if idx < sources.count - 1 {
                    Divider().overlay(t.divider).padding(.leading, 58)
                }
            }
        }
    }
}

// MARK: - 添加文件源弹窗（SMB / WebDAV / Emby / 本地目录）

private struct AddSourceSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let initialType: ResourceSourceType

    @State private var selectedType: ResourceSourceType = .smb
    @State private var displayName: String = ""
    @State private var hostOrUrl: String = ""
    @State private var shareOrPath: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var statusText: String?
    @State private var isSubmitting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Picker("来源类型", selection: $selectedType) {
                        Text("SMB / NAS").tag(ResourceSourceType.smb)
                        Text("WebDAV").tag(ResourceSourceType.webdav)
                        Text("Emby / Jellyfin").tag(ResourceSourceType.emby)
                        Text("本地目录").tag(ResourceSourceType.local)
                    }
                    .pickerStyle(.segmented)

                    inputField("显示名称（可选）", placeholder: "例如 树莓派 NAS / 我的影库", text: $displayName)

                    if selectedType == .local {
                        inputField("本地文件夹路径", placeholder: "/Volumes/wd-downloads/电影", text: $hostOrUrl)
                    } else {
                        inputField(
                            selectedType == .smb ? "主机 IP / 域名" : "服务器 URL",
                            placeholder: selectedType == .smb ? "192.168.31.252" : "https://example.com/dav",
                            text: $hostOrUrl
                        )
                        if selectedType == .smb {
                            inputField("默认共享名（可选）", placeholder: "wd", text: $shareOrPath)
                        }
                        inputField("用户名", placeholder: "xiaoyu / guest", text: $username)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("密码")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(t.textSecondary)
                            SecureField("输入密码（访客可留空）", text: $password)
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                                .foregroundStyle(t.textPrimary)
                        }
                    }

                    if let statusText {
                        Text(statusText)
                            .font(.system(size: 12.5))
                            .foregroundStyle(t.accent)
                    }

                    FilmlyButton(isSubmitting ? "连接中..." : "保存并连接", variant: .accent, fullWidth: true) {
                        Task { await submit() }
                    }
                }
                .padding(18)
            }
            .background(t.canvas.ignoresSafeArea())
            .navigationTitle("添加文件源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear { selectedType = initialType }
        }
    }

    private func inputField(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(t.textSecondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(t.surface2))
                .foregroundStyle(t.textPrimary)
        }
    }

    private func submit() async {
        let endpoint = hostOrUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else {
            statusText = "请填写主机或路径"
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }

        switch selectedType {
        case .local:
            await appState.addLocalFolderAndSave(endpoint)
            dismiss()
        case .smb:
            let msg = await appState.saveSmbSource(
                SmbConfig(
                    host: endpoint,
                    username: username.isEmpty ? "guest" : username,
                    password: password,
                    share: shareOrPath
                ),
                displayName: displayName
            )
            statusText = msg
            if msg.contains("成功") { dismiss() }
        case .webdav:
            let msg = await appState.saveWebDavAndImport(
                WebDavConfig(baseUrl: endpoint, username: username, password: password),
                displayName: displayName
            )
            statusText = msg
            dismiss()
        case .emby, .jellyfin:
            let msg = await appState.saveEmbyAndImport(
                EmbyConfig(baseUrl: endpoint, username: username, password: password),
                displayName: displayName
            )
            statusText = msg
            dismiss()
        case .cloud:
            break
        }
    }
}

// MARK: - 真实 SMB 文件浏览器与目录入库视图

public struct SmbBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var currentPath: String = "/"
    @State private var entries: [SmbFileEntry] = []
    @State private var isLoading = true
    @State private var errorMsg: String?

    public init(source: ResourceSource) {
        self.source = source
    }

    public var body: some View {
        List {
            if let errorMsg {
                Text(errorMsg)
                    .font(.system(size: 13))
                    .foregroundStyle(t.danger)
            }

            if currentPath != "/" {
                Button {
                    let parent = (currentPath as NSString).deletingLastPathComponent
                    Task { await loadDirectory(parent.isEmpty ? "/" : parent) }
                } label: {
                    Label("返回上一级", systemImage: "arrow.turn.up.left")
                        .foregroundStyle(t.accent)
                }
            }

            ForEach(entries) { entry in
                Button {
                    if entry.isDirectory {
                        Task { await loadDirectory(entry.path) }
                    } else if TitleCleanup.isVideoPath(entry.path) {
                        appState.playRawSmbFile(source: source, entry: entry)
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: entry.isDirectory ? "folder.fill" : "film")
                            .foregroundStyle(entry.isDirectory ? t.accent : t.textSecondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(t.textPrimary)
                            if !entry.isDirectory && entry.sizeBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(t.textMuted)
                            }
                        }
                        Spacer()
                        if entry.isDirectory {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11))
                                .foregroundStyle(t.textMuted)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle(currentPath == "/" ? (source.name.isEmpty ? source.displayEndpoint : source.name) : currentPath)
        .toolbar {
            if currentPath != "/" {
                ToolbarItem(placement: .primaryAction) {
                    Button("导入此目录") {
                        Task { _ = await appState.importSmbDirectory(source: source, path: currentPath) }
                    }
                    .foregroundStyle(t.accent)
                }
            }
        }
        .task {
            let initial = source.path.trimmingCharacters(in: .whitespacesAndNewlines)
            await loadDirectory(initial.isEmpty ? "/" : initial)
        }
    }

    private func loadDirectory(_ path: String) async {
        isLoading = true
        errorMsg = nil
        defer { isLoading = false }
        do {
            entries = try await appState.listSmbDirectory(source: source, path: path)
            currentPath = path
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}

public struct WebDavBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var currentPath = "/"
    @State private var entries: [WebDavEntry] = []
    @State private var errorMsg: String?

    public init(source: ResourceSource) {
        self.source = source
    }

    public var body: some View {
        List {
            if let errorMsg {
                Text(errorMsg).foregroundStyle(t.danger)
            }
            ForEach(entries) { entry in
                Button {
                    if entry.isDirectory {
                        Task { await load(entry.path) }
                    } else {
                        let json = #"{"source":{"kind":"webdav","base":"\#(source.displayEndpoint)","path":"\#(entry.path)"}}"#
                        appState.openPlayer(media: Media(id: entry.path, title: entry.name, type: .movie, path: entry.path, detailsJson: json))
                    }
                } label: {
                    Label(entry.name, systemImage: entry.isDirectory ? "folder.fill" : "film")
                        .foregroundStyle(t.textPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle(source.name.isEmpty ? "WebDAV" : source.name)
        .task { await load(source.path.isEmpty ? "/" : source.path) }
    }

    private func load(_ path: String) async {
        errorMsg = nil
        do {
            entries = try await appState.listWebDavDirectory(source: source, path: path)
            currentPath = path
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}

public struct EmbyBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var items: [EmbyMediaItem] = []
    @State private var errorMsg: String?

    public init(source: ResourceSource) {
        self.source = source
    }

    public var body: some View {
        List {
            if let errorMsg {
                Text(errorMsg).foregroundStyle(t.danger)
            }
            ForEach(items) { item in
                Button {
                    let json = #"{"source":{"kind":"emby","base":"\#(source.displayEndpoint)","itemId":"\#(item.id)"}}"#
                    appState.openPlayer(media: Media(id: item.id, title: item.name, type: .movie, path: "emby://\(item.id)", detailsJson: json))
                } label: {
                    Label(item.name, systemImage: "play.rectangle.fill")
                        .foregroundStyle(t.textPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle(source.name.isEmpty ? "Emby" : source.name)
        .task {
            do {
                items = try await appState.listEmbyItems(source: source)
            } catch {
                errorMsg = error.localizedDescription
            }
        }
    }
}

public struct LocalFoldersView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var newFolderPath = ""

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    TextField("/Volumes/wd-downloads", text: $newFolderPath)
                        .textFieldStyle(.plain)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(t.surface1))
                        .foregroundStyle(t.textPrimary)
                    FilmlyButton("添加", variant: .accent) {
                        let p = newFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !p.isEmpty else { return }
                        newFolderPath = ""
                        Task { await appState.addLocalFolderAndSave(p) }
                    }
                }

                FilmlySection("已挂载本地目录") {
                    if appState.config.selectedFolders.isEmpty {
                        Text("暂无本地目录")
                            .font(.system(size: 13))
                            .foregroundStyle(t.textMuted)
                            .padding(14)
                    } else {
                        ForEach(appState.config.selectedFolders.indices, id: \.self) { idx in
                            let path = appState.config.selectedFolders[idx]
                            HStack {
                                Label(path, systemImage: "folder.fill")
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundStyle(t.textPrimary)
                                Spacer()
                                Button {
                                    Task { await appState.removeLocalFolder(path) }
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(t.danger)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(14)
                            if idx < appState.config.selectedFolders.count - 1 {
                                Divider().overlay(t.divider)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(t.canvas.ignoresSafeArea())
        .navigationTitle("本地下载与挂载目录")
    }
}
