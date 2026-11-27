package com.openfilmly.core.database

import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.PlaybackProgress
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.ZonedDateTime
import java.util.Locale

// ─────────────────────────────────────────────────────────────────────────────
// 媒体库时间戳格式（与 Flutter 版保持一致，对应 Swift `LibraryTimestamps.swift`）。
//
// 媒体库数据库（`media` / `episodes` / `config` 里的播放进度）与 Flutter 版共用，
// 其中的时间戳统一采用 Dart `DateTime.now().toIso8601String()` 的格式：
// **本地时间、不带时区**，`2026-07-19T15:20:49.626063`（微秒部分为 0 时只有三位小数）。
//
// 原生版早期写入的是 UTC 带 `Z` 的格式（`2026-11-25T00:06:23.094Z`）。两种格式混在同一列里，
// 按字符串排序时会差出一个时区偏移（东八区是 8 小时），所以写入端统一成 Flutter 的格式，读取端两种都认。
//
// 智能库（`intelligence.db`）是原生版独有的，仍然使用 `FilmlyDateCoding.nowString()` 的 UTC 格式。
// ─────────────────────────────────────────────────────────────────────────────

private val legacyNativeColumnPattern = Regex(
    """^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$"""
)
private val legacyNativeProgressPattern = Regex(
    """^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,3})?Z$"""
)
private val timestampJson = Json { ignoreUnknownKeys = true; isLenient = true }

/** 媒体库用的时间戳：等价于 Dart `DateTime.toIso8601String()`（本地时间、无时区）。 */
fun FilmlyDateCoding.libraryString(
    epochMs: Long = System.currentTimeMillis(),
    zone: ZoneId = ZoneId.systemDefault(),
): String = dartLocalString(epochMicroseconds = epochMs * 1_000L, zone = zone)

/** 媒体库用的时间戳（精确到微秒）。 */
fun FilmlyDateCoding.libraryString(
    instant: Instant,
    zone: ZoneId = ZoneId.systemDefault(),
): String {
    val micros = instant.epochSecond * 1_000_000L + ((instant.nano + 500L) / 1_000L)
    return dartLocalString(epochMicroseconds = micros, zone = zone)
}

/** 把自 Unix 纪元起的微秒数格式化成 Dart 本地时间字符串。 */
fun FilmlyDateCoding.dartLocalString(
    epochMicroseconds: Long,
    zone: ZoneId = ZoneId.systemDefault(),
): String {
    var seconds = epochMicroseconds / 1_000_000L
    var micros = epochMicroseconds % 1_000_000L
    if (micros < 0) {
        micros += 1_000_000L
        seconds -= 1L
    }
    val dateTime = ZonedDateTime.ofInstant(Instant.ofEpochSecond(seconds), zone)
    val millis = (micros / 1_000L).toInt()
    val sub = (micros % 1_000L).toInt()
    val base = String.format(
        Locale.ROOT,
        "%04d-%02d-%02dT%02d:%02d:%02d.%03d",
        dateTime.year,
        dateTime.monthValue,
        dateTime.dayOfMonth,
        dateTime.hour,
        dateTime.minute,
        dateTime.second,
        millis,
    )
    // Dart 在微秒部分为 0 时只输出毫秒。
    return if (sub != 0) base + String.format(Locale.ROOT, "%03d", sub) else base
}

/** 原生版早期写进 `media` / `episodes` 的格式：`yyyy-MM-ddTHH:mm:ss.SSSZ`（恰好三位小数、以 `Z` 结尾）。 */
fun FilmlyDateCoding.isLegacyNativeTimestamp(value: String): Boolean =
    legacyNativeColumnPattern.matches(value)

/** 如果 [value] 是原生版早期的 UTC `Z` 格式，转换成媒体库统一的本地时间格式；其它任何写法原样返回。 */
fun FilmlyDateCoding.normalizedLibraryTimestamp(
    value: String,
    zone: ZoneId = ZoneId.systemDefault(),
): String {
    if (!value.endsWith("Z") || !isLegacyNativeTimestamp(value)) return value
    return convertUtcTimestamp(value, zone) ?: value
}

/** 播放进度 JSON 里原生版早期写入的 `updatedAt`：`yyyy-MM-ddTHH:mm:ssZ`，小数部分可有可无（最多三位）。 */
fun FilmlyDateCoding.normalizedProgressTimestamp(
    value: String,
    zone: ZoneId = ZoneId.systemDefault(),
): String {
    if (!value.endsWith("Z") || !legacyNativeProgressPattern.matches(value)) return value
    return convertUtcTimestamp(value, zone) ?: value
}

/** 兼容解析媒体库里的两种时间戳（UTC `Z` / 偏移量 与 Flutter 本地无时区 ISO-8601）。 */
fun FilmlyDateCoding.parseLibraryInstant(
    value: String?,
    zone: ZoneId = ZoneId.systemDefault(),
): Instant? {
    if (value.isNullOrBlank()) return null
    val parsedIso = runCatching { Instant.parse(value) }.getOrNull()
    if (parsedIso != null) return parsedIso
    val millis = MediaLibraryBrowser.parseDateMillis(value, zone)
    return if (millis == 0L) null else Instant.ofEpochMilli(millis)
}

/** 这些字符串最多精确到毫秒：按毫秒取整后再格式化，避免浮点误差。 */
private fun convertUtcTimestamp(value: String, zone: ZoneId): String? {
    val millis = MediaLibraryBrowser.parseDateMillis(value, zone)
    // 解析失败返回 0；合法输入不会早于 1970 年，直接当作无法转换。
    if (millis <= 0L) return null
    // 形似但不是合法时间的值（13 月、99 点…）会被日历悄悄进位成另一个时间点：
    // 按 UTC 格式化回去对不上原文的，一律不转换。
    val roundTrip = FilmlyDateCoding.dartLocalString(epochMicroseconds = millis * 1_000L, zone = ZoneOffset.UTC)
    if (!roundTrip.startsWith(value.take(19))) return null
    return FilmlyDateCoding.dartLocalString(epochMicroseconds = millis * 1_000L, zone = zone)
}

/** 与 Flutter `PlaybackProgress.toJson()` 完全一致的 JSON（键的顺序也一致）；`mediaId` 由配置键承载。 */
fun PlaybackProgress.flutterCompatibleJson(zone: ZoneId = ZoneId.systemDefault()): String {
    val updated = FilmlyDateCoding.libraryString(epochMs = updatedAtEpochMs, zone = zone)
    return """{"positionMs":$positionMs,"durationMs":$durationMs,"updatedAt":"$updated","completed":$completed}"""
}

/**
 * 把原生版早期写入的 UTC `Z` 时间戳改写成与 Flutter 一致的本地时间格式。
 *
 * 幂等：只改写确实是原生旧格式的值，改写后的值不再匹配，重复运行不会再动任何行。
 * 时间点本身不变，只换表示法；Flutter 写入的值、无法识别的值一律不碰。
 */
object LibraryTimestampNormalizer {
    data class Report(
        /** `media.date_added` 被改写的行数。 */
        var mediaDateAdded: Int = 0,
        /** `media.last_updated` 被改写的行数。 */
        var mediaLastUpdated: Int = 0,
        /** `episodes.date_added` 被改写的行数。 */
        var episodeDateAdded: Int = 0,
        /** `config` 里播放进度被改写的条数。 */
        var playbackProgress: Int = 0,
    ) {
        val total: Int get() = mediaDateAdded + mediaLastUpdated + episodeDateAdded + playbackProgress
    }

    suspend fun normalize(
        appDatabase: AppDatabase,
        zone: ZoneId = ZoneId.systemDefault(),
    ): Report {
        appDatabase.ensureInitialized()
        val tables = appDatabase.tableNames()
        return appDatabase.driver.withTransaction { tx ->
            val report = Report()

            if ("media" in tables) {
                val rows = tx.query(
                    "SELECT id, date_added, last_updated FROM media WHERE date_added LIKE '%Z' OR last_updated LIKE '%Z';"
                )
                for (row in rows) {
                    val id = row.requiredString("id")
                    val added = row.requiredString("date_added")
                    val fixedAdded = FilmlyDateCoding.normalizedLibraryTimestamp(added, zone)
                    if (fixedAdded != added) {
                        tx.execute(
                            "UPDATE media SET date_added = ? WHERE id = ?;",
                            listOf(SqlValue.of(fixedAdded), SqlValue.of(id)),
                        )
                        report.mediaDateAdded += 1
                    }
                    val updated = row.requiredString("last_updated")
                    val fixedUpdated = FilmlyDateCoding.normalizedLibraryTimestamp(updated, zone)
                    if (fixedUpdated != updated) {
                        tx.execute(
                            "UPDATE media SET last_updated = ? WHERE id = ?;",
                            listOf(SqlValue.of(fixedUpdated), SqlValue.of(id)),
                        )
                        report.mediaLastUpdated += 1
                    }
                }
            }

            if ("episodes" in tables) {
                val rows = tx.query("SELECT id, date_added FROM episodes WHERE date_added LIKE '%Z';")
                for (row in rows) {
                    val added = row.requiredString("date_added")
                    val fixed = FilmlyDateCoding.normalizedLibraryTimestamp(added, zone)
                    if (fixed == added) continue
                    tx.execute(
                        "UPDATE episodes SET date_added = ? WHERE id = ?;",
                        listOf(SqlValue.of(fixed), SqlValue.of(row.requiredString("id"))),
                    )
                    report.episodeDateAdded += 1
                }
            }

            if ("config" in tables) {
                val prefix = PlaybackProgressRepository.KEY_PREFIX
                val rows = tx.query(
                    "SELECT key, value FROM config WHERE key LIKE ? AND value LIKE '%Z\"%';",
                    listOf(SqlValue.of("$prefix%")),
                )
                for (row in rows) {
                    val key = row.requiredString("key")
                    if (!key.startsWith(prefix)) continue
                    val fixed = normalizedProgressValue(
                        raw = row.requiredString("value"),
                        mediaIdFromKey = key.removePrefix(prefix),
                        zone = zone,
                    ) ?: continue
                    tx.execute(
                        "UPDATE config SET value = ? WHERE key = ?;",
                        listOf(SqlValue.of(fixed), SqlValue.of(key)),
                    )
                    report.playbackProgress += 1
                }
            }

            report
        }
    }

    /** 播放进度的值需要改写时返回新值，否则返回 `null`。 */
    internal fun normalizedProgressValue(
        raw: String,
        mediaIdFromKey: String,
        zone: ZoneId,
    ): String? {
        val obj = runCatching { timestampJson.parseToJsonElement(raw) as? JsonObject }.getOrNull() ?: return null
        val stamp = (obj["updatedAt"] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull ?: return null
        if (FilmlyDateCoding.normalizedProgressTimestamp(stamp, zone) == stamp) return null
        // 键与 JSON 里的 mediaId 对不上时，改写会丢掉 JSON 里的那个 id，宁可不动。
        val jsonMediaId = (obj["mediaId"] as? JsonPrimitive)?.contentOrNull
        if (jsonMediaId != null && jsonMediaId != mediaIdFromKey) return null
        val progress = PlaybackProgressRepository.decode(mediaIdFromKey, raw) ?: return null
        return progress.flutterCompatibleJson(zone)
    }
}
