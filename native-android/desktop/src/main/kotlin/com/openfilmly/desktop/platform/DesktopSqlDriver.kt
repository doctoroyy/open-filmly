package com.openfilmly.desktop.platform

import com.openfilmly.core.database.SqlDriver
import com.openfilmly.core.database.SqlRow
import com.openfilmly.core.database.SqlTransaction
import com.openfilmly.core.database.SqlValue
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
 * 桌面端生产级 SQLite 驱动（基于 Xerial `sqlite-jdbc`，开启 WAL、外键约束与忙等待超时）。
 */
class DesktopSqlDriver(
    override val path: String
) : SqlDriver {
    private val dbMutex = Mutex()
    private var connection: Connection? = null

    companion object {
        /** 按操作系统习惯返回 Open Filmly 桌面端持久化目录。 */
        fun defaultAppDataDirectory(
            osName: String = System.getProperty("os.name").orEmpty(),
            env: Map<String, String> = System.getenv(),
            userHome: String = System.getProperty("user.home").orEmpty()
        ): File {
            val lower = osName.lowercase()
            return when {
                lower.contains("win") -> {
                    val localAppData = env["LOCALAPPDATA"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: File(userHome, "AppData/Local").absolutePath
                    File(localAppData, "OpenFilmly")
                }
                lower.contains("mac") -> File(userHome, "Library/Application Support/OpenFilmlyDesktop")
                else -> {
                    val xdgData = env["XDG_DATA_HOME"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: File(userHome, ".local/share").absolutePath
                    File(xdgData, "OpenFilmly")
                }
            }
        }

        fun defaultDatabaseFile(name: String = "open_filmly.db"): File {
            val dir = defaultAppDataDirectory().apply { mkdirs() }
            return File(dir, name)
        }
    }

    private fun requireConnection(): Connection =
        connection ?: error("DesktopSqlDriver 尚未调用 open()")

    private fun openRawConnection(): Connection {
        if (path != ":memory:") {
            File(path).parentFile?.mkdirs()
        }
        val conn = DriverManager.getConnection("jdbc:sqlite:$path")
        conn.createStatement().use { stmt ->
            if (path != ":memory:") {
                stmt.execute("PRAGMA journal_mode=WAL;")
            }
            stmt.execute("PRAGMA synchronous=NORMAL;")
            stmt.execute("PRAGMA foreign_keys=ON;")
            stmt.execute("PRAGMA busy_timeout=5000;")
        }
        return conn
    }

    override suspend fun open() = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            if (connection?.isClosed == false) return@withLock
            connection = openRawConnection()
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
            require(path != ":memory:") { "内存数据库不支持导出快照，请使用文件型路径" }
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
            File("$sourcePath-wal").takeIf { it.isFile }?.copyTo(File("$path-wal"), overwrite = true)
            File("$path-journal").delete()
            File("$sourcePath-journal").takeIf { it.isFile }?.copyTo(File("$path-journal"), overwrite = true)
            connection = openRawConnection()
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
