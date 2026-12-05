import OpenFilmlyCore
import SwiftUI

// 移植自 lib/features/sources/resource_source_pages.dart

// MARK: - 共用页头（_PageHeader）

/// 返回圆键 + 居中标题；右侧留出与返回键等宽的空白保证标题视觉居中。
private struct SourcesCenteredHeader: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let title: String
    let onBack: () -> Void

    var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let buttonSize: CGFloat = isMobile ? 42 : 40
        HStack(spacing: 0) {
            SourcesCircleButton(icon: "chevron.left", size: buttonSize, action: onBack)
                .accessibilityIdentifier("resource_page_back_button")
                .accessibilityLabel("返回")
            SourcesText(title, size: isMobile ? 22 : 20, weight: .bold, color: t.textPrimary, tracking: -0.5)
                .frame(maxWidth: .infinity)
            Color.clear.frame(width: buttonSize, height: 1)
        }
    }
}

// MARK: - 添加新文件源（AddResourceSourcePage）

/// 文件源类型选择页：把「可接入的类型」与资源库页上「已保存的文件源」分开展示。
public struct AddResourceSourceView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    private struct Option: Identifiable {
        let id: String
        let icon: String
        let title: String
        var subtitle: String?
        var badge: String?
        var enabled = true
        var destination: AppDestination?
    }

    private static let localOptions: [Option] = [
        Option(
            id: "source_card_local_folder",
            icon: SourcesIcon.folderCopy,
            title: "本地目录",
            subtitle: "浏览设备或电脑上的文件夹",
            destination: .localFolders
        ),
    ]

    private static let networkOptions: [Option] = [
        Option(
            id: "source_card_webdav",
            icon: "cloud",
            title: "WebDAV",
            subtitle: "连接 WebDAV 服务或 NAS",
            destination: .editResourceSource(type: .webdav, sourceId: nil)
        ),
        Option(
            id: "source_card_openlist",
            icon: "server.rack",
            title: "OpenList",
            subtitle: "挂载阿里云盘、115、夸克等多网盘聚合目录",
            destination: .editResourceSource(type: .openlist, sourceId: nil)
        ),
        Option(
            id: "source_card_smb",
            icon: SourcesIcon.storage,
            title: "SMB",
            subtitle: "连接局域网共享文件夹",
            destination: .editResourceSource(type: .smb, sourceId: nil)
        ),
    ]

    private static let serverOptions: [Option] = [
        Option(
            id: "source_card_emby",
            icon: "play.tv",
            title: "Emby",
            subtitle: "同步媒体服务器中的影片",
            destination: .editResourceSource(type: .emby, sourceId: nil)
        ),
        Option(
            id: "source_card_jellyfin",
            icon: "play.rectangle",
            title: "Jellyfin",
            subtitle: "兼容 Jellyfin 服务",
            destination: .editResourceSource(type: .jellyfin, sourceId: nil)
        ),
    ]

    public var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SourcesCenteredHeader(title: "添加新文件源") {
                    appState.sourcesGoBack()
                }
                Spacer().frame(height: 24)
                section("本地存储", Self.localOptions)
                Spacer().frame(height: 22)
                section("网络存储", Self.networkOptions)
                Spacer().frame(height: 22)
                section("媒体服务器", Self.serverOptions)
            }
            // 内边距算在 760 的最大宽度以内（Flutter：`ConstrainedBox` 包着带 padding 的 `ListView`）。
            .padding(EdgeInsets(top: isMobile ? 14 : 28, leading: hPad, bottom: 40, trailing: hPad))
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .sourcesPageChrome(t)
    }

    /// `_SourceSection`
    private func section(_ title: String, _ options: [Option]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SourcesSectionHeader(title: title)
            SourcesGroupSection(options, radius: 18, dividerIndent: 72) { option in
                optionTile(option)
            }
        }
    }

    /// `_SourceOptionTile`
    private func optionTile(_ option: Option) -> some View {
        let active = option.enabled && option.destination != nil
        return SourcesInkRow(
            action: active
                ? {
                    if let destination = option.destination {
                        appState.shellPush(destination)
                    }
                }
                : nil
        ) {
            HStack(spacing: 0) {
                SourcesIconPlate(icon: option.icon, size: 42, radius: 12, iconSize: 22, bordered: true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        SourcesText(option.title, size: 16, weight: .semibold, color: t.textPrimary)
                        if let badge = option.badge {
                            SourcesAccentBadge(label: badge)
                        }
                    }
                    if let subtitle = option.subtitle {
                        SourcesText(subtitle, size: 12, color: t.textMuted, lines: nil)
                    }
                }
                .padding(.leading, 14)
                .frame(maxWidth: .infinity, alignment: .leading)

                SourcesIcon(name: active ? "chevron.right" : "lock", size: 21)
                    .foregroundStyle(t.textMuted)
            }
            .padding(EdgeInsets(top: 13, leading: 18, bottom: 13, trailing: 14))
        }
        .opacity(option.enabled ? 1 : 0.65)
        .accessibilityIdentifier(option.id)
    }
}

// MARK: - 添加 / 编辑文件源（ResourceSourceEditorPage）

/// 几种连接类型共用的编辑表单。真正的连接与测试在各浏览器页里进行，
/// 这一页只负责把文件源保存下来，方便之后在任一平台上复用。
public struct ResourceSourceEditorView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private let type: ResourceSourceType
    private let sourceId: String?

    @State private var name = ""
    @State private var endpoint = ""
    @State private var port = ""
    @State private var username = ""
    @State private var password = ""
    @State private var path = ""
    @State private var protocolScheme = "https"
    @State private var prefilled = false
    @State private var saving = false
    @State private var obscure = true
    @State private var error: String?
    @State private var showProtocolMenu = false

    public init(type: ResourceSourceType, sourceId: String? = nil) {
        self.type = type
        self.sourceId = sourceId
    }

    private var isWebDav: Bool { type == .webdav }
    private var isOpenList: Bool { type == .openlist }
    private var isHttpNetwork: Bool { isWebDav || isOpenList }
    private var isNetwork: Bool { isHttpNetwork || type == .smb }
    private var isServer: Bool { type == .emby || type == .jellyfin }
    private var isEditing: Bool { sourceId != nil }

    public var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        Group {
            if appState.isReady {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        SourcesCenteredHeader(title: isEditing ? "编辑 \(type.label)" : "添加 \(type.label)") {
                            // 等价 `context.canPop() ? context.pop() : context.go('/sources/add')`
                            if appState.shellCanPop {
                                appState.shellGoBack()
                            } else {
                                appState.shellGo(.sources)
                                appState.shellPush(.addResourceSource)
                            }
                        }
                        Spacer().frame(height: 24)
                        editorCard
                        if let error {
                            SourcesText(error, size: 13, color: t.danger, lines: nil)
                                .padding(.top, 14)
                                .accessibilityIdentifier("resource_source_error_text")
                        }
                        Spacer().frame(height: 24)
                        SourcesButton(
                            saving ? "保存中…" : (isEditing ? "保存修改" : "确认添加"),
                            icon: "checkmark",
                            variant: .accent,
                            loading: saving,
                            expanded: true,
                            action: saving ? nil : { Task { await save() } }
                        )
                        .accessibilityIdentifier("resource_source_save_button")
                    }
                    .padding(EdgeInsets(top: isMobile ? 14 : 28, leading: hPad, bottom: 36, trailing: hPad))
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
            } else {
                SourcesLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sourcesPageChrome(t)
        .task(id: appState.isReady) {
            if appState.isReady { prefill() }
        }
    }

    // MARK: 表单

    private var editorCard: some View {
        SourcesCard(radius: 18, padding: EdgeInsets(top: 18, leading: 18, bottom: 20, trailing: 18)) {
            VStack(alignment: .center, spacing: 14) {
                SourcesOutlinedField(
                    label: "名称",
                    text: $name,
                    hint: "例如：我的 NAS",
                    kind: .plain,
                    identifier: "resource_source_name_input"
                )
                if isHttpNetwork {
                    protocolField
                }
                SourcesOutlinedField(
                    label: "地址",
                    text: $endpoint,
                    hint: isHttpNetwork ? "请输入 IP 或域名" : "请输入 NAS IP 或域名",
                    kind: .url,
                    identifier: isOpenList ? "openlist_address_input" : (isWebDav ? "webdav_address_input" : "smb_host_input")
                )
                if isNetwork {
                    SourcesOutlinedField(
                        label: "端口",
                        text: $port,
                        hint: isOpenList ? "5244" : (isWebDav ? "80" : "445"),
                        kind: .number,
                        identifier: isOpenList ? "openlist_port_input" : (isWebDav ? "webdav_port_input" : "smb_port_input")
                    )
                }
                if isNetwork || isServer {
                    SourcesOutlinedField(
                        label: "用户名",
                        text: $username,
                        hint: isOpenList ? "选填（使用 API Token 或匿名请留空）" : "选填",
                        identifier: "resource_source_username_input"
                    )
                    SourcesOutlinedField(
                        label: "密码",
                        text: $password,
                        hint: isOpenList ? "密码或个人 API Token（匿名留空）" : "选填",
                        obscured: $obscure,
                        identifier: "resource_source_password_input"
                    )
                }
                if isNetwork {
                    SourcesOutlinedField(
                        label: "路径",
                        text: $path,
                        hint: isOpenList ? "选填，默认根目录 /" : (isWebDav ? "选填，例如：/dav" : "选填，例如：/media"),
                        identifier: "resource_source_path_input"
                    )
                    SourcesButton("智能粘贴", icon: "doc.on.clipboard", variant: .ghost, height: 36) {
                        smartPaste()
                    }
                    .padding(.top, 2)
                    .accessibilityIdentifier("resource_source_smart_paste_button")
                }
            }
        }
    }

    /// 协议选择：iOS 用分段选择器，桌面端用描边下拉框。
    @ViewBuilder
    private var protocolField: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 0) {
            SourcesText("协议", size: 13, weight: .medium, color: t.textSecondary)
                .padding(.leading, 2)
                .padding(.bottom, 8)
            SourcesSegmentedControl(
                options: [(value: "http", label: "HTTP"), (value: "https", label: "HTTPS")],
                selection: $protocolScheme
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        // Material `DropdownButton`：点击后在输入框处弹出 surface2 底色的选项列表。
        Button {
            showProtocolMenu = true
        } label: {
            SourcesOutlinedBox(label: "协议", focused: showProtocolMenu) {
                HStack(spacing: 0) {
                    // `DropdownButton` 的文字继承 `titleMedium`（字距 0.15、行高 1.5）。
                    SourcesText(protocolScheme.uppercased(), size: 15, color: t.textPrimary, tracking: 0.15, height: 1.5)
                    Spacer(minLength: 0)
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(t.textSecondary)
                        .frame(width: 24, height: 22.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sourcesPointerCursor()
        .accessibilityIdentifier("webdav_protocol_picker")
        .popover(isPresented: $showProtocolMenu, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                ForEach(["http", "https"], id: \.self) { scheme in
                    SourcesInkRow(action: {
                        protocolScheme = scheme
                        showProtocolMenu = false
                    }) {
                        HStack(spacing: 8) {
                            SourcesText(
                                scheme.uppercased(),
                                size: 15,
                                weight: scheme == protocolScheme ? .semibold : .regular,
                                color: t.textPrimary,
                                tracking: 0.15,
                                height: 1.5
                            )
                            Spacer(minLength: 0)
                            if scheme == protocolScheme {
                                SourcesIcon(name: "checkmark", size: 16)
                                    .foregroundStyle(t.accent)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                    }
                    .accessibilityIdentifier("webdav_protocol_\(scheme)")
                }
            }
            .frame(width: 200)
            .padding(.vertical, 6)
            .background(t.surface2)
            .environment(\.filmlyTokens, t)
        }
        #endif
    }

    // MARK: 行为

    /// 仅按 id 精确查找（编辑页不做类型回退）。
    private var existingSource: ResourceSource? {
        guard let sourceId else { return nil }
        return appState.config.resourceSources.first { $0.id == sourceId }
    }

    private func prefill() {
        guard !prefilled else { return }
        prefilled = true
        let config = appState.config
        if let source = existingSource {
            name = source.name
            endpoint = source.endpoint
            port = source.port
            username = source.username
            password = source.password
            path = source.path == "/" ? "" : source.path
            protocolScheme = Self.normalizedScheme(source.protocolScheme) ?? "https"
            return
        }

        name = "我的 \(type.label)"
        if isWebDav {
            protocolScheme = "http"
            port = "80"
            endpoint = config.webdavUrl
            username = config.webdavUsername
            password = config.webdavPassword
        } else if isOpenList {
            protocolScheme = "http"
            port = "5244"
            endpoint = config.openlistUrl
            username = config.openlistUsername
            password = config.openlistPassword
        } else if type == .smb {
            port = "445"
            endpoint = config.smbHost
            username = config.smbUsername
            password = config.smbPassword
            path = config.smbShare
        } else {
            endpoint = config.embyUrl
            username = config.embyUsername
            password = config.embyPassword
        }
    }

    private static func normalizedScheme(_ raw: String?) -> String? {
        switch raw?.lowercased() {
        case "http": return "http"
        case "https": return "https"
        default: return nil
        }
    }

    /// 把剪贴板里的地址拆进各个字段。
    private func smartPaste() {
        guard let text = SourcesClipboard.string()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        if isHttpNetwork, let components = URLComponents(string: text), let scheme = components.scheme, !scheme.isEmpty,
           text.contains("://") {
            // 协议只接受 http / https，其它写法（如 dav://）保留当前选择。
            if let normalized = Self.normalizedScheme(scheme) {
                protocolScheme = normalized
            }
            let host = components.host ?? ""
            endpoint = host.isEmpty ? text : host
            if let parsedPort = components.port {
                port = String(parsedPort)
            }
            path = components.path == "/" ? "" : components.path
        } else {
            endpoint = text
        }
    }

    /// 由协议 / 地址 / 端口 / 路径拼出完整的 WebDAV 根地址。
    private func webDavUrl() -> String {
        var value = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "" }
        if !value.contains("://") { value = "\(protocolScheme)://\(value)" }
        guard var components = URLComponents(string: value) else { return value }

        if components.port == nil,
           let parsed = Int(port.trimmingCharacters(in: .whitespacesAndNewlines)), parsed > 0 {
            // 与 Dart `Uri` 一致：协议的默认端口不写进地址。
            let scheme = components.scheme?.lowercased()
            let isDefault = (scheme == "http" && parsed == 80) || (scheme == "https" && parsed == 443)
            if !isDefault { components.port = parsed }
        }

        let extra = path.trimmingCharacters(in: .whitespacesAndNewlines)
        // Flutter 版只在地址以 `/` 结尾时才会拼上「路径」字段，地址里不带斜杠时路径会被悄悄丢掉；
        // 这里在地址本身没有路径时都拼上。
        if !extra.isEmpty, extra != "/", components.path.isEmpty || components.path == "/" {
            components.path = extra.hasPrefix("/") ? extra : "/\(extra)"
        }
        return components.string ?? value
    }

    private func save() async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedEndpoint = isHttpNetwork ? webDavUrl() : endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty {
            error = "请输入文件源名称"
            return
        }
        if resolvedEndpoint.isEmpty {
            error = "请输入地址"
            return
        }
        saving = true
        error = nil
        defer { saving = false }

        let existing = existingSource
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = ResourceSource(
            id: existing?.id ?? AppState.sourcesNewId(type),
            name: trimmedName,
            type: type,
            endpoint: resolvedEndpoint,
            protocolScheme: isHttpNetwork ? protocolScheme : "https",
            port: port.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            // Flutter 版编辑后会把 SMB 域清空，这里保留已有的值。
            domain: existing?.domain ?? "",
            path: trimmedPath.isEmpty ? "/" : trimmedPath,
            importedPaths: existing?.importedPaths ?? []
        )

        let kind = type
        await appState.sourcesSave(source) { config in
            switch kind {
            case .webdav:
                config.webdavUrl = source.endpoint
                config.webdavUsername = source.username
                config.webdavPassword = source.password
            case .openlist:
                config.openlistUrl = source.endpoint
                config.openlistUsername = source.username
                config.openlistPassword = source.password
            case .smb:
                config.smbHost = source.endpoint
                config.smbUsername = source.username.isEmpty ? "guest" : source.username
                config.smbPassword = source.password
                config.smbShare = source.path == "/" ? "" : source.path
            default:
                config.embyUrl = source.endpoint
                config.embyUsername = source.username
                config.embyPassword = source.password
            }
        }
        appState.sourcesReturnToRoot()
    }
}
