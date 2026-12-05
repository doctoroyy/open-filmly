package com.openfilmly.core.media

import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.nio.charset.StandardCharsets
import java.util.Base64

/**
 * 媒体入库条目工厂产出结果：包含主媒体实体与零或多个剧集实体。
 */
data class LibraryEntry(
    val media: Media,
    val episodes: List<Episode> = emptyList()
)

/**
 * 剧集解析出的季/集号。
 */
data class ParsedSeasonEpisode(
    val season: Int,
    val episode: Int
)

/**
 * 跨平台一致的媒体入库实体工厂，严格对齐 Flutter `MediaLibraryEntryFactory` 与 Swift 移植版。
 */
object MediaLibraryEntryFactory {

    private val videoExtensions = setOf(
        "mp4", "mkv", "avi", "mov", "m4v", "webm",
        "ts", "m2ts", "flv", "wmv", "mpg", "mpeg",
        "rmvb", "rm", "3gp", "vob", "iso"
    )

    private val junkFolderNames = setOf(
        "sample", "samples",
        "trailer", "trailers",
        "teaser", "teasers",
        "featurette", "featurettes",
        "extras", "extra", "bonus",
        "deleted", "deleted scenes", "deletedscenes",
        "behind the scenes", "behindthescenes",
        "interview", "interviews",
        "making of", "makingof",
        "promo", "promos",
        "ncop", "nced", "creditless",
        "menu", "menus", "bdmv", "certificate", "backup",
        "clipinf", "playlist", "auxdata", "meta", "jar"
    )

    private val dumpOrInboxFolderNames = setOf(
        "download", "downloads",
        "aria2", "aria2download", "aria2downloads",
        "downloading", "incomplete", "complete", "completed", "incoming",
        "torrent", "torrents", "btsync", "btsyncdata",
        "transmission", "qbittorrent", "rtorrent", "deluge", "nzb", "usenet",
        "movie", "movies", "film", "films",
        "tv", "tvshow", "tvshows", "tv show", "tv shows",
        "series", "show", "shows",
        "video", "videos", "media", "inbox", "importedmedia",
        "temp", "tmp", "misc", "other", "others",
        "public", "share", "shared", "files", "documents", "dcim",
        "desktop", "115", "aliyun", "quark", "baidu", "pikpak",
        "电影", "电视剧", "连续剧", "剧集", "美剧", "日剧", "韩剧", "国剧", "英剧",
        "综艺", "动漫", "动画", "番剧", "纪录片", "下载", "下载中", "已完成", "未完成",
        "临时", "种子", "视频", "媒体", "影音",
        "全部视频", "新建文件夹", "默认文件夹"
    )

    private val seasonFolderPatterns = listOf(
        Regex("""^(?:season|series|se|s)[\s._-]*0*(\d{1,2})(?:[\s._-].*)?$""", RegexOption.IGNORE_CASE),
        Regex("""^第\s*0*(\d{1,2})\s*季(?:\s.*)?$"""),
        Regex("""^(?:specials?|sp|ova|oad)$""", RegexOption.IGNORE_CASE)
    )

    private val episodeFolderPattern = Regex("""^s\d{1,2}e\d{1,2}$""", RegexOption.IGNORE_CASE)
    private val trailingYearPattern = Regex("""[\s._\-]*[\(\[]?\s*(?:19|20)\d{2}\s*[\)\]]?\s*$""")
    private val seasonRangeSuffixPattern = Regex("""\s*\d+\s*[-~到至]\s*\d+\s*季\s*$""")
    private val seasonDigitsSuffixPattern = Regex("""\s*[\d\-~]+季\s*$""")
    private val allSeasonsSuffixPattern = Regex("""\s*全[一二三四五六七八九十百\d]+\s*季\s*$""")
    private val embeddedSeasonPattern = Regex(
        """[\s._\-]+(第[一二三四五六七八九十百\d]+季|season\s*\d+|s\d{1,2}(?!\s*e\s*\d))(?=[\s._\-]*(?:\d{3,4}p|4k|uhd|bluray|blu-ray|web-?dl|webrip|hdtv|remux|encode|x26[45]|h\.?26[45]|hevc|avc|av1|dts|ac3|eac3|aac|truehd|atmos|10bit|8bit|bdrip|brrip|proper|repack|extended|$))""",
        RegexOption.IGNORE_CASE
    )
    private val trailingSeasonSuffixPattern = Regex(
        """[\s._\-]*(第[一二三四五六七八九十百\d]+季|season\s*\d+|s\d{1,2}(?!\s*e\s*\d))\s*$""",
        RegexOption.IGNORE_CASE
    )
    private val leadingSeasonSuffixPattern = Regex("""^s\d{1,2}[\s._\-]+""", RegexOption.IGNORE_CASE)

    private val episodePatterns: List<Pair<Regex, (MatchResult) -> ParsedSeasonEpisode?>> = listOf(
        // S01E02 / S1.E2 / S01_E02
        Regex("""(?<![A-Za-z0-9])S0*(\d{1,2})[\s._-]*E0*(\d{1,4})(?![A-Za-z0-9])""", RegexOption.IGNORE_CASE) to { m ->
            val s = m.groupValues[1].toIntOrNull()
            val e = m.groupValues[2].toIntOrNull()
            if (s != null && e != null && e > 0) ParsedSeasonEpisode(s, e) else null
        },
        // 1x02
        Regex("""(?<![A-Za-z0-9])0*(\d{1,2})x0*(\d{1,3})(?![A-Za-z0-9])""", RegexOption.IGNORE_CASE) to { m ->
            val s = m.groupValues[1].toIntOrNull()
            val e = m.groupValues[2].toIntOrNull()
            val isAspect = (s == 16 && e == 9) || (s == 4 && e == 3)
            if (!isAspect && s != null && e != null && e > 0) ParsedSeasonEpisode(s, e) else null
        },
        // 第1季第2集
        Regex("""第\s*0*(\d{1,2})\s*季.{0,12}?第\s*0*(\d{1,4})\s*[集话話回]""") to { m ->
            val s = m.groupValues[1].toIntOrNull()
            val e = m.groupValues[2].toIntOrNull()
            if (s != null && e != null && e > 0) ParsedSeasonEpisode(s, e) else null
        },
        // 第02集 / 第2话
        Regex("""第\s*0*(\d{1,4})\s*[集话話回]""") to { m ->
            val e = m.groupValues[1].toIntOrNull()
            if (e != null && e > 0) ParsedSeasonEpisode(1, e) else null
        },
        // EP01 / E01 / Ep.01
        Regex("""(?<![A-Za-z0-9])(?:EP|Ep|ep|E)[\s._-]?0*(\d{1,4})(?![A-Za-z0-9])""") to { m ->
            val e = m.groupValues[1].toIntOrNull()
            if (e != null && e > 0) ParsedSeasonEpisode(1, e) else null
        }
    )

    private val bracketedEpisodePattern = Regex("""(?:[\[\(【]\s*0*(\d{1,3})\s*[\]\)】]|\s-\s0*(\d{1,3})(?=[\s.\[\(_-]|$))""")
    private val leadingNumberEpisodePattern = Regex("""^0*(\d{1,3})(?:[\s._-]+|$)""")
    private val pureNumberPattern = Regex("""^0*(\d{1,3})$""")

    private val yearPattern = Regex("""(?:^|[^0-9])((?:19|20)\d{2})(?:[^0-9]|$)""")

    private val dirtySignalPattern = Regex(
        """(?<![A-Za-z0-9])(?:2160p|1080p|720p|480p|4k|uhd|hdr10\+?|hdr|dv|dovi|dolby\.?vision|web-?dl|webrip|bluray|blu-ray|bdrip|bdremux|remux|hdtv|dvdrip|hdrip|cam|ts|tc|x264|x265|h\.?264|h\.?265|hevc|avc|av1|vp9|10bit|8bit|aac|ac3|eac3|ddp\d*(?:\.\d)?|dts(?:-?hd)?|truehd|atmos|flac|mp3|chs|cht|eng|multi|dual|sub|subs|dub|unrated|extended|director'?s\.?cut|proper|repack|mnhd|frds|cmct|wiki|chd|hds|tlf|sparks|rarbg|yts|yify|fgt)(?![A-Za-z0-9])""",
        RegexOption.IGNORE_CASE
    )

    private val dirtyCjkPattern = Regex("""(?:国语|粤语|中字|双语|简繁|内封|内嵌|特效字幕)""")

    private val dirtyBracketGroupPattern = Regex("""[\[【][^\]】]*(?:字幕|压制|发布|组|1080|2160|720|4k|web|bd|x26|h26|hevc|aac|flac|raw|chs|cht|gb|big5|mp4|mkv|rip)[^\]】]*[\]】]""", RegexOption.IGNORE_CASE)

    private val cutAtTechTokenPattern = Regex(
        """(?<![A-Za-z0-9])(?:2160p|1080p|720p|480p|4k|uhd|hdr10\+?|hdr|dv|dovi|dolby|web-?dl|webrip|bluray|blu-ray|bdrip|bdremux|remux|hdtv|dvdrip|hdrip|x264|x265|h\.?264|h\.?265|hevc|avc|av1|10bit|8bit|aac|ac3|eac3|ddp\d*(?:\.\d)?|dts|truehd|atmos|flac|repack|proper|extended|unrated)(?![A-Za-z0-9])""",
        RegexOption.IGNORE_CASE
    )

    private val chineseTagPattern = Regex("""[\[【\(（][^\]】\)）]*(?:中字|简繁|双语|国粤|国语|粤语|特效字幕|内封|外挂|无删减|完整版|高清|蓝光|原盘|4K|1080P|720P|全\d+集|更至\d+集)[^\]】\)）]*[\]】\)）]""", RegexOption.IGNORE_CASE)

    /**
     * POSIX 路径规范化与拆分工具。
     */
    object PosixPath {
        fun normalize(raw: String): String {
            val replaced = raw.replace('\\', '/').trim()
            if (replaced.isEmpty()) return ""
            val isAbs = replaced.startsWith("/")
            val parts = replaced.split('/').filter { it.isNotEmpty() && it != "." }
            val stack = ArrayDeque<String>()
            for (part in parts) {
                if (part == "..") {
                    if (stack.isNotEmpty() && stack.last() != "..") {
                        stack.removeLast()
                    } else if (!isAbs) {
                        stack.addLast(part)
                    }
                } else {
                    stack.addLast(part)
                }
            }
            val joined = stack.joinToString("/")
            return if (isAbs) "/$joined" else joined
        }

        fun dirname(raw: String): String {
            val norm = normalize(raw).trimEnd('/')
            if (norm.isEmpty()) return ""
            if (norm == "/") return "/"
            val idx = norm.lastIndexOf('/')
            return when {
                idx < 0 -> ""
                idx == 0 -> "/"
                else -> norm.substring(0, idx)
            }
        }

        fun basename(raw: String): String {
            val norm = normalize(raw).trimEnd('/')
            if (norm.isEmpty() || norm == "/") return ""
            val idx = norm.lastIndexOf('/')
            return if (idx < 0) norm else norm.substring(idx + 1)
        }

        fun extension(raw: String): String {
            val base = basename(raw)
            val dot = base.lastIndexOf('.')
            return if (dot <= 0 || dot == base.length - 1) "" else base.substring(dot + 1)
        }

        fun basenameWithoutExtension(raw: String): String {
            val base = basename(raw)
            val dot = base.lastIndexOf('.')
            return if (dot <= 0) base else base.substring(0, dot)
        }

        fun split(raw: String): List<String> {
            return normalize(raw).split('/').filter { it.isNotEmpty() }
        }

        fun join(a: String, b: String): String {
            val left = a.replace('\\', '/').trimEnd('/')
            val right = b.replace('\\', '/').trimStart('/')
            return when {
                left.isEmpty() -> right
                right.isEmpty() -> left
                else -> "$left/$right"
            }
        }
    }

    fun isVideoPath(rawPath: String): Boolean {
        val ext = PosixPath.extension(rawPath).lowercase()
        return ext in videoExtensions
    }

    fun isJunkPath(rawPath: String): Boolean {
        val base = PosixPath.basename(rawPath)
        if (base.isEmpty()) return true
        val lowerBase = base.lowercase()
        if (lowerBase.startsWith("._") || lowerBase.startsWith(".") || lowerBase == "thumbs.db") {
            return true
        }
        val lowerPath = PosixPath.normalize(rawPath).lowercase()
        if (lowerPath.contains("/.trash") || lowerPath.contains("/\$recycle.bin") || lowerPath.contains("/@eadir")) {
            return true
        }
        val segments = PosixPath.split(rawPath).dropLast(1)
        for (segment in segments) {
            if (segment.lowercase() in junkFolderNames) {
                return true
            }
        }
        val stem = PosixPath.basenameWithoutExtension(rawPath).lowercase()
        val tokens = stem.split(Regex("""[^a-z0-9\u4e00-\u9fff]+""")).filter { it.isNotEmpty() }
        if (tokens.any { it in setOf("sample", "trailer", "teaser", "featurette", "ncop", "nced", "creditless") }) {
            return true
        }
        if (Regex("""(?:^|[^a-z0-9])(sample|trailer|teaser|featurette|deleted\.?scenes|behind\.?the\.?scenes|making\.?of)(?:$|[^a-z0-9])""").containsMatchIn(stem)) {
            return true
        }
        return false
    }

    fun isImportableVideo(rawPath: String): Boolean {
        return isVideoPath(rawPath) && !isJunkPath(rawPath)
    }

    fun isDumpOrInboxFolderName(name: String): Boolean {
        val trimmed = name.trim().lowercase()
        if (trimmed.isEmpty()) return true
        if (trimmed in dumpOrInboxFolderNames) return true
        val compact = trimmed.replace(Regex("""[\s._-]+"""), "")
        if (compact in dumpOrInboxFolderNames) return true
        if (compact.endsWith("downloads") || compact.endsWith("download")) return true
        if (Regex("""^(?:19|20)\d{2}$""").matches(trimmed)) return false
        return false
    }

    fun parseSeasonFolderName(folderName: String): Int? {
        val trimmed = folderName.trim()
        if (trimmed.isEmpty()) return null
        for ((index, regex) in seasonFolderPatterns.withIndex()) {
            val match = regex.matchEntire(trimmed) ?: continue
            if (index == 2) return 0
            val season = match.groupValues.getOrNull(1)?.toIntOrNull()
            if (season != null && season in 0..99) return season
        }
        return null
    }

    fun parseEpisodeFromName(name: String, allowBareNumber: Boolean = false): ParsedSeasonEpisode? {
        val stem = if (isVideoPath(name)) PosixPath.basenameWithoutExtension(name) else name
        for ((regex, mapper) in episodePatterns) {
            val match = regex.find(stem) ?: continue
            val parsed = mapper(match)
            if (parsed != null) return parsed
        }
        val bracketMatch = bracketedEpisodePattern.find(stem)
        if (bracketMatch != null) {
            val rawNum = bracketMatch.groupValues[1].ifEmpty { bracketMatch.groupValues[2] }
            val num = rawNum.toIntOrNull()
            if (num != null && num in 1..999 && !isTechOrYearNumber(num)) {
                return ParsedSeasonEpisode(1, num)
            }
        }
        if (allowBareNumber) {
            val pureMatch = pureNumberPattern.matchEntire(stem.trim())
            if (pureMatch != null) {
                val num = pureMatch.groupValues[1].toIntOrNull()
                if (num != null && num in 1..999) {
                    return ParsedSeasonEpisode(1, num)
                }
            }
            val leadMatch = leadingNumberEpisodePattern.find(stem.trim())
            if (leadMatch != null) {
                val num = leadMatch.groupValues[1].toIntOrNull()
                if (num != null && num in 1..999 && !isTechOrYearNumber(num)) {
                    return ParsedSeasonEpisode(1, num)
                }
            }
        }
        return null
    }

    private fun isTechOrYearNumber(num: Int): Boolean {
        return num in 1900..2099 || num in setOf(240, 360, 480, 540, 576, 720, 1080, 2160, 4320, 264, 265)
    }

    fun titleLooksDirty(title: String): Boolean {
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return false
        if (dirtySignalPattern.containsMatchIn(trimmed)) return true
        if (dirtyCjkPattern.containsMatchIn(trimmed)) return true
        if (dirtyBracketGroupPattern.containsMatchIn(trimmed)) return true
        val dotCount = trimmed.count { it == '.' }
        val underscoreCount = trimmed.count { it == '_' }
        if (dotCount >= 2 && !trimmed.contains(' ')) return true
        if (underscoreCount >= 2 && !trimmed.contains(' ')) return true
        return false
    }

    private fun stripSeasonSuffix(name: String): String {
        var result = name.trim()
        if (parseSeasonFolderName(result) != null) return ""
        result = result.replace(trailingYearPattern, "")
        result = result.replace(seasonRangeSuffixPattern, "")
        result = result.replace(seasonDigitsSuffixPattern, "")
        result = result.replace(allSeasonsSuffixPattern, "")
        result = result.replace(embeddedSeasonPattern, "")
        result = result.replace(trailingSeasonSuffixPattern, "")
        result = result.replace(leadingSeasonSuffixPattern, "")
        return result.trim()
    }

    fun cleanTitle(raw: String): String {
        var working = raw.trim()
        if (working.isEmpty()) return ""
        val ext = PosixPath.extension(working).lowercase()
        if (ext in videoExtensions) {
            working = PosixPath.basenameWithoutExtension(working)
        }
        // 移除尾部剧集标记以便提取剧名或片名
        working = working.replace(
            Regex("""(?:[\s._-]*S\d{1,2}[\s._-]*E\d{1,4}.*$|[\s._-]*第\s*\d{1,2}\s*季.{0,12}?第\s*\d{1,4}\s*[集话話回].*$|[\s._-]*第\s*\d{1,4}\s*[集话話回].*$)""", RegexOption.IGNORE_CASE),
            ""
        )
        working = dirtyBracketGroupPattern.replace(working, " ")
        working = chineseTagPattern.replace(working, " ")
        if (!working.contains(' ') || working.count { it == '.' } >= 2 || working.contains('_')) {
            working = working.replace('_', ' ').replace('.', ' ')
        }
        working = working.replace(Regex("""(?<![A-Za-z0-9])(?:s\d{1,2}|season\s*\d+)(?![A-Za-z0-9])""", RegexOption.IGNORE_CASE), " ")
        working = working.replace(Regex("""第\s*[一二三四五六七八九十百\d]+\s*季"""), " ")
        working = dirtyCjkPattern.replace(working, " ")
        val techMatch = cutAtTechTokenPattern.find(working)
        if (techMatch != null && techMatch.range.first > 0) {
            working = working.substring(0, techMatch.range.first)
        }
        working = working.replace(Regex("""[\s._-]*[\(\[（]?(?:19|20)\d{2}[\)\]）]?\s*$"""), "")
        working = working.replace(Regex("""\s*-[A-Za-z0-9]{2,16}\s*$"""), "")
        working = working.replace(Regex("""[\s._\-【】\[\]()（）]+$"""), "")
        working = working.replace(Regex("""^[\s._\-【】\[\]()（）]+"""), "")
        working = working.replace(Regex("""\s+"""), " ").trim()
        return if (working.isEmpty()) raw.trim() else working
    }

    fun extractYear(raw: String): String {
        var found = ""
        for (match in yearPattern.findAll(raw)) {
            val y = match.groupValues[1].toIntOrNull()
            if (y != null && y in 1900..2035) {
                found = match.groupValues[1]
            }
        }
        return found
    }

    fun tvSlug(title: String): String {
        val cleaned = cleanTitle(title).lowercase()
        val slug = cleaned
            .replace(Regex("""[^\p{L}\p{N}]+"""), "-")
            .trim('-')
        return slug.ifEmpty { "show" }
    }

    fun base64UrlNoPad(raw: String): String {
        return Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString(raw.toByteArray(StandardCharsets.UTF_8))
    }

    /**
     * 从本地文件路径构建标准媒体库条目。
     * @param libraryRoot 用户选择的扫描根目录；存在时仅使用根目录及相对路径推断年份，避免上层系统目录年份污染。
     */
    fun fromLocalPath(
        filePath: String,
        libraryRoot: String? = null,
        nowEpochMs: Long = System.currentTimeMillis()
    ): LibraryEntry {
        val normalized = PosixPath.normalize(filePath)
        val fileName = PosixPath.basename(normalized)
        val stem = PosixPath.basenameWithoutExtension(normalized)
        val parentDir = PosixPath.dirname(normalized)
        val parentName = PosixPath.basename(parentDir)
        val isEpisodeFolder = episodeFolderPattern.matches(parentName.trim())
        val containerDir = if (isEpisodeFolder) PosixPath.dirname(parentDir) else parentDir
        val containerName = PosixPath.basename(containerDir)
        val folderSeason = parseSeasonFolderName(containerName)
        val showDir = if (folderSeason != null) PosixPath.dirname(containerDir) else containerDir
        val showFolderName = PosixPath.basename(showDir)

        val isParentTvContainer = folderSeason != null || isEpisodeFolder ||
            (!isDumpOrInboxFolderName(parentName) && parseEpisodeFromName(stem, allowBareNumber = true) != null)
        val parsedEpisode = parseEpisodeFromName(stem, allowBareNumber = folderSeason != null || isParentTvContainer)
            ?: if (isEpisodeFolder) parseEpisodeFromName(parentName, allowBareNumber = false) else null
        val effectiveEpisode = parsedEpisode?.let {
            if (folderSeason != null && it.season == 1 && folderSeason != 1 &&
                !Regex("""S0*\d|第\s*\d+\s*季|\dx\d""", RegexOption.IGNORE_CASE).containsMatchIn(stem)
            ) {
                it.copy(season = folderSeason)
            } else {
                it
            }
        }

        val yearScope = computeYearScope(normalized, libraryRoot)
        val nowIso = FilmlyDateCoding.stringFromEpochMs(nowEpochMs)

        if (effectiveEpisode != null) {
            val rawShowTitle = inferShowTitle(stem, showFolderName)
            val showTitle = cleanTitle(rawShowTitle).ifEmpty { stem }
            val year = extractYear(showFolderName).ifEmpty { extractYear(yearScope) }
            val showId = "tv:${tvSlug(showTitle)}"
            val resolvedShowDir = showDir.ifEmpty { parentDir }
            val showDetails = buildJsonObject {
                put("source", buildJsonObject {
                    put("kind", "local")
                    put("path", resolvedShowDir)
                })
            }.toString()
            val show = Media(
                id = showId,
                title = showTitle,
                year = year,
                type = MediaType.TV,
                path = resolvedShowDir,
                fullPath = resolvedShowDir,
                detailsJson = showDetails,
                dateAdded = nowIso,
                lastUpdated = nowIso
            )
            val episode = Episode(
                id = normalized,
                showId = showId,
                seasonNumber = effectiveEpisode.season,
                episodeNumber = effectiveEpisode.episode,
                title = "第 ${effectiveEpisode.episode} 集",
                path = normalized,
                fullPath = normalized,
                dateAdded = nowIso
            )
            return LibraryEntry(media = show, episodes = listOf(episode))
        }

        val movieTitle = cleanTitle(stem).ifEmpty { fileName.ifEmpty { stem } }
        val year = extractYear(stem).ifEmpty { extractYear(yearScope) }
        val movieDetails = buildJsonObject {
            put("source", buildJsonObject {
                put("kind", "local")
                put("path", normalized)
            })
        }.toString()
        val movie = Media(
            id = normalized,
            title = movieTitle,
            year = year,
            type = MediaType.MOVIE,
            path = normalized,
            fullPath = normalized,
            detailsJson = movieDetails,
            dateAdded = nowIso,
            lastUpdated = nowIso
        )
        return LibraryEntry(media = movie, episodes = emptyList())
    }

    private fun computeYearScope(normalizedFile: String, libraryRoot: String?): String {
        val root = libraryRoot?.let { PosixPath.normalize(it).trimEnd('/') }.orEmpty()
        if (root.isNotEmpty() && (normalizedFile == root || normalizedFile.startsWith("$root/"))) {
            val rootName = PosixPath.basename(root)
            val rel = normalizedFile.removePrefix(root).trimStart('/')
            return if (rootName.isEmpty()) rel else "$rootName/$rel"
        }
        val parts = PosixPath.split(normalizedFile)
        return parts.takeLast(3).joinToString("/")
    }

    private fun inferShowTitle(stem: String, showFolderName: String): String {
        val fromStem = extractShowTitleFromEpisodeStem(stem)
        if (showFolderName.isNotEmpty() && !isDumpOrInboxFolderName(showFolderName)) {
            val cleanedFolder = cleanTitle(stripSeasonSuffix(showFolderName))
            if (cleanedFolder.isNotEmpty() && !titleLooksDirty(cleanedFolder)) {
                return cleanedFolder
            }
            if (fromStem.isEmpty()) return showFolderName
        }
        return fromStem.ifEmpty { cleanTitle(stem) }
    }

    private fun extractShowTitleFromEpisodeStem(stem: String): String {
        val marker = Regex(
            """(?:[\s._-]+|^)(?:S\d{1,2}[\s._-]*E\d{1,4}|\d{1,2}x\d{1,3}|EP?\d{1,4}|第\s*\d{1,2}\s*季|第\s*\d{1,4}\s*[集话話回])""",
            RegexOption.IGNORE_CASE
        ).find(stem) ?: return ""
        val prefix = stem.substring(0, marker.range.first)
        return cleanTitle(prefix)
    }

    /**
     * 从 SMB 文件路径构建媒体库条目。
     */
    fun fromSmbFile(
        host: String,
        share: String = "",
        domain: String = "",
        username: String = "",
        filePath: String,
        nowEpochMs: Long = System.currentTimeMillis()
    ): LibraryEntry {
        val cleanHost = host.trim()
        val normalizedPath = "/" + PosixPath.normalize(filePath).trimStart('/')
        val resolvedShare = share.trim().ifEmpty {
            PosixPath.split(normalizedPath).firstOrNull().orEmpty()
        }
        val fileName = PosixPath.basename(normalizedPath)
        val stem = PosixPath.basenameWithoutExtension(normalizedPath)
        val parentDir = PosixPath.dirname(normalizedPath)
        val parentName = PosixPath.basename(parentDir)
        val folderSeason = parseSeasonFolderName(parentName)
        val showDir = if (folderSeason != null) PosixPath.dirname(parentDir) else parentDir
        val showFolderName = PosixPath.basename(showDir)

        val isParentTvContainer = folderSeason != null ||
            (!isDumpOrInboxFolderName(parentName) &&
                parentName != resolvedShare &&
                parseEpisodeFromName(stem, allowBareNumber = true) != null)
        val parsedEpisode = parseEpisodeFromName(stem, allowBareNumber = folderSeason != null || isParentTvContainer)
        val effectiveEpisode = parsedEpisode?.let {
            if (folderSeason != null && it.season == 1 && folderSeason != 1 &&
                !Regex("""S0*\d|第\s*\d+\s*季|\dx\d""", RegexOption.IGNORE_CASE).containsMatchIn(stem)
            ) {
                it.copy(season = folderSeason)
            } else {
                it
            }
        }

        val nowIso = FilmlyDateCoding.stringFromEpochMs(nowEpochMs)
        val scopeKey = base64UrlNoPad("${cleanHost.lowercase()}|${resolvedShare.lowercase()}")

        if (effectiveEpisode != null) {
            val usableShowFolder = if (showFolderName == resolvedShare) "" else showFolderName
            val rawShowTitle = inferShowTitle(stem, usableShowFolder)
            val showTitle = cleanTitle(rawShowTitle).ifEmpty { stem }
            val year = extractYear(usableShowFolder).ifEmpty { extractYear(stem) }
            val showId = "tv:smb:$scopeKey:${tvSlug(showTitle)}"
            val resolvedShowDir = showDir.ifEmpty { parentDir }.ifEmpty { "/" }
            val showDetails = buildSmbDetailsJson(
                host = cleanHost,
                path = resolvedShowDir,
                share = resolvedShare,
                domain = domain,
                username = username
            )
            val show = Media(
                id = showId,
                title = showTitle,
                year = year,
                type = MediaType.TV,
                path = showId,
                fullPath = resolvedShowDir,
                detailsJson = showDetails,
                dateAdded = nowIso,
                lastUpdated = nowIso
            )
            val epId = "smb://$cleanHost$normalizedPath"
            val episode = Episode(
                id = epId,
                showId = showId,
                seasonNumber = effectiveEpisode.season,
                episodeNumber = effectiveEpisode.episode,
                title = "第 ${effectiveEpisode.episode} 集",
                path = epId,
                fullPath = normalizedPath,
                dateAdded = nowIso
            )
            return LibraryEntry(media = show, episodes = listOf(episode))
        }

        val usableParent = if (parentName == resolvedShare) "" else parentName
        val movieTitle = cleanTitle(stem).ifEmpty { fileName }
        val year = extractYear(stem).ifEmpty { extractYear(usableParent) }
        val movieId = "smb://$cleanHost$normalizedPath"
        val movieDetails = buildSmbDetailsJson(
            host = cleanHost,
            path = normalizedPath,
            share = resolvedShare,
            domain = domain,
            username = username
        )
        val movie = Media(
            id = movieId,
            title = movieTitle,
            year = year,
            type = MediaType.MOVIE,
            path = movieId,
            fullPath = normalizedPath,
            detailsJson = movieDetails,
            dateAdded = nowIso,
            lastUpdated = nowIso
        )
        return LibraryEntry(media = movie, episodes = emptyList())
    }

    private fun buildSmbDetailsJson(
        host: String,
        path: String,
        share: String,
        domain: String,
        username: String
    ): String {
        val sourceObj = buildJsonObject {
            put("kind", "smb")
            put("host", host)
            put("path", path)
            if (share.isNotEmpty()) put("share", share)
            if (domain.isNotEmpty()) put("domain", domain)
            if (username.isNotEmpty()) put("username", username)
        }
        return JsonObject(mapOf("source" to sourceObj)).toString()
    }

    fun webDavId(baseUrl: String, relativePath: String): String {
        val cleanBase = baseUrl.trim().trimEnd('/')
        val cleanRel = PosixPath.normalize(relativePath).trimStart('/')
        return "webdav|$cleanBase|$cleanRel"
    }

    /**
     * 从 WebDAV 文件路径构建媒体库条目。
     */
    fun fromWebDavFile(
        baseUrl: String,
        filePath: String,
        nowEpochMs: Long = System.currentTimeMillis()
    ): LibraryEntry {
        val cleanBase = baseUrl.trim().trimEnd('/')
        val relPath = PosixPath.normalize(filePath).trimStart('/')
        val fileName = PosixPath.basename(relPath)
        val stem = PosixPath.basenameWithoutExtension(relPath)
        val parentDir = PosixPath.dirname(relPath)
        val parentName = PosixPath.basename(parentDir)
        val folderSeason = parseSeasonFolderName(parentName)
        val showDir = if (folderSeason != null) PosixPath.dirname(parentDir) else parentDir
        val showFolderName = PosixPath.basename(showDir)

        val isParentTvContainer = folderSeason != null ||
            (!isDumpOrInboxFolderName(parentName) && parseEpisodeFromName(stem, allowBareNumber = true) != null)
        val parsedEpisode = parseEpisodeFromName(stem, allowBareNumber = folderSeason != null || isParentTvContainer)
        val effectiveEpisode = parsedEpisode?.let {
            if (folderSeason != null && it.season == 1 && folderSeason != 1 &&
                !Regex("""S0*\d|第\s*\d+\s*季|\dx\d""", RegexOption.IGNORE_CASE).containsMatchIn(stem)
            ) {
                it.copy(season = folderSeason)
            } else {
                it
            }
        }

        val nowIso = FilmlyDateCoding.stringFromEpochMs(nowEpochMs)
        val scopeKey = base64UrlNoPad(cleanBase.lowercase())

        if (effectiveEpisode != null) {
            val rawShowTitle = inferShowTitle(stem, showFolderName)
            val showTitle = cleanTitle(rawShowTitle).ifEmpty { stem }
            val year = extractYear(showFolderName).ifEmpty { extractYear(stem) }
            val showId = "tv:webdav:$scopeKey:${tvSlug(showTitle)}"
            val resolvedShowDir = showDir.ifEmpty { parentDir }
            val showSourcePath = if (resolvedShowDir.isEmpty()) "/" else "/$resolvedShowDir"
            val showDetails = buildWebDavDetailsJson(cleanBase, showSourcePath)
            val show = Media(
                id = showId,
                title = showTitle,
                year = year,
                type = MediaType.TV,
                path = showId,
                fullPath = resolvedShowDir,
                detailsJson = showDetails,
                dateAdded = nowIso,
                lastUpdated = nowIso
            )
            val epId = webDavId(cleanBase, relPath)
            val episode = Episode(
                id = epId,
                showId = showId,
                seasonNumber = effectiveEpisode.season,
                episodeNumber = effectiveEpisode.episode,
                title = "第 ${effectiveEpisode.episode} 集",
                path = epId,
                fullPath = relPath,
                dateAdded = nowIso
            )
            return LibraryEntry(media = show, episodes = listOf(episode))
        }

        val movieTitle = cleanTitle(stem).ifEmpty { fileName }
        val year = extractYear(stem).ifEmpty { extractYear(parentName) }
        val movieId = webDavId(cleanBase, relPath)
        val movieDetails = buildWebDavDetailsJson(cleanBase, "/$relPath")
        val movie = Media(
            id = movieId,
            title = movieTitle,
            year = year,
            type = MediaType.MOVIE,
            path = movieId,
            fullPath = relPath,
            detailsJson = movieDetails,
            dateAdded = nowIso,
            lastUpdated = nowIso
        )
        return LibraryEntry(media = movie, episodes = emptyList())
    }

    private fun buildWebDavDetailsJson(baseUrl: String, sourcePath: String): String {
        val sourceObj = buildJsonObject {
            put("kind", "webdav")
            put("base", baseUrl)
            put("path", sourcePath)
        }
        return JsonObject(mapOf("source" to sourceObj)).toString()
    }

    fun openListId(baseUrl: String, relativePath: String): String {
        val cleanBase = baseUrl.trim().trimEnd('/')
        val cleanRel = PosixPath.normalize(relativePath).trimStart('/')
        return "openlist|$cleanBase|$cleanRel"
    }

    /**
     * 从 OpenList 文件路径构建媒体库条目。
     */
    fun fromOpenListFile(
        baseUrl: String,
        filePath: String,
        nowEpochMs: Long = System.currentTimeMillis()
    ): LibraryEntry {
        val cleanBase = baseUrl.trim().trimEnd('/')
        val relPath = PosixPath.normalize(filePath).trimStart('/')
        val fileName = PosixPath.basename(relPath)
        val stem = PosixPath.basenameWithoutExtension(relPath)
        val parentDir = PosixPath.dirname(relPath)
        val parentName = PosixPath.basename(parentDir)
        val folderSeason = parseSeasonFolderName(parentName)
        val showDir = if (folderSeason != null) PosixPath.dirname(parentDir) else parentDir
        val showFolderName = PosixPath.basename(showDir)

        val isParentTvContainer = folderSeason != null ||
            (!isDumpOrInboxFolderName(parentName) && parseEpisodeFromName(stem, allowBareNumber = true) != null)
        val parsedEpisode = parseEpisodeFromName(stem, allowBareNumber = folderSeason != null || isParentTvContainer)
        val effectiveEpisode = parsedEpisode?.let {
            if (folderSeason != null && it.season == 1 && folderSeason != 1 &&
                !Regex("""S0*\d|第\s*\d+\s*季|\dx\d""", RegexOption.IGNORE_CASE).containsMatchIn(stem)
            ) {
                it.copy(season = folderSeason)
            } else {
                it
            }
        }

        val nowIso = FilmlyDateCoding.stringFromEpochMs(nowEpochMs)
        val scopeKey = base64UrlNoPad(cleanBase.lowercase())

        if (effectiveEpisode != null) {
            val rawShowTitle = inferShowTitle(stem, showFolderName)
            val showTitle = cleanTitle(rawShowTitle).ifEmpty { stem }
            val year = extractYear(showFolderName).ifEmpty { extractYear(stem) }
            val showId = "tv:openlist:$scopeKey:${tvSlug(showTitle)}"
            val resolvedShowDir = showDir.ifEmpty { parentDir }
            val showSourcePath = if (resolvedShowDir.isEmpty()) "/" else "/$resolvedShowDir"
            val showDetails = buildOpenListDetailsJson(cleanBase, showSourcePath)
            val show = Media(
                id = showId,
                title = showTitle,
                year = year,
                type = MediaType.TV,
                path = showId,
                fullPath = resolvedShowDir,
                detailsJson = showDetails,
                dateAdded = nowIso,
                lastUpdated = nowIso
            )
            val epId = openListId(cleanBase, relPath)
            val episode = Episode(
                id = epId,
                showId = showId,
                seasonNumber = effectiveEpisode.season,
                episodeNumber = effectiveEpisode.episode,
                title = "第 ${effectiveEpisode.episode} 集",
                path = epId,
                fullPath = relPath,
                dateAdded = nowIso
            )
            return LibraryEntry(media = show, episodes = listOf(episode))
        }

        val movieTitle = cleanTitle(stem).ifEmpty { fileName }
        val year = extractYear(stem).ifEmpty { extractYear(parentName) }
        val movieId = openListId(cleanBase, relPath)
        val movieDetails = buildOpenListDetailsJson(cleanBase, "/$relPath")
        val movie = Media(
            id = movieId,
            title = movieTitle,
            year = year,
            type = MediaType.MOVIE,
            path = movieId,
            fullPath = relPath,
            detailsJson = movieDetails,
            dateAdded = nowIso,
            lastUpdated = nowIso
        )
        return LibraryEntry(media = movie, episodes = emptyList())
    }

    private fun buildOpenListDetailsJson(baseUrl: String, sourcePath: String): String {
        val sourceObj = buildJsonObject {
            put("kind", "openlist")
            put("base", baseUrl)
            put("path", sourcePath)
        }
        return JsonObject(mapOf("source" to sourceObj)).toString()
    }

    /**
     * 从 Emby 电影或剧集项目构建媒体实体。
     */
    fun fromEmbyMovieOrShow(
        baseUrl: String,
        itemId: String,
        name: String,
        isSeries: Boolean,
        overview: String? = null,
        year: Int? = null,
        rating: Double? = null,
        posterUrl: String? = null,
        backdropUrl: String? = null,
        nowEpochMs: Long = System.currentTimeMillis()
    ): Media {
        val cleanBase = baseUrl.trim().trimEnd('/')
        val mediaId = "emby|$cleanBase|$itemId"
        val nowIso = FilmlyDateCoding.stringFromEpochMs(nowEpochMs)
        val details = buildJsonObject {
            put("source", buildJsonObject {
                put("kind", "emby")
                put("base", cleanBase)
                put("itemId", itemId)
            })
            if (!overview.isNullOrBlank()) put("overview", overview)
            if (!backdropUrl.isNullOrBlank()) put("backdropPath", backdropUrl)
        }.toString()
        return Media(
            id = mediaId,
            title = name.ifBlank { itemId },
            year = year?.toString().orEmpty(),
            type = if (isSeries) MediaType.TV else MediaType.MOVIE,
            path = mediaId,
            fullPath = itemId,
            posterPath = posterUrl?.takeIf { it.isNotBlank() },
            rating = rating?.let { String.format(java.util.Locale.ROOT, "%.1f", it) },
            detailsJson = details,
            overview = overview?.takeIf { it.isNotBlank() },
            backdropPath = backdropUrl?.takeIf { it.isNotBlank() },
            dateAdded = nowIso,
            lastUpdated = nowIso
        )
    }

    /**
     * 从 Emby 剧集条目构建单集实体。
     */
    fun fromEmbyEpisode(
        showId: String,
        itemId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String,
        nowEpochMs: Long = System.currentTimeMillis()
    ): Episode {
        val nowIso = FilmlyDateCoding.stringFromEpochMs(nowEpochMs)
        return Episode(
            id = "emby-ep|$itemId",
            showId = showId,
            seasonNumber = seasonNumber.coerceAtLeast(0),
            episodeNumber = episodeNumber.coerceAtLeast(1),
            title = title.ifBlank { "第 $episodeNumber 集" },
            path = itemId,
            fullPath = itemId,
            dateAdded = nowIso
        )
    }
}
