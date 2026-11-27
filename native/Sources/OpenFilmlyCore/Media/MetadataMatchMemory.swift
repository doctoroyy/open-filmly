import CryptoKit
import Foundation

/// 元数据补全时如何对待「之前匹配失败过」的条目。
public enum MetadataMatchRetryPolicy: Sendable, Equatable {
    /// 自动刷新（启动扫描、首页刷新）：还在退避期内的条目跳过。
    case respectBackoff
    /// 用户显式要求重新匹配：无视失败记忆，全部重试（结果仍会写回记忆）。
    case force
}

/// 一个条目的 TMDB 匹配失败记录。
public struct MetadataMatchAttempt: Sendable, Equatable {
    public let mediaId: String
    /// 失败时条目与 TMDB 配置的指纹；指纹变了说明这条记录已经过期。
    public let fingerprint: String
    /// 连续失败次数（指纹不变的前提下）。
    public let attempts: Int
    public let lastAttemptAt: Date

    public init(mediaId: String, fingerprint: String, attempts: Int, lastAttemptAt: Date) {
        self.mediaId = mediaId
        self.fingerprint = fingerprint
        self.attempts = attempts
        self.lastAttemptAt = lastAttemptAt
    }
}

/// TMDB「搜不到」的记忆：记下哪些条目匹配失败过，自动刷新时按退避间隔重试，
/// 而不是每次启动都把全部缺海报的条目再请求一遍。
///
/// - 只记录「确实搜不到」；网络错误、限流、Key 无效都不算失败。
/// - 条目的标题 / 年份 / 类型 / 路径，或 TMDB Key / 接口地址 / 图片地址变化后，旧记录自动失效。
/// - 数据放在媒体库数据库里一张独立的表（惰性创建），不改动 Flutter 版已有的表结构；
///   Flutter 版读到这张表会直接忽略。
public final class MetadataMatchMemory: Sendable {
    public static let tableName = "tmdb_match_attempts"

    /// 第 1、2、3 次失败后的重试间隔；之后一律按最后一档（30 天）。
    public static let retryIntervals: [TimeInterval] = [1, 3, 7, 30].map { $0 * 86_400 }

    private let db: SQLiteDatabase
    private let clock: @Sendable () -> Date

    public init(db: SQLiteDatabase, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.db = db
        self.clock = clock
    }

    public convenience init(appDatabase: AppDatabase, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.init(db: appDatabase.db, clock: clock)
    }

    // MARK: 规则

    /// 连续失败 [attempts] 次之后，要隔多久才再试。
    public static func retryInterval(afterAttempts attempts: Int) -> TimeInterval {
        let index = min(max(attempts, 1), retryIntervals.count) - 1
        return retryIntervals[index]
    }

    /// 条目与 TMDB 配置的指纹。API Key 只参与哈希，不会以明文落库。
    public static func fingerprint(
        media: Media,
        apiKey: String,
        apiBaseUrl: String,
        imageBaseUrl: String
    ) -> String {
        let fields = [
            media.title,
            media.year,
            media.type.rawValue,
            media.path,
            media.fullPath ?? "",
            apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
            apiBaseUrl,
            imageBaseUrl,
        ]
        let digest = SHA256.hash(data: Data(fields.joined(separator: "\u{1F}").utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// 现在是否应该（再）尝试匹配。没有记录、记录已过期、或退避间隔已过都算「该试了」。
    public func isDue(_ attempt: MetadataMatchAttempt?, fingerprint: String) -> Bool {
        guard let attempt, attempt.fingerprint == fingerprint else { return true }
        let elapsed = clock().timeIntervalSince(attempt.lastAttemptAt)
        // 系统时间被往回调过：记录在「未来」，不能让条目被无限期跳过。
        if elapsed < 0 { return true }
        return elapsed >= Self.retryInterval(afterAttempts: attempt.attempts)
    }

    // MARK: 读写

    public func loadAll() async throws -> [String: MetadataMatchAttempt] {
        try await ensureTable()
        let rows = try await db.query("SELECT * FROM \(Self.tableName);")
        var result: [String: MetadataMatchAttempt] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            let attempt = Self.map(row)
            result[attempt.mediaId] = attempt
        }
        return result
    }

    public func attempt(mediaId: String) async throws -> MetadataMatchAttempt? {
        try await ensureTable()
        return try await db.query(
            "SELECT * FROM \(Self.tableName) WHERE media_id = ? LIMIT 1;",
            arguments: [.text(mediaId)]
        ).first.map(Self.map)
    }

    /// 记一次「搜不到」。指纹与上次相同则失败次数加一，否则从 1 重新计。
    @discardableResult
    public func recordFailure(mediaId: String, fingerprint: String) async throws -> MetadataMatchAttempt {
        try await ensureTable()
        let now = clock()
        let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let table = Self.tableName
        let attempts = try await db.inTransaction { tx -> Int in
            let existing = try tx.query(
                "SELECT fingerprint, attempts FROM \(table) WHERE media_id = ? LIMIT 1;",
                arguments: [.text(mediaId)]
            ).first
            var attempts = 1
            if let existing, existing.string("fingerprint") == fingerprint {
                attempts = max(0, existing.int("attempts")) + 1
            }
            try tx.execute(
                """
                INSERT INTO \(table) (media_id, fingerprint, attempts, last_attempt_ms) VALUES (?, ?, ?, ?)
                ON CONFLICT(media_id) DO UPDATE SET
                    fingerprint = excluded.fingerprint,
                    attempts = excluded.attempts,
                    last_attempt_ms = excluded.last_attempt_ms;
                """,
                arguments: [.text(mediaId), .text(fingerprint), .integer(Int64(attempts)), .integer(nowMs)]
            )
            return attempts
        }
        return MetadataMatchAttempt(
            mediaId: mediaId,
            fingerprint: fingerprint,
            attempts: attempts,
            lastAttemptAt: Date(timeIntervalSince1970: Double(nowMs) / 1000)
        )
    }

    /// 匹配成功（或条目不再需要匹配）后清掉记录。
    public func clear(mediaId: String) async throws {
        try await ensureTable()
        try await db.execute("DELETE FROM \(Self.tableName) WHERE media_id = ?;", arguments: [.text(mediaId)])
    }

    public func clearAll() async throws {
        try await ensureTable()
        try await db.execute("DELETE FROM \(Self.tableName);")
    }

    /// 删掉媒体库里已经不存在的条目留下的记录，返回删除的行数。
    @discardableResult
    public func pruneOrphans() async throws -> Int {
        try await ensureTable()
        return try await db.execute(
            "DELETE FROM \(Self.tableName) WHERE media_id NOT IN (SELECT id FROM media);"
        )
    }

    public func count() async throws -> Int {
        try await ensureTable()
        return try await db.scalarInt("SELECT COUNT(*) FROM \(Self.tableName);")
    }

    // MARK: 内部

    /// 每次使用前都确认表存在：恢复备份 / 旧库迁移会把整个数据库换掉，表可能随之消失。
    private func ensureTable() async throws {
        try await db.executeBatch("""
        CREATE TABLE IF NOT EXISTS \(Self.tableName) (
            media_id TEXT PRIMARY KEY NOT NULL,
            fingerprint TEXT NOT NULL,
            attempts INTEGER NOT NULL DEFAULT 1,
            last_attempt_ms INTEGER NOT NULL
        );
        """)
    }

    private static func map(_ row: SQLiteRow) -> MetadataMatchAttempt {
        MetadataMatchAttempt(
            mediaId: row.string("media_id"),
            fingerprint: row.string("fingerprint"),
            attempts: row.int("attempts", default: 1),
            lastAttemptAt: Date(timeIntervalSince1970: Double(row.int64("last_attempt_ms")) / 1000)
        )
    }
}

/// 媒体库写操作的互斥锁：后台元数据补全与库内整理（会删除 / 合并 / 改写记录）可能同时进行，
/// 用它保证两边的「读出一行 → 改 → 写回」不会交错。不可重入。
public actor LibraryMutationLock {
    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    private func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            isLocked = false
        } else {
            // 锁直接交给下一个等待者，`isLocked` 保持为 true。
            waiters.removeFirst().resume()
        }
    }

    public nonisolated func withLock<T: Sendable>(
        _ body: @Sendable () async throws -> T
    ) async rethrows -> T {
        await acquire()
        do {
            let value = try await body()
            await release()
            return value
        } catch {
            await release()
            throw error
        }
    }
}
