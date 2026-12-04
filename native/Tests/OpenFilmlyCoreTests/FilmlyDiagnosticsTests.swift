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
}
