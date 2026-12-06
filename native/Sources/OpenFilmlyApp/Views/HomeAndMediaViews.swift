import OpenFilmlyCore
import SwiftUI

#if canImport(AppKit)
import AppKit
#endif

// MARK: - 首页媒体库（移植自 Flutter `lib/features/home/home_page.dart`）

/// 首页媒体库视图：顶部大标题 + 快捷分类胶囊 + 16:9 续播横滑 + 2:3 海报墙分组，支持下拉刷新。
public struct HomeView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    @State private var refreshing = false

    public init() {}

    public var body: some View {
        let isMobile = FilmlyMetrics.isMobilePlatform
        let hPad = FilmlyMetrics.pageHorizontalPadding(isMobile: isMobile)
        let snapshot = appState.librarySnapshot
        let total = snapshot.totalCount

        VStack(alignment: .leading, spacing: 0) {
            HomeTopBar(
                totalCount: total,
                refreshing: refreshing,
                onSearch: { appState.presentGlobalSearch() },
                onRefresh: { Task { await refresh() } },
                onSources: { appState.shellGo(.sources) }
            )

            Group {
                if appState.libraryIsInitialLoading {
                    // 首次冷启动数据库尚未返回前展示轻盈加载态，避免误闪「空库引导页」。
                    FilmlyLoadingIndicator()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if total == 0 {
                    emptyLibrary(isMobile: isMobile)
                } else {
                    shelves(snapshot: snapshot, isMobile: isMobile, hPad: hPad)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    // MARK: 货架信息流

    private func shelves(snapshot: LibrarySnapshot, isMobile: Bool, hPad: CGFloat) -> some View {
        let continueItems = appState.libraryContinueWatching
        let favorites = snapshot.favorites
        let movies = snapshot.featuredMovies
        let tv = snapshot.featuredTv
        let showRecentFallback = continueItems.isEmpty && movies.isEmpty && tv.isEmpty
        let recent = showRecentFallback ? snapshot.recentlyAdded : []

        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if isMobile {
                    HomeQuickCategoryStrip(
                        hPad: hPad,
                        shelfCounts: snapshot.countsByShelf,
                        favoriteCount: favorites.count
                    )
                }
                if !continueItems.isEmpty {
                    HomeContinueShelf(
                        items: continueItems,
                        hPad: hPad,
                        isMobile: isMobile,
                        onTap: { appState.resumePlayback($0) },
                        onDetail: { appState.pushDestination(.mediaDetail($0.media.id)) },
                        onMore: { appState.pushDestination(.recentPlayed) }
                    )
                }
                if !favorites.isEmpty {
                    HomePosterShelf(
                        title: "收藏",
                        items: favorites,
                        hPad: hPad,
                        isMobile: isMobile,
                        moreLabel: "全部 \(favorites.count)",
                        identifierPrefix: "media_card_fav_",
                        moreIdentifier: "home_shelf_more_favorites",
                        onMore: { appState.pushDestination(.favorites) }
                    )
                }
                if !movies.isEmpty {
                    HomePosterShelf(
                        title: "电影",
                        items: movies,
                        hPad: hPad,
                        isMobile: isMobile,
                        moreLabel: "全部 \(snapshot.countsByShelf[.movie] ?? movies.count)",
                        identifierPrefix: "media_card_",
                        moreIdentifier: "home_shelf_more_movie",
                        onMore: { appState.pushDestination(.shelfGrid(.movie)) }
                    )
                }
                if !tv.isEmpty {
                    HomePosterShelf(
                        title: "电视剧",
                        items: tv,
                        hPad: hPad,
                        isMobile: isMobile,
                        moreLabel: "全部 \(snapshot.countsByShelf[.tv] ?? tv.count)",
                        identifierPrefix: "media_card_",
                        moreIdentifier: "home_shelf_more_tv",
                        onMore: { appState.pushDestination(.shelfGrid(.tv)) }
                    )
                }
                if !recent.isEmpty {
                    HomePosterShelf(
                        title: "最近添加",
                        items: recent,
                        hPad: hPad,
                        isMobile: isMobile,
                        moreLabel: nil,
                        identifierPrefix: "media_card_",
                        onMore: nil
                    )
                }
            }
            .padding(.top, 4)
            .padding(.bottom, FilmlyMetrics.bottomScrollClearance(isMobile: isMobile))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(iOS)
        .scrollIndicators(.hidden)
        // 刷新过程会改动页面状态并重建货架；SwiftUI 在视图更新时会取消 `refreshable` 自带的任务，
        // 整轮扫描随之被取消并提示「刷新失败：已取消」。放进独立任务里执行，下拉指示器仍等它结束。
        .refreshable { await Task { await refresh() }.value }
        // Flutter: SafeArea(bottom: false) —— 内容延伸到悬浮底栏下方，由列表自带的底部留白避让。
        .ignoresSafeArea(.container, edges: .bottom)
        #endif
    }

    // MARK: 空库引导

    private func emptyLibrary(isMobile: Bool) -> some View {
        VStack(spacing: 0) {
            FilmlyBrandIcon(size: 76, cornerRadius: 20)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.black.opacity(0.22))
                        .blur(radius: 12)
                        .offset(y: 10)
                )
            Text("开始构建你的影视库")
                .font(.system(size: 21, weight: .bold))
                .kerning(-0.4)
                .foregroundStyle(t.textPrimary)
                .libraryLineHeight(21)
                .padding(.top, 22)
            Text("添加 NAS、WebDAV、OpenList、Emby 或本地目录后，系统将自动整理并生成高清海报墙。")
                .font(.system(size: 14))
                .kerning(0.25)
                .lineSpacing(3.6)
                .multilineTextAlignment(.center)
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            FilmlyButton(
                "添加来源",
                systemImage: "plus",
                variant: .primary,
                height: 46,
                radius: 14,
                horizontalPadding: 24
            ) {
                appState.shellGo(.sources)
            }
            .padding(.top, 24)

            #if os(macOS)
            if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil && !appState.isUITesting {
                FilmlyButton(
                    "从旧版恢复 .sqlite / .db 片库",
                    systemImage: "arrow.down.to.line",
                    variant: .secondary,
                    height: 40,
                    radius: 12,
                    horizontalPadding: 18
                ) {
                    // 跳转设置页后自动唤起系统安全作用域文件选择器，免去手动滚动查找
                    appState.pendingOpenDatabaseImport = true
                    appState.shellGo(.settings)
                }
                .padding(.top, 12)
                .accessibilityIdentifier("home_sandbox_migration_button")
            }
            #endif
        }
        .padding(EdgeInsets(top: 0, leading: 28, bottom: isMobile ? 84 : 24, trailing: 28))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 刷新

    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        let message = await appState.refreshLibrary()
        refreshing = false
        appState.showToast(message)
    }
}

// MARK: - 顶部栏

/// 顶部栏：左侧大标题（含移动端影片数微提示），右侧圆形操作按钮。
private struct HomeTopBar: View {
    @Environment(\.filmlyTokens) private var t

    let totalCount: Int
    let refreshing: Bool
    let onSearch: () -> Void
    let onRefresh: () -> Void
    let onSources: () -> Void

    private var isMac: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    var body: some View {
        let isMobile = FilmlyMetrics.isMobilePlatform
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isMobile ? "媒体库" : "首页")
                    .font(.system(size: isMobile ? 30 : 22, weight: .heavy))
                    .kerning(isMobile ? -0.9 : -0.4)
                    .foregroundStyle(t.textPrimary)
                    .frame(height: (isMobile ? 30 : 22) * 1.1)
                    .accessibilityAddTraits(.isHeader)
                if isMobile, totalCount > 0 {
                    Text(verbatim: "已整理 \(totalCount) 部影音")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .kerning(0.25)
                        .foregroundStyle(t.textMuted)
                        .libraryLineHeight(12)
                }
            }
            Spacer(minLength: 12)
            if !isMac {
                if !isMobile {
                    FilmlyCircleButton(systemName: "magnifyingglass", size: 38, iconSize: 19, circle: false, action: onSearch)
                        .help("搜索 (⌘F)")
                        .accessibilityLabel("搜索")
                        .accessibilityIdentifier("home_search_button")
                        .padding(.trailing, 10)
                }
                refreshButton(isMobile: isMobile)
                    .help("刷新媒体库")
                    .accessibilityLabel("刷新媒体库")
                    .accessibilityIdentifier("home_refresh_button")
                    .padding(.trailing, 10)
            }
            FilmlyCircleButton(systemName: "plus", size: 38, iconSize: 19, circle: isMobile, action: onSources)
                .help("添加来源")
                .accessibilityLabel("添加来源")
                .accessibilityIdentifier("home_add_source_button")
        }
        .padding(
            EdgeInsets(
                top: isMac ? 14 : (isMobile ? 12 : 18),
                leading: isMobile ? 16 : 28,
                bottom: 8,
                trailing: isMobile ? 16 : 24
            )
        )
    }

    @ViewBuilder
    private func refreshButton(isMobile: Bool) -> some View {
        if refreshing {
            let shape = RoundedRectangle(
                cornerRadius: isMobile ? 19 : 11,
                style: isMobile ? .circular : .continuous
            )
            FilmlyLoadingIndicator(radius: 8.5)
                .frame(width: 38, height: 38)
                .background(
                    shape
                        .fill(t.surface1)
                        .shadow(color: t.cardShadowColor, radius: t.cardShadowRadius, x: 0, y: t.cardShadowY)
                )
                .overlay(shape.strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
        } else {
            FilmlyCircleButton(systemName: "arrow.clockwise", size: 38, iconSize: 19, circle: isMobile, action: onRefresh)
        }
    }
}

// MARK: - 快捷分类胶囊栏（仅移动端）

/// 移动端快捷分类胶囊栏：单色胶囊 + 等宽计数。
private struct HomeQuickCategoryStrip: View {
    @Environment(AppState.self) private var appState

    let hPad: CGFloat
    let shelfCounts: [LibraryShelf: Int]
    let favoriteCount: Int

    private struct Entry: Identifiable {
        let label: String
        let icon: String
        let destination: AppDestination
        let count: Int
        var id: String { label }
    }

    private var entries: [Entry] {
        [
            Entry(label: "电影", icon: "movieclapper", destination: .shelfGrid(.movie), count: shelfCounts[.movie] ?? 0),
            Entry(label: "电视剧", icon: "tv", destination: .shelfGrid(.tv), count: shelfCounts[.tv] ?? 0),
            Entry(label: "动漫", icon: HomeCategoryChip.animationGlyph, destination: .shelfGrid(.anime), count: shelfCounts[.anime] ?? 0),
            Entry(label: "纪录片", icon: "book", destination: .shelfGrid(.documentary), count: shelfCounts[.documentary] ?? 0),
            Entry(label: "综艺", icon: "play.tv", destination: .shelfGrid(.variety), count: shelfCounts[.variety] ?? 0),
            Entry(label: "收藏", icon: "heart", destination: .favorites, count: favoriteCount),
        ]
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(entries) { entry in
                    HomeCategoryChip(label: entry.label, icon: entry.icon, count: entry.count) {
                        FilmlyHaptics.selectionClick()
                        appState.pushDestination(entry.destination)
                    }
                    .accessibilityIdentifier("home_category_\(entry.destination.id)")
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, 3)
        }
        .scrollClipDisabled()
        .frame(height: 44)
    }
}

/// 首页分类胶囊（Flutter `FilmlyChip`，内边距 12×7 的紧凑规格）。
private struct HomeCategoryChip: View {
    /// 占位图标名：使用自绘的「动画」图形（SF Symbols 没有对应的叠圆图标）。
    static let animationGlyph = "home.animation"

    @Environment(\.filmlyTokens) private var t

    let label: String
    let icon: String
    let count: Int
    let action: () -> Void

    var body: some View {
        Button {
            FilmlyHaptics.lightImpact()
            action()
        } label: {
            HStack(spacing: 0) {
                Group {
                    if icon == Self.animationGlyph {
                        HomeAnimationGlyph(size: 15)
                    } else {
                        FilmlyIcon(icon, size: 15)
                    }
                }
                .foregroundStyle(t.textSecondary)
                .padding(.trailing, 6)
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(-0.1)
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                if count > 0 {
                    Text(verbatim: "\(count)")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .kerning(0.25)
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 5)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxHeight: .infinity)
            .background(
                // 0.6px 描边用「外层描边色 + 内缩底色」两层填充实现：
                // 在非整数像素位置上，对胶囊做极细的 strokeBorder 会在两端渲染出多余的竖线。
                ZStack {
                    Capsule()
                        .fill(t.surface1)
                        .shadow(color: t.cardShadowColor, radius: t.cardShadowRadius, x: 0, y: t.cardShadowY)
                    Capsule().fill(t.borderSubtle)
                    Capsule().fill(t.surface1).padding(FilmlyThemeTokens.borderWidth)
                }
            )
            .contentShape(Capsule())
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.95))
    }
}

/// Material `animation_rounded` 的等价图形：沿对角线交叠的两个圆环。
private struct HomeAnimationGlyph: View {
    let size: CGFloat

    var body: some View {
        let diameter = size * 0.60
        let shift = size * 0.14
        ZStack {
            Circle()
                .strokeBorder(lineWidth: size * 0.095)
                .frame(width: diameter, height: diameter)
                .offset(x: -shift, y: shift)
                .opacity(0.72)
            Circle()
                .strokeBorder(lineWidth: size * 0.095)
                .frame(width: diameter, height: diameter)
                .offset(x: shift, y: -shift)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 分组标题栏

/// 分组标题栏，带「全部 N ›」入口。
private struct HomeShelfHeader: View {
    @Environment(\.filmlyTokens) private var t

    let title: String
    let hPad: CGFloat
    let moreLabel: String?
    var moreIdentifier: String = ""
    let onMore: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: 19, weight: .bold))
                .kerning(-0.35)
                .foregroundStyle(t.textPrimary)
                .libraryLineHeight(19)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let onMore {
                Button(action: onMore) {
                    HStack(spacing: 2) {
                        Text(moreLabel ?? "全部")
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .kerning(0.25)
                            .foregroundStyle(t.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .libraryLineHeight(13)
                        FilmlyIcon("chevron.right", size: 18, weight: .semibold)
                            .foregroundStyle(t.textMuted)
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .libraryPointerCursor()
                .accessibilityLabel("\(title)，\(moreLabel ?? "全部")")
                .accessibilityIdentifier(moreIdentifier)
            }
        }
        .padding(EdgeInsets(top: 18, leading: hPad, bottom: 11, trailing: hPad))
    }
}

// MARK: - 最近播放（继续观看）货架

/// 16:9 最近播放横向卡片流。
private struct HomeContinueShelf: View {
    let items: [ContinueWatchingItem]
    let hPad: CGFloat
    let isMobile: Bool
    let onTap: (ContinueWatchingItem) -> Void
    let onDetail: (ContinueWatchingItem) -> Void
    let onMore: () -> Void

    var body: some View {
        let cardWidth: CGFloat = isMobile ? 248 : 278
        let shelfHeight: CGFloat = isMobile ? 180 : 198
        VStack(alignment: .leading, spacing: 0) {
            HomeShelfHeader(title: "最近播放", hPad: hPad, moreLabel: "全部 \(items.count)", moreIdentifier: "continue_more_button", onMore: onMore)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: isMobile ? 12 : 16) {
                    ForEach(items) { item in
                        HomeContinueCard(
                            item: item,
                            width: cardWidth,
                            onTap: { onTap(item) },
                            onDetail: { onDetail(item) }
                        )
                    }
                }
                .padding(.horizontal, hPad)
                .frame(height: shelfHeight, alignment: .top)
            }
            .scrollClipDisabled()
            .frame(height: shelfHeight)
        }
    }
}

/// 续播卡片：点击从上次进度继续播放；长按（macOS 为右键）弹出「继续播放 / 查看影片详情」。
private struct HomeContinueCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let item: ContinueWatchingItem
    let width: CGFloat
    let onTap: () -> Void
    let onDetail: () -> Void

    @State private var showQuickMenu = false

    var body: some View {
        Button {
            // 长按弹出菜单后手指抬起也会触发按钮点击，这里忽略掉。
            guard !showQuickMenu else { return }
            FilmlyHaptics.lightImpact()
            onTap()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                thumbnail
                Text(cleanedTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .kerning(-0.2)
                    .lineLimit(1)
                    .foregroundStyle(t.textPrimary)
                    .libraryLineHeight(13.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: 0.97))
        #if os(iOS)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                FilmlyHaptics.mediumImpact()
                showQuickMenu = true
            }
        )
        #else
        .contextMenu {
            Button("继续播放", action: onTap)
            Button("查看影片详情", action: onDetail)
        }
        .libraryPointerCursor()
        #endif
        .confirmationDialog(item.media.title, isPresented: $showQuickMenu, titleVisibility: .visible) {
            Button("继续播放", action: onTap)
            Button("查看影片详情", action: onDetail)
            Button("取消", role: .cancel) {}
        }
        .accessibilityLabel("\(item.media.title)，已播放 \(item.progress.progressLabel)")
        .accessibilityHint("继续播放")
        .accessibilityAction(named: "查看影片详情", onDetail)
        .accessibilityIdentifier("continue_card_\(item.media.id)")
    }

    private var cleanedTitle: String {
        TitleCleanup.titleLooksDirty(item.media.title)
            ? TitleCleanup.cleanTitle(item.media.title)
            : item.media.title
    }

    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let media = item.media
        let baseUrl = appState.config.tmdbImageBaseUrl
        let fraction = min(1, max(0, item.progress.fractionWatched))
        return LibraryArtworkImage(
            candidates: [
                LibraryArtworkSource.resolve(media.backdropPath, size: .w780, imageBaseUrl: baseUrl),
                LibraryArtworkSource.resolve(media.posterPath, size: .w780, imageBaseUrl: baseUrl),
            ],
            maxPixelSize: 780,
            placeholder: { placeholder },
            failure: { placeholder }
        )
        // 底部柔和暗色渐变，保障播放按钮与进度文字可读性。
        .overlay(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Color.black.opacity(0.06), location: 0.5),
                    .init(color: Color.black.opacity(0.64), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        // 左下角续播图标
        .overlay(alignment: .bottomLeading) {
            LibraryRoundedSymbol(systemName: "play.fill", size: 20, weight: .bold)
                .foregroundStyle(t.accent)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.black.opacity(0.62)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7))
                .padding(.leading, 10)
                .padding(.bottom, 12)
        }
        // 右下角等宽进度标签
        .overlay(alignment: .bottomTrailing) {
            Text(item.progress.progressLabel)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .kerning(0.25)
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .libraryLineHeight(11)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.64)))
                .padding(.trailing, 10)
                .padding(.bottom, 14)
        }
        // 底部品牌强调进度条
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.22)
                    t.accent.frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 3.5)
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(shape)
        // 极细内描边，防止暗背景剧照融入暗夜画布。
        .overlay(
            shape.strokeBorder(
                t.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                lineWidth: 0.6
            )
        )
        .background(
            shape
                .fill(t.canvas)
                .shadow(color: Color.black.opacity(t.isDark ? 0.36 : 0.14), radius: 7, x: 0, y: 6)
        )
    }

    private var placeholder: some View {
        LinearGradient(
            colors: [Color(argb: 0xFF23_283A), Color(argb: 0xFF15_1926)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(
            FilmlyIcon(item.media.type == .tv ? "tv" : "movieclapper.fill", size: 34)
                .foregroundStyle(Color.white.opacity(0.4))
        )
    }
}

// MARK: - 海报货架

/// 2:3 海报横向书架。
private struct HomePosterShelf: View {
    let title: String
    let items: [Media]
    let hPad: CGFloat
    let isMobile: Bool
    let moreLabel: String?
    let identifierPrefix: String
    var moreIdentifier: String = ""
    let onMore: (() -> Void)?

    var body: some View {
        let cardWidth: CGFloat = isMobile ? 114 : 136
        let shelfHeight: CGFloat = isMobile ? 216 : 244
        VStack(alignment: .leading, spacing: 0) {
            HomeShelfHeader(title: title, hPad: hPad, moreLabel: moreLabel, moreIdentifier: moreIdentifier, onMore: onMore)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: isMobile ? 12 : 16) {
                    ForEach(items) { media in
                        MediaPosterCard(
                            media: media,
                            width: cardWidth,
                            height: shelfHeight,
                            identifierPrefix: identifierPrefix
                        )
                    }
                }
                .padding(.horizontal, hPad)
                .frame(height: shelfHeight)
            }
            .scrollClipDisabled()
            .frame(height: shelfHeight)
        }
    }
}

// MARK: - 影院海报卡片（移植自 Flutter `lib/widgets/media_poster_card.dart`）

/// 影院海报卡片：移动端保持纯净无遮挡的高清海报，配合轻触回弹缩放与细腻阴影；
/// 桌面端悬停时呈现播放图标与上浮反馈。
public struct MediaPosterCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let media: Media
    public let width: CGFloat?
    public let height: CGFloat?
    public let identifierPrefix: String
    private let onTap: (() -> Void)?

    @State private var hovered = false

    /// - Parameters:
    ///   - width: 卡片宽度；为空时撑满父容器给的宽度。
    ///   - height: 卡片总高度（海报 + 标题 + 年份）。给定时海报占满剩余高度（对应 Flutter 的 `Expanded`）；
    ///     为空时海报按 2:3 自适应。
    ///   - onTap: 自定义点击行为；默认进入影片详情。
    public init(
        media: Media,
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        identifierPrefix: String = "media_card_",
        onTap: (() -> Void)? = nil
    ) {
        self.media = media
        self.width = width
        self.height = height
        self.identifierPrefix = identifierPrefix
        self.onTap = onTap
    }

    /// 仅桌面端有悬停态（对应 Flutter `_supportsHover`：iOS / Android 为 false）。
    private var supportsHover: Bool { !FilmlyMetrics.isMobilePlatform }

    /// 评分角标文案：统一一位小数；未评分（0）不显示角标。
    private var ratingText: String? {
        guard let formatted = MediaLibraryBrowser.formatRating(media.rating), !formatted.isEmpty else { return nil }
        if let value = Double(formatted), value <= 0 { return nil }
        return formatted
    }

    /// 清洗发布组命名噪音后的干净片名。
    private var cleanedDisplayTitle: String {
        TitleCleanup.titleLooksDirty(media.title)
            ? TitleCleanup.cleanTitle(media.title)
            : media.title
    }

    public var body: some View {
        let showHoverPlay = supportsHover && hovered
        let year = media.year.trimmingCharacters(in: .whitespacesAndNewlines)

        Button {
            FilmlyHaptics.lightImpact()
            if let onTap {
                onTap()
            } else {
                appState.pushDestination(.mediaDetail(media.id))
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                poster(showHoverPlay: showHoverPlay)
                Text(cleanedDisplayTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(-0.2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(t.textPrimary)
                    .frame(maxWidth: .infinity, minHeight: 16.25, maxHeight: 16.25, alignment: .leading)
                    .padding(.top, 8)
                Text(year.isEmpty ? "—" : year)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .kerning(0.25)
                    .lineLimit(1)
                    .foregroundStyle(t.textMuted)
                    .frame(maxWidth: .infinity, minHeight: 15.73, maxHeight: 15.73, alignment: .leading)
                    .padding(.top, 2)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(FilmlyTapScaleButtonStyle(pressedScale: supportsHover ? 1 : 0.96))
        .onHover { inside in
            guard supportsHover else { return }
            hovered = inside
        }
        .libraryPointerCursor()
        .accessibilityLabel(accessibilitySummary(year: year))
        .accessibilityIdentifier("\(identifierPrefix)\(media.id)")
    }

    private func accessibilitySummary(year: String) -> String {
        var parts = [media.title]
        if !year.isEmpty { parts.append(year) }
        if let ratingText { parts.append("评分 \(ratingText)") }
        return parts.joined(separator: "，")
    }

    // MARK: 海报

    @ViewBuilder
    private func poster(showHoverPlay: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let episodeCount = media.type == .tv ? appState.librarySnapshot.episodeCount(forShow: media.id) : 0
        let artwork = LibraryArtworkImage(
            candidates: [
                LibraryArtworkSource.resolve(
                    media.posterPath,
                    size: .w500,
                    imageBaseUrl: appState.config.tmdbImageBaseUrl
                ),
            ],
            // 与详情页小海报共用同一档解码尺寸，命中同一份磁盘缓存。
            maxPixelSize: 600,
            placeholder: { loadingPlaceholder },
            failure: { titlePlaceholder }
        )
        .overlay {
            if supportsHover {
                hoverPlayOverlay
                    .opacity(showHoverPlay ? 1 : 0)
                    .animation(.easeOut(duration: 0.18), value: showHoverPlay)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let ratingText {
                ratingBadge(ratingText)
                    .padding(.top, 6)
                    .padding(.trailing, 6)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if episodeCount > 0 {
                episodeBadge(episodeCount)
                    .padding(.leading, 6)
                    .padding(.bottom, 6)
            }
        }
        .clipShape(shape)
        // 极细内描边：深色模式下以微高光界定黑边海报，浅色模式下防白底融边。
        .overlay(
            shape.strokeBorder(
                t.isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06),
                lineWidth: 0.6
            )
        )
        .background(
            shape
                .fill(t.canvas)
                .shadow(
                    color: Color.black.opacity(
                        t.isDark ? (showHoverPlay ? 0.55 : 0.36) : (showHoverPlay ? 0.22 : 0.14)
                    ),
                    radius: showHoverPlay ? 11 : 6.5,
                    x: 0,
                    y: showHoverPlay ? 10 : 5
                )
        )
        .offset(y: showHoverPlay ? -4 : 0)
        .animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: 0.2), value: showHoverPlay)

        if height != nil {
            artwork.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            artwork.aspectRatio(2.0 / 3.0, contentMode: .fit)
        }
    }

    private var typeIcon: String {
        media.type == .tv ? "tv" : "movieclapper"
    }

    /// 图片加载中的占位。
    private var loadingPlaceholder: some View {
        LinearGradient(colors: [t.surface2, t.surface1], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay(
                FilmlyIcon(typeIcon, size: 26)
                    .foregroundStyle(t.textMuted.opacity(0.45))
            )
    }

    /// 没有海报 / 加载失败时的占位：深色渐变 + 类型图标 + 清洗后片名（杜绝杂乱发布组前缀）。
    private var titlePlaceholder: some View {
        LinearGradient(
            colors: t.isDark
                ? [Color(argb: 0xFF1A_1D28), Color(argb: 0xFF10_1218)]
                : [Color(argb: 0xFF28_2521), Color(argb: 0xFF18_1512)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(
            VStack(spacing: 8) {
                FilmlyIcon(typeIcon, size: 30)
                    .foregroundStyle(Color.white.opacity(0.42))
                Text(cleanedDisplayTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .kerning(0.2)
                    .lineSpacing(1.3)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .foregroundStyle(Color.white.opacity(0.88))
            }
            .padding(12)
        )
    }

    /// 桌面端悬停播放蒙层。
    private var hoverPlayOverlay: some View {
        Color.black.opacity(0.34)
            .overlay(
                LibraryRoundedSymbol(systemName: "play.fill", size: 30, weight: .bold)
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        Circle()
                            .fill(.ultraThinMaterial)
                            .overlay(Circle().fill(Color.white.opacity(0.20)))
                    )
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
            )
            .allowsHitTesting(false)
    }

    private func ratingBadge(_ rating: String) -> some View {
        HStack(spacing: 2) {
            LibraryRoundedSymbol(systemName: "star.fill", size: 11)
                .foregroundStyle(Color(argb: 0xFFF0_A84B))
            Text(rating)
                .font(.system(size: 10.5, weight: .bold))
                .monospacedDigit()
                .kerning(0.25)
                .foregroundStyle(.white)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .libraryLineHeight(10.5, 1.1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.68)))
    }

    private func episodeBadge(_ count: Int) -> some View {
        Text(verbatim: "共\(count)集")
            .font(.system(size: 10, weight: .semibold))
            .kerning(0.25)
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .libraryLineHeight(10, 1.1)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.62)))
    }
}

// MARK: - 文本度量与指针样式

extension View {
    /// 单行文本的行盒高度，对应 Flutter `TextStyle.height`。
    /// 原版未显式指定 `height` 的文本继承 Material 3 正文默认值 1.43（同理字距默认 0.25），
    /// 货架 / 网格的固定高度都是按这个行高排出来的，这里照此还原。
    func libraryLineHeight(_ fontSize: CGFloat, _ multiple: CGFloat = 1.43) -> some View {
        frame(height: fontSize * multiple)
    }

    /// 桌面端悬停时显示手型指针（对应 Flutter `SystemMouseCursors.click`）；移动端无效果。
    @ViewBuilder
    func libraryPointerCursor() -> some View {
        #if os(macOS)
        if #available(macOS 15.0, *) {
            self.pointerStyle(.link)
        } else {
            self.onHover { inside in
                if inside {
                    NSCursor.pointingHand.push()
                } else {
                    NSCursor.pop()
                }
            }
        }
        #else
        self
        #endif
    }
}
