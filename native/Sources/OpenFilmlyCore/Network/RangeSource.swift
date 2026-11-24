import Foundation

/// 存储无关的按字节区间读取协议，供本地 HTTP Range 代理将 SMB / WebDAV / 内存资源暴露给原生播放器。
public protocol RangeSource: Sendable {
    /// 获取目标资源总字节数。
    func length(of sourceId: String) async throws -> Int64

    /// 读取闭区间 `[start, end]` 的字节切片。
    func read(sourceId: String, start: Int64, end: Int64) async throws -> Data
}

/// 内存态 `RangeSource` 实现，用于代理测试及内联媒体资源。
public actor InMemoryRangeSource: RangeSource {
    private var entries: [String: Data] = [:]

    public init(entries: [String: Data] = [:]) {
        self.entries = entries
    }

    public func register(id: String, data: Data) {
        entries[id] = data
    }

    public func length(of sourceId: String) throws -> Int64 {
        guard let data = entries[sourceId] else {
            throw NSError(domain: "InMemoryRangeSource", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "未找到内存资源：\(sourceId)",
            ])
        }
        return Int64(data.count)
    }

    public func read(sourceId: String, start: Int64, end: Int64) throws -> Data {
        guard let data = entries[sourceId] else {
            throw NSError(domain: "InMemoryRangeSource", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "未找到内存资源：\(sourceId)",
            ])
        }
        let total = Int64(data.count)
        guard total > 0, start >= 0, start <= end, start < total else {
            return Data()
        }
        let clampedEnd = min(end, total - 1)
        let lower = Int(start)
        let upper = Int(clampedEnd)
        return Data(data[lower...upper])
    }
}

/// 本地磁盘文件 `RangeSource` 实现。
public final class LocalFileRangeSource: RangeSource, Sendable {
    public init() {}

    public func length(of sourceId: String) async throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: sourceId)
        guard let size = attrs[.size] as? NSNumber else {
            throw NSError(domain: "LocalFileRangeSource", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "无法读取文件大小：\(sourceId)",
            ])
        }
        return size.int64Value
    }

    public func read(sourceId: String, start: Int64, end: Int64) async throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: sourceId))
        defer { try? handle.close() }
        guard end >= start, start >= 0 else { return Data() }
        try handle.seek(toOffset: UInt64(start))
        let count = Int(end - start + 1)
        return try handle.read(upToCount: count) ?? Data()
    }
}
