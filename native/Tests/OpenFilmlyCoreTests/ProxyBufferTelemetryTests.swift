import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 验证本地 Range 流媒体代理的连续前向缓存遥测（`bufferTelemetry`），
/// 确保三层进度条能真实反映已预读缓存区间而非写死常量。
final class ProxyBufferTelemetryTests: XCTestCase {
    func testBufferTelemetryReportsContiguousCachedBytesAfterWarmAndRangeRead() async throws {
        let totalSize = 6 * 1_048_576
        let payload = Data(repeating: 0x5A, count: totalSize)
        let source = InMemoryRangeSource(entries: ["demo/movie.mkv": payload])
        let proxy = LocalHttpRangeProxyServer(source: source)

        try await proxy.start()
        let urlString = await proxy.urlFor(sourceId: "demo/movie.mkv", displayName: "movie.mkv")
        let streamUrl = try XCTUnwrap(urlString.flatMap(URL.init(string:)))

        // 1. 预热前 3 MB 分块后，遥测应精确返回从 0 起的连续已缓存字节末偏移
        await proxy.warmCache(sourceId: "demo/movie.mkv", bytes: 3 * 1_048_576)
        let warmTelemetry = await proxy.bufferTelemetry(forStreamUrl: streamUrl.absoluteString)
        let first = try XCTUnwrap(warmTelemetry)
        XCTAssertEqual(first.totalBytes, Int64(totalSize))
        XCTAssertGreaterThanOrEqual(first.contiguousCachedEndOffset, Int64(3 * 1_048_576))

        // 2. 发起 HTTP 206 Range 请求后，当前读取游标与前向缓存应推进并包含后续预读块
        var req = URLRequest(url: streamUrl)
        req.setValue("bytes=1048576-1572863", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(data.count, 524_288)

        let afterReadTelemetry = await proxy.bufferTelemetry(forStreamUrl: streamUrl.absoluteString)
        let afterRead = try XCTUnwrap(afterReadTelemetry)
        XCTAssertGreaterThanOrEqual(afterRead.currentReadOffset, 1_048_576)
        XCTAssertGreaterThanOrEqual(afterRead.contiguousCachedEndOffset, Int64(2 * 1_048_576))

        // 3. 未知 token 应返回 nil
        let unknown = await proxy.bufferTelemetry(forStreamUrl: "http://127.0.0.1:9999/stream/unknown-999/bad.mkv")
        XCTAssertNil(unknown)

        await proxy.stop()
    }
}
