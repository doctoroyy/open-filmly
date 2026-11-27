package com.openfilmly.core.media

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale

/** 媒体库浏览与搜索共用的排序方式（对应 Flutter `MediaSort`）。 */
enum class MediaSort(val rawValue: String, val label: String) {
    TITLE("title", "标题 A-Z"),
    RECENTLY_ADDED("recentlyAdded", "最近添加"),
    YEAR("year", "年份"),
    RATING("rating", "评分"),
}

/**
 * 媒体库内存查询引擎，逐条移植自 Flutter `MediaRepository` 的
 * `browse` / `countByType` / `countByShelf` / `getFavorites` / `_deduplicateShows`。
 *
 * 全部为纯函数：调用方先取一次全量 `List<Media>`（及每部剧的去重集数），
 * 之后的货架、计数、搜索、排序都在内存完成，口径与 Flutter 完全一致。
 */
object MediaLibraryBrowser {
    // ── 同剧去重 ──

    /**
     * 把经由不同来源适配器入库、指向同一 TMDB 剧集的多行合并为一张卡片
     *（例如挂载的 SMB 共享与本地扫描的同一个 NAS 目录）。
     * 数据库行全部保留（播放凭证 / 路径不同），卡片取「可播放去重集数」最多的那一行。
     */
    fun deduplicateShows(items: List<Media>, distinctEpisodeCounts: Map<String, Int>): List<Media> {
        val grouped = LinkedHashMap<Int, MutableList<Media>>()
        val selected = ArrayList<Media>(items.size)
        for (media in items) {
            val tmdbId = if (media.type == MediaType.TV) media.tmdbId else null
            if (tmdbId == null) {
                selected += media
                continue
            }
            grouped.getOrPut(tmdbId) { mutableListOf() } += media
        }
        for (group in grouped.values) {
            var best = group.first()
            var bestCount = distinctEpisodeCounts[best.id] ?: 0
            for (candidate in group.drop(1)) {
                val candidateCount = distinctEpisodeCounts[candidate.id] ?: 0
                if (isPreferredDuplicate(candidate, candidateCount, best, bestCount)) {
                    best = candidate
                    bestCount = candidateCount
                }
            }
            selected += best
        }
        return selected
    }

    private fun isPreferredDuplicate(
        candidate: Media,
        candidateEpisodeCount: Int,
        current: Media,
        currentEpisodeCount: Int,
    ): Boolean {
        if (candidateEpisodeCount != currentEpisodeCount) return candidateEpisodeCount > currentEpisodeCount
        val candidateQuality = metadataQuality(candidate)
        val currentQuality = metadataQuality(current)
        if (candidateQuality != currentQuality) return candidateQuality > currentQuality
        if (candidate.isFavorite != current.isFavorite) return candidate.isFavorite
        return candidate.id < current.id
    }

    private fun metadataQuality(media: Media): Int {
        var score = 0
        if (media.tmdbId != null) score += 100
        if (!media.posterPath.isNullOrEmpty()) score += 30
        if (!media.rating.isNullOrEmpty()) score += 10
        if (!media.detailsJson.isNullOrEmpty()) score += 5
        if (media.isFavorite) score += 2
        return score
    }

    // ── 浏览（筛选 + 搜索 + 排序 + 截断）──

    /**
     * @param items 基础集合（通常是 [deduplicateShows] 的结果）。
     * @param shelf 互斥货架筛选；设置后忽略 [type]（与 Flutter 一致）。
     * @param shelfOf 货架解析函数，默认走 [LibraryShelfClassifier.classify]；
     *   调用方可传入预先算好的查表闭包以避免重复分类。
     */
    fun browse(
        items: List<Media>,
        type: MediaType? = null,
        shelf: LibraryShelf? = null,
        searchTerm: String = "",
        sort: MediaSort = MediaSort.TITLE,
        limit: Int? = null,
        genreTerms: List<String> = emptyList(),
        shelfOf: (Media) -> LibraryShelf = LibraryShelfClassifier::classify,
    ): List<Media> {
        var current: List<Media> = items
        if (shelf != null) {
            current = current.filter { shelfOf(it) == shelf }
        } else if (type != null) {
            current = current.filter { it.type == type }
        }

        val normalized = searchTerm.trim().lowercase()
        if (normalized.isNotEmpty()) {
            val tokens = normalized.split(whitespace).filter { it.isNotEmpty() }
            current = current.filter { matchesSearch(it, tokens) }
        }

        val normalizedGenreTerms = genreTerms.map { it.trim().lowercase() }.filter { it.isNotEmpty() }
        if (normalizedGenreTerms.isNotEmpty()) {
            current = current.filter { matchesGenreTerms(it, normalizedGenreTerms) }
        }

        val sorted = sortMedia(current, sort)
        if (limit != null && sorted.size > limit) {
            return sorted.take(maxOf(0, limit))
        }
        return sorted
    }

    /** 「最近添加」：全库按入库时间倒序取前 [limit] 条。 */
    fun recentlyAdded(items: List<Media>, limit: Int = 12): List<Media> =
        browse(items, sort = MediaSort.RECENTLY_ADDED, limit = limit)

    /** 全部收藏条目（取自未去重的原始行），最近入库的在前。 */
    fun favorites(rawItems: List<Media>): List<Media> =
        rawItems.filter { it.isFavorite }
            .map { it to parseDateMillis(it.dateAdded) }
            .sortedByDescending { it.second }
            .map { it.first }

    // ── 计数 ──

    /** 按 [MediaType] 统计（数据库 type 列口径，非互斥货架）。 */
    fun countByType(items: List<Media>): Map<MediaType, Int> {
        val counts = LinkedHashMap<MediaType, Int>()
        for (type in MediaType.entries) counts[type] = 0
        for (media in items) counts[media.type] = (counts[media.type] ?: 0) + 1
        return counts
    }

    /** 按互斥 [LibraryShelf] 统计（与侧边栏 / 海报墙同口径：电影 / 电视剧必须已匹配 TMDB）。 */
    fun countByShelf(
        items: List<Media>,
        shelfOf: (Media) -> LibraryShelf = LibraryShelfClassifier::classify,
    ): Map<LibraryShelf, Int> {
        val counts = LinkedHashMap<LibraryShelf, Int>()
        for (shelf in LibraryShelf.entries) counts[shelf] = 0
        for (media in items) {
            val shelf = shelfOf(media)
            counts[shelf] = (counts[shelf] ?: 0) + 1
        }
        return counts
    }

    // ── 排序 ──

    private class Keyed(val media: Media, val title: String, val primary: Double)

    /** 先按 [sort] 的主键排，主键相同再按小写标题的 UTF-16 码元序（即 Dart `String.compareTo`）。 */
    fun sortMedia(items: List<Media>, sort: MediaSort): List<Media> {
        val keyed = items.map { media ->
            val primary = when (sort) {
                MediaSort.TITLE -> 0.0
                // 倒序：时间越新越靠前。
                MediaSort.RECENTLY_ADDED -> -parseDateMillis(media.dateAdded).toDouble()
                MediaSort.YEAR -> -(media.year.trim().toIntOrNull() ?: 0).toDouble()
                MediaSort.RATING -> {
                    val value = parseDartDouble(media.rating.orEmpty()) ?: -1.0
                    -(if (value.isNaN()) -1.0 else value)
                }
            }
            Keyed(media, media.title.lowercase(), primary)
        }
        return keyed.sortedWith { lhs, rhs ->
            val byPrimary = lhs.primary.compareTo(rhs.primary)
            if (byPrimary != 0) byPrimary else lhs.title.compareTo(rhs.title)
        }.map { it.media }
    }

    // ── 搜索匹配 ──

    /** Dart 的 `\s+` 匹配 Unicode 空白（含中文输入法的全角空格），而 JDK 的 `\s` 默认只认 ASCII 空白，这里显式展开。 */
    private val whitespace =
        Regex("[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]+")

    private fun matchesSearch(media: Media, tokens: List<String>): Boolean {
        val haystack = listOf(
            media.title,
            media.year,
            media.overview.orEmpty(),
            media.releaseDate.orEmpty(),
            media.genres.joinToString(" "),
            media.path,
            media.fullPath.orEmpty(),
        ).joinToString(" ").lowercase()
        return tokens.all { haystack.contains(it) }
    }

    private fun matchesGenreTerms(media: Media, terms: List<String>): Boolean {
        val haystack = listOf(
            media.title,
            media.overview.orEmpty(),
            media.genres.joinToString(" "),
            media.path,
            media.fullPath.orEmpty(),
        ).joinToString(" ").lowercase()
        return terms.any { haystack.contains(it) }
    }

    // ── 评分格式化 ──

    private val dartDouble = Regex("^[+-]?(?:(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?|NaN|Infinity)$")

    /** Dart `double.tryParse`：允许首尾空白，不接受 Java 特有的 `1.0f` / 十六进制浮点写法。 */
    private fun parseDartDouble(raw: String): Double? {
        val text = raw.trim()
        if (!dartDouble.matches(text)) return null
        return text.toDoubleOrNull()
    }

    /**
     * 统一 TMDB 评分的展示格式（对应 Flutter `formatRating`）：
     * 旧库里可能存着 `8.381`，界面统一显示一位小数 `8.4`，无需数据迁移。
     */
    fun formatRating(value: String?): String? {
        if (value == null) return null
        val raw = value.trim()
        if (raw.isEmpty()) return null
        val number = parseDartDouble(raw)
        if (number == null || number.isNaN() || number.isInfinite()) return raw
        return String.format(Locale.ROOT, "%.1f", number)
    }

    // ── 日期解析 ──

    /** Dart `DateTime.parse` 接受的格式（ISO-8601 及其宽松变体）。 */
    private val dartDate = Regex(
        "^([+-]?[0-9]{4,6})-?([0-9]{2})-?([0-9]{2})" +
            "(?:[ T]([0-9]{2})(?::?([0-9]{2})(?::?([0-9]{2})(?:[.,]([0-9]+))?)?)?" +
            "( ?[zZ]| ?([-+])([0-9]{2})(?::?([0-9]{2}))?)?)?$"
    )

    /**
     * 等价于 Dart `DateTime.tryParse(value)?.millisecondsSinceEpoch ?? 0`：
     * 带 `Z` / 偏移量的按对应时区解析，不带时区的按本地时区解析，解析失败返回 0。
     */
    fun parseDateMillis(value: String, zone: ZoneId = ZoneId.systemDefault()): Long {
        if (value.isEmpty()) return 0L
        val match = dartDate.matchEntire(value) ?: return 0L
        fun group(index: Int): String? = match.groups[index]?.value?.takeIf { it.isNotEmpty() }
        fun intGroup(index: Int): Long = group(index)?.toLongOrNull() ?: 0L

        return runCatching {
            // 与 Dart 一样对越界的月 / 日 / 时分秒做进位归一化。
            val local = LocalDateTime.of(intGroup(1).toInt(), 1, 1, 0, 0, 0)
                .plusMonths(intGroup(2) - 1)
                .plusDays(intGroup(3) - 1)
                .plusHours(intGroup(4))
                .plusMinutes(intGroup(5))
                .plusSeconds(intGroup(6))
            val fractionMillis = group(7)?.let { (it + "000").take(3).toLongOrNull() } ?: 0L
            val hasZone = group(8) != null
            if (!hasZone) {
                local.atZone(zone).toInstant().toEpochMilli() + fractionMillis
            } else {
                var millis = local.toEpochSecond(ZoneOffset.UTC) * 1000 + fractionMillis
                val sign = group(9)
                if (sign != null) {
                    val offsetMillis = (intGroup(10) * 60 + intGroup(11)) * 60_000
                    millis += if (sign == "-") offsetMillis else -offsetMillis
                }
                millis
            }
        }.getOrDefault(0L)
    }
}

// ── 剧集统计查询 ──

/** 首页 / 海报墙需要的剧集聚合查询。 */
class LibraryEpisodeStats(private val appDatabase: AppDatabase) {
    /**
     * 每部剧「去重后的集数」（同一季同一集的多个文件只算一集）。
     *
     * 同时对应 Flutter 的 `EpisodeRepository.countByShow`（海报角标「共 N 集」）
     * 与 `MediaRepository._distinctEpisodeCount`（同剧去重时的择优依据）。
     */
    suspend fun distinctEpisodeCounts(): Map<String, Int> {
        appDatabase.ensureInitialized()
        val rows = appDatabase.driver.query(
            """
            SELECT show_id, COUNT(*) AS episode_count FROM (
                SELECT DISTINCT show_id, season_number, episode_number FROM episodes
            ) GROUP BY show_id;
            """.trimIndent()
        )
        val counts = HashMap<String, Int>(rows.size * 2)
        for (row in rows) {
            val showId = row.string("show_id") ?: continue
            counts[showId] = row.requiredInt("episode_count")
        }
        return counts
    }
}
