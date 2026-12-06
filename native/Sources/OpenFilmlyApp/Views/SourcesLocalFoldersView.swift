import OpenFilmlyCore
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

// 移植自 lib/features/sources/local_folders_page.dart

/// 本地目录管理页：添加 / 移除文件夹并触发扫描。
///
/// - macOS：用系统文件夹选择面板添加目录，递归扫描其中的视频；
/// - iOS：用系统文件选择器挑选视频，复制到应用目录后入库。
public struct LocalFoldersView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var scanning = false
    @State private var enriching = false
    @State private var showVideoImporter = false

    public init() {}

    /// 这一页的文案与行为按平台区分（iOS 只能导入文件，桌面端可以直接挂目录）。
    private var isMobilePlatform: Bool { SourcesMetrics.isIOS }

    public var body: some View {
        let isMobile = !appState.usesSidebarLayout
        let hPad = SourcesMetrics.pageHorizontalPadding(isMobile)
        Group {
            if appState.isReady {
                content(folders: appState.config.selectedFolders)
                    .padding(EdgeInsets(top: isMobile ? 12 : 28, leading: hPad, bottom: 24, trailing: hPad))
            } else {
                SourcesLoadingIndicator()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sourcesPageChrome(t)
        #if os(iOS)
        .fileImporter(
            isPresented: $showVideoImporter,
            allowedContentTypes: Self.videoContentTypes,
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task { await importMobileFiles(urls) }
        }
        #endif
    }

    private func content(folders: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SourcesPageHeader(
                title: isMobilePlatform ? "本地视频" : "本地目录",
                subtitle: isMobilePlatform
                    ? "已添加 \(folders.count) 个导入目录。"
                    : "已添加 \(folders.count) 个文件夹，用于扫描本地影片。",
                backIdentifier: "local_folders_back_button",
                onBack: { appState.sourcesGoBack() }
            )
            Spacer().frame(height: 24)
            SourcesText(
                isMobilePlatform
                    ? "从系统文件选择器导入视频，文件会复制到应用目录并加入媒体库。"
                    : "选择包含影片的文件夹，系统会递归扫描所有视频文件并导入媒体库。",
                size: 14,
                color: t.textSecondary,
                lines: nil
            )
            Spacer().frame(height: 24)
            VStack(alignment: .leading, spacing: 10) {
                SourcesButton(
                    isMobilePlatform ? "导入视频" : "添加文件夹",
                    icon: isMobilePlatform ? SourcesIcon.videoFile : "folder.fill.badge.plus",
                    variant: .accent,
                    expanded: isMobilePlatform,
                    action: { addFolder() }
                )
                .accessibilityIdentifier("local_folders_add_button")

                HStack(spacing: 10) {
                    SourcesButton(
                        scanning ? "扫描中…" : "扫描全部",
                        icon: "arrow.clockwise",
                        loading: scanning,
                        expanded: true,
                        horizontalPadding: 12,
                        action: scanning || folders.isEmpty ? nil : { Task { await scanAll() } }
                    )
                    .accessibilityIdentifier("local_folders_scan_button")
                    SourcesButton(
                        enriching ? "抓取中…" : "补全元数据",
                        icon: "sparkles",
                        loading: enriching,
                        expanded: true,
                        horizontalPadding: 12,
                        action: enriching ? nil : { Task { await refreshMetadata(forceAll: true) } }
                    )
                    .accessibilityIdentifier("local_folders_refresh_metadata_button")
                }
            }
            Spacer().frame(height: 24)
            if folders.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(folders, id: \.self) { folder in
                            folderTile(folder)
                        }
                    }
                    .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            SourcesIcon(name: "folder", size: 34)
                .foregroundStyle(t.textMuted)
                .frame(width: 78, height: 78)
                .background(
                    RoundedRectangle(cornerRadius: 24)
                        .fill(t.surface2)
                        .sourcesCardShadow(t)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
            SourcesText(
                isMobilePlatform ? "还没有导入本地视频" : "还没有添加文件夹",
                size: 20, weight: .bold, color: t.textPrimary, tracking: -0.4
            )
            .padding(.top, 20)
            SourcesText(
                isMobilePlatform
                    ? "点击上方“导入视频”选择设备中的本地视频。"
                    : "点击上方“添加文件夹”选择包含影片的目录。",
                size: 14, color: t.textSecondary, lines: nil, alignment: .center
            )
            .padding(.top, 10)
        }
    }

    private func folderTile(_ path: String) -> some View {
        SourcesCard(radius: 16, padding: EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16)) {
            HStack(spacing: 0) {
                SourcesIconPlate(icon: "folder.fill", size: 42, radius: 12, iconSize: 22, bordered: true)
                SourcesText(path, size: 14, weight: .medium, color: t.textPrimary)
                    .padding(.leading, 14)
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(path)
                Button {
                    SourcesHaptics.light()
                    Task { await appState.sourcesRemoveLocalFolder(path) }
                } label: {
                    SourcesIcon(name: "xmark", size: 17)
                        .foregroundStyle(t.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(t.surface2))
                        .overlay(Circle().strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                }
                .buttonStyle(SourcesTapScaleStyle(pressedScale: 0.9))
                .sourcesPointerCursor()
                .accessibilityLabel("移除")
                .accessibilityIdentifier("local_folder_remove_\(path)")
            }
        }
    }

    // MARK: 行为

    private func addFolder() {
        #if os(iOS)
        showVideoImporter = true
        #else
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "选择此文件夹"
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                let message = await appState.sourcesAddLocalFolder(url)
                appState.showToast(message)
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
        #endif
    }

    #if os(iOS)
    /// 对应 Flutter `XTypeGroup(extensions: mp4 / mkv / avi / mov / m4v / webm / ts / m2ts)`。
    private static let videoContentTypes: [UTType] = {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .avi, .mpeg2TransportStream]
        for ext in ["mkv", "webm", "m4v", "ts", "m2ts"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }()

    private func importMobileFiles(_ urls: [URL]) async {
        scanning = true
        defer { scanning = false }
        let message = await appState.sourcesImportPickedVideos(urls)
        if !message.isEmpty {
            appState.showToast(message)
        }
    }
    #endif

    private func scanAll() async {
        scanning = true
        defer { scanning = false }
        let message = await appState.sourcesScanAllLocalFolders()
        appState.showToast(message)
    }

    /// 强制刷新全部条目的 TMDB 元数据（`forceAll == false` 时只补缺海报的条目）。
    private func refreshMetadata(forceAll: Bool) async {
        enriching = true
        defer { enriching = false }
        let message = await appState.sourcesRefreshMetadata(forceAll: forceAll)
        appState.showToast(message)
    }
}
