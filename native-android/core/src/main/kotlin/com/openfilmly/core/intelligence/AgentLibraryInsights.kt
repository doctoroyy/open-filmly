package com.openfilmly.core.intelligence

import com.openfilmly.core.agent.AgentJson
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.models.EmbeddingItem
import com.openfilmly.core.models.IntelligenceAsset
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaTechnicalProfile
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.WatchEventKind
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.net.URI
import java.net.URLDecoder
import java.util.Locale

// ─────────────────────────────────────────────────────────────────────────────
// Filmly Agent 工具依赖的只读媒体库洞察：命名建议、健康体检、观看记忆摘要、AI 索引评估。
// 移植自 Flutter `media_naming_service.dart` / `library_health_service.dart` /
// `personal_memory_service.dart` / `library_intelligence_indexer.dart`，
// 结构与 Swift `Intelligence/AgentLibraryInsights.swift` 对齐。
// ─────────────────────────────────────────────────────────────────────────────

// MARK: - 路径辅助

object AgentMediaPath {
    private val schemeRegex = Regex("""^[A-Za-z][A-Za-z0-9+.\-]*:""")

    /** 优先 `fullPath`，否则 `path`（均去除首尾空白）。 */
    fun source(media: Media): String {
        val full = media.fullPath?.trim().orEmpty()
        return full.ifEmpty { media.path.trim() }
    }

    /** 本机可直接访问的文件路径；网络来源（smb / webdav / emby / http / content …）返回 null。 */
    fun localPath(media: Media): String? {
        val raw = source(media)
        if (raw.isEmpty()) return null
        if (raw.lowercase().startsWith("file://")) {
            return runCatching { URI(raw).path }.getOrNull()?.takeIf { it.isNotEmpty() }
                ?: raw.substring("file://".length)
        }
        if (schemeRegex.containsMatchIn(raw)) return null
        return raw
    }

    fun basename(path: String): String {
        val trimmed = path.trimEnd('/')
        return trimmed.substringAfterLast('/')
    }

    fun stem(path: String): String {
        val name = basename(path)
        val dot = name.lastIndexOf('.')
        return if (dot > 0) name.substring(0, dot) else name
    }

    fun dirname(path: String): String {
        val trimmed = path.trimEnd('/')
        val index = trimmed.lastIndexOf('/')
        return when {
            index < 0 -> ""
            index == 0 -> "/"
            else -> trimmed.substring(0, index)
        }
    }

    /** 含前导点的小写扩展名（对应 Dart `p.extension`）。 */
    fun dottedExtension(path: String): String {
        val name = basename(path)
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return ""
        return "." + name.substring(dot + 1).lowercase()
    }
}

// MARK: - 字幕旁车发现（对应 Flutter / Swift `ExternalSubtitleFinder`）

object AgentSidecarSubtitles {
    val supportedExtensions: Set<String> = setOf("srt", "ass", "ssa", "vtt", "sub")

    /** 本地视频同目录下、与视频同名（或 `同名.语言`）的文本字幕文件路径。 */
    fun findForLocalVideo(localPath: String): List<String> {
        val video = File(localPath)
        if (!video.exists()) return emptyList()
        val siblings = video.parentFile?.listFiles()?.filter { it.isFile && !it.name.startsWith(".") }
            ?: return emptyList()
        return findAmongSiblings(video.path, siblings.map { it.path })
    }

    fun findAmongSiblings(mediaPath: String, siblingPaths: List<String>): List<String> {
        val stem = AgentMediaPath.stem(mediaPath).lowercase()
        if (stem.isEmpty()) return emptyList()
        return siblingPaths.filter { sibling ->
            val ext = AgentMediaPath.dottedExtension(sibling).removePrefix(".")
            if (ext !in supportedExtensions) return@filter false
            val lower = AgentMediaPath.basename(sibling).lowercase()
            val nameStem = AgentMediaPath.stem(sibling).lowercase()
            nameStem == stem || lower.startsWith("$stem.")
        }.sorted()
    }
}

// MARK: - 命名规范建议（移植自 Flutter `media_naming_service.dart`）

/**
 * 只读命名建议：仅用于诊断与审批预览，绝不改名。
 * `blocked` 表示元数据身份太弱，不能作为文件名来源。
 */
data class MediaNamingProposal(
    val mediaId: String,
    val title: String,
    val currentName: String,
    val proposedName: String,
    val ruleId: String,
    val confidence: Double,
    val evidence: String,
    val blocked: Boolean,
    val blockReason: String,
    val collisionRisk: Boolean,
    val sidecars: List<String>,
) {
    val needsRename: Boolean
        get() = !blocked && currentName.isNotEmpty() && proposedName.isNotEmpty() && currentName != proposedName

    fun toJson(): JsonObject {
        val json = LinkedHashMap<String, Any?>()
        json["id"] = mediaId
        json["title"] = title
        json["currentName"] = currentName
        json["proposedName"] = proposedName
        json["ruleId"] = ruleId
        json["confidence"] = confidence
        json["evidence"] = evidence
        json["blocked"] = blocked
        json["collisionRisk"] = collisionRisk
        json["status"] = if (blocked) "blocked" else if (needsRename) "needsRename" else "ok"
        if (blockReason.isNotEmpty()) json["blockReason"] = blockReason
        if (sidecars.isNotEmpty()) json["sidecars"] = sidecars
        return AgentJson.wrap(json) as JsonObject
    }

    internal fun withCollision(): MediaNamingProposal =
        copy(evidence = "$evidence · 批量内目标名冲突", collisionRisk = true)
}

/**
 * 为电影与剧集生成仅供审核的文件名建议。
 *
 * 规则：
 * - 带年份的电影 → `Title (Year).ext`
 * - 带 SxxEyy 的剧集 → `Show - SxxEyy.ext`
 * - 发布组 / 画质标记只作为证据保留，绝不进入建议文件名
 * - 身份缺失或有歧义时拦截建议，而不是猜测
 */
object MediaNamingAdvisor {
    private val episodeToken = Regex(
        """(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^a-z0-9]|$)""",
        RegexOption.IGNORE_CASE
    )
    private val chineseEpisodeToken = Regex("""第?\s*(\d{1,2})\s*季.*?第?\s*(\d{1,3})\s*集""")
    private val releaseNoise = Regex(
        """\b(?:1080p|2160p|720p|480p|4k|uhd|hdr10\+|hdr10|hdr|dv|web-?dl|webrip|bluray|blu-?ray|remux|x264|x265|h\.?264|h\.?265|hevc|aac|dts|atmos|proper|repack|extended|theatrical)\b|[._\-](?:chn|chs|cht|eng|jpn)""",
        RegexOption.IGNORE_CASE
    )
    private val showStemSuffix = Regex(
        """[\s._\-]*(?:s\d{1,2}e\d{1,3}|第?\s*\d+\s*季.*?第?\s*\d+\s*集)\s*$""",
        RegexOption.IGNORE_CASE
    )
    private val illegalStemChars = Regex("""[<>:"/\\|?*\x00-\x1f]""")
    private val whitespaceRun = Regex("""\s+""")
    private val reservedStem = Regex("""^(con|prn|aux|nul|com\d|lpt\d)$""", RegexOption.IGNORE_CASE)
    private val leadingSeparators = Regex("""^[._\-]+""")

    data class EpisodeIdentity(val season: Int, val episode: Int, val label: String)

    /**
     * 针对当前文件系统的稳定观察指纹：媒体 ID、来源路径、当前 / 建议文件名，
     * 以及本地可达文件的大小与修改时间。确认与执行阶段会重新计算并拒绝已变化的条目。
     */
    fun fingerprint(media: Media, proposal: MediaNamingProposal): String {
        val source = AgentMediaPath.source(media)
        var size = -1L
        var mtime = -1L
        if (source.isNotEmpty() && !source.contains("://") && !source.startsWith("smb:")) {
            val file = File(source)
            if (file.exists()) {
                size = file.length()
                mtime = file.lastModified()
            }
        }
        return listOf(
            media.id,
            source,
            proposal.currentName,
            proposal.proposedName,
            size.toString(),
            mtime.toString(),
        ).joinToString("\u001f")
    }

    fun propose(media: Media): MediaNamingProposal {
        val source = AgentMediaPath.source(media)
        val currentName = if (source.isEmpty()) "" else AgentMediaPath.basename(source)
        val ext = if (currentName.isEmpty()) "" else AgentMediaPath.dottedExtension(currentName)
        val sidecars = relatedSidecarLabels(source)
        val episode = episodeIdentity(media)

        if (media.type == MediaType.TV || episode != null) {
            return proposeEpisode(media, currentName, ext, episode, sidecars)
        }
        return proposeMovie(media, currentName, ext, sidecars)
    }

    fun scan(items: List<Media>, limit: Int = 48): List<MediaNamingProposal> {
        val proposals = ArrayList<MediaNamingProposal>()
        val proposedCounts = HashMap<String, Int>()
        for (item in items) {
            val proposal = propose(item)
            if (!proposal.needsRename && !proposal.blocked) continue
            proposals += proposal
            if (proposal.proposedName.isNotEmpty()) {
                proposedCounts[proposal.proposedName] = (proposedCounts[proposal.proposedName] ?: 0) + 1
            }
        }

        val flagged = proposals.map { item ->
            val collisions = proposedCounts[item.proposedName] ?: 0
            if (collisions <= 1 || item.blocked) item else item.withCollision()
        }

        fun rank(item: MediaNamingProposal): Int = when {
            item.blocked -> 2
            item.collisionRisk -> 1
            else -> 0
        }
        // sortedWith 是稳定排序：同级保持原始顺序。
        return flagged
            .sortedWith(compareBy<MediaNamingProposal> { rank(it) }.thenBy { it.title.lowercase() })
            .take(maxOf(0, limit))
    }

    private fun blockedProposal(
        media: Media,
        currentName: String,
        ruleId: String,
        confidence: Double,
        evidence: String,
        blockReason: String,
        sidecars: List<String>,
    ) = MediaNamingProposal(
        mediaId = media.id,
        title = media.title,
        currentName = currentName,
        proposedName = "",
        ruleId = ruleId,
        confidence = confidence,
        evidence = evidence,
        blocked = true,
        blockReason = blockReason,
        collisionRisk = false,
        sidecars = sidecars,
    )

    private fun proposeMovie(
        media: Media,
        currentName: String,
        ext: String,
        sidecars: List<String>,
    ): MediaNamingProposal {
        val title = media.title.trim()
        val year = media.year.trim()
        val hasIdentity = media.tmdbId != null || year.isNotEmpty()

        if (title.isEmpty()) {
            return blockedProposal(media, currentName, "movie.title_year", 0.0, "缺少可用标题", "missingTitle", sidecars)
        }
        if (!hasIdentity) {
            return blockedProposal(
                media, currentName, "movie.title_year", 0.2,
                "未匹配元数据身份，拒绝用猜测标题改名", "missingIdentity", sidecars
            )
        }

        val safeTitle = sanitizeStem(title)
        val proposedStem = if (year.isEmpty()) safeTitle else "$safeTitle ($year)"
        val proposedName = if (ext.isEmpty()) proposedStem else "$proposedStem$ext"
        val releaseBits = releaseTokens(AgentMediaPath.stem(currentName))

        val evidence = mutableListOf("规则 Title (Year)")
        if (media.tmdbId != null) evidence += "已匹配 TMDB"
        if (year.isNotEmpty()) evidence += "年份 $year"
        if (releaseBits.isNotEmpty()) evidence += "保留证据: $releaseBits"
        if (sidecars.isNotEmpty()) evidence += "关联旁车 ${sidecars.size}"

        return MediaNamingProposal(
            mediaId = media.id,
            title = media.title,
            currentName = currentName,
            proposedName = proposedName,
            ruleId = "movie.title_year",
            confidence = if (media.tmdbId != null) (if (year.isEmpty()) 0.78 else 0.92) else 0.62,
            evidence = evidence.joinToString(" · "),
            blocked = false,
            blockReason = "",
            collisionRisk = false,
            sidecars = sidecars,
        )
    }

    private fun proposeEpisode(
        media: Media,
        currentName: String,
        ext: String,
        episode: EpisodeIdentity?,
        sidecars: List<String>,
    ): MediaNamingProposal {
        val title = media.title.trim()
        if (title.isEmpty() || episode == null) {
            return blockedProposal(
                media, currentName, "tv.show_sxxexx", 0.15,
                "缺少剧集 SxxEyy 身份，拒绝猜测集号", "missingEpisodeIdentity", sidecars
            )
        }
        if (media.tmdbId == null && media.year.trim().isEmpty()) {
            return blockedProposal(
                media, currentName, "tv.show_sxxexx", 0.25,
                "未匹配剧集元数据，拒绝把不确定标题写入文件名", "missingIdentity", sidecars
            )
        }

        val show = sanitizeStem(showStemSuffix.replace(title, "").trim())
        val proposedStem = "$show - ${episode.label}"
        val proposedName = if (ext.isEmpty()) proposedStem else "$proposedStem$ext"
        val releaseBits = releaseTokens(AgentMediaPath.stem(currentName))

        val evidence = mutableListOf("规则 Show - SxxEyy", episode.label)
        if (media.tmdbId != null) evidence += "已匹配 TMDB"
        if (releaseBits.isNotEmpty()) evidence += "保留证据: $releaseBits"
        if (sidecars.isNotEmpty()) evidence += "关联旁车 ${sidecars.size}"

        return MediaNamingProposal(
            mediaId = media.id,
            title = media.title,
            currentName = currentName,
            proposedName = proposedName,
            ruleId = "tv.show_sxxexx",
            confidence = if (media.tmdbId != null) 0.9 else 0.65,
            evidence = evidence.joinToString(" · "),
            blocked = false,
            blockReason = "",
            collisionRisk = false,
            sidecars = sidecars,
        )
    }

    fun episodeIdentity(media: Media): EpisodeIdentity? {
        val value = "${media.title} ${media.path} ${media.fullPath.orEmpty()}"
        val match = episodeToken.find(value) ?: chineseEpisodeToken.find(value) ?: return null
        val season = match.groupValues.getOrNull(1)?.toIntOrNull() ?: return null
        val episode = match.groupValues.getOrNull(2)?.toIntOrNull() ?: return null
        return EpisodeIdentity(season, episode, String.format(Locale.ROOT, "S%02dE%02d", season, episode))
    }

    private fun sanitizeStem(value: String): String {
        var stem = illegalStemChars.replace(value, " ")
        stem = whitespaceRun.replace(stem, " ").trim()
        if (stem.isEmpty()) stem = "Untitled"
        if (reservedStem.matches(stem)) stem = "_$stem"
        return stem
    }

    private fun releaseTokens(stem: String): String {
        val seen = HashSet<String>()
        val ordered = ArrayList<String>()
        for (match in releaseNoise.findAll(stem)) {
            val token = leadingSeparators.replace(match.value, "")
            if (token.isEmpty() || !seen.add(token)) continue
            ordered += token
            if (ordered.size == 4) break
        }
        return ordered.joinToString(" ")
    }

    /** 标注视频旁的关联旁车类型；不做任何文件系统写入。 */
    private fun relatedSidecarLabels(sourcePath: String): List<String> {
        if (sourcePath.isEmpty() || sourcePath.contains("://") || sourcePath.startsWith("smb:")) return emptyList()
        val names = runCatching { File(AgentMediaPath.dirname(sourcePath)).list() }.getOrNull() ?: return emptyList()
        val stem = AgentMediaPath.stem(sourcePath).lowercase()
        val labels = sortedSetOf<String>()
        for (name in names) {
            val lower = name.lowercase()
            if (!lower.startsWith(stem)) continue
            when (AgentMediaPath.dottedExtension(lower)) {
                ".srt", ".vtt", ".ass", ".ssa", ".sub" -> labels += "subtitle"
                ".nfo" -> labels += "nfo"
                ".jpg", ".jpeg", ".png", ".webp" -> labels += "artwork"
                ".sfv", ".md5", ".sha256" -> labels += "checksum"
            }
        }
        return labels.toList()
    }
}

// MARK: - 媒体库只读体检（移植自 Flutter `library_health_service.dart`）

enum class LibraryHealthEvidence(val rawValue: String, val label: String) {
    CONFIRMED("confirmed", "确定问题"),
    CANDIDATE("candidate", "待确认候选"),
    UNAVAILABLE("unavailable", "暂时无法检查"),
}

enum class LibraryHealthCategory(val rawValue: String, val label: String) {
    DUPLICATES("duplicates", "重复媒体"),
    METADATA("metadata", "元数据"),
    SUBTITLES("subtitles", "字幕"),
    QUALITY("quality", "画质"),
    ACCESS("access", "来源可达性"),
}

enum class DuplicateDiagnosis(val rawValue: String, val label: String, val recommendation: String) {
    EXACT_COPY("exactCopy", "相同文件副本", "比较位置和质量后再决定保留项，删除前必须确认"),
    SAME_SOURCE_ALIAS("sameSourceAlias", "同一资源的双入口", "优先移除一个媒体库入口，不要删除实际文件"),
    SCRAPE_MISMATCH("scrapeMismatch", "刮削身份错配", "先重新匹配元数据，禁止进入删除计划"),
    RELATED_EXTRA("relatedExtra", "花絮或短片误归正片", "将花絮或短片拆分为独立条目，不要按重复文件删除"),
    NEEDS_VERIFICATION("needsVerification", "需要补充证据", "恢复来源连接或补齐技术画像后再判断"),
}

data class LibraryHealthFinding(
    val mediaId: String,
    val title: String,
    val category: LibraryHealthCategory,
    val evidence: LibraryHealthEvidence,
    val detail: String,
    val groupId: String? = null,
    val relatedCount: Int = 1,
    val duplicateDiagnosis: DuplicateDiagnosis? = null,
) {
    fun toJson(): JsonObject {
        val json = LinkedHashMap<String, Any?>()
        json["id"] = mediaId
        json["title"] = title
        json["category"] = category.rawValue
        json["categoryLabel"] = category.label
        json["evidence"] = evidence.rawValue
        json["evidenceLabel"] = evidence.label
        json["detail"] = detail
        json["relatedCount"] = relatedCount
        if (groupId != null) json["groupId"] = groupId
        if (duplicateDiagnosis != null) {
            json["duplicateDiagnosis"] = duplicateDiagnosis.rawValue
            json["duplicateDiagnosisLabel"] = duplicateDiagnosis.label
            json["recommendation"] = duplicateDiagnosis.recommendation
        }
        return AgentJson.wrap(json) as JsonObject
    }
}

data class LibraryHealthInspection(
    val totalChecked: Int,
    val findings: List<LibraryHealthFinding>,
    val featuredFindings: List<LibraryHealthFinding>,
    val matchedMetadataCount: Int,
    val unmatchedLikelyMediaCount: Int,
    val unclassifiedMediaCount: Int,
    val indexedMediaCount: Int,
    val indexCheckAvailable: Boolean,
) {
    val confirmedIssueCount: Int get() = findings.count { it.evidence == LibraryHealthEvidence.CONFIRMED }
    val candidateCount: Int get() = findings.count { it.evidence == LibraryHealthEvidence.CANDIDATE }
    val unavailableCheckCount: Int
        get() = findings.count { it.evidence == LibraryHealthEvidence.UNAVAILABLE } + (if (indexCheckAvailable) 0 else 1)
    val affectedMediaCount: Int
        get() = findings.filter { it.evidence != LibraryHealthEvidence.UNAVAILABLE }.map { it.mediaId }.toSet().size

    fun toPayload(): Map<String, Any?> {
        val categoryCounts = LinkedHashMap<String, Int>()
        for (category in LibraryHealthCategory.entries) {
            categoryCounts[category.rawValue] = findings.count { it.category == category }
        }
        return linkedMapOf(
            "totalChecked" to totalChecked,
            "totalFindingCount" to findings.size,
            "affectedMediaCount" to affectedMediaCount,
            "confirmedIssueCount" to confirmedIssueCount,
            "candidateCount" to candidateCount,
            "unavailableCheckCount" to unavailableCheckCount,
            "matchedMetadataCount" to matchedMetadataCount,
            "unmatchedLikelyMediaCount" to unmatchedLikelyMediaCount,
            "unclassifiedMediaCount" to unclassifiedMediaCount,
            "categoryCounts" to categoryCounts,
            "indexCheckAvailable" to indexCheckAvailable,
            "indexStatus" to mapOf("mediaCount" to totalChecked, "indexedMediaCount" to indexedMediaCount),
            "findings" to featuredFindings.map { it.toJson() },
            "returnedFindingCount" to featuredFindings.size,
            "readOnly" to true,
        )
    }
}

/**
 * 对核心媒体库做一次只读巡检。
 *
 * 报告刻意区分直接证据与启发式推断：不会声称没有旁车字幕的文件一定没有内嵌字幕，
 * 也不会把文件名里的 "720p" 当成真实视频流分辨率的证明。
 * 原生端没有 ffprobe 技术画像，因此画质 / 字幕 / 同身份重复一律按「候选」处理。
 */
class LibraryHealthInspector(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore? = null,
) {
    suspend fun inspect(): LibraryHealthInspection {
        val media = mediaRepository.fetchAllRaw()
        val findings = ArrayList<LibraryHealthFinding>()

        val metadata = inspectMetadata(media, findings)
        inspectDuplicates(media, findings)
        inspectFiles(media, findings)

        var indexedCount = 0
        var indexAvailable = false
        val store = intelligenceStore
        if (store != null) {
            runCatching { store.listAssets() }.getOrNull()?.let { assets ->
                indexedCount = assets.map { it.mediaId }.toSet().size
                indexAvailable = true
            }
        }

        return LibraryHealthInspection(
            totalChecked = media.size,
            findings = findings,
            featuredFindings = balancedSample(findings, limit = 60),
            matchedMetadataCount = metadata.first,
            unmatchedLikelyMediaCount = metadata.second,
            unclassifiedMediaCount = metadata.third,
            indexedMediaCount = indexedCount,
            indexCheckAvailable = indexAvailable,
        )
    }

    companion object {
        private val lowResolutionName = Regex(
            """(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])|(^|[ ._\-])sd($|[ ._\-])"""
        )
        private val relatedExtraName = Regex(
            """(^|[ ._\-])(sp|extra|extras|bonus|sample|featurette|trailer|behind[ ._\-]*the[ ._\-]*scenes|花絮|特典|彩蛋)([ ._\-]|$)""",
            RegexOption.IGNORE_CASE
        )
        private val numberedEpisodeStem = Regex("""^\d{1,3}$""")
        private val partMarker = Regex("""(?:part|pt|chapter)[ ._\-]*(\d{1,2})""", RegexOption.IGNORE_CASE)
        private val standardEpisode = Regex(
            """(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^a-z0-9]|$)""",
            RegexOption.IGNORE_CASE
        )
        private val chineseEpisode = Regex("""第?\s*(\d{1,2})\s*季.*?第?\s*(\d{1,3})\s*集""")
        private val seasonFolder = Regex("""season\s*\d+|第?\s*\d+\s*季""")
        private val nonShowChars = Regex("""[^a-z0-9㐀-鿿]+""")
        private val volumesPrefix = Regex("""^/Volumes/""", RegexOption.IGNORE_CASE)
        private val leadingSlashes = Regex("""^/+""")
        private val slashRun = Regex("""/+""")
        private val trailingSlashes = Regex("""/+$""")

        private fun isBlank(value: String?): Boolean = value.isNullOrBlank()

        /** @return (已匹配元数据, 疑似影视但未匹配, 无法分类) */
        private fun inspectMetadata(
            media: List<Media>,
            findings: MutableList<LibraryHealthFinding>,
        ): Triple<Int, Int, Int> {
            var matched = 0
            var unmatchedLikelyMedia = 0
            var unclassified = 0
            for (item in media) {
                val hasIdentity = item.tmdbId != null || !isBlank(item.posterPath) || !isBlank(item.rating) ||
                    !isBlank(item.overview) || item.genres.isNotEmpty()
                if (!hasIdentity) {
                    val year = item.year.trim().toIntOrNull()
                    if (year != null && year in 1888..2100) {
                        unmatchedLikelyMedia += 1
                        findings += LibraryHealthFinding(
                            mediaId = item.id,
                            title = item.title,
                            category = LibraryHealthCategory.METADATA,
                            evidence = LibraryHealthEvidence.CANDIDATE,
                            detail = "有可识别年份，但尚未建立 TMDB/媒体身份；需要确认是否为影视内容",
                        )
                    } else {
                        unclassified += 1
                    }
                    continue
                }

                matched += 1
                val missing = ArrayList<String>()
                if (isBlank(item.posterPath)) missing += "海报"
                if (isBlank(item.rating)) missing += "评分"
                if (isBlank(item.overview)) missing += "简介"
                if (missing.isEmpty()) continue
                findings += LibraryHealthFinding(
                    mediaId = item.id,
                    title = item.title,
                    category = LibraryHealthCategory.METADATA,
                    evidence = LibraryHealthEvidence.CONFIRMED,
                    detail = "当前媒体库缺少${missing.joinToString("、")}",
                )
            }
            return Triple(matched, unmatchedLikelyMedia, unclassified)
        }

        private fun inspectDuplicates(media: List<Media>, findings: MutableList<LibraryHealthFinding>) {
            // 1. 文件指纹完全相同
            val exactGroups = LinkedHashMap<String, MutableList<Media>>()
            for (item in media) {
                val hash = item.fileHash?.trim()?.lowercase().orEmpty()
                if (hash.isEmpty()) continue
                exactGroups.getOrPut(hash) { mutableListOf() } += item
            }
            val exactIds = HashSet<String>()
            for ((hash, group) in exactGroups) {
                if (group.size <= 1) continue
                for (item in group) {
                    exactIds += item.id
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.DUPLICATES,
                        evidence = LibraryHealthEvidence.CONFIRMED,
                        detail = "与组内 ${group.size - 1} 项使用相同文件指纹",
                        groupId = "hash:$hash",
                        relatedCount = group.size,
                        duplicateDiagnosis = DuplicateDiagnosis.EXACT_COPY,
                    )
                }
            }

            // 2. TMDB 身份相同
            val identityGroups = LinkedHashMap<String, MutableList<Media>>()
            for (item in media) {
                if (item.id in exactIds) continue
                val tmdbId = item.tmdbId ?: continue
                identityGroups.getOrPut("${item.type.rawValue}:tmdb:$tmdbId") { mutableListOf() } += item
            }
            val identityIds = HashSet<String>()
            for ((identity, group) in identityGroups) {
                if (group.size <= 1) continue
                val (diagnosis, detail) = assessIdentityDuplicate(group)
                for (item in group) {
                    identityIds += item.id
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.DUPLICATES,
                        evidence = if (diagnosis == DuplicateDiagnosis.SAME_SOURCE_ALIAS) {
                            LibraryHealthEvidence.CONFIRMED
                        } else {
                            LibraryHealthEvidence.CANDIDATE
                        },
                        detail = detail,
                        groupId = "identity:$identity",
                        relatedCount = group.size,
                        duplicateDiagnosis = diagnosis,
                    )
                }
            }

            // 3. 同一剧集标识
            val episodeGroups = LinkedHashMap<String, MutableList<Media>>()
            val episodeLabels = HashMap<String, String>()
            for (item in media) {
                if (item.id in exactIds || item.id in identityIds) continue
                val (key, label) = episodeIdentity(item) ?: continue
                episodeLabels.getOrPut(key) { label }
                episodeGroups.getOrPut(key) { mutableListOf() } += item
            }
            for ((key, group) in episodeGroups) {
                if (group.size <= 1) continue
                val label = episodeLabels[key] ?: "同一集"
                for (item in group) {
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.DUPLICATES,
                        evidence = LibraryHealthEvidence.CANDIDATE,
                        detail = "解析到相同剧集标识 $label；需要确认是否为重复文件或不同版本",
                        groupId = "episode:$key",
                        relatedCount = group.size,
                        duplicateDiagnosis = DuplicateDiagnosis.NEEDS_VERIFICATION,
                    )
                }
            }
        }

        private fun assessIdentityDuplicate(group: List<Media>): Pair<DuplicateDiagnosis, String> {
            val identities = group.map(::normalizedSourceIdentity).filter { it.isNotEmpty() }.toSet()
            if (identities.size == 1 && group.size > 1) {
                return DuplicateDiagnosis.SAME_SOURCE_ALIAS to
                    "同一来源路径同时通过网络地址和本地挂载点进入媒体库；这是双入口，不是两份文件"
            }

            val extraCount = group.count {
                relatedExtraName.containsMatchIn(AgentMediaPath.stem(AgentMediaPath.source(it)).lowercase())
            }
            if (extraCount > 0 && extraCount < group.size) {
                return DuplicateDiagnosis.RELATED_EXTRA to
                    "同一目录中有 $extraCount 项带花絮、短片或特别内容标记；它们可能继承了正片的 TMDB 身份"
            }

            val parts = HashSet<Int>()
            for (item in group) {
                partMarker.find(AgentMediaPath.source(item).lowercase())
                    ?.groupValues?.getOrNull(1)?.toIntOrNull()
                    ?.let { parts += it }
            }
            val hasNumberedEpisode = group.any {
                numberedEpisodeStem.matches(AgentMediaPath.stem(AgentMediaPath.source(it)).trim())
            }
            if (parts.size > 1 || hasNumberedEpisode) {
                return DuplicateDiagnosis.SCRAPE_MISMATCH to
                    "来源名称包含互相冲突的分部编号或纯集数文件；更像刮削身份错配，不应进入删除流程"
            }
            return DuplicateDiagnosis.NEEDS_VERIFICATION to
                "TMDB 媒体身份相同；缺少完整时长画像，暂不能区分编码版与不同剪辑版"
        }

        private fun normalizedSourceIdentity(media: Media): String {
            var raw = AgentMediaPath.source(media)
            if (raw.isEmpty()) return ""
            val lower = raw.lowercase()
            if (lower.startsWith("file://") || lower.startsWith("smb://") || lower.startsWith("webdav://")) {
                val rest = raw.substring(raw.indexOf("://") + 3)
                val slash = rest.indexOf('/')
                raw = if (slash >= 0) rest.substring(slash) else ""
            }
            raw = runCatching { URLDecoder.decode(raw.replace("+", "%2B"), "UTF-8") }.getOrDefault(raw)
            raw = raw.replace("\\", "/")
            raw = volumesPrefix.replace(raw, "")
            raw = leadingSlashes.replace(raw, "")
            raw = slashRun.replace(raw, "/")
            raw = trailingSlashes.replace(raw, "")
            return raw.lowercase()
        }

        private fun episodeIdentity(media: Media): Pair<String, String>? {
            val value = "${media.title} ${media.path} ${media.fullPath.orEmpty()}"
            val match = standardEpisode.find(value) ?: chineseEpisode.find(value) ?: return null
            val season = match.groupValues.getOrNull(1)?.toIntOrNull() ?: return null
            val episode = match.groupValues.getOrNull(2)?.toIntOrNull() ?: return null
            val parent = AgentMediaPath.basename(
                AgentMediaPath.dirname(AgentMediaPath.localPath(media) ?: media.path)
            )
            var show = seasonFolder.replace(parent.lowercase(), "")
            show = nonShowChars.replace(show, "")
            if (show.isEmpty()) return null
            return "$show:$season:$episode" to String.format(Locale.ROOT, "S%02dE%02d", season, episode)
        }

        private fun inspectFiles(media: List<Media>, findings: MutableList<LibraryHealthFinding>) {
            val byDirectory = LinkedHashMap<String, MutableList<Pair<Media, String>>>()

            for (item in media) {
                val searchableName = "${item.title} ${item.path}".lowercase()
                if (lowResolutionName.containsMatchIn(searchableName)) {
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.QUALITY,
                        evidence = LibraryHealthEvidence.CANDIDATE,
                        detail = "名称标记为较低分辨率；需要 ffprobe 验证实际视频流",
                    )
                }

                val localPath = AgentMediaPath.localPath(item)
                if (localPath == null) {
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.ACCESS,
                        evidence = LibraryHealthEvidence.UNAVAILABLE,
                        detail = "远程来源尚未执行在线可达性与字幕探测",
                    )
                    continue
                }
                if (!File(localPath).exists()) {
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.ACCESS,
                        evidence = LibraryHealthEvidence.UNAVAILABLE,
                        detail = "本地文件当前不可访问",
                    )
                    continue
                }
                byDirectory.getOrPut(AgentMediaPath.dirname(localPath)) { mutableListOf() } += item to localPath
            }

            for ((directory, entries) in byDirectory) {
                val names = runCatching { File(directory).list() }.getOrNull()
                if (names == null) {
                    for ((item, _) in entries) {
                        findings += LibraryHealthFinding(
                            mediaId = item.id,
                            title = item.title,
                            category = LibraryHealthCategory.ACCESS,
                            evidence = LibraryHealthEvidence.UNAVAILABLE,
                            detail = "可以看到视频文件，但暂时无法读取所在目录",
                        )
                    }
                    continue
                }
                val siblings = names.map { File(directory, it).path }
                for ((item, path) in entries) {
                    if (AgentSidecarSubtitles.findAmongSiblings(path, siblings).isNotEmpty()) continue
                    findings += LibraryHealthFinding(
                        mediaId = item.id,
                        title = item.title,
                        category = LibraryHealthCategory.SUBTITLES,
                        evidence = LibraryHealthEvidence.CANDIDATE,
                        detail = "未发现同目录字幕旁车；文件仍可能包含内嵌字幕",
                    )
                }
            }
        }

        private fun balancedSample(findings: List<LibraryHealthFinding>, limit: Int): List<LibraryHealthFinding> {
            val categoryOrder = listOf(
                LibraryHealthCategory.DUPLICATES,
                LibraryHealthCategory.METADATA,
                LibraryHealthCategory.SUBTITLES,
                LibraryHealthCategory.QUALITY,
                LibraryHealthCategory.ACCESS,
            )
            val buckets = categoryOrder.associateWith { category ->
                findings.filter { it.category == category }.sortedBy { it.evidence.ordinal }
            }
            val sample = ArrayList<LibraryHealthFinding>()
            var index = 0
            while (sample.size < limit) {
                var added = false
                for (category in categoryOrder) {
                    val bucket = buckets[category].orEmpty()
                    if (index >= bucket.size) continue
                    sample += bucket[index]
                    added = true
                    if (sample.size == limit) break
                }
                if (!added) break
                index += 1
            }
            return sample
        }
    }
}

// MARK: - 观看记忆摘要（移植自 Flutter `PersonalMemoryService.summary`）

data class WatchMemoryRecentItem(
    val title: String,
    val kind: WatchEventKind,
    val positionMs: Int,
    val occurredAtEpochMs: Long,
    val mediaId: String,
)

data class WatchMemoryTopic(val name: String, val count: Int)

data class WatchMemorySummary(
    val totalEvents: Int,
    val watchedAssets: Int,
    val completedAssets: Int,
    val repeatAssets: Int,
    /** 常看类型及出现次数，已按次数从高到低排序。 */
    val topics: List<WatchMemoryTopic>,
    val recent: List<WatchMemoryRecentItem>,
)

object WatchMemorySummarizer {
    private val watchKinds = setOf(
        WatchEventKind.STARTED,
        WatchEventKind.RESUMED,
        WatchEventKind.PAUSED,
        WatchEventKind.SEEKED,
        WatchEventKind.COMPLETED,
    )

    /** 仅基于本机观看事件的记忆摘要：累计观看 / 看完 / 重看数量、常看类型与最近记录。 */
    suspend fun summarize(
        mediaRepository: MediaRepository,
        intelligenceStore: IntelligenceStore,
    ): WatchMemorySummary {
        val rows = intelligenceStore.listWatchEvents(limit = 10_000)
        val mediaById = HashMap<String, Media?>()
        for (mediaId in rows.map { it.mediaId }.toSet()) {
            mediaById[mediaId] = mediaRepository.findById(mediaId)
        }

        val watched = rows.filter { it.kind in watchKinds }.map { it.mediaId }.toSet()
        val completed = rows.filter { it.kind == WatchEventKind.COMPLETED }.map { it.mediaId }.toSet()
        val playCounts = HashMap<String, Int>()
        for (event in rows) {
            if (event.kind == WatchEventKind.STARTED) {
                playCounts[event.mediaId] = (playCounts[event.mediaId] ?: 0) + 1
            }
        }
        val repeatAssets = playCounts.count { it.value > 1 }

        val topicCounts = LinkedHashMap<String, Int>()
        for (mediaId in watched.sorted()) {
            val media = mediaById[mediaId] ?: continue
            for (genre in media.genres) {
                val topic = genre.trim()
                if (topic.isEmpty()) continue
                topicCounts[topic] = (topicCounts[topic] ?: 0) + 1
            }
        }
        val topics = topicCounts.entries
            .sortedByDescending { it.value }
            .map { WatchMemoryTopic(it.key, it.value) }

        val recent = rows.take(20).map { event ->
            WatchMemoryRecentItem(
                title = mediaById[event.mediaId]?.title ?: "未匹配媒体",
                kind = event.kind,
                positionMs = event.positionMs,
                occurredAtEpochMs = event.createdAtEpochMs,
                mediaId = event.mediaId,
            )
        }
        return WatchMemorySummary(
            totalEvents = rows.size,
            watchedAssets = watched.size,
            completedAssets = completed.size,
            repeatAssets = repeatAssets,
            topics = topics,
            recent = recent,
        )
    }
}

// MARK: - AI 索引状态评估与修复（对应 Flutter `LibraryIntelligenceIndexer.assessMedia` / `indexMedia`）

enum class IntelligenceIndexState { CURRENT, MISSING, STALE, UNSUPPORTED, UNAVAILABLE }

data class IntelligenceIndexAssessment(
    val state: IntelligenceIndexState,
    val reason: String,
) {
    val needsRepair: Boolean
        get() = state == IntelligenceIndexState.MISSING || state == IntelligenceIndexState.STALE
}

class AgentIntelligenceIndexer(private val intelligenceStore: IntelligenceStore) {

    /** 判断单个媒体的本机 AI 索引是否完整；网络来源不支持本机索引修复。 */
    suspend fun assess(media: Media): IntelligenceIndexAssessment {
        val path = AgentMediaPath.localPath(media)
            ?: return IntelligenceIndexAssessment(IntelligenceIndexState.UNSUPPORTED, "网络来源暂不支持本机索引修复")
        if (!File(path).exists()) {
            return IntelligenceIndexAssessment(IntelligenceIndexState.UNAVAILABLE, "本地文件当前不可访问")
        }
        val asset = runCatching { intelligenceStore.listAssets(media.id) }.getOrDefault(emptyList()).firstOrNull()
            ?: return IntelligenceIndexAssessment(IntelligenceIndexState.MISSING, "尚未建立 AI 索引")
        if (asset.status != "ready" || asset.embeddingCount == 0) {
            return IntelligenceIndexAssessment(IntelligenceIndexState.STALE, "AI 索引不完整，需要重新建立")
        }
        if (asset.transcriptCount == 0 && AgentSidecarSubtitles.findForLocalVideo(path).isNotEmpty()) {
            return IntelligenceIndexAssessment(IntelligenceIndexState.STALE, "发现字幕旁车，但对白索引为空")
        }
        return IntelligenceIndexAssessment(IntelligenceIndexState.CURRENT, "AI 索引完整")
    }

    /** 重新建立单个本地媒体的索引：有字幕旁车时建立对白 + 场景 + 向量索引，否则只建立元数据向量。 */
    suspend fun indexMedia(media: Media) {
        val path = AgentMediaPath.localPath(media)
        val sidecar = path?.let { AgentSidecarSubtitles.findForLocalVideo(it).firstOrNull() }
        if (sidecar != null) {
            val content = File(sidecar).readText(Charsets.UTF_8)
            val indexed = SubtitleIndexingService(intelligenceStore).indexSubtitleText(
                media = media,
                subtitleContent = content,
                extensionHint = AgentMediaPath.dottedExtension(sidecar).removePrefix(".").ifEmpty { "srt" },
                sourcePath = sidecar,
            )
            if (indexed > 0) return
        }

        val profileText = listOf(media.title, media.year, media.genres.joinToString(" "), media.overview.orEmpty())
            .filter { it.isNotEmpty() }
            .joinToString(" · ")
        intelligenceStore.upsertEmbedding(
            EmbeddingItem(
                id = "emb-media-${media.id}",
                mediaId = media.id,
                segmentId = null,
                text = profileText,
                vector = LlmClientFactory.fallbackDeterministicEmbedding(profileText).map { it.toDouble() },
            )
        )
        intelligenceStore.upsertAsset(
            IntelligenceAsset(
                id = "asset-${media.id}-main",
                mediaId = media.id,
                sourceType = "metadata",
                transcriptCount = 0,
                segmentCount = 0,
                embeddingCount = 1,
                status = "ready",
            )
        )
    }
}

// MARK: - 播放兼容性启发式（原生端没有 ffprobe：依据容器 / 文件名编码标识判断）

object AgentPlaybackHeuristics {
    private val legacyContainers = setOf("avi", "rmvb", "rm", "wmv", "flv")

    fun analyze(media: Media): MediaTechnicalProfile {
        val rawPath = AgentMediaPath.source(media)
        val lower = rawPath.lowercase()
        val container = AgentMediaPath.dottedExtension(rawPath).removePrefix(".").ifEmpty { "mp4" }

        val videoCodec = when {
            lower.contains("av1") -> "av1"
            lower.contains("x265") || lower.contains("h265") || lower.contains("hevc") -> "hevc"
            else -> "h264"
        }
        val audioCodec = when {
            lower.contains("truehd") || lower.contains("atmos") -> "truehd"
            lower.contains("dts") -> "dts"
            lower.contains("eac3") || lower.contains("ddp") -> "eac3"
            lower.contains("flac") -> "flac"
            else -> "aac"
        }
        val (width, height) = when {
            lower.contains("2160p") || lower.contains("4k") || lower.contains("uhd") -> 3840 to 2160
            lower.contains("720p") -> 1280 to 720
            else -> 1920 to 1080
        }
        val isHdr = lower.contains("hdr") || lower.contains("dovi") || lower.contains("dolby.vision")
        val hdrFormat = if (lower.contains("dovi")) "Dolby Vision" else if (isHdr) "HDR10" else null
        val needsVlc = container in legacyContainers || audioCodec == "truehd" || audioCodec == "dts"

        return MediaTechnicalProfile(
            mediaId = media.id,
            container = container,
            videoCodec = videoCodec,
            audioCodec = audioCodec,
            width = width,
            height = height,
            bitDepth = if (isHdr || lower.contains("10bit")) 10 else 8,
            isHdr = isHdr,
            hdrFormat = hdrFormat,
            audioChannels = if (audioCodec == "truehd" || audioCodec == "dts" || audioCodec == "eac3") 6 else 2,
            compatibilityLevel = if (needsVlc) "libvlc_preferred" else "direct_play",
            notes = if (needsVlc) {
                "容器或无损音轨更适合切换到 libVLC 内核解码播放"
            } else {
                "可由系统 ExoPlayer 硬件解码直接播放"
            },
        )
    }
}
