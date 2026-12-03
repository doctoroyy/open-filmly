package com.openfilmly.core.media

import com.openfilmly.core.models.MediaType

/**
 * 媒体文件名清洗与剧集季数/集数提取器。
 * 识别常见 PT/字幕组命名规则（分辨率、编码、压制组、S01E02、第03集、年份等），提取干净作品标题。
 */
data class ParsedMediaFilename(
    val title: String,
    val year: String = "",
    val seasonNumber: Int? = null,
    val episodeNumber: Int? = null,
    val inferredType: MediaType = MediaType.UNKNOWN,
    val isExtraOrSample: Boolean = false
)

object TitleCleanup {
    private val videoExtensions = setOf(
        "mp4", "mkv", "avi", "mov", "wmv", "flv", "webm", "m4v", "ts", "m2ts", "rmvb", "iso"
    )

    private val subtitleExtensions = setOf("srt", "ass", "ssa", "vtt")

    private val seasonEpisodeRegex = Regex(
        """(?i)(?:^|[\s._\-\[\(])S(\d{1,2})\s*[-_.]?\s*E(\d{1,4})(?:E\d{1,4})?(?:$|[\s._\-\]\)])"""
    )
    private val xEpisodeRegex = Regex(
        """(?i)(?:^|[\s._\-\[\(])(\d{1,2})x(\d{1,4})(?:$|[\s._\-\]\)])"""
    )
    private val chineseEpisodeRegex = Regex(
        """(?i)第\s*(\d{1,4})\s*[集话話]"""
    )
    private val seasonOnlyRegex = Regex(
        """(?i)(?:第\s*(\d{1,2})\s*季|Season\s*(\d{1,2})|S(\d{1,2})(?=[\s._\-\]\)]|$))"""
    )
    private val trailingEpisodeRegex = Regex(
        """(?i)(?:^|[\s._\-\[])EP?(\d{1,4})(?:[\s._\-\]]|$)"""
    )
    private val yearRegex = Regex("""(?<!\d)(19\d{2}|20\d{2})(?!\d)""")
    private val sampleOrExtraRegex = Regex(
        """(?i)(?:^|[\s._\-\[\(])(sample|trailer|teaser|preview|bonus|featurette|nced|ncop|menu)(?:$|[\s._\-\]\)])"""
    )
    private val bracketTagRegex = Regex("""\[[^\]]*\]|\([^\)]*\)|【[^】]*】""")
    private val noiseTokensRegex = Regex(
        """(?i)\b(2160p|1080p|720p|480p|4k|uhd|hdr10\+?|hdr|dolby|dovi|dv|sdr|bluray|blu-ray|bdrip|remux|web-dl|webdl|webrip|hdtv|dvdrip|x264|x265|h264|h265|hevc|av1|aac|ac3|eac3|dts-hd|dts|truehd|atmos|flac|10bit|8bit|proper|repack|internal|subbed|dubbed|chs|cht|eng|multi|dual|mp4|mkv|avi|ts)\b.*"""
    )

    fun isVideoFile(pathOrName: String): Boolean {
        val ext = pathOrName.substringAfterLast('.', "").lowercase()
        return ext in videoExtensions
    }

    fun isSubtitleFile(pathOrName: String): Boolean {
        val ext = pathOrName.substringAfterLast('.', "").lowercase()
        return ext in subtitleExtensions
    }

    fun parse(rawPathOrFilename: String, parentFolderName: String? = null): ParsedMediaFilename {
        val fileName = rawPathOrFilename.substringAfterLast('/').substringAfterLast('\\')
        val stem = fileName.substringBeforeLast('.')
        val normalized = stem.replace('.', ' ').replace('_', ' ').trim()

        val isSample = sampleOrExtraRegex.containsMatchIn(normalized)

        var season: Int? = null
        var episode: Int? = null
        var cutIndex = normalized.length

        seasonEpisodeRegex.find(normalized)?.let { m ->
            season = m.groupValues[1].toIntOrNull()
            episode = m.groupValues[2].toIntOrNull()
            cutIndex = minOf(cutIndex, m.range.first)
        } ?: xEpisodeRegex.find(normalized)?.let { m ->
            season = m.groupValues[1].toIntOrNull()
            episode = m.groupValues[2].toIntOrNull()
            cutIndex = minOf(cutIndex, m.range.first)
        } ?: chineseEpisodeRegex.find(normalized)?.let { m ->
            season = 1
            episode = m.groupValues[1].toIntOrNull()
            cutIndex = minOf(cutIndex, m.range.first)
        } ?: trailingEpisodeRegex.find(normalized)?.let { m ->
            val candidateEp = m.groupValues[1].toIntOrNull()
            if (candidateEp != null && candidateEp !in 1900..2099 && candidateEp != 1080 && candidateEp != 720 && candidateEp != 2160) {
                season = 1
                episode = candidateEp
                cutIndex = minOf(cutIndex, m.range.first)
            }
        }

        if (season == null && !parentFolderName.isNullOrBlank()) {
            seasonOnlyRegex.find(parentFolderName)?.let { m ->
                season = m.groupValues.drop(1).firstOrNull { it.isNotBlank() }?.toIntOrNull()
            }
        }

        var workingTitle = normalized.substring(0, cutIndex).trim()

        var year = ""
        val yearMatch = yearRegex.findAll(workingTitle).lastOrNull()
        if (yearMatch != null) {
            year = yearMatch.groupValues[1]
            // 若年份出现在标题末尾或括号内，截取其前部作为标题
            if (yearMatch.range.first > 0) {
                workingTitle = workingTitle.substring(0, yearMatch.range.first).trim()
            }
        } else {
            yearRegex.find(normalized)?.let { year = it.groupValues[1] }
        }

        workingTitle = workingTitle
            .let { noiseTokensRegex.replace(it, "") }
            .let { bracketTagRegex.replace(it, " ") }
            .replace(Regex("""[\s._\-]+"""), " ")
            .trim(' ', '-', '_', '.', '(', ')', '[', ']')

        if (workingTitle.isBlank() && !parentFolderName.isNullOrBlank()) {
            workingTitle = cleanShowFolderTitle(parentFolderName)
        }
        if (workingTitle.isBlank()) {
            workingTitle = stem.replace('.', ' ').replace('_', ' ').trim()
        }

        val inferredType = if (episode != null) MediaType.TV else MediaType.MOVIE

        return ParsedMediaFilename(
            title = workingTitle,
            year = year,
            seasonNumber = season,
            episodeNumber = episode,
            inferredType = inferredType,
            isExtraOrSample = isSample
        )
    }

    fun cleanShowFolderTitle(folderName: String): String {
        val cleaned = folderName
            .replace('.', ' ')
            .replace('_', ' ')
            .let { seasonOnlyRegex.replace(it, "") }
            .let { bracketTagRegex.replace(it, " ") }
            .let { yearRegex.replace(it, " ") }
            .let { noiseTokensRegex.replace(it, "") }
            .replace(Regex("""\s+"""), " ")
            .trim(' ', '-', '_')
        return if (cleaned.isNotBlank()) cleaned else folderName.trim()
    }

    private val dirtyTitleDetectorRegex = Regex(
        """(?i)\b(2160p|1080p|720p|480p|4k|uhd|bluray|blu-ray|bdrip|remux|web-?dl|webrip|hdtv|dvdrip|x264|x265|h264|h265|hevc|av1|aac|ac3|eac3|dts-?hd|truehd|atmos|flac|10bit|8bit|hdr10\+?)\b"""
    )

    /** 仅当片名中带有明显压制/分辨率发布噪音时提炼干净片名，否则原样返回。 */
    fun cleanDisplayTitle(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return trimmed
        if (!dirtyTitleDetectorRegex.containsMatchIn(trimmed)) return trimmed
        val parsed = parse(trimmed).title.trim()
        return if (parsed.isNotEmpty()) parsed else trimmed
    }
}
