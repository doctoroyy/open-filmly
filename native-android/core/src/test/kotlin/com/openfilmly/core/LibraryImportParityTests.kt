package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.media.EmbyLibraryImportService
import com.openfilmly.core.media.LibraryConsolidation
import com.openfilmly.core.media.LibraryMetadataSyncService
import com.openfilmly.core.media.LibraryScannerService
import com.openfilmly.core.media.MediaLibraryEntryFactory
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.WebDavLibraryImportService
import com.openfilmly.core.media.consolidateTvShow
import com.openfilmly.core.media.upsertScanned
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.network.EmbyConfig
import com.openfilmly.core.network.EmbyService
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.network.WebDavConfig
import com.openfilmly.core.network.WebDavService
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class LibraryImportParityTests {

    @Test
    fun `tv folder grouping and release season packs resolve consistent show id and episodes`() {
        val e1 = MediaLibraryEntryFactory.fromLocalPath("/library/繁花/Season 1/S01E01.mkv", libraryRoot = "/library")
        val e2 = MediaLibraryEntryFactory.fromLocalPath("/library/繁花/Season 1/S01E02.mkv", libraryRoot = "/library")
        val e3 = MediaLibraryEntryFactory.fromLocalPath("/library/繁花/Season 2/03.mkv", libraryRoot = "/library")

        assertEquals(MediaType.TV, e1.media.type)
        assertEquals(e1.media.id, e2.media.id)
        assertEquals(e1.media.id, e3.media.id)
        assertEquals("繁花", e1.media.title)
        assertEquals(1, e1.episodes.single().seasonNumber)
        assertEquals(1, e1.episodes.single().episodeNumber)
        assertEquals(2, e2.episodes.single().episodeNumber)
        assertEquals(2, e3.episodes.single().seasonNumber)
        assertEquals(3, e3.episodes.single().episodeNumber)

        val shogun = MediaLibraryEntryFactory.fromLocalPath(
            "/library/Shogun (2024)/Shogun.2024.S01E03.1080p.DDP5.1.WEB-DL.H265-Group.mkv",
            libraryRoot = "/library"
        )
        assertEquals(MediaType.TV, shogun.media.type)
        assertEquals("Shogun", shogun.media.title)
        assertEquals("2024", shogun.media.year)
        assertEquals(1, shogun.episodes.single().seasonNumber)
        assertEquals(3, shogun.episodes.single().episodeNumber)
    }

    @Test
    fun `dump folders title cleanup junk filter and numeric episodes match flutter rules`() {
        val dumpMovie = MediaLibraryEntryFactory.fromLocalPath(
            "/Downloads/Dune.Part.Two.2024.2160p.WEB-DL.H265.Atmos.mkv"
        )
        assertEquals(MediaType.MOVIE, dumpMovie.media.type)
        assertEquals("Dune Part Two", dumpMovie.media.title)
        assertEquals("2024", dumpMovie.media.year)

        assertTrue(MediaLibraryEntryFactory.isJunkPath("/Movies/Inception/Inception.2010.sample.1080p.mkv"))
        assertTrue(MediaLibraryEntryFactory.isJunkPath("/Movies/Inception/Trailers/trailer.mp4"))
        assertTrue(MediaLibraryEntryFactory.isJunkPath("/Movies/._Inception.mkv"))
        assertFalse(MediaLibraryEntryFactory.isImportableVideo("/Movies/Inception/sample.mkv"))
        assertTrue(MediaLibraryEntryFactory.isImportableVideo("/Movies/Inception/Inception.2010.mkv"))

        val bareEp = MediaLibraryEntryFactory.fromLocalPath("/TV/Three-Body/01.mp4", libraryRoot = "/TV")
        assertEquals(MediaType.TV, bareEp.media.type)
        assertEquals(1, bareEp.episodes.single().seasonNumber)
        assertEquals(1, bareEp.episodes.single().episodeNumber)
    }

    @Test
    fun `local libraryRoot prevents ancestor folder year leakage`() {
        val entry = MediaLibraryEntryFactory.fromLocalPath(
            filePath = "/data/user/2018/backup/MyLibrary/ClassicFilm.mkv",
            libraryRoot = "/data/user/2018/backup/MyLibrary"
        )
        assertEquals(MediaType.MOVIE, entry.media.type)
        assertEquals("ClassicFilm", entry.media.title)
        assertEquals("", entry.media.year)
    }

    @Test
    fun `smb webdav and emby factory entry shapes match cross platform contract`() {
        val smb = MediaLibraryEntryFactory.fromSmbFile(
            host = "192.168.1.10",
            share = "media",
            domain = "WORKGROUP",
            username = "nas",
            filePath = "/media/TV/Severance/Season 1/Severance.S01E02.mkv"
        )
        assertEquals(MediaType.TV, smb.media.type)
        assertTrue(smb.media.id.startsWith("tv:smb:"))
        assertEquals("smb://192.168.1.10/media/TV/Severance/Season 1/Severance.S01E02.mkv", smb.episodes.single().id)
        val smbSource = Json.parseToJsonElement(smb.media.detailsJson!!).jsonObject["source"]!!.jsonObject
        assertEquals("smb", smbSource["kind"]!!.jsonPrimitive.content)
        assertEquals("WORKGROUP", smbSource["domain"]!!.jsonPrimitive.content)

        val dav = MediaLibraryEntryFactory.fromWebDavFile(
            baseUrl = "https://dav.example.com/dav",
            filePath = "/Movies/Spirited.Away.2001.1080p.mkv"
        )
        assertEquals(MediaType.MOVIE, dav.media.type)
        assertEquals("webdav|https://dav.example.com/dav|Movies/Spirited.Away.2001.1080p.mkv", dav.media.id)
        val davSource = Json.parseToJsonElement(dav.media.detailsJson!!).jsonObject["source"]!!.jsonObject
        assertEquals("webdav", davSource["kind"]!!.jsonPrimitive.content)

        val emby = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
            baseUrl = "http://emby.local:8096/",
            itemId = "item-42",
            name = "Blade Runner 2049",
            isSeries = false,
            year = 2017,
            rating = 8.1
        )
        assertEquals("emby|http://emby.local:8096|item-42", emby.id)
        val embySource = Json.parseToJsonElement(emby.detailsJson!!).jsonObject["source"]!!.jsonObject
        assertEquals("emby", embySource["kind"]!!.jsonPrimitive.content)
        assertEquals("item-42", embySource["itemId"]!!.jsonPrimitive.content)
    }

    @Test
    fun `webdav buildFileUrl and listDir avoid subpath prefix duplication`() = runTest {
        assertEquals(
            "https://nas.local:5006/dav/Movies/Foo%20Bar.mkv",
            WebDavService.buildFileUrl("https://nas.local:5006/dav/", "/Movies/Foo Bar.mkv")
        )
        val xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>/dav/Movies/</D:href>
                <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
              </D:response>
              <D:response>
                <D:href>/dav/Movies/Dune.2021.mkv</D:href>
                <D:propstat><D:prop><D:getcontentlength>1024</D:getcontentlength><D:resourcetype/></D:prop></D:propstat>
              </D:response>
            </D:multistatus>
        """.trimIndent()
        val mockHttp = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                return HttpResponse(207, body = xml.encodeToByteArray())
            }
        }
        val service = WebDavService(mockHttp)
        val entries = service.listDir(WebDavConfig("https://nas.local:5006/dav"), "/Movies")
        assertEquals(1, entries.size)
        assertEquals("Dune.2021.mkv", entries.single().name)
        assertEquals("/Movies/Dune.2021.mkv", entries.single().path)
    }

    @Test
    fun `local scanFolders upsertScanned duplicate episodes and consolidation parity`() = runTest {
        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(db)
        val epRepo = EpisodeRepository(db)

        val tempRoot = Files.createTempDirectory("filmly_scan_parity").toFile()
        try {
            val movieDir = File(tempRoot, "Movies").apply { mkdirs() }
            File(movieDir, "The.Matrix.1999.1080p.BluRay.mkv").writeText("video")
            File(movieDir, "The.Matrix.1999.sample.mkv").writeText("junk")
            val tvS1 = File(tempRoot, "Andor/Season 1").apply { mkdirs() }
            File(tvS1, "Andor.S01E01.mkv").writeText("ep1")
            File(tvS1, "Andor.S01E01.repack.mkv").writeText("ep1-copy")

            val scanner = LibraryScannerService(mediaRepo, epRepo)
            val result = scanner.scanFolders(listOf(tempRoot.absolutePath))

            assertEquals(4, result.totalFiles)
            assertEquals(1, result.skippedFiles)
            assertEquals(1, result.importedMovies)
            assertEquals(2, result.importedEpisodes)

            val showId = "tv:andor"
            val eps = epRepo.listByShowId(showId)
            assertEquals(2, eps.size) // 重复同集不同路径均保留

            // 模拟已有刮削元数据再次扫描不应覆盖海报与 TMDB ID
            val enrichedShow = mediaRepo.findById(showId)!!.copy(
                posterPath = "https://img/poster.jpg",
                tmdbId = 83867
            )
            mediaRepo.upsert(enrichedShow)
            mediaRepo.upsertScanned(
                MediaLibraryEntryFactory.fromLocalPath(File(tvS1, "Andor.S01E02.mkv").absolutePath, tempRoot.absolutePath).media
            )
            val afterRescan = mediaRepo.findById(showId)!!
            assertEquals("https://img/poster.jpg", afterRescan.posterPath)
            assertEquals(83867, afterRescan.tmdbId)

            // 合并同作用域下重名/多季剧集
            val duplicateShow = enrichedShow.copy(
                id = "tv:andor-dup",
                title = "Andor",
                posterPath = null,
                tmdbId = 83867
            )
            mediaRepo.upsert(duplicateShow)
            val dupEp = eps.first().copy(id = "dup-ep-1", showId = "tv:andor-dup", episodeNumber = 3)
            epRepo.upsert(dupEp)
            val winnerId = mediaRepo.consolidateTvShow("tv:andor-dup", epRepo)
            assertEquals(showId, winnerId)
            assertEquals(3, epRepo.listByShowId(showId).size)
        } finally {
            tempRoot.deleteRecursively()
            db.driver.close()
        }
    }

    @Test
    fun `webdav import and emby import preserve source after tmdb metadata sync`() = runTest {
        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(db)
        val epRepo = EpisodeRepository(db)

        val mockHttp = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                val u = request.url
                return when {
                    u.endsWith("/Users/AuthenticateByName") -> HttpResponse(
                        200,
                        body = """{"AccessToken":"tok-1","User":{"Id":"u-1"}}""".encodeToByteArray()
                    )
                    u.contains("/Users/u-1/Items") -> HttpResponse(
                        200,
                        body = """
                            {
                              "Items":[
                                {"Id":"m-1","Name":"Dune","Type":"Movie","ProductionYear":2021,"ImageTags":{"Primary":"p1"}}
                              ],
                              "TotalRecordCount":1
                            }
                        """.trimIndent().encodeToByteArray()
                    )
                    u.contains("/search/movie") -> HttpResponse(
                        200,
                        body = """
                            {"results":[{"id":438631,"title":"沙丘","release_date":"2021-10-22","overview":"厄拉科斯","poster_path":"/dune.jpg"}]}
                        """.trimIndent().encodeToByteArray()
                    )
                    u.contains("/movie/438631") -> HttpResponse(
                        200,
                        body = """
                            {"id":438631,"title":"沙丘","release_date":"2021-10-22","overview":"厄拉科斯详情","poster_path":"/dune.jpg","backdrop_path":"/bg.jpg","vote_average":8.2,"genres":[{"name":"科幻"}]}
                        """.trimIndent().encodeToByteArray()
                    )
                    u.contains("PROPFIND") || request.method == "PROPFIND" -> {
                        val xml = if (u.endsWith("/dav/") || u.endsWith("/dav")) {
                            """
                            <D:multistatus xmlns:D="DAV:">
                              <D:response><D:href>/dav/Films/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
                            </D:multistatus>
                            """.trimIndent()
                        } else {
                            """
                            <D:multistatus xmlns:D="DAV:">
                              <D:response><D:href>/dav/Films/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
                              <D:response><D:href>/dav/Films/Arrival.2016.1080p.mkv</D:href><D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat></D:response>
                            </D:multistatus>
                            """.trimIndent()
                        }
                        HttpResponse(207, body = xml.encodeToByteArray())
                    }
                    else -> HttpResponse(404)
                }
            }
        }

        val davImporter = WebDavLibraryImportService(WebDavService(mockHttp), mediaRepo, epRepo)
        val davResult = davImporter.importSelectedPaths(WebDavConfig("https://dav.local/dav"), listOf("/Films/"))
        assertEquals(1, davResult.importedMovies)
        assertNotNull(mediaRepo.findById("webdav|https://dav.local/dav|Films/Arrival.2016.1080p.mkv"))

        val embyImporter = EmbyLibraryImportService(EmbyService(mockHttp), mediaRepo, epRepo)
        val embyResult = embyImporter.importLibrary(EmbyConfig("http://emby.local:8096", "admin", "pw"))
        assertEquals(1, embyResult.importedMovies)
        val embyMediaId = embyResult.importedMediaIds.single()

        val syncService = LibraryMetadataSyncService(mediaRepo, epRepo, TmdbMetadataService(mockHttp), mockHttp)
        val syncResult = syncService.enrichByIds(listOf(embyMediaId), tmdbApiKey = "k")
        assertEquals(1, syncResult.enriched)

        val enriched = mediaRepo.findById(embyMediaId)!!
        assertEquals("沙丘", enriched.title)
        assertEquals(438631, enriched.tmdbId)
        val source = Json.parseToJsonElement(enriched.detailsJson!!).jsonObject["source"]?.jsonObject
        assertNotNull(source)
        assertEquals("emby", source!!["kind"]!!.jsonPrimitive.contentOrNull)
        assertEquals("m-1", source["itemId"]!!.jsonPrimitive.contentOrNull)

        db.driver.close()
    }
}
