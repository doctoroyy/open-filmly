package com.openfilmly.core.media

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.models.Media
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale

/**
 * 元数据补全时如何对待「之前匹配失败过」的条目（对应 Swift `MetadataMatchRetryPolicy`）。
 */
enum class MetadataMatchRetryPolicy {
    /** 自动刷新（启动扫描、首页刷新）：还在退避期内的条目跳过。 */
    RESPECT_BACKOFF,

    /** 用户显式要求重新匹配：无视失败记忆，全部重试（结果仍会写回记忆）。 */
    FORCE,
}

/** 一个条目的 TMDB 匹配失败记录。 */
data class MetadataMatchAttempt(
    val mediaId: String,
    /** 失败时条目与 TMDB 配置的指纹；指纹变了说明这条记录已经过期。 */
    val fingerprint: String,
    /** 连续失败次数（指纹不变的前提下）。 */
    val attempts: Int,
    /** 上次尝试的毫秒时间戳。 */
    val lastAttemptAtMs: Long,
)

/**
 * TMDB「搜不到」的记忆：记下哪些条目匹配失败过，自动刷新时按退避间隔重试，
 * 而不是每次启动都把全部缺海报的条目再请求一遍（对应 Swift `MetadataMatchMemory`）。
 *
 * - 只记录「确实搜不到」；网络错误、限流、Key 无效都不算失败。
 * - 条目的标题 / 年份 / 类型 / 路径，或 TMDB Key / 接口地址 / 图片地址变化后，旧记录自动失效。
 * - 数据放在媒体库数据库里一张独立的表（惰性创建），不改动 Flutter 版已有的表结构；
 *   Flutter 版读到这张表会直接忽略。
 */
class MetadataMatchMemory(
    private val appDatabase: AppDatabase,
    private val clockMs: () -> Long = { System.currentTimeMillis() },
) {
    companion object {
        const val TABLE_NAME = "tmdb_match_attempts"
        private const val DAY_MS = 86_400_000L

        /** 第 1、2、3 次失败后的重试间隔；之后一律按最后一档（30 天）。 */
        val retryIntervalsMs: List<Long> = listOf(1L, 3L, 7L, 30L).map { it * DAY_MS }

        /** 连续失败 [attempts] 次之后，要隔多久才再试（毫秒）。 */
        fun retryIntervalMs(afterAttempts: Int): Long {
            val index = afterAttempts.coerceIn(1, retryIntervalsMs.size) - 1
            return retryIntervalsMs[index]
        }

        /** 条目与 TMDB 配置的指纹。API Key 只参与哈希，不会以明文落库。 */
        fun fingerprint(
            media: Media,
            apiKey: String,
            apiBaseUrl: String,
            imageBaseUrl: String,
        ): String {
            val fields = listOf(
                media.title,
                media.year,
                media.type.rawValue,
                media.path,
                media.fullPath.orEmpty(),
                apiKey.trim(),
                apiBaseUrl,
                imageBaseUrl,
            )
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(fields.joinToString("\u001F").toByteArray(StandardCharsets.UTF_8))
            return digest.take(16).joinToString("") { byte ->
                String.format(Locale.ROOT, "%02x", byte.toInt() and 0xFF)
            }
        }
    }

    /** 现在是否应该（再）尝试匹配。没有记录、记录已过期、或退避间隔已过都算「该试了」。 */
    fun isDue(attempt: MetadataMatchAttempt?, fingerprint: String): Boolean {
        if (attempt == null || attempt.fingerprint != fingerprint) return true
        val elapsed = clockMs() - attempt.lastAttemptAtMs
        // 系统时间被往回调过：记录在「未来」，不能让条目被无限期跳过。
        if (elapsed < 0L) return true
        return elapsed >= retryIntervalMs(attempt.attempts)
    }

    // ── 读写 ──

    suspend fun loadAll(): Map<String, MetadataMatchAttempt> {
        ensureTable()
        val rows = appDatabase.driver.query("SELECT * FROM $TABLE_NAME;")
        val result = LinkedHashMap<String, MetadataMatchAttempt>(rows.size * 2)
        for (row in rows) {
            val attempt = mapRow(row)
            result[attempt.mediaId] = attempt
        }
        return result
    }

    suspend fun attempt(mediaId: String): MetadataMatchAttempt? {
        ensureTable()
        val rows = appDatabase.driver.query(
            "SELECT * FROM $TABLE_NAME WHERE media_id = ? LIMIT 1;",
            listOf(SqlValue.of(mediaId)),
        )
        return rows.firstOrNull()?.let(::mapRow)
    }

    /** 记一次「搜不到」。指纹与上次相同则失败次数加一，否则从 1 重新计。 */
    suspend fun recordFailure(mediaId: String, fingerprint: String): MetadataMatchAttempt {
        ensureTable()
        val nowMs = clockMs()
        val attempts = appDatabase.driver.withTransaction { tx ->
            val existing = tx.query(
                "SELECT fingerprint, attempts FROM $TABLE_NAME WHERE media_id = ? LIMIT 1;",
                listOf(SqlValue.of(mediaId)),
            ).firstOrNull()
            val nextAttempts = if (existing != null && existing.string("fingerprint") == fingerprint) {
                maxOf(0, existing.requiredInt("attempts", 0)) + 1
            } else {
                1
            }
            tx.execute(
                """
                INSERT INTO $TABLE_NAME (media_id, fingerprint, attempts, last_attempt_ms) VALUES (?, ?, ?, ?)
                ON CONFLICT(media_id) DO UPDATE SET
                    fingerprint = excluded.fingerprint,
                    attempts = excluded.attempts,
                    last_attempt_ms = excluded.last_attempt_ms;
                """.trimIndent(),
                listOf(
                    SqlValue.of(mediaId),
                    SqlValue.of(fingerprint),
                    SqlValue.of(nextAttempts),
                    SqlValue.of(nowMs),
                ),
            )
            nextAttempts
        }
        return MetadataMatchAttempt(
            mediaId = mediaId,
            fingerprint = fingerprint,
            attempts = attempts,
            lastAttemptAtMs = nowMs,
        )
    }

    /** 匹配成功（或条目不再需要匹配）后清掉记录。 */
    suspend fun clear(mediaId: String) {
        ensureTable()
        appDatabase.driver.execute(
            "DELETE FROM $TABLE_NAME WHERE media_id = ?;",
            listOf(SqlValue.of(mediaId)),
        )
    }

    suspend fun clearAll() {
        ensureTable()
        appDatabase.driver.execute("DELETE FROM $TABLE_NAME;")
    }

    /** 删掉媒体库里已经不存在的条目留下的记录，返回删除的行数。 */
    suspend fun pruneOrphans(): Int {
        ensureTable()
        return appDatabase.driver.withTransaction { tx ->
            val count = tx.query(
                "SELECT COUNT(*) AS cnt FROM $TABLE_NAME WHERE media_id NOT IN (SELECT id FROM media);"
            ).firstOrNull()?.requiredInt("cnt", 0) ?: 0
            if (count > 0) {
                tx.execute("DELETE FROM $TABLE_NAME WHERE media_id NOT IN (SELECT id FROM media);")
            }
            count
        }
    }

    suspend fun count(): Int {
        ensureTable()
        return appDatabase.driver.query("SELECT COUNT(*) AS cnt FROM $TABLE_NAME;")
            .firstOrNull()?.requiredInt("cnt", 0) ?: 0
    }

    // ── 内部 ──

    /** 每次使用前都确认表存在：恢复备份 / 旧库迁移会把整个数据库换掉，表可能随之消失。 */
    private suspend fun ensureTable() {
        appDatabase.ensureInitialized()
        appDatabase.driver.execute(
            """
            CREATE TABLE IF NOT EXISTS $TABLE_NAME (
                media_id TEXT PRIMARY KEY NOT NULL,
                fingerprint TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 1,
                last_attempt_ms INTEGER NOT NULL
            );
            """.trimIndent()
        )
    }

    private fun mapRow(row: com.openfilmly.core.database.SqlRow): MetadataMatchAttempt =
        MetadataMatchAttempt(
            mediaId = row.requiredString("media_id"),
            fingerprint = row.requiredString("fingerprint"),
            attempts = row.requiredInt("attempts", 1),
            lastAttemptAtMs = row.requiredLong("last_attempt_ms", 0L),
        )
}

/**
 * 媒体库写操作的互斥锁：后台元数据补全与库内整理（会删除 / 合并 / 改写记录）可能同时进行，
 * 用它保证两边的「读出一行 → 改 → 写回」不会交错。不可重入。
 */
class LibraryMutationLock {
    private val mutex = Mutex()

    suspend fun <T> withLock(block: suspend () -> T): T = mutex.withLock { block() }
}
