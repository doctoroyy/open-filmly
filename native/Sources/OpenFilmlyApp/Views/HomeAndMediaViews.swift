import OpenFilmlyCore
import SwiftUI

// MARK: - 首页海报墙视图

public struct HomeView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerBar

                if let banner = appState.statusBanner, !banner.isEmpty {
                    statusBannerCard(banner)
                }

                #if os(iOS)
                if !appState.continueWatching.isEmpty {
                    continueWatchingSection
                }

                shelfFilterStrip

                if !appState.smartCollections.isEmpty {
                    smartCollectionStrip
                }

                libraryGridSection
                #else
                macDesktopContent
                #endif
            }
            #if os(iOS)
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 108)
            #else
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    private var headerBar: some View {
        #if os(iOS)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("OPEN FILMLY")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.6)
                        .foregroundStyle(t.accent)
                    if appState.entitlementStore.isEntitled {
                        FilmlyBadge("AI PRO", tone: .gold)
                    }
                }
                Text("私人影院")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(t.textPrimary)
            }
            Spacer()

            Button {
                appState.pushDestination(.askFilmly)
            } label: {
                FilmlyIconPlate(systemName: "text.magnifyingglass", emphasized: false, size: 36)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home_ask_button")
            .accessibilityLabel("Ask Filmly")

            Button {
                appState.pushDestination(.agentWorkbench)
            } label: {
                FilmlyIconPlate(systemName: "sparkles", emphasized: true, size: 36)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home_agent_button")
            .accessibilityLabel("AI 工作台")

            Button {
                appState.pushDestination(.config)
            } label: {
                FilmlyIconPlate(systemName: "slider.horizontal.3", emphasized: false, size: 36)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("home_settings_button")
            .accessibilityLabel("系统设置")
        }
        #else
        HStack(alignment: .center, spacing: 10) {
            Text(appState.selectedShelfFilter?.label ?? "首页")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.4)
                .foregroundStyle(t.textPrimary)

            Spacer()

            macHeaderToolButton(systemName: "magnifyingglass", tooltip: "搜索 (⌘F)") {
                appState.selectMacSidebar(.search)
            }
            macHeaderToolButton(systemName: "arrow.clockwise", tooltip: "刷新媒体库") {
                Task { try? await appState.reloadAllData() }
            }
            macHeaderToolButton(systemName: "plus", tooltip: "添加来源") {
                appState.selectMacSidebar(.sources)
            }
        }
        #endif
    }

    #if os(macOS)
    private func macHeaderToolButton(systemName: String, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(t.textPrimary)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(t.surface1))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    @ViewBuilder
    private var macDesktopContent: some View {
        if let shelf = appState.selectedShelfFilter {
            macShelfGrid(shelf: shelf)
        } else {
            if !appState.continueWatching.isEmpty {
                continueWatchingSection
            }

            let favorites = appState.favoriteMedia
            if !favorites.isEmpty {
                macPosterShelf(
                    title: "收藏",
                    items: favorites,
                    trailingLabel: "全部 \(favorites.count)"
                ) {
                    appState.selectMacSidebar(.favorites)
                }
            }

            let movies = appState.allMedia.filter { LibraryShelfClassifier.classify($0) == .movie }
            if !movies.isEmpty {
                macPosterShelf(
                    title: "电影",
                    items: movies,
                    trailingLabel: "全部 \(movies.count)"
                ) {
                    appState.selectMacSidebar(.shelf(.movie))
                }
            }

            let tvShows = appState.allMedia.filter { LibraryShelfClassifier.classify($0) == .tv }
            if !tvShows.isEmpty {
                macPosterShelf(
                    title: "电视剧",
                    items: tvShows,
                    trailingLabel: "全部 \(tvShows.count)"
                ) {
                    appState.selectMacSidebar(.shelf(.tv))
                }
            }

            if appState.continueWatching.isEmpty && favorites.isEmpty && movies.isEmpty && tvShows.isEmpty {
                libraryGridSection
            } else if !appState.smartCollections.isEmpty {
                smartCollectionStrip
            }
        }
    }

    private func macPosterShelf(
        title: String,
        items: [Media],
        trailingLabel: String,
        onMore: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            FilmlySectionHeader(title, trailingLabel: trailingLabel) {
                onMore()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(items.prefix(24))) { media in
                        Button {
                            appState.pushDestination(.mediaDetail(media.id))
                        } label: {
                            MediaPosterCard(media: media, profile: appState.technicalProfiles[media.id])
                                .frame(width: 146)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("mac_poster_\(media.id)")
                    }
                }
            }
        }
    }

    private func macShelfGrid(shelf: LibraryShelf) -> some View {
        let items = appState.filteredHomeMedia
        let columns = [GridItem(.adaptive(minimum: 144, maximum: 176), spacing: 18)]

        return VStack(alignment: .leading, spacing: 14) {
            FilmlySectionHeader(shelf.label, subtitle: "共 \(items.count) 部")
            if items.isEmpty {
                FilmlyCard {
                    FilmlyEmptyState(
                        icon: "film.stack",
                        title: "\(shelf.label)分类暂无作品",
                        message: "前往「来源」添加片源或扫描现有目录。"
                    )
                }
            } else {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(items) { media in
                        Button {
                            appState.pushDestination(.mediaDetail(media.id))
                        } label: {
                            MediaPosterCard(media: media, profile: appState.technicalProfiles[media.id])
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
    #endif

    private func statusBannerCard(_ banner: String) -> some View {
        FilmlyCard(radius: 12, padding: 12, backgroundColor: t.surface2) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(t.accent)
                Text(banner)
                    .font(.system(size: 12.5))
                    .foregroundStyle(t.textPrimary)
                Spacer()
                Button {
                    appState.statusBanner = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(t.textMuted)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            FilmlySectionHeader(
                "继续观看",
                subtitle: "记录上次播放进度与音轨偏好",
                trailingLabel: "全部记录"
            ) {
                appState.pushDestination(.recentPlayed)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(appState.continueWatching) { item in
                        Button {
                            appState.openPlayer(media: item.media)
                        } label: {
                            continueCard(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func continueCard(_ item: ContinueWatchingItem) -> some View {
        FilmlyCard(radius: 16, padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    FilmlyPosterImage(media: item.media, cornerRadius: 11, showOverlayTitle: false)
                        .frame(width: 224, height: 126)
                        .clipped()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Spacer()
                            Image(systemName: "play.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(t.onAccent)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(t.accent))
                        }
                        Spacer()
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.25))
                                Capsule().fill(t.accent)
                                    .frame(width: max(8, geo.size.width * item.progress.fractionWatched))
                            }
                        }
                        .frame(height: 3.5)
                    }
                    .padding(10)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.media.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                    Text(item.progress.progressLabel)
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.textSecondary)
                }
            }
            .frame(width: 224)
        }
    }

    private var shelfFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                shelfChip(title: "全部", shelf: nil, id: "shelf_all")
                ForEach(LibraryShelf.allCases, id: \.rawValue) { shelf in
                    shelfChip(title: shelf.label, shelf: shelf, id: "shelf_\(shelf.rawValue)")
                }
            }
        }
    }

    private func shelfChip(title: String, shelf: LibraryShelf?, id: String) -> some View {
        let active = appState.selectedShelfFilter == shelf
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                appState.selectedShelfFilter = shelf
            }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? t.onAccent : t.textSecondary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(
                    Capsule().fill(active ? t.accent : t.surface1)
                )
                .overlay(
                    Capsule().strokeBorder(active ? Color.clear : t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var smartCollectionStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            FilmlySectionHeader("智能片单", trailingLabel: "管理") {
                appState.pushDestination(.intelligenceHub)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(appState.smartCollections) { collection in
                        Button {
                            appState.pushDestination(.intelligenceHub)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "rectangle.stack.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(t.accent)
                                Text(collection.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                FilmlyBadge("\(collection.mediaIds.count) 部", tone: .accent)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(RoundedRectangle(cornerRadius: 12).fill(t.surface1))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var libraryGridSection: some View {
        let items = appState.filteredHomeMedia
        let columns = [GridItem(.adaptive(minimum: 112, maximum: 155), spacing: 14)]

        return VStack(alignment: .leading, spacing: 12) {
            FilmlySectionHeader(
                appState.selectedShelfFilter?.label ?? "全部片库",
                subtitle: "共 \(items.count) 部"
            )

            if items.isEmpty {
                FilmlyCard {
                    FilmlyEmptyState(
                        icon: "film.stack",
                        title: "暂无影音资源",
                        message: "前往「资源」添加本地目录、SMB、WebDAV 或 Emby；也可点击下方快速体验演示片库。",
                        actionTitle: "载入演示片库"
                    ) {
                        Task { await appState.loadDemoLibraryManually() }
                    }
                }
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { media in
                        Button {
                            appState.pushDestination(.mediaDetail(media.id))
                        } label: {
                            MediaPosterCard(media: media, profile: appState.technicalProfiles[media.id])
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("media_card_\(media.id)")
                    }
                }
            }
        }
    }
}

// MARK: - 海报卡片组件

public struct MediaPosterCard: View {
    @Environment(\.filmlyTokens) private var t

    private let media: Media
    private let profile: MediaTechnicalProfile?

    public init(media: Media, profile: MediaTechnicalProfile? = nil) {
        self.media = media
        self.profile = profile
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
                FilmlyPosterImage(media: media, cornerRadius: 14)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)

                VStack(alignment: .trailing, spacing: 4) {
                    if let rating = media.rating, !rating.isEmpty {
                        HStack(spacing: 2.5) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(t.ratingGold)
                            Text(rating)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color(argb: 0xFFF3EFE8))
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.72)))
                    }
                    if let profile, profile.isHdr {
                        Text(profile.hdrFormat ?? "HDR")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(t.onAccent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(t.accent))
                    }
                }
                .padding(7)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(media.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if !media.year.isEmpty {
                        Text(media.year)
                            .font(.system(size: 11))
                            .foregroundStyle(t.textSecondary)
                    }
                    Text(LibraryShelfClassifier.classify(media).label)
                        .font(.system(size: 10.5))
                        .foregroundStyle(t.textMuted)
                }
            }
        }
    }
}

// MARK: - 作品详情页（分集 / 演职员 / 技术规格 / 伴看入口）

public struct MediaDetailView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    private let mediaId: String
    @State private var episodes: [Episode] = []
    @State private var selectedEpisode: Episode?

    public init(mediaId: String) {
        self.mediaId = mediaId
    }

    private var media: Media? {
        appState.allMedia.first { $0.id == mediaId }
    }

    public var body: some View {
        Group {
            if let media {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        heroSection(media)
                        actionButtons(media)

                        if let overview = media.overview, !overview.isEmpty {
                            FilmlyCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("剧情简介")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(t.textPrimary)
                                    Text(overview)
                                        .font(.system(size: 14))
                                        .lineSpacing(4)
                                        .foregroundStyle(t.textSecondary)
                                }
                            }
                        }

                        if !episodes.isEmpty {
                            episodesSection(media)
                        }

                        if let profile = appState.technicalProfiles[media.id] {
                            technicalSpecCard(profile, path: media.path)
                        }
                    }
                    #if os(iOS)
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 108)
                    #else
                    .padding(.horizontal, 28)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    #endif
                }
                .background(t.canvas.ignoresSafeArea())
                #if os(iOS)
                .navigationTitle(media.title)
                #endif
                .task(id: mediaId) {
                    if media.type == .tv {
                        episodes = await appState.fetchEpisodes(showId: mediaId)
                        selectedEpisode = episodes.first
                    }
                }
            } else {
                FilmlyEmptyState(
                    icon: "exclamationmark.triangle",
                    title: "作品不存在",
                    message: "该条目可能已被移除或正在刷新。"
                )
                .background(t.canvas.ignoresSafeArea())
            }
        }
    }

    private func heroSection(_ media: Media) -> some View {
        FilmlyCard(radius: 20, padding: 16) {
            HStack(alignment: .top, spacing: 16) {
                FilmlyPosterImage(media: media, cornerRadius: 14)
                    .frame(width: 112, height: 168)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        FilmlyBadge(LibraryShelfClassifier.classify(media).label, tone: .accent)
                        if !media.year.isEmpty {
                            FilmlyBadge(media.year, tone: .neutral)
                        }
                        if let rating = media.rating, !rating.isEmpty {
                            FilmlyBadge("★ \(rating)", tone: .gold)
                        }
                    }

                    Text(media.title)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(2)

                    if !media.genres.isEmpty {
                        Text(media.genres.joined(separator: " · "))
                            .font(.system(size: 12.5))
                            .foregroundStyle(t.textSecondary)
                    }

                    Spacer(minLength: 4)

                    Text(media.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(t.textMuted)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func actionButtons(_ media: Media) -> some View {
        HStack(spacing: 10) {
            FilmlyButton(
                selectedEpisode == nil ? "立即播放" : "播放 \(selectedEpisode?.displayLabel ?? "")",
                systemImage: "play.fill",
                variant: .accent,
                fullWidth: true
            ) {
                appState.openPlayer(media: media, episode: selectedEpisode)
            }
            .accessibilityIdentifier("detail_play_button")

            Button {
                Task { await appState.toggleFavorite(mediaId: media.id) }
            } label: {
                Image(systemName: media.isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(media.isFavorite ? t.danger : t.textPrimary)
                    .frame(width: 44, height: 42)
                    .background(RoundedRectangle(cornerRadius: 12).fill(t.surface1))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail_favorite_button")

            Button {
                appState.pushDestination(.askFilmly)
            } label: {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(t.accent)
                    .frame(width: 44, height: 42)
                    .background(RoundedRectangle(cornerRadius: 12).fill(t.accentSoft))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(t.accent.opacity(0.3), lineWidth: FilmlyThemeTokens.borderWidth))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail_companion_button")
        }
    }

    private func episodesSection(_ media: Media) -> some View {
        FilmlyCard {
            VStack(alignment: .leading, spacing: 12) {
                FilmlySectionHeader("剧集分集", subtitle: "共 \(episodes.count) 集")
                ForEach(episodes) { ep in
                    let isSelected = selectedEpisode?.id == ep.id
                    Button {
                        selectedEpisode = ep
                        appState.openPlayer(media: media, episode: ep)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "play.circle.fill" : "play.circle")
                                .foregroundStyle(isSelected ? t.accent : t.textSecondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ep.displayLabel)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(t.textPrimary)
                                Text(ep.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(t.textMuted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11))
                                .foregroundStyle(t.textMuted)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(isSelected ? t.surface2 : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func technicalSpecCard(_ profile: MediaTechnicalProfile, path: String) -> some View {
        FilmlyCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("编码与硬解兼容性")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                    Spacer()
                    FilmlyBadge(
                        profile.compatibilityLevel == "direct_play" ? "AVFoundation 直放" : "建议 VLCKit 硬解",
                        tone: profile.compatibilityLevel == "direct_play" ? .success : .accent
                    )
                }
                HStack(spacing: 8) {
                    FilmlyBadge(profile.resolutionLabel)
                    FilmlyBadge(profile.videoCodec.uppercased())
                    FilmlyBadge(profile.audioCodec.uppercased())
                    FilmlyBadge(profile.container.uppercased())
                }
                if let notes = profile.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: 12.5))
                        .foregroundStyle(t.textSecondary)
                }
            }
        }
    }
}

// MARK: - 收藏与最近观看列表

public struct FavoritesAndRecentView: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    public let showFavoritesOnly: Bool

    public init(showFavoritesOnly: Bool) {
        self.showFavoritesOnly = showFavoritesOnly
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showFavoritesOnly {
                    if appState.favoriteMedia.isEmpty {
                        FilmlyCard {
                            FilmlyEmptyState(
                                icon: "heart",
                                title: "尚未收藏影片",
                                message: "在任意影片详情页点击心形图标即可收藏。"
                            )
                        }
                    } else {
                        ForEach(appState.favoriteMedia) { media in
                            mediaRowCard(media: media, subtitle: "\(media.year) · \(LibraryShelfClassifier.classify(media).label)")
                        }
                    }
                } else {
                    if appState.recentPlayed.isEmpty {
                        FilmlyCard {
                            FilmlyEmptyState(
                                icon: "clock",
                                title: "暂无观看记录",
                                message: "开始播放影片后会自动追踪进度与记忆事件。"
                            )
                        }
                    } else {
                        ForEach(appState.recentPlayed) { item in
                            mediaRowCard(media: item.media, subtitle: item.progress.completed ? "已看完" : item.progress.progressLabel)
                        }
                    }
                }
            }
            #if os(iOS)
            .padding(18)
            .padding(.bottom, 96)
            #else
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            #endif
        }
        .background(t.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationTitle(showFavoritesOnly ? "我的收藏" : "最近播放")
        #endif
    }

    private func mediaRowCard(media: Media, subtitle: String) -> some View {
        Button {
            appState.pushDestination(.mediaDetail(media.id))
        } label: {
            FilmlyCard(radius: 14, padding: 12) {
                HStack(spacing: 12) {
                    FilmlyPosterImage(media: media, cornerRadius: 10)
                        .frame(width: 54, height: 80)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(media.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(t.textPrimary)
                        Text(subtitle)
                            .font(.system(size: 12.5))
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
