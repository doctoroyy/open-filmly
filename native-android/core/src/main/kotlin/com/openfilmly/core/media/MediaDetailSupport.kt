package com.openfilmly.core.media

import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import java.net.URI

/** 详情页的季分组（对应 Flutter `Season`，仅作展示容器，不落库）。 */
data class MediaDetailSeason(
    val number: Int,
    val episodes: List<Episode>,
)

/** 剧集主播放按钮要打开的那一集及其续播位置（毫秒；`null` 表示从头）。 */
data class MediaDetailPlaybackTarget(
    val episode: Episode,
    val resumeAtMs: Int?,
)

/**
 * 详情页用到的纯函数集合，逐条移植自 Flutter：
 * `EpisodeRepository.getByShow*`、`relatedMediaProvider`、`MediaDetailPage._displaySourcePath`、
 * `MediaDetailPage._playTvShow`、`FilmlyImageCache.networkUrl`、`resolveEpisodeStillCandidates`、
 * `formatRating`、`_localizeGenreName`（Swift 侧对应 `MediaDetailLibrary`）。
 */
object MediaDetailLibrary {
    private val lenientJson = Json { ignoreUnknownKeys = true; isLenient = true }

    // ───────────────────────────── 剧集去重与分组 ─────────────────────────────

    /**
     * 同一季同一集存在多行（旧版本生成的占位行、macOS `._` 伴生文件、同文件的多来源副本）时，
     * 只保留「质量分」最高的一行，再按季、集升序排列。
     */
    fun deduplicatedEpisodes(rows: List<Episode>): List<Episode> {
        val unique = LinkedHashMap<Pair<Int, Int>, Episode>()
        for (row in rows) {
            val key = row.seasonNumber to row.episodeNumber
            val current = unique[key]
            if (current == null || episodeQuality(row) > episodeQuality(current)) {
                unique[key] = row
            }
        }
        return unique.values.sortedWith(compareBy<Episode> { it.seasonNumber }.thenBy { it.episodeNumber })
    }

    /** 把去重后的剧集按季分组，季号升序。 */
    fun groupedSeasons(rows: List<Episode>): List<MediaDetailSeason> {
        val map = LinkedHashMap<Int, MutableList<Episode>>()
        for (episode in deduplicatedEpisodes(rows)) {
            map.getOrPut(episode.seasonNumber) { mutableListOf() } += episode
        }
        return map.entries
            .map { MediaDetailSeason(number = it.key, episodes = it.value.toList()) }
            .sortedBy { it.number }
    }

    private val playableExtensions = setOf(
        "mp4", "mkv", "avi", "mov", "m4v", "wmv", "flv", "webm", "ts", "m2ts",
    )

    /** 真实可播放文件优先于过期的占位行与 AppleDouble 伴生文件。 */
    fun episodeQuality(episode: Episode): Int {
        val path = episode.path
        val full = episode.fullPath.orEmpty()
        val source = full.ifEmpty { path }
        val name = posixBasename(source)
        if (name.startsWith(".")) return -100
        // 旧版「默认剧集注入」遗留的合成 id。
        if (path.startsWith("tv:") || full.startsWith("tv:")) return -50

        var score = 0
        val dot = name.lastIndexOf('.')
        if (dot > 0 && name.substring(dot + 1).lowercase() in playableExtensions) score += 20
        if (path.startsWith("smb://") || path.startsWith("/")) score += 5
        if (full.isNotEmpty()) score += 2
        return score
    }

    // ───────────────────────────── 播放进度 ─────────────────────────────

    /**
     * 分集 id → 已观看比例（0…1）。只保留比例大于 0 的分集（卡片据此决定是否画进度条）。
     *
     * @param allProgress 全量进度表（`PlaybackProgressRepository.getAll()`）。
     */
    fun episodeFractions(
        episodes: List<Episode>,
        allProgress: Map<String, PlaybackProgress>,
    ): Map<String, Double> {
        val fractions = HashMap<String, Double>()
        for (episode in episodes) {
            val fraction = allProgress[episode.id]?.fractionWatched ?: continue
            if (fraction > 0.0) fractions[episode.id] = fraction.coerceIn(0.0, 1.0)
        }
        return fractions
    }

    /**
     * 剧集详情页主播放按钮要打开的那一集（对应 Flutter `_playTvShow`）：
     * - 从未播放过 → 排序后的第一集；
     * - 有进度 → 最近一次观看（`updatedAt` 最新）的那一集，仍有断点则续播。
     *
     * [episodes] 为空时返回 `null`。
     */
    fun tvPlaybackTarget(
        episodes: List<Episode>,
        allProgress: Map<String, PlaybackProgress>,
    ): MediaDetailPlaybackTarget? {
        var target = episodes.firstOrNull() ?: return null
        var resumeAt: Int? = null
        var latest: Long? = null
        for (episode in episodes) {
            val progress = allProgress[episode.id] ?: continue
            val current = latest
            if (current == null || progress.updatedAtEpochMs > current) {
                latest = progress.updatedAtEpochMs
                target = episode
                resumeAt = if (progress.hasResumePoint) progress.positionMs else null
            }
        }
        return MediaDetailPlaybackTarget(episode = target, resumeAtMs = resumeAt)
    }

    // ───────────────────────────── 相关推荐 ─────────────────────────────

    /**
     * 基于当前作品的类型与题材，从本地库挑选最多 10 部相关作品（对应 Flutter `relatedMediaProvider`）。
     *
     * @param candidates 与当前作品同类型、已做同剧去重并按评分倒序排好的候选列表
     *   （等价 `MediaRepository.browse(type:, sort: MediaSort.rating)`）。
     */
    fun relatedMedia(current: Media, candidates: List<Media>): List<Media> {
        val currentGenres = current.genres
            .map { it.trim().lowercase() }
            .filter { it.isNotEmpty() }
            .toSet()

        data class Scored(val media: Media, val overlap: Int, val rating: Double, val hasPoster: Boolean)

        val scored = ArrayList<Scored>()
        for (item in candidates) {
            if (item.id == current.id) continue
            val currentTmdb = current.tmdbId
            if (currentTmdb != null && item.tmdbId == currentTmdb) continue

            var overlap = 0
            if (currentGenres.isNotEmpty()) {
                for (genre in item.genres) {
                    if (genre.trim().lowercase() in currentGenres) overlap++
                }
            }
            val hasPoster = !item.posterPath.isNullOrEmpty()
            val hasMetadata = item.tmdbId != null || hasPoster
            if (overlap == 0 && currentGenres.isNotEmpty() && !hasMetadata) continue

            val rating = item.rating?.trim()?.toDoubleOrNull() ?: 0.0
            scored += Scored(item, overlap, rating, hasPoster)
        }

        // 稳定排序：题材重合度 → 有海报 → 评分。
        val sorted = scored.sortedWith(
            compareByDescending<Scored> { it.overlap }
                .thenByDescending { it.hasPoster }
                .thenByDescending { it.rating }
        )

        if (currentGenres.isNotEmpty() && sorted.any { it.overlap > 0 }) {
            return sorted.filter { it.overlap > 0 }.take(10).map { it.media }
        }
        return sorted.take(10).map { it.media }
    }

    // ───────────────────────────── 片源路径 ─────────────────────────────

    /**
     * 详情页展示的片源路径。
     *
     * 剧集优先展示从分集文件反推出的「整部剧目录」（如 `//wd/电视剧/异星灾变.第1季`），
     * 而不是媒体库分类目录或单集容器目录；多目录的剧取最长公共父目录。
     */
    fun displaySourcePath(media: Media, seasons: List<MediaDetailSeason>): String {
        val fallback = media.fullPath?.takeIf { it.isNotEmpty() } ?: media.path
        if (media.type != MediaType.TV) return normalizeDisplayPath(fallback)

        val roots = LinkedHashSet<String>()
        for (season in seasons) {
            for (episode in season.episodes) {
                val raw = episode.fullPath?.takeIf { it.isNotEmpty() } ?: episode.path
                val root = showPackRootFromEpisodePath(raw)
                if (root.isNotEmpty()) roots += root
            }
        }

        if (roots.isEmpty()) {
            val fromFallback = showPackRootFromEpisodePath(fallback)
            return normalizeDisplayPath(fromFallback.ifEmpty { fallback })
        }
        if (roots.size == 1) return normalizeDisplayPath(roots.first())
        // 多目录的剧（如 良医1-2季 + 良医第3季）：最长公共父目录。
        return normalizeDisplayPath(commonDirectoryPrefix(roots.toList()))
    }

    private val videoFileRegex = Regex(
        """\.(mkv|mp4|avi|mov|m4v|ts|m2ts|wmv|flv|webm)$""",
        RegexOption.IGNORE_CASE
    )
    private val seasonEpisodeContainerRegex = Regex("""^s\d{1,2}e\d{1,2}$""", RegexOption.IGNORE_CASE)
    private val seasonContainerRegex = Regex(
        """^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百零〇两\d]+季)$""",
        RegexOption.IGNORE_CASE
    )
    private val mixedSeasonContainerRegex = Regex(
        """^s\d{1,2}[\s._\-]+第[一二三四五六七八九十百零〇两\d]+季$""",
        RegexOption.IGNORE_CASE
    )
    private val repeatedSlashRegex = Regex("/+")

    /**
     * 从分集文件 / 目录向上走，跳过纯季 / 集容器（`S01`、`S01E10`、`第一季`），
     * 停在整部剧目录（`异星灾变.第1季` 这类带季后缀的目录本身就是剧目录）。
     */
    fun showPackRootFromEpisodePath(raw: String): String {
        var path = raw.trim().replace('\\', '/')
        if (path.isEmpty()) return ""

        // 末段是视频文件时先去掉文件名。
        val base = posixBasename(path)
        if (TitleCleanup.isVideoFile(base) || (base.contains('.') && videoFileRegex.containsMatchIn(base))) {
            path = posixDirname(path)
        }

        repeat(6) {
            if (!isPureSeasonOrEpisodeContainer(posixBasename(path))) return path
            val parent = posixDirname(path)
            if (parent.isEmpty() || parent == path || parent == ".") return path
            path = parent
        }
        return path
    }

    /** 纯容器目录（`S01` / `Season 1` / `第一季` / `S01E10` / `S01.第一季`），不含 `异星灾变.第1季` 这类剧目录。 */
    fun isPureSeasonOrEpisodeContainer(name: String): Boolean {
        val n = name.trim()
        if (n.isEmpty()) return false
        return seasonEpisodeContainerRegex.matches(n) ||
            seasonContainerRegex.matches(n) ||
            mixedSeasonContainerRegex.matches(n)
    }

    fun normalizeDisplayPath(path: String): String {
        val value = path.trim().replace('\\', '/')
        if (value.isEmpty()) return value
        // 保持单一的前导斜杠风格：//share/... 或 /abs/...
        if (value.startsWith("//")) {
            return "//" + value.substring(2).replace(repeatedSlashRegex, "/")
        }
        return value.replace(repeatedSlashRegex, "/")
    }

    fun commonDirectoryPrefix(dirs: List<String>): String {
        val sample = dirs.firstOrNull() ?: return ""
        if (dirs.size == 1) return sample
        val split = dirs.map { dir -> dir.split('/').filter { it.isNotEmpty() } }
        val first = split[0]
        var count = first.size
        for (parts in split.drop(1)) {
            var index = 0
            while (index < count && index < parts.size && parts[index] == first[index]) index++
            count = index
            if (count == 0) break
        }
        if (count == 0) return sample
        val joined = first.take(count).joinToString("/")
        if (sample.startsWith("//")) return "//$joined"
        if (sample.startsWith("/")) return "/$joined"
        return joined
    }

    /** POSIX 风格 `basename`（同时适用于绝对路径与 `wd-downloads/...` 这类 SMB / WebDAV 相对路径）。 */
    fun posixBasename(path: String): String {
        val trimmed = path.trimEnd('/')
        val slash = trimmed.lastIndexOf('/')
        return if (slash >= 0) trimmed.substring(slash + 1) else trimmed
    }

    /** POSIX 风格 `dirname`：无父目录时返回 `"."`，根目录返回 `"/"`。 */
    fun posixDirname(path: String): String {
        val trimmed = path.trimEnd('/')
        if (trimmed.isEmpty()) return if (path.isEmpty()) "." else "/"
        val slash = trimmed.lastIndexOf('/')
        if (slash < 0) return "."
        // `//share/x` 的父目录是 `//share`，保留 UNC 风格的双斜杠前缀。
        val parent = trimmed.substring(0, slash).trimEnd('/')
        if (parent.isEmpty()) return trimmed.substring(0, slash + 1)
        return parent
    }

    // ───────────────────────────── 图片地址 ─────────────────────────────

    /**
     * 把库里存的海报 / 背景路径（完整 URL、本地文件路径或 TMDB 相对路径 `/abc.jpg`）解析为网络地址；
     * 本地路径或空串返回 `null`。对应 Flutter `FilmlyImageCache.networkUrl`。
     *
     * 配置了自定义 TMDB 图片镜像（[imageBaseUrl]）时，TMDB 相对路径拼到镜像基址上，
     * 历史库里已存的 `https://image.tmdb.org/t/p/...` 也会被改写到镜像基址。
     */
    fun networkImageUrl(path: String?, size: String = "w500", imageBaseUrl: String = ""): String? {
        val value = path?.trim().orEmpty()
        if (value.isEmpty()) return null
        val custom = normalizedCustomImageBase(imageBaseUrl)

        if (value.startsWith("http://") || value.startsWith("https://")) {
            if (custom == null) return value
            for (prefix in listOf("https://image.tmdb.org/t/p", "http://image.tmdb.org/t/p")) {
                if (value.startsWith("$prefix/")) return custom + value.substring(prefix.length)
            }
            return value
        }
        // 只有单段的 `/abc123.jpg` 才是 TMDB 相对路径；多段绝对路径是本地文件。
        if (value.startsWith("/") && value.length > 1 && !value.substring(1).contains('/')) {
            return "${custom ?: TmdbMetadataService.DEFAULT_IMAGE_BASE_URL}/$size$value"
        }
        return null
    }

    private fun normalizedCustomImageBase(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return null
        if (uri.host.isNullOrEmpty()) return null
        return trimmed.trimEnd('/')
    }

    /** 从 `details` JSON 里取 TMDB 原始 `backdrop_path`（兼容驼峰写法）。 */
    fun backdropPathFromDetailsJson(detailsJson: String?): String? {
        if (detailsJson.isNullOrEmpty()) return null
        val obj = runCatching { lenientJson.parseToJsonElement(detailsJson) as? JsonObject }.getOrNull()
            ?: return null
        val raw = ((obj["backdrop_path"] ?: obj["backdropPath"]) as? JsonPrimitive)?.contentOrNull?.trim()
        return raw?.takeIf { it.isNotEmpty() && it != "null" }
    }

    /** 分集剧照的多级网络回退链：单集剧照 → 剧集横幅 → 剧集海报，自动去重。 */
    fun episodeStillCandidates(stillUrl: String?, show: Media, imageBaseUrl: String = ""): List<String> {
        val candidates = ArrayList<String>(3)
        fun add(url: String?) {
            val trimmed = url?.trim()
            if (trimmed.isNullOrEmpty() || trimmed in candidates) return
            candidates += trimmed
        }
        add(networkImageUrl(stillUrl, size = "w500", imageBaseUrl = imageBaseUrl))
        val rawBackdrop = show.backdropPath?.takeIf { it.trim().isNotEmpty() }
            ?: backdropPathFromDetailsJson(show.detailsJson)
        add(networkImageUrl(rawBackdrop, size = "w780", imageBaseUrl = imageBaseUrl))
        add(networkImageUrl(show.posterPath, size = "w500", imageBaseUrl = imageBaseUrl))
        return candidates
    }

    /**
     * 详情页顶部封面的网络候选链（对应 Flutter `_CoverWithIntro._coverImage`）：
     * 有独立横幅时用 w1280 横幅并以 w500 海报兜底；没有横幅时直接复用列表页已缓存的 w500 海报。
     */
    fun coverImageCandidates(backdrop: String?, poster: String?, imageBaseUrl: String = ""): List<String> {
        val hasBackdrop = !backdrop.isNullOrEmpty()
        val hasDistinctBackdrop = hasBackdrop && backdrop != poster
        val path = if (hasBackdrop) backdrop else poster
        if (path.isNullOrEmpty()) return emptyList()
        val primary = if (hasDistinctBackdrop) {
            networkImageUrl(path, size = "w1280", imageBaseUrl = imageBaseUrl)
        } else {
            networkImageUrl(path, size = "w500", imageBaseUrl = imageBaseUrl)
        }
        val fallbackPoster = if (hasDistinctBackdrop) {
            networkImageUrl(poster, size = "w500", imageBaseUrl = imageBaseUrl)
        } else {
            null
        }
        return buildList {
            if (primary != null) add(primary)
            if (fallbackPoster != null && fallbackPoster != primary) add(fallbackPoster)
        }
    }

    /**
     * 演员头像地址：统一降到 w185 档（对应 Flutter `_CastRow._resolveProfileUrl`）。
     * 旧缓存里存的 w500 地址直接改写档位；TMDB 相对路径按镜像基址拼接。
     */
    fun castProfileUrl(rawUrl: String?, imageBaseUrl: String = ""): String? {
        val value = rawUrl?.trim()
        if (value.isNullOrEmpty()) return null
        val resized = if (value.contains("/t/p/w500/")) value.replaceFirst("/t/p/w500/", "/t/p/w185/") else value
        return networkImageUrl(resized, size = "w185", imageBaseUrl = imageBaseUrl) ?: resized
    }

    // ───────────────────────────── 文案 ─────────────────────────────

    /** 旧库里可能存着 `8.381`，界面统一显示一位小数 `8.4`。 */
    fun formatRating(value: String?): String? = MediaLibraryBrowser.formatRating(value)

    /** 把 TMDB 返回的英文 / 混合类型标签统一映射为简体中文。 */
    fun localizeGenreName(raw: String): String {
        val trimmed = raw.trim()
        return when (trimmed.lowercase()) {
            "sci-fi & fantasy", "science fiction & fantasy" -> "科幻奇幻"
            "action & adventure" -> "动作冒险"
            "war & politics" -> "战争政治"
            "science fiction", "sci-fi" -> "科幻"
            "action" -> "动作"
            "adventure" -> "冒险"
            "animation" -> "动画"
            "comedy" -> "喜剧"
            "crime" -> "犯罪"
            "documentary" -> "纪录"
            "drama" -> "剧情"
            "family" -> "家庭"
            "fantasy" -> "奇幻"
            "history" -> "历史"
            "horror" -> "恐怖"
            "kids" -> "儿童"
            "music" -> "音乐"
            "mystery" -> "悬疑"
            "news" -> "新闻"
            "reality" -> "真人秀"
            "romance" -> "爱情"
            "soap" -> "肥皂剧"
            "talk" -> "脱口秀"
            "thriller" -> "惊悚"
            "tv movie" -> "电视电影"
            "war" -> "战争"
            "western" -> "西部"
            else -> trimmed
        }
    }

    // ───────────────────────────── 从文件路径识别单集 ─────────────────────────────

    private val episodeTagRegex = Regex("""\bS(\d{1,2})E(\d{1,2})\b""", RegexOption.IGNORE_CASE)
    private val episodeYearRegex = Regex("""(19|20)\d{2}""")
    private val episodeNoiseRegex = Regex(
        """\b(2160p|1080p|720p|480p|4k|uhd|bluray|blu-ray|brrip|bdrip|dvdrip|webrip|web-dl|webdl|web|hdtv|remux|""" +
            """x264|x265|h264|h265|h\.264|h\.265|hevc|avc|av1|10bit|8bit|aac|ddp?5\.1|eac3|ac3|dts|dts-hd|truehd|""" +
            """flac|atmos|hdr|hdr10|dovi|dv|sdr|proper|repack|extended)\b.*""",
        RegexOption.IGNORE_CASE
    )

    /** 文件路径里的 `SxxEyy` 标记解析结果。 */
    data class ParsedEpisodeTag(val seasonNumber: Int, val episodeNumber: Int, val title: String)

    /**
     * 从文件名（其次整条路径）里的 `S01E02` 标记识别季 / 集号，并取标记之后的文字作为单集标题。
     * 没有该标记时返回 `null`。
     */
    fun episodeTagFromPath(path: String): ParsedEpisodeTag? {
        val normalized = path.trim().replace('\\', '/')
        if (normalized.isEmpty()) return null
        val fileName = posixBasename(normalized)
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0 && TitleCleanup.isVideoFile(fileName)) fileName.substring(0, dot) else fileName

        val inStem = episodeTagRegex.find(stem)
        val match = inStem ?: episodeTagRegex.find(normalized) ?: return null
        val season = match.groupValues[1].toIntOrNull() ?: return null
        val episode = match.groupValues[2].toIntOrNull() ?: return null

        val title = if (inStem != null) {
            stem.substring(inStem.range.last + 1)
                .replace(episodeYearRegex, "")
                .replace(episodeNoiseRegex, "")
                .replace(Regex("""[._\-]+"""), " ")
                .replace(Regex("""\s+"""), " ")
                .trim()
        } else {
            ""
        }
        return ParsedEpisodeTag(seasonNumber = season, episodeNumber = episode, title = title)
    }
}
