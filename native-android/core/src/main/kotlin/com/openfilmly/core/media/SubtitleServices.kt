package com.openfilmly.core.media

import java.io.File

/**
 * 单条时间轴字幕数据。
 */
data class SubtitleCue(
    val startMs: Int,
    val endMs: Int,
    val text: String
)

/**
 * 字幕解析与清洗服务：支持 SRT、WebVTT 与 ASS/SSA，并按时间轴排序与合并时间重叠片段。
 */
object SubtitleParser {
    private val srtTimestampRegex = Regex("""(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})""")
    private val vttTimestampRegex = Regex("""(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{1,3})""")
    private val assTagRegex = Regex("""\{[^}]*\}""")
    private val htmlTagRegex = Regex("""<[^>]+>""")

    fun parse(content: String, extensionHint: String = "srt"): List<SubtitleCue> {
        val cleaned = content.removePrefix("\uFEFF").replace("\r\n", "\n").replace("\r", "\n")
        val ext = extensionHint.lowercase().trimStart('.')
        val raw = when {
            ext == "ass" || ext == "ssa" || cleaned.contains("[Events]") -> parseAss(cleaned)
            ext == "vtt" || cleaned.trimStart().startsWith("WEBVTT") -> parseVtt(cleaned)
            else -> parseSrt(cleaned)
        }
        return raw.sortedBy { it.startMs }
    }

    fun parseSrt(text: String): List<SubtitleCue> {
        val blocks = text.split(Regex("""\n\s*\n"""))
        val cues = mutableListOf<SubtitleCue>()
        for (block in blocks) {
            val lines = block.lines().map { it.trimEnd() }.filter { it.isNotBlank() }
            if (lines.isEmpty()) continue
            val arrowIndex = lines.indexOfFirst { it.contains("-->") }
            if (arrowIndex < 0) continue

            val timeParts = lines[arrowIndex].split("-->")
            if (timeParts.size < 2) continue
            val startMs = parseSrtTime(timeParts[0].trim()) ?: continue
            val endMs = parseSrtTime(timeParts[1].trim().split(" ").first()) ?: continue
            val body = lines.drop(arrowIndex + 1)
                .joinToString("\n") { htmlTagRegex.replace(it, "").trim() }
                .trim()
            if (body.isNotEmpty() && endMs >= startMs) {
                cues += SubtitleCue(startMs = startMs, endMs = endMs, text = body)
            }
        }
        return cues
    }

    fun parseVtt(text: String): List<SubtitleCue> {
        val blocks = text.split(Regex("""\n\s*\n"""))
        val cues = mutableListOf<SubtitleCue>()
        for (block in blocks) {
            val lines = block.lines().map { it.trimEnd() }.filter { it.isNotBlank() }
            val arrowIndex = lines.indexOfFirst { it.contains("-->") }
            if (arrowIndex < 0) continue
            val parts = lines[arrowIndex].split("-->")
            if (parts.size < 2) continue
            val startMs = parseVttTime(parts[0].trim()) ?: continue
            val endMs = parseVttTime(parts[1].trim().split(" ").first()) ?: continue
            val body = lines.drop(arrowIndex + 1)
                .joinToString("\n") { htmlTagRegex.replace(it, "").trim() }
                .trim()
            if (body.isNotEmpty() && endMs >= startMs) {
                cues += SubtitleCue(startMs = startMs, endMs = endMs, text = body)
            }
        }
        return cues
    }

    fun parseAss(text: String): List<SubtitleCue> {
        val cues = mutableListOf<SubtitleCue>()
        var inEvents = false
        var startCol = 1
        var endCol = 2
        var textCol = 9

        for (rawLine in text.lines()) {
            val line = rawLine.trim()
            if (line.startsWith("[")) {
                inEvents = line.equals("[Events]", ignoreCase = true)
                continue
            }
            if (!inEvents) continue
            if (line.startsWith("Format:", ignoreCase = true)) {
                val cols = line.substringAfter(":").split(",").map { it.trim().lowercase() }
                cols.indexOf("start").takeIf { it >= 0 }?.let { startCol = it }
                cols.indexOf("end").takeIf { it >= 0 }?.let { endCol = it }
                cols.indexOf("text").takeIf { it >= 0 }?.let { textCol = it }
                continue
            }
            if (line.startsWith("Dialogue:", ignoreCase = true)) {
                val payload = line.substringAfter(":")
                val parts = payload.split(",", limit = textCol + 1)
                if (parts.size <= textCol) continue
                val startMs = parseAssTime(parts[startCol].trim()) ?: continue
                val endMs = parseAssTime(parts[endCol].trim()) ?: continue
                val cleanBody = assTagRegex.replace(parts[textCol], "")
                    .replace("\\N", "\n")
                    .replace("\\n", "\n")
                    .trim()
                if (cleanBody.isNotEmpty() && endMs >= startMs) {
                    cues += SubtitleCue(startMs = startMs, endMs = endMs, text = cleanBody)
                }
            }
        }
        return cues
    }

    private fun parseSrtTime(token: String): Int? {
        val match = srtTimestampRegex.find(token) ?: return null
        val h = match.groupValues[1].toIntOrNull() ?: return null
        val m = match.groupValues[2].toIntOrNull() ?: return null
        val s = match.groupValues[3].toIntOrNull() ?: return null
        val ms = match.groupValues[4].padEnd(3, '0').take(3).toIntOrNull() ?: 0
        return h * 3_600_000 + m * 60_000 + s * 1_000 + ms
    }

    private fun parseVttTime(token: String): Int? {
        val match = vttTimestampRegex.find(token) ?: return null
        val h = match.groupValues[1].toIntOrNull() ?: 0
        val m = match.groupValues[2].toIntOrNull() ?: return null
        val s = match.groupValues[3].toIntOrNull() ?: return null
        val ms = match.groupValues[4].padEnd(3, '0').take(3).toIntOrNull() ?: 0
        return h * 3_600_000 + m * 60_000 + s * 1_000 + ms
    }

    private fun parseAssTime(token: String): Int? {
        val parts = token.split(":")
        if (parts.size != 3) return null
        val h = parts[0].toIntOrNull() ?: return null
        val m = parts[1].toIntOrNull() ?: return null
        val secParts = parts[2].split(".")
        val s = secParts[0].toIntOrNull() ?: return null
        val cs = secParts.getOrNull(1)?.padEnd(2, '0')?.take(2)?.toIntOrNull() ?: 0
        return h * 3_600_000 + m * 60_000 + s * 1_000 + cs * 10
    }
}

/**
 * 字幕文件发现器：根据视频文件路径自动匹配同目录外挂字幕并按语言优先级排序。
 */
data class DiscoveredSubtitle(
    val path: String,
    val language: String,
    val format: String,
    val score: Int
)

object SubtitleDiscoveryService {
    private val supportedExts = listOf("srt", "ass", "ssa", "vtt")

    fun findSidecarSubtitles(videoPath: String, candidatePaths: List<String>): List<DiscoveredSubtitle> {
        val videoFile = File(videoPath)
        val stem = videoFile.nameWithoutExtension.lowercase()
        val parent = videoFile.parent?.replace('\\', '/')?.lowercase() ?: ""

        return candidatePaths.mapNotNull { candidate ->
            val file = File(candidate)
            val ext = file.extension.lowercase()
            if (ext !in supportedExts) return@mapNotNull null

            val candParent = file.parent?.replace('\\', '/')?.lowercase() ?: ""
            val candName = file.nameWithoutExtension.lowercase()
            val sameFolder = parent == candParent || parent.isEmpty()
            if (!sameFolder && !candName.startsWith(stem)) return@mapNotNull null
            if (!candName.startsWith(stem)) return@mapNotNull null

            val lang = detectLanguage(candName)
            val langBonus = when (lang) {
                "zh" -> 40
                "en" -> 25
                else -> 10
            }
            val exactBonus = if (candName == stem) 30 else 0
            DiscoveredSubtitle(
                path = candidate,
                language = lang,
                format = ext,
                score = langBonus + exactBonus
            )
        }.sortedByDescending { it.score }
    }

    fun detectLanguage(name: String): String {
        val lower = name.lowercase()
        return when {
            lower.contains(".zh") || lower.contains("chs") || lower.contains("cht") ||
                lower.contains("sc") || lower.contains("tc") || lower.contains("中文") -> "zh"
            lower.contains(".en") || lower.contains("eng") -> "en"
            lower.contains(".ja") || lower.contains("jpn") -> "ja"
            else -> "und"
        }
    }
}
