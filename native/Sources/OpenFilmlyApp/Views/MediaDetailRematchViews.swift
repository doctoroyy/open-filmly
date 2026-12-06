import OpenFilmlyCore
import SwiftUI

// MARK: - 修正影片匹配（_ReMatchDialog）

private enum MediaDetailRematchFilter: Hashable {
    case all
    case movie
    case tv

    var searchType: MediaType? {
        switch self {
        case .all: return nil
        case .movie: return .movie
        case .tv: return .tv
        }
    }
}

/// 手动搜索 TMDB 并把当前条目重新匹配到选中的结果。
/// 移动端为 84% 屏高的底部弹层，桌面端为 620×540 的对话框。
struct MediaDetailRematchDialog: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let media: Media
    let onClose: () -> Void
    /// 匹配成功后由详情页刷新自身数据。
    let onMatched: () async -> Void

    @State private var query: String
    @State private var selectedType: MediaDetailRematchFilter
    @State private var results: [TmdbSearchResult] = []
    @State private var isLoading = false
    @State private var isMatching = false
    @State private var errorMessage: String?
    @State private var searchSerial = 0
    @State private var closeHovered = false

    init(media: Media, onClose: @escaping () -> Void, onMatched: @escaping () async -> Void) {
        self.media = media
        self.onClose = onClose
        self.onMatched = onMatched
        _query = State(initialValue: media.title)
        let initialType: MediaDetailRematchFilter
        switch media.type {
        case .movie: initialType = .movie
        case .tv: initialType = .tv
        case .unknown: initialType = .all
        }
        _selectedType = State(initialValue: initialType)
    }

    private var asBottomSheet: Bool { MediaDetailPlatform.isMobile }
    private var hasApiKey: Bool { !appState.config.tmdbApiKey.isEmpty }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                if asBottomSheet {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(t.surface3)
                        .frame(width: 36, height: 4)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 12)
                }
                header
                    .padding(.bottom, 12)

                if hasApiKey {
                    searchRow
                        .padding(.bottom, 12)
                    filterTabs
                        .padding(.bottom, 14)
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 12.5))
                            .mediaDetailLineHeight(fontSize: 12.5)
                            .foregroundStyle(t.danger)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, 12)
                    }
                    resultsArea
                } else {
                    missingKeyState
                }
            }
            #if os(iOS)
            .padding(EdgeInsets(top: 10, leading: 18, bottom: 16, trailing: 18))
            #else
            .padding(24)
            #endif

            if isMatching {
                // 同步元数据期间锁定整个面板。
                VStack(spacing: 16) {
                    MediaDetailSpinner()
                    Text("正在同步更新影片元数据...")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(t.canvas.opacity(0.88))
            }
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.fraction(0.84)])
        .presentationDragIndicator(.hidden)
        .presentationCornerRadius(22)
        .presentationBackground(t.surface1)
        #else
        .frame(width: 620, height: 540)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(t.surface1))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .mediaDetailCardShadow(t)
        #endif
        .interactiveDismissDisabled(isMatching)
        .task {
            // 首次进入自动搜索一次。
            await performSearch()
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 0) {
            MediaDetailIcon(systemName: MediaDetailSymbol.rematch, size: 22, scale: 0.9)
                .foregroundStyle(t.accent)
            Text("修正影片匹配")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(t.textPrimary)
                .padding(.leading, 8)
            Spacer(minLength: 8)
            Button(action: onClose) {
                MediaDetailIcon(systemName: "xmark", size: 20, weight: .semibold, scale: 0.68)
                    .foregroundStyle(t.textSecondary)
                    // Material 3 IconButton：桌面 40×40，移动端含点按热区为 48×48。
                    .frame(width: asBottomSheet ? 48 : 40, height: asBottomSheet ? 48 : 40)
                    .background(Circle().fill(t.textPrimary.opacity(closeHovered ? 0.08 : 0)).padding(asBottomSheet ? 4 : 0))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { closeHovered = $0 }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("关闭")
            .accessibilityIdentifier("re-match_close_button")
        }
    }

    // MARK: 未配置 TMDB Key

    private var missingKeyState: some View {
        VStack(spacing: 0) {
            MediaDetailIcon(systemName: "key.fill", size: 44, weight: .regular, scale: 0.8)
                .foregroundStyle(t.textMuted)
            Text("未配置 TMDB API 密钥")
                .font(.system(size: 16, weight: .semibold))
                .mediaDetailLineHeight(fontSize: 16)
                .foregroundStyle(t.textPrimary)
                .padding(.top, 16)
            Text("请先前往设置配置 TMDB API Key")
                .font(.system(size: 13))
                .mediaDetailLineHeight(fontSize: 13)
                .foregroundStyle(t.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            MediaDetailRematchAccentButton(label: "去设置", systemName: "gearshape.fill", height: 44) {
                onClose()
                appState.pushDestination(.config)
            }
            .padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 搜索与类型过滤

    private var searchRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                MediaDetailIcon(systemName: "magnifyingglass", size: 18, weight: .medium, scale: 0.8)
                    .foregroundStyle(t.textMuted)
                TextField(
                    "",
                    text: $query,
                    prompt: Text("输入影片名字搜索...").foregroundStyle(t.textMuted)
                )
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                // Material 3 输入框文字的默认字距是 0.5。
                .tracking(0.5)
                .foregroundStyle(t.textPrimary)
                .tint(t.accent)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                .onSubmit { Task { await performSearch() } }
                .accessibilityIdentifier("re-match_search_input")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.surface2))

            MediaDetailRematchAccentButton(label: "搜索", systemName: nil, height: 40) {
                Task { await performSearch() }
            }
            .accessibilityIdentifier("re-match_search_button")
        }
    }

    private var filterTabs: some View {
        HStack(spacing: 8) {
            filterTab("全部", .all).accessibilityIdentifier("re-match_filter_all")
            filterTab("电影", .movie).accessibilityIdentifier("re-match_filter_movie")
            filterTab("电视剧", .tv).accessibilityIdentifier("re-match_filter_tv")
            Spacer(minLength: 0)
        }
    }

    private func filterTab(_ label: String, _ type: MediaDetailRematchFilter) -> some View {
        let selected = selectedType == type
        return Button {
            guard selectedType != type else { return }
            selectedType = type
            Task { await performSearch() }
        } label: {
            Text(label)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? t.onPrimary : t.textSecondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background {
                    // 描边用「外层描边色 + 内缩填充」两层实现：Capsule 的 strokeBorder 在两端会画出多余的竖线。
                    ZStack {
                        Capsule().fill(selected ? t.primary : t.borderSubtle)
                        Capsule()
                            .fill(selected ? t.primary : t.surface2)
                            .padding(selected ? 0 : FilmlyThemeTokens.borderWidth)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 搜索结果

    @ViewBuilder
    private var resultsArea: some View {
        if isLoading {
            MediaDetailSpinner()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.isEmpty {
            Text("未找到匹配条目，请修改关键字重新检索。")
                .font(.system(size: 13.5))
                .foregroundStyle(t.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(results.enumerated()), id: \.offset) { index, item in
                        MediaDetailRematchResultCard(
                            result: item,
                            imageBaseUrl: appState.config.tmdbImageBaseUrl
                        ) {
                            Task { await applyMatch(item) }
                        }
                        .accessibilityIdentifier("re-match_result_\(index)")
                    }
                }
                // 给悬停上浮与投影留出余量。
                .padding(.top, 4)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 行为

    private func performSearch() async {
        let apiKey = appState.config.tmdbApiKey
        guard !apiKey.isEmpty else { return }
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }

        searchSerial += 1
        let serial = searchSerial
        isLoading = true
        errorMessage = nil

        let service = appState.detailMakeTmdbService()
        let items = await service.searchAll(query: keyword, apiKey: apiKey, type: selectedType.searchType)
        // 连续切换类型 / 重复搜索时只采纳最后一次请求的结果。
        guard serial == searchSerial else { return }
        results = items
        isLoading = false
    }

    private func applyMatch(_ result: TmdbSearchResult) async {
        let apiKey = appState.config.tmdbApiKey
        guard !apiKey.isEmpty, !isMatching, let sync = appState.detailMakeMetadataSync() else { return }
        isMatching = true
        do {
            let success = try await sync.manualMatch(
                mediaId: media.id,
                tmdbId: result.id,
                type: result.type,
                apiKey: apiKey
            )
            if success {
                await onMatched()
                appState.showToast("已成功重新匹配为《\(result.title)》")
                onClose()
            } else {
                isMatching = false
                errorMessage = "匹配失败，无法获取影片详情。"
            }
        } catch {
            isMatching = false
            errorMessage = "匹配过程发生异常：\(error.localizedDescription)"
        }
    }
}

// MARK: - 强调色按钮（FilmlyButton accent）

private struct MediaDetailRematchAccentButton: View {
    @Environment(\.filmlyTokens) private var t

    let label: String
    let systemName: String?
    let height: CGFloat
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        MediaDetailTapScale(pressedScale: 0.97, action: action) {
            HStack(spacing: 8) {
                if let systemName {
                    MediaDetailIcon(systemName: systemName, size: 18, scale: 0.82)
                }
                Text(label)
                    .font(.system(size: 14, weight: .semibold))
                    .tracking(-0.2)
                    .lineLimit(1)
            }
            .foregroundStyle(t.onAccent)
            .padding(.horizontal, 18)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(t.accent.opacity(hovered ? 0.88 : 1))
            )
            .animation(.easeOut(duration: 0.16), value: hovered)
        }
        .onHover { hovered = $0 }
    }
}

// MARK: - 结果卡片（_ResultCard）

/// 搜索结果卡片：桌面端悬停时高亮描边并平滑上浮 3pt。
private struct MediaDetailRematchResultCard: View {
    @Environment(\.filmlyTokens) private var t

    let result: TmdbSearchResult
    let imageBaseUrl: String
    let onTap: () -> Void

    @State private var hovered = false

    private var isMovie: Bool { result.type == .movie }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 14) {
                poster
                    .frame(width: 44, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text(result.title)
                            .font(.system(size: 14.5, weight: .bold))
                            .mediaDetailLineHeight(fontSize: 14.5)
                            .foregroundStyle(t.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        typeBadge
                    }
                    Text(result.releaseDate.count >= 4 ? String(result.releaseDate.prefix(4)) : "未知年份")
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .mediaDetailLineHeight(fontSize: 12)
                        .foregroundStyle(t.textMuted)
                        .padding(.top, 4)
                    Text(result.overview.isEmpty ? "暂无该影片简介数据。" : result.overview)
                        .font(.system(size: 12))
                        .mediaDetailLineHeight(fontSize: 12, multiple: 1.4)
                        .foregroundStyle(t.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(hovered ? t.surface3 : t.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        hovered ? t.accent.opacity(0.55) : t.borderSubtle,
                        lineWidth: hovered ? 1 : FilmlyThemeTokens.borderWidth
                    )
            )
            .shadow(
                color: hovered ? (t.isDark ? Color(argb: 0x3D00_0000) : Color(argb: 0x0D1A_1714)) : Color.clear,
                radius: t.isDark ? 8 : 6,
                x: 0,
                y: t.isDark ? 6 : 3
            )
            .offset(y: hovered ? -3 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(.easeInOut(duration: 0.18), value: hovered)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private var poster: some View {
        if let raw = result.posterPath,
           let url = MediaDetailLibrary.networkImageUrl(raw, size: "w500", imageBaseUrl: imageBaseUrl) {
            MediaDetailFallbackImage(candidates: [url], maxPixelSize: 180) { _ in posterPlaceholder }
        } else {
            posterPlaceholder
        }
    }

    private var posterPlaceholder: some View {
        ZStack {
            t.surface3
            MediaDetailIcon(systemName: "movieclapper.fill", size: 20, weight: .regular, scale: 0.82)
                .foregroundStyle(t.textMuted)
        }
    }

    /// 对应 `FilmlyBadge(accent: isMovie)`。
    private var typeBadge: some View {
        Text(isMovie ? "电影" : "电视剧")
            .font(.system(size: 10.5, weight: .bold))
            .tracking(0.4)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .mediaDetailLineHeight(fontSize: 10.5)
            .foregroundStyle(isMovie ? t.accent : t.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isMovie ? t.accentSoft : t.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isMovie ? t.accent.opacity(0.30) : t.borderSubtle,
                        lineWidth: FilmlyThemeTokens.borderWidth
                    )
            )
    }
}
