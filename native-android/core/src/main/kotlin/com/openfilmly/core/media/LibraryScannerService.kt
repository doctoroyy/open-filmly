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

class LibraryScannerService(
    private val mediaRepository: MediaRepository,
    private val episodeRepository: EpisodeRepository,
    private val tmdbService: TmdbMetadataService? = null
) {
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
