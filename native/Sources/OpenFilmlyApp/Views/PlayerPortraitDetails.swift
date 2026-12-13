import OpenFilmlyCore
import SwiftUI

/// iPhone 竖屏播放页。视频固定在顶部，只有下方内容随手指滚动。
struct PlayerPortraitDetails: View {
    let model: PlayerSessionModel
    @State private var showSource = false

    private var media: Media { model.media }
    private var source: String {
        if let episode = model.currentEpisode {
            return episode.fullPath ?? episode.path
        }
        return media.fullPath ?? media.path
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                header
                tools.padding(.vertical, 14)
                Divider()
                if !model.episodes.isEmpty {
                    episodePicker.padding(.top, 18)
                }
                synopsis
                if !source.isEmpty {
                    sourceDetails
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(media.title.isEmpty ? model.title : media.title)
                .font(.title2.bold())
                .foregroundStyle(.white)
                .lineLimit(2)
            HStack(spacing: 10) {
                if let rating = media.rating?.trimmingCharacters(in: .whitespacesAndNewlines), !rating.isEmpty {
                    Label(rating, systemImage: "star.fill")
                        .labelStyle(.titleAndIcon)
                        .fontWeight(.semibold)
                        .foregroundStyle(PlayerPalette.hudAmber)
                        .fixedSize()
                }
                Text(([media.year] + media.genres.prefix(3)).filter { !$0.isEmpty }.joined(separator: "  ·  "))
                    .lineLimit(1)
            }
            .font(.subheadline)
            .foregroundStyle(PlayerPalette.white60)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            tool("speed", model.rate == 1 ? "倍速" : PlayerFormatting.formatRate(model.rate), "gauge.with.needle", active: model.rate != 1, action: model.openMobileSpeedPanel)
                .accessibilityLabel("倍速")
                .accessibilityValue(PlayerFormatting.formatRate(model.rate))
            tool("audio", "音轨", "waveform", action: model.openAudioPanel)
            tool("subtitle", "字幕", "captions.bubble", action: model.openSubtitlePanel)
            tool("companion", "AI 伴看", "sparkles", action: model.openCompanion)
            tool("aspect", model.aspectFill ? "还原" : "铺满", "aspectratio", active: model.aspectFill) {
                model.setAspectFill(!model.aspectFill)
            }
        }
        .padding(.horizontal, -10)
    }

    private func tool(_ id: String, _ title: String, _ symbol: String, active: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button {
            PlayerPlatform.selectionHaptic()
            action()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .frame(height: 24)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(active ? PlayerPalette.activeBlue : PlayerPalette.chromeFg)
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityIdentifier("player_portrait_\(id)_button")
    }

    private var episodePicker: some View {
        let layout = model.episodePanelLayout
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("选集").font(.headline)
                Text("共 \(layout.seasonEpisodes.count) 集")
                    .font(.subheadline)
                    .foregroundStyle(PlayerPalette.white54)
                Spacer()
                if layout.seasonNumbers.count > 1 {
                    seasonMenu(layout)
                }
            }
            .frame(minHeight: 36)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(layout.seasonEpisodes) { episode in
                            episodeButton(episode).id(episode.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .padding(.horizontal, -20)
                .onChange(of: layout.panelSeason, initial: true) { _, season in
                    if let current = model.currentEpisode, current.seasonNumber == season {
                        proxy.scrollTo(current.id, anchor: .center)
                    } else if let first = layout.seasonEpisodes.first {
                        proxy.scrollTo(first.id, anchor: .leading)
                    }
                }
                .onChange(of: model.currentEpisode?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func seasonMenu(_ layout: PlayerEpisodePanelLayout) -> some View {
        Menu {
            ForEach(layout.seasonNumbers, id: \.self) { season in
                Button("第 \(season) 季") {
                    model.selectPanelSeason(season, keepPlayingPage: false)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text("第 \(layout.panelSeason) 季").font(.subheadline.weight(.medium))
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .foregroundStyle(PlayerPalette.white70)
            .frame(minWidth: 64, minHeight: 44)
        }
        .accessibilityIdentifier("player_portrait_season")
    }

    private func episodeButton(_ episode: Episode) -> some View {
        let selected = episode.id == model.currentEpisode?.id
        let title = model.displayEpisodeTitle(episode)
        let tint = selected ? PlayerPalette.activeBlue : Color.white
        return Button {
            guard !selected else { return }
            Task { await model.playEpisode(at: model.globalIndex(of: episode)) }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    if selected { Image(systemName: "waveform") }
                    Text("第 \(episode.episodeNumber) 集")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                if title != "第\(episode.episodeNumber)集" {
                    Text(title)
                        .font(.footnote)
                        .foregroundStyle(selected ? tint : PlayerPalette.white60)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 13)
            .frame(minHeight: 68)
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerRelativeFrame(.horizontal, count: 3, spacing: 10)
            .background(selected ? PlayerPalette.accent.opacity(0.15) : Color.white.opacity(0.065),
                        in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("player_portrait_episode_\(episode.id)")
    }

    @ViewBuilder private var synopsis: some View {
        if let overview = media.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
            Text("剧情简介").font(.headline).padding(.top, 24)
            Text(overview)
                .font(.subheadline)
                .lineSpacing(6)
                .foregroundStyle(PlayerPalette.white70)
                .padding(.top, 10)
        }
    }

    private var sourceDetails: some View {
        DisclosureGroup(isExpanded: $showSource) {
            Text(source)
                .font(.footnote)
                .foregroundStyle(PlayerPalette.white60)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        } label: {
            Label("片源信息", systemImage: "folder")
                .font(.subheadline)
                .foregroundStyle(PlayerPalette.white60)
                .frame(height: 44)
        }
        .tint(PlayerPalette.white54)
        .padding(.top, 14)
        .accessibilityIdentifier("player_portrait_source")
    }
}
