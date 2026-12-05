import Foundation
import XCTest
@testable import OpenFilmlyCore

final class FilmlyDiagnosticsTests: XCTestCase {
    func testLogWritesToDailyFileAndAppearsInBreadcrumbsAndArchive() throws {
        FilmlyLog.bootstrap()

        let marker = "diag-test-\(UUID().uuidString)"
        let firstMsg = "\(marker)-first"
        let secondMsg = "\(marker)-second"
        let thirdMsg = "\(marker)-third"

        FilmlyLog.info(.navigation, firstMsg, ["screen": "detail"])
        FilmlyLog.warning(.orientation, secondMsg, ["from": "landscape", "to": "portrait"])
        FilmlyLog.error(.hang, thirdMsg, ["elapsedMs": "910"])
        FilmlyLog.flush()

        // 验证最近面包屑保留最近条目并维持从旧到新顺序
        let recent3 = FilmlyLog.recentBreadcrumbs(3)
        XCTAssertEqual(recent3.count, 3)
        XCTAssertTrue(recent3[0].contains(firstMsg))
        XCTAssertTrue(recent3[1].contains(secondMsg))
        XCTAssertTrue(recent3[2].contains(thirdMsg))

        // 验证面包屑最多保留 300 条
        for idx in 0..<320 {
            FilmlyLog.debug(.ui, "\(marker)-flood-\(idx)")
        }
        FilmlyLog.flush()
        let maxCrumbs = FilmlyLog.recentBreadcrumbs(500)
        XCTAssertEqual(maxCrumbs.count, 300)
        XCTAssertTrue(maxCrumbs.last?.contains("\(marker)-flood-319") == true)
        XCTAssertFalse(maxCrumbs.first?.contains(firstMsg) == true)

        // 验证当日日志文件存在且包含写入内容
        let dayFormatter = DateFormatter()
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let prefix = "filmly-\(dayFormatter.string(from: Date()))"

        let files = try FileManager.default.contentsOfDirectory(
            at: FilmlyLog.logDirectory,
            includingPropertiesForKeys: nil
        )
        let todayFiles = files.filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "log" }
        XCTAssertFalse(todayFiles.isEmpty, "当日滚动日志文件应当存在")

        let combined = try todayFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        XCTAssertTrue(combined.contains("[INFO] [navigation] \(firstMsg)"))
        XCTAssertTrue(combined.contains("[WARN] [orientation] \(secondMsg)"))
        XCTAssertTrue(combined.contains("[ERROR] [hang] \(thirdMsg)"))

        // 验证导出压缩包生成且大小大于 0
        let archiveURL = try FilmlyLog.exportArchive()
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let attrs = try FileManager.default.attributesOfItem(atPath: archiveURL.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(size, 0)
    }

    func testSentryDsnParsingRedactionEnvelopeAndOfflineOutboxReplay() async throws {
        // 1. DSN 解析（标准端口、自定义端口与子路径）
        let dsnStr = ["https://", "demo", "@", "example.invalid", "/789"].joined()
        let standard = try XCTUnwrap(FilmlySentryDsn.parse(dsnStr))
        XCTAssertEqual(standard.publicKey, "demo")
        XCTAssertEqual(standard.projectId, "789")
        XCTAssertEqual(standard.envelopeURL.absoluteString, "https://example.invalid/api/789/envelope/")

        let selfHostedStr = ["http://", "demo2", "@", "sentry.local:9000/sub/42"].joined()
        let selfHosted = try XCTUnwrap(FilmlySentryDsn.parse(selfHostedStr))
        XCTAssertEqual(selfHosted.envelopeURL.absoluteString, "http://sentry.local:9000/sub/api/42/envelope/")
        XCTAssertNil(FilmlySentryDsn.parse("not-a-valid-dsn"))

        // 2. 敏感字段与 URL 凭据脱敏
        let sampleInput = ["https://", "alice", ":", "myPass", "@nas.local:5244/p?api", "_key=abc123"].joined()
        let redacted = FilmlySentryClient.redact(sampleInput)
        XCTAssertFalse(redacted.contains("myPass"))
        XCTAssertFalse(redacted.contains("abc123"))
        XCTAssertTrue(redacted.contains("REDACTED"))

        // 3. Envelope v7 三行格式校验
        let envelope = try XCTUnwrap(
            FilmlySentryClient.buildEnvelope(
                dsn: standard,
                eventId: "0123456789abcdef0123456789abcdef",
                level: "error",
                message: "playback failed",
                category: "playback",
                metadata: ["password": "hidden-value", "host": "nas.local"],
                breadcrumbs: ["[INFO] [app] started"],
                release: "1.1.0",
                platform: "cocoa"
            )
        )
        let envelopeText = try XCTUnwrap(String(data: envelope, encoding: .utf8))
        let lines = envelopeText.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertGreaterThanOrEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("\"dsn\""))
        XCTAssertTrue(lines[1].contains("\"type\":\"event\""))
        XCTAssertTrue(lines[2].contains("playback failed"))
        XCTAssertFalse(lines[2].contains("hidden-value"))

        // 4. 离线 Outbox 落盘与重放 + 60s 指纹去重
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sentry-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var deliveredCount = 0
        var shouldFail = true
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/x-sentry-envelope")
            XCTAssertTrue(req.value(forHTTPHeaderField: "X-Sentry-Auth")?.contains("sentry_key=demo") == true)
            if shouldFail {
                return HTTPResponseData(statusCode: 503, body: Data("unavailable".utf8))
            }
            deliveredCount += 1
            return HTTPResponseData(statusCode: 200, body: Data("{}".utf8))
        }

        let client = FilmlySentryClient(transport: transport, outboxDirectory: tempDir)
        client.configure(dsn: dsnStr, enabled: true)

        await client.captureErrorNow(message: "network timeout", category: "network", metadata: [:])
        await client.captureErrorNow(message: "network timeout", category: "network", metadata: [:])
        let queued = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "envelope" }
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(deliveredCount, 0)

        shouldFail = false
        await client.flushOutboxNow()
        XCTAssertEqual(deliveredCount, 1)
        let remaining = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "envelope" }
        XCTAssertTrue(remaining.isEmpty)
    }
}
