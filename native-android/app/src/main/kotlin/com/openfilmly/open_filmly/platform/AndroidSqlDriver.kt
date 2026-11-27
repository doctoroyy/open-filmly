package com.openfilmly.open_filmly.platform

import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteStatement
import com.openfilmly.core.database.SqlDriver
import com.openfilmly.core.database.SqlRow
import com.openfilmly.core.database.SqlTransaction
import com.openfilmly.core.database.SqlValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Android 原生 `android.database.sqlite.SQLiteDatabase` 驱动实现。
 * 线程安全（Coroutine Mutex 串行化访问），支持 WAL、事务、与数据库导入/导出备份。
 */
class AndroidSqlDriver(
    private val context: Context,
    override val path: String
) : SqlDriver {
    private val dbMutex = Mutex()
    private var database: SQLiteDatabase? = null

    private fun requireDb(): SQLiteDatabase =
        database ?: error("AndroidSqlDriver 尚未调用 open()")

    override suspend fun open() = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            if (database?.isOpen == true) return@withLock
            if (path == ":memory:") {
                database = SQLiteDatabase.create(null)
            } else {
                val file = File(path)
                file.parentFile?.mkdirs()
                database = SQLiteDatabase.openOrCreateDatabase(file, null)
                runCatching { database?.enableWriteAheadLogging() }
            }
        }
    }

    override suspend fun close() = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            runCatching { database?.close() }
            database = null
        }
    }

    override suspend fun execute(sql: String, arguments: List<SqlValue>) = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            executeInternal(requireDb(), sql, arguments)
        }
    }

    override suspend fun query(sql: String, arguments: List<SqlValue>): List<SqlRow> = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            queryInternal(requireDb(), sql, arguments)
        }
    }

    override suspend fun <T> withTransaction(block: suspend (SqlTransaction) -> T): T {
        return dbMutex.withLock {
            val db = requireDb()
            db.beginTransaction()
            val tx = object : SqlTransaction {
                override suspend fun execute(sql: String, arguments: List<SqlValue>) {
                    executeInternal(db, sql, arguments)
                }

                override suspend fun query(sql: String, arguments: List<SqlValue>): List<SqlRow> {
                    return queryInternal(db, sql, arguments)
                }
            }
            try {
                val result = block(tx)
                db.setTransactionSuccessful()
                result
            } finally {
                db.endTransaction()
            }
        }
    }

    override suspend fun backupTo(destinationPath: String) = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            val db = requireDb()
            val dest = File(destinationPath)
            dest.parentFile?.mkdirs()
            if (dest.exists()) dest.delete()

            // 优先使用 SQLite VACUUM INTO（API 30+ 原生支持一致性热备），老系统回退为 checkpoint + 拷贝
            val vacuumOk = runCatching {
                executeInternal(db, "VACUUM INTO ?", listOf(SqlValue.of(dest.absolutePath)))
                true
            }.getOrDefault(false)

            if (!vacuumOk) {
                runCatching { db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE);", null).close() }
                File(path).copyTo(dest, overwrite = true)
            }
        }
    }

    override suspend fun restoreFrom(sourcePath: String) = withContext(Dispatchers.IO) {
        dbMutex.withLock {
            val src = File(sourcePath)
            require(src.exists()) { "备份文件不存在: $sourcePath" }
            runCatching { database?.close() }
            database = null

            val target = File(path)
            target.parentFile?.mkdirs()
            File("$path-wal").delete()
            File("$path-shm").delete()
            src.copyTo(target, overwrite = true)
            // WAL 模式的备份：尚未回写主文件的内容在 `-wal` 边车里，一并带上，重新打开时由 SQLite 自动恢复。
            File("$sourcePath-wal").takeIf { it.isFile }?.copyTo(File("$path-wal"), overwrite = true)
            File("$path-journal").delete()
            File("$sourcePath-journal").takeIf { it.isFile }?.copyTo(File("$path-journal"), overwrite = true)

            database = SQLiteDatabase.openOrCreateDatabase(target, null)
            runCatching { database?.enableWriteAheadLogging() }
            Unit
        }
    }

    private fun executeInternal(db: SQLiteDatabase, sql: String, arguments: List<SqlValue>) {
        if (arguments.isEmpty()) {
            db.execSQL(sql)
            return
        }
        val stmt: SQLiteStatement = db.compileStatement(sql)
        try {
            arguments.forEachIndexed { idx, arg ->
                val bindIdx = idx + 1
                when (arg) {
                    is SqlValue.Text -> stmt.bindString(bindIdx, arg.value)
                    is SqlValue.Integer -> stmt.bindLong(bindIdx, arg.value)
                    is SqlValue.Real -> stmt.bindDouble(bindIdx, arg.value)
                    is SqlValue.Blob -> stmt.bindBlob(bindIdx, arg.value)
                    SqlValue.Null -> stmt.bindNull(bindIdx)
                }
            }
            stmt.execute()
        } finally {
            stmt.close()
        }
    }

    private fun queryInternal(db: SQLiteDatabase, sql: String, arguments: List<SqlValue>): List<SqlRow> {
        val strArgs: Array<String>? = if (arguments.isEmpty()) {
            null
        } else {
            arguments.map { arg -> arg.asStringOrNull ?: "" }.toTypedArray()
        }

        val cursor: Cursor = db.rawQuery(sql, strArgs)
        cursor.use { c ->
            val colCount = c.columnCount
            val colNames = Array(colCount) { idx -> c.getColumnName(idx) }
            val rows = mutableListOf<SqlRow>()
            while (c.moveToNext()) {
                val map = linkedMapOf<String, SqlValue>()
                for (i in 0 until colCount) {
                    val value = when (c.getType(i)) {
                        Cursor.FIELD_TYPE_NULL -> SqlValue.Null
                        Cursor.FIELD_TYPE_INTEGER -> SqlValue.Integer(c.getLong(i))
                        Cursor.FIELD_TYPE_FLOAT -> SqlValue.Real(c.getDouble(i))
                        Cursor.FIELD_TYPE_BLOB -> SqlValue.Blob(c.getBlob(i))
                        else -> SqlValue.Text(c.getString(i))
                    }
                    map[colNames[i]] = value
                }
                rows += SqlRow(map)
            }
            return rows
        }
    }
}
