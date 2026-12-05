package com.openfilmly.core.media

import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.llm.LlmClientFactory
import com.openfilmly.core.llm.LlmMessage
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmRole
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.EmbyConfig
import com.openfilmly.core.network.EmbyService
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.SmbConfig
import com.openfilmly.core.network.SmbService
import com.openfilmly.core.network.OpenListConfig
import com.openfilmly.core.network.OpenListService
import com.openfilmly.core.network.WebDavConfig
import com.openfilmly.core.network.WebDavService
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.math.abs

/**
 * 网络文件源导入统计结果（SMB / WebDAV 通用）。
 */
data class NetworkLibraryImportResult(
    val totalFiles: Int,
    val importedMovies: Int,
    val importedShows: Int,
    val importedEpisodes: Int,
    val skippedFiles: Int,
    val importedMediaIds: List<String>
)

/**
 * Emby 媒体库导入统计结果。
 */
data class EmbyImportResult(
    val importedMovies: Int,
    val importedShows: Int,
    val importedEpisodes: Int,
    val importedMediaIds: List<String>
)

/**
 * 元数据刮削结果统计。
 */
data class LibraryMetadataSyncResult(
    val total: Int,
    val enriched: Int,
    val failed: Int,
    val skipped: Int = 0,
    val abortReason: String? = null
) {
    val requestedItems: Int get() = total
    val updatedItems: Int get() = enriched
    val failedItems: Int get() = failed
    val skippedItems: Int get() = skipped
}

/**
 * 媒体库导入错误类型。
 */
sealed class LibraryImportError(message: String) : Exception(message) {
    class EmptySelection : LibraryImportError("请先选择需要导入的目录或文件")
    class NoVideoFilesFound : LibraryImportError("所选路径下未找到可导入的视频文件")
    class SmbNotConnected : LibraryImportError("SMB 会话未连接")
    class MissingEmbySession : LibraryImportError("Emby 会话未就绪，请先连接服务器")
    class HttpFailure(val statusCode: Int, val detail: String = "") :
        LibraryImportError("网络请求失败（HTTP $statusCode）${if (detail.isNotBlank()) ": $detail" else ""}")
}

/**
 * 跨源同剧集归并、元数据质量评估与 `detailsJson["source"]` 保留工具。
 */
object LibraryConsolidation {

    private val json = Json { ignoreUnknownKeys = true }

    private val weakShowTitlePatterns = listOf(
        Regex("""^(?:s\d{1,2}(?:e\d{1,2})?|season\s*\d+|第[一二三四五六七八九十百\d]+季)$""", RegexOption.IGNORE_CASE),
        Regex("""(?:^|[\s._\-])(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$""", RegexOption.IGNORE_CASE),
        Regex("""^ep?\s*\d+$""", RegexOption.IGNORE_CASE),
        Regex("""^disc\s*\d+$""", RegexOption.IGNORE_CASE),
        Regex("""^\d+$""")
    )

    private val trailingSeasonTokenPattern = Regex(
        """[\s._\-]*(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)\s*$""",
        RegexOption.IGNORE_CASE
    )

    fun parseDetailsObject(detailsJson: String?): JsonObject? {
        val raw = detailsJson?.trim().orEmpty()
        if (raw.isEmpty()) return null
        return runCatching { json.parseToJsonElement(raw).jsonObject }.getOrNull()
    }

    fun sourceScope(media: Media): String {
        val obj = parseDetailsObject(media.detailsJson)
        val source = obj?.get("source")?.jsonObject
        val kind = source?.get("kind")?.jsonPrimitive?.contentOrNull?.lowercase().orEmpty()
        return when (kind) {
            "local" -> "local"
            "smb" -> {
                val host = source?.get("host")?.jsonPrimitive?.contentOrNull.orEmpty().lowercase()
                val share = source?.get("share")?.jsonPrimitive?.contentOrNull.orEmpty().lowercase()
                "smb:$host:$share"
            }
            "webdav" -> {
                val base = source?.get("base")?.jsonPrimitive?.contentOrNull.orEmpty().trimEnd('/').lowercase()
                "webdav:$base"
            }
            "openlist" -> {
                val base = source?.get("base")?.jsonPrimitive?.contentOrNull.orEmpty().trimEnd('/').lowercase()
                "openlist:$base"
            }
            "emby" -> {
                val base = source?.get("base")?.jsonPrimitive?.contentOrNull.orEmpty().trimEnd('/').lowercase()
                "emby:$base"
            }
            else -> {
                when {
                    media.id.startsWith("tv:smb:") -> media.id.split(':').take(3).joinToString(":")
                    media.id.startsWith("tv:webdav:") -> media.id.split(':').take(3).joinToString(":")
                    media.id.startsWith("tv:openlist:") -> media.id.split(':').take(3).joinToString(":")
                    media.id.startsWith("emby|") -> "emby:${media.id.substringAfter("emby|").substringBefore('|').lowercase()}"
                    media.id.startsWith("webdav|") -> "webdav:${media.id.substringAfter("webdav|").substringBefore('|').lowercase()}"
                    media.id.startsWith("openlist|") -> "openlist:${media.id.substringAfter("openlist|").substringBefore('|').lowercase()}"
                    media.id.startsWith("smb://") -> "smb:${media.id.substringAfter("smb://").substringBefore('/').lowercase()}"
                    else -> "local"
                }
            }
        }
    }

    fun tmdbIdOf(media: Media): Int? {
        media.tmdbId?.let { return it }
        val obj = parseDetailsObject(media.detailsJson) ?: return null
        return obj["tmdbId"]?.jsonPrimitive?.intOrNull
            ?: obj["tmdb_id"]?.jsonPrimitive?.intOrNull
    }

    fun normalizedShowTitle(title: String): String {
        val stripped = title.trim().replace(trailingSeasonTokenPattern, "")
        return MediaLibraryEntryFactory.cleanTitle(stripped)
            .lowercase()
            .replace(Regex("""[^\p{L}\p{N}]+"""), " ")
            .trim()
    }

    fun isWeakShowTitle(title: String): Boolean {
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return true
        if (MediaLibraryEntryFactory.isDumpOrInboxFolderName(trimmed)) return true
        return weakShowTitlePatterns.any { it.containsMatchIn(trimmed) }
    }

    fun metadataQuality(media: Media): Int {
        var score = 0
        if (tmdbIdOf(media) != null) score += 40
        if (!media.posterPath.isNullOrBlank()) score += 30
        if (!media.backdropPath.isNullOrBlank()) score += 20
        if (!media.overview.isNullOrBlank()) score += 10
        if (media.year.isNotBlank()) score += 5
        if (!media.rating.isNullOrBlank()) score += 5
        if (isWeakShowTitle(media.title)) score -= 20
        if (!MediaLibraryEntryFactory.titleLooksDirty(media.title)) score += 5
        return score
    }

    fun isStrongerShow(candidate: Media, existing: Media): Boolean {
        val candScore = metadataQuality(candidate)
        val existScore = metadataQuality(existing)
        if (candScore != existScore) return candScore > existScore
        val candWeak = isWeakShowTitle(candidate.title)
        val existWeak = isWeakShowTitle(existing.title)
        if (candWeak != existWeak) return !candWeak
        if (candidate.title.length != existing.title.length) {
            return candidate.title.length < existing.title.length
        }
        return candidate.id < existing.id
    }

    /**
     * 合并两份 detailsJson，保留主来源信息并补全缺失字段。
     */
    fun mergeDetails(primaryJson: String?, secondaryJson: String?): String? {
        val primary = parseDetailsObject(primaryJson)
        val secondary = parseDetailsObject(secondaryJson)
        if (primary == null && secondary == null) return null
        if (primary == null) return secondary.toString()
        if (secondary == null) return primary.toString()

        val merged = linkedMapOf<String, JsonElement>()
        for ((k, v) in secondary) merged[k] = v
        for ((k, v) in primary) merged[k] = v
        if (!primary.containsKey("source") && secondary.containsKey("source")) {
            merged["source"] = secondary["source"]!!
        }
        return JsonObject(merged).toString()
    }

    /**
     * 应用 TMDB 刮削详情时强制保留原 `detailsJson["source"]`，防止 SMB/WebDAV/Emby 播放源丢失。
     */
    fun preservingSource(existingDetailsJson: String?, enrichedDetailsJson: String?): String? {
        val existingObj = parseDetailsObject(existingDetailsJson)
        val enrichedObj = parseDetailsObject(enrichedDetailsJson)
        val existingSource = existingObj?.get("source")
        if (existingSource == null) return enrichedDetailsJson ?: existingDetailsJson
        if (enrichedObj == null) return existingObj.toString()
        val merged = linkedMapOf<String, JsonElement>()
        for ((k, v) in enrichedObj) merged[k] = v
        merged["source"] = existingSource
        return JsonObject(merged).toString()
    }
}

/**
 * 以非破坏方式写入或更新扫描入库条目，保留已刮削好的海报与 TMDB 详情。
 */
suspend fun MediaRepository.upsertScanned(media: Media) {
    val existing = findById(media.id)
    if (existing == null) {
        upsert(media)
        return
    }
    val mergedDetails = if (LibraryConsolidation.metadataQuality(existing) >= LibraryConsolidation.metadataQuality(media)) {
        LibraryConsolidation.mergeDetails(existing.detailsJson, media.detailsJson)
    } else {
        LibraryConsolidation.mergeDetails(media.detailsJson, existing.detailsJson)
    }
    val preferredTitle = when {
        LibraryConsolidation.tmdbIdOf(existing) != null && !LibraryConsolidation.isWeakShowTitle(existing.title) -> existing.title
        LibraryConsolidation.isWeakShowTitle(media.title) && !LibraryConsolidation.isWeakShowTitle(existing.title) -> existing.title
        else -> media.title
    }
    val merged = existing.copy(
        title = preferredTitle,
        year = media.year.ifBlank { existing.year },
        posterPath = media.posterPath ?: existing.posterPath,
        backdropPath = media.backdropPath ?: existing.backdropPath,
        overview = media.overview ?: existing.overview,
        rating = media.rating ?: existing.rating,
        releaseDate = media.releaseDate ?: existing.releaseDate,
        genres = media.genres.ifEmpty { existing.genres },
        tmdbId = existing.tmdbId ?: media.tmdbId,
        path = media.path.ifBlank { existing.path },
        fullPath = media.fullPath ?: existing.fullPath,
        detailsJson = mergedDetails,
        lastUpdated = media.lastUpdated.ifBlank { existing.lastUpdated }
    )
    upsert(merged)
}

/**
 * 将同源下归一化剧名相同或 TMDB ID 相同的重复剧集条目合并到一个主剧集记录下，并迁移所有单集。
 */
suspend fun MediaRepository.consolidateTvShow(
    showId: String,
    episodeRepository: EpisodeRepository
): String {
    val target = findById(showId) ?: return showId
    if (target.type != MediaType.TV) return showId

    val scope = LibraryConsolidation.sourceScope(target)
    val normTitle = LibraryConsolidation.normalizedShowTitle(target.title)
    val targetTmdbId = LibraryConsolidation.tmdbIdOf(target)

    val candidates = fetchAllRaw().filter { item ->
        if (item.type != MediaType.TV) return@filter false
        if (LibraryConsolidation.sourceScope(item) != scope) return@filter false
        val sameTmdb = targetTmdbId != null && LibraryConsolidation.tmdbIdOf(item) == targetTmdbId
        val sameTitle = normTitle.isNotEmpty() && LibraryConsolidation.normalizedShowTitle(item.title) == normTitle
        sameTmdb || sameTitle
    }
    if (candidates.size <= 1) return showId

    var winner = candidates.first()
    for (cand in candidates.drop(1)) {
        if (LibraryConsolidation.isStrongerShow(cand, winner)) {
            winner = cand
        }
    }

    var mergedWinner = winner
    val nowIso = FilmlyDateCoding.nowString()
    val migratedEpisodes = mutableListOf<Episode>()
    for (loser in candidates) {
        if (loser.id == winner.id) continue
        mergedWinner = mergedWinner.copy(
            year = mergedWinner.year.ifBlank { loser.year },
            posterPath = mergedWinner.posterPath ?: loser.posterPath,
            backdropPath = mergedWinner.backdropPath ?: loser.backdropPath,
            overview = mergedWinner.overview ?: loser.overview,
            rating = mergedWinner.rating ?: loser.rating,
            releaseDate = mergedWinner.releaseDate ?: loser.releaseDate,
            genres = mergedWinner.genres.ifEmpty { loser.genres },
            tmdbId = mergedWinner.tmdbId ?: loser.tmdbId,
            detailsJson = LibraryConsolidation.mergeDetails(mergedWinner.detailsJson, loser.detailsJson),
            lastUpdated = nowIso
        )
        val loserEpisodes = episodeRepository.listByShowId(loser.id)
        for (ep in loserEpisodes) {
            migratedEpisodes += ep.copy(showId = winner.id)
        }
    }

    upsert(mergedWinner)
    if (migratedEpisodes.isNotEmpty()) {
        episodeRepository.upsertAll(migratedEpisodes)
    }
    for (loser in candidates) {
        if (loser.id != winner.id) {
            deleteById(loser.id)
        }
    }
    return winner.id
}

/**
 * 全库扫描并合并所有可归并的重复剧集，返回被移除的冗余剧集行数。
 */
suspend fun MediaRepository.consolidateAllTvShows(episodeRepository: EpisodeRepository): Int {
    val shows = fetchAllRaw().filter { it.type == MediaType.TV }
    if (shows.size <= 1) return 0
    val initialCount = shows.size
    val ordered = shows.sortedWith { a, b ->
        when {
            LibraryConsolidation.isStrongerShow(a, b) -> -1
            LibraryConsolidation.isStrongerShow(b, a) -> 1
            else -> 0
        }
    }
    val visited = mutableSetOf<String>()
    for (show in ordered) {
        if (show.id in visited) continue
        if (findById(show.id) == null) continue
        val finalId = consolidateTvShow(show.id, episodeRepository)
        visited += finalId
    }
    val remainingCount = fetchAllRaw().count { it.type == MediaType.TV }
    return (initialCount - remainingCount).coerceAtLeast(0)
}

suspend fun MediaRepository.idsWithoutPoster(): List<String> {
    return fetchAllRaw()
        .filter { it.posterPath.isNullOrBlank() }
        .map { it.id }
}

suspend fun MediaRepository.allIds(): List<String> {
    return fetchAllRaw().map { it.id }
}

/**
 * SMB 文件夹递归导入服务。
 */
class SmbLibraryImportService(
    private val smbService: SmbService,
    private val mediaRepository: MediaRepository,
    private val episodeRepository: EpisodeRepository
) {
    suspend fun importSelectedPaths(
        config: SmbConfig,
        selectedPaths: List<String>,
        onProgress: ((String) -> Unit)? = null
    ): NetworkLibraryImportResult {
        val cleanedSelection = selectedPaths.map { MediaLibraryEntryFactory.PosixPath.normalize(it) }.filter { it.isNotEmpty() }
        if (cleanedSelection.isEmpty()) throw LibraryImportError.EmptySelection()

        if (!smbService.isConnected) {
            runCatching { smbService.connect(config) }.getOrElse {
                throw LibraryImportError.SmbNotConnected()
            }
        }

        val discoveredFiles = mutableListOf<String>()
        val visitedDirs = mutableSetOf<String>()
        val seenFiles = mutableSetOf<String>()

        suspend fun walkDirectory(dirPath: String, depth: Int) {
            if (depth > 16) return
            val normDir = "/" + dirPath.trim('/')
            if (!visitedDirs.add(normDir.lowercase())) return
            onProgress?.invoke("正在扫描 SMB 目录：$normDir")
            val entries = smbService.listDirectory(normDir)
            for (entry in entries) {
                val entryPath = "/" + MediaLibraryEntryFactory.PosixPath.join(normDir, entry.name).trimStart('/')
                if (entry.isDirectory) {
                    walkDirectory(entryPath, depth + 1)
                } else if (MediaLibraryEntryFactory.isVideoPath(entry.name) && entry.sizeBytes > 0L) {
                    if (seenFiles.add(entryPath)) {
                        discoveredFiles += entryPath
                    }
                }
            }
        }

        for (rawSelected in cleanedSelection) {
            val pathWithSlash = "/" + rawSelected.trimStart('/')
            val looksLikeFile = MediaLibraryEntryFactory.isVideoPath(pathWithSlash) && !rawSelected.endsWith("/")
            if (looksLikeFile) {
                if (seenFiles.add(pathWithSlash)) discoveredFiles += pathWithSlash
            } else {
                walkDirectory(pathWithSlash, depth = 0)
            }
        }

        if (discoveredFiles.isEmpty()) throw LibraryImportError.NoVideoFilesFound()

        var importedMovies = 0
        var importedShows = 0
        var importedEpisodes = 0
        var skippedFiles = 0
        val importedIds = linkedSetOf<String>()
        val touchedShows = linkedSetOf<String>()
        val episodesByShow = linkedMapOf<String, MutableList<Episode>>()

        for (filePath in discoveredFiles) {
            if (MediaLibraryEntryFactory.isJunkPath(filePath)) {
                skippedFiles += 1
                continue
            }
            val segments = MediaLibraryEntryFactory.PosixPath.split(filePath)
            val resolvedShare = config.share.trim().ifEmpty { segments.firstOrNull().orEmpty() }
            val entry = MediaLibraryEntryFactory.fromSmbFile(
                host = config.host,
                share = resolvedShare,
                domain = config.domain,
                username = config.username,
                filePath = filePath
            )
            mediaRepository.upsertScanned(entry.media)
            if (entry.episodes.isEmpty()) {
                importedMovies += 1
                importedIds += entry.media.id
            } else {
                if (touchedShows.add(entry.media.id)) importedShows += 1
                importedEpisodes += entry.episodes.size
                episodesByShow.getOrPut(entry.media.id) { mutableListOf() } += entry.episodes
            }
        }

        if (importedMovies == 0 && importedEpisodes == 0) {
            throw LibraryImportError.NoVideoFilesFound()
        }

        for ((showId, episodes) in episodesByShow) {
            episodeRepository.upsertAll(episodes)
            val finalId = mediaRepository.consolidateTvShow(showId, episodeRepository)
            importedIds += finalId
        }

        return NetworkLibraryImportResult(
            totalFiles = discoveredFiles.size,
            importedMovies = importedMovies,
            importedShows = importedShows,
            importedEpisodes = importedEpisodes,
            skippedFiles = skippedFiles,
            importedMediaIds = importedIds.toList()
        )
    }
}

/**
 * WebDAV 目录递归导入服务。
 */
class WebDavLibraryImportService(
    private val webDavService: WebDavService,
    private val mediaRepository: MediaRepository,
    private val episodeRepository: EpisodeRepository
) {
    suspend fun importSelectedPaths(
        config: WebDavConfig,
        selectedPaths: List<String>,
        onProgress: ((String) -> Unit)? = null
    ): NetworkLibraryImportResult {
        val cleanedSelection = selectedPaths.map { it.trim() }.filter { it.isNotEmpty() }
        if (cleanedSelection.isEmpty()) throw LibraryImportError.EmptySelection()

        val discoveredFiles = mutableListOf<String>()
        val visitedDirs = mutableSetOf<String>()
        val seenFiles = mutableSetOf<String>()

        suspend fun walkDirectory(dirPath: String, depth: Int) {
            if (depth > 16) return
            val normDir = WebDavService.fixSlashes(dirPath)
            if (!visitedDirs.add(normDir)) return
            onProgress?.invoke("正在扫描 WebDAV 目录：$normDir")
            val entries = webDavService.listDir(config, normDir)
            for (entry in entries) {
                if (entry.isDirectory) {
                    walkDirectory(entry.path, depth + 1)
                } else if (MediaLibraryEntryFactory.isVideoPath(entry.name)) {
                    val normFile = "/" + MediaLibraryEntryFactory.PosixPath.normalize(entry.path).trimStart('/')
                    if (seenFiles.add(normFile)) {
                        discoveredFiles += normFile
                    }
                }
            }
        }

        for (rawSelected in cleanedSelection) {
            val looksLikeDir = rawSelected.endsWith("/") || !MediaLibraryEntryFactory.isVideoPath(rawSelected)
            if (looksLikeDir) {
                walkDirectory(rawSelected, depth = 0)
            } else {
                val normFile = "/" + MediaLibraryEntryFactory.PosixPath.normalize(rawSelected).trimStart('/')
                if (seenFiles.add(normFile)) discoveredFiles += normFile
            }
        }

        if (discoveredFiles.isEmpty()) throw LibraryImportError.NoVideoFilesFound()

        var importedMovies = 0
        var importedShows = 0
        var importedEpisodes = 0
        var skippedFiles = 0
        val importedIds = linkedSetOf<String>()
        val touchedShows = linkedSetOf<String>()
        val episodesByShow = linkedMapOf<String, MutableList<Episode>>()
        val baseUrl = config.normalizedBaseUrl

        for (filePath in discoveredFiles) {
            if (MediaLibraryEntryFactory.isJunkPath(filePath)) {
                skippedFiles += 1
                continue
            }
            val entry = MediaLibraryEntryFactory.fromWebDavFile(
                baseUrl = baseUrl,
                filePath = filePath
            )
            mediaRepository.upsertScanned(entry.media)
            if (entry.episodes.isEmpty()) {
                importedMovies += 1
                importedIds += entry.media.id
            } else {
                if (touchedShows.add(entry.media.id)) importedShows += 1
                importedEpisodes += entry.episodes.size
                episodesByShow.getOrPut(entry.media.id) { mutableListOf() } += entry.episodes
            }
        }

        if (importedMovies == 0 && importedEpisodes == 0) {
            throw LibraryImportError.NoVideoFilesFound()
        }

        for ((showId, episodes) in episodesByShow) {
            episodeRepository.upsertAll(episodes)
            val finalId = mediaRepository.consolidateTvShow(showId, episodeRepository)
            importedIds += finalId
        }

        return NetworkLibraryImportResult(
            totalFiles = discoveredFiles.size,
            importedMovies = importedMovies,
            importedShows = importedShows,
            importedEpisodes = importedEpisodes,
            skippedFiles = skippedFiles,
            importedMediaIds = importedIds.toList()
        )
    }
}

/**
 * OpenList 目录递归导入服务。
 */
class OpenListLibraryImportService(
    private val openListService: OpenListService,
    private val mediaRepository: MediaRepository,
    private val episodeRepository: EpisodeRepository
) {
    suspend fun importSelectedPaths(
        config: OpenListConfig,
        selectedPaths: List<String>,
        onProgress: ((String) -> Unit)? = null
    ): NetworkLibraryImportResult {
        val cleanedSelection = selectedPaths.map { it.trim() }.filter { it.isNotEmpty() }
        if (cleanedSelection.isEmpty()) throw LibraryImportError.EmptySelection()

        val discoveredFiles = mutableListOf<String>()
        val visitedDirs = mutableSetOf<String>()
        val seenFiles = mutableSetOf<String>()

        suspend fun walkDirectory(dirPath: String, depth: Int) {
            if (depth > 16) return
            val normDir = OpenListService.normalizeDirPath(dirPath)
            if (!visitedDirs.add(normDir)) return
            onProgress?.invoke("正在扫描 OpenList 目录：$normDir")
            val entries = openListService.listDir(config, normDir)
            for (entry in entries) {
                if (entry.isDirectory) {
                    walkDirectory(entry.path, depth + 1)
                } else if (MediaLibraryEntryFactory.isVideoPath(entry.name)) {
                    val normFile = "/" + MediaLibraryEntryFactory.PosixPath.normalize(entry.path).trimStart('/')
                    if (seenFiles.add(normFile)) {
                        discoveredFiles += normFile
                    }
                }
            }
        }

        for (rawSelected in cleanedSelection) {
            val looksLikeDir = rawSelected.endsWith("/") || !MediaLibraryEntryFactory.isVideoPath(rawSelected)
            if (looksLikeDir) {
                walkDirectory(rawSelected, depth = 0)
            } else {
                val normFile = "/" + MediaLibraryEntryFactory.PosixPath.normalize(rawSelected).trimStart('/')
                if (seenFiles.add(normFile)) discoveredFiles += normFile
            }
        }

        if (discoveredFiles.isEmpty()) throw LibraryImportError.NoVideoFilesFound()

        var importedMovies = 0
        var importedShows = 0
        var importedEpisodes = 0
        var skippedFiles = 0
        val importedIds = linkedSetOf<String>()
        val touchedShows = linkedSetOf<String>()
        val episodesByShow = linkedMapOf<String, MutableList<Episode>>()
        val baseUrl = config.normalizedBaseUrl

        for (filePath in discoveredFiles) {
            if (MediaLibraryEntryFactory.isJunkPath(filePath)) {
                skippedFiles += 1
                continue
            }
            val entry = MediaLibraryEntryFactory.fromOpenListFile(
                baseUrl = baseUrl,
                filePath = filePath
            )
            mediaRepository.upsertScanned(entry.media)
            if (entry.episodes.isEmpty()) {
                importedMovies += 1
                importedIds += entry.media.id
            } else {
                if (touchedShows.add(entry.media.id)) importedShows += 1
                importedEpisodes += entry.episodes.size
                episodesByShow.getOrPut(entry.media.id) { mutableListOf() } += entry.episodes
            }
        }

        if (importedMovies == 0 && importedEpisodes == 0) {
            throw LibraryImportError.NoVideoFilesFound()
        }

        for ((showId, episodes) in episodesByShow) {
            episodeRepository.upsertAll(episodes)
            val finalId = mediaRepository.consolidateTvShow(showId, episodeRepository)
            importedIds += finalId
        }

        return NetworkLibraryImportResult(
            totalFiles = discoveredFiles.size,
            importedMovies = importedMovies,
            importedShows = importedShows,
            importedEpisodes = importedEpisodes,
            skippedFiles = skippedFiles,
            importedMediaIds = importedIds.toList()
        )
    }
}

/**
 * Emby 媒体库一键导入服务。
 */
class EmbyLibraryImportService(
    private val embyService: EmbyService,
    private val mediaRepository: MediaRepository,
    private val episodeRepository: EpisodeRepository
) {
    suspend fun importLibrary(
        config: EmbyConfig,
        onProgress: ((String) -> Unit)? = null
    ): EmbyImportResult {
        onProgress?.invoke("正在连接 Emby 服务器…")
        val session = embyService.authenticate(config)
        onProgress?.invoke("正在拉取 Emby 媒体库条目…")
        val items = embyService.fetchLibrary(session)

        var importedMovies = 0
        var importedShows = 0
        var importedEpisodes = 0
        val importedIds = linkedSetOf<String>()

        for ((index, item) in items.withIndex()) {
            if (!item.isMovie && !item.isSeries) continue
            if (index % 10 == 0) {
                onProgress?.invoke("正在同步 Emby 条目（${index + 1}/${items.size}）…")
            }
            val poster = if (item.hasPrimaryImage) embyService.primaryImageUrl(session, item.id) else null
            val backdrop = if (item.hasBackdropImage) embyService.backdropImageUrl(session, item.id) else null
            val media = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
                baseUrl = session.serverBaseUrl,
                itemId = item.id,
                name = item.name,
                isSeries = item.isSeries,
                overview = item.overview,
                year = item.productionYear,
                rating = item.communityRating,
                posterUrl = poster,
                backdropUrl = backdrop
            )
            mediaRepository.upsertScanned(media)
            importedIds += media.id

            if (item.isSeries) {
                importedShows += 1
                val episodes = embyService.fetchEpisodes(session, item.id)
                val mapped = episodes.mapIndexed { epIdx, ep ->
                    MediaLibraryEntryFactory.fromEmbyEpisode(
                        showId = media.id,
                        itemId = ep.id,
                        seasonNumber = ep.parentIndexNumber ?: 1,
                        episodeNumber = ep.indexNumber ?: (epIdx + 1),
                        title = ep.name
                    )
                }
                if (mapped.isNotEmpty()) {
                    episodeRepository.upsertAll(mapped)
                    importedEpisodes += mapped.size
                }
            } else {
                importedMovies += 1
            }
        }

        return EmbyImportResult(
            importedMovies = importedMovies,
            importedShows = importedShows,
            importedEpisodes = importedEpisodes,
            importedMediaIds = importedIds.toList()
        )
    }
}

/**
 * 批量元数据补全服务：为指定媒体或缺失海报的条目补充 TMDB 元数据，并强制保留原 `detailsJson["source"]`。
 */
class LibraryMetadataSyncService(
    internal val mediaRepository: MediaRepository,
    internal val episodeRepository: EpisodeRepository,
    internal val tmdbService: TmdbMetadataService?,
    internal val http: HttpTransport,
    internal val offlineCatalog: OfflineMetadataCatalog? = null
) {
    suspend fun enrichByIds(
        mediaIds: List<String>,
        tmdbApiKey: String,
        llmSettings: LlmSettings? = null,
        onProgress: ((Int, Int, String) -> Unit)? = null
    ): LibraryMetadataSyncResult {
        val cleanKey = tmdbApiKey.trim()
        if (mediaIds.isEmpty()) {
            return LibraryMetadataSyncResult(0, 0, 0)
        }
        val service = tmdbService
        if (cleanKey.isEmpty() && offlineCatalog == null) {
            return LibraryMetadataSyncResult(mediaIds.size, 0, mediaIds.size)
        }

        var enriched = 0
        var failed = 0
        val distinctIds = mediaIds.distinct()
        for ((idx, mediaId) in distinctIds.withIndex()) {
            val media = mediaRepository.findById(mediaId) ?: continue
            onProgress?.invoke(idx + 1, distinctIds.size, media.title)
            try {
                var queryTitle = MediaLibraryEntryFactory.cleanTitle(media.title).ifEmpty { media.title }

                // 0. 优先检索本地离线 SQLite 元数据库（0 费用、毫秒级、断网可用）
                val offlineHit = offlineCatalog?.searchBestMatch(
                    query = queryTitle,
                    type = media.type,
                    year = media.year.ifBlank { null },
                    imageBaseUrl = service?.imageRootUrl ?: TmdbMetadataService.DEFAULT_IMAGE_BASE_URL
                )
                if (offlineHit != null) {
                    val hydrated = media.copy(
                        title = offlineHit.title.ifBlank { media.title },
                        year = offlineHit.year.ifBlank { media.year },
                        type = if (offlineHit.type != MediaType.UNKNOWN) offlineHit.type else media.type,
                        overview = offlineHit.overview.ifBlank { media.overview.orEmpty() }.ifBlank { null },
                        posterPath = offlineHit.posterPath ?: media.posterPath,
                        backdropPath = offlineHit.backdropPath ?: media.backdropPath,
                        rating = offlineHit.rating ?: media.rating,
                        genres = offlineHit.genres.ifEmpty { media.genres },
                        tmdbId = offlineHit.tmdbId.takeIf { it > 0 } ?: media.tmdbId,
                        releaseDate = offlineHit.releaseDate ?: media.releaseDate,
                        lastUpdated = FilmlyDateCoding.nowString()
                    )
                    mediaRepository.upsert(hydrated)
                    enriched += 1
                    continue
                }

                if (service == null || cleanKey.isEmpty()) {
                    failed += 1
                    continue
                }

                var searchHits = service.searchAll(queryTitle, cleanKey, media.type)
                if (searchHits.isEmpty() && llmSettings != null) {
                    val recognized = recognizeTitleWithLlm(media.title, llmSettings)
                    if (!recognized.isNullOrBlank() && recognized != queryTitle) {
                        queryTitle = recognized
                        searchHits = service.searchAll(queryTitle, cleanKey, media.type)
                    }
                }
                val mediaYearInt = media.year.toIntOrNull()
                val bestHit = searchHits.firstOrNull { hit ->
                    val hitYear = hit.releaseDate.take(4).toIntOrNull()
                    mediaYearInt == null || hitYear == null || abs(hitYear - mediaYearInt) <= 1
                } ?: searchHits.firstOrNull()

                if (bestHit == null) {
                    failed += 1
                    continue
                }
                val payload = service.fetchManualMatchPayload(
                    media = media,
                    tmdbId = bestHit.id,
                    type = bestHit.type,
                    apiKey = cleanKey
                )
                if (payload == null) {
                    failed += 1
                    continue
                }
                val preservedDetails = LibraryConsolidation.preservingSource(
                    existingDetailsJson = media.detailsJson,
                    enrichedDetailsJson = payload.detailsJson
                )
                val hydrated = Media.fromStored(
                    id = media.id,
                    title = payload.title.ifBlank { media.title },
                    year = payload.year.ifBlank { media.year },
                    type = payload.type.rawValue,
                    path = media.path,
                    fullPath = media.fullPath,
                    posterPath = payload.posterPath ?: media.posterPath,
                    rating = payload.rating ?: media.rating,
                    details = preservedDetails,
                    fileHash = media.fileHash,
                    dateAdded = media.dateAdded,
                    lastUpdated = FilmlyDateCoding.nowString(),
                    isFavorite = media.isFavorite
                )
                mediaRepository.upsert(hydrated)

                if (payload.type == MediaType.TV) {
                    val existingEpisodes = episodeRepository.listByShowId(media.id)
                    val seasons = existingEpisodes.map { it.seasonNumber }.distinct()
                    if (seasons.isNotEmpty()) {
                        val updatedEpisodes = mutableListOf<Episode>()
                        for (season in seasons) {
                            val tmdbEpisodes = runCatching {
                                service.fetchSeasonEpisodes(bestHit.id, season, cleanKey)
                            }.getOrDefault(emptyMap())
                            if (tmdbEpisodes.isEmpty()) continue
                            for (ep in existingEpisodes.filter { it.seasonNumber == season }) {
                                val detail = tmdbEpisodes[ep.episodeNumber]
                                if (detail != null && detail.name.isNotBlank()) {
                                    updatedEpisodes += ep.copy(title = detail.name)
                                }
                            }
                        }
                        if (updatedEpisodes.isNotEmpty()) {
                            episodeRepository.upsertAll(updatedEpisodes)
                        }
                    }
                }
                enriched += 1
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                failed += 1
            }
        }

        mediaRepository.consolidateAllTvShows(episodeRepository)
        return LibraryMetadataSyncResult(
            total = distinctIds.size,
            enriched = enriched,
            failed = failed
        )
    }

    private suspend fun recognizeTitleWithLlm(rawTitle: String, settings: LlmSettings): String? {
        val client = LlmClientFactory.createActive(settings, http) ?: return null
        val response = runCatching {
            client.complete(
                LlmRequest(
                    messages = listOf(
                        LlmMessage(
                            LlmRole.SYSTEM,
                            "You extract clean movie or TV show titles from noisy filenames. Reply ONLY with the clean title string, no quotes or year."
                        ),
                        LlmMessage(LlmRole.USER, rawTitle)
                    ),
                    temperature = 0.0,
                    maxOutputTokens = 64
                )
            )
        }.getOrNull() ?: return null
        return response.text.trim().lineSequence().firstOrNull()?.trim()?.takeIf { it.isNotEmpty() }
    }
}
