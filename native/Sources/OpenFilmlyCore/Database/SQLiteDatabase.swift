import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite 标量参数与字段值表示。
public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

/// SQLite 查询结果单行访问封装。
public struct SQLiteRow: Sendable, Equatable {
    public let columns: [String: SQLiteValue]

    public init(columns: [String: SQLiteValue]) {
        self.columns = columns
    }

    public func string(_ name: String, default fallback: String = "") -> String {
        switch columns[name] {
        case .text(let value): return value
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        default: return fallback
        }
    }

    public func optionalString(_ name: String) -> String? {
        switch columns[name] {
        case .text(let value): return value
        case .integer(let value): return String(value)
        case .real(let value): return String(value)
        default: return nil
        }
    }

    public func int(_ name: String, default fallback: Int = 0) -> Int {
        Int(int64(name, default: Int64(fallback)))
    }

    public func optionalInt(_ name: String) -> Int? {
        guard let value = optionalInt64(name) else { return nil }
        return Int(value)
    }

    public func int64(_ name: String, default fallback: Int64 = 0) -> Int64 {
        optionalInt64(name) ?? fallback
    }

    public func optionalInt64(_ name: String) -> Int64? {
        switch columns[name] {
        case .integer(let value): return value
        case .real(let value): return Int64(value)
        case .text(let value): return Int64(value)
        default: return nil
        }
    }

    public func double(_ name: String, default fallback: Double = 0) -> Double {
        optionalDouble(name) ?? fallback
    }

    public func optionalDouble(_ name: String) -> Double? {
        switch columns[name] {
        case .real(let value): return value
        case .integer(let value): return Double(value)
        case .text(let value): return Double(value)
        default: return nil
        }
    }

    public func bool(_ name: String, default fallback: Bool = false) -> Bool {
        guard let val = optionalInt64(name) else { return fallback }
        return val != 0
    }

    public func data(_ name: String) -> Data? {
        switch columns[name] {
        case .blob(let data): return data
        default: return nil
        }
    }
}

/// SQLite 底层错误类型。
public enum SQLiteDatabaseError: Error, LocalizedError, Sendable {
    case openFailed(path: String, message: String)
    case prepareFailed(sql: String, message: String)
    case stepFailed(sql: String, message: String)
    case invalidDatabase(message: String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let path, let message):
            return "打开 SQLite 数据库失败（\(path)）：\(message)"
        case .prepareFailed(let sql, let message):
            return "SQL 编译失败：\(message)\nSQL: \(sql)"
        case .stepFailed(let sql, let message):
            return "SQL 执行失败：\(message)\nSQL: \(sql)"
        case .invalidDatabase(let message):
            return "数据库校验失败：\(message)"
        }
    }
}

/// 同步事务上下文（仅在 `SQLiteDatabase.inTransaction` 内部同步执行，防止 Actor 重入破坏原子性）。
public final class SQLiteTransaction {
    private let db: OpaquePointer

    init(db: OpaquePointer) {
        self.db = db
    }

    @discardableResult
    public func execute(_ sql: String, arguments: [SQLiteValue] = []) throws -> Int {
        try SQLiteExecutor.execute(db: db, sql: sql, arguments: arguments)
    }

    public func query(_ sql: String, arguments: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try SQLiteExecutor.query(db: db, sql: sql, arguments: arguments)
    }

    public func executeBatch(_ sql: String) throws {
        try SQLiteExecutor.executeRaw(db: db, sql: sql)
    }
}

/// 共享的底层 SQLite C API 执行器，消除查询与事务间的重复代码。
private enum SQLiteExecutor {
    static func executeRaw(db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if code != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? errorMessage(db: db)
            if let errMsg { sqlite3_free(errMsg) }
            throw SQLiteDatabaseError.stepFailed(sql: sql, message: msg)
        }
    }

    static func execute(
        db: OpaquePointer,
        sql: String,
        arguments: [SQLiteValue]
    ) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteDatabaseError.prepareFailed(sql: sql, message: errorMessage(db: db))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(arguments, to: stmt, db: db, sql: sql)

        let stepCode = sqlite3_step(stmt)
        guard stepCode == SQLITE_DONE || stepCode == SQLITE_ROW else {
            throw SQLiteDatabaseError.stepFailed(sql: sql, message: errorMessage(db: db))
        }
        return Int(sqlite3_changes(db))
    }

    static func query(
        db: OpaquePointer,
        sql: String,
        arguments: [SQLiteValue]
    ) throws -> [SQLiteRow] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteDatabaseError.prepareFailed(sql: sql, message: errorMessage(db: db))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(arguments, to: stmt, db: db, sql: sql)

        let colCount = sqlite3_column_count(stmt)
        let colNames: [String] = (0..<colCount).map { idx in
            String(cString: sqlite3_column_name(stmt, idx))
        }

        var rows: [SQLiteRow] = []
        while true {
            let stepCode = sqlite3_step(stmt)
            if stepCode == SQLITE_ROW {
                var map: [String: SQLiteValue] = [:]
                map.reserveCapacity(Int(colCount))
                for idx in 0..<colCount {
                    map[colNames[Int(idx)]] = readColumn(stmt, index: idx)
                }
                rows.append(SQLiteRow(columns: map))
            } else if stepCode == SQLITE_DONE {
                break
            } else {
                throw SQLiteDatabaseError.stepFailed(sql: sql, message: errorMessage(db: db))
            }
        }
        return rows
    }

    private static func bind(
        _ arguments: [SQLiteValue],
        to stmt: OpaquePointer,
        db: OpaquePointer,
        sql: String
    ) throws {
        for (offset, value) in arguments.enumerated() {
            let idx = Int32(offset + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(stmt, idx)
            case .integer(let v):
                code = sqlite3_bind_int64(stmt, idx, v)
            case .real(let v):
                code = sqlite3_bind_double(stmt, idx, v)
            case .text(let v):
                code = sqlite3_bind_text(stmt, idx, v, -1, sqliteTransient)
            case .blob(let data):
                if data.isEmpty {
                    code = sqlite3_bind_blob(stmt, idx, nil, 0, sqliteTransient)
                } else {
                    code = data.withUnsafeBytes { ptr in
                        sqlite3_bind_blob(stmt, idx, ptr.baseAddress, Int32(data.count), sqliteTransient)
                    }
                }
            }
            if code != SQLITE_OK {
                throw SQLiteDatabaseError.prepareFailed(sql: sql, message: errorMessage(db: db))
            }
        }
    }

    private static func readColumn(_ stmt: OpaquePointer, index: Int32) -> SQLiteValue {
        switch sqlite3_column_type(stmt, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(stmt, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(stmt, index))
        case SQLITE_TEXT:
            if let cStr = sqlite3_column_text(stmt, index) {
                return .text(String(cString: cStr))
            }
            return .null
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(stmt, index))
            if count > 0, let bytes = sqlite3_column_blob(stmt, index) {
                return .blob(Data(bytes: bytes, count: count))
            }
            return .blob(Data())
        default:
            return .null
        }
    }

    static func errorMessage(db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }
}

/// 安全持有底层 `sqlite3*` 句柄，确保在 Actor `deinit` 时安全释放且符合 Swift 6 Sendable 约束。
private final class SQLiteHandleBox: @unchecked Sendable {
    var raw: OpaquePointer?

    init(_ raw: OpaquePointer?) {
        self.raw = raw
    }

    func close() {
        if let handle = raw {
            sqlite3_close_v2(handle)
            raw = nil
        }
    }

    deinit {
        close()
    }
}

/// 基于系统 `libsqlite3` 的 Actor 隔离零依赖数据库引擎。
///
/// 统一启用 `WAL`、`busy_timeout=5000ms` 和外键约束，兼顾多线程并发读性能与事务一致性。
public actor SQLiteDatabase {
    public let path: String
    private let box: SQLiteHandleBox

    private var db: OpaquePointer? { box.raw }

    /// 打开内存数据库（`:memory:`）或磁盘 SQLite 文件；若父目录不存在将自动创建。
    public init(path: String) throws {
        self.path = path
        if path != ":memory:" && !path.hasPrefix("file:") {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI
        let code = sqlite3_open_v2(path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "未知错误"
            if let handle { sqlite3_close_v2(handle) }
            throw SQLiteDatabaseError.openFailed(path: path, message: msg)
        }
        self.box = SQLiteHandleBox(handle)
        sqlite3_busy_timeout(handle, 5000)
        try SQLiteExecutor.executeRaw(db: handle, sql: "PRAGMA foreign_keys = ON;")
        if path != ":memory:" {
            try SQLiteExecutor.executeRaw(db: handle, sql: "PRAGMA journal_mode = WAL;")
            try SQLiteExecutor.executeRaw(db: handle, sql: "PRAGMA synchronous = NORMAL;")
        }
    }

    /// 主动关闭数据库连接。
    public func close() {
        box.close()
    }

    /// 执行无返回行的多语句 SQL 脚本文本（用于 DDL 建表或迁移）。
    public func executeBatch(_ sql: String) throws {
        guard let db else {
            throw SQLiteDatabaseError.invalidDatabase(message: "数据库连接已关闭")
        }
        try SQLiteExecutor.executeRaw(db: db, sql: sql)
    }

    /// 执行单条参数化写语句（INSERT / UPDATE / DELETE / PRAGMA）。
    @discardableResult
    public func execute(_ sql: String, arguments: [SQLiteValue] = []) throws -> Int {
        guard let db else {
            throw SQLiteDatabaseError.invalidDatabase(message: "数据库连接已关闭")
        }
        return try SQLiteExecutor.execute(db: db, sql: sql, arguments: arguments)
    }

    /// 执行参数化查询并返回行列表。
    public func query(_ sql: String, arguments: [SQLiteValue] = []) throws -> [SQLiteRow] {
        guard let db else {
            throw SQLiteDatabaseError.invalidDatabase(message: "数据库连接已关闭")
        }
        return try SQLiteExecutor.query(db: db, sql: sql, arguments: arguments)
    }

    /// 读取标量整型值（常用于 `COUNT(*)` 或 `PRAGMA user_version`）。
    public func scalarInt(_ sql: String, arguments: [SQLiteValue] = []) throws -> Int {
        let rows = try query(sql, arguments: arguments)
        guard let first = rows.first?.columns.values.first else { return 0 }
        switch first {
        case .integer(let v): return Int(v)
        case .real(let v): return Int(v)
        case .text(let s): return Int(s) ?? 0
        default: return 0
        }
    }

    /// 读取当前数据库中已保存的所有用户表名。
    public func tableNames() throws -> Set<String> {
        let rows = try query(
            "SELECT name FROM sqlite_master WHERE type IN ('table', 'view');"
        )
        return Set(rows.map { $0.string("name") })
    }

    /// 在隔离事务中同步执行一组 SQL 操作；任意失败时自动回滚。
    public func inTransaction<T>(
        _ block: (SQLiteTransaction) throws -> T
    ) throws -> T {
        guard let db else {
            throw SQLiteDatabaseError.invalidDatabase(message: "数据库连接已关闭")
        }
        try SQLiteExecutor.executeRaw(db: db, sql: "BEGIN IMMEDIATE TRANSACTION;")
        do {
            let tx = SQLiteTransaction(db: db)
            let result = try block(tx)
            try SQLiteExecutor.executeRaw(db: db, sql: "COMMIT TRANSACTION;")
            return result
        } catch {
            try? SQLiteExecutor.executeRaw(db: db, sql: "ROLLBACK TRANSACTION;")
            throw error
        }
    }

    /// 将当前数据库（含 WAL）安全备份到目标路径，用于完整备份导出。
    public func backup(to destinationPath: String) throws {
        guard let db else {
            throw SQLiteDatabaseError.invalidDatabase(message: "数据库连接已关闭")
        }
        let url = URL(fileURLWithPath: destinationPath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var destHandle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI
        guard sqlite3_open_v2(destinationPath, &destHandle, flags, nil) == SQLITE_OK, let destHandle else {
            let msg = destHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法创建目标备份数据库"
            if let destHandle { sqlite3_close_v2(destHandle) }
            throw SQLiteDatabaseError.invalidDatabase(message: msg)
        }
        defer { sqlite3_close_v2(destHandle) }

        guard let backup = sqlite3_backup_init(destHandle, "main", db, "main") else {
            throw SQLiteDatabaseError.stepFailed(sql: "BACKUP", message: SQLiteExecutor.errorMessage(db: db))
        }
        defer { sqlite3_backup_finish(backup) }
        let code = sqlite3_backup_step(backup, -1)
        if code != SQLITE_DONE {
            throw SQLiteDatabaseError.stepFailed(
                sql: "BACKUP",
                message: String(cString: sqlite3_errstr(code))
            )
        }
    }

    /// 使用外部 SQLite 文件覆盖当前数据库内容（用于恢复备份）。
    public func restore(from sourcePath: String) throws {
        guard let db else {
            throw SQLiteDatabaseError.invalidDatabase(message: "数据库连接已关闭")
        }
        guard FileManager.default.fileExists(atPath: sourcePath) else {
            throw SQLiteDatabaseError.invalidDatabase(message: "备份文件不存在：\(sourcePath)")
        }

        if path != ":memory:" {
            try? SQLiteExecutor.executeRaw(db: db, sql: "PRAGMA wal_checkpoint(TRUNCATE);")
            try? SQLiteExecutor.executeRaw(db: db, sql: "PRAGMA journal_mode = DELETE;")
        }
        defer {
            if path != ":memory:" {
                try? SQLiteExecutor.executeRaw(db: db, sql: "PRAGMA journal_mode = WAL;")
                try? SQLiteExecutor.executeRaw(db: db, sql: "PRAGMA synchronous = NORMAL;")
            }
        }

        var sourceHandle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI
        guard sqlite3_open_v2(sourcePath, &sourceHandle, flags, nil) == SQLITE_OK, let sourceHandle else {
            let msg = sourceHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法读取导入数据库"
            if let sourceHandle { sqlite3_close_v2(sourceHandle) }
            throw SQLiteDatabaseError.invalidDatabase(message: msg)
        }
        defer { sqlite3_close_v2(sourceHandle) }

        guard let backup = sqlite3_backup_init(db, "main", sourceHandle, "main") else {
            throw SQLiteDatabaseError.stepFailed(sql: "RESTORE", message: SQLiteExecutor.errorMessage(db: db))
        }
        defer { sqlite3_backup_finish(backup) }
        let code = sqlite3_backup_step(backup, -1)
        if code != SQLITE_DONE {
            throw SQLiteDatabaseError.stepFailed(
                sql: "RESTORE",
                message: String(cString: sqlite3_errstr(code))
            )
        }
    }
}
