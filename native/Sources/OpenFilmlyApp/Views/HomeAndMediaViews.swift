import OpenFilmlyCore
import SwiftUI

// MARK: - 首页 / 媒体库货架视图（1:1 对齐 Flutter home_page.dart）

public struct HomeView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    public var body: some View {
        #if os(macOS)
        if case .shelf(let shelf) = appState.selectedMacItem {
            LibraryShelfGridView(shelf: shelf)
        } else {
            libraryHomeContent(isMacDesktop: true)
        }
        #else
        libraryHomeContent(isMacDesktop: false)
        #endif
    }

    private func libraryHomeContent(isMacDesktop: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerBar(isMacDesktop: isMacDesktop)

                if appState.allMedia.isEmpty {
                    emptyLibraryState
                } else {
                    quickCategoryStrip

                    if !appState.continueWatching.isEmpty {
                        continueWatchingSection
                    }

                    let favorites = appState.favoriteMedia
                    if !favorites.isEmpty {
                        posterShelf(
                            title: "收藏",
                            items: Array(favorites.prefix(24)),
                            totalCount: favorites.count,
                            identifierPrefix: "media_card_fav_"
                        ) {
                            appState.pushDestination(.favorites)
                        }
                    }

                    let movies = appState.mediaForShelf(.movie)
                    if !movies.isEmpty {
                        posterShelf(
                            title: "电影",
                            items: Array(movies.prefix(24)),
                            totalCount: movies.count,
                            identifierPrefix: "media_card_"
                        ) {
                            appState.pushDestination(.shelfGrid(.movie))
                        }
                    }

                    let tvShows = appState.mediaForShelf(.tv)
                    if !tvShows.isEmpty {
                        posterShelf(
                            title: "电视剧",
                            items: Array(tvShows.prefix(24)),
                            totalCount: tvShows.count,
                            identifierPrefix: "media_card_"
                        ) {
                            appState.pushDestination(.shelfGrid(.tv))
                        }
                    }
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

    private func headerBar(isMacDesktop: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isMacDesktop ? "首页" : "媒体库")
                    .font(.system(size: isMacDesktop ? 28 : 30, weight: .bold))
                    .tracking(-0.6)
                    .foregroundStyle(t.textPrimary)
                Text("已整理 \(appState.allMedia.count) 部影音")
                    .font(.system(size: 13))
                    .foregroundStyle(t.textMuted)
            }

            Spacer()

            HStack(spacing: 8) {
                FilmlyCircleButton(systemName: "arrow.clockwise") {
                    Task {
                        try? await appState.reloadAllData()
                        await appState.scanLocalFolders()
                    }
                }
                .accessibilityIdentifier("home_refresh_button")

                if isMacDesktop {
                    FilmlyCircleButton(systemName: "folder") {
                        appState.pushDestination(.localFolders)
                    }
                }

                FilmlyCircleButton(systemName: "plus") {
                    #if os(iOS)
                    appState.selectedDockTab = .sources
                    #else
                    appState.selectMacSidebar(.sources)
                    #endif
                }
                .accessibilityIdentifier("home_add_source_button")
            }
        }
    }

    private var emptyLibraryState: some View {
        FilmlyCard(radius: 20, padding: 32) {
            VStack(spacing: 14) {
                FilmlyIconPlate(systemName: "film.stack", emphasized: true, size: 52)
                Text("开始构建你的影视库")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                Text("挂载本地目录、SMB / NAS、WebDAV 或 Emby 媒体服务器，自动整理海报与播放进度。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(t.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                FilmlyButton("添加来源", systemImage: "plus", variant: .accent) {
                    #if os(iOS)
                    appState.selectedDockTab = .sources
                    #else
                    appState.selectMacSidebar(.sources)
                    #endif
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 28)
    }

    private var quickCategoryStrip: some View {
        let items: [(title: String, icon: String, action: () -> Void)] = [
            ("电影", "film", { appState.pushDestination(.shelfGrid(.movie)) }),
            ("电视剧", "tv", { appState.pushDestination(.shelfGrid(.tv)) }),
            ("动漫", "sparkles.tv", { appState.pushDestination(.shelfGrid(.anime)) }),
            ("纪录片", "globe.asia.australia", { appState.pushDestination(.shelfGrid(.documentary)) }),
            ("综艺", "music.mic", { appState.pushDestination(.shelfGrid(.variety)) }),
            ("收藏", "heart", { appState.pushDestination(.favorites) }),
        ]

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.title) { item in
                    FilmlyChip(item.title, systemImage: item.icon, selected: false, action: item.action)
                }
            }
        }
    }

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FilmlySectionHeader("最近播放", trailingLabel: "全部 ›") {
                appState.pushDestination(.recentPlayed)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(appState.continueWatching.prefix(16)) { item in
                        ContinueWatchingCard(item: item)
                    }
                }
            }
        }
    }

    private func posterShelf(
        title: String,
        items: [Media],
        totalCount: Int,
        identifierPrefix: String,
        onSeeAll: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FilmlySectionHeader(title, trailingLabel: "全部 \(totalCount) ›", onTapTrailing: onSeeAll)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 13) {
                    ForEach(items) { media in
                        MediaPosterCard(
                            media: media,
                            width: posterCardWidth,
                            identifierPrefix: identifierPrefix
                        )
                    }
                }
            }
        }
    }

    private var posterCardWidth: CGFloat {
        #if os(macOS)
        return 146
        #else
        return 124
        #endif
    }
}

// MARK: - 最近播放 16:9 横滑卡片

private struct ContinueWatchingCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let item: ContinueWatchingItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                FilmlyBackdropImage(
                    rawPath: item.media.backdropPath ?? item.media.posterPath,
                    tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
                )
                .frame(width: 236, height: 133)

                LinearGradient(
                    colors: [Color.black.opacity(0), Color.black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white)
                        Text(item.progress.progressLabel)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.88))
                        Spacer()
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.24))
                            Capsule()
                                .fill(t.accent)
                                .frame(width: geo.size.width * max(0.04, item.progress.fractionWatched))
                        }
                    }
                    .frame(height: 3.5)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 9)
            }
            .frame(width: 236, height: 133)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
            )

            HStack(spacing: 6) {
                Text(item.media.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                Spacer()
                Button {
                    appState.pushDestination(.mediaDetail(item.media.id))
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(t.textMuted)
                }
                .buttonStyle(.plain)
            }
            .frame(width: 236)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appState.openPlayer(media: item.media)
        }
    }
}

// MARK: - 干净极简 2:3 影视海报卡（1:1 对齐 media_poster_card.dart）

public struct MediaPosterCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let media: Media
    public let width: CGFloat?
    public let identifierPrefix: String

    @State private var isHovering = false

    public init(media: Media, width: CGFloat? = nil, identifierPrefix: String = "media_card_") {
        self.media = media
        self.width = width
        self.identifierPrefix = identifierPrefix
    }

    private var cleanRating: String? {
        guard let r = media.rating?.trimmingCharacters(in: .whitespacesAndNewlines),
              !r.isEmpty, r != "0", r != "0.0" else { return nil }
        return r
    }

    public var body: some View {
        Button {
            appState.pushDestination(.mediaDetail(media.id))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    FilmlyPosterImage(
                        media: media,
                        cornerRadius: 12,
                        showOverlayTitle: false,
                        tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
                    )
                    .aspectRatio(2.0 / 3.0, contentMode: .fill)

                    VStack {
                        HStack {
                            Spacer()
                            if let rating = cleanRating {
                                HStack(spacing: 3) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 8.5))
                                        .foregroundStyle(t.ratingGold)
                                    Text(rating)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.black.opacity(0.68)))
                            }
                        }
                        Spacer()
                        HStack {
                            if media.type == .tv {
                                Text("剧集")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(Capsule().fill(Color.black.opacity(0.68)))
                            }
                            Spacer()
                        }
                    }
                    .padding(7)

                    #if os(macOS)
                    if isHovering {
                        Circle()
                            .fill(Color.black.opacity(0.62))
                            .frame(width: 44, height: 44)
                            .overlay(
                                Image(systemName: "play.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(.white)
                                    .offset(x: 1.5)
                            )
                            .transition(.opacity)
                    }
                    #endif
                }
                .offset(y: isHovering ? -4 : 0)
                .shadow(color: isHovering ? t.floatingShadowColor : .clear, radius: 10, y: 5)
                .animation(.easeOut(duration: 0.16), value: isHovering)

                Text(media.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)

                Text(media.year.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "—" : media.year)
                    .font(.system(size: 11))
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
            }
            .frame(width: width)
        }
        .buttonStyle(.plain)
        .onHover { hover in
            isHovering = hover
        }
        .accessibilityIdentifier("\(identifierPrefix)\(media.id)")
    }
}

// MARK: - 分类货架网格视图

public struct LibraryShelfGridView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let shelf: LibraryShelf

    public init(shelf: LibraryShelf) {
        self.shelf = shelf
    }

    public var body: some View {
        let items = appState.mediaForShelf(shelf)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(shelf.label)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                    Text("(\(items.count))")
                        .font(.system(size: 15))
                        .foregroundStyle(t.textMuted)
                    Spacer()
                }

                if items.isEmpty {
                    FilmlyEmptyState(
                        icon: "film",
                        title: "暂无\(shelf.label)内容",
                        message: "可以从资源库扫描目录或等待 TMDB 自动刮削分类。"
                    )
                } else {
                    #if os(macOS)
                    let cols = [GridItem(.adaptive(minimum: 142, maximum: 170), spacing: 16)]
                    #else
                    let cols = [GridItem(.adaptive(minimum: 108, maximum: 140), spacing: 14)]
                    #endif
                    LazyVGrid(columns: cols, spacing: 18) {
                        ForEach(items) { media in
                            MediaPosterCard(media: media, identifierPrefix: "media_card_grid_")
                        }
                    }
                }
            }
            #if os(iOS)
            .padding(18)
            .padding(.bottom, 100)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle(shelf.label)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - 收藏与最近观看列表

public struct FavoritesAndRecentView: View {
    public enum Mode {
        case favorites
        case recent
    }

    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let mode: Mode

    public init(mode: Mode) {
        self.mode = mode
    }

    public var body: some View {
        let items: [Media] = mode == .favorites
            ? appState.favoriteMedia
            : appState.recentPlayed.map(\.media)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(mode == .favorites ? "收藏夹" : "最近观看")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                    Spacer()
                }

                if items.isEmpty {
                    FilmlyEmptyState(
                        icon: mode == .favorites ? "heart" : "clock",
                        title: mode == .favorites ? "暂无收藏作品" : "暂无观看记录",
                        message: mode == .favorites ? "在影片详情页点击「收藏」即可收录于此。" : "开始观影后会自动同步播放断点。"
                    )
                } else {
                    #if os(macOS)
                    let cols = [GridItem(.adaptive(minimum: 142, maximum: 170), spacing: 16)]
                    #else
                    let cols = [GridItem(.adaptive(minimum: 108, maximum: 140), spacing: 14)]
                    #endif
                    LazyVGrid(columns: cols, spacing: 18) {
                        ForEach(items) { media in
                            MediaPosterCard(
                                media: media,
                                identifierPrefix: mode == .favorites ? "media_card_favgrid_" : "media_card_recent_"
                            )
                        }
                    }
                }
            }
            #if os(iOS)
            .padding(18)
            .padding(.bottom, 100)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle(mode == .favorites ? "收藏" : "最近观看")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - 沉浸式作品详情页（1:1 对齐 media_detail_page.dart）

public struct MediaDetailView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    public let mediaId: String

    @State private var episodes: [Episode] = []
    @State private var selectedSeason: Int = 1
    @State private var credits: [TmdbCastMember] = []
    @State private var savedProgress: PlaybackProgress?
    @State private var episodeProgressById: [String: PlaybackProgress] = [:]
    @State private var overviewExpanded = false
    @State private var showRematchSheet = false

    public init(mediaId: String) {
        self.mediaId = mediaId
    }

    private var media: Media? {
        appState.allMedia.first { $0.id == mediaId }
    }

    private var seasons: [Int] {
        Array(Set(episodes.map(\.seasonNumber))).sorted()
    }

    private var seasonEpisodes: [Episode] {
        episodes.filter { $0.seasonNumber == selectedSeason }
    }

    public var body: some View {
        Group {
            if let media {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        coverBackdropSection(media)

                        VStack(alignment: .leading, spacing: 18) {
                            introAndActionsSection(media)

                            if let overview = media.overview, !overview.isEmpty {
                                overviewSection(overview)
                            }

                            if !episodes.isEmpty {
                                seasonEpisodeSection(show: media)
                            }

                            if !credits.isEmpty {
                                castSection
                            }

                            sourcePathSection(media)
                        }
                        #if os(iOS)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 96)
                        #else
                        .padding(.horizontal, 32)
                        .padding(.bottom, 40)
                        #endif
                    }
                }
                .background(t.canvas.ignoresSafeArea())
                #if os(iOS)
                .navigationTitle(media.title)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .sheet(isPresented: $showRematchSheet) {
                    TmdbRematchSheet(media: media)
                        .environment(appState)
                        .environment(\.filmlyTokens, t)
                }
                .task(id: mediaId) {
                    savedProgress = await appState.fetchProgress(for: media.id)
                    episodes = await appState.fetchEpisodes(showId: media.id)
                    if let firstSeason = seasons.first {
                        selectedSeason = firstSeason
                    }
                    for ep in episodes.prefix(60) {
                        if let p = await appState.fetchProgress(for: ep.id) {
                            episodeProgressById[ep.id] = p
                        }
                    }
                    credits = await appState.fetchMediaCredits(for: media)
                }
            } else {
                FilmlyEmptyState(icon: "film", title: "作品不存在", message: "该媒体条目可能已被移除。")
                    .background(t.canvas.ignoresSafeArea())
            }
        }
    }

    private func coverBackdropSection(_ media: Media) -> some View {
        ZStack(alignment: .bottomLeading) {
            FilmlyBackdropImage(
                rawPath: media.backdropPath ?? media.posterPath,
                tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
            )
            #if os(macOS)
            .frame(height: 360)
            #else
            .frame(height: 280)
            #endif

            LinearGradient(
                colors: [
                    Color.clear,
                    t.canvas.opacity(0.35),
                    t.canvas.opacity(0.88),
                    t.canvas,
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 8) {
                Text(media.title)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(t.textPrimary)

                HStack(spacing: 8) {
                    if let rating = media.rating, !rating.isEmpty, rating != "0.0" {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(t.ratingGold)
                            Text(rating)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(t.ratingGold)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(t.ratingGold.opacity(0.14)))
                    }

                    if !media.year.isEmpty {
                        Text(media.year)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(t.textSecondary)
                    }

                    Text(LibraryShelfClassifier.classify(media).label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(t.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(t.surface1))

                    ForEach(media.genres.prefix(3), id: \.self) { genre in
                        Text(genre)
                            .font(.system(size: 11.5))
                            .foregroundStyle(t.textMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(t.surface1))
                    }
                }
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            #else
            .padding(.horizontal, 32)
            #endif
            .padding(.bottom, 14)
        }
    }

    private func introAndActionsSection(_ media: Media) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                let firstEp = seasonEpisodes.first ?? episodes.first
                let hasResume = savedProgress?.hasResumePoint == true

                FilmlyButton(
                    hasResume ? "继续播放" : "立即播放",
                    systemImage: "play.fill",
                    variant: .accent
                ) {
                    appState.openPlayer(media: media, episode: firstEp)
                }
                .accessibilityIdentifier("detail_play_button")

                if hasResume {
                    FilmlyButton("从头播放", systemImage: "arrow.counterclockwise", variant: .secondary) {
                        appState.openPlayer(media: media, episode: firstEp, offsetMs: 0)
                    }
                }

                FilmlyCircleButton(systemName: media.isFavorite ? "heart.fill" : "heart", size: 40) {
                    Task { await appState.toggleFavorite(mediaId: media.id) }
                }
                .foregroundStyle(media.isFavorite ? t.accent : t.textPrimary)

                FilmlyCircleButton(systemName: "wand.and.stars", size: 40) {
                    showRematchSheet = true
                }

                Spacer()
            }

            if let savedProgress, savedProgress.hasResumePoint {
                VStack(alignment: .leading, spacing: 5) {
                    Text("上次观看至 \(savedProgress.progressLabel)")
                        .font(.system(size: 12))
                        .foregroundStyle(t.textSecondary)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(t.surface2)
                            Capsule()
                                .fill(t.accent)
                                .frame(width: geo.size.width * savedProgress.fractionWatched)
                        }
                    }
                    .frame(height: 4)
                    .frame(maxWidth: 320)
                }
            }
        }
    }

    private func overviewSection(_ overview: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("剧情简介")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(t.textPrimary)
            Text(overview)
                .font(.system(size: 13.5))
                .foregroundStyle(t.textSecondary)
                .lineSpacing(4)
                .lineLimit(overviewExpanded ? nil : 3)
            Button {
                overviewExpanded.toggle()
            } label: {
                Text(overviewExpanded ? "收起" : "展开全部")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(t.accent)
            }
            .buttonStyle(.plain)
        }
    }

    private func seasonEpisodeSection(show: Media) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("剧集")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(t.textPrimary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons, id: \.self) { season in
                            let epCount = episodes.filter { $0.seasonNumber == season }.count
                            FilmlyChip("第\(season)季 \(epCount)集", selected: season == selectedSeason) {
                                selectedSeason = season
                            }
                        }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(seasonEpisodes) { ep in
                        let prog = episodeProgressById[ep.id]
                        Button {
                            appState.openPlayer(media: show, episode: ep)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomLeading) {
                                    FilmlyBackdropImage(
                                        rawPath: show.backdropPath ?? show.posterPath,
                                        tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
                                    )
                                    .frame(width: 196, height: 110)

                                    LinearGradient(
                                        colors: [.clear, .black.opacity(0.75)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )

                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(String(format: "E%02d", ep.episodeNumber))
                                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.white)
                                        if let prog, prog.fractionWatched > 0 {
                                            GeometryReader { geo in
                                                ZStack(alignment: .leading) {
                                                    Capsule().fill(Color.white.opacity(0.25))
                                                    Capsule()
                                                        .fill(t.accent)
                                                        .frame(width: geo.size.width * prog.fractionWatched)
                                                }
                                            }
                                            .frame(height: 3)
                                        }
                                    }
                                    .padding(8)
                                }
                                .frame(width: 196, height: 110)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                                )

                                Text(ep.title.isEmpty ? "第 \(ep.episodeNumber) 集" : ep.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(t.textPrimary)
                                    .lineLimit(1)
                                    .frame(width: 196, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var castSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演职员")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(t.textPrimary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(credits) { member in
                        VStack(spacing: 6) {
                            FilmlyPosterImage(
                                rawPath: member.profileUrl,
                                title: member.name,
                                cornerRadius: 34,
                                size: "w185",
                                tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
                            )
                            .frame(width: 68, height: 68)

                            Text(member.name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(t.textPrimary)
                                .lineLimit(1)
                            if !member.character.isEmpty {
                                Text(member.character)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(t.textMuted)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 78)
                    }
                }
            }
        }
    }

    private func sourcePathSection(_ media: Media) -> some View {
        FilmlyCard(radius: 14, padding: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("来源路径")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(t.textMuted)
                Text(media.fullPath ?? media.path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(t.textSecondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - TMDB 手动重新匹配弹窗

private struct TmdbRematchSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    let media: Media

    @State private var query: String = ""
    @State private var results: [TmdbSearchResult] = []
    @State private var isSearching = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    FilmlySearchField(text: $query, placeholder: "输入准确的片名或剧名…") {
                        Task { await runSearch() }
                    }
                    FilmlyButton(isSearching ? "检索中" : "搜索", variant: .accent) {
                        Task { await runSearch() }
                    }
                }

                if let errorMsg {
                    Text(errorMsg)
                        .font(.system(size: 12.5))
                        .foregroundStyle(t.danger)
                }

                List(results) { item in
                    Button {
                        Task {
                            _ = await appState.applyTmdbMatch(media: media, candidate: item)
                            dismiss()
                        }
                    } label: {
                        HStack(spacing: 12) {
                            FilmlyPosterImage(
                                rawPath: item.posterPath,
                                title: item.title,
                                cornerRadius: 8,
                                tmdbImageBaseUrl: appState.config.tmdbImageBaseUrl
                            )
                            .frame(width: 44, height: 66)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text("\(item.releaseDate.prefix(4)) · \(item.type == .tv ? "电视剧" : "电影")")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.textMuted)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
            .padding(16)
            .background(t.canvas.ignoresSafeArea())
            .navigationTitle("重新匹配元数据")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                query = media.title
                await runSearch()
            }
        }
    }

    private func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        errorMsg = nil
        defer { isSearching = false }
        do {
            results = try await appState.searchTmdbCandidates(query: q, type: media.type, year: nil)
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}
