import OpenFilmlyCore
import SwiftUI

// MARK: - 季 Tab + 分集横向列表（_SeasonEpisodeBrowser）

/// 顶部一排带下划线指示的季 Tab，下方是当前季的 16:9 分集卡片横向列表。
struct MediaDetailSeasonBrowser: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let seasons: [MediaDetailSeason]
    let show: Media
    let model: MediaDetailModel
    let onPlay: (Episode) -> Void
    let onShowDetails: (Episode) -> Void

    @State private var selectedSeason: Int

    init(
        seasons: [MediaDetailSeason],
        show: Media,
        model: MediaDetailModel,
        onPlay: @escaping (Episode) -> Void,
        onShowDetails: @escaping (Episode) -> Void
    ) {
        self.seasons = seasons
        self.show = show
        self.model = model
        self.onPlay = onPlay
        self.onShowDetails = onShowDetails
        _selectedSeason = State(initialValue: seasons.first?.number ?? 1)
    }

    private var currentSeason: MediaDetailSeason? {
        seasons.first { $0.number == selectedSeason } ?? seasons.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 32) {
                    ForEach(seasons) { season in
                        seasonTab(season)
                    }
                }
            }
            .frame(height: 46)

            if let season = currentSeason {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(season.episodes) { episode in
                            MediaDetailEpisodeCard(
                                episode: episode,
                                show: show,
                                model: model,
                                imageBaseUrl: appState.config.tmdbImageBaseUrl,
                                onPlay: { onPlay(episode) },
                                onShowDetails: { onShowDetails(episode) }
                            )
                        }
                    }
                }
                .frame(height: 176, alignment: .top)
                .mediaDetailHorizontalScrollClip()
                .id(season.number)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.22), value: selectedSeason)
        .onAppear { model.prepareSeason(selectedSeason) }
        .onChange(of: selectedSeason) { _, season in
            model.prepareSeason(season)
        }
        .onChange(of: seasons) { _, updated in
            // 重新匹配 / 重新扫描后原来选中的季可能已不存在。
            if !updated.contains(where: { $0.number == selectedSeason }), let first = updated.first {
                selectedSeason = first.number
            }
        }
    }

    private func seasonTab(_ season: MediaDetailSeason) -> some View {
        let selected = season.number == selectedSeason
        return Button {
            selectedSeason = season.number
        } label: {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("第\(season.number)季")
                        .font(.system(size: 17, weight: selected ? .bold : .medium))
                        .tracking(-0.3)
                        .lineLimit(1)
                        .mediaDetailLineHeight(fontSize: 17)
                        .foregroundStyle(selected ? t.textPrimary : t.textMuted)
                    Text("\(season.episodes.count)集")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(selected ? t.textSecondary : t.textMuted.opacity(0.78))
                }
                .padding(.top, 4)
                Spacer(minLength: 0)
                Rectangle()
                    .fill(selected ? t.accent : Color.clear)
                    .frame(height: 2.5)
            }
            .frame(height: 46)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.18), value: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("season_tab_\(season.number)")
    }
}

// MARK: - 分集卡片（_EpisodeCard）

/// 16:9 剧照 + 集号角标 + 观看进度条 + 「N. 标题」。
/// 点击卡片播放；移动端常驻、桌面端悬停时出现的 ⓘ 按钮打开单集详情。
struct MediaDetailEpisodeCard: View {
    @Environment(\.filmlyTokens) private var t

    let episode: Episode
    let show: Media
    let model: MediaDetailModel
    let imageBaseUrl: String
    let onPlay: () -> Void
    let onShowDetails: () -> Void

    @State private var hovered = false

    private var episodeCode: String {
        String(format: "E%02d", episode.episodeNumber)
    }

    var body: some View {
        let isMobile = MediaDetailPlatform.isMobile
        let width: CGFloat = isMobile ? 204 : 224
        let details = model.episodeDetails(season: episode.seasonNumber, episode: episode.episodeNumber)
        let isLoading = model.isEpisodeLoading(season: episode.seasonNumber, episode: episode.episodeNumber)
        let title: String = {
            if let name = details?.name, !name.isEmpty { return name }
            return episode.title.isEmpty ? "第 \(episode.episodeNumber) 集" : episode.title
        }()
        let fraction = min(1, max(0, model.episodeFractions[episode.id] ?? 0))
        let showInfoButton = isMobile || hovered

        ZStack(alignment: .topTrailing) {
            MediaDetailTapScale(pressedScale: 0.97, action: onPlay) {
                VStack(alignment: .leading, spacing: 8) {
                    thumbnail(
                        width: width,
                        isLoading: isLoading,
                        stillUrl: details?.stillUrl,
                        fraction: fraction,
                        isMobile: isMobile
                    )
                    Text("\(episode.episodeNumber). \(title)")
                        .font(.system(size: 13, weight: .semibold))
                        .tracking(-0.2)
                        .mediaDetailLineHeight(fontSize: 13)
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .accessibilityLabel("第 \(episode.episodeNumber) 集 \(title)")
            // 进度条是纯视觉元素，这里把观看进度读给辅助功能。
            .accessibilityValue(fraction > 0 ? "已播放 \(Int((fraction * 100).rounded()))%" : "")
            .accessibilityIdentifier("episode_card_\(episode.id)")

            if showInfoButton {
                Button(action: onShowDetails) {
                    MediaDetailIcon(systemName: "info.circle", size: 16, weight: .medium, scale: 0.92)
                        .foregroundStyle(Color.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.black.opacity(0.54)))
                        .frame(width: isMobile ? 44 : 34, height: isMobile ? 44 : 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("本集详情")
                .accessibilityIdentifier("episode_info_\(episode.id)")
            }
        }
        .frame(width: width, alignment: .topLeading)
        .onHover { hovered = $0 }
        .task(id: "\(episode.seasonNumber)-\(episode.episodeNumber)") {
            await model.ensureEpisodeDetails(season: episode.seasonNumber, episode: episode.episodeNumber)
        }
    }

    private func thumbnail(
        width: CGFloat,
        isLoading: Bool,
        stillUrl: String?,
        fraction: Double,
        isMobile: Bool
    ) -> some View {
        let hasProgress = fraction > 0
        return ZStack {
            if isLoading {
                stillPlaceholder
            } else {
                MediaDetailFallbackImage(
                    candidates: MediaDetailLibrary.episodeStillCandidates(
                        stillUrl: stillUrl,
                        show: show,
                        imageBaseUrl: imageBaseUrl
                    ),
                    localFallbackPath: show.posterPath,
                    maxPixelSize: 780
                ) { _ in stillPlaceholder }
            }

            if !isMobile {
                ZStack {
                    Color.black.opacity(0.24)
                    MediaDetailIcon(systemName: "play.circle.fill", size: 38, weight: .regular, scale: 0.86)
                        .foregroundStyle(Color.white)
                }
                .opacity(hovered ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: hovered)
            }

            Text(episodeCode)
                .font(.system(size: 10.5, weight: .bold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .mediaDetailLineHeight(fontSize: 10.5)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.58)))
                .padding(.leading, 7)
                .padding(.bottom, hasProgress ? 9 : 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

            if hasProgress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Color.white.opacity(0.32)
                        t.accent.frame(width: geo.size.width * fraction)
                    }
                }
                .frame(height: 3)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .mediaDetailCardShadow(t)
    }

    private var stillPlaceholder: some View {
        ZStack {
            LinearGradient(colors: [t.surface2, t.surface3], startPoint: .topLeading, endPoint: .bottomTrailing)
            MediaDetailIcon(systemName: "film", size: 28, weight: .regular, scale: 0.78)
                .foregroundStyle(t.textMuted.opacity(0.45))
        }
    }
}

// MARK: - 单集详情弹层（_EpisodeDetailsSheet）

/// 展示单集的 TMDB 元数据（剧照、播出日期、评分、简介），拿不到时平滑回退到本地信息。
struct MediaDetailEpisodeSheet: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let episode: Episode
    let show: Media
    let model: MediaDetailModel
    let onPlay: () -> Void

    @State private var playHovered = false

    private var fallbackTitle: String {
        episode.title.isEmpty
            ? String(format: "S%02dE%02d", episode.seasonNumber, episode.episodeNumber)
            : episode.title
    }

    var body: some View {
        let details = model.episodeDetails(season: episode.seasonNumber, episode: episode.episodeNumber)
        let isLoading = model.isEpisodeLoading(season: episode.seasonNumber, episode: episode.episodeNumber)

        MediaDetailBottomSheet(maxHeightFraction: 0.78) {
            Color.clear.frame(height: 14)
        } scrollBody: {
            VStack(alignment: .leading, spacing: 0) {
                Text(String(format: "S%02dE%02d", episode.seasonNumber, episode.episodeNumber))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .mediaDetailLineHeight(fontSize: 13)
                    .foregroundStyle(t.textMuted)
                    .padding(.bottom, 6)

                if isLoading {
                    content(title: fallbackTitle, details: nil)
                    MediaDetailSpinner(radius: 10)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else {
                    content(
                        title: (details?.name.isEmpty == false) ? (details?.name ?? fallbackTitle) : fallbackTitle,
                        details: details
                    )
                }
            }
        } footer: {
            MediaDetailTapScale(pressedScale: 0.97, action: onPlay) {
                HStack(spacing: 8) {
                    MediaDetailIcon(systemName: "play.fill", size: 18, scale: 0.66)
                    Text("播放本集")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(-0.2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(t.onAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(t.accent.opacity(playHovered ? 0.88 : 1))
                )
            }
            .onHover { playHovered = $0 }
            .accessibilityIdentifier("episode_sheet_play_button")
            .padding(.top, 16)
        }
        .task {
            await model.ensureEpisodeDetails(season: episode.seasonNumber, episode: episode.episodeNumber)
        }
    }

    @ViewBuilder
    private func content(title: String, details: TmdbEpisodeDetails?) -> some View {
        let imageBase = appState.config.tmdbImageBaseUrl
        let candidates = MediaDetailLibrary.episodeStillCandidates(
            stillUrl: details?.stillUrl,
            show: show,
            imageBaseUrl: imageBase
        )
        let posterPath = show.posterPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasLocalFallback = !posterPath.isEmpty
            && MediaDetailLibrary.networkImageUrl(posterPath) == nil
            && (posterPath.hasPrefix("file://") || (posterPath.hasPrefix("/") && posterPath.dropFirst().contains("/")))
        let airDate = details?.airDate ?? ""
        let rating = details?.rating ?? ""
        let overview = details?.overview ?? ""

        Text(title)
            .font(.system(size: 19, weight: .bold))
            .tracking(-0.3)
            .mediaDetailLineHeight(fontSize: 19)
            .foregroundStyle(t.textPrimary)
            .fixedSize(horizontal: false, vertical: true)

        if !candidates.isEmpty || hasLocalFallback {
            MediaDetailFallbackImage(
                candidates: candidates,
                localFallbackPath: show.posterPath,
                maxPixelSize: 780
            ) { _ in
                LinearGradient(colors: [t.surface2, t.surface3], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.top, 14)
        }

        if !airDate.isEmpty || !rating.isEmpty {
            HStack(spacing: 0) {
                if !airDate.isEmpty {
                    MediaDetailIcon(systemName: "calendar", size: 13, weight: .regular, scale: 0.92)
                        .foregroundStyle(t.textMuted)
                    Text(airDate)
                        .font(.system(size: 12))
                        .mediaDetailLineHeight(fontSize: 12)
                        .foregroundStyle(t.textSecondary)
                        .padding(.leading, 5)
                        .padding(.trailing, 16)
                }
                if !rating.isEmpty {
                    MediaDetailIcon(systemName: "star.fill", size: 15, scale: 0.78)
                        .foregroundStyle(t.ratingGold)
                    Text(MediaDetailLibrary.formatRating(rating) ?? rating)
                        .font(.system(size: 12))
                        .mediaDetailLineHeight(fontSize: 12)
                        .foregroundStyle(t.textSecondary)
                        .padding(.leading, 4)
                }
            }
            .padding(.top, 12)
        }

        if !overview.isEmpty {
            Text(overview)
                .font(.system(size: 14))
                .mediaDetailLineHeight(fontSize: 14, multiple: 1.55)
                .foregroundStyle(t.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
        }
    }
}
