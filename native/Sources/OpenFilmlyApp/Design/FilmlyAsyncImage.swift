import Foundation
import OpenFilmlyCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 统一解析本地文件、TMDB 相对路径（`/abc.jpg` -> `baseUrl/size/abc.jpg`）与自定义镜像域名。
public enum FilmlyImageURLResolver {
    public static let defaultTmdbImageBaseUrl = "https://image.tmdb.org/t/p"

    public static func resolve(
        _ rawPath: String?,
        tmdbImageBaseUrl: String = "",
        size: String = "w500"
    ) -> URL? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleanedMirror = tmdbImageBaseUrl
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression)
        let effectiveBase = cleanedMirror.isEmpty ? defaultTmdbImageBaseUrl : cleanedMirror

        if trimmed.hasPrefix("file://") {
            return URL(string: trimmed)
        }
        if trimmed.hasPrefix("/") {
            // 单段路径如 `/x.jpg` 判定为 TMDB 相对图片路径，直接拼接网络地址，避免在主线程触发同步磁盘 stat。
            if trimmed.count > 1, !trimmed.dropFirst().contains("/") {
                return URL(string: "\(effectiveBase)/\(size)\(trimmed)")
            }
            return URL(fileURLWithPath: trimmed)
        }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            if !cleanedMirror.isEmpty,
               trimmed.lowercased().hasPrefix(defaultTmdbImageBaseUrl) {
                let suffix = String(trimmed.dropFirst(defaultTmdbImageBaseUrl.count))
                return URL(string: "\(cleanedMirror)\(suffix)")
            }
            return URL(string: trimmed)
        }
        return nil
    }
}

/// 高性能异步影视海报组件（磁盘缓存 + TMDB 相对路径/镜像重写 + 精致胶片占位）。
public struct FilmlyPosterImage: View {
    @Environment(\.filmlyTokens) private var t

    private let rawPath: String?
    private let title: String
    private let cornerRadius: CGFloat
    private let imageSize: String
    private let tmdbImageBaseUrl: String
    private let showOverlayTitle: Bool

    @State private var loadedImage: PlatformImage?
    @State private var didFailLoad = false

    public init(
        media: Media,
        cornerRadius: CGFloat = 12,
        showOverlayTitle: Bool = false,
        tmdbImageBaseUrl: String = ""
    ) {
        self.rawPath = media.posterPath
        self.title = media.title
        self.cornerRadius = cornerRadius
        self.imageSize = "w500"
        self.tmdbImageBaseUrl = tmdbImageBaseUrl
        self.showOverlayTitle = showOverlayTitle
    }

    public init(
        rawPath: String?,
        title: String = "",
        cornerRadius: CGFloat = 12,
        size: String = "w500",
        tmdbImageBaseUrl: String = ""
    ) {
        self.rawPath = rawPath
        self.title = title
        self.cornerRadius = cornerRadius
        self.imageSize = size
        self.tmdbImageBaseUrl = tmdbImageBaseUrl
        self.showOverlayTitle = false
    }

    public var body: some View {
        ZStack {
            placeholderView

            if let loadedImage {
                platformSwiftUIImage(loadedImage)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity.animation(.easeOut(duration: 0.18)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(t.borderSubtle, lineWidth: FilmlyThemeTokens.borderWidth)
        )
        .task(id: "\(rawPath ?? "")|\(tmdbImageBaseUrl)|\(imageSize)") {
            await loadIfNeeded()
        }
    }

    @ViewBuilder
    private var placeholderView: some View {
        ZStack {
            LinearGradient(
                colors: t.isDark
                    ? [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.06, green: 0.07, blue: 0.09)]
                    : [Color(red: 0.90, green: 0.87, blue: 0.82), Color(red: 0.84, green: 0.80, blue: 0.74)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 8) {
                Image(systemName: "film")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(t.textMuted)
                if (showOverlayTitle || didFailLoad || rawPath == nil), !title.isEmpty {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(t.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 10)
                }
            }
        }
    }

    private func loadIfNeeded() async {
        loadedImage = nil
        didFailLoad = false
        guard let url = FilmlyImageURLResolver.resolve(
            rawPath,
            tmdbImageBaseUrl: tmdbImageBaseUrl,
            size: imageSize
        ) else {
            didFailLoad = true
            return
        }
        if url.isFileURL {
            if let img = await Self.decodeLocalImage(atPath: url.path) {
                loadedImage = img
            } else {
                didFailLoad = true
                FilmlyLog.warning(.network, "本地海报解码失败", [
                    "host": "local",
                    "file": url.lastPathComponent,
                ])
            }
            return
        }
        do {
            let maxPx = imageSize == "w1280" ? 1280 : (imageSize == "w780" ? 780 : 600)
            let data = try await FilmlyImageCache.shared.loadImageData(from: url, maxPixelSize: maxPx)
            if let img = await Self.decodeImageData(data) {
                loadedImage = img
            } else {
                didFailLoad = true
                FilmlyLog.warning(.network, "网络海报解码失败", [
                    "host": url.host ?? "unknown",
                    "file": url.lastPathComponent,
                ])
            }
        } catch {
            if Self.isCancellation(error) { return }
            didFailLoad = true
            FilmlyLog.warning(.network, "网络海报加载失败", [
                "host": url.host ?? "unknown",
                "file": url.lastPathComponent,
                "error": error.localizedDescription,
            ])
        }
    }

    private static func decodeLocalImage(atPath path: String) async -> PlatformImage? {
        await Task.detached(priority: .userInitiated) {
            FilmlyImageSendableBox(image: decodePlatformImage(PlatformImage(contentsOfFile: path)))
        }.value.image
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private static func decodeImageData(_ data: Data) async -> PlatformImage? {
        await Task.detached(priority: .userInitiated) {
            FilmlyImageSendableBox(image: decodePlatformImage(PlatformImage(data: data)))
        }.value.image
    }
}

/// 详情页/横幅专用 16:9 剧照背景图组件（优先 `w1280` 剧照，自动降级海报错落纹理）。
public struct FilmlyBackdropImage: View {
    @Environment(\.filmlyTokens) private var t

    private let rawPath: String?
    private let tmdbImageBaseUrl: String

    @State private var loadedImage: PlatformImage?

    public init(rawPath: String?, tmdbImageBaseUrl: String = "") {
        self.rawPath = rawPath
        self.tmdbImageBaseUrl = tmdbImageBaseUrl
    }

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: t.isDark
                    ? [Color(red: 0.14, green: 0.13, blue: 0.12), t.canvas]
                    : [Color(red: 0.88, green: 0.84, blue: 0.78), t.canvas],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let loadedImage {
                platformSwiftUIImage(loadedImage)
                    .resizable()
                    .scaledToFill()
            }
        }
        .clipped()
        .task(id: "\(rawPath ?? "")|\(tmdbImageBaseUrl)|backdrop") {
            loadedImage = nil
            guard let url = FilmlyImageURLResolver.resolve(
                rawPath,
                tmdbImageBaseUrl: tmdbImageBaseUrl,
                size: "w1280"
            ) else { return }
            if url.isFileURL {
                loadedImage = await Task.detached(priority: .userInitiated) {
                    FilmlyImageSendableBox(image: decodePlatformImage(PlatformImage(contentsOfFile: url.path)))
                }.value.image
                return
            }
            do {
                let data = try await FilmlyImageCache.shared.loadImageData(from: url, maxPixelSize: 1280)
                loadedImage = await Task.detached(priority: .userInitiated) {
                    FilmlyImageSendableBox(image: decodePlatformImage(PlatformImage(data: data)))
                }.value.image
            } catch {
                if FilmlyPosterImage.isCancellation(error) { return }
                FilmlyLog.warning(.network, "剧照背景加载失败", [
                    "host": url.host ?? "unknown",
                    "file": url.lastPathComponent,
                    "error": error.localizedDescription,
                ])
            }
        }
    }
}

private struct FilmlyImageSendableBox: @unchecked Sendable {
    let image: PlatformImage?
}

#if canImport(UIKit)
private typealias PlatformImage = UIImage
private func platformSwiftUIImage(_ image: UIImage) -> Image { Image(uiImage: image) }
private func decodePlatformImage(_ image: UIImage?) -> UIImage? {
    image?.preparingForDisplay() ?? image
}
#elseif canImport(AppKit)
private typealias PlatformImage = NSImage
private func platformSwiftUIImage(_ image: NSImage) -> Image { Image(nsImage: image) }
private func decodePlatformImage(_ image: NSImage?) -> NSImage? {
    guard let image, image.isValid else { return nil }
    return image
}
#endif
