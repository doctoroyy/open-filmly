import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 可选的真实 NAS 冒烟测试（默认跳过，不含任何凭据）。
///
/// 通过环境变量启用：
/// - `FILMLY_LIVE_SMB_HOST` / `FILMLY_LIVE_SMB_PORT` / `FILMLY_LIVE_SMB_USER` / `FILMLY_LIVE_SMB_PASS`
/// - `FILMLY_LIVE_SMB_FILE`：形如 `/share/dir/file.mkv` 的共享内绝对路径
/// - `FILMLY_LIVE_SMB_UNC_HOST`（可选）：经本机回环转发访问 NAS 时，TREE_CONNECT 仍需使用的真实主机名
final class PlayerLiveSmbTests: XCTestCase {
    private struct LiveEnv {
        let config: SmbConfig
        let file: String
    }

    private func liveEnv() throws -> LiveEnv {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["FILMLY_LIVE_SMB_HOST"], !host.isEmpty,
              let file = env["FILMLY_LIVE_SMB_FILE"], !file.isEmpty else {
            throw XCTSkip("未设置 FILMLY_LIVE_SMB_* 环境变量，跳过真实 NAS 冒烟测试")
        }
        let config = SmbConfig(
            host: host,
            port: UInt16(env["FILMLY_LIVE_SMB_PORT"] ?? "") ?? 445,
            username: env["FILMLY_LIVE_SMB_USER"] ?? "guest",
            password: env["FILMLY_LIVE_SMB_PASS"] ?? ""
        )
        return LiveEnv(config: config, file: file)
    }

    func testLiveSmbListReadAndProxyRangeStreaming() async throws {
        let live = try liveEnv()
        let smb = SmbService()
        func step(_ name: String) { print("LIVE-STEP \(name)"); fflush(stdout) }
        step("connect")
        try await smb.connect(live.config)
        step("connected")

        let parent = (live.file as NSString).deletingLastPathComponent
        let siblings = try await smb.listDirectory(path: parent)
        XCTAssertTrue(
            siblings.contains { $0.path == live.file },
            "目录列表应包含目标文件，实际 \(siblings.count) 项"
        )

        step("listed \(siblings.count)")
        let size = try await smb.length(of: live.file)
        step("size \(size)")
        XCTAssertGreaterThan(size, 1_000_000)

        let head = try await smb.read(sourceId: live.file, start: 0, end: 1023)
        XCTAssertEqual(head.count, 1024)
        step("head ok")

        // 跨越多次 SMB READ 的大块读取 + 文件尾部读取（MKV Cues / MP4 moov 常在文件末尾）。
        let big = try await smb.read(sourceId: live.file, start: 1_000_000, end: 1_000_000 + 2_500_000 - 1)
        XCTAssertEqual(big.count, 2_500_000)
        step("big ok")
        let tail = try await smb.read(sourceId: live.file, start: size - 4096, end: size - 1)
        XCTAssertEqual(tail.count, 4096)

        let proxy = LocalHttpRangeProxyServer(source: smb)
        try await proxy.start()
        let rawUrl = await proxy.urlFor(sourceId: live.file, displayName: (live.file as NSString).lastPathComponent)
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(rawUrl)))

        var headReq = URLRequest(url: url)
        headReq.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (proxiedHead, headResp) = try await URLSession.shared.data(for: headReq)
        XCTAssertEqual((headResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(proxiedHead, head)

        var midReq = URLRequest(url: url)
        midReq.setValue("bytes=1000000-3499999", forHTTPHeaderField: "Range")
        let (proxiedMid, midResp) = try await URLSession.shared.data(for: midReq)
        XCTAssertEqual((midResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(proxiedMid, big)

        var tailReq = URLRequest(url: url)
        tailReq.setValue("bytes=-4096", forHTTPHeaderField: "Range")
        let (proxiedTail, tailResp) = try await URLSession.shared.data(for: tailReq)
        XCTAssertEqual((tailResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(proxiedTail, tail)

        // 并发 Range（播放器探测索引 + 顺序读同时发生）不能串帧。
        async let a = URLSession.shared.data(for: headReq)
        async let b = URLSession.shared.data(for: tailReq)
        async let c = URLSession.shared.data(for: midReq)
        let (ra, rb, rc) = try await (a, b, c)
        XCTAssertEqual(ra.0, head)
        XCTAssertEqual(rb.0, tail)
        XCTAssertEqual(rc.0, big)

        if let hold = ProcessInfo.processInfo.environment["FILMLY_LIVE_SMB_HOLD_SECONDS"], let seconds = UInt64(hold) {
            // 供外部播放器 / ffprobe 手动拉流验证。
            print("FILMLY_LIVE_PROXY_URL=\(url.absoluteString)")
            fflush(stdout)
            try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
        }

        await proxy.stop()
        await smb.disconnect()
    }
}
