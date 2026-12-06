import OpenFilmlyCore
import SwiftUI

// MARK: - 分类海报墙（移植自 Flutter `lib/features/library/library_page.dart`）

/// 分类海报墙页面：支持页内搜索与排序，移动端为三列紧凑海报墙。
public struct LibraryShelfGridView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private let shelf: LibraryShelf?
    private let type: MediaType?
    private let customTitle: String?

    @State private var searchTerm = ""
    @State private var sort: MediaSort = .title
    @State private var items: [Media]?
    @State private var showSortSheet = false

    public init(shelf: LibraryShelf) {
        self.shelf = shelf
        self.type = nil
        self.customTitle = nil
    }

    /// 按数据库 `type` 列浏览（对应 Flutter `LibraryPage(type:)`，例如「未分类」）。
    public init(type: MediaType, customTitle: String? = nil) {
        self.shelf = nil
        self.type = type
        self.customTitle = customTitle
    }

    private var title: String {
        if let customTitle { return customTitle }
        if let shelf { return shelf.label }
        switch type {
        case .movie: return "电影"
        case .tv: return "剧集"
        case .unknown: return "未分类"
        case nil: return "媒体库"
        }
    }

    private struct QueryKey: Hashable {
        let revision: Int
        let searchTerm: String
        let sort: MediaSort
    }

    public var body: some View {
        let isMobile = FilmlyMetrics.isMobilePlatform
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        let snapshot = appState.librarySnapshot
        let loadError = snapshot.isLoaded ? nil : appState.libraryData.loadError
        // 首帧 `items` 尚未由下方 task 填充时直接同步取数，避免每次进页面闪一下加载态。
        let resolvedItems = items
            ?? (snapshot.isLoaded ? snapshot.browse(type: type, shelf: shelf, searchTerm: searchTerm, sort: sort) : nil)

        LibraryPageScaffold(
            title: title,
            subtitle: resolvedItems.map { "共 \($0.count) 部" } ?? "正在整理内容",
            extendsUnderBottomSafeArea: true
        ) {
            controls(isMobile: isMobile)
                .padding(.horizontal, hPad)
                .padding(.top, isMobile ? 14 : 22)
                .padding(.bottom, isMobile ? 14 : 20)

            Group {
                if let loadError {
                    FilmlyErrorState(message: "加载失败：\(loadError)") {
                        Task { await appState.retryLibraryLoad() }
                    }
                } else if let items = resolvedItems {
                    if items.isEmpty {
                        if searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            emptyLibrary
                        } else {
                            emptySearch
                        }
                    } else {
                        results(items, isMobile: isMobile, hPad: hPad)
                    }
                } else {
                    FilmlyLoadingIndicator()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: QueryKey(revision: appState.libraryData.revision, searchTerm: searchTerm, sort: sort)) {
            let snapshot = appState.librarySnapshot
            guard snapshot.isLoaded else {
                items = nil
                return
            }
            items = snapshot.browse(type: type, shelf: shelf, searchTerm: searchTerm, sort: sort)
        }
    }

    // MARK: 搜索 + 排序

    private func controls(isMobile: Bool) -> some View {
        HStack(spacing: isMobile ? 8 : 14) {
            FilmlySearchField(
                text: $searchTerm,
                placeholder: "搜索\(title)...",
                fieldIdentifier: "library_search_field"
            )
            .frame(maxWidth: .infinity)
            if isMobile {
                mobileSortButton
            } else {
                desktopSortMenu
            }
        }
    }

    /// 移动端：点按弹出底部操作表。
    private var mobileSortButton: some View {
        Button {
            FilmlyHaptics.lightImpact()
            FilmlyHaptics.selectionClick()
            showSortSheet = true
        } label: {
            HStack(spacing: 5) {
                LibrarySortGlyph(size: 16)
                    .foregroundStyle(t.textSecondary)
                Text(sort.label)
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(0.25)
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .filmlyCardDecoration(radius: 14)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.95))
        .accessibilityLabel("排序方式：\(sort.label)")
        .accessibilityIdentifier("library_sort_button")
        .confirmationDialog("排序方式", isPresented: $showSortSheet, titleVisibility: .visible) {
            ForEach(MediaSort.allCases) { option in
                Button(option == sort ? "\(option.label) ✓" : option.label) {
                    sort = option
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    /// 桌面端：下拉菜单。
    private var desktopSortMenu: some View {
        Menu {
            Picker("排序方式", selection: $sort) {
                ForEach(MediaSort.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(sort.label)
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(0.25)
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                FilmlyIcon("chevron.down", size: 18, weight: .semibold)
                    .foregroundStyle(t.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .filmlyCardDecoration(radius: 14, withShadow: false)
        .libraryPointerCursor()
        .accessibilityLabel("排序方式：\(sort.label)")
        .accessibilityIdentifier("library_sort_button")
    }

    // MARK: 结果

    private func results(_ items: [Media], isMobile: Bool, hPad: CGFloat) -> some View {
        let hasSearch = !searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            if hasSearch {
                Text(verbatim: "找到 \(items.count) 部")
                    .font(.system(size: 12.5, weight: .medium))
                    .kerning(0.25)
                    .foregroundStyle(t.textMuted)
                    .libraryLineHeight(12.5)
                    .padding(.horizontal, hPad)
                    .padding(.bottom, 12)
            }
            LibraryPosterGrid(
                items: items,
                isMobile: isMobile,
                hPad: hPad,
                identifierPrefix: "media_card_grid_"
            )
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 0) {
            FilmlyCard(radius: 24, padding: 22) {
                FilmlyIcon("play.rectangle.on.rectangle", size: 32)
                    .foregroundStyle(t.textMuted)
            }
            Text(verbatim: "还没有\(title)内容")
                .font(.system(size: 19, weight: .bold))
                .kerning(-0.4)
                .foregroundStyle(t.textPrimary)
                .libraryLineHeight(19)
                .padding(.top, 18)
            Text("添加来源并扫描后，内容将自动出现")
                .font(.system(size: 13.5))
                .kerning(0.25)
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            FilmlyButton("添加来源", systemImage: "plus", variant: .primary) {
                appState.shellGo(.sources)
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 24)
    }

    private var emptySearch: some View {
        VStack(spacing: 0) {
            FilmlyCard(radius: 22, padding: 19) {
                // Material `search_off`：放大镜镜片里带一个叉。
                FilmlyIcon("magnifyingglass", size: 30)
                    .overlay(
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .black))
                            .offset(x: -2.6, y: -2.6)
                    )
                    .foregroundStyle(t.textMuted)
            }
            Text(verbatim: "未找到 “\(searchTerm)” 的相关内容")
                .font(.system(size: 14))
                .kerning(0.25)
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 16)
        }
        .padding(.horizontal, 24)
    }
}

// MARK: - 收藏 / 最近播放

/// 「我的收藏」海报墙与「最近播放」列表
///（移植自 Flutter `favorites_page.dart` 与 `recent_page.dart`）。
public struct FavoritesAndRecentView: View {
    public enum Mode {
        case favorites
        case recent
    }

    public let mode: Mode

    public init(mode: Mode) {
        self.mode = mode
    }

    public var body: some View {
        switch mode {
        case .favorites: LibraryFavoritesPage()
        case .recent: LibraryRecentPage()
        }
    }
}

/// 我的收藏海报墙。
private struct LibraryFavoritesPage: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    var body: some View {
        let isMobile = FilmlyMetrics.isMobilePlatform
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        let snapshot = appState.librarySnapshot
        let favorites = snapshot.favorites
        let loadError = snapshot.isLoaded ? nil : appState.libraryData.loadError

        LibraryPageScaffold(
            title: "我的收藏",
            subtitle: favorites.isEmpty ? "收藏喜欢的影片，方便随时回看。" : "共 \(favorites.count) 部",
            extendsUnderBottomSafeArea: true
        ) {
            Group {
                if let loadError {
                    FilmlyErrorState(message: "加载失败：\(loadError)") {
                        Task { await appState.retryLibraryLoad() }
                    }
                } else if appState.libraryIsInitialLoading {
                    FilmlyLoadingIndicator()
                } else if favorites.isEmpty {
                    empty
                } else {
                    LibraryPosterGrid(
                        items: favorites,
                        isMobile: isMobile,
                        hPad: hPad,
                        identifierPrefix: "media_card_favgrid_"
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, isMobile ? 16 : 24)
        }
    }

    private var empty: some View {
        VStack(spacing: 0) {
            FilmlyCard(radius: 24, padding: 22) {
                FilmlyIcon("heart", size: 32)
                    .foregroundStyle(t.accent)
            }
            Text("还没有收藏")
                .font(.system(size: 19, weight: .bold))
                .kerning(-0.4)
                .foregroundStyle(t.textPrimary)
                .libraryLineHeight(19)
                .padding(.top, 18)
            Text("在影片详情页点击 ♥ 即可收藏。")
                .font(.system(size: 13.5))
                .kerning(0.25)
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
        }
        .padding(.horizontal, 24)
    }
}

/// 最近播放列表页：点击卡片直接续播，点击右侧信息按钮进入影片详情。
private struct LibraryRecentPage: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    var body: some View {
        let isMobile = FilmlyMetrics.isMobilePlatform
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        let isLoading = appState.libraryIsInitialLoading
        let loadError = appState.librarySnapshot.isLoaded ? nil : appState.libraryData.loadError
        let items = appState.libraryContinueWatching

        LibraryPageScaffold(
            title: "最近播放",
            subtitle: isLoading ? "正在加载观看记录" : (items.isEmpty ? "暂无观看记录" : "共 \(items.count) 部"),
            extendsUnderBottomSafeArea: false
        ) {
            Group {
                if let loadError {
                    FilmlyErrorState(message: "加载失败：\(loadError)") {
                        Task { await appState.retryLibraryLoad() }
                    }
                } else if isLoading {
                    FilmlyLoadingIndicator()
                } else if items.isEmpty {
                    empty
                } else {
                    list(items, hPad: hPad)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, isMobile ? 16 : 24)
        }
    }

    private func list(_ items: [ContinueWatchingItem], hPad: CGFloat) -> some View {
        GeometryReader { geo in
            let available = max(0, geo.size.width - hPad * 2)
            let columns = available >= 900 ? 3 : (available >= 560 ? 2 : 1)
            ScrollView(.vertical) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: columns),
                    alignment: .leading,
                    spacing: 16
                ) {
                    ForEach(items) { item in
                        LibraryRecentCard(
                            item: item,
                            onPlay: { appState.resumePlayback(item) },
                            onDetail: { appState.pushDestination(.mediaDetail(item.media.id)) }
                        )
                    }
                }
                .padding(.horizontal, hPad)
                .padding(.bottom, 32)
            }
            #if os(iOS)
            .scrollIndicators(.hidden)
            #endif
        }
    }

    private var empty: some View {
        VStack(spacing: 0) {
            FilmlyIcon("clock.arrow.circlepath", size: 32)
                .foregroundStyle(t.textMuted)
                .frame(width: 76, height: 76)
                .filmlyCardDecoration(radius: 24, color: t.surface2)
            Text("还没有观看记录")
                .font(.system(size: 19, weight: .bold))
                .kerning(-0.4)
                .foregroundStyle(t.textPrimary)
                .libraryLineHeight(19)
                .padding(.top, 18)
            Text("开始播放任意影片后，这里会自动保存你的续播进度。")
                .font(.system(size: 13.5))
                .kerning(0.25)
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
        }
        .padding(.horizontal, 24)
    }
}

/// 最近播放卡片：16:9 剧照 + 进度，底部标题行带「查看详情」按钮。
private struct LibraryRecentCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let item: ContinueWatchingItem
    let onPlay: () -> Void
    let onDetail: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let media = item.media
        let year = media.year.trimmingCharacters(in: .whitespacesAndNewlines)

        // 详情按钮叠在续播按钮之上，避免按钮嵌套导致点详情也触发续播。
        Button {
            FilmlyHaptics.lightImpact()
            onPlay()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                thumbnail
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.title)
                            .font(.system(size: 15, weight: .bold))
                            .kerning(-0.2)
                            .lineLimit(1)
                            .foregroundStyle(t.textPrimary)
                            .libraryLineHeight(15)
                        if !year.isEmpty {
                            Text(verbatim: "\(media.type == .tv ? "电视剧" : "电影") · \(year)")
                                .font(.system(size: 12))
                                .kerning(0.25)
                                .lineLimit(1)
                                .foregroundStyle(t.textMuted)
                                .libraryLineHeight(12)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 为右侧详情按钮预留位置。
                    Color.clear.frame(width: Self.detailButtonSize, height: Self.detailButtonSize)
                }
                .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 8))
            }
            .clipShape(shape)
            .filmlyCardDecoration(radius: 16)
            .contentShape(shape)
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.98))
        .libraryPointerCursor()
        .accessibilityLabel("\(media.title)，已播放 \(item.progress.progressLabel)")
        .accessibilityHint("继续播放")
        .accessibilityIdentifier("media_card_recent_\(media.id)")
        .overlay(alignment: .bottomTrailing) {
            Button(action: onDetail) {
                FilmlyIcon("info.circle", size: 20)
                    .foregroundStyle(t.textSecondary)
                    .frame(width: Self.detailButtonSize, height: Self.detailButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .libraryPointerCursor()
            .help("查看详情")
            .accessibilityLabel("查看详情")
            .accessibilityIdentifier("recent_detail_\(media.id)")
            .padding(.trailing, 8)
            .padding(.bottom, 10)
        }
    }

    /// Material `IconButton` 的点击区：移动端 48，桌面端（紧凑密度）40。
    private static var detailButtonSize: CGFloat { FilmlyMetrics.isMobilePlatform ? 48 : 40 }

    private var thumbnail: some View {
        let media = item.media
        let baseUrl = appState.config.tmdbImageBaseUrl
        let fraction = min(1, max(0, item.progress.fractionWatched))
        let hasBackdrop = !(media.backdropPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Color.clear
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay(
                LibraryArtworkImage(
                    candidates: [
                        LibraryArtworkSource.resolve(
                            hasBackdrop ? media.backdropPath : media.posterPath,
                            size: .w780,
                            imageBaseUrl: baseUrl
                        ),
                    ],
                    maxPixelSize: 780,
                    placeholder: { placeholder },
                    failure: { placeholder }
                )
            )
            .overlay(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.45),
                        .init(color: Color.black.opacity(0.56), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(alignment: .bottomLeading) {
                LibraryRoundedSymbol(systemName: "play.fill", size: 22, weight: .bold)
                    .foregroundStyle(t.onAccent)
                    .frame(width: 34, height: 34)
                    .background(
                        Circle()
                            .fill(t.accent)
                            .shadow(color: Color.black.opacity(0.32), radius: 5, x: 0, y: 3)
                    )
                    .padding(.leading, 12)
                    .padding(.bottom, 14)
            }
            .overlay(alignment: .bottomTrailing) {
                Text(item.progress.progressLabel)
                    .font(.system(size: 11.5, weight: .semibold))
                    .kerning(0.25)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .libraryLineHeight(11.5)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.58))
                    )
                    .padding(.trailing, 12)
                    .padding(.bottom, 16)
            }
            .overlay(alignment: .bottom) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.white.opacity(0.25)
                        t.accent.frame(width: geo.size.width * fraction)
                    }
                }
                .frame(height: 3.5)
            }
            .clipped()
    }

    private var placeholder: some View {
        LinearGradient(colors: [t.surface2, t.surface3], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(
                FilmlyIcon(item.media.type == .tv ? "tv" : "movieclapper.fill", size: 36)
                    .foregroundStyle(t.textMuted.opacity(0.65))
            )
    }
}

/// Material `sort_rounded` 的等价图形：左对齐、逐行变短的三条圆头横线。
private struct LibrarySortGlyph: View {
    let size: CGFloat

    var body: some View {
        let thickness = size * 0.095
        VStack(alignment: .leading, spacing: size * 0.115) {
            ForEach([0.75, 0.5, 0.25], id: \.self) { fraction in
                Capsule()
                    .frame(width: size * fraction, height: thickness)
            }
        }
        .frame(width: size * 0.75, alignment: .leading)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 页面骨架

/// 二级页面骨架：画布底色 + 自绘大标题头栏（带返回圆键）+ 内容区。
/// 对应 Flutter 各页的 `Scaffold > SafeArea > Padding(top: 12 / 26) > Column`。
private struct LibraryPageScaffold<Content: View>: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let title: String
    let subtitle: String
    /// iOS 上内容是否延伸到底部安全区之下（Flutter `SafeArea(bottom: !isIOS)`）。
    let extendsUnderBottomSafeArea: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let isMobile = FilmlyMetrics.isMobilePlatform
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        let page = VStack(alignment: .leading, spacing: 0) {
            FilmlyPageHeader(title: title, subtitle: subtitle, onBack: { appState.shellGoBack() })
            .padding(.horizontal, hPad)
            content
        }
        .padding(.top, isMobile ? 12 : 26)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        Group {
            #if os(iOS)
            if extendsUnderBottomSafeArea {
                page.ignoresSafeArea(.container, edges: .bottom)
            } else {
                page
            }
            #else
            page
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        #endif
    }
}

// MARK: - 响应式海报网格（移植自 Flutter `lib/widgets/responsive_media_grid.dart`）

/// 2～8 列自适应海报网格。列数 = clamp(⌊(宽 + 间距) / (目标宽 + 间距)⌋, 最小列数, 8)。
struct LibraryPosterGrid: View {
    let items: [Media]
    let isMobile: Bool
    let hPad: CGFloat
    let identifierPrefix: String

    static func columnCount(
        width: CGFloat,
        targetItemWidth: CGFloat,
        spacing: CGFloat,
        minColumns: Int,
        maxColumns: Int = 8
    ) -> Int {
        guard width > 0 else { return minColumns }
        let raw = Int(((width + spacing) / (targetItemWidth + spacing)).rounded(.down))
        return min(max(raw, minColumns), maxColumns)
    }

    var body: some View {
        let spacing: CGFloat = isMobile ? 12 : 20
        let targetItemWidth: CGFloat = isMobile ? 106 : 160
        let minColumns = isMobile ? 3 : 2
        let childAspectRatio: CGFloat = isMobile ? 0.54 : 0.56

        GeometryReader { geo in
            let available = max(0, geo.size.width - hPad * 2)
            let columns = Self.columnCount(
                width: available,
                targetItemWidth: targetItemWidth,
                spacing: spacing,
                minColumns: minColumns
            )
            let itemWidth = max(1, (available - CGFloat(columns - 1) * spacing) / CGFloat(columns))
            let itemHeight = itemWidth / childAspectRatio

            ScrollView(.vertical) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(itemWidth), spacing: spacing), count: columns),
                    alignment: .leading,
                    spacing: spacing
                ) {
                    ForEach(items) { media in
                        MediaPosterCard(
                            media: media,
                            width: itemWidth,
                            height: itemHeight,
                            identifierPrefix: identifierPrefix
                        )
                    }
                }
                .padding(.horizontal, hPad)
                .padding(.bottom, FilmlyMetrics.bottomScrollClearance(isMobile: isMobile))
            }
            #if os(iOS)
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            #endif
        }
    }
}
