package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.media.DiscoveredVideoEntry
import com.openfilmly.core.media.LibraryMetadataSyncService
import com.openfilmly.core.media.LibraryScannerService
import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.media.OfflineCatalogEntry
import com.openfilmly.core.media.OfflineMetadataCatalog
import com.openfilmly.core.media.SubtitleDiscoveryService
import com.openfilmly.core.media.SubtitleParser
import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaPipelineTests {

    @Test
    fun `title cleanup handles movie, tv episode, chinese naming and samples`() {
        val movie = TitleCleanup.parse("/Movies/Dune.Part.Two.2024.2160p.WEB-DL.H265.Atmos.mkv")
        assertEquals("Dune Part Two", movie.title)
        assertEquals("2024", movie.year)
        assertEquals(MediaType.MOVIE, movie.inferredType)
        assertFalse(movie.isExtraOrSample)

        val tv = TitleCleanup.parse("/TV/Shogun/Shogun.2024.S01E03.1080p.DDP5.1.mkv", "Shogun")
        assertEquals("Shogun", tv.title)
        assertEquals(1, tv.seasonNumber)
        assertEquals(3, tv.episodeNumber)
        assertEquals(MediaType.TV, tv.inferredType)

        val cnTv = TitleCleanup.parse("繁花 第08集 1080P.mp4", "繁花")
        assertEquals(8, cnTv.episodeNumber)
        assertEquals(MediaType.TV, cnTv.inferredType)

        val sample = TitleCleanup.parse("Inception.2010.sample.1080p.mkv")
        assertTrue(sample.isExtraOrSample)
    }

    @Test
    fun `subtitle parser supports srt vtt and ass formats plus sidecar discovery`() {
        val srt = """
            1
            00:00:01,500 --> 00:00:04,200
            欢迎来到 <b>开放影库</b>
            
            2
            00:00:05,000 --> 00:00:08,000
            时间轴测试成功
        """.trimIndent()
        val srtCues = SubtitleParser.parse(srt, "srt")
        assertEquals(2, srtCues.size)
        assertEquals(1500, srtCues[0].startMs)
        assertEquals("欢迎来到 开放影库", srtCues[0].text)

        val ass = """
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:10.50,0:00:14.00,Default,,0,0,0,,{\pos(200,400)}你好，安德烈\N第二行
        """.trimIndent()
        val assCues = SubtitleParser.parse(ass, "ass")
        assertEquals(1, assCues.size)
        assertEquals(10500, assCues[0].startMs)
        assertTrue(assCues[0].text.contains("你好，安德烈"))

        val vtt = """
            WEBVTT

            00:02.000 --> 00:04.500
            VTT line
        """.trimIndent()
        val vttCues = SubtitleParser.parse(vtt, "vtt")
        assertEquals(1, vttCues.size)
        assertEquals(2000, vttCues[0].startMs)

        val matched = SubtitleDiscoveryService.findSidecarSubtitles(
            "/movies/BladeRunner2049.mkv",
            listOf(
                "/movies/BladeRunner2049.en.srt",
                "/movies/BladeRunner2049.chs.ass",
                "/movies/OtherMovie.srt"
            )
        )
        assertEquals(2, matched.size)
        assertEquals("zh", matched.first().language)
    }

    @Test
    fun `shelf classifier and scanner ingest movies episodes and tmdb enrichment`() = runTest {
        val mockHttp = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                val payload = """
                    {
                      "results": [
                        {
                          "id": 438631,
                          "title": "沙丘2",
                          "release_date": "2024-03-08",
                          "overview": "保罗在厄拉科斯集结弗雷曼人。",
                          "poster_path": "/dune2.jpg",
                          "vote_average": 8.3,
                          "genre_ids": [878, 12]
                        }
                      ]
                    }
                """.trimIndent()
                return HttpResponse(200, body = payload.encodeToByteArray())
            }
        }

        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(db)
        val epRepo = EpisodeRepository(db)
        val tmdb = TmdbMetadataService(mockHttp)
        val scanner = LibraryScannerService(mediaRepo, epRepo, tmdb)

        val summary = scanner.ingestEntries(
            entries = listOf(
                DiscoveredVideoEntry("/movies/Dune.Part.Two.2024.2160p.mkv"),
                DiscoveredVideoEntry("/tv/TheLastOfUs/The.Last.of.Us.S01E01.mkv", parentFolder = "The Last of Us"),
                DiscoveredVideoEntry("/tv/TheLastOfUs/The.Last.of.Us.S01E02.mkv", parentFolder = "The Last of Us"),
                DiscoveredVideoEntry("/movies/Dune.sample.mkv")
            ),
            tmdbApiKey = "demo-tmdb-key"
        )

        assertEquals(4, summary.scannedFiles)
        assertEquals(1, summary.importedMovies)
        assertEquals(1, summary.importedShows)
        assertEquals(2, summary.importedEpisodes)
        assertEquals(1, summary.skippedSamples)

        val all = mediaRepo.all()
        assertEquals(2, all.size)
        assertEquals(
            LibraryShelf.ANIME,
            LibraryShelfClassifier.classify(
                Media(id = "a", title = "千与千寻", type = MediaType.MOVIE, path = "/anime/test.mkv", genres = listOf("动画"))
            )
        )
        db.driver.close()
    }

    @Test
    fun `offline metadata catalog and llamacpp preset work without api keys`() = runTest {
        val catalogDriver = JdbcSqlDriver(":memory:")
        val catalog = OfflineMetadataCatalog(catalogDriver)
        catalog.upsert(
            OfflineCatalogEntry(
                tmdbId = 157336,
                mediaType = MediaType.MOVIE,
                title = "星际穿越",
                originalTitle = "Interstellar",
                year = "2014",
                overview = "穿越虫洞寻找人类新家园。",
                posterPath = "/interstellar.jpg",
                rating = "8.7",
                genres = listOf("科幻")
            ),
            popularity = 99.0
        )
        assertEquals(1, catalog.entryCount())

        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(db)
        val epRepo = EpisodeRepository(db)
        mediaRepo.upsert(Media(id = "m-off", title = "Interstellar", year = "2014", type = MediaType.MOVIE, path = "/Movies/interstellar.mkv"))
        val noopHttp = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse = HttpResponse(404)
        }
        val sync = LibraryMetadataSyncService(mediaRepo, epRepo, TmdbMetadataService(noopHttp), noopHttp, catalog)
        val res = sync.enrichByIds(listOf("m-off"), tmdbApiKey = "")
        assertEquals(1, res.enriched)
        assertEquals("星际穿越", mediaRepo.findById("m-off")?.title)

        assertFalse(LlmProviderPresets.llamacpp.requiresApiKey)
        assertTrue(LlmProviderPresets.isLocalProvider(LlmProviderPresets.llamacpp.id))
        assertTrue(LlmProviderPresets.isCompactLocalModel(LlmProviderPresets.llamacpp.id, "qwen3.5-0.8b-instruct"))

        db.driver.close()
        catalogDriver.close()
    }
}
