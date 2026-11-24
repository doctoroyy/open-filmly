import OpenFilmlyCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 跨平台图像解码器 + `FilmlyImageCache` 异步渲染视图，失败或离线演示模式自动回落至胶片杂志美学海报版式。
public struct FilmlyPosterImage: View {
    @Environment(\.filmlyTokens) private var t

    private let media: Media
    private let cornerRadius: CGFloat
    private let showOverlayTitle: Bool
    @State private var loadedData: Data?

    public init(media: Media, cornerRadius: CGFloat = 14, showOverlayTitle: Bool = true) {
        self.media = media
        self.cornerRadius = cornerRadius
        self.showOverlayTitle = showOverlayTitle
    }

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let data = loadedData, let image = platformImage(from: data) {
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                editorialFallbackPoster
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .task(id: media.posterPath ?? media.id) {
            guard let raw = media.posterPath,
                  !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !raw.hasPrefix("demo://"),
                  let url = URL(string: raw) else {
                loadedData = nil
                return
            }
            if let data = try? await FilmlyImageCache.shared.loadImageData(from: url, maxPixelSize: 640) {
                loadedData = data
            }
        }
    }

    private var editorialFallbackPoster: some View {
        let palette = posterPalette(for: media.id)
        return ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [palette.top, palette.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // 胶片左上角微标装饰（避开右上角评分徽章）
            VStack {
                HStack {
                    Image(systemName: media.type == .tv ? "tv" : "film")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(Color.white.opacity(0.24))
                    Spacer()
                }
                Spacer()
            }
            .padding(10)

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.62)],
                startPoint: .center,
                endPoint: .bottom
            )

            if showOverlayTitle {
                VStack(alignment: .leading, spacing: 3) {
                    if !media.year.isEmpty {
                        Text(media.year)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(argb: 0xFFF0A84B))
                    }
                    Text(media.title)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(Color(argb: 0xFFF5F0E7))
                        .lineLimit(2)
                }
                .padding(10)
            }
        }
    }

    private func platformImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        guard let ui = UIImage(data: data) else { return nil }
        return Image(uiImage: ui)
        #elseif canImport(AppKit)
        guard let ns = NSImage(data: data) else { return nil }
        return Image(nsImage: ns)
        #else
        return nil
        #endif
    }

    private func posterPalette(for id: String) -> (top: Color, bottom: Color) {
        let presets: [(Color, Color)] = [
            (Color(argb: 0xFF2B241D), Color(argb: 0xFF12100E)),
            (Color(argb: 0xFF1E2936), Color(argb: 0xFF0E131A)),
            (Color(argb: 0xFF33201C), Color(argb: 0xFF170F0D)),
            (Color(argb: 0xFF232820), Color(argb: 0xFF10130F)),
            (Color(argb: 0xFF2B2330), Color(argb: 0xFF141117)),
        ]
        let hash = id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return presets[abs(hash) % presets.count]
    }
}
