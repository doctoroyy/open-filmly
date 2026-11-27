package com.openfilmly.core.models

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import java.time.Instant
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 媒体条目类型，与既有 SQLite 数据库中的 `type` 字段完全兼容。 */
@Serializable
enum class MediaType(val rawValue: String) {
    MOVIE("movie"),
    TV("tv"),
    UNKNOWN("unknown");

    companion object {
        fun fromRaw(raw: String?): MediaType = when (raw?.trim()?.lowercase()) {
            "movie" -> MOVIE
            "tv" -> TV
            else -> UNKNOWN
        }
    }
}

/** 媒体库核心实体（电影 / 剧集）。 */
@Serializable
data class Media(
    val id: String,
    val title: String,
    val year: String = "",
    val type: MediaType = MediaType.UNKNOWN,
    val path: String,
    val fullPath: String? = null,
    val posterPath: String? = null,
    val rating: String? = null,
    val detailsJson: String? = null,
    val overview: String? = null,
    val backdropPath: String? = null,
    val releaseDate: String? = null,
    val genres: List<String> = emptyList(),
    val tmdbId: Int? = null,
    val fileHash: String? = null,
    val dateAdded: String = "",
    val lastUpdated: String = "",
    val isFavorite: Boolean = false,
) {
    companion object {
        private val lenientJson = Json { ignoreUnknownKeys = true; isLenient = true }

        /** 从数据库存储行构造 [Media]，兼容解析 `details` JSON 中的驼峰和下划线字段。 */
        fun fromStored(
            id: String,
            title: String,
            year: String = "",
            type: String,
            path: String,
            fullPath: String? = null,
            posterPath: String? = null,
            rating: String? = null,
            details: String? = null,
            fileHash: String? = null,
            dateAdded: String = "",
            lastUpdated: String = "",
            isFavorite: Boolean = false,
        ): Media {
            var overview: String? = null
            var backdropPath: String? = null
            var releaseDate: String? = null
            var genres: List<String> = emptyList()
            var tmdbId: Int? = null

            if (!details.isNullOrBlank()) {
                runCatching {
                    val obj = lenientJson.parseToJsonElement(details).jsonObject
                    val tmdbEl = obj["tmdbId"] as? JsonPrimitive
                    // 兼容数字、数字字符串与 `66732.0` 这类浮点写法。
                    tmdbId = tmdbEl?.intOrNull
                        ?: tmdbEl?.contentOrNull?.trim()?.let { raw ->
                            raw.toIntOrNull() ?: raw.toDoubleOrNull()?.takeIf { it.isFinite() && it % 1.0 == 0.0 }?.toInt()
                        }
                    fun text(vararg keys: String): String? =
                        keys.firstNotNullOfOrNull { key -> (obj[key] as? JsonPrimitive)?.contentOrNull }
                    overview = text("overview")
                    backdropPath = text("backdropPath", "backdrop_path")?.takeIf { it.isNotBlank() }
                    releaseDate = text("releaseDate", "release_date")
                    val rawGenres = obj["genres"] as? JsonArray
                    if (rawGenres != null) {
                        genres = rawGenres.mapNotNull { el ->
                            when (el) {
                                is JsonPrimitive -> el.contentOrNull?.takeIf { it.isNotBlank() }
                                is JsonObject -> (el["name"] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotBlank() }
                                else -> null
                            }
                        }
                    }
                }
            }

            return Media(
                id = id,
                title = title,
                year = year,
                type = MediaType.fromRaw(type),
                path = path,
                fullPath = fullPath,
                posterPath = posterPath,
                rating = rating,
                detailsJson = details,
                overview = overview,
                backdropPath = backdropPath,
                releaseDate = releaseDate,
                genres = genres,
                tmdbId = tmdbId,
                fileHash = fileHash,
                dateAdded = dateAdded,
                lastUpdated = lastUpdated,
                isFavorite = isFavorite,
            )
        }
    }
}

/** 剧集单集实体，关联父级剧集 [Media]（`type == MediaType.TV`）。 */
@Serializable
data class Episode(
    val id: String,
    val showId: String,
    val seasonNumber: Int,
    val episodeNumber: Int,
    val title: String = "",
    val path: String,
    val fullPath: String? = null,
    val dateAdded: String = "",
) {
    /** 格式化季集标签，例如 `S01E03 · 标题`。 */
    val displayLabel: String
        get() {
            val code = "S%02dE%02d".format(seasonNumber, episodeNumber)
            val trimmed = title.trim()
            return if (trimmed.isEmpty()) code else "$code · $trimmed"
        }
}

/** 单部作品或剧集的持久化播放进度。 */
@Serializable
data class PlaybackProgress(
    val mediaId: String,
    val positionMs: Int,
    val durationMs: Int,
    val updatedAtEpochMs: Long = System.currentTimeMillis(),
    val completed: Boolean = false,
) {
    val hasResumePoint: Boolean
        get() = !completed && (positionMs / 1000.0) >= MINIMUM_RESUME_SECONDS

    val shouldSurface: Boolean
        get() = hasResumePoint

    val fractionWatched: Double
        get() = if (durationMs <= 0) 0.0 else min(1.0, max(0.0, positionMs.toDouble() / durationMs.toDouble()))

    val progressLabel: String
        get() = if (durationMs > 0) {
            "${formatClock(positionMs)} / ${formatClock(durationMs)}"
        } else {
            formatClock(positionMs)
        }

    companion object {
        const val MINIMUM_PERSIST_SECONDS = 5.0
        const val MINIMUM_RESUME_SECONDS = 30.0

        /** 按当前位置采集可持久化进度；低于最小记录阈值且未完播时返回 `null`。 */
        fun capture(
            mediaId: String,
            positionMs: Int,
            durationMs: Int,
            completed: Boolean = false,
            nowEpochMs: Long = System.currentTimeMillis(),
        ): PlaybackProgress? {
            val safePos = max(0, positionMs)
            val safeDur = max(0, durationMs)
            val finished = completed || isNearEnd(safePos, safeDur)
            if (!finished && (safePos / 1000.0) < MINIMUM_PERSIST_SECONDS) {
                return null
            }
            return PlaybackProgress(
                mediaId = mediaId,
                positionMs = if (finished && safeDur > 0) safeDur else safePos,
                durationMs = safeDur,
                updatedAtEpochMs = nowEpochMs,
                completed = finished,
            )
        }

        private fun isNearEnd(positionMs: Int, durationMs: Int): Boolean {
            if (durationMs <= 0) return false
            return positionMs >= (durationMs * 0.95).roundToInt()
        }

        fun formatClock(milliseconds: Int): String {
            val totalSeconds = max(0, milliseconds / 1000)
            val hours = totalSeconds / 3600
            val minutes = (totalSeconds % 3600) / 60
            val seconds = totalSeconds % 60
            return if (hours > 0) {
                "%d:%02d:%02d".format(java.util.Locale.ROOT, hours, minutes, seconds)
            } else {
                "%02d:%02d".format(java.util.Locale.ROOT, minutes, seconds)
            }
        }
    }
}

/** 首页「继续观看 / 最近播放」聚合条目。 */
data class ContinueWatchingItem(
    val media: Media,
    val progress: PlaybackProgress,
) {
    val id: String get() = media.id
}

/** 互斥的媒体库侧边栏货架分类（与 iOS/macOS 原生版严格一致）。 */
@Serializable
enum class LibraryShelf(val rawValue: String, val label: String) {
    MOVIE("movie", "电影"),
    TV("tv", "电视剧"),
    ANIME("anime", "动漫"),
    VARIETY("variety", "综艺"),
    CONCERT("concert", "演唱会"),
    DOCUMENTARY("documentary", "纪录片"),
    OTHER("other", "其他"),
}

/** 分页查询条件。 */
data class MediaLibraryQuery(
    val type: MediaType? = null,
    val shelf: LibraryShelf? = null,
    val favoritesOnly: Boolean = false,
    val searchQuery: String = "",
    val limit: Int = 200,
    val offset: Int = 0,
)

/** 全局 ISO-8601 UTC 日期编解码工具。 */
object FilmlyDateCoding {
    fun nowString(): String = Instant.now().toString()
    fun stringFromEpochMs(epochMs: Long): String = Instant.ofEpochMilli(epochMs).toString()
    fun parseEpochMs(raw: String?): Long = if (raw.isNullOrBlank()) 0L else {
        runCatching { Instant.parse(raw).toEpochMilli() }.getOrDefault(0L)
    }
}
