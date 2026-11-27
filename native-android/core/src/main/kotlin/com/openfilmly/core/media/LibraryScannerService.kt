package com.openfilmly.core.media

import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import java.io.File
import java.security.MessageDigest

/**
 * 媒体库文件扫描服务：扫描本地目录，过滤样本/花絮，聚类电影与剧集，并支持可选 TMDB 刮削入库。
 */
data class DiscoveredVideoEntry(
    val path: String,
    val fullPath: String = path,
    val parentFolder: String? = null
)

data class LibraryScanSummary(
    val scannedFiles: Int,
    val importedMovies: Int,
    val importedShows: Int,
    val importedEpisodes: Int,
    val skippedSamples: Int
)

/**
 * 与 Swift/Flutter 对齐的本地文件夹扫描汇总结果（返回已入库媒体 ID 集合供后续刮削与清理）。
 */
data class LibraryScanResult(
    val totalFiles: Int,
    val importedMovies: Int,
    val importedShows: Int,
    val importedEpisodes: Int,
    val skippedFiles: Int,
    val importedMediaIds: List<String>
)

class LibraryScannerService(
    private val mediaRepository: MediaRepository,
    private val episodeRepository: EpisodeRepository,
    private val tmdbService: TmdbMetadataService? = null
) {
    /**
     * 扫描指定本地目录列表，过滤样本文件并按 Flutter `MediaLibraryEntryFactory` 规则聚类入库。
     */
    suspend fun scanFolders(folders: List<String>): LibraryScanResult {
        var totalFiles = 0
        var importedMovies = 0
        var importedShows = 0
        var importedEpisodes = 0
        var skippedFiles = 0
        val importedIds = linkedSetOf<String>()
        val touchedShowIds = linkedSetOf<String>()
        val pendingEpisodesByShow = linkedMapOf<String, MutableList<Episode>>()
        val seenPaths = mutableSetOf<String>()

        for (rawFolder in folders) {
            val rootDir = File(rawFolder)
            if (!rootDir.exists() || !rootDir.isDirectory) continue
            val libraryRoot = MediaLibraryEntryFactory.PosixPath.normalize(rootDir.absolutePath)
            val files = rootDir.walkTopDown()
                .onEnter { dir -> !dir.name.startsWith(".") }
                .filter { it.isFile }
                .sortedBy { it.absolutePath }
                .toList()
            for (file in files) {
                val normalized = MediaLibraryEntryFactory.PosixPath.normalize(file.absolutePath)
                if (!MediaLibraryEntryFactory.isVideoPath(normalized)) continue
                if (!seenPaths.add(normalized)) continue
                totalFiles += 1
                if (MediaLibraryEntryFactory.isJunkPath(normalized)) {
                    skippedFiles += 1
                    continue
                }
                val entry = MediaLibraryEntryFactory.fromLocalPath(
                    filePath = normalized,
                    libraryRoot = libraryRoot
                )
                mediaRepository.upsertScanned(entry.media)
                if (entry.episodes.isEmpty()) {
                    importedMovies += 1
                    importedIds += entry.media.id
                } else {
                    if (touchedShowIds.add(entry.media.id)) {
                        importedShows += 1
                    }
                    importedEpisodes += entry.episodes.size
                    pendingEpisodesByShow.getOrPut(entry.media.id) { mutableListOf() } += entry.episodes
                }
            }
        }

        for ((showId, episodes) in pendingEpisodesByShow) {
            episodeRepository.upsertAll(episodes)
            val finalShowId = mediaRepository.consolidateTvShow(showId, episodeRepository)
            importedIds += finalShowId
        }

        return LibraryScanResult(
            totalFiles = totalFiles,
            importedMovies = importedMovies,
            importedShows = importedShows,
            importedEpisodes = importedEpisodes,
            skippedFiles = skippedFiles,
            importedMediaIds = importedIds.toList()
        )
    }
    suspend fun scanDirectory(
        directoryPath: String,
        tmdbApiKey: String = ""
    ): LibraryScanSummary {
        val root = File(directoryPath)
        if (!root.exists()) {
            return LibraryScanSummary(0, 0, 0, 0, 0)
        }

        val entries = root.walkTopDown()
            .filter { it.isFile && TitleCleanup.isVideoFile(it.name) }
            .map { file ->
                DiscoveredVideoEntry(
                    path = file.absolutePath,
                    fullPath = file.absolutePath,
                    parentFolder = file.parentFile?.name
                )
            }
            .toList()

        return ingestEntries(entries, tmdbApiKey)
    }

    suspend fun ingestEntries(
        entries: List<DiscoveredVideoEntry>,
        tmdbApiKey: String = ""
    ): LibraryScanSummary {
        var skipped = 0
        var movieCount = 0
        val showMap = linkedMapOf<String, MutableList<Pair<DiscoveredVideoEntry, ParsedMediaFilename>>>()
        val movies = mutableListOf<Pair<DiscoveredVideoEntry, ParsedMediaFilename>>()

        for (entry in entries) {
            if (!TitleCleanup.isVideoFile(entry.path)) continue
            val parsed = TitleCleanup.parse(entry.path, entry.parentFolder)
            if (parsed.isExtraOrSample) {
                skipped++
                continue
            }
            if (parsed.episodeNumber != null) {
                val showKey = "${parsed.title.lowercase()}|${parsed.year}"
                showMap.getOrPut(showKey) { mutableListOf() }.add(entry to parsed)
            } else {
                movies.add(entry to parsed)
            }
        }

        val now = FilmlyDateCoding.nowString()

        for ((entry, parsed) in movies) {
            val id = stableId("movie", entry.path)
            var media = Media(
                id = id,
                title = parsed.title,
                year = parsed.year,
                type = MediaType.MOVIE,
                path = entry.path,
                fullPath = entry.fullPath,
                dateAdded = now,
                lastUpdated = now
            )
            if (tmdbService != null && tmdbApiKey.isNotBlank()) {
                media = tmdbService.enrichMedia(media, tmdbApiKey)
            }
            mediaRepository.upsert(media)
            movieCount++
        }

        var showCount = 0
        var episodeCount = 0
        for ((showKey, epList) in showMap) {
            val representative = epList.first().second
            val showPath = epList.first().first.path.substringBeforeLast('/')
                .ifBlank { "show://$showKey" }
            val showId = stableId("tv", showKey)

            var showMedia = Media(
                id = showId,
                title = representative.title,
                year = representative.year,
                type = MediaType.TV,
                path = showPath,
                fullPath = showPath,
                dateAdded = now,
                lastUpdated = now
            )
            if (tmdbService != null && tmdbApiKey.isNotBlank()) {
                showMedia = tmdbService.enrichMedia(showMedia, tmdbApiKey)
            }
            mediaRepository.upsert(showMedia)
            showCount++

            val episodes = epList.map { (entry, parsed) ->
                Episode(
                    id = stableId("ep", entry.path),
                    showId = showId,
                    seasonNumber = parsed.seasonNumber ?: 1,
                    episodeNumber = parsed.episodeNumber ?: 1,
                    title = "第${parsed.episodeNumber ?: 1}集",
                    path = entry.path,
                    fullPath = entry.fullPath,
                    dateAdded = now
                )
            }
            episodeRepository.upsertAll(episodes)
            episodeCount += episodes.size
        }

        return LibraryScanSummary(
            scannedFiles = entries.size,
            importedMovies = movieCount,
            importedShows = showCount,
            importedEpisodes = episodeCount,
            skippedSamples = skipped
        )
    }

    private fun stableId(prefix: String, input: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray())
        val hex = digest.take(8).joinToString("") { "%02x".format(it) }
        return "$prefix-$hex"
    }
}
