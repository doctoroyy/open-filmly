package com.openfilmly.core.database

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.sql.Connection
import java.sql.DriverManager
import java.sql.PreparedStatement
import java.sql.Types

/**
 * 基于 xerial sqlite-jdbc 的纯 JVM SQLite 驱动，专用于 `:core` 单元测试与离线验证。
 */
class JdbcSqlDriver(
    override val path: String
) : SqlDriver {
    private val dbMutex = Mutex()
    private var connection: Connection? = null

    private fun requireConnection(): Connection =
        connection ?: error("JdbcSqlDriver 尚未调用 open()")

    override suspend fun open() = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            if (connection?.isClosed == false) return@withLock
            if (path != ":memory:") {
                File(path).parentFile?.mkdirs()
            }
            connection = DriverManager.getConnection("jdbc:sqlite:$path")
        }
    }

    override suspend fun close() = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            runCatching { connection?.close() }
            connection = null
        }
    }

    override suspend fun execute(sql: String, arguments: List<SqlValue>) = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            executeInternal(requireConnection(), sql, arguments)
        }
    }

    override suspend fun query(sql: String, arguments: List<SqlValue>): List<SqlRow> = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            queryInternal(requireConnection(), sql, arguments)
        }
    }

    override suspend fun <T> withTransaction(block: suspend (SqlTransaction) -> T): T {
        return dbMutex.withLock {
            val conn = requireConnection()
            val prevAutoCommit = conn.autoCommit
            conn.autoCommit = false
            val tx = object : SqlTransaction {
                override suspend fun execute(sql: String, arguments: List<SqlValue>) {
                    executeInternal(conn, sql, arguments)
                }

                override suspend fun query(sql: String, arguments: List<SqlValue>): List<SqlRow> {
                    return queryInternal(conn, sql, arguments)
                }
            }
            try {
                val result = block(tx)
                conn.commit()
                result
            } catch (t: Throwable) {
                runCatching { conn.rollback() }
                throw t
            } finally {
                conn.autoCommit = prevAutoCommit
            }
        }
    }

    override suspend fun backupTo(destinationPath: String) = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            require(path != ":memory:") { "内存数据库不支持文件导出，请使用文件型路径" }
            val dest = File(destinationPath)
            dest.parentFile?.mkdirs()
            if (dest.exists()) dest.delete()
            executeInternal(requireConnection(), "VACUUM INTO ?", listOf(SqlValue.of(dest.absolutePath)))
        }
    }

    override suspend fun restoreFrom(sourcePath: String) = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            val src = File(sourcePath)
            require(src.exists()) { "备份文件不存在: $sourcePath" }
            runCatching { connection?.close() }
            connection = null
            val target = File(path)
            target.parentFile?.mkdirs()
            File("$path-wal").delete()
            File("$path-shm").delete()
            src.copyTo(target, overwrite = true)
            // WAL 模式的备份：尚未回写主文件的内容在 `-wal` 边车里，一并带上，重新打开时由 SQLite 自动恢复。
            File("$sourcePath-wal").takeIf { it.isFile }?.copyTo(File("$path-wal"), overwrite = true)
            File("$path-journal").delete()
            File("$sourcePath-journal").takeIf { it.isFile }?.copyTo(File("$path-journal"), overwrite = true)
            connection = DriverManager.getConnection("jdbc:sqlite:$path")
        }
    }

    private fun executeInternal(conn: Connection, sql: String, arguments: List<SqlValue>) {
        if (arguments.isEmpty()) {
            conn.createStatement().use { stmt -> stmt.execute(sql) }
            return
        }
        conn.prepareStatement(sql).use { stmt ->
            bindArgs(stmt, arguments)
            stmt.execute()
        }
    }

    private fun queryInternal(conn: Connection, sql: String, arguments: List<SqlValue>): List<SqlRow> {
        conn.prepareStatement(sql).use { stmt ->
            bindArgs(stmt, arguments)
            stmt.executeQuery().use { rs ->
                val meta = rs.metaData
                val colCount = meta.columnCount
                val rows = mutableListOf<SqlRow>()
                while (rs.next()) {
                    val map = linkedMapOf<String, SqlValue>()
                    for (i in 1..colCount) {
                        val name = meta.getColumnLabel(i)
                        val raw = rs.getObject(i)
                        map[name] = when (raw) {
                            null -> SqlValue.Null
                            is Int -> SqlValue.Integer(raw.toLong())
                            is Long -> SqlValue.Integer(raw)
                            is Float -> SqlValue.Real(raw.toDouble())
                            is Double -> SqlValue.Real(raw)
                            is ByteArray -> SqlValue.Blob(raw)
                            else -> SqlValue.Text(raw.toString())
                        }
                    }
                    rows += SqlRow(map)
                }
                return rows
            }
        }
    }

    private fun bindArgs(stmt: PreparedStatement, arguments: List<SqlValue>) {
        arguments.forEachIndexed { index, arg ->
            val pos = index + 1
            when (arg) {
                is SqlValue.Text -> stmt.setString(pos, arg.value)
                is SqlValue.Integer -> stmt.setLong(pos, arg.value)
                is SqlValue.Real -> stmt.setDouble(pos, arg.value)
                is SqlValue.Blob -> stmt.setBytes(pos, arg.value)
                SqlValue.Null -> stmt.setNull(pos, Types.NULL)
            }
        }
    }
}
