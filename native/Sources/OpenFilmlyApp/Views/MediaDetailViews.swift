import CoreText
import OpenFilmlyCore
import SwiftUI

// MARK: - 作品详情页（移植自 lib/features/library/media_detail_page.dart）

/// 单个媒体条目（电影 / 剧集）的详情页。
///
/// - iOS / iPadOS：沉浸式全出血顶图 + 随滚动渐显的磨砂顶栏（`_MobileImmersiveDetailScaffold`）。
/// - macOS：紧凑顶栏（返回 + 片名）+ 可滚动正文（`_DetailTopBar`）。
public struct MediaDetailView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public let mediaId: String

    @State private var model: MediaDetailModel
    @State private var modal: MediaDetailModal?
    /// iOS：分集弹层里点了「播放本集」，等弹层完全收起后再起播。
    @State private var episodeToPlayAfterDismiss: Episode?

    public init(mediaId: String) {
        self.mediaId = mediaId
        _model = State(initialValue: MediaDetailModel(mediaId: mediaId))
    }

    /// Flutter 用整窗宽度（含侧边栏）计算封面高度，这里把壳层侧边栏的宽度补回去。
    private static let sidebarWidth: CGFloat = ShellSidebarView.width

    public var body: some View {
        GeometryReader { geo in
            page(contentWidth: geo.size.width, topInset: geo.safeAreaInsets.top)
                .onAppear {
                    FilmlyLog.info(.ui, "MediaDetailView onAppear", [
                        "mediaId": mediaId,
                        "width": "\(Int(geo.size.width.rounded()))",
                    ])
                }
                .onDisappear {
                    FilmlyLog.info(.ui, "MediaDetailView onDisappear", [
                        "mediaId": mediaId,
                        "width": "\(Int(geo.size.width.rounded()))",
                    ])
                }
        }
        .mediaDetailDefaultTracking()
        .background(t.canvas.ignoresSafeArea())
        // 系统导航栏 / 窗口工具栏的隐藏与 iOS 边缘右滑返回由壳层对所有压栈页统一处理。
        .task(id: "\(mediaId)|\(appState.isReady)") {
            await model.start(appState: appState)
        }
        .onChange(of: appState.activePlayback?.id) { _, playing in
            // 播放器关闭后刷新续播断点与各集进度条。
            if playing == nil {
                Task { await model.refreshProgress() }
            }
        }
        #if os(iOS)
        // 移动端：三种弹层都是系统底部弹层（各自在内容里声明高度档位）。
        .sheet(item: $modal, onDismiss: {
            // 弹层还在收起动画里就呈现全屏播放器，会让播放器先出现又被系统短暂移除，
            // 起播流程被中断后一直停在加载态；因此等弹层收完再打开播放器。
            guard let episode = episodeToPlayAfterDismiss else { return }
            episodeToPlayAfterDismiss = nil
            Task { await model.playEpisode(episode) }
        }) { modal in
            modalContent(modal)
                .mediaDetailDefaultTracking()
                .environment(appState)
                .environment(\.filmlyTokens, t)
        }
        #else
        // 桌面端：窗口内浮层，点击遮罩或按 Esc 关闭（对应 Flutter showDialog / showModalBottomSheet）。
        .overlay {
            if let modal {
                MediaDetailDesktopModalLayer(
                    placement: modal.desktopPlacement,
                    barrierOpacity: modal.desktopBarrierOpacity,
                    onDismiss: { self.modal = nil }
                ) {
                    modalContent(modal)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: modal?.id)
        #endif
    }

    @ViewBuilder
    private func modalContent(_ modal: MediaDetailModal) -> some View {
        if let media = model.media {
            switch modal {
            case .rematch:
                MediaDetailRematchDialog(media: media, onClose: { self.modal = nil }) {
                    await model.reloadAfterRematch()
                }
            case .episode(let episode):
                MediaDetailEpisodeSheet(episode: episode, show: media, model: model) {
                    #if os(iOS)
                    episodeToPlayAfterDismiss = episode
                    self.modal = nil
                    #else
                    self.modal = nil
                    Task { await model.playEpisode(episode) }
                    #endif
                }
            case .overview:
                MediaDetailFullOverview(
                    text: (media.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    title: media.title
                ) {
                    self.modal = nil
                }
            }
        }
    }

    @ViewBuilder
    private func page(contentWidth: CGFloat, topInset: CGFloat) -> some View {
        switch model.phase {
        case .loading:
            MediaDetailSpinner()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            MediaDetailErrorState(message: "加载详情失败：\(message)") {
                Task { await model.retry() }
            }
        case .missing:
            notFound
        case .loaded:
            if let media = model.media {
                loaded(media, contentWidth: contentWidth, topInset: topInset)
            }
        }
    }

    // MARK: 未找到

    private var notFound: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                MediaDetailTapScale(pressedScale: 0.92, action: { dismiss() }) {
                    MediaDetailIcon(systemName: "chevron.left", size: 22)
                        .foregroundStyle(t.textPrimary)
                        .frame(width: 38, height: 38)
                        .background(
                            RoundedRectangle(
                                cornerRadius: MediaDetailPlatform.isMobile ? 19 : 11,
                                style: .continuous
                            )
                            .fill(t.surface1)
                        )
                        .overlay(
                            RoundedRectangle(
                                cornerRadius: MediaDetailPlatform.isMobile ? 19 : 11,
                                style: .continuous
                            )
                            .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                        )
                        .mediaDetailCardShadow(t)
                }
                .accessibilityLabel("返回")
                .accessibilityIdentifier("detail_back_button")
                Text("媒体详情")
                    .font(.system(size: 26, weight: .heavy))
                    .tracking(-0.7)
                    .foregroundStyle(t.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("未找到该媒体")
                .font(.system(size: 14))
                .foregroundStyle(t.textSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(EdgeInsets(top: 28, leading: 32, bottom: 0, trailing: 32))
    }

    // MARK: 正文

    @ViewBuilder
    private func loaded(_ media: Media, contentWidth: CGFloat, topInset: CGFloat) -> some View {
        let isMobile = MediaDetailPlatform.isMobile
        let backdrop = (media.backdropPath?.isEmpty == false) ? media.backdropPath : media.posterPath
        let hasArtwork = MediaDetailCoverWithIntro<EmptyView>.hasRenderableArtwork(
            backdrop: backdrop,
            poster: media.posterPath,
            imageBaseUrl: appState.config.tmdbImageBaseUrl
        )
        let content = scrollContent(media, contentWidth: contentWidth, topInset: isMobile ? topInset : 0)

        if isMobile {
            MediaDetailMobileScaffold(
                title: media.title,
                hasArtwork: hasArtwork,
                onBack: { dismiss() }
            ) {
                content
            }
        } else {
            #if os(macOS)
            // macOS 外层已由 macDesktopToolbar 提供统一返回栏与标题，避免双顶栏叠加。
            ScrollView {
                content
            }
            #else
            VStack(spacing: 0) {
                MediaDetailTopBar(title: media.title) { dismiss() }
                ScrollView {
                    content
                }
            }
            #endif
        }
    }

    private func scrollContent(_ media: Media, contentWidth: CGFloat, topInset: CGFloat) -> some View {
        let isMobile = MediaDetailPlatform.isMobile
        let pagePad: CGFloat = isMobile ? 16 : 32
        let mediaWidth = contentWidth + (appState.usesSidebarLayout ? Self.sidebarWidth : 0)
        let backdrop = (media.backdropPath?.isEmpty == false) ? media.backdropPath : media.posterPath
        // 用于判断能否播放的物理路径（可能指向某一季的目录）。
        let playable = (media.fullPath?.isEmpty == false) ? (media.fullPath ?? media.path) : media.path
        let displayPath = MediaDetailLibrary.displaySourcePath(media: media, seasons: model.seasons)
        let progress = model.progress

        return VStack(alignment: .leading, spacing: 0) {
            // 封面大图 + 底部多段平滑溶入画布 + 片名 / 播放 / 简介。
            MediaDetailCoverWithIntro(
                backdrop: backdrop,
                poster: media.posterPath,
                mediaWidth: mediaWidth,
                topInset: topInset,
                imageBaseUrl: appState.config.tmdbImageBaseUrl
            ) {
                MediaDetailIntro(
                    media: media,
                    resumeProgress: model.resumeProgress,
                    progressDurationMs: progress?.durationMs,
                    completed: progress?.completed == true,
                    progressLabel: progress?.progressLabel,
                    availableWidth: contentWidth - (isMobile ? 32 : 72),
                    onPlay: playable.isEmpty ? nil : { Task { await model.play(restart: false) } },
                    onRestart: playable.isEmpty ? nil : { Task { await model.play(restart: true) } },
                    onToggleFavorite: { Task { await model.toggleFavorite() } },
                    onReMatch: { modal = .rematch },
                    onShowOverview: { modal = .overview }
                )
            }

            if media.type == .tv {
                episodesSection(media)
                    .padding(EdgeInsets(top: 12, leading: pagePad, bottom: 28, trailing: pagePad))
            } else {
                Color.clear.frame(height: 12)
            }

            MediaDetailCastRow(model: model, media: media)
                .padding(.horizontal, pagePad)

            MediaDetailRelatedRow(model: model, mediaId: media.id)
                .padding(.horizontal, pagePad)

            VStack(alignment: .leading, spacing: 0) {
                if !displayPath.isEmpty {
                    infoBlock("片源路径", displayPath)
                }
                if let hash = media.fileHash, !hash.isEmpty {
                    Color.clear.frame(height: 16)
                    infoBlock("文件哈希", hash)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 0, leading: pagePad, bottom: isMobile ? 112 : 36, trailing: pagePad))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func episodesSection(_ media: Media) -> some View {
        switch model.seasonsState {
        case .loading:
            MediaDetailSpinner()
                .frame(maxWidth: .infinity)
        case .failed(let message):
            MediaDetailErrorState(message: "加载剧集列表失败：\(message)", compact: true) {
                Task { await model.retrySeasons() }
            }
        case .loaded(let seasons):
            if seasons.isEmpty {
                Text("暂无剧集数据。扫描包含 S01E01 等命名的文件后，剧集将自动出现在这里。")
                    .font(.system(size: 14))
                    .mediaDetailLineHeight(fontSize: 14, multiple: 1.5)
                    .foregroundStyle(t.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(t.surface1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                    )
                    .mediaDetailCardShadow(t)
            } else {
                MediaDetailSeasonBrowser(
                    seasons: seasons,
                    show: media,
                    model: model,
                    onPlay: { episode in Task { await model.playEpisode(episode) } },
                    onShowDetails: { episode in modal = .episode(episode) }
                )
            }
        }
    }

    private func infoBlock(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .mediaDetailLineHeight(fontSize: 12)
                .foregroundStyle(t.textMuted)
            Text(value)
                .font(.system(size: 13))
                .mediaDetailLineHeight(fontSize: 13, multiple: 1.4)
                .foregroundStyle(t.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 弹层路由

/// 详情页的三种弹层：修正匹配、单集详情、完整简介。
private enum MediaDetailModal: Identifiable {
    case rematch
    case episode(Episode)
    case overview

    var id: String {
        switch self {
        case .rematch: return "rematch"
        case .episode(let episode): return "episode_\(episode.id)"
        case .overview: return "overview"
        }
    }

    #if !os(iOS)
    var desktopPlacement: MediaDetailDesktopModalPlacement {
        if case .episode = self { return .bottom }
        return .center
    }

    /// 修正匹配对话框用 60% 黑色遮罩，其余沿用 Material 默认的 54%。
    var desktopBarrierOpacity: Double {
        if case .rematch = self { return 0.6 }
        return 0.54
    }
    #endif
}

// MARK: - 移动端沉浸式容器（_MobileImmersiveDetailScaffold）

private let mediaDetailScrollSpace = "mediaDetailScroll"

private struct MediaDetailScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

@Observable
@MainActor
private final class MediaDetailScrollState {
    var collapse: CGFloat = 0

    func update(offset: CGFloat, hasArtwork: Bool) {
        // 无大图封面时始终保持实底磨砂导航栏；有封面时在 24..88pt 提前完成过渡，避免按钮与状态栏/返回键重叠。
        let next: CGFloat = hasArtwork ? min(1, max(0, (offset - 24) / 64)) : 1
        if abs(next - collapse) >= 0.02 || (next == 0 && collapse != 0) || (next == 1 && collapse != 1) {
            collapse = next
        }
    }
}

/// 顶部全出血封面时返回键透明悬浮；向下滚动后快速平滑过渡为磨砂导航栏与居中片名，避免内容滚进状态栏或返回键。
/// 滚动进度由独立的 `MediaDetailScrollState` 持有，确保滚动期间仅重绘顶栏而不重建 `ScrollView` 正文。
private struct MediaDetailMobileScaffold<Content: View>: View {
    let title: String
    let hasArtwork: Bool
    let onBack: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var scrollState = MediaDetailScrollState()

    var body: some View {
        ZStack(alignment: .top) {
            scrollContainer
                .ignoresSafeArea(.container, edges: [.top, .bottom])

            MediaDetailMobileTopBar(title: title, hasArtwork: hasArtwork, scrollState: scrollState, onBack: onBack)
        }
        .onAppear {
            if !hasArtwork {
                scrollState.collapse = 1
            }
        }
    }

    @ViewBuilder
    private var scrollContainer: some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            ScrollView {
                content()
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, offset in
                scrollState.update(offset: offset, hasArtwork: hasArtwork)
            }
        } else {
            ScrollView {
                content()
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: MediaDetailScrollOffsetKey.self,
                                value: -geo.frame(in: .named(mediaDetailScrollSpace)).minY
                            )
                        }
                    )
            }
            .coordinateSpace(name: mediaDetailScrollSpace)
            .onPreferenceChange(MediaDetailScrollOffsetKey.self) { offset in
                scrollState.update(offset: offset, hasArtwork: hasArtwork)
            }
        }
    }
}

private struct MediaDetailMobileTopBar: View {
    @Environment(\.filmlyTokens) private var t

    let title: String
    let hasArtwork: Bool
    let scrollState: MediaDetailScrollState
    let onBack: () -> Void

    var body: some View {
        let collapse = hasArtwork ? scrollState.collapse : 1
        HStack(spacing: 0) {
            MediaDetailTapScale(pressedScale: 0.92, action: onBack) {
                ZStack {
                    // Color.lerp(黑 42% → 表层 94%)。
                    Circle().fill(Color.black.opacity(0.42)).opacity(1 - collapse)
                    Circle().fill(t.surface1.opacity(0.96)).opacity(collapse)
                    Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8).opacity(1 - collapse)
                    Circle().strokeBorder(t.borderSubtle, lineWidth: 0.8).opacity(collapse)
                    MediaDetailIcon(systemName: "chevron.left", size: 26, scale: 0.56)
                        .foregroundStyle(Color.white)
                        .opacity(1 - collapse)
                    MediaDetailIcon(systemName: "chevron.left", size: 26, scale: 0.56)
                        .foregroundStyle(t.textPrimary)
                        .opacity(collapse)
                }
                .frame(width: 38, height: 38)
            }
            .accessibilityLabel("返回")
            .accessibilityIdentifier("detail_back_button")

            Group {
                if collapse > 0.01 {
                    Text(title)
                        .font(.system(size: 16.5, weight: .bold))
                        .tracking(-0.25)
                        .foregroundStyle(t.textPrimary.opacity(collapse))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                } else {
                    Color.clear.frame(maxWidth: .infinity)
                }
            }
            .frame(height: 38)
            .padding(.leading, 10)

            Color.clear.frame(width: 48, height: 1)
        }
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 8, trailing: 12))
        .background {
            // 顶栏本体留在安全区内，底色与磨砂向上延伸盖住状态栏区域，完全挡住滚上来的按钮/正文。
            ZStack {
                if collapse < 0.99 {
                    LinearGradient(
                        colors: [Color.black.opacity(0.42 * (1 - collapse)), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                if collapse > 0.01 {
                    Rectangle().fill(.ultraThinMaterial).opacity(collapse)
                }
                t.canvas.opacity(0.97 * collapse)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(t.divider.opacity(collapse))
                .frame(height: 0.6)
        }
    }
}

// MARK: - 桌面端顶栏（_DetailTopBar）

/// 顶部导航：返回 + 紧凑片名。收藏 / 修正匹配放在大标题右侧（见 `MediaDetailIntro`）。
private struct MediaDetailTopBar: View {
    @Environment(\.filmlyTokens) private var t
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            MediaDetailActionIconButton(systemName: "chevron.left", iconSize: 28, iconScale: 0.62, action: onBack)
                .accessibilityLabel("返回")
                .accessibilityIdentifier("detail_back_button")
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(t.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 12))
    }
}

// MARK: - 操作图标按钮（_ActionIconButton）

struct MediaDetailActionIconButton: View {
    @Environment(\.filmlyTokens) private var t

    let systemName: String
    var iconSize: CGFloat = 22
    var iconScale: CGFloat = 0.74
    var tint: Color?
    /// `true` 时为 48×48 的卡片式按钮（移动端）；否则为桌面端的无底图标按钮：
    /// Material 3 的 `IconButton` 在 `VisualDensity.compact` 下高 32、宽为「图标 + 左右各 8」。
    var elevated = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        if elevated {
            MediaDetailTapScale(pressedScale: 0.93, action: action) {
                MediaDetailIcon(systemName: systemName, size: 21, scale: iconScale)
                    .foregroundStyle(tint ?? t.textPrimary)
                    .frame(width: 48, height: 48)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(t.surface1))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                    )
                    .mediaDetailCardShadow(t)
            }
        } else {
            Button(action: action) {
                MediaDetailIcon(systemName: systemName, size: iconSize, scale: iconScale)
                    .foregroundStyle(tint ?? t.textPrimary)
                    .frame(width: iconSize + 16, height: max(32, iconSize))
                    .background(Circle().fill(t.textPrimary.opacity(hovered ? 0.08 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}

// MARK: - 封面 + 简介连续区块（_CoverWithIntro）

/// 封面顶部带柔和压暗，底部多段梯度溶入画布背景色；简介区向上叠进封面底部。
private struct MediaDetailCoverWithIntro<Intro: View>: View {
    @Environment(\.filmlyTokens) private var t

    let backdrop: String?
    let poster: String?
    /// 整窗宽度（Flutter `MediaQuery.sizeOf(context).width`）。
    let mediaWidth: CGFloat
    /// 移动端状态栏高度；桌面端为 0。
    let topInset: CGFloat
    let imageBaseUrl: String
    @ViewBuilder let intro: () -> Intro

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(upper, max(lower, value))
    }

    static func isRenderableArtworkPath(_ raw: String?, imageBaseUrl: String) -> Bool {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("demo://") else { return false }
        if MediaDetailLibrary.networkImageUrl(value, size: "w780", imageBaseUrl: imageBaseUrl) != nil {
            return true
        }
        // 多段绝对路径或 file:// 视作本地文件，避免在 SwiftUI body 阶段同步调用 FileManager.fileExists。
        return value.hasPrefix("file://") || (value.hasPrefix("/") && value.dropFirst().contains("/"))
    }

    static func hasRenderableArtwork(backdrop: String?, poster: String?, imageBaseUrl: String) -> Bool {
        isRenderableArtworkPath(backdrop, imageBaseUrl: imageBaseUrl)
            || isRenderableArtworkPath(poster, imageBaseUrl: imageBaseUrl)
    }

    var body: some View {
        let isMobile = MediaDetailPlatform.isMobile
        let hasArtwork = Self.hasRenderableArtwork(backdrop: backdrop, poster: poster, imageBaseUrl: imageBaseUrl)
        let hPad: CGFloat = isMobile ? 16 : 36

        if hasArtwork {
            let coverHeight = isMobile
                ? Self.clamp(mediaWidth / 1.38 + topInset, 248, 340)
                : Self.clamp(mediaWidth / 1.9, 260, 460)
            let overlap = isMobile
                ? Self.clamp(coverHeight * 0.20, 44, 68)
                : Self.clamp(coverHeight * 0.28, 72, 130)

            intro()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: coverHeight - overlap, leading: hPad, bottom: 4, trailing: hPad))
                .frame(minHeight: coverHeight, alignment: .top)
                .background(alignment: .top) {
                    ZStack(alignment: .top) {
                        coverImage
                            .frame(maxWidth: .infinity)
                            .frame(height: coverHeight)
                            .clipped()

                        if isMobile {
                            LinearGradient(
                                colors: [Color.black.opacity(0.42), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: topInset + 64)
                        }

                        // 多段平滑溶入画布底色，避免封面与内容区出现生硬割裂线。
                        LinearGradient(
                            stops: [
                                .init(color: t.canvas.opacity(0.0), location: 0.0),
                                .init(color: t.canvas.opacity(0.22), location: 0.20),
                                .init(color: t.canvas.opacity(0.60), location: 0.42),
                                .init(color: t.canvas.opacity(0.93), location: 0.64),
                                .init(color: t.canvas, location: 0.82),
                                .init(color: t.canvas, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .padding(.top, coverHeight * (isMobile ? 0.34 : 0.42))
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                }
        } else {
            // 无可用横版剧照 / 海报时收拢为空灵渐变紧凑头部，彻底消除半屏空白黑框。
            intro()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: isMobile ? topInset + 56 : 18, leading: hPad, bottom: 12, trailing: hPad))
                .background(alignment: .top) {
                    LinearGradient(
                        colors: [
                            t.accent.opacity(t.isDark ? 0.11 : 0.08),
                            t.surface2.opacity(t.isDark ? 0.24 : 0.18),
                            t.canvas.opacity(0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: isMobile ? topInset + 190 : 180)
                    .allowsHitTesting(false)
                }
        }
    }

    @ViewBuilder
    private var coverImage: some View {
        let backdropValue = backdrop ?? ""
        let hasDistinctBackdrop = !backdropValue.isEmpty && backdropValue != poster
        let path = backdropValue.isEmpty ? (poster ?? "") : backdropValue

        if path.isEmpty {
            placeholder
        } else {
            // 没有独立横幅而回退到海报时，直接复用列表页已缓存的 w500 海报，进入详情零等待。
            let maxPixelSize = hasDistinctBackdrop ? 1280 : 600
            let isLikelyLocalFile = path.hasPrefix("file://") || (path.hasPrefix("/") && path.dropFirst().contains("/"))
            if isLikelyLocalFile {
                MediaDetailFallbackImage(
                    candidates: [],
                    localFallbackPath: path,
                    alignment: .top,
                    maxPixelSize: maxPixelSize
                ) { _ in placeholder }
            } else {
                MediaDetailFallbackImage(
                    candidates: candidates(path: path, hasDistinctBackdrop: hasDistinctBackdrop),
                    localFallbackPath: poster,
                    alignment: .top,
                    maxPixelSize: maxPixelSize
                ) { _ in placeholder }
            }
        }
    }

    private func candidates(path: String, hasDistinctBackdrop: Bool) -> [String] {
        let primary = MediaDetailLibrary.networkImageUrl(
            path,
            size: hasDistinctBackdrop ? "w1280" : "w500",
            imageBaseUrl: imageBaseUrl
        )
        let fallbackPoster = hasDistinctBackdrop
            ? MediaDetailLibrary.networkImageUrl(poster, size: "w500", imageBaseUrl: imageBaseUrl)
            : nil
        var result: [String] = []
        if let primary { result.append(primary) }
        if let fallbackPoster, fallbackPoster != primary { result.append(fallbackPoster) }
        return result
    }

    private var placeholder: some View {
        LinearGradient(colors: [t.surface2, t.surface3], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - 简介区（_DetailIntro）

/// 片名（+ 修正匹配 / 收藏）→ [播放 | 元信息 + 两行简介]。
private struct MediaDetailIntro: View {
    @Environment(\.filmlyTokens) private var t

    let media: Media
    let resumeProgress: PlaybackProgress?
    let progressDurationMs: Int?
    let completed: Bool
    let progressLabel: String?
    /// 简介区可用宽度（桌面端据此在 560 处切换横排 / 竖排）。
    let availableWidth: CGFloat
    let onPlay: (() -> Void)?
    let onRestart: (() -> Void)?
    let onToggleFavorite: () -> Void
    let onReMatch: () -> Void
    let onShowOverview: () -> Void

    private var formattedRating: String? {
        MediaDetailLibrary.formatRating(media.rating)
    }

    private var dateText: String {
        if let date = media.releaseDate, !date.isEmpty { return date }
        return media.year
    }

    private var durationText: String {
        guard let durationMs = progressDurationMs else { return "" }
        let minutes = durationMs / 60_000
        return minutes > 0 ? "\(minutes) 分钟" : ""
    }

    private var localizedGenres: [String] {
        media.genres.map(MediaDetailLibrary.localizeGenreName).filter { !$0.isEmpty }
    }

    private var metaLine: String {
        var parts: [String] = []
        if let rating = formattedRating, !rating.isEmpty { parts.append("★ \(rating)") }
        if !dateText.isEmpty { parts.append(dateText) }
        if !durationText.isEmpty { parts.append(durationText) }
        parts.append(contentsOf: localizedGenres.prefix(3))
        return parts.joined(separator: "  ")
    }

    private var playLabel: String { resumeProgress != nil ? "继续播放" : "播放" }
    private var restartLabel: String { completed ? "重新播放" : "从头播放" }
    private var showRestart: Bool { resumeProgress != nil || completed }

    private var overview: String {
        (media.overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var title: some View {
        let display = TitleCleanup.titleLooksDirty(media.title)
            ? TitleCleanup.cleanTitle(media.title)
            : media.title
        return Text(display)
            .font(.system(size: 26, weight: .heavy))
            .tracking(-0.6)
            .foregroundStyle(t.textPrimary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        if MediaDetailPlatform.isMobile {
            mobileBody
        } else {
            desktopBody
        }
    }

    // MARK: 移动端

    private var mobileBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            title

            if formattedRating != nil || !dateText.isEmpty || !durationText.isEmpty || !localizedGenres.isEmpty {
                MediaDetailFlowLayout(spacing: 6, runSpacing: 6) {
                    if let rating = formattedRating, !rating.isEmpty {
                        HStack(spacing: 3) {
                            MediaDetailIcon(systemName: "star.fill", size: 13, scale: 0.78)
                                .foregroundStyle(t.ratingGold)
                            Text(rating)
                                .font(.system(size: 12, weight: .bold).monospacedDigit())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .mediaDetailLineHeight(fontSize: 12)
                                .foregroundStyle(t.isDark ? t.ratingGold : Color(argb: 0xFFA0_5B09))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(t.ratingGold.opacity(0.16))
                        )
                    }
                    if !dateText.isEmpty { metaChip(dateText) }
                    if !durationText.isEmpty { metaChip(durationText) }
                    ForEach(Array(localizedGenres.prefix(3).enumerated()), id: \.offset) { _, genre in
                        metaChip(genre)
                    }
                }
                .padding(.top, 10)
            }

            HStack(spacing: 0) {
                playButton(label: playLabel, filled: true, large: true, action: onPlay)
                    .accessibilityIdentifier("detail_play_button")
                MediaDetailActionIconButton(
                    systemName: media.isFavorite ? "heart.fill" : "heart",
                    iconScale: 0.82,
                    tint: media.isFavorite ? t.danger : nil,
                    elevated: true,
                    action: onToggleFavorite
                )
                .accessibilityLabel(media.isFavorite ? "取消收藏" : "收藏")
                .accessibilityIdentifier("detail_favorite_button")
                .padding(.leading, 10)
                MediaDetailActionIconButton(
                    systemName: MediaDetailSymbol.rematch,
                    iconScale: 0.9,
                    elevated: true,
                    action: onReMatch
                )
                    .accessibilityLabel("修正影片匹配")
                    .accessibilityIdentifier("detail_re-match_button")
                    .padding(.leading, 8)
            }
            .padding(.top, 16)

            if showRestart {
                HStack(spacing: 12) {
                    playButton(label: restartLabel, filled: false, large: false, action: onRestart)
                        .accessibilityIdentifier("detail_restart_button")
                    if resumeProgress != nil, let progressLabel {
                        Text("上次播放到 \(progressLabel)")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(t.textMuted)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.top, 10)
            }

            if !overview.isEmpty {
                MediaDetailClampedOverview(text: overview, availableWidth: availableWidth, onShowFull: onShowOverview)
                    .padding(.top, 16)
            } else if media.tmdbId != nil {
                Text("暂无剧情简介")
                    .font(.system(size: 13))
                    .mediaDetailLineHeight(fontSize: 13, multiple: 1.5)
                    .foregroundStyle(t.textMuted)
                    .padding(.top, 14)
            }
        }
    }

    private func metaChip(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 12, weight: .medium))
            .mediaDetailLineHeight(fontSize: 12)
            .foregroundStyle(t.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(t.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
    }

    // MARK: 桌面端

    private var desktopBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                title
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                    MediaDetailActionIconButton(systemName: MediaDetailSymbol.rematch, iconScale: 0.92, action: onReMatch)
                        .help("修正影片匹配")
                        .accessibilityLabel("修正影片匹配")
                        .accessibilityIdentifier("detail_re-match_button")
                    MediaDetailActionIconButton(
                        systemName: media.isFavorite ? "heart.fill" : "heart",
                        iconScale: 0.84,
                        tint: media.isFavorite ? t.danger : nil,
                        action: onToggleFavorite
                    )
                    .help(media.isFavorite ? "取消收藏" : "收藏")
                    .accessibilityLabel(media.isFavorite ? "取消收藏" : "收藏")
                    .accessibilityIdentifier("detail_favorite_button")
                }
            }

            if availableWidth >= 560 {
                HStack(alignment: .top, spacing: 20) {
                    playColumn
                    infoColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    playColumn
                    if resumeProgress != nil, let progressLabel {
                        Text("上次播放到 \(progressLabel)")
                            .font(.system(size: 12))
                            .mediaDetailLineHeight(fontSize: 12)
                            .foregroundStyle(t.textMuted)
                            .padding(.top, 8)
                    }
                    if !metaLine.isEmpty || !overview.isEmpty {
                        infoColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 14)
                    }
                }
            }
        }
    }

    private var playColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            playButton(label: playLabel, filled: true, large: false, action: onPlay)
                .accessibilityIdentifier("detail_play_button")
            if showRestart {
                playButton(label: restartLabel, filled: false, large: false, action: onRestart)
                    .accessibilityIdentifier("detail_restart_button")
            }
        }
    }

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !metaLine.isEmpty {
                Text(metaLine)
                    .font(.system(size: 13, weight: .medium))
                    .mediaDetailLineHeight(fontSize: 13, multiple: 1.3)
                    .foregroundStyle(t.textSecondary)
                    .lineLimit(1)
            }
            if !overview.isEmpty {
                MediaDetailClampedOverview(
                    text: overview,
                    availableWidth: max(220, availableWidth - 200),
                    onShowFull: onShowOverview
                )
                .padding(.top, metaLine.isEmpty ? 0 : 6)
            }
        }
    }

    // MARK: 播放按钮

    private func playButton(label: String, filled: Bool, large: Bool, action: (() -> Void)?) -> some View {
        let enabled = action != nil
        let radius: CGFloat = large ? 14 : 10
        return MediaDetailTapScale(pressedScale: 0.97, action: action) {
            HStack(spacing: 6) {
                MediaDetailIcon(
                    systemName: filled ? "play.fill" : "arrow.counterclockwise",
                    size: large ? 22 : 20,
                    weight: filled ? .semibold : .bold,
                    scale: filled ? 0.62 : 0.68
                )
                Text(label)
                    .font(.system(size: large ? 15 : 13.5, weight: .bold))
                    .tracking(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: !large, vertical: false)
            }
            .foregroundStyle(filled ? t.onPrimary : t.textPrimary)
            .padding(.horizontal, large ? 20 : 18)
            .frame(maxWidth: large ? .infinity : nil)
            .frame(height: large ? 48 : 40)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(filled ? t.primary.opacity(enabled ? 1 : 0.45) : t.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(filled ? Color.clear : t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )
            .shadow(
                color: filled ? Color.black.opacity(enabled ? 0.20 : 0.05) : Color.clear,
                radius: 7,
                x: 0,
                y: 6
            )
        }
    }
}

// MARK: - 两行简介 + 「更多」（_ClampedOverview）

/// 固定两行简介；被截断时在第二行行尾放一个强调色「更多」，点开完整简介。
/// 使用 CoreText 同步测量行数，彻底避免在详情滚动容器内嵌 `GeometryReader + PreferenceKey` 造成布局回流卡顿。
private struct MediaDetailClampedOverview: View {
    @Environment(\.filmlyTokens) private var t

    let text: String
    let availableWidth: CGFloat
    let onShowFull: () -> Void

    private static let fontSize: CGFloat = 13
    private static let lineHeight: CGFloat = 13 * 1.55
    /// 「更多」两字的宽度（13pt × 2 + 字距）+ 2pt 余量。
    private static let moreWidth: CGFloat = 28.5

    private var overflows: Bool {
        Self.isTruncated(text, width: availableWidth)
    }

    private var bodyText: some View {
        Text(text)
            .font(.system(size: Self.fontSize))
            .mediaDetailLineHeight(fontSize: Self.fontSize, multiple: 1.55)
            .foregroundStyle(t.textSecondary)
    }

    var body: some View {
        bodyText
            .lineLimit(2)
            // 给「更多」留出位置，省略号不会压在它下面。
            .padding(.trailing, overflows ? Self.moreWidth : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                if overflows {
                    ZStack(alignment: .bottomTrailing) {
                        // 正文向「更多」柔和淡出。
                        LinearGradient(
                            colors: [t.canvas.opacity(0), t.canvas],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 28, height: Self.lineHeight)
                        .padding(.trailing, Self.moreWidth - 8)
                        .allowsHitTesting(false)

                        Button(action: onShowFull) {
                            Text("更多")
                                .font(.system(size: Self.fontSize, weight: .semibold))
                                .foregroundStyle(t.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(height: Self.lineHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("detail_overview_more_button")
                    }
                }
            }
    }

    private static func isTruncated(_ text: String, width: CGFloat) -> Bool {
        let usableWidth = max(120, width)
        guard !text.isEmpty else { return false }
        let ctFont = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)
        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: usableWidth, height: 10_000))
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attrStr.length), path, nil)
        let lines = CTFrameGetLines(frame)
        let count = CFArrayGetCount(lines)
        if count > 2 { return true }
        if count == 2, let linePtr = CFArrayGetValueAtIndex(lines, 1) {
            let line = unsafeBitCast(linePtr, to: CTLine.self)
            let range = CTLineGetStringRange(line)
            return range.location + range.length < attrStr.length
        }
        return false
    }
}

/// 完整简介：移动端为底部弹层，桌面端为对话框。
private struct MediaDetailFullOverview: View {
    @Environment(\.filmlyTokens) private var t

    let text: String
    let title: String
    let onClose: () -> Void

    var body: some View {
        #if os(iOS)
        MediaDetailBottomSheet(maxHeightFraction: 0.72) {
            Text(title)
                .font(.system(size: 18, weight: .bold))
                .mediaDetailLineHeight(fontSize: 18)
                .foregroundStyle(t.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
                .padding(.bottom, 12)
                .accessibilityIdentifier("detail_overview_sheet_title")
        } scrollBody: {
            Text(text)
                .font(.system(size: 14.5))
                .mediaDetailLineHeight(fontSize: 14.5, multiple: 1.68)
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } footer: {
            EmptyView()
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .mediaDetailLineHeight(fontSize: 17)
                .foregroundStyle(t.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(EdgeInsets(top: 24, leading: 24, bottom: 0, trailing: 24))
                .accessibilityIdentifier("detail_overview_sheet_title")

            MediaDetailShrinkScroll(maxHeight: MediaDetailPlatform.viewportHeight * 0.5) {
                Text(text)
                    .font(.system(size: 14))
                    .mediaDetailLineHeight(fontSize: 14, multiple: 1.65)
                    .foregroundStyle(t.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(EdgeInsets(top: 16, leading: 24, bottom: 24, trailing: 24))

            HStack {
                Spacer()
                Button(action: onClose) {
                    Text("关闭")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(t.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(EdgeInsets(top: 0, leading: 24, bottom: 24, trailing: 24))
        }
        .frame(width: 528)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(t.surface1))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .shadow(color: t.floatingShadowColor, radius: 14, x: 0, y: 10)
        #endif
    }
}

// MARK: - 相关演员（_CastRow）

/// 横向圆形头像 + 姓名 + 角色。
///
/// - 缓存命中或请求成功：直接渲染横向列表（头像统一用 w185 档）；
/// - 请求失败且无缓存：显示带原因的轻量占位（重试 / 去设置）；
/// - 未匹配 TMDB 或确实没有演员数据：整块隐藏。
private struct MediaDetailCastRow: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let model: MediaDetailModel
    let media: Media

    var body: some View {
        switch model.castState {
        case .failed(let kind):
            let isConfigIssue = kind == .invalidApiKey || kind == .missingApiKey
            statusBanner(
                identifier: isConfigIssue ? "detail_cast_config_button" : "detail_cast_retry_button",
                systemName: isConfigIssue ? "gearshape.fill" : "arrow.clockwise",
                label: Self.message(for: kind)
            ) {
                if isConfigIssue {
                    appState.pushDestination(.config)
                } else {
                    Task { await model.loadCast() }
                }
            }
        case .loading:
            EmptyView()
        case .loaded(let cast):
            if cast.isEmpty {
                if media.tmdbId != nil, appState.detailTmdbApiKey.isEmpty {
                    statusBanner(
                        identifier: "detail_cast_config_button",
                        systemName: "key.fill",
                        label: "配置 TMDB Key 查看演员 · 去设置"
                    ) {
                        appState.pushDestination(.config)
                    }
                }
            } else {
                castList(cast)
            }
        }
    }

    private static func message(for kind: TmdbCreditsErrorKind) -> String {
        switch kind {
        case .timeout: return "连接 TMDB 超时 · 重试"
        case .network: return "网络请求失败 · 重试"
        case .invalidApiKey: return "TMDB Key 无效 · 去设置"
        case .missingApiKey: return "配置 TMDB Key 查看演员 · 去设置"
        case .httpError: return "演员信息加载失败 · 重试"
        }
    }

    private var sectionTitle: some View {
        Text("相关演员")
            .font(.system(size: 18, weight: .bold))
            .tracking(-0.3)
            .mediaDetailLineHeight(fontSize: 18)
            .foregroundStyle(t.textPrimary)
    }

    private func castList(_ cast: [TmdbCastMember]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(Array(cast.enumerated()), id: \.offset) { _, member in
                        castCell(member)
                    }
                }
            }
            .frame(height: 120)
        }
        .padding(.bottom, 28)
    }

    private func castCell(_ member: TmdbCastMember) -> some View {
        VStack(spacing: 0) {
            Group {
                if let url = profileUrl(member.profileUrl) {
                    MediaDetailFallbackImage(candidates: [url], maxPixelSize: 240) { _ in avatarPlaceholder }
                } else {
                    avatarPlaceholder
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(Circle())

            Text(member.name)
                .font(.system(size: 12, weight: .medium))
                .mediaDetailLineHeight(fontSize: 12)
                .foregroundStyle(t.textPrimary)
                .lineLimit(1)
                .padding(.top, 8)
            if !member.character.isEmpty {
                Text(member.character)
                    .font(.system(size: 11))
                    .mediaDetailLineHeight(fontSize: 11)
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
            }
        }
        .frame(width: 72)
    }

    private var avatarPlaceholder: some View {
        ZStack {
            t.surface2
            MediaDetailIcon(systemName: "person.fill", size: 30, weight: .regular, scale: 0.8)
                .foregroundStyle(t.textMuted)
        }
    }

    private func profileUrl(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        let imageBase = appState.config.tmdbImageBaseUrl
        if value.contains("/t/p/w500/") {
            let downsized = value.replacingOccurrences(of: "/t/p/w500/", with: "/t/p/w185/")
            return MediaDetailLibrary.networkImageUrl(downsized, size: "w185", imageBaseUrl: imageBase) ?? downsized
        }
        return MediaDetailLibrary.networkImageUrl(value, size: "w185", imageBaseUrl: imageBase) ?? value
    }

    private func statusBanner(
        identifier: String,
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle
            MediaDetailTapScale(pressedScale: 0.98, action: action) {
                HStack(spacing: 8) {
                    MediaDetailIcon(systemName: systemName, size: 16, scale: 0.82)
                        .foregroundStyle(t.accent)
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .mediaDetailLineHeight(fontSize: 13)
                        .foregroundStyle(t.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.surface2))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
            }
            .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 28)
    }
}

// MARK: - 相关推荐（_RelatedRecommendationsRow）

/// 同题材 / 高分作品的横向海报列表，点击进入对应详情。
private struct MediaDetailRelatedRow: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let model: MediaDetailModel
    let mediaId: String

    var body: some View {
        let related = model.related
        if !related.isEmpty {
            let isMobile = MediaDetailPlatform.isMobile
            let cardWidth: CGFloat = isMobile ? 116 : 134
            let rowHeight: CGFloat = (isMobile ? 174 : 200) + 46

            VStack(alignment: .leading, spacing: 14) {
                Text("相关推荐")
                    .font(.system(size: 18, weight: .bold))
                    .tracking(-0.3)
                    .mediaDetailLineHeight(fontSize: 18)
                    .foregroundStyle(t.textPrimary)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(related) { item in
                            MediaDetailRelatedCard(
                                media: item,
                                episodeCount: item.type == .tv ? (model.relatedEpisodeCounts[item.id] ?? 0) : 0,
                                imageBaseUrl: appState.config.tmdbImageBaseUrl
                            ) {
                                appState.pushDestination(.mediaDetail(item.id))
                            }
                            .frame(width: cardWidth, height: rowHeight)
                            .accessibilityIdentifier("detail_related_card_\(item.id)")
                        }
                    }
                }
                .frame(height: rowHeight)
                .mediaDetailHorizontalScrollClip()
            }
            .padding(.bottom, 28)
        }
    }
}

/// 详情页内的海报卡片（移植自 `MediaPosterCard`）：移动端纯净海报 + 轻触回弹；
/// 桌面端悬停上浮并显示播放图标。
private struct MediaDetailRelatedCard: View {
    @Environment(\.filmlyTokens) private var t

    let media: Media
    let episodeCount: Int
    let imageBaseUrl: String
    let onTap: () -> Void

    @State private var hovered = false

    private var supportsHover: Bool { !MediaDetailPlatform.isMobile }
    private var showHoverPlay: Bool { supportsHover && hovered }
    private var typeIcon: String { media.type == .tv ? "tv" : "movieclapper" }

    var body: some View {
        if supportsHover {
            Button(action: onTap) { content }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
        } else {
            MediaDetailTapScale(pressedScale: 0.96, action: onTap) { content }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            poster
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    // 极细内描边：深色下以微高光界定黑边海报，浅色下防白底融边。
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            t.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                            lineWidth: 0.6
                        )
                )
                .shadow(
                    color: Color.black.opacity(
                        t.isDark ? (showHoverPlay ? 0.55 : 0.36) : (showHoverPlay ? 0.22 : 0.14)
                    ),
                    radius: showHoverPlay ? 11 : 6.5,
                    x: 0,
                    y: showHoverPlay ? 10 : 5
                )
                .offset(y: showHoverPlay ? -4 : 0)
                .animation(.easeOut(duration: 0.2), value: showHoverPlay)

            Text(media.title)
                .font(.system(size: 13, weight: .semibold))
                .tracking(-0.2)
                .mediaDetailLineHeight(fontSize: 13, multiple: 1.25)
                .foregroundStyle(t.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
            Text(media.year.isEmpty ? "—" : media.year)
                .font(.system(size: 11).monospacedDigit())
                .mediaDetailLineHeight(fontSize: 11)
                .foregroundStyle(t.textMuted)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .contentShape(Rectangle())
    }

    private var poster: some View {
        ZStack {
            posterImage

            if supportsHover {
                ZStack {
                    Color.black.opacity(0.34)
                    MediaDetailIcon(systemName: "play.fill", size: 30, scale: 0.6)
                        .foregroundStyle(Color.white)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(.ultraThinMaterial))
                        .background(Circle().fill(Color.white.opacity(0.20)))
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                }
                .opacity(showHoverPlay ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: showHoverPlay)
            }

            if let rating = MediaDetailLibrary.formatRating(media.rating), !rating.isEmpty {
                HStack(spacing: 2) {
                    MediaDetailIcon(systemName: "star.fill", size: 11, scale: 0.78)
                        .foregroundStyle(Color(argb: 0xFFF0_A84B))
                    Text(rating)
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .mediaDetailTightLine(fontSize: 10.5, multiple: 1.1)
                        .foregroundStyle(Color.white)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.68)))
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            if episodeCount > 0 {
                Text("共\(episodeCount)集")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .mediaDetailTightLine(fontSize: 10, multiple: 1.1)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.62))
                    )
                    .padding(6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }

    @ViewBuilder
    private var posterImage: some View {
        let path = media.posterPath ?? ""
        if path.isEmpty {
            failedPlaceholder
        } else if let url = MediaDetailLibrary.networkImageUrl(path, size: "w500", imageBaseUrl: imageBaseUrl) {
            MediaDetailFallbackImage(candidates: [url], maxPixelSize: 600) { didFail in
                if didFail { failedPlaceholder } else { loadingPlaceholder }
            }
        } else {
            MediaDetailFallbackImage(candidates: [], localFallbackPath: path, maxPixelSize: 600) { didFail in
                if didFail { failedPlaceholder } else { loadingPlaceholder }
            }
        }
    }

    private var loadingPlaceholder: some View {
        ZStack {
            LinearGradient(colors: [t.surface2, t.surface1], startPoint: .topLeading, endPoint: .bottomTrailing)
            MediaDetailIcon(systemName: typeIcon, size: 26, weight: .regular, scale: 0.86)
                .foregroundStyle(t.textMuted.opacity(0.45))
        }
    }

    private var failedPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: t.isDark
                    ? [Color(argb: 0xFF1A_1D28), Color(argb: 0xFF10_1218)]
                    : [Color(argb: 0xFF28_2521), Color(argb: 0xFF18_1512)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 8) {
                MediaDetailIcon(systemName: typeIcon, size: 32, weight: .regular, scale: 0.86)
                    .foregroundStyle(Color.white.opacity(0.48))
                Text(media.title)
                    .font(.system(size: 12, weight: .medium))
                    .mediaDetailLineHeight(fontSize: 12, multiple: 1.3)
                    .foregroundStyle(Color.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            .padding(12)
        }
    }
}
