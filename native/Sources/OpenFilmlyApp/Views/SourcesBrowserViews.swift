import OpenFilmlyCore
import SwiftUI

// 移植自 lib/features/config/smb_browser_page.dart、webdav_browser_page.dart、emby_browser_page.dart

// MARK: - SMB / NAS 浏览器

/// SMB 浏览器页的状态与行为（对应 `_SmbBrowserPageState`）。
@MainActor
@Observable
final class SourcesSmbBrowserModel {
    private static let videoExtensions: Set<String> = [
        ".mkv", ".mp4", ".avi", ".mov", ".wmv", ".flv", ".webm", ".m4v",
        ".mpg", ".mpeg", ".ts", ".m2ts", ".rmvb", ".rm", ".vob", ".iso",
    ]

    let sourceId: String?

    var host = ""
    var user = "guest"
    var pass = ""
    var domain = ""
    var share = ""

    var connecting = false
    var connected = false
    var loading = false
    var obscurePass = true
    var importing = false
    var error: String?

    /// 当前目录路径栈；为空表示共享列表。
    var stack: [SmbFileEntry] = []
    var entries: [SmbFileEntry] = []
    var selectedPaths: Set<String> = []

    @ObservationIgnored private var prefilled = false
    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var activeConfig: SmbConfig?

    init(sourceId: String?) {
        self.sourceId = sourceId
    }

    var currentFolder: SmbFileEntry? { stack.last }

    var crumb: String {
        stack.isEmpty ? "共享列表" : stack.map(\.name).joined(separator: " / ")
    }

    func bind(_ appState: AppState) {
        self.appState = appState
        guard !prefilled, !connected, appState.isReady else { return }
        prefilled = true
        applyConfig(appState)
    }

    private func sourceFromConfig(_ appState: AppState) -> ResourceSource? {
        appState.sourcesResolve(sourceId: sourceId, fallbackTypes: [.smb])
    }

    private func applyConfig(_ appState: AppState) {
        let config = appState.config
        if let source = sourceFromConfig(appState) {
            host = source.endpoint
            user = source.username.isEmpty ? "guest" : source.username
            pass = source.password
            domain = source.domain
            if source.path != "/" { share = source.path }
            return
        }
        host = config.smbHost
        if !config.smbUsername.isEmpty { user = config.smbUsername }
        pass = config.smbPassword
        domain = config.smbDomain
        if !config.smbShare.isEmpty { share = config.smbShare }
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 同时写入旧版连接字段与当前选中的资源源。
    private func saveSource(importedPath: String? = nil) async {
        guard let appState else { return }
        let existing = sourceFromConfig(appState)
        var paths = existing?.importedPaths ?? []
        if let importedPath, !importedPath.isEmpty, !paths.contains(importedPath) {
            paths.append(importedPath)
        }
        let username = trimmed(user)
        let sharePath = trimmed(share)
        let source = ResourceSource(
            id: existing?.id ?? sourceId ?? AppState.sourcesNewId(.smb),
            name: existing?.name ?? "我的 SMB",
            type: .smb,
            endpoint: trimmed(host),
            port: "445",
            username: username.isEmpty ? "guest" : username,
            password: pass,
            domain: trimmed(domain),
            path: sharePath.isEmpty ? "/" : sharePath,
            importedPaths: paths
        )
        await appState.sourcesSave(source) { config in
            config.smbHost = source.endpoint
            config.smbUsername = source.username
            config.smbPassword = source.password
            config.smbDomain = source.domain
            config.smbShare = source.path == "/" ? "" : source.path
        }
    }

    func connect() async {
        guard let appState, !connecting else { return }
        let typedHost = trimmed(host)
        if typedHost.isEmpty {
            error = "请输入 NAS 主机地址"
            return
        }
        connecting = true
        error = nil
        defer { connecting = false }
        do {
            let username = trimmed(user)
            // 允许用户粘贴 `smb://host/` 形式的地址。
            let cleanHost = typedHost
                .replacingOccurrences(of: #"^smb://"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            // 保存与入库都用清洗后的主机名，播放时才能和已保存的凭据对上。
            host = cleanHost
            // 浏览时不设默认共享：路径一律写成 `/共享名/子路径`，才能在多个共享之间切换。
            let config = SmbConfig(
                host: cleanHost,
                username: username.isEmpty ? "guest" : username,
                password: pass,
                domain: trimmed(domain)
            )
            try await appState.smbService.connect(config)
            try await appState.proxyServer?.start()
            activeConfig = config
            connected = true

            // 连接已经成功，凭据持久化尽力而为即可。
            await saveSource()

            // 用户填了共享名就直接打开，不依赖共享枚举（不少 NAS 不开放）。
            let typedShare = trimmed(share)
            if !typedShare.isEmpty {
                await openShareByName(typedShare)
            } else {
                await loadShares()
            }
        } catch {
            self.error = "连接失败：\(appState.sourcesDescribe(error))"
        }
    }

    func disconnect() async {
        await appState?.smbService.disconnect()
        activeConfig = nil
        connected = false
        entries = []
        stack.removeAll()
        selectedPaths.removeAll()
        error = nil
    }

    func importCurrentFolder() async {
        guard let folder = currentFolder else { return }
        await importFolders([folder])
    }

    func importSelected() async {
        await importFolders(entries.filter { selectedPaths.contains($0.path) })
    }

    private func importFolders(_ folders: [SmbFileEntry]) async {
        guard let appState, !folders.isEmpty, !importing else { return }
        importing = true
        defer { importing = false }
        do {
            var importedItems = 0
            var movieCount = 0
            var tvCount = 0
            var mediaIds: [String] = []
            for folder in folders {
                let result = try await appState.sourcesImportSmbFolder(folder.path)
                importedItems += result.importedItems
                movieCount += result.movieCount
                tvCount += result.tvCount
                mediaIds.append(contentsOf: result.mediaIds)
                await saveSource(importedPath: folder.path)
            }
            var metadataMessage = ""
            if let meta = try await appState.sourcesEnrichMetadata(mediaIds: mediaIds) {
                metadataMessage = "，元数据更新 \(meta.updatedItems)/\(meta.requestedItems)"
            }
            await appState.sourcesInvalidateLibraryViews()
            selectedPaths.removeAll()
            appState.showToast("已导入 \(importedItems) 个媒体（电影 \(movieCount) / 剧集 \(tvCount)）\(metadataMessage)")
        } catch {
            await appState.sourcesInvalidateLibraryViews()
            appState.showToast("导入失败：\(appState.sourcesDescribe(error))")
        }
    }

    /// 加载共享列表：探测常见 NAS 共享名，并把用户填写的共享名也算进去。
    func loadShares() async {
        guard let appState else { return }
        loading = true
        error = nil
        defer { loading = false }

        var shares = (try? await appState.smbService.listShares()) ?? []
        let extra = trimmed(share).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !extra.isEmpty,
           !shares.contains(where: { $0.name.caseInsensitiveCompare(extra) == .orderedSame }),
           (try? await appState.smbService.listDirectory(path: "/\(extra)")) != nil {
            shares.insert(Self.folderEntry(forSharePath: extra), at: 0)
        }
        stack.removeAll()
        selectedPaths.removeAll()
        entries = sorted(shares)
    }

    private static func folderEntry(forSharePath name: String) -> SmbFileEntry {
        let parts = name.split(separator: "/").map(String.init)
        return SmbFileEntry(
            name: parts.last ?? name,
            path: "/\(name)",
            share: parts.first ?? name,
            isDirectory: true
        )
    }

    /// 按名称直接打开共享（或其子路径），打开的目录成为新的浏览根。
    func openShareByName(_ raw: String) async {
        guard let appState else { return }
        let name = trimmed(raw).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if name.isEmpty { return }
        loading = true
        error = nil
        selectedPaths.removeAll()
        defer { loading = false }
        do {
            let folder = Self.folderEntry(forSharePath: name)
            let children = try await appState.smbService.listDirectory(path: folder.path)
            stack = [folder]
            entries = sorted(children)
        } catch {
            self.error = "打开共享失败：\(appState.sourcesDescribe(error))"
        }
    }

    func enter(_ folder: SmbFileEntry) async {
        await load(path: folder.path, push: folder, clearSelection: true)
    }

    func up() async {
        if stack.isEmpty { return }
        stack.removeLast()
        selectedPaths.removeAll()
        if let last = stack.last {
            await load(path: last.path)
        } else {
            await loadShares()
        }
    }

    private func load(path: String, push: SmbFileEntry? = nil, clearSelection: Bool = false) async {
        guard let appState else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let fetched = try await appState.smbService.listDirectory(path: path)
            if clearSelection { selectedPaths.removeAll() }
            if let push { stack.append(push) }
            entries = sorted(fetched)
        } catch {
            self.error = "读取目录失败：\(appState.sourcesDescribe(error))"
        }
    }

    // MARK: 条目分类

    /// 共享列表层级里每一项都是共享（文件夹）。
    func isDirectoryEntry(_ entry: SmbFileEntry) -> Bool {
        stack.isEmpty || entry.isDirectory
    }

    func isVideoEntry(_ entry: SmbFileEntry) -> Bool {
        !isDirectoryEntry(entry) && Self.isVideo(entry.name) && entry.sizeBytes > 0
    }

    private static func isVideo(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return videoExtensions.contains(name[dot...].lowercased())
    }

    private func sorted(_ files: [SmbFileEntry]) -> [SmbFileEntry] {
        files.sorted { a, b in
            let ad = isDirectoryEntry(a)
            let bd = isDirectoryEntry(b)
            if ad != bd { return ad }
            return a.name.lowercased() < b.name.lowercased()
        }
    }

    // MARK: 选择

    func toggleSelection(_ entry: SmbFileEntry) {
        if selectedPaths.contains(entry.path) {
            selectedPaths.remove(entry.path)
        } else {
            selectedPaths.insert(entry.path)
        }
    }

    var allDirectoriesSelected: Bool {
        let directories = entries.filter(isDirectoryEntry)
        return !directories.isEmpty && directories.allSatisfy { selectedPaths.contains($0.path) }
    }

    func toggleSelectAll() {
        if allDirectoriesSelected {
            selectedPaths.removeAll()
        } else {
            selectedPaths = Set(entries.filter(isDirectoryEntry).map(\.path))
        }
    }

    func tap(_ entry: SmbFileEntry) async {
        if isDirectoryEntry(entry) {
            await enter(entry)
        } else if isVideoEntry(entry), let appState, let activeConfig {
            appState.sourcesPlaySmbFile(entry, config: activeConfig)
        }
    }

    static func formatSize(_ bytes: Int64) -> String {
        if bytes <= 0 { return "" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(bytes)
        var index = 0
        while size >= 1024, index < units.count - 1 {
            size /= 1024
            index += 1
        }
        return String(format: index == 0 ? "%.0f %@" : "%.1f %@", size, units[index])
    }
}

/// SMB / NAS 浏览器：连接 NAS，浏览共享与目录，勾选文件夹导入媒体库，或点视频直接播放。
public struct SmbBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var model: SourcesSmbBrowserModel

    public init(source: ResourceSource) {
        self.source = source
        _model = State(initialValue: SourcesSmbBrowserModel(sourceId: source.id))
    }

    public var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        VStack(alignment: .leading, spacing: 0) {
            SourcesPageHeader(
                title: "SMB / NAS",
                subtitle: model.connected ? "已连接 · \(model.crumb)" : "连接局域网内的 NAS 存储",
                backIdentifier: "smb_back_button",
                onBack: { appState.sourcesGoBack() }
            ) {
                if model.connected {
                    SourcesCircleButton(icon: SourcesIcon.linkOff) {
                        Task { await model.disconnect() }
                    }
                    .accessibilityIdentifier("smb_disconnect_button")
                    .accessibilityLabel("断开连接")
                }
            }
            Spacer().frame(height: 24)
            if model.connected {
                browser
            } else {
                connectForm
            }
        }
        .padding(EdgeInsets(top: isMobile ? 12 : 28, leading: hPad, bottom: 24, trailing: hPad))
        .sourcesPageChrome(t)
        .task(id: appState.isReady) {
            model.bind(appState)
        }
    }

    // MARK: 连接表单

    private var connectForm: some View {
        @Bindable var model = model
        let submit: () -> Void = { Task { await self.model.connect() } }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourcesCard(radius: 18, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    VStack(alignment: .leading, spacing: 14) {
                        SourcesInsetField(
                            label: "主机地址", text: $model.host, hint: "192.168.1.100",
                            style: .regular, kind: .url, identifier: "smb_host_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "共享名（选填，留空自动发现）", text: $model.share, hint: "Media",
                            style: .regular, identifier: "smb_share_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "用户名", text: $model.user, hint: "guest",
                            style: .regular, identifier: "smb_user_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "密码", text: $model.pass, hint: "••••••",
                            style: .regular, obscured: $model.obscurePass,
                            identifier: "smb_pass_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "域 / 工作组（可选）", text: $model.domain, hint: "WORKGROUP",
                            style: .regular, identifier: "smb_domain_input", onSubmit: submit
                        )
                    }
                }
                if let error = model.error {
                    SourcesText(error, size: 13, color: t.danger, lines: nil)
                        .padding(.top, 16)
                        .accessibilityIdentifier("smb_error_text")
                }
                Spacer().frame(height: 22)
                SourcesButton(
                    model.connecting ? "连接中…" : "连接",
                    icon: "link",
                    variant: .accent,
                    loading: model.connecting,
                    action: model.connecting ? nil : submit
                )
                .accessibilityIdentifier("smb_connect_button")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 给卡片阴影留出不被滚动视图裁掉的余量。
            .padding(.bottom, 12)
        }
    }

    // MARK: 浏览器

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            SourcesFlowLayout(spacing: 12, runSpacing: 12) {
                if !model.stack.isEmpty {
                    SourcesButton(
                        "上级目录",
                        icon: "arrow.up",
                        action: model.loading ? nil : { Task { await model.up() } }
                    )
                    .accessibilityIdentifier("smb_up_button")
                }
                if model.currentFolder != nil {
                    SourcesButton(
                        model.importing ? "导入中…" : "导入此文件夹",
                        icon: "arrow.down.to.line",
                        variant: .accent,
                        loading: model.importing,
                        action: model.loading || model.importing ? nil : { Task { await model.importCurrentFolder() } }
                    )
                    .accessibilityIdentifier("smb_import_folder_button")
                }
                SourcesButton(
                    model.allDirectoriesSelected ? "取消全选" : "全选",
                    icon: model.allDirectoriesSelected ? "square.dashed" : "square.dashed.inset.filled",
                    action: model.loading ? nil : { model.toggleSelectAll() }
                )
                .accessibilityIdentifier("smb_select_all_button")
            }
            if !model.selectedPaths.isEmpty {
                SourcesSelectionImportPanel(count: model.selectedPaths.count, importing: model.importing) {
                    Task { await model.importSelected() }
                }
                .padding(.top, 14)
            }
            Spacer().frame(height: 20)
            if let error = model.error, !model.stack.isEmpty {
                SourcesText(error, size: 13, color: t.danger, lines: nil)
                    .padding(.bottom, 12)
            }
            entriesView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var entriesView: some View {
        if model.loading {
            SourcesLoadingIndicator()
        } else if model.entries.isEmpty {
            if model.stack.isEmpty {
                manualShareEntry
            } else {
                // 未指定字号的 `Text` 用 `bodyMedium` 的 13。
                SourcesText("空目录", size: 13, color: t.textMuted)
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(model.entries) { entry in
                        let isDir = model.isDirectoryEntry(entry)
                        let isVideo = model.isVideoEntry(entry)
                        SourcesBrowserEntryTile(
                            name: entry.name,
                            kind: isDir ? .folder : (isVideo ? .video : .other),
                            sizeText: SourcesSmbBrowserModel.formatSize(entry.sizeBytes),
                            selected: model.selectedPaths.contains(entry.path),
                            identifier: "entry_\(entry.name)",
                            onTap: { Task { await model.tap(entry) } },
                            onToggleSelection: { model.toggleSelection(entry) }
                        )
                    }
                }
                .padding(.bottom, 12)
            }
        }
    }

    /// 自动发现一个共享都没找到时的兜底：手动输入共享名直接打开。
    private var manualShareEntry: some View {
        @Bindable var model = model
        let open: () -> Void = { Task { await self.model.openShareByName(self.model.share) } }
        return VStack(spacing: 0) {
            SourcesIcon(name: "server.rack", size: 40)
                .foregroundStyle(t.textMuted)
            SourcesText("未自动发现共享", size: 17, weight: .bold, color: t.textPrimary)
                .padding(.top, 16)
            SourcesText(
                "输入共享名直接打开（在 NAS 设置里可查到，如 Media）。",
                size: 13, color: t.textSecondary, lines: nil, alignment: .center
            )
            .padding(.top, 8)
            HStack(spacing: 10) {
                SourcesInsetField(
                    label: "", text: $model.share, hint: "共享名 / 路径，如 Media",
                    style: .regular, identifier: "smb_manual_share_input", onSubmit: open
                )
                SourcesButton("打开", variant: .accent, action: model.loading ? nil : open)
                    .accessibilityIdentifier("smb_manual_share_open_button")
            }
            .padding(.top, 20)
            if let error = model.error {
                SourcesText(error, size: 13, color: t.danger, lines: nil, alignment: .center)
                    .padding(.top, 16)
            }
        }
        .frame(maxWidth: 420)
    }
}

// MARK: - WebDAV 浏览器

/// WebDAV 浏览器页的状态与行为（对应 `_WebDavBrowserPageState`）。
@MainActor
@Observable
final class SourcesWebDavBrowserModel {
    let sourceId: String?

    var url = ""
    var user = ""
    var pass = ""

    var connecting = false
    var connected = false
    var loading = false
    var importing = false
    var obscurePass = true
    var error: String?

    /// 目录栈；为空表示服务器根目录（`/`）。
    var stack: [String] = []
    var entries: [WebDavEntry] = []
    var selectedPaths: Set<String> = []

    @ObservationIgnored private var prefilled = false
    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var service: WebDavService?

    init(sourceId: String?) {
        self.sourceId = sourceId
    }

    var currentPath: String { stack.last ?? "/" }

    func bind(_ appState: AppState) {
        self.appState = appState
        guard !prefilled, appState.isReady else { return }
        prefilled = true
        let config = appState.config
        if let source = sourceFromConfig(appState) {
            if url.isEmpty { url = source.endpoint }
            if user.isEmpty { user = source.username }
            if pass.isEmpty { pass = source.password }
            return
        }
        if url.isEmpty { url = config.webdavUrl }
        if user.isEmpty { user = config.webdavUsername }
        if pass.isEmpty { pass = config.webdavPassword }
    }

    private func sourceFromConfig(_ appState: AppState) -> ResourceSource? {
        appState.sourcesResolve(sourceId: sourceId, fallbackTypes: [.webdav])
    }

    private func saveSource(importedPath: String? = nil) async {
        guard let appState else { return }
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = sourceFromConfig(appState)
        var paths = existing?.importedPaths ?? []
        if let importedPath, !importedPath.isEmpty, !paths.contains(importedPath) {
            paths.append(importedPath)
        }
        let source = ResourceSource(
            id: existing?.id ?? sourceId ?? AppState.sourcesNewId(.webdav),
            name: existing?.name ?? "我的 WebDAV",
            type: .webdav,
            endpoint: address,
            protocolScheme: address.hasPrefix("http://") ? "http" : "https",
            username: user.trimmingCharacters(in: .whitespacesAndNewlines),
            password: pass,
            path: currentPath,
            importedPaths: paths
        )
        await appState.sourcesSave(source) { config in
            config.webdavUrl = address
            config.webdavUsername = source.username
            config.webdavPassword = source.password
        }
    }

    func connect() async {
        guard let appState, !connecting else { return }
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty {
            error = "请输入 WebDAV 地址"
            return
        }
        connecting = true
        error = nil
        defer { connecting = false }
        do {
            let dav = WebDavService(
                config: WebDavConfig(
                    baseUrl: address,
                    username: user.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: pass
                )
            )
            try await dav.testConnection()
            service = dav

            // 同时写入旧版连接字段与当前选中的资源源。
            await saveSource()

            connected = true
            await loadDir("/")
        } catch {
            self.error = "连接失败：\(appState.sourcesDescribe(error))"
        }
    }

    func disconnect() {
        service = nil
        connected = false
        entries = []
        stack.removeAll()
        selectedPaths.removeAll()
        error = nil
    }

    private func loadDir(_ path: String) async {
        guard let appState, let service else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let listed = try await service.listDir(path)
            entries = listed.sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.lowercased() < b.name.lowercased()
            }
        } catch {
            self.error = "读取目录失败：\(appState.sourcesDescribe(error))"
        }
    }

    func enter(_ dir: WebDavEntry) async {
        selectedPaths.removeAll()
        stack.append(dir.path)
        await loadDir(dir.path)
    }

    func goUp() async {
        if stack.isEmpty { return }
        selectedPaths.removeAll()
        stack.removeLast()
        await loadDir(currentPath)
    }

    func toggleSelection(_ entry: WebDavEntry) {
        if selectedPaths.contains(entry.path) {
            selectedPaths.remove(entry.path)
        } else {
            selectedPaths.insert(entry.path)
        }
    }

    var allDirectoriesSelected: Bool {
        let directories = entries.filter(\.isDirectory)
        return !directories.isEmpty && directories.allSatisfy { selectedPaths.contains($0.path) }
    }

    func toggleSelectAll() {
        if allDirectoriesSelected {
            selectedPaths.removeAll()
        } else {
            selectedPaths = Set(entries.filter(\.isDirectory).map(\.path))
        }
    }

    func isVideo(_ entry: WebDavEntry) -> Bool {
        !entry.isDirectory && MediaLibraryEntryFactory.isVideoPath(entry.name)
    }

    func tap(_ entry: WebDavEntry) async {
        if entry.isDirectory {
            await enter(entry)
            return
        }
        guard isVideo(entry), let appState, let service else { return }
        appState.sourcesPlayWebDavFile(entry, baseUrl: service.config.baseUrl)
    }

    func importCurrentFolder() async {
        await importFolders([currentPath])
    }

    func importSelected() async {
        // 按列表里的显示顺序导入。
        await importFolders(entries.map(\.path).filter { selectedPaths.contains($0) })
    }

    private func importFolders(_ paths: [String]) async {
        guard let appState, let service, !paths.isEmpty, !importing else { return }
        importing = true
        defer { importing = false }
        do {
            var importedItems = 0
            var movieCount = 0
            var tvCount = 0
            var mediaIds: [String] = []
            for path in paths {
                let result = try await appState.sourcesImportWebDavFolder(path, service: service)
                importedItems += result.importedItems
                movieCount += result.movieCount
                tvCount += result.tvCount
                mediaIds.append(contentsOf: result.mediaIds)
                await saveSource(importedPath: path)
            }

            var metaMsg = ""
            if let meta = try await appState.sourcesEnrichMetadata(mediaIds: mediaIds) {
                metaMsg = "，元数据 \(meta.updatedItems) 项已更新"
            }

            await appState.sourcesInvalidateLibraryViews()
            selectedPaths.removeAll()
            appState.showToast("导入完成：\(importedItems) 项（电影 \(movieCount) / 剧集 \(tvCount)）\(metaMsg)")
        } catch {
            await appState.sourcesInvalidateLibraryViews()
            appState.showToast("导入失败：\(appState.sourcesDescribe(error))")
        }
    }
}

/// WebDAV 浏览器：连接 WebDAV 服务器，浏览目录，导入或直接播放媒体。
public struct WebDavBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var model: SourcesWebDavBrowserModel

    public init(source: ResourceSource) {
        self.source = source
        _model = State(initialValue: SourcesWebDavBrowserModel(sourceId: source.id))
    }

    public var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        VStack(alignment: .leading, spacing: 0) {
            SourcesPageHeader(
                title: "WebDAV",
                subtitle: model.connected
                    ? "已连接 · \(model.currentPath == "/" ? "根目录" : model.currentPath)"
                    : "连接到 WebDAV 兼容的云存储或 NAS",
                backIdentifier: "webdav_back_button",
                onBack: { appState.sourcesGoBack() }
            ) {
                if model.connected {
                    SourcesCircleButton(icon: SourcesIcon.linkOff) {
                        model.disconnect()
                    }
                    .accessibilityIdentifier("webdav_disconnect_button")
                    .accessibilityLabel("断开连接")
                }
            }
            Spacer().frame(height: 24)
            if model.connected {
                browser
            } else {
                connectForm
            }
        }
        .padding(EdgeInsets(top: isMobile ? 12 : 28, leading: hPad, bottom: 24, trailing: hPad))
        .sourcesPageChrome(t)
        .task(id: appState.isReady) {
            model.bind(appState)
        }
    }

    private var connectForm: some View {
        @Bindable var model = model
        let submit: () -> Void = { Task { await self.model.connect() } }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourcesCard(radius: 18, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    VStack(alignment: .leading, spacing: 14) {
                        SourcesInsetField(
                            label: "WebDAV 地址", text: $model.url, hint: "https://dav.example.com/dav",
                            kind: .url, identifier: "webdav_url_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "用户名（可选）", text: $model.user, hint: "username",
                            identifier: "webdav_user_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "密码（可选）", text: $model.pass, hint: "••••••",
                            obscured: $model.obscurePass, identifier: "webdav_pass_input", onSubmit: submit
                        )
                    }
                }
                if let error = model.error {
                    SourcesText(error, size: 13, color: t.danger, lines: nil)
                        .padding(.top, 16)
                        .accessibilityIdentifier("webdav_error_text")
                }
                Spacer().frame(height: 22)
                SourcesButton(
                    model.connecting ? "连接中…" : "连接",
                    icon: "link",
                    variant: .accent,
                    loading: model.connecting,
                    action: model.connecting ? nil : submit
                )
                .accessibilityIdentifier("webdav_connect_button")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 12)
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            SourcesFlowLayout(spacing: 12, runSpacing: 12) {
                if !model.stack.isEmpty {
                    SourcesButton(
                        "上级目录",
                        icon: "arrow.up",
                        action: model.loading ? nil : { Task { await model.goUp() } }
                    )
                    .accessibilityIdentifier("webdav_up_button")
                }
                SourcesButton(
                    model.importing ? "导入中…" : "导入此文件夹",
                    icon: "arrow.down.to.line",
                    variant: .accent,
                    loading: model.importing,
                    action: model.importing ? nil : { Task { await model.importCurrentFolder() } }
                )
                .accessibilityIdentifier("webdav_import_folder_button")
                SourcesButton(
                    model.allDirectoriesSelected ? "取消全选" : "全选",
                    icon: model.allDirectoriesSelected ? "square.dashed" : "square.dashed.inset.filled",
                    action: model.loading ? nil : { model.toggleSelectAll() }
                )
                .accessibilityIdentifier("webdav_select_all_button")
            }
            Spacer().frame(height: 20)
            if let error = model.error {
                SourcesText(error, size: 13, color: t.danger, lines: nil)
            }
            if !model.selectedPaths.isEmpty {
                SourcesSelectionImportPanel(count: model.selectedPaths.count, importing: model.importing) {
                    Task { await model.importSelected() }
                }
                .padding(.top, 12)
            }
            Spacer().frame(height: 12)
            Group {
                if model.loading {
                    SourcesLoadingIndicator()
                } else if model.entries.isEmpty {
                    SourcesText("此目录为空", size: 13, color: t.textMuted)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(model.entries) { entry in
                                SourcesBrowserEntryTile(
                                    name: entry.name,
                                    kind: entry.isDirectory ? .folder : (model.isVideo(entry) ? .video : .other),
                                    selected: model.selectedPaths.contains(entry.path),
                                    identifier: "webdav_entry_\(entry.name)",
                                    onTap: { Task { await model.tap(entry) } },
                                    onToggleSelection: { model.toggleSelection(entry) }
                                )
                            }
                        }
                        .padding(.bottom, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Emby / Jellyfin

/// Emby 页的状态与行为（对应 `_EmbyBrowserPageState`）。
@MainActor
@Observable
final class SourcesEmbyBrowserModel {
    let sourceId: String?

    var url = ""
    var user = ""
    var pass = ""

    var connecting = false
    var connected = false
    var importing = false
    var obscurePass = true
    var error: String?
    var status: String?

    @ObservationIgnored private var prefilled = false
    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var session: EmbySession?
    /// 连接成功时用户填写的地址，写入条目 id 与 `source.base`。
    @ObservationIgnored private var connectedUrl = ""

    init(sourceId: String?) {
        self.sourceId = sourceId
    }

    func bind(_ appState: AppState) {
        self.appState = appState
        guard !prefilled, appState.isReady else { return }
        prefilled = true
        let config = appState.config
        if let source = sourceFromConfig(appState) {
            if url.isEmpty { url = source.endpoint }
            if user.isEmpty { user = source.username }
            if pass.isEmpty { pass = source.password }
            return
        }
        if url.isEmpty { url = config.embyUrl }
        if user.isEmpty { user = config.embyUsername }
        if pass.isEmpty { pass = config.embyPassword }
    }

    private func sourceFromConfig(_ appState: AppState) -> ResourceSource? {
        appState.sourcesResolve(sourceId: sourceId, fallbackTypes: [.emby, .jellyfin])
    }

    private func saveSource() async {
        guard let appState else { return }
        let existing = sourceFromConfig(appState)
        let source = ResourceSource(
            id: existing?.id ?? sourceId ?? AppState.sourcesNewId(.emby),
            name: existing?.name ?? "我的 \(sourceId == nil ? "Emby" : "媒体服务器")",
            type: existing?.type ?? .emby,
            endpoint: url.trimmingCharacters(in: .whitespacesAndNewlines),
            username: user.trimmingCharacters(in: .whitespacesAndNewlines),
            password: pass,
            importedPaths: existing?.importedPaths ?? []
        )
        await appState.sourcesSave(source) { config in
            config.embyUrl = source.endpoint
            config.embyUsername = source.username
            config.embyPassword = source.password
        }
    }

    func connect() async {
        guard let appState, !connecting else { return }
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty {
            error = "请输入服务器地址"
            return
        }
        connecting = true
        error = nil
        defer { connecting = false }
        do {
            session = try await appState.embyService.authenticate(
                EmbyConfig(
                    baseUrl: address,
                    username: user.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: pass
                )
            )
            connectedUrl = address
            await saveSource()
            connected = true
            status = "连接成功，可导入媒体库。"
        } catch {
            self.error = "连接失败：\(appState.sourcesDescribe(error))"
        }
    }

    func importLibrary() async {
        guard let appState, let session, !importing else { return }
        importing = true
        error = nil
        defer { importing = false }
        do {
            let result = try await appState.sourcesImportEmbyLibrary(session: session, baseUrl: connectedUrl)

            // Emby 自带海报与简介，只为仍然缺海报的条目补全元数据，避免多余的 TMDB 请求。
            var metaMsg = ""
            if !result.mediaIds.isEmpty {
                let imported = Set(result.mediaIds)
                let toEnrich = await appState.sourcesIdsWithoutPoster().filter { imported.contains($0) }
                if let meta = try await appState.sourcesEnrichMetadata(mediaIds: toEnrich) {
                    metaMsg = "，补全元数据 \(meta.updatedItems) 项"
                }
            }

            await appState.sourcesInvalidateLibraryViews()
            status = "导入完成：电影 \(result.movieCount) / 剧集 \(result.tvCount)"
                + "（\(result.episodeCount) 集）\(metaMsg)"
        } catch {
            await appState.sourcesInvalidateLibraryViews()
            self.error = "导入失败：\(appState.sourcesDescribe(error))"
        }
    }
}

/// 连接 Emby / Jellyfin 服务器并一步导入媒体库。Emby 的内容已经整理好，所以没有目录浏览。
public struct EmbyBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var model: SourcesEmbyBrowserModel

    public init(source: ResourceSource) {
        self.source = source
        _model = State(initialValue: SourcesEmbyBrowserModel(sourceId: source.id))
    }

    public var body: some View {
        @Bindable var model = model
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        let submit: () -> Void = { Task { await self.model.connect() } }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourcesPageHeader(
                    title: "Emby / Jellyfin",
                    subtitle: model.connected ? "已连接" : "连接到 Emby 或 Jellyfin 媒体服务器",
                    backIdentifier: "emby_back_button",
                    onBack: { appState.sourcesGoBack() }
                )
                Spacer().frame(height: 24)
                SourcesCard(radius: 18, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    VStack(alignment: .leading, spacing: 14) {
                        SourcesInsetField(
                            label: "服务器地址", text: $model.url, hint: "http://192.168.1.10:8096",
                            kind: .url, identifier: "emby_url_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "用户名", text: $model.user, hint: "username",
                            identifier: "emby_user_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "密码", text: $model.pass, hint: "••••••",
                            obscured: $model.obscurePass, identifier: "emby_pass_input", onSubmit: submit
                        )
                    }
                }
                if let error = model.error {
                    SourcesText(error, size: 13, color: t.danger, lines: nil)
                        .padding(.top, 16)
                        .accessibilityIdentifier("emby_error_text")
                }
                if let status = model.status {
                    SourcesText(status, size: 13, color: t.textSecondary, lines: nil)
                        .padding(.top, 16)
                        .accessibilityIdentifier("emby_status_text")
                }
                Spacer().frame(height: 24)
                SourcesFlowLayout(spacing: 12, runSpacing: 12) {
                    SourcesButton(
                        model.connecting ? "连接中…" : (model.connected ? "重新连接" : "连接"),
                        icon: "link",
                        variant: model.connected ? .secondary : .accent,
                        loading: model.connecting,
                        action: model.connecting ? nil : submit
                    )
                    .accessibilityIdentifier("emby_connect_button")
                    if model.connected {
                        SourcesButton(
                            model.importing ? "导入中…" : "导入媒体库",
                            icon: "arrow.down.to.line",
                            variant: .accent,
                            loading: model.importing,
                            action: model.importing ? nil : { Task { await self.model.importLibrary() } }
                        )
                        .accessibilityIdentifier("emby_import_button")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: isMobile ? 12 : 28, leading: hPad, bottom: 24, trailing: hPad))
        }
        .sourcesPageChrome(t)
        .task(id: appState.isReady) {
            model.bind(appState)
        }
    }
}

// MARK: - OpenList 浏览器

/// OpenList（兼容 AList v3）浏览器页的状态与行为。
@MainActor
@Observable
final class SourcesOpenListBrowserModel {
    let sourceId: String?

    var url = ""
    var user = ""
    var pass = ""

    var connecting = false
    var connected = false
    var loading = false
    var importing = false
    var obscurePass = true
    var error: String?

    /// 目录栈；为空表示根路径（`/`）。
    var stack: [String] = []
    var entries: [OpenListEntry] = []
    var selectedPaths: Set<String> = []

    @ObservationIgnored private var prefilled = false
    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var service: OpenListService?

    init(sourceId: String?) {
        self.sourceId = sourceId
    }

    var currentPath: String { stack.last ?? "/" }

    func bind(_ appState: AppState) {
        self.appState = appState
        guard !prefilled, appState.isReady else { return }
        prefilled = true
        let config = appState.config
        if let source = sourceFromConfig(appState) {
            if url.isEmpty { url = source.endpoint }
            if user.isEmpty { user = source.username }
            if pass.isEmpty { pass = source.password }
            return
        }
        if url.isEmpty { url = config.openlistUrl }
        if user.isEmpty { user = config.openlistUsername }
        if pass.isEmpty { pass = config.openlistPassword }
    }

    private func sourceFromConfig(_ appState: AppState) -> ResourceSource? {
        appState.sourcesResolve(sourceId: sourceId, fallbackTypes: [.openlist])
    }

    private func saveSource(importedPath: String? = nil) async {
        guard let appState else { return }
        let address = OpenListConfig.normalizeBaseUrl(url)
        let existing = sourceFromConfig(appState)
        var paths = existing?.importedPaths ?? []
        if let importedPath, !importedPath.isEmpty, !paths.contains(importedPath) {
            paths.append(importedPath)
        }
        let source = ResourceSource(
            id: existing?.id ?? sourceId ?? AppState.sourcesNewId(.openlist),
            name: existing?.name ?? "我的 OpenList",
            type: .openlist,
            endpoint: address,
            protocolScheme: address.hasPrefix("https://") ? "https" : "http",
            port: existing?.port ?? "5244",
            username: user.trimmingCharacters(in: .whitespacesAndNewlines),
            password: pass,
            path: currentPath,
            importedPaths: paths
        )
        await appState.sourcesSave(source) { config in
            config.openlistUrl = address
            config.openlistUsername = source.username
            config.openlistPassword = source.password
        }
    }

    func connect() async {
        guard let appState, !connecting else { return }
        let address = OpenListConfig.normalizeBaseUrl(url)
        if address.isEmpty {
            error = "请输入 OpenList 服务地址"
            return
        }
        connecting = true
        error = nil
        defer { connecting = false }
        do {
            let openList = OpenListService(
                config: OpenListConfig(
                    baseUrl: address,
                    username: user.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: pass
                )
            )
            try await openList.testConnection()
            service = openList
            await saveSource()

            connected = true
            let initialPath = sourceFromConfig(appState)?.path.trimmingCharacters(in: .whitespacesAndNewlines) ?? "/"
            let normalizedInitial = OpenListService.normalizeDirPath(initialPath)
            if normalizedInitial != "/" {
                stack = [normalizedInitial]
                await loadDir(normalizedInitial)
            } else {
                stack.removeAll()
                await loadDir("/")
            }
        } catch {
            self.error = "连接失败：\(appState.sourcesDescribe(error))"
        }
    }

    func disconnect() {
        service = nil
        connected = false
        entries = []
        stack.removeAll()
        selectedPaths.removeAll()
        error = nil
    }

    private func loadDir(_ path: String) async {
        guard let appState, let service else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            let listed = try await service.listDir(path)
            entries = listed.sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.lowercased() < b.name.lowercased()
            }
        } catch {
            self.error = "读取目录失败：\(appState.sourcesDescribe(error))"
        }
    }

    func enter(_ dir: OpenListEntry) async {
        selectedPaths.removeAll()
        stack.append(dir.path)
        await loadDir(dir.path)
    }

    func goUp() async {
        if stack.isEmpty { return }
        selectedPaths.removeAll()
        stack.removeLast()
        await loadDir(currentPath)
    }

    func toggleSelection(_ entry: OpenListEntry) {
        if selectedPaths.contains(entry.path) {
            selectedPaths.remove(entry.path)
        } else {
            selectedPaths.insert(entry.path)
        }
    }

    var allDirectoriesSelected: Bool {
        let directories = entries.filter(\.isDirectory)
        return !directories.isEmpty && directories.allSatisfy { selectedPaths.contains($0.path) }
    }

    func toggleSelectAll() {
        if allDirectoriesSelected {
            selectedPaths.removeAll()
        } else {
            selectedPaths = Set(entries.filter(\.isDirectory).map(\.path))
        }
    }

    func isVideo(_ entry: OpenListEntry) -> Bool {
        !entry.isDirectory && MediaLibraryEntryFactory.isVideoPath(entry.name)
    }

    func tap(_ entry: OpenListEntry) async {
        if entry.isDirectory {
            await enter(entry)
            return
        }
        guard isVideo(entry), let appState, let service else { return }
        appState.sourcesPlayOpenListFile(entry, baseUrl: service.config.normalizedBaseUrl)
    }

    func importCurrentFolder() async {
        await importFolders([currentPath])
    }

    func importSelected() async {
        await importFolders(entries.map(\.path).filter { selectedPaths.contains($0) })
    }

    private func importFolders(_ paths: [String]) async {
        guard let appState, let service, !paths.isEmpty, !importing else { return }
        importing = true
        defer { importing = false }
        do {
            var importedItems = 0
            var movieCount = 0
            var tvCount = 0
            var mediaIds: [String] = []
            for path in paths {
                let result = try await appState.sourcesImportOpenListFolder(path, service: service)
                importedItems += result.importedItems
                movieCount += result.movieCount
                tvCount += result.tvCount
                mediaIds.append(contentsOf: result.mediaIds)
                await saveSource(importedPath: path)
            }

            var metaMsg = ""
            if let meta = try await appState.sourcesEnrichMetadata(mediaIds: mediaIds) {
                metaMsg = "，元数据 \(meta.updatedItems) 项已更新"
            }

            await appState.sourcesInvalidateLibraryViews()
            selectedPaths.removeAll()
            appState.showToast("导入完成：\(importedItems) 项（电影 \(movieCount) / 剧集 \(tvCount)）\(metaMsg)")
        } catch {
            await appState.sourcesInvalidateLibraryViews()
            appState.showToast("导入失败：\(appState.sourcesDescribe(error))")
        }
    }
}

/// OpenList 浏览器：连接 OpenList / AList v3 服务，浏览多网盘挂载目录，勾选导入或直接播放。
public struct OpenListBrowserView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let source: ResourceSource

    @State private var model: SourcesOpenListBrowserModel

    public init(source: ResourceSource) {
        self.source = source
        _model = State(initialValue: SourcesOpenListBrowserModel(sourceId: source.id))
    }

    public var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        VStack(alignment: .leading, spacing: 0) {
            SourcesPageHeader(
                title: source.name.isEmpty ? "OpenList" : source.name,
                subtitle: model.connected
                    ? "已连接 · \(model.currentPath == "/" ? "根目录" : model.currentPath)"
                    : "连接 OpenList（兼容 AList v3）多网盘聚合目录",
                backIdentifier: "openlist_back_button",
                onBack: { appState.sourcesGoBack() }
            ) {
                if model.connected {
                    SourcesCircleButton(icon: SourcesIcon.linkOff) {
                        model.disconnect()
                    }
                    .accessibilityIdentifier("openlist_disconnect_button")
                    .accessibilityLabel("断开连接")
                }
            }
            Spacer().frame(height: 24)
            if model.connected {
                browser
            } else {
                connectForm
            }
        }
        .padding(EdgeInsets(top: isMobile ? 12 : 28, leading: hPad, bottom: 24, trailing: hPad))
        .sourcesPageChrome(t)
        .task(id: appState.isReady) {
            model.bind(appState)
        }
    }

    private var connectForm: some View {
        @Bindable var model = model
        let submit: () -> Void = { Task { await self.model.connect() } }
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourcesCard(radius: 18, padding: EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)) {
                    VStack(alignment: .leading, spacing: 14) {
                        SourcesInsetField(
                            label: "OpenList 地址", text: $model.url, hint: "https://openlist.example.com:5244",
                            kind: .url, identifier: "openlist_url_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "用户名（可选）", text: $model.user, hint: "使用令牌或匿名请留空",
                            identifier: "openlist_user_input", onSubmit: submit
                        )
                        SourcesInsetField(
                            label: "密码（可选）", text: $model.pass, hint: "密码或个人令牌（匿名留空）",
                            obscured: $model.obscurePass, identifier: "openlist_pass_input", onSubmit: submit
                        )
                    }
                }
                if let error = model.error {
                    SourcesText(error, size: 13, color: t.danger, lines: nil)
                        .padding(.top, 16)
                        .accessibilityIdentifier("openlist_error_text")
                }
                Spacer().frame(height: 22)
                SourcesButton(
                    model.connecting ? "连接中…" : "连接",
                    icon: "link",
                    variant: .accent,
                    loading: model.connecting,
                    action: model.connecting ? nil : submit
                )
                .accessibilityIdentifier("openlist_connect_button")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 12)
        }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            SourcesFlowLayout(spacing: 12, runSpacing: 12) {
                if !model.stack.isEmpty {
                    SourcesButton(
                        "上级目录",
                        icon: "arrow.up",
                        action: model.loading ? nil : { Task { await model.goUp() } }
                    )
                    .accessibilityIdentifier("openlist_up_button")
                }
                SourcesButton(
                    model.importing ? "导入中…" : "导入此文件夹",
                    icon: "arrow.down.to.line",
                    variant: .accent,
                    loading: model.importing,
                    action: model.importing ? nil : { Task { await model.importCurrentFolder() } }
                )
                .accessibilityIdentifier("openlist_import_folder_button")
                SourcesButton(
                    model.allDirectoriesSelected ? "取消全选" : "全选",
                    icon: model.allDirectoriesSelected ? "square.dashed" : "square.dashed.inset.filled",
                    action: model.loading ? nil : { model.toggleSelectAll() }
                )
                .accessibilityIdentifier("openlist_select_all_button")
            }
            Spacer().frame(height: 20)
            if let error = model.error {
                SourcesText(error, size: 13, color: t.danger, lines: nil)
            }
            if !model.selectedPaths.isEmpty {
                SourcesSelectionImportPanel(count: model.selectedPaths.count, importing: model.importing) {
                    Task { await model.importSelected() }
                }
                .padding(.top, 12)
            }
            Spacer().frame(height: 12)
            Group {
                if model.loading {
                    SourcesLoadingIndicator()
                } else if model.entries.isEmpty {
                    SourcesText("此目录为空", size: 13, color: t.textMuted)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(model.entries, id: \.path) { entry in
                                SourcesBrowserEntryTile(
                                    name: entry.name,
                                    kind: entry.isDirectory ? .folder : (model.isVideo(entry) ? .video : .other),
                                    sizeText: SourcesSmbBrowserModel.formatSize(entry.sizeBytes),
                                    selected: model.selectedPaths.contains(entry.path),
                                    identifier: "openlist_entry_\(entry.name)",
                                    onTap: { Task { await model.tap(entry) } },
                                    onToggleSelection: { model.toggleSelection(entry) }
                                )
                            }
                        }
                        .padding(.bottom, 12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
