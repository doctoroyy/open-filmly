import OpenFilmlyCore
import SwiftUI

/// ⌘F 全局搜索浮层：与路由无关的整窗搜索面板。
///
/// 对应 Flutter `lib/widgets/global_search.dart`：
/// 55% 黑色遮罩，面板距顶 80、最大 640×560、圆角 20 的浮层装饰、内边距 16；
/// 220ms easeOutCubic 淡入 + 自上方 4% 滑入；实时检索全库，回车打开首个结果，Esc / 点击遮罩关闭。
struct ShellGlobalSearchView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.filmlyTokens) private var t

    @State private var query = ""
    @State private var phase: Phase = .idle
    @FocusState private var fieldFocused: Bool

    private enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
        case loaded([Media])
    }

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 672
            VStack(spacing: 12) {
                searchField
                results
            }
            .padding(16)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .filmlyFloatingDecoration(radius: 20, color: t.surface1)
            .frame(maxWidth: 640)
            .frame(maxHeight: max(160, min(560, geo.size.height - 80 - 16)), alignment: .top)
            .padding(.horizontal, narrow ? 16 : 0)
            .padding(.top, 80)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .ignoresSafeArea(.container, edges: .top)
        .accessibilityIdentifier("global_search_overlay")
        .task(id: trimmed) { await runSearch(trimmed) }
        .onAppear {
            // 浮层插入视图树后的下一帧再聚焦，避免首帧聚焦请求被丢弃。
            fieldFocused = true
            DispatchQueue.main.async { fieldFocused = true }
        }
        #if os(macOS)
        .onExitCommand { close() }
        #endif
    }

    // MARK: 输入行

    private var searchField: some View {
        HStack(spacing: 0) {
            FilmlyIcon("magnifyingglass", size: 22)
                .foregroundStyle(t.textSecondary)
                .padding(.trailing, 12)
            TextField(
                "",
                text: $query,
                prompt: Text("搜索全部影片、剧集…")
                    .font(.system(size: 18))
                    .kerning(FilmlyTypography.inputKerning)
                    .foregroundStyle(t.textMuted)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(t.textPrimary)
            .tint(t.accent)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($fieldFocused)
            .onSubmit { openFirstResult() }
            .onKeyPress(.escape) {
                close()
                return .handled
            }
            .accessibilityIdentifier("global_search_field")

            ShellOverlayIconButton(systemName: "xmark", iconSize: 24, tooltip: "关闭 (Esc)", action: close)
        }
    }

    // MARK: 结果区

    @ViewBuilder
    private var results: some View {
        if trimmed.isEmpty {
            hint("输入关键词以搜索整个媒体库")
        } else {
            switch phase {
            case .idle, .loading:
                FilmlySpinner(size: 36, lineWidth: 2, color: t.accent)
                    .padding(24)
                    .frame(maxWidth: .infinity)
            case .failed(let message):
                hint("搜索失败：\(message)")
            case .loaded(let items):
                if items.isEmpty {
                    hint("没有找到与 “\(trimmed)” 相关的内容")
                } else {
                    // 结果少时面板随内容收缩，多时在最大高度内滚动（对应 shrinkWrap ListView）。
                    ViewThatFits(in: .vertical) {
                        resultList(items)
                        ScrollView(showsIndicators: false) {
                            resultList(items)
                        }
                    }
                }
            }
        }
    }

    private func resultList(_ items: [Media]) -> some View {
        LazyVStack(spacing: 6) {
            ForEach(items) { media in
                ShellGlobalSearchResultTile(media: media) { open(media) }
            }
        }
    }

    private func hint(_ message: String) -> some View {
        Text(message)
            .filmlyText(size: 14)
            .foregroundStyle(t.textMuted)
            .multilineTextAlignment(.center)
            .padding(.vertical, 40)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
    }

    // MARK: 行为

    private func runSearch(_ term: String) async {
        guard !term.isEmpty else {
            phase = .idle
            return
        }
        // 已有结果时保留旧列表直到新结果返回，避免逐键闪烁；首次检索显示加载圈。
        if case .loaded = phase {} else { phase = .loading }
        try? await Task.sleep(nanoseconds: 120_000_000)
        guard !Task.isCancelled else { return }
        do {
            let items = try await appState.shellSearchMedia(term)
            guard !Task.isCancelled else { return }
            phase = .loaded(items)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func openFirstResult() {
        guard !trimmed.isEmpty, case .loaded(let items) = phase, let first = items.first else { return }
        open(first)
    }

    private func open(_ media: Media) {
        close()
        appState.shellPush(.mediaDetail(media.id))
    }

    private func close() {
        appState.showGlobalSearch = false
    }
}

/// 全局搜索结果行：36×36 图标槽 + 片名 / 年份 + 评分。
private struct ShellGlobalSearchResultTile: View {
    @Environment(\.filmlyTokens) private var t

    let media: Media
    let onTap: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 0) {
                Group {
                    if media.type == .tv {
                        FilmlyGlyphIcon(.liveTv, size: 18)
                    } else {
                        FilmlyIcon("movieclapper.fill", size: 18)
                    }
                }
                .foregroundStyle(t.iconPlateFg)
                .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.iconPlateBg))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
                    )
                    .padding(.trailing, 12)

                VStack(alignment: .leading, spacing: 0) {
                    Text(media.title)
                        .filmlyText(size: 15, weight: .medium)
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                    if !media.year.isEmpty {
                        Text(media.year)
                            .filmlyText(size: 12)
                            .foregroundStyle(t.textMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let rating = ShellFormat.rating(media.rating) {
                    Text("★ \(rating)")
                        .filmlyText(size: 13, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(t.ratingGold)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(hovered ? t.surface2.opacity(0.55) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// 浮层内的纯图标按钮（对应 Material `IconButton`：40×40 点击区、悬停圆形底色、tooltip）。
struct ShellOverlayIconButton: View {
    @Environment(\.filmlyTokens) private var t

    let systemName: String
    var iconSize: CGFloat = 24
    var tooltip: String
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            FilmlyIcon(systemName, size: iconSize)
                .foregroundStyle(t.textSecondary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(hovered ? t.surface2.opacity(0.55) : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

/// 壳层共用的格式化工具。
enum ShellFormat {
    /// 对应 Flutter `formatRating`：评分统一显示一位小数（`8.381` → `8.4`），非数字原样返回。
    static func rating(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        guard let number = Double(raw), number.isFinite else { return raw }
        return String(format: "%.1f", number)
    }

    /// 对应命令面板 `_formatTimestamp`：`mm:ss`，超过一小时为 `hh:mm:ss`。
    static func timestamp(milliseconds: Int) -> String {
        let total = max(0, milliseconds / 1000)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", total / 60, seconds)
    }
}
