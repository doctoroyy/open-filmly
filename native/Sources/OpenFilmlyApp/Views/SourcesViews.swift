import OpenFilmlyCore
import SwiftUI

// MARK: - 资源库页（移植自 lib/features/sources/sources_page.dart）

/// 资源库页面：管理本地目录与网络存储文件源。
public struct SourcesView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var modal: SourcesPageModal?

    public init() {}

    /// 「本地下载」固定入口（Flutter `_localSource`）。
    private static let localSource = ResourceSource(
        id: "local-downloads",
        name: "本地下载",
        type: .local,
        endpoint: "设备存储"
    )
    private static let quickWebDav = ResourceSource(id: "quick-webdav", name: "WebDAV", type: .webdav)
    private static let quickSmb = ResourceSource(id: "quick-smb", name: "SMB / NAS", type: .smb)

    private var isMobile: Bool { !appState.usesSidebarLayout }

    private var enabledSources: [ResourceSource] {
        appState.config.resourceSources.filter(\.enabled)
    }

    public var body: some View {
        Group {
            if appState.isReady {
                content
            } else {
                SourcesLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sourcesPageChrome(t)
        .sourcesModal(item: $modal, alignment: { $0.alignment }) { item in
            switch item {
            case .actions(let source):
                SourcesActionSheet(source: source) { action in
                    handle(action, for: source)
                }
            case .confirmDelete(let source):
                SourcesDeleteDialog(
                    source: source,
                    onCancel: { modal = nil },
                    onConfirm: {
                        modal = nil
                        Task { await delete(source) }
                    }
                )
            }
        }
    }

    private var content: some View {
        let sources = enabledSources
        let webdav = sources.filter { $0.type == .webdav }
        let openlist = sources.filter { $0.type == .openlist }
        let smb = sources.filter { $0.type == .smb }
        let servers = sources.filter { $0.type == .emby || $0.type == .jellyfin }
        let horizontal: CGFloat = isMobile ? 16 : 36

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                Spacer().frame(height: isMobile ? 22 : 28)

                SourcesSectionHeader(title: "本地存储")
                SourcesGroupSection([Self.localSource], dividerIndent: 62) { source in
                    SourcesResourceTile(
                        source: source,
                        subtitle: "浏览设备上的本地文件，选择后导入媒体库",
                        identifier: "source_card_local",
                        onTap: { open(source) }
                    )
                }

                if webdav.isEmpty || smb.isEmpty {
                    Spacer().frame(height: 22)
                    SourcesSectionHeader(title: "快速添加")
                    SourcesGroupSection(quickAddSources(webdavEmpty: webdav.isEmpty, smbEmpty: smb.isEmpty), dividerIndent: 62) { source in
                        SourcesResourceTile(
                            source: source,
                            subtitle: source.type == .webdav ? "添加 WebDAV 文件源" : "添加局域网共享文件夹",
                            // 保留旧版 UI 测试在用的 `source_add_smb`。
                            identifier: source.type == .webdav ? "source_card_webdav" : "source_add_smb",
                            onTap: { open(source) }
                        )
                    }
                }

                if !webdav.isEmpty {
                    Spacer().frame(height: 22)
                    SourcesSectionHeader(title: "WebDAV")
                    savedSection(webdav)
                }
                if !openlist.isEmpty {
                    Spacer().frame(height: 22)
                    SourcesSectionHeader(title: "OpenList")
                    savedSection(openlist)
                }
                if !smb.isEmpty {
                    Spacer().frame(height: 22)
                    SourcesSectionHeader(title: "SMB / NAS")
                    savedSection(smb)
                }
                if !servers.isEmpty {
                    Spacer().frame(height: 22)
                    SourcesSectionHeader(title: "媒体服务器")
                    savedSection(servers)
                }

                Spacer().frame(height: 22)
                SourcesAddPrompt { appState.shellPush(.addResourceSource) }
                    .accessibilityIdentifier(smb.isEmpty ? "source_add_more" : "source_add_smb")
            }
            // 内边距算在 1120 的最大宽度以内（Flutter：`ConstrainedBox` 包着带 padding 的 `ListView`）。
            .padding(
                EdgeInsets(
                    top: isMobile ? 12 : 28,
                    leading: horizontal,
                    bottom: SourcesMetrics.bottomScrollClearance(isMobile),
                    trailing: horizontal
                )
            )
            .frame(maxWidth: 1120)
            .frame(maxWidth: .infinity)
        }
    }

    private func quickAddSources(webdavEmpty: Bool, smbEmpty: Bool) -> [ResourceSource] {
        var result: [ResourceSource] = []
        if webdavEmpty { result.append(Self.quickWebDav) }
        if smbEmpty { result.append(Self.quickSmb) }
        return result
    }

    private func savedSection(_ sources: [ResourceSource]) -> some View {
        SourcesGroupSection(sources, dividerIndent: 62) { source in
            SourcesResourceTile(
                source: source,
                identifier: "resource_source_\(source.id)",
                onTap: { open(source) },
                onMore: { modal = .actions(source) }
            )
            #if os(macOS)
            // 桌面端惯例：右键菜单提供与「更多操作」面板相同的入口。
            .contextMenu {
                Button("管理已导入资源") { open(source) }
                Button("导入新资源") { open(source) }
                Button("编辑文件源") {
                    appState.shellPush(.editResourceSource(type: source.type, sourceId: source.id))
                }
                Divider()
                Button("删除文件源", role: .destructive) {
                    modal = .confirmDelete(source)
                }
            }
            #endif
        }
    }

    // MARK: 页头

    private var header: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                SourcesText("资源库", size: isMobile ? 30 : 26, weight: .heavy, color: t.textPrimary, tracking: -0.9)
                SourcesText(
                    isMobile ? "管理你的本地与网络文件源" : "连接、浏览并导入你的网络资源",
                    size: 13,
                    color: t.textSecondary
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            SourcesCircleButton(icon: "arrow.clockwise", size: 38, circle: isMobile) {
                Task {
                    await appState.sourcesReloadConfig()
                    appState.showToast("已刷新资源源列表")
                }
            }
            .accessibilityIdentifier("sources_refresh_button")
            .accessibilityLabel("刷新")

            Spacer().frame(width: 10)

            SourcesCircleButton(icon: "plus", size: 38, circle: isMobile, accent: true) {
                appState.shellPush(.addResourceSource)
            }
            .accessibilityIdentifier("sources_add_button")
            .accessibilityLabel("添加文件源")
        }
    }

    // MARK: 行为

    private func open(_ source: ResourceSource) {
        switch source.type {
        case .local:
            appState.shellPush(.localFolders)
        case .webdav:
            appState.shellPush(.webDavBrowser(source))
        case .openlist:
            appState.shellPush(.openListBrowser(source))
        case .smb:
            appState.shellPush(.smbBrowser(source))
        case .emby, .jellyfin:
            appState.shellPush(.embyBrowser(source))
        case .cloud:
            appState.showToast("当前版本不支持该来源类型")
        }
    }

    private func handle(_ action: SourcesSourceAction?, for source: ResourceSource) {
        switch action {
        case .browse, .importNew:
            modal = nil
            open(source)
        case .edit:
            modal = nil
            appState.shellPush(.editResourceSource(type: source.type, sourceId: source.id))
        case .delete:
            // 同一个模态层里从底部面板切到确认对话框。
            modal = .confirmDelete(source)
        case nil:
            modal = nil
        }
    }

    private func delete(_ source: ResourceSource) async {
        await appState.sourcesDelete(id: source.id)
        appState.showToast("已删除资源源「\(source.name)」")
    }
}

// MARK: - 模态状态

private enum SourcesPageModal: Identifiable, Equatable {
    case actions(ResourceSource)
    case confirmDelete(ResourceSource)

    var id: String {
        switch self {
        case .actions(let source): return "actions_\(source.id)"
        case .confirmDelete(let source): return "delete_\(source.id)"
        }
    }

    var alignment: Alignment {
        switch self {
        case .actions: return .bottom
        case .confirmDelete: return .center
        }
    }
}

private enum SourcesSourceAction {
    case browse, importNew, edit, delete
}

// MARK: - 资源源行（_ResourceTile）

extension ResourceSourceType {
    /// 对应 Flutter `ResourceSourceTypePresentation.icon`。
    var sourcesIconName: String {
        switch self {
        case .local: return SourcesIcon.folderCopy
        case .webdav: return "cloud"
        case .openlist: return "server.rack"
        case .smb: return SourcesIcon.storage
        // `ondemand_video` 是带底座的屏幕 + 播放键；`live_tv` 是不带底座的电视 + 播放键。
        case .emby: return "play.tv"
        case .jellyfin: return "play.rectangle"
        case .cloud: return "cloud.fill"
        }
    }
}

private struct SourcesResourceTile: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let source: ResourceSource
    var subtitle: String?
    var identifier: String
    let onTap: () -> Void
    var onMore: (() -> Void)?

    /// Material `IconButton` 的点击区域：移动端 48、桌面端（紧凑密度）40。
    private var moreButtonSize: CGFloat { appState.usesSidebarLayout ? 40 : 48 }

    var body: some View {
        let imported = !source.importedPaths.isEmpty
        ZStack {
            SourcesInkRow(action: onTap) {
                HStack(spacing: 0) {
                    SourcesIconPlate(icon: source.type.sourcesIconName, size: 36, radius: 10, iconSize: 19)
                    VStack(alignment: .leading, spacing: 3) {
                        SourcesText(source.name, size: 15.5, weight: .semibold, color: t.textPrimary, tracking: -0.2)
                        SourcesText(subtitle ?? source.displayEndpoint, size: 12, color: t.textMuted)
                    }
                    .padding(.leading, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if imported {
                        SourcesText("已导入", size: 11, weight: .semibold, color: t.success)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(t.successSoft))
                            .padding(.trailing, 8)
                    }

                    if onMore != nil {
                        // 「更多」按钮的占位；真正可点的按钮叠在行的上层，避免按钮嵌套。
                        Color.clear.frame(width: moreButtonSize, height: moreButtonSize)
                    } else {
                        SourcesIcon(name: "chevron.right", size: 19)
                            .foregroundStyle(t.textMuted)
                    }
                }
                .padding(EdgeInsets(top: 13, leading: 14, bottom: 13, trailing: 12))
            }
            .accessibilityIdentifier(identifier)

            if let onMore {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Button(action: onMore) {
                        SourcesIcon(name: "ellipsis", size: 24, weight: .bold)
                            .foregroundStyle(t.textSecondary)
                            .frame(width: moreButtonSize, height: moreButtonSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("更多操作")
                    .accessibilityLabel("更多操作")
                    .accessibilityIdentifier("\(identifier)_more")
                    .sourcesPointerCursor()
                }
                .padding(.trailing, 12)
            }
        }
    }
}

// MARK: - 「添加新的文件源」卡片（_AddSourcePrompt）

private struct SourcesAddPrompt: View {
    @Environment(\.filmlyTokens) private var t
    let action: () -> Void

    var body: some View {
        Button {
            SourcesHaptics.light()
            action()
        } label: {
            SourcesCard(
                radius: 16,
                padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14),
                glowAccent: true
            ) {
                HStack(spacing: 0) {
                    SourcesIconPlate(icon: "plus", size: 36, radius: 10, iconSize: 20, accent: true)
                    SourcesText("添加新的文件源", size: 15, weight: .semibold, color: t.accent)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SourcesIcon(name: "chevron.right", size: 19)
                        .foregroundStyle(t.textMuted)
                }
            }
        }
        .buttonStyle(SourcesTapScaleStyle(pressedScale: 0.985))
        .sourcesPointerCursor()
    }
}

// MARK: - 底部操作面板（_SourceActionSheet）

private struct SourcesActionSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let source: ResourceSource
    let onSelect: (SourcesSourceAction?) -> Void

    @State private var dragOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(t.surface3)
                .frame(width: 36, height: 4)
                .padding(.top, 10)

            SourcesText(source.name, size: 16, weight: .bold, color: t.textPrimary)
                .padding(EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20))

            row(icon: "folder", label: "管理已导入资源", action: .browse, identifier: "source_action_browse")
            row(icon: "arrow.down.to.line", label: "导入新资源", action: .importNew, identifier: "source_action_import")
            row(icon: "pencil", label: "编辑文件源", action: .edit, identifier: "source_action_edit")
            row(icon: "trash", label: "删除文件源", action: .delete, identifier: "source_action_delete")

            Rectangle()
                .fill(t.divider)
                .frame(height: 0.5)
                .frame(height: 1)

            row(icon: "xmark", label: "取消", action: nil, identifier: "source_action_cancel")
        }
        .frame(maxWidth: 640)
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(t.surface1)
                .sourcesFloatingShadow(t)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .padding(10)
        .offset(y: dragOffset)
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    dragOffset = max(0, value.translation.height)
                }
                .onEnded { value in
                    if value.translation.height > 80 {
                        onSelect(nil)
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            dragOffset = 0
                        }
                    }
                }
        )
    }

    /// Material 3 `ListTile`：单行高 56（桌面紧凑密度 48）、左 16 右 24、图标 24 与标题间距 16，
    /// 标题继承 `bodyLarge` 的字距 0.5。
    private func row(icon: String, label: String, action: SourcesSourceAction?, identifier: String) -> some View {
        let isDelete = action == .delete
        return SourcesInkRow(action: { onSelect(action) }) {
            HStack(spacing: 16) {
                SourcesIcon(name: icon, size: 24)
                    .foregroundStyle(isDelete ? t.danger : t.textSecondary)
                SourcesText(
                    label,
                    size: 14.5,
                    weight: isDelete ? .semibold : .medium,
                    color: isDelete ? t.danger : t.textPrimary,
                    tracking: 0.5,
                    height: 1.5
                )
                Spacer(minLength: 0)
            }
            .padding(.leading, 16)
            .padding(.trailing, 24)
            .frame(height: appState.usesSidebarLayout ? 48 : 56)
        }
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - 删除确认对话框

private struct SourcesDeleteDialog: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let source: ResourceSource
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        // Material `AlertDialog`：宽度随内容收缩（最小 280、最大 560），操作按钮右对齐。
        VStack(alignment: .trailing, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                // 标题继承 `headlineSmall`（字距 0、行高 1.33），正文继承 `bodyMedium`。
                SourcesText(
                    "删除「\(source.name)」？",
                    size: 17, weight: .bold, color: t.textPrimary, tracking: 0, height: 1.33, lines: nil
                )
                SourcesText(
                    "只会移除保存的连接信息，不会删除远端文件。",
                    size: 13.5, color: t.textSecondary, lines: nil
                )
            }
            .frame(minWidth: 232, alignment: .leading)

            HStack(spacing: 8) {
                SourcesButton("取消", variant: .ghost, height: 36, horizontalPadding: 14, action: onCancel)
                    .accessibilityIdentifier("source_delete_cancel_button")
                SourcesButton("删除", variant: .danger, height: 36, horizontalPadding: 16, action: onConfirm)
                    .accessibilityIdentifier("source_delete_confirm_button")
            }
            .padding(.top, 24)
        }
        // 宽屏下按内容收缩（上限 560）；手机上受屏宽限制自动换行。
        .frame(maxWidth: appState.usesSidebarLayout ? 512 : nil)
        .fixedSize(horizontal: appState.usesSidebarLayout, vertical: false)
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(t.surface1)
                .sourcesFloatingShadow(t)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .padding(.horizontal, 40)
        .accessibilityAddTraits(.isModal)
    }
}
