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
        let standard = try XCTUnwrap(FilmlySentryDSN.parse(dsnStr))
        XCTAssertEqual(standard.publicKey, "demo")
        XCTAssertEqual(standard.projectId, "789")
        XCTAssertEqual(standard.envelopeURL.absoluteString, "https://example.invalid/api/789/envelope/")

        let selfHostedStr = ["http://", "demo2", "@", "sentry.local:9000/sub/42"].joined()
        let selfHosted = try XCTUnwrap(FilmlySentryDSN.parse(selfHostedStr))
        XCTAssertEqual(selfHosted.envelopeURL.absoluteString, "http://sentry.local:9000/sub/api/42/envelope/")
        XCTAssertNil(FilmlySentryDSN.parse("not-a-valid-dsn"))

        // 2. 敏感字段与 URL 凭据脱敏
        let sampleInput = ["https://", "alice", ":", "myPass", "@nas.local:5244/p?api", "_key=abc123"].joined()
        let redacted = FilmlySentryClient.sanitizeString(sampleInput)
        XCTAssertFalse(redacted.contains("myPass"))
        XCTAssertFalse(redacted.contains("abc123"))
        XCTAssertTrue(redacted.contains("REDACTED"))

        // 3. Envelope v7 三行格式校验
        let envelope = try XCTUnwrap(
            FilmlySentryClient.buildEnvelopeData(
                dsn: standard,
                level: .error,
                category: "playback",
                message: "playback failed",
                exceptionType: nil,
                exceptionValue: nil,
                stackSymbols: nil,
                metadata: ["password": "hidden-value", "host": "nas.local"],
                breadcrumbs: ["[INFO] [app] started"]
            )
        )
        let envelopeText = try XCTUnwrap(String(data: envelope, encoding: .utf8))
        let lines = envelopeText.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertGreaterThanOrEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("\"dsn\""))
        XCTAssertTrue(lines[1].contains("\"type\":\"event\""))
        XCTAssertTrue(lines[2].contains("playback failed"))
        XCTAssertFalse(lines[2].contains("hidden-value"))

        // 4. 离线 Outbox 落盘与重放
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sentry-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            var shouldFail = true
            var deliveredCount = 0
            func recordAttempt() -> Int {
                lock.lock()
                defer { lock.unlock() }
                if shouldFail { return 503 }
                deliveredCount += 1
                return 200
            }
            func setShouldFail(_ value: Bool) {
                lock.lock()
                shouldFail = value
                lock.unlock()
            }
            func getDelivered() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return deliveredCount
            }
        }
        let box = CounterBox()
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/x-sentry-envelope")
            XCTAssertTrue(req.value(forHTTPHeaderField: "X-Sentry-Auth")?.contains("sentry_key=demo") == true)
            let code = box.recordAttempt()
            return HTTPResponseData(statusCode: code, body: Data("{}".utf8))
        }

        let client = FilmlySentryClient(outboxDirectory: tempDir, transport: transport)
        client.configure(dsn: dsnStr, enabled: true)

        // 模拟未捕获异常同步写入离线队列
        let ex = NSException(name: .genericException, reason: "unit test crash", userInfo: nil)
        client.recordUncaughtExceptionSynchronously(ex)
        let queued = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "envelope" }
        XCTAssertEqual(queued.count, 1)

        // 网络失败时保留文件，恢复后重放并清理
        await client.flushOutbox()
        XCTAssertEqual(box.getDelivered(), 0)
        box.setShouldFail(false)
        await client.flushOutbox()
        XCTAssertEqual(box.getDelivered(), 1)
        let remaining = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "envelope" }
        XCTAssertTrue(remaining.isEmpty)
    }

    func testSentryDsnPriorityFallsBackToBuiltInDefault() throws {
        let userDsn = ["https://", "user", "@", "user.example.invalid", "/1"].joined()
        let envDsn = ["https://", "env", "@", "env.example.invalid", "/2"].joined()
        let plistDsn = ["https://", "plist", "@", "plist.example.invalid", "/3"].joined()
        let builtIn = FilmlySentryClient.builtInDefaultDSN
        let prodEnv: [String: String] = [:]

        // 内置默认 DSN 可被解析，且指向 open-filmly 的 Sentry 项目
        let parsedDefault = try XCTUnwrap(FilmlySentryDSN.parse(builtIn))
        XCTAssertEqual(parsedDefault.projectId, "4512657584816128")
        XCTAssertEqual(
            parsedDefault.envelopeURL.absoluteString,
            "https://o4512655152906240.ingest.us.sentry.io/api/4512657584816128/envelope/"
        )

        // 生产环境：全部留空时回退内置默认 DSN
        XCTAssertEqual(
            FilmlySentryClient.resolveEffectiveDsnRaw(
                configured: "", environment: prodEnv, infoDictionary: [:], builtInDefault: builtIn
            ),
            builtIn
        )
        // Info.plist 优先于内置默认
        XCTAssertEqual(
            FilmlySentryClient.resolveEffectiveDsnRaw(
                configured: "", environment: prodEnv, infoDictionary: ["FilmlySentryDSN": plistDsn], builtInDefault: builtIn
            ),
            plistDsn
        )
        // 环境变量优先于 Info.plist 与内置默认
        XCTAssertEqual(
            FilmlySentryClient.resolveEffectiveDsnRaw(
                configured: "", environment: ["FILMLY_SENTRY_DSN": envDsn],
                infoDictionary: ["FilmlySentryDSN": plistDsn], builtInDefault: builtIn
            ),
            envDsn
        )
        // 用户在设置中填写的 DSN 优先级最高
        XCTAssertEqual(
            FilmlySentryClient.resolveEffectiveDsnRaw(
                configured: userDsn, environment: ["SENTRY_DSN": envDsn],
                infoDictionary: ["FilmlySentryDSN": plistDsn], builtInDefault: builtIn
            ),
            userDsn
        )
        // 单元测试进程：不提供内置默认时保持为空，不会真实上报
        XCTAssertNil(
            FilmlySentryClient.resolveEffectiveDsnRaw(configured: "", environment: prodEnv, infoDictionary: [:])
        )
        XCTAssertTrue(FilmlySentryClient.isRunningUnitTests())
    }

    func testSentryDisabledToggleSuppressesBuiltInDefault() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("sentry-off-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let client = FilmlySentryClient(outboxDirectory: tempDir)
        client.configure(dsn: "", enabled: false)
        XCTAssertNil(client.activeDSN)

        client.configure(dsn: FilmlySentryClient.builtInDefaultDSN, enabled: false)
        XCTAssertNil(client.activeDSN)
    }

    func testSentryEnvelopeIncludesUserIdStacktraceAndDebugMeta() throws {
        let dsnStr = ["https://", "demo", "@", "example.invalid", "/789"].joined()
        let dsn = try XCTUnwrap(FilmlySentryDSN.parse(dsnStr))

        let frames = FilmlyBacktrace.captureCurrentThread(skipFrames: 0, maxFrames: 16)
        XCTAssertFalse(frames.isEmpty, "应当采集到当前线程调用栈帧")

        let debugImages = FilmlyBacktrace.collectDebugImages(forAddresses: frames.map(\.instructionAddr))
        XCTAssertFalse(debugImages.isEmpty, "应当采集到 Mach-O debug_meta 镜像信息")

        let user = FilmlySentryUser(id: "user-test-1234", username: "xiaoyu")
        let envelope = try XCTUnwrap(
            FilmlySentryClient.buildEnvelopeData(
                dsn: dsn,
                level: .error,
                category: "hang",
                message: nil,
                exceptionType: "AppHang",
                exceptionValue: "疑似卡死：主线程无响应 ≥ 3200ms",
                stackSymbols: nil,
                stackFrames: frames,
                debugImages: debugImages,
                user: user,
                threadName: "main",
                metadata: ["elapsedMs": "3200"],
                breadcrumbs: ["[INFO] [navigation] shellPush dest=agent"]
            )
        )
        let lines = try XCTUnwrap(String(data: envelope, encoding: .utf8))
            .split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertGreaterThanOrEqual(lines.count, 3)

        let payloadData = Data(lines[2].utf8)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        let userObj = try XCTUnwrap(json["user"] as? [String: Any])
        XCTAssertEqual(userObj["id"] as? String, "user-test-1234")
        XCTAssertEqual(userObj["username"] as? String, "xiaoyu")

        let debugMeta = try XCTUnwrap(json["debug_meta"] as? [String: Any])
        let images = try XCTUnwrap(debugMeta["images"] as? [[String: Any]])
        XCTAssertFalse(images.isEmpty)
        XCTAssertEqual(images.first?["type"] as? String, "macho")
        XCTAssertNotNil(images.first?["debug_id"] as? String)

        let exceptionObj = try XCTUnwrap(json["exception"] as? [String: Any])
        let values = try XCTUnwrap(exceptionObj["values"] as? [[String: Any]])
        let stacktrace = try XCTUnwrap(values.first?["stacktrace"] as? [String: Any])
        let serializedFrames = try XCTUnwrap(stacktrace["frames"] as? [[String: Any]])
        XCTAssertEqual(serializedFrames.count, frames.count)
        XCTAssertTrue((serializedFrames.first?["instruction_addr"] as? String)?.hasPrefix("0x") == true)
    }

    func testUserIdentityPersistenceAndHeartbeatThrottling() async throws {
        let suiteName = "com.openfilmly.tests.identity.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let id1 = FilmlyUserIdentity(userDefaults: defaults).userId
        let id2 = FilmlyUserIdentity(userDefaults: defaults).userId
        XCTAssertFalse(id1.isEmpty)
        XCTAssertEqual(id1, id2, "同一安装应返回稳定持久化匿名用户 ID")

        final class RequestRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var bodies: [[String: Any]] = []
            func append(_ body: [String: Any]) {
                lock.lock()
                bodies.append(body)
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return bodies.count
            }
        }
        let recorder = RequestRecorder()
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.httpMethod, "POST")
            XCTAssertEqual(req.url?.absoluteString, "https://api.filmly.doctoroyy.net/api/users/heartbeat")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
            if let data = req.httpBody,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                recorder.append(obj)
            }
            return HTTPResponseData(statusCode: 200, body: Data("{\"ok\":true}".utf8))
        }

        let heartbeat = FilmlyUserHeartbeat(
            identity: FilmlyUserIdentity(userDefaults: defaults),
            userDefaults: defaults,
            transport: transport,
            skipInUnitTests: false
        )

        let first = await heartbeat.sendHeartbeatAndWait()
        XCTAssertTrue(first)
        XCTAssertEqual(recorder.count, 1)
        XCTAssertEqual(recorder.bodies.first?["userId"] as? String, id1)
        XCTAssertNotNil(recorder.bodies.first?["platform"] as? String)
        XCTAssertNotNil(recorder.bodies.first?["appVersion"] as? String)
        XCTAssertNotNil(recorder.bodies.first?["appBuild"] as? String)
        XCTAssertNotNil(recorder.bodies.first?["osVersion"] as? String)
        XCTAssertNotNil(recorder.bodies.first?["locale"] as? String)

        // 1 小时节流窗口内不重复发送
        let second = await heartbeat.sendHeartbeatAndWait()
        XCTAssertFalse(second)
        XCTAssertEqual(recorder.count, 1)
    }
}
