package com.openfilmly.core.database

/**
 * 跨平台 SQLite 参数与字段值的类型安全封装。
 */
sealed interface SqlValue {
    data class Text(val value: String) : SqlValue
    data class Integer(val value: Long) : SqlValue
    data class Real(val value: Double) : SqlValue
    data class Blob(val value: ByteArray) : SqlValue {
        override fun equals(other: Any?): Boolean =
            this === other || (other is Blob && value.contentEquals(other.value))

        override fun hashCode(): Int = value.contentHashCode()
    }

    data object Null : SqlValue

    val asStringOrNull: String?
        get() = when (this) {
            is Text -> value
            is Integer -> value.toString()
            is Real -> value.toString()
            is Blob -> value.decodeToString()
            Null -> null
        }

    val asLongOrNull: Long?
        get() = when (this) {
            is Integer -> value
            is Real -> value.toLong()
            is Text -> value.toLongOrNull()
            is Blob, Null -> null
        }

    val asIntOrNull: Int?
        get() = asLongOrNull?.toInt()

    val asDoubleOrNull: Double?
        get() = when (this) {
            is Real -> value
            is Integer -> value.toDouble()
            is Text -> value.toDoubleOrNull()
            is Blob, Null -> null
        }

    val asBoolean: Boolean
        get() = when (this) {
            is Integer -> value != 0L
            is Text -> value.equals("true", ignoreCase = true) || value == "1"
            is Real -> value != 0.0
            is Blob, Null -> false
        }

    val asBytesOrNull: ByteArray?
        get() = when (this) {
            is Blob -> value
            is Text -> value.encodeToByteArray()
            else -> null
        }

    companion object {
        fun of(value: String?): SqlValue = if (value == null) Null else Text(value)
        fun of(value: Int?): SqlValue = if (value == null) Null else Integer(value.toLong())
        fun of(value: Long?): SqlValue = if (value == null) Null else Integer(value)
        fun of(value: Double?): SqlValue = if (value == null) Null else Real(value)
        fun of(value: Boolean): SqlValue = Integer(if (value) 1L else 0L)
        fun of(value: ByteArray?): SqlValue = if (value == null) Null else Blob(value)
    }
}

/**
 * 查询结果单行封装，提供大小写兼容的列名访问器。
 */
data class SqlRow(val columns: Map<String, SqlValue>) {
    operator fun get(name: String): SqlValue =
        columns[name] ?: columns[name.lowercase()] ?: SqlValue.Null

    fun string(name: String): String? = get(name).asStringOrNull
    fun requiredString(name: String, default: String = ""): String = string(name) ?: default
    fun int(name: String): Int? = get(name).asIntOrNull
    fun requiredInt(name: String, default: Int = 0): Int = int(name) ?: default
    fun long(name: String): Long? = get(name).asLongOrNull
    fun requiredLong(name: String, default: Long = 0L): Long = long(name) ?: default
    fun double(name: String): Double? = get(name).asDoubleOrNull
    fun requiredDouble(name: String, default: Double = 0.0): Double = double(name) ?: default
    fun bool(name: String): Boolean = get(name).asBoolean
    fun bytes(name: String): ByteArray? = get(name).asBytesOrNull
}

/**
 * 事务内的 SQL 执行接口。
 */
interface SqlTransaction {
    suspend fun execute(sql: String, arguments: List<SqlValue> = emptyList())
    suspend fun query(sql: String, arguments: List<SqlValue> = emptyList()): List<SqlRow>
}

/**
 * 抽象 SQLite 驱动接口：
 * - `:core` 单元测试使用基于 sqlite-jdbc 的 `JdbcSqlDriver`
 * - Android 端使用基于 `android.database.sqlite.SQLiteDatabase` 的 `AndroidSqlDriver`
 */
interface SqlDriver {
    val path: String
    suspend fun open()
    suspend fun close()
    suspend fun execute(sql: String, arguments: List<SqlValue> = emptyList())
    suspend fun query(sql: String, arguments: List<SqlValue> = emptyList()): List<SqlRow>
    suspend fun <T> withTransaction(block: suspend (SqlTransaction) -> T): T
    suspend fun backupTo(destinationPath: String)
    suspend fun restoreFrom(sourcePath: String)
}
