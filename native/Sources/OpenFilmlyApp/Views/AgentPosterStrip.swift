import OpenFilmlyCore
import SwiftUI

/// 内联影片结果横条：当工具返回影片列表时，直接内嵌可横向滑动的紧凑海报卡，
/// 点击后跳转详情页或从对应时间点播放。移植自 Flutter `AgentPosterStrip`。
struct AgentPosterStrip: View {
    @Environment(\.filmlyTokens) private var t

    let messageId: String
    let items: [AgentResultItem]
    let expanded: Bool
    let loadingKeys: Set<String>
    let errorMessages: [String: String]
    let onTapItem: (AgentResultItem, Int) -> Void
    let onToggleExpand: () -> Void
    var collapseLimit = 12
    var onPlayItem: ((AgentResultItem) -> Void)? = nil

    var body: some View {
        if !items.isEmpty {
            let total = items.count
            let visibleCount = (expanded || total <= collapseLimit) ? total : collapseLimit
            let hiddenCount = total - visibleCount

            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(0..<visibleCount, id: \.self) { index in
                            let key = "\(messageId):\(index)"
                            AgentPosterCard(
                                messageId: messageId,
                                index: index,
                                item: items[index],
                                loading: loadingKeys.contains(key),
                                error: errorMessages[key],
                                onTap: { onTapItem(items[index], index) },
                                onPlay: onPlayItem.map { handler in { handler(items[index]) } }
                            )
                        }
                    }
                }
                .frame(height: 186)

                if total > collapseLimit {
                    Button(action: onToggleExpand) {
                        Text(expanded ? "收起结果列表（共 \(total) 项）" : "展开其余 \(hiddenCount) 项（共 \(total) 项）")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(t.accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                    .accessibilityIdentifier("agent_result_expand_\(messageId)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent_result_list_\(messageId)")
        }
    }
}

private struct AgentPosterCard: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let messageId: String
    let index: Int
    let item: AgentResultItem
    let loading: Bool
    let error: String?
    let onTap: () -> Void
    var onPlay: (() -> Void)? = nil

    /// 结果条目自带海报优先；否则回退到媒体库当前记录的海报。
    private var posterPath: String? {
        if let direct = item.posterPath { return direct }
        guard let mediaId = item.mediaId else { return nil }
        return appState.allMedia.first { $0.id == mediaId }?.posterPath
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            FilmlyTapScale(onTap: loading ? nil : onTap) {
                VStack(alignment: .leading, spacing: 0) {
                    // 2:3 紧凑海报区
                    ZStack {
                        AgentPosterArtwork(posterPath: posterPath, title: item.title)
                        if loading {
                            Color.black.opacity(0.35)
                            FilmlySpinner(size: 18, lineWidth: 2, color: .white)
                        }
                    }
                    .frame(width: 104, height: 136)
                    .overlay(alignment: .bottomTrailing) {
                        if onPlay == nil, item.isPlayable, let startMs = item.startMs {
                            Text("播放 \(Self.formatTime(startMs))")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.72)))
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if item.evidenceLevel != .info {
                            AgentEvidenceTag(evidence: item.evidenceLevel)
                                .padding(6)
                                .accessibilityIdentifier("agent_result_evidence_\(messageId)_\(index)")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(1)
                        .padding(.top, 6)

                    Group {
                        if let error {
                            Text(error)
                                .foregroundStyle(t.danger)
                                .accessibilityIdentifier("agent_result_error_\(messageId)_\(index)")
                        } else {
                            Text(item.subtitle.isEmpty ? (item.isPlayable ? "点击续播" : "查看") : item.subtitle)
                                .foregroundStyle(t.textMuted)
                        }
                    }
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .padding(.top, 2)
                }
                .frame(width: 104, alignment: .leading)
                .contentShape(Rectangle())
            }

            if !loading, item.isPlayable, let onPlay {
                // 独立置于卡片上层角落，避免嵌套按钮吞掉卡片点击或触发双重响应
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button(action: onPlay) {
                            if let startMs = item.startMs {
                                HStack(spacing: 3) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 8.5, weight: .bold))
                                    Text(Self.formatTime(startMs))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(Color.black.opacity(0.76))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(Color.white.opacity(0.22), lineWidth: 0.7)
                                )
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 26)
                                    .background(Circle().fill(Color.black.opacity(0.74)))
                                    .overlay(Circle().stroke(Color.white.opacity(0.24), lineWidth: 0.7))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("播放 \(item.title)")
                        .accessibilityIdentifier("agent_result_play_\(messageId)_\(index)")
                    }
                }
                .frame(width: 104, height: 136)
                .padding(6)
            }
        }
        .frame(width: 104, alignment: .leading)
        .accessibilityIdentifier("agent_result_\(messageId)_\(index)")
    }

    private static func formatTime(_ milliseconds: Int) -> String {
        let totalSeconds = max(0, milliseconds / 1000)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%02d:%02d", totalSeconds / 60, seconds)
    }
}

private struct AgentPosterArtwork: View {
    @Environment(\.filmlyTokens) private var t
    @Environment(AppState.self) private var appState

    let posterPath: String?
    let title: String

    var body: some View {
        let mirror = appState.config.tmdbImageBaseUrl
        if FilmlyImageURLResolver.resolve(posterPath, tmdbImageBaseUrl: mirror) != nil {
            FilmlyPosterImage(rawPath: posterPath, title: title, cornerRadius: 0, tmdbImageBaseUrl: mirror)
        } else {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            ZStack {
                t.surface2
                Text(trimmed.isEmpty ? "片" : String(trimmed.prefix(1)))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(t.textMuted)
                    .padding(8)
            }
        }
    }
}

private struct AgentEvidenceTag: View {
    @Environment(\.filmlyTokens) private var t

    let evidence: AgentResultItemEvidence

    private var foreground: Color {
        switch evidence {
        case .confirmed: return t.ratingGold
        case .candidate: return Color(argb: 0xFFF3_EFE8)
        case .unavailable: return Color(argb: 0xFFA0_9C94)
        case .info: return t.accent
        }
    }

    var body: some View {
        Text(evidence.label)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.72)))
    }
}
