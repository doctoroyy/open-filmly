import CryptoKit
import Foundation
import ImageIO

/// 内存图片包装载体（用于 `NSCache` 对象化存储）。
private final class CachedImageBlob {
    let data: Data
    init(_ data: Data) { self.data = data }
}

/// 原生双级图片缓存（内存 `NSCache` + 磁盘 SHA256 缓存 + `ImageIO` 降采样）。
public actor FilmlyImageCache {
    public static let shared = FilmlyImageCache()

    private let memoryCache = NSCache<NSString, CachedImageBlob>()
    private let diskDirectory: URL
    private let transport: HTTPTransport
    private let maxDiskBytes: Int64

    public init(
        directory: URL? = nil,
        transport: HTTPTransport = URLSessionHTTPTransport.shared,
        maxDiskBytes: Int64 = 250 * 1024 * 1024,
        memoryCountLimit: Int = 240
    ) {
        if let directory {
            self.diskDirectory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.diskDirectory = caches.appendingPathComponent("OpenFilmlyImageCache", isDirectory: true)
        }
        self.transport = transport
        self.maxDiskBytes = maxDiskBytes
        self.memoryCache.countLimit = memoryCountLimit
        try? FileManager.default.createDirectory(at: self.diskDirectory, withIntermediateDirectories: true)
    }

    public func cacheKey(for url: URL, maxPixelSize: Int?) -> String {
        if let maxPixelSize, maxPixelSize > 0 {
            return "\(url.absoluteString)#w\(maxPixelSize)"
        }
        return url.absoluteString
    }

    public func cachedData(forKey key: String) -> Data? {
        if let mem = memoryCache.object(forKey: key as NSString) {
            return mem.data
        }
        let diskFile = diskFileURL(forKey: key)
        guard let data = try? Data(contentsOf: diskFile), !data.isEmpty else {
            return nil
        }
        memoryCache.setObject(CachedImageBlob(data), forKey: key as NSString, cost: data.count)
        return data
    }

    public func store(data: Data, forKey key: String) {
        guard !data.isEmpty else { return }
        memoryCache.setObject(CachedImageBlob(data), forKey: key as NSString, cost: data.count)
        let fileURL = diskFileURL(forKey: key)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic])
    }

    /// 优先从内存/磁盘读取；未命中时从网络拉取并在需要时通过 ImageIO 进行缩略图降采样。
    public func loadImageData(
        from url: URL,
        headers: [String: String] = [:],
        maxPixelSize: Int? = 720
    ) async throws -> Data {
        let key = cacheKey(for: url, maxPixelSize: maxPixelSize)
        if let hit = cachedData(forKey: key) {
            return hit
        }

        if url.isFileURL {
            let raw = try Data(contentsOf: url)
            let processed = Self.downsampleIfNeeded(raw, maxPixelSize: maxPixelSize) ?? raw
            store(data: processed, forKey: key)
            return processed
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        for (headerKey, value) in headers {
            request.setValue(value, forHTTPHeaderField: headerKey)
        }
        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode), !response.body.isEmpty else {
            throw HTTPClientError.httpStatus(code: response.statusCode, body: "图片加载失败")
        }

        let processed = Self.downsampleIfNeeded(response.body, maxPixelSize: maxPixelSize) ?? response.body
        store(data: processed, forKey: key)
        return processed
    }

    /// 预热海报/背景图缓存。
    public func prefetch(urls: [URL], maxPixelSize: Int? = 720) async {
        for url in urls {
            _ = try? await loadImageData(from: url, maxPixelSize: maxPixelSize)
        }
    }

    public func diskUsageBytes() -> Int64 {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for url in urls {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    public func pruneIfNeeded() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else {
            return
        }

        var items: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? Date.distantPast
            total += size
            items.append((url, size, modified))
        }
        guard total > maxDiskBytes else { return }

        items.sort { $0.modified < $1.modified }
        for entry in items {
            if total <= maxDiskBytes { break }
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    public func clearAll() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDirectory)
        try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
    }

    private func diskFileURL(forKey key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory.appendingPathComponent("\(hex).imgcache")
    }

    private static func downsampleIfNeeded(_ data: Data, maxPixelSize: Int?) -> Data? {
        guard let maxPixelSize, maxPixelSize > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return outData as Data
    }
}
