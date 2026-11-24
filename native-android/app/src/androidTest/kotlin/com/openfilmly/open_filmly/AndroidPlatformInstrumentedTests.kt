package com.openfilmly.open_filmly

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.DatabaseTransferService
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackEngineRouter
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.open_filmly.platform.AndroidSecretStore
import com.openfilmly.open_filmly.platform.AndroidSqlDriver
import com.openfilmly.open_filmly.playback.LibVlcPlaybackEngine
import com.openfilmly.open_filmly.playback.Media3ExoPlayerEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

@RunWith(AndroidJUnit4::class)
class AndroidPlatformInstrumentedTests {

    @Test
    fun androidSqlDriverAndRepositoriesWorkOnRealSqliteDevice() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(context.cacheDir, "instr_db_test_${System.currentTimeMillis()}").apply { mkdirs() }
        try {
            val dbFile = File(dir, "main.db")
            val backupFile = File(dir, "backup.db")
            val driver = AndroidSqlDriver(context, dbFile.absolutePath)
            val appDb = AppDatabase(driver)
            assertEquals(3, appDb.currentVersion())

            val mediaRepo = MediaRepository(appDb)
            val progressRepo = PlaybackProgressRepository(appDb)
            val transfer = DatabaseTransferService(appDb)

            val item = Media(
                id = "android-test-1",
                title = "星际穿越",
                year = "2014",
                type = MediaType.MOVIE,
                path = "/sdcard/Movies/Interstellar.mkv",
                rating = "9.4",
                overview = "穿越土星虫洞探索宇宙深处的救赎史诗。",
                genres = listOf("科幻", "冒险"),
                isFavorite = true
            )
            mediaRepo.upsert(item)
            assertEquals(1, mediaRepo.count())
            assertEquals(1, mediaRepo.searchFts("虫洞").size)

            PlaybackProgress.capture(item.id, 600_000, 3_600_000)?.let { progressRepo.upsert(it) }
            assertEquals(1, progressRepo.listContinueWatching(mediaRepo).size)

            transfer.exportDatabase(backupFile.absolutePath)
            assertTrue(backupFile.exists() && backupFile.length() > 0)

            mediaRepo.deleteById(item.id)
            assertNull(mediaRepo.findById(item.id))

            transfer.importDatabase(backupFile.absolutePath)
            assertNotNull(mediaRepo.findById(item.id))
            driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun androidSecretStoreAndConfigRepositoryIsolateCredentials() = runBlocking {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val dir = File(context.cacheDir, "instr_secret_test_${System.currentTimeMillis()}").apply { mkdirs() }
        try {
            val driver = AndroidSqlDriver(context, File(dir, "cfg.db").absolutePath)
            val appDb = AppDatabase(driver)
            val secretStore = AndroidSecretStore(context)
            val repo = ConfigRepository(appDb, secretStore)

            val cfg = AppConfig(
                tmdbApiKey = "tmdb-android-real-secret",
                themeMode = "light",
                llm = LlmSettings(
                    activeProviderId = "qwen",
                    providers = mapOf(
                        "qwen" to LlmProviderConfig(
                            apiKey = "sk-qwen-real-device-key",
                            baseUrl = "https://dashscope.aliyuncs.com/compatible-mode/v1",
                            model = "qwen-plus"
                        )
                    )
                )
            )
            repo.saveConfig(cfg)
            val rawDb = repo.readRawStoredJson().orEmpty()
            assertFalse(rawDb.contains("tmdb-android-real-secret"))
            assertFalse(rawDb.contains("sk-qwen-real-device-key"))

            val loaded = repo.loadConfig()
            assertEquals("light", loaded.themeMode)
            assertEquals("tmdb-android-real-secret", loaded.tmdbApiKey)
            assertEquals("sk-qwen-real-device-key", loaded.llm.providers["qwen"]?.apiKey)

            driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun realMedia3ExoPlayerAndLibVlcEnginesInstantiateAndSwitchCleanly() = runBlocking(Dispatchers.Main) {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val router = PlaybackEngineRouter(
            factories = mapOf(
                PlaybackEngineKind.EXOPLAYER to { Media3ExoPlayerEngine(context) },
                PlaybackEngineKind.LIBVLC to { LibVlcPlaybackEngine(context) }
            )
        )

        val exo = router.open(
            PlaybackSourceDescriptor(urlOrPath = "https://127.0.0.1:1/nonexistent.mp4", startPositionMs = 12_000L),
            preferred = PlaybackEngineKind.EXOPLAYER
        )
        assertEquals(PlaybackEngineKind.EXOPLAYER, exo.kind)

        val vlc = router.switchEngineKeepingPosition(PlaybackEngineKind.LIBVLC)
        assertNotNull(vlc)
        assertEquals(PlaybackEngineKind.LIBVLC, vlc?.kind)

        router.release()
    }
}
