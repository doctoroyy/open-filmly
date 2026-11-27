import Foundation

// MARK: - 媒体库时间戳格式（与 Flutter 版保持一致）

/// 媒体库数据库（`media` / `episodes` / `config` 里的播放进度）与 Flutter 版共用，
/// 其中的时间戳统一采用 Dart `DateTime.now().toIso8601String()` 的格式：
/// **本地时间、不带时区**，`2026-07-19T15:20:49.626063`（微秒部分为 0 时只有三位小数）。
///
/// 原生版早期写入的是 UTC 带 `Z` 的格式（`2026-11-25T00:06:23.094Z`）。两种格式混在同一列里，
/// 按字符串排序时会差出一个时区偏移（东八区是 8 小时），所以写入端统一成 Flutter 的格式，读取端两种都认。
///
/// 智能库（`intelligence.db`）是原生版独有的，仍然使用 `FilmlyDateCoding.string(from:)` 的 UTC 格式。
public extension FilmlyDateCoding {
    /// 媒体库用的时间戳：等价于 Dart `DateTime.toIso8601String()`（本地时间）。
    static func libraryString(from date: Date, timeZone: TimeZone = .current) -> String {
        let micros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        return dartLocalString(epochMicroseconds: micros, timeZone: timeZone)
    }

    /// 把自 Unix 纪元起的微秒数格式化成 Dart 本地时间字符串。
    static func dartLocalString(epochMicroseconds: Int64, timeZone: TimeZone = .current) -> String {
        var seconds = epochMicroseconds / 1_000_000
        var micros = epochMicroseconds % 1_000_000
        if micros < 0 {
            micros += 1_000_000
            seconds -= 1
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: Date(timeIntervalSince1970: TimeInterval(seconds))
        )
        var text = String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
            Int(micros / 1000)
        )
        // Dart 在微秒部分为 0 时只输出毫秒。
        let sub = Int(micros % 1000)
        if sub != 0 {
            text += String(format: "%03d", sub)
        }
        return text
    }

    /// 原生版早期写进 `media` / `episodes` 的格式：`yyyy-MM-ddTHH:mm:ss.SSSZ`（恰好三位小数、以 `Z` 结尾）。
    static func isLegacyNativeTimestamp(_ value: String) -> Bool {
        matches(legacyNativeColumnPattern, value)
    }

    /// 如果 [value] 是原生版早期的 UTC `Z` 格式，转换成媒体库统一的本地时间格式；其它任何写法原样返回。
    static func normalizedLibraryTimestamp(_ value: String, timeZone: TimeZone = .current) -> String {
        guard value.hasSuffix("Z"), isLegacyNativeTimestamp(value) else { return value }
        return convertUtcTimestamp(value, timeZone: timeZone) ?? value
    }

    /// 播放进度 JSON 里原生版早期写入的 `updatedAt`：`yyyy-MM-ddTHH:mm:ssZ`，小数部分可有可无（最多三位）。
    static func normalizedProgressTimestamp(_ value: String, timeZone: TimeZone = .current) -> String {
        guard value.hasSuffix("Z"), matches(legacyNativeProgressPattern, value) else { return value }
        return convertUtcTimestamp(value, timeZone: timeZone) ?? value
    }

    // MARK: 内部

    private static let legacyNativeColumnPattern = try! NSRegularExpression(
        pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$"#
    )
    private static let legacyNativeProgressPattern = try! NSRegularExpression(
        pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,3})?Z$"#
    )

    private static func matches(_ regex: NSRegularExpression, _ value: String) -> Bool {
        regex.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)) != nil
    }

    /// 这些字符串最多精确到毫秒：按毫秒取整后再格式化，避免浮点误差把 `.094` 变成 `.093999`。
    private static func convertUtcTimestamp(_ value: String, timeZone: TimeZone) -> String? {
        let millis = MediaLibraryBrowser.parseDateMillis(value)
        // 解析失败返回 0；合法输入不会早于 1970 年，直接当作无法转换。
        guard millis > 0 else { return nil }
        // 形似但不是合法时间的值（13 月、99 点…）会被日历悄悄进位成另一个时间点：
        // 按 UTC 格式化回去对不上原文的，一律不转换。
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        let roundTrip = dartLocalString(epochMicroseconds: millis * 1000, timeZone: utc)
        guard roundTrip.prefix(19) == value.prefix(19) else { return nil }
        return dartLocalString(epochMicroseconds: millis * 1000, timeZone: timeZone)
    }
}

public extension PlaybackProgress {
    /// 与 Flutter `PlaybackProgress.toJson()` 完全一致的 JSON（键的顺序也一致）；`mediaId` 由配置键承载。
    func flutterCompatibleJson(timeZone: TimeZone = .current) -> String {
        let updated = FilmlyDateCoding.libraryString(from: updatedAt, timeZone: timeZone)
        return "{\"positionMs\":\(positionMs),\"durationMs\":\(durationMs),"
            + "\"updatedAt\":\"\(updated)\",\"completed\":\(completed ? "true" : "false")}"
    }
}

// MARK: - 一次性修正

/// 把原生版早期写入的 UTC `Z` 时间戳改写成与 Flutter 一致的本地时间格式。
///
/// 幂等：只改写确实是原生旧格式的值，改写后的值不再匹配，重复运行不会再动任何行。
/// 时间点本身不变，只换表示法；Flutter 写入的值、无法识别的值一律不碰。
public enum LibraryTimestampNormalizer {
    public struct Report: Sendable, Equatable {
        /// `media.date_added` 被改写的行数。
        public var mediaDateAdded = 0
        /// `media.last_updated` 被改写的行数。
        public var mediaLastUpdated = 0
        /// `episodes.date_added` 被改写的行数。
        public var episodeDateAdded = 0
        /// `config` 里播放进度被改写的条数。
        public var playbackProgress = 0

        public init() {}

        public var total: Int { mediaDateAdded + mediaLastUpdated + episodeDateAdded + playbackProgress }
    }

    @discardableResult
    public static func normalize(
        _ appDatabase: AppDatabase,
        timeZone: TimeZone = .current
    ) async throws -> Report {
        let db = appDatabase.db
        let tables = try await db.tableNames()
        return try await db.inTransaction { tx in
            var report = Report()

            if tables.contains("media") {
                let rows = try tx.query(
                    "SELECT id, date_added, last_updated FROM media WHERE date_added LIKE '%Z' OR last_updated LIKE '%Z';"
                )
                for row in rows {
                    let id = row.string("id")
                    let added = row.string("date_added")
                    let fixedAdded = FilmlyDateCoding.normalizedLibraryTimestamp(added, timeZone: timeZone)
                    if fixedAdded != added {
                        try tx.execute(
                            "UPDATE media SET date_added = ? WHERE id = ?;",
                            arguments: [.text(fixedAdded), .text(id)]
                        )
                        report.mediaDateAdded += 1
                    }
                    let updated = row.string("last_updated")
                    let fixedUpdated = FilmlyDateCoding.normalizedLibraryTimestamp(updated, timeZone: timeZone)
                    if fixedUpdated != updated {
                        try tx.execute(
                            "UPDATE media SET last_updated = ? WHERE id = ?;",
                            arguments: [.text(fixedUpdated), .text(id)]
                        )
                        report.mediaLastUpdated += 1
                    }
                }
            }

            if tables.contains("episodes") {
                let rows = try tx.query("SELECT id, date_added FROM episodes WHERE date_added LIKE '%Z';")
                for row in rows {
                    let added = row.string("date_added")
                    let fixed = FilmlyDateCoding.normalizedLibraryTimestamp(added, timeZone: timeZone)
                    guard fixed != added else { continue }
                    try tx.execute(
                        "UPDATE episodes SET date_added = ? WHERE id = ?;",
                        arguments: [.text(fixed), .text(row.string("id"))]
                    )
                    report.episodeDateAdded += 1
                }
            }

            if tables.contains("config") {
                let prefix = PlaybackProgressRepository.keyPrefix
                let rows = try tx.query(
                    "SELECT key, value FROM config WHERE key LIKE ? AND value LIKE '%Z\"%';",
                    arguments: [.text("\(prefix)%")]
                )
                for row in rows {
                    let key = row.string("key")
                    guard key.hasPrefix(prefix),
                          let fixed = normalizedProgressValue(
                              row.string("value"),
                              mediaIdFromKey: String(key.dropFirst(prefix.count)),
                              timeZone: timeZone
                          ) else { continue }
                    try tx.execute(
                        "UPDATE config SET value = ? WHERE key = ?;",
                        arguments: [.text(fixed), .text(key)]
                    )
                    report.playbackProgress += 1
                }
            }
            return report
        }
    }

    /// 播放进度的值需要改写时返回新值，否则返回 `nil`。
    static func normalizedProgressValue(
        _ raw: String,
        mediaIdFromKey: String,
        timeZone: TimeZone
    ) -> String? {
        guard let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let stamp = object["updatedAt"] as? String,
              FilmlyDateCoding.normalizedProgressTimestamp(stamp, timeZone: timeZone) != stamp,
              let progress = PlaybackProgress.decodeCompatible(mediaIdFromKey: mediaIdFromKey, data: data),
              // 键与 JSON 里的 mediaId 对不上时，改写会丢掉 JSON 里的那个 id，宁可不动。
              progress.mediaId == mediaIdFromKey
        else { return nil }
        return progress.flutterCompatibleJson(timeZone: timeZone)
    }
}
