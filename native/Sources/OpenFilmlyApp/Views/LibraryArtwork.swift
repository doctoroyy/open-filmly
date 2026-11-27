import OpenFilmlyCore
import SwiftUI

#if canImport(UIKit)
import UIKit
private typealias LibraryPlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
private typealias LibraryPlatformImage = NSImage
#endif

// MARK: - 图片地址解析（对应 Flutter `FilmlyImageCache.networkUrl`）

/// 海报 / 剧照的实际来源：网络地址或本地文件。
enum LibraryArtworkSource: Hashable, Sendable {
    case remote(URL)
    case file(URL)

    /// TMDB 图片尺寸档位（对应 Flutter `TmdbImageSize`）。
    enum TmdbSize: String, Sendable {
        case w500
        case w780
    }

    private static let defaultTmdbImageBaseUrl = "https://image.tmdb.org/t/p"

    /// 把数据库里存的海报 / 背景路径解析为可加载的来源：
    /// - 完整 URL：原样使用；配置了自定义 TMDB 图片镜像时，把官方域名重写到镜像；
    /// - 单段相对路径（`/abc.jpg`）：拼成 `<镜像或官方基址>/<尺寸>/abc.jpg`；
    /// - 其余（含多段斜杠的绝对路径）：视为本地文件。
    static func resolve(_ path: String?, size: TmdbSize, imageBaseUrl: String) -> LibraryArtworkSource? {
        let value = (path ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let customBase = normalizedImageBaseUrl(imageBaseUrl)

        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            var resolved = value
            if let customBase {
                for prefix in ["https://image.tmdb.org/t/p", "http://image.tmdb.org/t/p"]
                where value.hasPrefix(prefix + "/") {
                    resolved = customBase + value.dropFirst(prefix.count)
                    break
                }
            }
            return URL(string: resolved).map(LibraryArtworkSource.remote)
        }

        if value.hasPrefix("file://") {
            return URL(string: value).map(LibraryArtworkSource.file)
        }

        if value.hasPrefix("/"), value.count > 1, !value.dropFirst().contains("/") {
            let base = customBase ?? defaultTmdbImageBaseUrl
            return URL(string: "\(base)/\(size.rawValue)\(value)").map(LibraryArtworkSource.remote)
        }

        if value.hasPrefix("/") {
            return .file(URL(fileURLWithPath: value))
        }
        // 既不是 URL 也不是文件路径（例如演示数据的 `demo://` 占位）——没有可加载的图片。
        return nil
    }

    /// 校验并归一化用户填写的 TMDB 图片镜像基址；为空或不合法时返回 `nil`（回退官方域名）。
    private static func normalizedImageBaseUrl(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              components.scheme == "http" || components.scheme == "https",
              !(components.host ?? "").isEmpty
        else { return nil }
        var result = trimmed
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }

    fileprivate var url: URL {
        switch self {
        case .remote(let url), .file(let url): return url
        }
    }

    fileprivate func cacheKey(maxPixelSize: Int) -> String {
        "\(url.absoluteString)#\(maxPixelSize)"
    }
}

// MARK: - 已解码图片的内存缓存

/// 已解码图片的进程内缓存。命中时同步出图、跳过淡入，
/// 从详情页返回列表或货架横滑复用时不会再闪一次占位（对应 Flutter 侧的 `ImageCache` 命中判断）。
@MainActor
private final class LibraryArtworkMemoryCache {
    static let shared = LibraryArtworkMemoryCache()

    private let cache: NSCache<NSString, LibraryPlatformImage> = {
        let cache = NSCache<NSString, LibraryPlatformImage>()
        cache.countLimit = 360
        return cache
    }()

    func image(forKey key: String) -> LibraryPlatformImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: LibraryPlatformImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

/// 跨并发域传递已解码图片（平台图片类型不可变，传递后只读）。
private struct LibraryDecodedImage: @unchecked Sendable {
    let image: LibraryPlatformImage

    /// 在后台线程解码，避免滚动时主线程掉帧。
    static func decode(_ data: Data) -> LibraryDecodedImage? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return LibraryDecodedImage(image: image.preparingForDisplay() ?? image)
        #elseif canImport(AppKit)
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return LibraryDecodedImage(image: image)
        #endif
    }
}

// MARK: - 异步图片视图

/// 带磁盘 + 内存缓存的图片视图（对应 Flutter `FilmlyNetworkImage` / `Image.file`）。
///
/// 按顺序尝试 `candidates`（例如先剧照后海报），全部失败时显示 `failure`；
/// 加载期间显示 `placeholder`，未命中内存缓存时 120ms 淡入。图片以 cover 方式铺满自身区域。
struct LibraryArtworkImage<Placeholder: View, Failure: View>: View {
    private let candidates: [LibraryArtworkSource]
    private let maxPixelSize: Int
    private let placeholder: Placeholder
    private let failure: Failure

    @State private var loaded: (key: String, image: LibraryPlatformImage)?
    @State private var failedKey: String?

    init(
        candidates: [LibraryArtworkSource?],
        maxPixelSize: Int,
        @ViewBuilder placeholder: () -> Placeholder,
        @ViewBuilder failure: () -> Failure
    ) {
        self.candidates = candidates.compactMap { $0 }
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder()
        self.failure = failure()
    }

    private var requestKey: String {
        candidates.map { $0.cacheKey(maxPixelSize: maxPixelSize) }.joined(separator: "|")
    }

    private var resolvedImage: LibraryPlatformImage? {
        if let loaded, loaded.key == requestKey { return loaded.image }
        for candidate in candidates {
            if let hit = LibraryArtworkMemoryCache.shared.image(forKey: candidate.cacheKey(maxPixelSize: maxPixelSize)) {
                return hit
            }
        }
        return nil
    }

    var body: some View {
        let key = requestKey
        let image = resolvedImage
        ZStack {
            if image == nil {
                if candidates.isEmpty || failedKey == key {
                    failure
                } else {
                    placeholder
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if let image {
                Self.swiftUIImage(image)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .clipped()
        .task(id: key) { await load(key: key) }
    }

    private func load(key: String) async {
        guard !candidates.isEmpty, resolvedImage == nil else { return }
        for candidate in candidates {
            if Task.isCancelled { return }
            let cacheKey = candidate.cacheKey(maxPixelSize: maxPixelSize)
            guard let data = try? await FilmlyImageCache.shared.loadImageData(
                from: candidate.url,
                maxPixelSize: maxPixelSize
            ) else { continue }
            guard let decoded = await Task.detached(priority: .userInitiated, operation: {
                LibraryDecodedImage.decode(data)
            }).value else { continue }
            if Task.isCancelled { return }
            LibraryArtworkMemoryCache.shared.store(decoded.image, forKey: cacheKey)
            withAnimation(.easeOut(duration: 0.12)) {
                loaded = (key, decoded.image)
                failedKey = nil
            }
            return
        }
        if !Task.isCancelled {
            failedKey = key
        }
    }

    private static func swiftUIImage(_ image: LibraryPlatformImage) -> Image {
        #if canImport(UIKit)
        return Image(uiImage: image)
        #elseif canImport(AppKit)
        return Image(nsImage: image)
        #endif
    }
}

// MARK: - 图标

/// Material `_rounded` 实心图标的近似：SF Symbol 配圆体字重，轮廓更接近原版的圆润感。
struct LibraryRoundedSymbol: View {
    let systemName: String
    let size: CGFloat
    var weight: Font.Weight = .semibold

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.82, weight: weight, design: .rounded))
            .frame(width: size, height: size)
    }
}
