package com.openfilmly.core.intelligence

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaTechnicalProfile
import com.openfilmly.core.models.SmartCollection

/**
 * 媒体库技术体检报告：统计 4K/HDR 占比、缺失海报/简介条目、未索引字幕与大体积文件。
 */
data class TechnicalAuditReport(
    val totalMediaCount: Int,
    val missingPosterCount: Int,
    val missingOverviewCount: Int,
    val unindexedSubtitleCount: Int,
    val uhd4kCount: Int,
    val hdrCount: Int,
    val headline: String,
    val details: List<String>
)

class TechnicalAuditService(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore
) {
    suspend fun auditLibrary(): TechnicalAuditReport {
        val allMedia = mediaRepository.all()
        val profiles = intelligenceStore.allTechnicalProfiles().associateBy { it.mediaId }
        val indexedMediaIds = intelligenceStore.listAssets().map { it.mediaId }.toSet()

        val missingPosters = allMedia.filter { it.posterPath.isNullOrBlank() }
        val missingOverview = allMedia.filter { it.overview.isNullOrBlank() }
        val unindexed = allMedia.filter { it.id !in indexedMediaIds }
        val uhd = profiles.values.count { it.width >= 3800 || it.height >= 2100 }
        val hdr = profiles.values.count { it.isHdr }

        val details = buildList {
            add("片库共收录 ${allMedia.size} 部作品，其中 4K 片源 $uhd 部，HDR/杜比视界 $hdr 部。")
            if (missingPosters.isNotEmpty()) {
                add("缺少海报封面 ${missingPosters.size} 部：${missingPosters.take(3).joinToString("、") { it.title }}")
            }
            if (missingOverview.isNotEmpty()) {
                add("缺少剧情简介 ${missingOverview.size} 部，建议运行元信息修复或补充 TMDB Key。")
            }
            if (unindexed.isNotEmpty()) {
                add("尚未建立 AI 字幕索引 ${unindexed.size} 部，索引后支持 Ask Filmly 与无剧透伴看。")
            }
            if (missingPosters.isEmpty() && missingOverview.isEmpty() && unindexed.isEmpty()) {
                add("所有片源海报、简介与 AI 索引状态健康。")
            }
        }

        return TechnicalAuditReport(
            totalMediaCount = allMedia.size,
            missingPosterCount = missingPosters.size,
            missingOverviewCount = missingOverview.size,
            unindexedSubtitleCount = unindexed.size,
            uhd4kCount = uhd,
            hdrCount = hdr,
            headline = "体检完成：${allMedia.size} 部片源 · 缺海报 ${missingPosters.size} · 待索引 ${unindexed.size}",
            details = details
        )
    }

    suspend fun inferAndSaveTechnicalProfile(media: Media, fileSizeBytes: Long = 0L): MediaTechnicalProfile {
        val lower = "${media.path} ${media.title}".lowercase()
        val container = media.path.substringAfterLast('.', "mp4").lowercase()
        val is4k = lower.contains("2160p") || lower.contains("4k")
        val is720 = lower.contains("720p")
        val width = when {
            is4k -> 3840
            is720 -> 1280
            else -> 1920
        }
        val height = when {
            is4k -> 2160
            is720 -> 720
            else -> 1080
        }
        val isDv = lower.contains("dovi") || lower.contains("dv")
        val isHdr10 = lower.contains("hdr10") || lower.contains("hdr")
        val isHdr = isDv || isHdr10
        val hdrFmt = when {
            isDv -> "Dolby Vision"
            isHdr10 -> "HDR10"
            else -> null
        }
        val videoCodec = when {
            lower.contains("x265") || lower.contains("hevc") || lower.contains("h265") -> "hevc"
            lower.contains("av1") -> "av1"
            else -> "h264"
        }
        val audioCodec = when {
            lower.contains("atmos") -> "eac3_atmos"
            lower.contains("truehd") -> "truehd"
            lower.contains("dts") -> "dts_hd"
            else -> "aac"
        }
        val compat = if (videoCodec == "hevc" || container == "mkv") "libvlc_preferred" else "direct_play"
        val profile = MediaTechnicalProfile(
            mediaId = media.id,
            container = container,
            videoCodec = videoCodec,
            audioCodec = audioCodec,
            width = width,
            height = height,
            bitDepth = if (isHdr) 10 else 8,
            isHdr = isHdr,
            hdrFormat = hdrFmt,
            audioChannels = if (audioCodec != "aac") 6 else 2,
            fileSizeBytes = fileSizeBytes,
            compatibilityLevel = compat
        )
        intelligenceStore.upsertTechnicalProfile(profile)
        return profile
    }
}

/**
 * 智能片单生成器：按风格标签、评分、HDR/4K 技术规格与收藏状态自动策展专题片单并持久化。
 */
class SmartCollectionGenerator(
    private val mediaRepository: MediaRepository,
    private val intelligenceStore: IntelligenceStore
) {
    suspend fun generateAndSave(): List<SmartCollection> {
        val allMedia = mediaRepository.all()
        if (allMedia.isEmpty()) return emptyList()
        val profiles = intelligenceStore.allTechnicalProfiles().associateBy { it.mediaId }

        val curated = mutableListOf<SmartCollection>()

        val highRated = allMedia.filter { (it.rating?.toDoubleOrNull() ?: 0.0) >= 8.2 }
        if (highRated.isNotEmpty()) {
            curated += SmartCollection(
                id = "sc-high-rated",
                name = "高分殿堂精选",
                description = "${highRated.size} 部豆瓣/TMDB ≥ 8.2 佳作，年度重温首选。",
                query = "rating>=8.2",
                mediaIds = highRated.map { it.id },
                isPinned = true
            )
        }

        val hdrCinema = allMedia.filter { m ->
            val p = profiles[m.id]
            val pHit = p != null && (p.width >= 3800 || p.isHdr)
            val pathHit = m.path.contains("2160p", true) || m.path.contains("hdr", true) || m.path.contains("4k", true)
            pHit || pathHit
        }
        if (hdrCinema.isNotEmpty()) {
            curated += SmartCollection(
                id = "sc-4k-hdr",
                name = "4K HDR 家庭影院",
                description = "${hdrCinema.size} 部超高清广色域母版片源，大屏首选。",
                query = "tech:4k+hdr",
                mediaIds = hdrCinema.map { it.id },
                isPinned = true
            )
        }

        val sciFiNight = allMedia.filter { m ->
            val joined = (m.genres + m.title + m.overview.orEmpty()).joinToString(" ").lowercase()
            joined.contains("科幻") || joined.contains("sci-fi") || joined.contains("悬疑") || joined.contains("mystery")
        }
        if (sciFiNight.isNotEmpty()) {
            curated += SmartCollection(
                id = "sc-scifi-night",
                name = "深夜科幻悬疑特辑",
                description = "${sciFiNight.size} 部烧脑沉浸体验，高概念时空迷局。",
                query = "genre:scifi|mystery",
                mediaIds = sciFiNight.map { it.id }
            )
        }

        val favorites = allMedia.filter { it.isFavorite }
        if (favorites.isNotEmpty()) {
            curated += SmartCollection(
                id = "sc-favorites",
                name = "私人珍藏片单",
                description = "${favorites.size} 部个人标星收藏。",
                query = "favorite=true",
                mediaIds = favorites.map { it.id }
            )
        }

        if (curated.isNotEmpty()) {
            intelligenceStore.replaceSmartCollections(curated)
        }
        return curated
    }
}
