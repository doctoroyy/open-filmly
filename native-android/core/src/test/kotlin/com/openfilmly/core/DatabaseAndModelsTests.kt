package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.DatabaseTransferService
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.InMemorySecretStore
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.database.maskSecret
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaLibraryQuery
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.io.path.createTempDirectory

class DatabaseAndModelsTests {

    @Test
    fun `schema v3 migration media crud fts search and playback progress`() = runTest {
        val dir = createTempDirectory("filmly-db-test").toFile()
        try {
            val driver = JdbcSqlDriver(File(dir, "main.db").absolutePath)
            val db = AppDatabase(driver)
            assertEquals(3, db.currentVersion())
            assertTrue(db.supportsFts5)

            val mediaRepo = MediaRepository(db)
            val episodeRepo = EpisodeRepository(db)
            val progressRepo = PlaybackProgressRepository(db)

            val movie = Media(
                id = "m-interstellar",
                title = "星际穿越",
                year = "2014",
                type = MediaType.MOVIE,
                path = "/movies/Interstellar.2014.2160p.mkv",
                rating = "9.4",
                overview = "库珀穿越虫洞寻找人类新家园的硬核科幻史诗。",
                genres = listOf("科幻", "冒险"),
                // 互斥货架口径：只有已匹配 TMDB 的条目才进「电影」货架。
                tmdbId = 157336,
                isFavorite = true
            )
            val tvShow = Media(
                id = "tv-severance",
                title = "人生切割术",
                year = "2022",
                type = MediaType.TV,
                path = "/tv/Severance",
                rating = "9.1",
                overview = "记忆在公司与私人生活之间被彻底分割。",
                genres = listOf("悬疑", "剧情")
            )
            mediaRepo.upsertAll(listOf(movie, tvShow))

            assertEquals(2, mediaRepo.count())
            assertEquals("星际穿越", mediaRepo.findById("m-interstellar")?.title)

            val ftsHits = mediaRepo.searchFts("虫洞")
            assertEquals(1, ftsHits.size)
            assertEquals("m-interstellar", ftsHits.first().id)

            val favHits = mediaRepo.query(MediaLibraryQuery(favoritesOnly = true))
            assertEquals(1, favHits.size)

            val movieShelfHits = mediaRepo.query(MediaLibraryQuery(shelf = LibraryShelf.MOVIE))
            assertEquals(listOf("m-interstellar"), movieShelfHits.map { it.id })

            episodeRepo.upsertAll(
                listOf(
                    Episode("ep-1", "tv-severance", 1, 1, "第一集", "/tv/Severance/S01E01.mkv"),
                    Episode("ep-2", "tv-severance", 1, 2, "第二集", "/tv/Severance/S01E02.mkv")
                )
            )
            assertEquals(2, episodeRepo.listByShowId("tv-severance").size)

            val captured = PlaybackProgress.capture(
                mediaId = "m-interstellar",
                positionMs = 1_800_000,
                durationMs = 7_200_000
            )
            assertNotNull(captured)
            progressRepo.upsert(captured!!)
            val cw = progressRepo.listContinueWatching(mediaRepo)
            assertEquals(1, cw.size)
            assertEquals("m-interstellar", cw.first().media.id)
            assertEquals("30:00 / 2:00:00", cw.first().progress.progressLabel)

            driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `config repository redacts secrets from sqlite and restores from secret store`() = runTest {
        val dir = createTempDirectory("filmly-cfg-test").toFile()
        try {
            val driver = JdbcSqlDriver(File(dir, "cfg.db").absolutePath)
            val db = AppDatabase(driver)
            val secrets = InMemorySecretStore()
            val configRepo = ConfigRepository(db, secrets)

            val initial = AppConfig(
                tmdbApiKey = "tmdb-secret-999",
                themeMode = "light",
                resourceSources = listOf(
                    ResourceSource(
                        id = "src-smb",
                        name = "客厅 NAS",
                        type = ResourceSourceType.SMB,
                        endpoint = "192.168.31.100",
                        username = "xiaoyu",
                        password = "nas-password-123",
                        path = "Media"
                    )
                ),
                llm = LlmSettings(
                    activeProviderId = "deepseek",
                    providers = mapOf(
                        "deepseek" to LlmProviderConfig(
                            apiKey = "sk-deepseek-ultra-secret",
                            baseUrl = "https://api.deepseek.com/v1",
                            model = "deepseek-chat"
                        )
                    )
                )
            )

            configRepo.saveConfig(initial)

            val rawJsonInDb = configRepo.readRawStoredJson().orEmpty()
            assertFalse(rawJsonInDb.contains("tmdb-secret-999"))
            assertFalse(rawJsonInDb.contains("nas-password-123"))
            assertFalse(rawJsonInDb.contains("sk-deepseek-ultra-secret"))
            assertTrue(secrets.snapshotKeys().isNotEmpty())

            val loaded = configRepo.loadConfig()
            assertEquals("light", loaded.themeMode)
            assertEquals("tmdb-secret-999", loaded.tmdbApiKey)
            assertEquals("nas-password-123", loaded.resourceSources.first().password)
            assertEquals("sk-deepseek-ultra-secret", loaded.llm.providers["deepseek"]?.apiKey)
            assertEquals("sk-•••ret", maskSecret("sk-deepseek-ultra-secret"))

            driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `database backup export and legacy v1 schema import upgrade cleanly`() = runTest {
        val dir = createTempDirectory("filmly-transfer-test").toFile()
        try {
            val mainPath = File(dir, "main.db").absolutePath
            val backupPath = File(dir, "export.db").absolutePath
            val legacyPath = File(dir, "legacy_v1.db").absolutePath

            val legacyDriver = JdbcSqlDriver(legacyPath)
            legacyDriver.open()
            legacyDriver.execute(
                """
                CREATE TABLE media (
                    id TEXT PRIMARY KEY,
                    title TEXT NOT NULL,
                    year TEXT NOT NULL DEFAULT '',
                    type TEXT NOT NULL DEFAULT 'unknown',
                    path TEXT NOT NULL UNIQUE,
                    full_path TEXT,
                    poster_path TEXT,
                    rating TEXT,
                    details_json TEXT,
                    date_added TEXT NOT NULL,
                    last_updated TEXT NOT NULL
                );
                """.trimIndent()
            )
            legacyDriver.execute(
                "INSERT INTO media (id, title, year, type, path, date_added, last_updated) VALUES ('old-1', '盗梦空间', '2010', 'movie', '/old/Inception.mkv', '2025-01-01', '2025-01-01')"
            )
            legacyDriver.close()

            val driver = JdbcSqlDriver(mainPath)
            val db = AppDatabase(driver)
            val transfer = DatabaseTransferService(db)
            val repo = MediaRepository(db)

            db.ensureInitialized()
            transfer.importDatabase(legacyPath)
            assertEquals(3, db.currentVersion())
            assertNotNull(repo.findById("old-1"))

            repo.setFavorite("old-1", true)
            transfer.exportDatabase(backupPath)
            assertTrue(File(backupPath).exists() && File(backupPath).length() > 0)

            repo.deleteById("old-1")
            assertNull(repo.findById("old-1"))

            transfer.importDatabase(backupPath)
            assertTrue(repo.findById("old-1")?.isFavorite == true)

            val intelDb = IntelligenceDatabase(JdbcSqlDriver(File(dir, "intel.db").absolutePath))
            val intelStore = IntelligenceStore(intelDb)
            val counts = intelStore.summaryCounts()
            assertEquals(0, counts.assetCount)

            driver.close()
            intelDb.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }
}
