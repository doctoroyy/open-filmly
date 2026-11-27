package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.LibraryTimestampNormalizer
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.database.SqlRow
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.database.dartLocalString
import com.openfilmly.core.database.flutterCompatibleJson
import com.openfilmly.core.database.libraryString
import com.openfilmly.core.database.normalizedLibraryTimestamp
import com.openfilmly.core.database.normalizedProgressTimestamp
import com.openfilmly.core.database.parseLibraryInstant
import com.openfilmly.core.llm.LlmClient
import com.openfilmly.core.llm.LlmRequest
import com.openfilmly.core.llm.LlmResponse
import com.openfilmly.core.media.LibraryAutoScanResult
import com.openfilmly.core.media.LibraryAutoScanService
import com.openfilmly.core.media.LibraryAutoScanStep
import com.openfilmly.core.media.LibraryConsolidation
import com.openfilmly.core.media.LibraryEnrichmentPlan
import com.openfilmly.core.media.LibraryEntry
import com.openfilmly.core.media.LibraryMetadataSyncResult
import com.openfilmly.core.media.LibraryMetadataSyncService
import com.openfilmly.core.media.LibraryMutationLock
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.MediaLibraryEntryFactory
import com.openfilmly.core.media.MetadataEnrichOptions
import com.openfilmly.core.media.MetadataEnrichProgress
import com.openfilmly.core.media.MetadataMatchMemory
import com.openfilmly.core.media.MetadataMatchRetryPolicy
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.allIds
import com.openfilmly.core.media.consolidateAllTvShows
import com.openfilmly.core.media.enrich
import com.openfilmly.core.media.idsWithoutPoster
import com.openfilmly.core.media.upsertScanned
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.FilmlyDateCoding
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.net.URI
import java.nio.file.Files
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.io.path.createTempDirectory

/**
 * `LibraryAutoScanService`、`MetadataMatchMemory`、`LibraryMetadataEnrichment` 与 `LibraryTimestamps` 的全量对照测试。
 * 覆盖垃圾行清理、占位分集、分集号修复、重复分集、脏标题重推、拆散剧集合并、伪下载目录拆分、
 * TMDB 匹配保留标题、失败记忆退避（1/3/7/30 天）、分阶段刷新与时间戳格式兼容。
 */
class LibraryAutoScanParityTests {

    private data class EnrichCall(
        val ids: List<String>,
        val apiKey: String,
        val llmProviderId: String?,
        val aiEntitled: Boolean,
    )

    private class StubLlm(override val providerId: String) : LlmClient {
        override val modelName: String = "stub-model"
        override suspend fun complete(request: LlmRequest): LlmResponse = LlmResponse(text = "")
    }

    private class ClockBox(initialEpochMs: Long = 1_800_000_000_000L) {
        private val currentMs = AtomicLong(initialEpochMs)
        val nowMs: Long get() = currentMs.get()
        fun advanceDays(days: Double) {
            currentMs.addAndGet((days * 86_400_000.0).toLong())
        }
        fun rewindDays(days: Double) = advanceDays(-days)
    }

    private class FakeTmdbTransport : HttpTransport {
        sealed interface Mode {
            data object Normal : Mode
            data object Offline : Mode
            data class Status(val code: Int) : Mode
        }

        private val matches = LinkedHashMap<String, Int>()
        private val posterless = HashSet<Int>()
        private var mode: Mode = Mode.Normal
        val searchQueries = mutableListOf<String>()
        val detailIds = mutableListOf<Int>()
        val requestHosts = LinkedHashSet<String>()
        private val onSearch = LinkedHashMap<String, suspend () -> Unit>()
        private val onDetails = LinkedHashMap<Int, suspend () -> Unit>()

        fun match(title: String, id: Int, hasPoster: Boolean = true) {
            matches[title] = id
            if (!hasPoster) posterless += id
        }

        fun setMode(mode: Mode) {
            this.mode = mode
        }

        fun hookSearch(title: String, hook: suspend () -> Unit) {
            onSearch[title] = hook
        }

        fun hookDetails(id: Int, hook: suspend () -> Unit) {
            onDetails[id] = hook
        }

        fun resetLog() {
            searchQueries.clear()
            detailIds.clear()
        }

        val requestCount: Int get() = searchQueries.size + detailIds.size

        override suspend fun execute(request: HttpRequest): HttpResponse {
            val uri = URI(request.url)
            uri.host?.let { requestHosts += it }
            val path = uri.path
            val query = parseQueryParam(uri.rawQuery, "query") ?: ""
            val isSearch = path.contains("/search/")
            if (isSearch) {
                searchQueries += query
                onSearch[query]?.invoke()
            } else {
                val id = path.substringAfterLast('/').toIntOrNull() ?: 0
                detailIds += id
                onDetails[id]?.invoke()
            }

            when (val m = mode) {
                Mode.Offline -> throw java.io.IOException("Simulated network offline")
                is Mode.Status -> return HttpResponse(statusCode = m.code, body = "{}".encodeToByteArray())
                Mode.Normal -> Unit
            }

            if (isSearch) {
                val id = matches[query]
                    ?: return HttpResponse(200, body = """{"results":[]}""".encodeToByteArray())
                val body = """{"results":[{"id":$id,"title":"TMDB $id","name":"TMDB $id"}]}"""
                return HttpResponse(200, body = body.encodeToByteArray())
            }
            val id = path.substringAfterLast('/').toIntOrNull() ?: 0
            val poster = if (id in posterless) "null" else "\"/poster$id.jpg\""
            val body = """
                {"id":$id,"title":"TMDB $id","name":"TMDB $id","release_date":"2020-05-06",
                "first_air_date":"2020-05-06","poster_path":$poster,"vote_average":8.1,"overview":"简介",
                "genres":[{"name":"剧情"}]}
            """.trimIndent()
            return HttpResponse(200, body = body.encodeToByteArray())
        }

        private fun parseQueryParam(rawQuery: String?, name: String): String? {
            if (rawQuery.isNullOrEmpty()) return null
            for (part in rawQuery.split('&')) {
                val eq = part.indexOf('=')
                if (eq <= 0) continue
                if (part.substring(0, eq) == name) {
                    return java.net.URLDecoder.decode(part.substring(eq + 1), "UTF-8")
                }
            }
            return null
        }
    }

    private class TestLib(
        val db: AppDatabase,
        val media: MediaRepository,
        val episodes: EpisodeRepository,
        val dir: File? = null,
        val tmdb: FakeTmdbTransport = FakeTmdbTransport(),
        val clock: ClockBox = ClockBox(),
    ) {
        val memory = MetadataMatchMemory(db) { clock.nowMs }

        companion object {
            suspend fun inMemory(): TestLib {
                val db = AppDatabase(JdbcSqlDriver(":memory:"))
                db.ensureInitialized()
                return TestLib(db, MediaRepository(db), EpisodeRepository(db))
            }

            /** 模拟从 Flutter 旧库迁移来的 schema：`episodes.show_id` 外键没有 `ON DELETE CASCADE`。 */
            suspend fun legacyFlutterSchema(): TestLib {
                val dir = createTempDirectory("filmly_autoscan_legacy").toFile()
                val path = File(dir, "open_filmly.db").absolutePath
                val raw = JdbcSqlDriver(path)
                raw.open()
                raw.execute(
                    """
                    CREATE TABLE "media" ("id" TEXT NOT NULL, "title" TEXT NOT NULL, "year" TEXT NOT NULL DEFAULT '',
                    "type" TEXT NOT NULL, "path" TEXT NOT NULL, "full_path" TEXT NULL, "poster_path" TEXT NULL,
                    "rating" TEXT NULL, "details" TEXT NULL, "file_hash" TEXT NULL, "date_added" TEXT NOT NULL,
                    "last_updated" TEXT NOT NULL, "is_favorite" INTEGER NOT NULL DEFAULT 0 CHECK ("is_favorite" IN (0, 1)),
                    PRIMARY KEY ("id"));
                    """.trimIndent()
                )
                raw.execute(
                    """
                    CREATE TABLE "episodes" ("id" TEXT NOT NULL, "show_id" TEXT NOT NULL REFERENCES media (id),
                    "season_number" INTEGER NOT NULL, "episode_number" INTEGER NOT NULL, "title" TEXT NOT NULL DEFAULT '',
                    "path" TEXT NOT NULL, "full_path" TEXT NULL, "date_added" TEXT NOT NULL, PRIMARY KEY ("id"));
                    """.trimIndent()
                )
                raw.execute(
                    """CREATE TABLE "config" ("key" TEXT NOT NULL, "value" TEXT NOT NULL, PRIMARY KEY ("key"));"""
                )
                raw.execute("PRAGMA user_version = 3;")
                raw.close()

                val db = AppDatabase(JdbcSqlDriver(path))
                db.ensureInitialized()
                return TestLib(db, MediaRepository(db), EpisodeRepository(db), dir = dir)
            }
        }

        suspend fun close() {
            db.driver.close()
            dir?.deleteRecursively()
        }

        fun service(
            behavior: LibraryAutoScanService.Behavior = LibraryAutoScanService.Behavior.HARDENED,
            enricher: (suspend (List<String>, String, LlmClient?, Boolean) -> LibraryMetadataSyncResult)? = null,
            llmClientProvider: (AppConfig) -> LlmClient? = { null },
        ): LibraryAutoScanService = LibraryAutoScanService(
            appDatabase = db,
            mediaRepository = media,
            episodeRepository = episodes,
            enricher = enricher ?: { ids, _, _, _ ->
                fail("这个用例不应该触发元数据补全")
                LibraryMetadataSyncResult(ids.size, 0, 0)
            },
            llmClientProvider = llmClientProvider,
            http = tmdb,
            metadataSyncProvider = { config ->
                LibraryMetadataSyncService(
                    mediaRepository = media,
                    episodeRepository = episodes,
                    tmdbService = TmdbMetadataService.configured(
                        http = tmdb,
                        apiBaseUrl = config.tmdbApiBaseUrl,
                        imageBaseUrl = config.tmdbImageBaseUrl,
                    ),
                    http = tmdb,
                )
            },
            matchMemory = memory,
            behavior = behavior,
        )

        fun autoScanWithFakeTmdb(): LibraryAutoScanService = LibraryAutoScanService(
            appDatabase = db,
            mediaRepository = media,
            episodeRepository = episodes,
            llmClientProvider = { null },
            http = tmdb,
            metadataSyncProvider = { config ->
                LibraryMetadataSyncService(
                    mediaRepository = media,
                    episodeRepository = episodes,
                    tmdbService = TmdbMetadataService.configured(
                        http = tmdb,
                        apiBaseUrl = config.tmdbApiBaseUrl,
                        imageBaseUrl = config.tmdbImageBaseUrl,
                    ),
                    http = tmdb,
                )
            },
            matchMemory = memory,
        )

        fun sync(
            apiBaseUrl: String? = null,
            imageBaseUrl: String = TmdbMetadataService.DEFAULT_IMAGE_BASE_URL,
        ): LibraryMetadataSyncService = LibraryMetadataSyncService(
            mediaRepository = media,
            episodeRepository = episodes,
            tmdbService = TmdbMetadataService.configured(
                http = tmdb,
                apiBaseUrl = apiBaseUrl,
                imageBaseUrl = imageBaseUrl,
            ),
            http = tmdb,
        )

        fun options(
            policy: MetadataMatchRetryPolicy = MetadataMatchRetryPolicy.RESPECT_BACKOFF,
            batchSize: Int = 10,
            maxTransient: Int = 5,
            onBatch: (suspend (MetadataEnrichProgress) -> Unit)? = null,
        ) = MetadataEnrichOptions(
            memory = memory,
            retryPolicy = policy,
            batchSize = batchSize,
            onBatch = onBatch,
            throttleMs = 0L,
            maxConsecutiveTransientFailures = maxTransient,
        )

        suspend fun add(vararg items: Media) = media.upsertAll(items.toList())
        suspend fun add(vararg items: Episode) = episodes.upsertAll(items.toList())
        suspend fun add(entry: LibraryEntry) {
            media.upsertScanned(entry.media)
            if (entry.episodes.isNotEmpty()) episodes.upsertAll(entry.episodes)
        }

        suspend fun addMovie(title: String, poster: String? = null, favorite: Boolean = false): String {
            val id = "/m/$title.mkv"
            media.upsert(
                Media(
                    id = id, title = title, year = "", type = MediaType.MOVIE,
                    path = id, fullPath = id, posterPath = poster, isFavorite = favorite,
                )
            )
            return id
        }

        suspend fun setConfig(key: String, value: String) {
            db.driver.execute(
                "INSERT INTO config (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
                listOf(SqlValue.of(key), SqlValue.of(value)),
            )
        }

        suspend fun shows(): List<Media> =
            media.fetchAllRaw().filter { it.type == MediaType.TV }.sortedBy { it.id }

        suspend fun movies(): List<Media> =
            media.fetchAllRaw().filter { it.type == MediaType.MOVIE }.sortedBy { it.id }

        suspend fun allEpisodes(): List<Episode> =
            db.driver.query("SELECT * FROM episodes ORDER BY id;").map { row ->
                Episode(
                    id = row.requiredString("id"),
                    showId = row.requiredString("show_id"),
                    seasonNumber = row.requiredInt("season_number"),
                    episodeNumber = row.requiredInt("episode_number"),
                    title = row.requiredString("title"),
                    path = row.requiredString("path"),
                    fullPath = row.string("full_path"),
                    dateAdded = row.requiredString("date_added"),
                )
            }

        suspend fun snapshot(): List<String> {
            val lines = mutableListOf<String>()
            for ((table, key) in listOf("media" to "id", "episodes" to "id", "config" to "key")) {
                for (row in db.driver.query("SELECT * FROM $table ORDER BY $key;")) {
                    lines += "$table ${describe(row)}"
                }
            }
            return lines
        }

        private fun describe(row: SqlRow): String =
            row.columns.keys.sorted().joinToString(" | ") { key ->
                when (val v = row.columns[key]) {
                    is SqlValue.Text -> "$key=${v.value}"
                    is SqlValue.Integer -> "$key=${v.value}"
                    is SqlValue.Real -> "$key=${v.value}"
                    is SqlValue.Blob -> "$key=<${v.value.size} bytes>"
                    SqlValue.Null, null -> "$key=NULL"
                }
            }
    }

    private val smbSource = """{"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}"""
    private val shanghai = ZoneId.of("Asia/Shanghai")
    private val newYork = ZoneId.of("America/New_York")

    // ── 1. 基础清理、修复与增量重扫 ──

    @Test
    fun `deleteAll clears media even when episodes reference them without cascade`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            lib.add(Media(id = "show-1", title = "Stranger Things", year = "2016", type = MediaType.TV, path = "/tv/stranger"))
            lib.add(Episode(id = "ep-1", showId = "show-1", seasonNumber = 1, episodeNumber = 1, path = "/tv/stranger/s01e01.mkv"))

            lib.media.deleteAll()
            assertTrue(lib.shows().isEmpty())
            assertTrue(lib.allEpisodes().isEmpty())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `skips folder scan when autoScanOnStartup is disabled`() = runTest {
        val root = createTempDirectory("filmly_skip_scan").toFile()
        try {
            val movieDir = File(root, "Movies").apply { mkdirs() }
            File(movieDir, "The.Matrix.1999.mkv").writeBytes(byteArrayOf(0))
            val lib = TestLib.inMemory()
            try {
                val result = lib.service().run(
                    config = AppConfig(selectedFolders = listOf(movieDir.absolutePath), autoScanOnStartup = false)
                )
                assertNull(result.failureMessage)
                assertTrue(result.skipped)
                assertEquals(0, result.importedItems)
                assertTrue(lib.movies().isEmpty())
            } finally {
                lib.close()
            }
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `retitles dirty legacy entries even when scan is skipped`() = runTest {
        val lib = TestLib.inMemory()
        try {
            lib.add(
                Media(
                    id = "smb://nas/m/drishyam",
                    title = "Drishyam 10bit MNHD FRDS",
                    year = "2015",
                    type = MediaType.MOVIE,
                    path = "smb://nas/m/drishyam",
                    fullPath = "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv",
                ),
                Media(
                    id = "enriched",
                    title = "黑客帝国",
                    year = "1999",
                    type = MediaType.MOVIE,
                    path = "/m/matrix.mkv",
                    fullPath = "/m/The.Matrix.1999.1080p.mkv",
                    detailsJson = """{"tmdbId": 603}""",
                    tmdbId = 603,
                ),
            )

            val result = lib.service().run(config = AppConfig())
            assertNull(result.failureMessage)
            assertTrue(result.skipped)
            assertEquals(1, result.retitledItems)
            assertEquals(1, result.retitledDirtyTitles)
            assertTrue(result.hasChanges)
            assertEquals("Drishyam", lib.media.findById("smb://nas/m/drishyam")?.title)
            assertEquals("黑客帝国", lib.media.findById("enriched")?.title)
        } finally {
            lib.close()
        }
    }

    @Test
    fun `purgeJunk deletes only junk rows and their episodes`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            lib.add(
                Media(
                    id = "/m/._Dune.2021.mkv", title = "Dune", year = "2021", type = MediaType.MOVIE,
                    path = "/m/._Dune.2021.mkv", fullPath = "/m/._Dune.2021.mkv", isFavorite = true,
                ),
                Media(
                    id = "tv:trashed", title = "Trashed", type = MediaType.TV,
                    path = "/nas/.Trash-1000/Trashed", fullPath = "/nas/.Trash-1000/Trashed",
                ),
                Media(
                    id = "smb://nas/m/Dune/sample.mkv", title = "sample", type = MediaType.MOVIE,
                    path = "smb://nas/m/Dune/sample.mkv", fullPath = "/m/Dune/sample.mkv",
                ),
                Media(
                    id = "/m/Dune.2021.mkv", title = "Dune", year = "2021", type = MediaType.MOVIE,
                    path = "/m/Dune.2021.mkv", fullPath = "/m/Dune.2021.mkv",
                ),
                Media(id = "manual", title = "手动条目", type = MediaType.MOVIE, path = "/elsewhere/manual.mkv"),
            )
            lib.add(
                Episode(
                    id = "trashed-ep", showId = "tv:trashed", seasonNumber = 1, episodeNumber = 1,
                    path = "/nas/.Trash-1000/Trashed/S01E01.mkv",
                )
            )

            val purged = lib.service().purgeJunk()
            assertEquals(3, purged)
            assertEquals(listOf("/m/Dune.2021.mkv", "manual"), lib.media.allIds().sorted())
            assertTrue(lib.allEpisodes().isEmpty())
            assertEquals(0, lib.service().purgeJunk())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `purgeFakeEpisodes drops placeholders but keeps every real source kind and emby`() = runTest {
        val lib = TestLib.inMemory()
        try {
            seedFakeEpisodeFixture(lib)
            val removed = lib.service().purgeFakeEpisodes()
            assertEquals(3, removed)
            assertEquals(listOf("emby-ep|1001", "emby-ep|1002", "local", "smb", "webdav"), lib.allEpisodes().map { it.id })
            assertEquals(0, lib.service().purgeFakeEpisodes())
        } finally {
            lib.close()
        }

        val exact = TestLib.inMemory()
        try {
            seedFakeEpisodeFixture(exact)
            val removed = exact.service(behavior = LibraryAutoScanService.Behavior.FLUTTER_EXACT).purgeFakeEpisodes()
            assertEquals(5, removed)
            assertEquals(listOf("local", "smb", "webdav"), exact.allEpisodes().map { it.id })
        } finally {
            exact.close()
        }
    }

    private suspend fun seedFakeEpisodeFixture(lib: TestLib) {
        lib.add(Media(id = "tv:show", title = "Show", type = MediaType.TV, path = "/tv/Show", fullPath = "/tv/Show"))
        lib.add(
            Episode(id = "tv:show_s1e1", showId = "tv:show", seasonNumber = 1, episodeNumber = 1, path = "tv:smb:abc:show", fullPath = "tv:smb:abc:show"),
            Episode(id = "relative", showId = "tv:show", seasonNumber = 1, episodeNumber = 2, path = "Show"),
            Episode(id = "sidecar", showId = "tv:show", seasonNumber = 1, episodeNumber = 3, path = "/tv/Show/._S01E03.mkv", fullPath = "/tv/Show/._S01E03.mkv"),
            Episode(id = "local", showId = "tv:show", seasonNumber = 1, episodeNumber = 4, path = "/tv/Show/S01E04.mkv", fullPath = "/tv/Show/S01E04.mkv"),
            Episode(id = "smb", showId = "tv:show", seasonNumber = 1, episodeNumber = 5, path = "smb://nas/tv/Show/S01E05.mkv", fullPath = "/tv/Show/S01E05.mkv"),
            Episode(id = "webdav", showId = "tv:show", seasonNumber = 1, episodeNumber = 6, path = "webdav|https://dav.example.com/dav|/TV/Show/S01E06.mkv", fullPath = "/TV/Show/S01E06.mkv"),
        )
        val embyShow = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
            baseUrl = "http://emby.local:8096", itemId = "900", name = "Emby Show", year = 2020, isSeries = true,
        )
        lib.add(embyShow)
        lib.add(
            MediaLibraryEntryFactory.fromEmbyEpisode(embyShow.id, "1001", 1, 1, "Pilot"),
            MediaLibraryEntryFactory.fromEmbyEpisode(embyShow.id, "1002", 1, 2, "Second"),
        )
    }

    @Test
    fun `repairEpisodeNumbers repairs numeric rows and keeps identity fields`() = runTest {
        val lib = TestLib.inMemory()
        try {
            val showId = "tv:smb:scope:唐朝诡事录"
            lib.add(Media(id = showId, title = "唐朝诡事录", type = MediaType.TV, path = showId, fullPath = "tv/唐朝诡事录.4K.内封"))
            lib.add(
                Episode(
                    id = "ep-09", showId = showId, seasonNumber = 1, episodeNumber = 1, title = "我起的标题",
                    path = "smb://nas/tv/唐朝诡事录.4K.内封/09.mkv", fullPath = "/tv/唐朝诡事录.4K.内封/09.mkv",
                    dateAdded = "2024-01-02T03:04:05.000",
                ),
                Episode(
                    id = "ep-22", showId = showId, seasonNumber = 1, episodeNumber = 1,
                    path = "/tv/唐朝诡事录.4K.内封/22.mkv", dateAdded = "2024-01-02T03:04:06.000",
                ),
                Episode(
                    id = "ep-03", showId = showId, seasonNumber = 1, episodeNumber = 3, title = "原样",
                    path = "smb://nas/tv/唐朝诡事录.4K.内封/03.mkv", fullPath = "/tv/唐朝诡事录.4K.内封/03.mkv",
                    dateAdded = "2024-01-02T03:04:07.000",
                ),
            )

            val repaired = lib.service().repairEpisodeNumbers()
            assertEquals(2, repaired)
            val byId = lib.allEpisodes().associateBy { it.id }
            assertEquals(9, byId["ep-09"]?.episodeNumber)
            assertEquals("我起的标题", byId["ep-09"]?.title)
            assertEquals("2024-01-02T03:04:05.000", byId["ep-09"]?.dateAdded)
            val ep22 = byId["ep-22"]!!
            assertEquals(22, ep22.episodeNumber)
            assertEquals("/tv/唐朝诡事录.4K.内封/22.mkv", ep22.fullPath)
            assertEquals(3, byId["ep-03"]?.episodeNumber)
            assertEquals(0, lib.service().repairEpisodeNumbers())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `removeExactEpisodeDuplicates keeps earliest row and distinct alternative paths`() = runTest {
        val lib = TestLib.inMemory()
        try {
            lib.add(
                Media(id = "tv:a", title = "A", type = MediaType.TV, path = "/tv/A"),
                Media(id = "tv:b", title = "B", type = MediaType.TV, path = "/tv/B"),
            )
            lib.add(
                Episode("late", "tv:a", 1, 1, path = "/tv/A/S01E01.mkv", fullPath = "/tv/A/S01E01.mkv", dateAdded = "2025-06-01T00:00:00.000"),
                Episode("early", "tv:a", 1, 1, path = "/tv/A/S01E01.mkv", fullPath = "/tv/A/S01E01.mkv", dateAdded = "2024-06-01T00:00:00.000"),
                Episode("latest", "tv:a", 1, 1, path = "/tv/A/S01E01.mkv", fullPath = "/tv/A/S01E01.mkv", dateAdded = "2026-06-01T00:00:00.000"),
                Episode("other-number", "tv:a", 1, 2, path = "/tv/A/S01E01.mkv", fullPath = "/tv/A/S01E01.mkv", dateAdded = "2024-06-01T00:00:00.000"),
                Episode("other-show", "tv:b", 1, 1, path = "/tv/A/S01E01.mkv", fullPath = "/tv/A/S01E01.mkv", dateAdded = "2024-06-01T00:00:00.000"),
                Episode("no-full-path", "tv:a", 1, 1, path = "/tv/A/S01E01.mkv", dateAdded = "2024-06-01T00:00:00.000"),
            )

            val removed = lib.service().removeExactEpisodeDuplicates()
            assertEquals(2, removed)
            assertEquals(listOf("early", "no-full-path", "other-number", "other-show"), lib.allEpisodes().map { it.id })
            assertEquals(0, lib.service().removeExactEpisodeDuplicates())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `imports new files without clearing existing library and counts only newly added`() = runTest {
        val root = createTempDirectory("filmly_import_new").toFile()
        try {
            val movieDir = File(root, "Movies").apply { mkdirs() }
            File(movieDir, "Inception.2010.mkv").writeBytes(byteArrayOf(0))
            val lib = TestLib.inMemory()
            try {
                lib.add(Media(id = "manual-1", title = "Manually Added", year = "2000", type = MediaType.MOVIE, path = "/elsewhere/manual.mkv"))
                val config = AppConfig(selectedFolders = listOf(movieDir.absolutePath))

                val result = lib.service().run(config = config)
                assertNull(result.failureMessage)
                assertFalse(result.skipped)
                assertEquals(1, result.scannedFiles)
                assertEquals(1, result.importedItems)
                assertEquals(setOf("Manually Added", "Inception"), lib.movies().map { it.title }.toSet())

                val again = lib.service().run(config = config)
                assertFalse(again.skipped)
                assertEquals(1, again.scannedFiles)
                assertEquals(0, again.importedItems)
                assertFalse(again.hasChanges)
            } finally {
                lib.close()
            }
        } finally {
            root.deleteRecursively()
        }
    }

    // ── 2. 合并分季剧集、修复被拆散剧集、保留 TMDB 标题 ──

    @Test
    fun `consolidateAllTvShows merges seasons sharing tmdbId across weak titles`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            val details = """{"tmdbId":1418,"source":{"kind":"smb","host":"nas","share":"tv"}}"""
            lib.add(
                Media(id = "tv:smb:scope:s02", title = "生活大爆炸", year = "2007", type = MediaType.TV, path = "s02", detailsJson = details, tmdbId = 1418),
                Media(id = "tv:smb:scope:s05", title = "S05", year = "", type = MediaType.TV, path = "s05", detailsJson = details, tmdbId = 1418),
            )
            lib.add(
                Episode("ep-s02e01", "tv:smb:scope:s02", 2, 1, path = "/s02e01.mkv"),
                Episode("ep-s05e01", "tv:smb:scope:s05", 5, 1, path = "/s05e01.mkv"),
            )

            val removed = lib.media.consolidateAllTvShows(lib.episodes)
            assertEquals(1, removed)
            val remaining = lib.shows()
            assertEquals(1, remaining.size)
            assertEquals("生活大爆炸", remaining.single().title)
            assertEquals(1418, remaining.single().tmdbId)
            val eps = lib.episodes.listByShowId(remaining.single().id)
            assertEquals(setOf(2, 5), eps.map { it.seasonNumber }.toSet())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `repairSplitTvShows reunites seasons and drops stale wrong match`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            lib.add(
                Media(
                    id = "tv:smb:scope:s01", title = "S01", year = "2007", type = MediaType.TV,
                    path = "tv:smb:scope:s01", fullPath = "btsync-data/生活大爆炸 1-10 季/S01.第一季",
                    posterPath = "https://image.tmdb.org/t/p/w500/wrong.jpg", rating = "6.1",
                    detailsJson = """{"tmdbId":999,"overview":"别的剧","genres":["恐怖"],"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}""",
                    tmdbId = 999,
                    isFavorite = true,
                ),
                Media(
                    id = "tv:smb:scope:s02", title = "S02", type = MediaType.TV,
                    path = "tv:smb:scope:s02", fullPath = "btsync-data/生活大爆炸 1-10 季/S02.第二季",
                    detailsJson = smbSource,
                ),
                Media(
                    id = "tv:smb:scope:绝命毒师", title = "绝命毒师", type = MediaType.TV,
                    path = "tv:smb:scope:绝命毒师", fullPath = "电视剧/绝命毒师",
                    posterPath = "https://image.tmdb.org/t/p/w500/bb.jpg",
                    detailsJson = """{"tmdbId":1396,"source":{"kind":"smb","host":"nas","share":"wd-downloads"}}""",
                    tmdbId = 1396,
                ),
            )
            lib.add(
                Episode("bbt-s01e01", "tv:smb:scope:s01", 1, 1, path = "smb://nas/wd-downloads/btsync-data/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv", fullPath = "/btsync-data/生活大爆炸 1-10 季/S01.第一季/S01E01.Pilot.mkv"),
                Episode("bbt-s02e01", "tv:smb:scope:s02", 2, 1, path = "smb://nas/wd-downloads/btsync-data/生活大爆炸 1-10 季/S02.第二季/S02E01.mkv", fullPath = "/btsync-data/生活大爆炸 1-10 季/S02.第二季/S02E01.mkv"),
                Episode("bb-s01e01", "tv:smb:scope:绝命毒师", 1, 1, path = "smb://nas/wd-downloads/电视剧/绝命毒师/S01/Breaking.Bad.S01E01.mkv", fullPath = "/电视剧/绝命毒师/S01/Breaking.Bad.S01E01.mkv"),
            )
            val bbBefore = lib.media.findById("tv:smb:scope:绝命毒师")

            val repaired = lib.service().repairSplitTvShows()
            assertEquals(3, repaired)
            val shows = lib.shows()
            assertEquals(listOf("生活大爆炸", "绝命毒师"), shows.map { it.title }.sorted())
            val bbt = shows.first { it.title == "生活大爆炸" }
            assertNull(bbt.tmdbId)
            assertNull(bbt.posterPath)
            assertNull(bbt.rating)
            assertNull(bbt.overview)
            assertTrue(bbt.isFavorite)
            assertEquals("smb:nas:wd-downloads", LibraryConsolidation.sourceScope(bbt))
            assertEquals("/btsync-data/生活大爆炸 1-10 季", bbt.fullPath)
            assertEquals(bbBefore, lib.media.findById("tv:smb:scope:绝命毒师"))
            assertEquals(0, lib.service().repairSplitTvShows())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `repairSplitTvShows keeps curated TMDB title like 人生切割术 and 曼达洛人`() = runTest {
        // 1. 「曼达洛人」：hardened 保留已匹配的 TMDB 中文标题；flutterExact 退回目录名。
        suspend fun seedMando(lib: TestLib): Pair<String, String> {
            val entry = MediaLibraryEntryFactory.fromSmbFile(
                host = "nas", domain = "", username = "guest", share = "wd",
                filePath = "/wd/电视剧/曼达洛人.第1季.The.Mandalorian.S01/The.Mandalorian.S01E01.mkv",
            )
            lib.add(entry)
            val original = lib.media.findById(entry.media.id)!!
            val pathTitle = original.title
            assertNotEquals("曼达洛人", pathTitle)
            val enriched = Media.fromStored(
                id = original.id,
                title = "曼达洛人",
                year = original.year,
                type = original.type.rawValue,
                path = original.path,
                fullPath = original.fullPath,
                posterPath = "https://image.tmdb.org/t/p/w500/mando.jpg",
                rating = "8.4",
                details = LibraryConsolidation.preservingSource(original.detailsJson, """{"tmdbId":82856,"overview":"赏金猎人"}"""),
                isFavorite = true,
            )
            lib.media.upsert(enriched)
            return entry.media.id to pathTitle
        }

        val hardenedLib = TestLib.inMemory()
        try {
            val (showId, _) = seedMando(hardenedLib)
            val changed = hardenedLib.service().repairSplitTvShows()
            assertEquals(0, changed)
            val show = hardenedLib.media.findById(showId)!!
            assertEquals("曼达洛人", show.title)
            assertEquals("https://image.tmdb.org/t/p/w500/mando.jpg", show.posterPath)
            assertEquals(82856, show.tmdbId)
            assertTrue(show.isFavorite)
        } finally {
            hardenedLib.close()
        }

        val exactLib = TestLib.inMemory()
        try {
            val (showId, pathTitle) = seedMando(exactLib)
            val changed = exactLib.service(behavior = LibraryAutoScanService.Behavior.FLUTTER_EXACT).repairSplitTvShows()
            assertEquals(1, changed)
            val show = exactLib.media.findById(showId)!!
            assertEquals(pathTitle, show.title)
            assertEquals(82856, show.tmdbId)
        } finally {
            exactLib.close()
        }

        // 2. 「人生切割术」：分集位于 `/NAS/TV/Severance/Season 1/...`，跑完本地自动整理仍保留「人生切割术」。
        val sevLib = TestLib.inMemory()
        try {
            val parsed = MediaLibraryEntryFactory.fromSmbFile(
                host = "192.168.31.252", domain = "", username = "guest", share = "NAS",
                filePath = "/NAS/TV/Severance/Season 1/Severance.S01E01.1080p.mkv",
            )
            sevLib.add(parsed)
            val stored = sevLib.media.findById(parsed.media.id)!!
            sevLib.media.upsert(
                Media.fromStored(
                    id = stored.id,
                    title = "人生切割术",
                    year = stored.year,
                    type = stored.type.rawValue,
                    path = stored.path,
                    fullPath = stored.fullPath,
                    posterPath = "https://image.tmdb.org/t/p/w500/sev_zh.jpg",
                    details = LibraryConsolidation.preservingSource(stored.detailsJson, """{"tmdbId":95396,"overview":"宏观数据精算部门"}"""),
                )
            )
            val local = sevLib.service().runLocalPhase(config = AppConfig())
            assertEquals(0, local.retitledItems)
            val after = sevLib.media.findById(parsed.media.id)!!
            assertEquals("人生切割术", after.title)
            assertEquals(95396, after.tmdbId)
        } finally {
            sevLib.close()
        }
    }

    @Test
    fun `repairSplitTvShows keeps match for release style season pack and case-only differences`() = runTest {
        val epPath = "/wd-downloads/aria2-downloads/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/Genius.S01E01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA.mkv"
        val parsed = MediaLibraryEntryFactory.fromLocalPath(epPath)
        assertEquals(MediaType.TV, parsed.media.type)
        val showDir = parsed.media.fullPath!!
        assertTrue(LibraryAutoScanService.looksLikeSeasonFullPath(showDir))

        val lib = TestLib.inMemory()
        try {
            lib.add(
                Media(
                    id = parsed.media.id, title = parsed.media.title, type = MediaType.TV,
                    path = showDir, fullPath = showDir.removePrefix("/"),
                    posterPath = "https://image.tmdb.org/t/p/w500/genius.jpg", rating = "8.2",
                    detailsJson = """{"tmdbId":66524,"overview":"天才"}""", tmdbId = 66524, isFavorite = true,
                )
            )
            lib.add(Episode("genius-e01", parsed.media.id, 1, 1, path = "smb://nas$epPath", fullPath = epPath))
            val before = lib.snapshot()
            assertEquals(0, lib.service().repairSplitTvShows())
            assertEquals(before, lib.snapshot())
        } finally {
            lib.close()
        }

        // 标题只差大小写 / 分隔符时不改写。
        val casePath = "/tv/rick.and.morty/Season 1/rick.and.morty.s01e01.mkv"
        val caseParsed = MediaLibraryEntryFactory.fromLocalPath(casePath)
        val caseLib = TestLib.inMemory()
        try {
            caseLib.add(
                Media(
                    id = caseParsed.media.id, title = "Rick and Morty", type = MediaType.TV,
                    path = caseParsed.media.path, fullPath = caseParsed.media.fullPath,
                    posterPath = "https://image.tmdb.org/t/p/w500/rm.jpg",
                    detailsJson = """{"tmdbId":60625}""", tmdbId = 60625,
                )
            )
            caseLib.add(Episode(casePath, caseParsed.media.id, 1, 1, path = casePath, fullPath = casePath))
            val before = caseLib.snapshot()
            assertEquals(0, caseLib.service().repairSplitTvShows())
            assertEquals(before, caseLib.snapshot())
        } finally {
            caseLib.close()
        }
    }

    // ── 3. 伪下载目录拆分与幂等收敛 ──

    private val geniusE01 = "/wd-downloads/aria2-downloads/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/Genius.S01E01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA.mkv"
    private val geniusE02 = "/wd-downloads/aria2-downloads/Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/Genius.S01E02.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA.mkv"
    private val severanceE01 = "/wd-downloads/aria2-downloads/Severance.S01E01.1080p.WEB.H264.mkv"

    private suspend fun seedDumpShow(lib: TestLib) {
        lib.add(
            Media(
                id = "tv:smb:scope:aria2-downloads", title = "aria2 downloads", type = MediaType.TV,
                path = "tv:smb:scope:aria2-downloads", fullPath = "wd-downloads/aria2-downloads",
                detailsJson = smbSource,
            )
        )
        lib.add(
            Episode("smb://nas$geniusE01", "tv:smb:scope:aria2-downloads", 1, 1, "Genius 第一集", "smb://nas$geniusE01", geniusE01, "2024-05-01T00:00:00.000"),
            Episode("smb://nas$geniusE02", "tv:smb:scope:aria2-downloads", 1, 2, path = "smb://nas$geniusE02", fullPath = geniusE02, dateAdded = "2024-05-02T00:00:00.000"),
            Episode("smb://nas$severanceE01", "tv:smb:scope:aria2-downloads", 1, 1, path = "smb://nas$severanceE01", fullPath = severanceE01, dateAdded = "2024-05-03T00:00:00.000"),
        )
    }

    @Test
    fun `repairDumpRootShows splits episodes into real shows and settles`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            seedDumpShow(lib)
            val genius = MediaLibraryEntryFactory.fromLocalPath(geniusE01).media
            val severance = MediaLibraryEntryFactory.fromLocalPath(severanceE01).media
            assertNotEquals(genius.id, severance.id)

            val fixed = lib.service().repairDumpRootShows()
            assertEquals(3, fixed)
            val shows = lib.shows()
            assertEquals(setOf(genius.id, severance.id), shows.map { it.id }.toSet())
            shows.forEach { assertEquals("smb:nas:wd-downloads", LibraryConsolidation.sourceScope(it)) }

            val eps = lib.allEpisodes()
            assertEquals(3, eps.size)
            val e01 = eps.first { it.id == "smb://nas$geniusE01" }
            assertEquals(genius.id, e01.showId)
            assertEquals("Genius 第一集", e01.title)

            val settled = lib.snapshot()
            assertEquals(0, lib.service().repairDumpRootShows())
            assertEquals(settled, lib.snapshot())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `repairDumpRootShows deletes empty shell and keeps existing target show metadata`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            seedDumpShow(lib)
            val genius = MediaLibraryEntryFactory.fromLocalPath(geniusE01).media
            lib.add(
                Media(
                    id = genius.id, title = "天才", year = "2017", type = MediaType.TV,
                    path = "/tv/Genius", fullPath = "/tv/Genius",
                    posterPath = "https://image.tmdb.org/t/p/w500/genius.jpg", rating = "8.2",
                    detailsJson = """{"tmdbId":66524}""", tmdbId = 66524, isFavorite = true,
                ),
                Media(id = "tv:btsync-data", title = "btsync data", type = MediaType.TV, path = "/wd-downloads/btsync-data", fullPath = "/wd-downloads/btsync-data"),
                Media(id = "tv:sherlock", title = "Sherlock", type = MediaType.TV, path = "/tv/Sherlock", fullPath = "/tv/Sherlock", isFavorite = true),
            )

            val fixed = lib.service().repairDumpRootShows()
            assertEquals(4, fixed)
            val target = lib.media.findById(genius.id)!!
            assertEquals("天才", target.title)
            assertEquals(66524, target.tmdbId)
            assertTrue(target.isFavorite)
            assertNull(lib.media.findById("tv:smb:scope:aria2-downloads"))
            assertNull(lib.media.findById("tv:btsync-data"))
            assertNotNull(lib.media.findById("tv:sherlock"))
        } finally {
            lib.close()
        }
    }

    @Test
    fun `second run is no-op and multi-pass hygiene settles in one run`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            val geniusFlat = "/wd-downloads/aria2-downloads/Genius.S01E02.1080p.WEB.H264.mkv"
            val wireFlat = "/wd-downloads/aria2-downloads/The.Wire.S01E01.1080p.WEB.H264.mkv"
            val genius = MediaLibraryEntryFactory.fromLocalPath(geniusFlat).media
            val wire = MediaLibraryEntryFactory.fromLocalPath(wireFlat).media
            val severance = MediaLibraryEntryFactory.fromLocalPath(severanceE01).media
            lib.add(
                Media(id = "tv:smb:scope:aria2-downloads", title = "aria2 downloads", type = MediaType.TV, path = "tv:smb:scope:aria2-downloads", fullPath = "wd-downloads/aria2-downloads", detailsJson = smbSource),
                Media(id = genius.id, title = "天才", year = "2017", type = MediaType.TV, path = "/tv/Genius", fullPath = "/tv/Genius", posterPath = "https://image.tmdb.org/t/p/w500/genius.jpg", rating = "8.2", detailsJson = """{"tmdbId":66524}""", tmdbId = 66524, isFavorite = true),
                Media(id = wire.id, title = "火线旧标题", year = "2002", type = MediaType.TV, path = "/tv/The Wire", fullPath = "/tv/The Wire"),
                Media(id = "/m/._Dune.2021.mkv", title = "Dune", type = MediaType.MOVIE, path = "/m/._Dune.2021.mkv", fullPath = "/m/._Dune.2021.mkv"),
            )
            lib.add(
                Episode("smb://nas$severanceE01", "tv:smb:scope:aria2-downloads", 1, 1, path = "smb://nas$severanceE01", fullPath = severanceE01),
                Episode("smb://nas$geniusFlat", "tv:smb:scope:aria2-downloads", 1, 2, path = "smb://nas$geniusFlat", fullPath = geniusFlat),
                Episode("smb://nas$wireFlat", "tv:smb:scope:aria2-downloads", 1, 1, path = "smb://nas$wireFlat", fullPath = wireFlat),
            )
            lib.setConfig("app_config", """{"tmdbApiKey":""}""")
            val recordedSteps = mutableListOf<LibraryAutoScanStep>()

            val first = lib.service().run(config = AppConfig()) { step, _ -> recordedSteps += step }
            assertNull(first.failureMessage)
            assertEquals(1, first.purgedJunkItems)
            assertEquals(3, first.repairedDumpShows)
            assertEquals(setOf(genius.id, wire.id, severance.id), lib.shows().map { it.id }.toSet())
            assertEquals("天才", lib.media.findById(genius.id)?.title)
            assertEquals(wire.title, lib.media.findById(wire.id)?.title)
            // 多轮收敛：第 1 遍迁移，第 2 遍改名，第 3 遍确认无改动。
            assertEquals(3, recordedSteps.count { it == LibraryAutoScanStep.PURGE_JUNK })

            val settled = lib.snapshot()
            val second = lib.service().run(config = AppConfig())
            assertEquals(LibraryAutoScanResult(skipped = true), second)
            assertFalse(second.hasChanges)
            assertEquals(settled, lib.snapshot())
        } finally {
            lib.close()
        }
    }

    @Test
    fun `aiEntitlement decides LLM client and enrichment failure preserves hygiene counts`() = runTest {
        val lib = TestLib.inMemory()
        try {
            lib.add(Media(id = "smb://nas/m/drishyam", title = "Drishyam 10bit MNHD FRDS", year = "2015", type = MediaType.MOVIE, path = "smb://nas/m/drishyam", fullPath = "/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv"))
            val calls = mutableListOf<EnrichCall>()
            val service = lib.service(
                enricher = { ids, apiKey, llm, entitled ->
                    calls += EnrichCall(ids, apiKey, llm?.providerId, entitled)
                    LibraryMetadataSyncResult(ids.size, 0, ids.size)
                },
                llmClientProvider = { StubLlm("from-config") },
            )
            val cfg = AppConfig(tmdbApiKey = "key")
            service.run(config = cfg, llmClient = StubLlm("explicit"), aiEntitled = false)
            service.run(config = cfg, llmClient = StubLlm("explicit"), aiEntitled = true)
            service.run(config = cfg, aiEntitled = true)
            assertEquals(listOf(false, true, true), calls.map { it.aiEntitled })
            assertEquals(listOf(null, "explicit", "from-config"), calls.map { it.llmProviderId })

            val failingService = lib.service(enricher = { _, _, _, _ -> error("TMDB 不可用") })
            val res = failingService.run(config = cfg)
            assertEquals("TMDB 不可用", res.failureMessage)
            assertEquals("Drishyam", lib.media.findById("smb://nas/m/drishyam")?.title)
        } finally {
            lib.close()
        }
    }

    // ── 4. 失败记忆退避（1 / 3 / 7 / 30 天）与并发写锁 ──

    @Test
    fun `metadata match memory backoff intervals 1 3 7 30 days and fingerprint invalidation`() = runTest {
        val day = 86_400_000L
        assertEquals(1 * day, MetadataMatchMemory.retryIntervalMs(1))
        assertEquals(3 * day, MetadataMatchMemory.retryIntervalMs(2))
        assertEquals(7 * day, MetadataMatchMemory.retryIntervalMs(3))
        assertEquals(30 * day, MetadataMatchMemory.retryIntervalMs(4))
        assertEquals(30 * day, MetadataMatchMemory.retryIntervalMs(50))
        assertEquals(1 * day, MetadataMatchMemory.retryIntervalMs(0))

        val lib = TestLib.inMemory()
        try {
            val id = lib.addMovie("冷门电影")
            assertNull(lib.memory.attempt(id))
            assertTrue(lib.memory.isDue(null, "fp"))

            for ((attempt, waitDays) in listOf(1 to 1.0, 2 to 3.0, 3 to 7.0, 4 to 30.0, 5 to 30.0)) {
                val written = lib.memory.recordFailure(id, "fp")
                assertEquals(attempt, written.attempts)
                val record = lib.memory.attempt(id)
                assertEquals(attempt, record?.attempts)
                assertFalse(lib.memory.isDue(record, "fp"))

                lib.clock.advanceDays(waitDays - 0.01)
                assertFalse(lib.memory.isDue(record, "fp"))
                lib.clock.advanceDays(0.02)
                assertTrue(lib.memory.isDue(record, "fp"))
            }

            // 指纹变了立即失效并从 1 重新计。
            val restarted = lib.memory.recordFailure(id, "new-fp")
            assertEquals(1, restarted.attempts)

            // 时钟回拨不永久跳过。
            lib.clock.rewindDays(400.0)
            assertTrue(lib.memory.isDue(restarted, "new-fp"))

            // API Key 不以明文落库。
            val secretFp = MetadataMatchMemory.fingerprint(
                lib.media.findById(id)!!, "super-secret-key",
                "https://api.themoviedb.org/3", "https://image.tmdb.org/t/p",
            )
            lib.memory.recordFailure(id, secretFp)
            val rows = lib.db.driver.query("SELECT * FROM ${MetadataMatchMemory.TABLE_NAME};")
            assertFalse(rows.toString().contains("super-secret-key"))
        } finally {
            lib.close()
        }
    }

    @Test
    fun `enrichment skips backed-off items until interval elapses and handles transient or invalid key`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            val found = lib.addMovie("能搜到的")
            val missing = lib.addMovie("搜不到的")
            lib.tmdb.match("能搜到的", 11)
            val sync = lib.sync()

            val first = sync.enrich(listOf(found, missing), "key-123", options = lib.options())
            assertEquals(1, first.updatedItems)
            assertEquals(1, first.failedItems)
            assertEquals("TMDB 11", lib.media.findById(found)?.title)
            assertEquals(1, lib.memory.attempt(missing)?.attempts)

            // 同一天再跑：跳过请求。
            lib.tmdb.resetLog()
            val second = sync.enrich(listOf(missing), "key-123", options = lib.options())
            assertEquals(1, second.skippedItems)
            assertEquals(0, lib.tmdb.requestCount)

            // 满 1 天后重试；再失败需要等 3 天。
            lib.clock.advanceDays(1.01)
            val third = sync.enrich(listOf(missing), "key-123", options = lib.options())
            assertEquals(1, third.failedItems)
            assertEquals(2, lib.memory.attempt(missing)?.attempts)

            // 强制重试无视记忆。
            lib.tmdb.resetLog()
            val forced = sync.enrich(listOf(missing), "key-123", options = lib.options(MetadataMatchRetryPolicy.FORCE))
            assertEquals(1, forced.failedItems)
            assertEquals(3, lib.memory.attempt(missing)?.attempts)

            // 断网 / 429 不记入失败记忆。
            val netId = lib.addMovie("断网电影")
            lib.tmdb.setMode(FakeTmdbTransport.Mode.Offline)
            val offline = sync.enrich(listOf(netId), "key-123", options = lib.options())
            assertEquals(1, offline.failedItems)
            assertNull(lib.memory.attempt(netId))

            // 401 无效 Key 立即中止，不记录记忆。
            lib.tmdb.setMode(FakeTmdbTransport.Mode.Status(401))
            val extra = lib.addMovie("额外电影")
            lib.tmdb.resetLog()
            val invalid = sync.enrich(listOf(netId, extra), "bad-key", options = lib.options())
            assertNotNull(invalid.abortReason)
            assertEquals(2, invalid.failedItems)
            assertEquals(1, lib.tmdb.requestCount)
            assertNull(lib.memory.attempt(netId))
        } finally {
            lib.close()
        }
    }

    @Test
    fun `mutation lock serializes critical sections and releases on exception`() = runTest {
        val lock = LibraryMutationLock()
        val counter = AtomicInteger(0)
        val overlaps = AtomicInteger(0)
        val inside = AtomicBoolean(false)

        coroutineScope {
            List(30) {
                async {
                    lock.withLock {
                        if (!inside.compareAndSet(false, true)) overlaps.incrementAndGet()
                        delay(1)
                        counter.incrementAndGet()
                        inside.set(false)
                    }
                }
            }.awaitAll()
        }
        assertEquals(30, counter.get())
        assertEquals(0, overlaps.get())

        try {
            lock.withLock { error("boom") }
            fail("应当抛错")
        } catch (_: IllegalStateException) {
        }
        assertEquals(7, lock.withLock { 7 })
    }

    // ── 5. 分阶段扫描（本地整理不阻塞 + 后台分批补全 + 并发互斥） ──

    @Test
    fun `phased scan separates local phase from batched enrichment and protects concurrent cleanup`() = runTest {
        val lib = TestLib.legacyFlutterSchema()
        try {
            val junk = "/m/._Dune.2021.mkv"
            lib.media.upsert(Media(id = junk, title = "沙丘伴生文件", type = MediaType.MOVIE, path = junk, fullPath = junk))
            val normal = lib.addMovie("正常电影")
            val missing = lib.addMovie("搜不到的")
            lib.tmdb.match("沙丘伴生文件", 1)
            lib.tmdb.match("正常电影", 2)
            val service = lib.autoScanWithFakeTmdb()
            val cfg = AppConfig(tmdbApiKey = "key-123")

            // 1. 第一阶段只跑本地，不触网。
            val local = service.runLocalPhase(config = cfg)
            assertNull(local.failureMessage)
            assertEquals(1, local.purgedJunkItems)
            assertEquals(0, local.enrichedItems)
            assertEquals(0, lib.tmdb.requestCount)

            // 2. 计划阶段选出待匹配条目。
            val plan = service.planEnrichment(config = cfg)!!
            assertEquals(setOf(normal, missing), plan.dueIds.toSet())
            assertEquals(0, plan.skippedByBackoff)

            // 3. 补全期间即使触发本地整理，垃圾行不会被写回来，进度按批回调。
            lib.media.upsert(Media(id = junk, title = "沙丘伴生文件", type = MediaType.MOVIE, path = junk, fullPath = junk))
            val stalePlan = LibraryEnrichmentPlan("key-123", listOf(junk, normal, missing), 0)
            lib.tmdb.hookDetails(1) {
                val res = service.runLocalPhase(config = cfg)
                assertEquals(1, res.purgedJunkItems)
            }
            val batches = mutableListOf<MetadataEnrichProgress>()
            val enriched = service.enrich(stalePlan, config = cfg, batchSize = 2) { batches += it }
            assertEquals(1, enriched.updatedItems)
            assertEquals(2, enriched.failedItems)
            assertNull(lib.media.findById(junk))
            assertEquals(2, lib.media.findById(normal)?.tmdbId)
            assertEquals(listOf(2, 3), batches.map { it.processed })

            // 4. 取消时保留已完成工作，不记录被取消条目的失败记忆。
            val cancelId = lib.addMovie("将被取消")
            val cancelPlan = LibraryEnrichmentPlan("key-123", listOf(cancelId), 0)
            var enrichJob: kotlinx.coroutines.Job? = null
            lib.tmdb.hookSearch("将被取消") { enrichJob?.cancel() }
            enrichJob = launch {
                try {
                    service.enrich(cancelPlan, config = cfg)
                } catch (_: CancellationException) {
                }
            }
            enrichJob.join()
            assertNull(lib.memory.attempt(cancelId))
        } finally {
            lib.close()
        }
    }

    // ── 6. 时间戳格式兼容与一次性修正 ──

    @Test
    fun `timestamps match Dart ISO8601 local format and normalize legacy Z values idempotently`() = runTest {
        val dartLocalPattern = Regex("""^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}([0-9]{3})?$""")
        val micros = 1_784_445_649_626_063L // 2026-07-19T07:20:49.626063Z
        assertEquals("2026-07-19T15:20:49.626063", FilmlyDateCoding.dartLocalString(micros, shanghai))
        assertEquals("2026-07-19T03:20:49.626063", FilmlyDateCoding.dartLocalString(micros, newYork))
        assertEquals("2026-07-19T15:20:49.626", FilmlyDateCoding.dartLocalString(1_784_445_649_626_000L, shanghai))
        assertEquals("1969-12-31T23:59:59.999999", FilmlyDateCoding.dartLocalString(-1L, ZoneOffset.UTC))

        assertEquals("2026-11-25T08:06:23.094", FilmlyDateCoding.normalizedLibraryTimestamp("2026-11-25T00:06:23.094Z", shanghai))
        assertEquals("2025-12-31T21:00:00.999", FilmlyDateCoding.normalizedLibraryTimestamp("2026-01-01T02:00:00.999Z", newYork))
        assertEquals("2026-07-19T15:20:49.626063", FilmlyDateCoding.normalizedLibraryTimestamp("2026-07-19T15:20:49.626063", shanghai))
        assertEquals("2026-13-45T99:99:99.999Z", FilmlyDateCoding.normalizedLibraryTimestamp("2026-13-45T99:99:99.999Z", shanghai))
        assertEquals("2026-11-25T08:06:23.000", FilmlyDateCoding.normalizedProgressTimestamp("2026-11-25T00:06:23Z", shanghai))

        // 读取端兼容两种格式。
        val instant = Instant.ofEpochMilli(1_784_445_649_626L)
        val nativeStr = FilmlyDateCoding.stringFromEpochMs(instant.toEpochMilli())
        val flutterStr = FilmlyDateCoding.libraryString(instant)
        assertTrue(nativeStr.endsWith("Z"))
        assertTrue(dartLocalPattern.matches(flutterStr))
        assertEquals(1_784_445_649_626L, MediaLibraryBrowser.parseDateMillis(nativeStr))
        assertEquals(1_784_445_649_626L, MediaLibraryBrowser.parseDateMillis(flutterStr))
        assertEquals(instant, FilmlyDateCoding.parseLibraryInstant(nativeStr))
        assertEquals(instant, FilmlyDateCoding.parseLibraryInstant(flutterStr))

        // 仓库写入统一采用 Flutter 本地时间格式，并转换传入的旧式 Z 值。
        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        try {
            db.ensureInitialized()
            val mediaRepo = MediaRepository(db)
            val epRepo = EpisodeRepository(db)
            val progressRepo = PlaybackProgressRepository(db)

            mediaRepo.upsert(Media(id = "a", title = "A", type = MediaType.TV, path = "/a"))
            val a = mediaRepo.findById("a")!!
            assertTrue(dartLocalPattern.matches(a.dateAdded))
            assertTrue(dartLocalPattern.matches(a.lastUpdated))

            mediaRepo.upsert(
                Media(
                    id = "b", title = "B", type = MediaType.MOVIE, path = "/b",
                    dateAdded = "2026-11-25T00:06:23.094Z", lastUpdated = "2026-07-19T15:20:49.626063",
                )
            )
            val b = mediaRepo.findById("b")!!
            assertEquals(FilmlyDateCoding.normalizedLibraryTimestamp("2026-11-25T00:06:23.094Z"), b.dateAdded)
            assertEquals("2026-07-19T15:20:49.626063", b.lastUpdated)

            epRepo.upsert(Episode("e1", "a", 1, 1, path = "/a/1.mkv", dateAdded = "2026-11-25T00:06:23.094Z"))
            assertTrue(dartLocalPattern.matches(epRepo.listByShowId("a").single().dateAdded))

            val progress = PlaybackProgress("b", 252_410, 2_896_416, updatedAtEpochMs = 1_784_445_649_626L)
            assertEquals(
                """{"positionMs":252410,"durationMs":2896416,"updatedAt":"2026-07-19T15:20:49.626","completed":false}""",
                progress.flutterCompatibleJson(shanghai),
            )
            progressRepo.upsert(progress)
            val storedProgress = db.driver.query(
                "SELECT value FROM config WHERE key = ?;",
                listOf(SqlValue.of("playback_progress:b")),
            ).single().requiredString("value")
            assertFalse(storedProgress.contains("mediaId"))

            // 一次性修正：幂等且不碰 Flutter 值、不合法值或 mediaId 不匹配的记录。
            db.driver.execute(
                "INSERT INTO media (id, title, type, path, date_added, last_updated) VALUES (?, ?, 'movie', ?, ?, ?);",
                listOf(
                    SqlValue.of("legacy-row"), SqlValue.of("L"), SqlValue.of("/l"),
                    SqlValue.of("2026-11-25T00:04:03.776Z"), SqlValue.of("2026-11-25T00:06:23.094Z"),
                ),
            )
            val report = LibraryTimestampNormalizer.normalize(db, shanghai)
            assertEquals(1, report.mediaDateAdded)
            assertEquals(1, report.mediaLastUpdated)
            val legacyRow = mediaRepo.findById("legacy-row")!!
            assertEquals("2026-11-25T08:04:03.776", legacyRow.dateAdded)
            assertEquals("2026-11-25T08:06:23.094", legacyRow.lastUpdated)

            val again = LibraryTimestampNormalizer.normalize(db, shanghai)
            assertEquals(0, again.total)
        } finally {
            db.driver.close()
        }
    }
}
