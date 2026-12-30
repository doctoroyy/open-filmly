package com.openfilmly.desktop

import com.openfilmly.core.media.TitleCleanup
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmProviderPresets
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
import com.openfilmly.desktop.platform.DesktopSecretStore
import com.openfilmly.desktop.platform.DesktopSqlDriver
import com.openfilmly.desktop.player.DesktopVlcAvailability
import com.openfilmly.desktop.player.LibVlcJnaPlayer
import com.openfilmly.desktop.player.LibVlcLibraryDiscovery
import com.openfilmly.desktop.state.DesktopAppState
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.UUID
import java.util.prefs.Preferences

class DesktopAppStateEndToEndTests {

    private data class TestFixture(
        val tempDir: File,
        val prefsNode: Preferences,
        val mainDriver: DesktopSqlDriver,
        val intelDriver: DesktopSqlDriver,
        val state: DesktopAppState
    ) {
        fun close() {
            runBlocking {
                runCatching { state.player.release() }
                runCatching { state.rangeProxy.stop() }
                runCatching { mainDriver.close() }
                runCatching { intelDriver.close() }
            }
            runCatching { prefsNode.removeNode() }
            tempDir.deleteRecursively()
        }
    }

    private fun createUnavailablePlayer(): LibVlcJnaPlayer = LibVlcJnaPlayer(
        availabilityOverride = DesktopVlcAvailability(
            available = false,
            libraryDirectory = null,
            message = "测试环境模拟缺失 libvlc.dll"
        )
    )

    private fun createFixture(
        existingDir: File? = null,
        existingPrefs: Preferences? = null
    ): TestFixture {
        val tempDir = existingDir ?: Files.createTempDirectory("filmly_desktop_e2e_").toFile()
        val prefsNode = existingPrefs ?: Preferences.userNodeForPackage(DesktopAppStateEndToEndTests::class.java)
            .node("test-${UUID.randomUUID()}")
        val mainDriver = DesktopSqlDriver(File(tempDir, "open_filmly.db").absolutePath)
        val intelDriver = DesktopSqlDriver(File(tempDir, "open_filmly_intel.db").absolutePath)
        val store = DesktopSecretStore(
            storeFile = File(tempDir, "store.json"),
            isWindowsOverride = false
        )
        val state = DesktopAppState(
            appDataDir = tempDir,
            mainDriver = mainDriver,
            intelDriver = intelDriver,
            secretStore = store,
            autoInitialize = false,
            prefs = prefsNode,
            player = createUnavailablePlayer()
        )
        return TestFixture(tempDir, prefsNode, mainDriver, intelDriver, state)
    }

    private suspend fun awaitCondition(timeoutMs: Long = 5_000L, predicate: suspend () -> Boolean) {
        withTimeout(timeoutMs) {
            while (!predicate()) {
                delay(20L)
            }
        }
    }

    @Test
    fun `add and remove local folders scans media and persists config`() = runBlocking {
        val fixture = createFixture()
        val mediaFolder = File(fixture.tempDir, "Movies").apply { mkdirs() }
        File(mediaFolder, "Dune.Part.Two.2024.2160p.WEB-DL.mkv").writeBytes(ByteArray(1024))
        try {
            fixture.state.initialize()
            assertTrue(fixture.state.ui.value.isReady)
            assertTrue(fixture.state.ui.value.config.selectedFolders.isEmpty())

            fixture.state.addLocalFolder(mediaFolder.absolutePath)
            awaitCondition {
                mediaFolder.absolutePath in fixture.state.ui.value.config.selectedFolders &&
                    !fixture.state.ui.value.scanningLibrary &&
                    fixture.state.ui.value.library.rawMedia.isNotEmpty()
            }
            assertEquals(listOf(mediaFolder.absolutePath), fixture.state.configRepository.loadConfig().selectedFolders)
            assertTrue(fixture.state.ui.value.library.rawMedia.any { it.path.contains("Dune.Part.Two") })

            fixture.state.addLocalFolder(mediaFolder.absolutePath)
            assertEquals(1, fixture.state.ui.value.config.selectedFolders.size)
            assertEquals("该目录已在列表中", fixture.state.ui.value.toastMessage)

            fixture.state.removeLocalFolder(mediaFolder.absolutePath)
            awaitCondition {
                mediaFolder.absolutePath !in fixture.state.ui.value.config.selectedFolders &&
                    fixture.state.configRepository.loadConfig().selectedFolders.isEmpty()
            }
            assertTrue(fixture.state.configRepository.loadConfig().selectedFolders.isEmpty())
        } finally {
            fixture.close()
        }
    }

    @Test
    fun `favorite toggle and playback resume progress persist across restart`() = runBlocking {
        val sharedDir = Files.createTempDirectory("filmly_desktop_persist_").toFile()
        val sharedPrefs = Preferences.userNodeForPackage(DesktopAppStateEndToEndTests::class.java)
            .node("persist-${UUID.randomUUID()}")
        val first = createFixture(existingDir = sharedDir, existingPrefs = sharedPrefs)
        var second: TestFixture? = null
        try {
            first.state.initialize()
            val movie = Media(
                id = "movie-interstellar",
                title = "星际穿越 Interstellar 1080p",
                year = "2014",
                type = MediaType.MOVIE,
                path = File(sharedDir, "Interstellar.mkv").absolutePath
            )
            first.state.mediaRepository.upsert(movie)
            first.state.refreshLibrarySnapshot()

            assertFalse(first.state.ui.value.library.mediaById(movie.id)!!.isFavorite)
            first.state.toggleFavorite(movie.id)
            awaitCondition { first.state.ui.value.library.mediaById(movie.id)?.isFavorite == true }
            assertTrue(first.state.mediaRepository.findById(movie.id)?.isFavorite == true)

            first.state.playMedia(movie, startOffsetMs = 120_000L)
            awaitCondition { first.state.ui.value.playback != null }
            first.state.player.seekTo(345_000L)
            assertEquals(345_000L, first.state.player.snapshotFlow.value.positionMs)

            first.state.closePlayer()
            awaitCondition {
                first.state.ui.value.playback == null &&
                    first.state.ui.value.allProgress[movie.id]?.positionMs == 345_000
            }
            assertTrue(first.state.ui.value.continueWatching.any { it.media.id == movie.id })

            runCatching { first.state.player.release() }
            runCatching { first.state.rangeProxy.stop() }
            first.mainDriver.close()
            first.intelDriver.close()

            second = createFixture(existingDir = sharedDir, existingPrefs = sharedPrefs)
            second.state.initialize()
            assertTrue(second.state.ui.value.library.mediaById(movie.id)?.isFavorite == true)
            assertEquals(345_000, second.state.ui.value.allProgress[movie.id]?.positionMs)
            assertTrue(second.state.ui.value.continueWatching.any { it.media.id == movie.id })
        } finally {
            second?.close() ?: run {
                runCatching { sharedPrefs.removeNode() }
                sharedDir.deleteRecursively()
            }
        }
    }

    @Test
    fun `agent reopens persisted cards and never applies an ordinal across an empty reply`() = runBlocking {
        val fixture = createFixture()
        val state = fixture.state
        try {
            state.initialize()
            val movie = Media("moon", "月球", "2009", MediaType.MOVIE, "/moon.mkv",
                genres = listOf("科幻"), rating = "8.0")
            state.mediaRepository.upsertAll(listOf(
                movie,
                movie.copy(id = "space", title = "星际穿越", rating = "9.4", path = "/space.mkv"),
                movie.copy(id = "show", title = "三体", rating = "9.6", type = MediaType.TV, path = "/show"),
            ))
            state.refreshLibrarySnapshot()
            suspend fun send(text: String): List<String?> {
                val count = state.ui.value.agentMessages.size
                state.sendAgentMessage(text)
                awaitCondition {
                    val ui = state.ui.value
                    ui.agentError != null || (!ui.agentBusy && ui.agentMessages.size == count + 2)
                }
                assertNull(state.ui.value.agentError)
                return state.ui.value.agentMessages.last().items.map { it.mediaId }
            }

            assertEquals(listOf("space", "moon"), send("推荐几部高分未看的科幻片"))
            val conversation = requireNotNull(state.ui.value.activeAgentConversationId)
            state.newAgentConversation()
            assertTrue(state.ui.value.agentMessages.isEmpty())
            state.selectAgentConversation(conversation)
            awaitCondition { state.ui.value.agentMessages.size == 2 }
            assertEquals(listOf("moon"), send("收藏第二部"))
            assertTrue(state.mediaRepository.findById("moon")!!.isFavorite)
            assertTrue(state.ui.value.library.mediaById("moon")!!.isFavorite)

            assertTrue(send("推荐未看的恐怖片").isEmpty())
            assertTrue(send("取消收藏第一部").isEmpty())
            assertTrue(state.mediaRepository.findById("moon")!!.isFavorite)
            assertFalse(state.mediaRepository.findById("space")!!.isFavorite)
            assertNull(state.ui.value.playback)
        } finally {
            fixture.close()
        }
    }

    @Test
    fun `title cleanup strips release noise and extracts season episode metadata`() {
        assertEquals("沙丘2", TitleCleanup.cleanDisplayTitle("沙丘2 (2024) 2160p WEB-DL"))
        assertEquals("星际穿越 Interstellar", TitleCleanup.cleanDisplayTitle("星际穿越 Interstellar 1080p"))
        assertEquals("人生切割术", TitleCleanup.cleanDisplayTitle("人生切割术"))

        val parsedMovie = TitleCleanup.parse("Interstellar.2014.2160p.BluRay.x265.DTS-HD.mkv")
        assertEquals("Interstellar", parsedMovie.title)
        assertEquals("2014", parsedMovie.year)
        assertEquals(MediaType.MOVIE, parsedMovie.inferredType)
        assertFalse(parsedMovie.isExtraOrSample)

        val parsedTv = TitleCleanup.parse("Severance.S01E02.Half.Loop.1080p.WEB-DL.mkv")
        assertEquals("Severance", parsedTv.title)
        assertEquals(1, parsedTv.seasonNumber)
        assertEquals(2, parsedTv.episodeNumber)
        assertEquals(MediaType.TV, parsedTv.inferredType)

        val parsedZhTv = TitleCleanup.parse("葬送的芙莉莲 第05集 1080p.mp4")
        assertEquals("葬送的芙莉莲", parsedZhTv.title)
        assertEquals(1, parsedZhTv.seasonNumber)
        assertEquals(5, parsedZhTv.episodeNumber)
        assertEquals(MediaType.TV, parsedZhTv.inferredType)

        val parsedSample = TitleCleanup.parse("Dune.2024.sample.1080p.mkv")
        assertTrue(parsedSample.isExtraOrSample)

        assertEquals("Severance", TitleCleanup.cleanShowFolderTitle("Severance.Season 1.1080p"))
    }

    @Test
    fun `quickSearch filters library items and clears on blank query`() = runBlocking {
        val fixture = createFixture()
        try {
            fixture.state.initialize()
            fixture.state.mediaRepository.upsertAll(
                listOf(
                    Media(id = "q-1", title = "沙丘2 (2024) 2160p WEB-DL", year = "2024", type = MediaType.MOVIE, path = "demo://dune2"),
                    Media(id = "q-2", title = "人生切割术 Severance", year = "2022", type = MediaType.TV, path = "demo://severance"),
                    Media(id = "q-3", title = "葬送的芙莉莲", year = "2023", type = MediaType.TV, path = "demo://frieren")
                )
            )
            fixture.state.refreshLibrarySnapshot()

            fixture.state.updateSearchQuery("沙丘")
            awaitCondition { fixture.state.ui.value.quickSearch.isNotEmpty() }
            assertTrue(fixture.state.ui.value.quickSearch.any { it.mediaId == "q-1" })
            assertFalse(fixture.state.ui.value.quickSearch.any { it.mediaId == "q-3" })

            fixture.state.updateSearchQuery("Severance")
            awaitCondition { fixture.state.ui.value.quickSearch.any { it.mediaId == "q-2" } }
            assertFalse(fixture.state.ui.value.quickSearch.any { it.mediaId == "q-1" })

            fixture.state.updateSearchQuery("   ")
            awaitCondition { fixture.state.ui.value.quickSearch.isEmpty() }
            assertTrue(fixture.state.ui.value.quickSearch.isEmpty())
        } finally {
            fixture.close()
        }
    }

    @Test
    fun `ai privacy consent state persists across instances and exempts local ollama`() = runBlocking {
        val sharedDir = Files.createTempDirectory("filmly_desktop_consent_").toFile()
        val sharedPrefs = Preferences.userNodeForPackage(DesktopAppStateEndToEndTests::class.java)
            .node("consent-${UUID.randomUUID()}")
        val first = createFixture(existingDir = sharedDir, existingPrefs = sharedPrefs)
        var second: TestFixture? = null
        try {
            first.state.initialize()

            val ollamaConfig = AppConfig(
                llm = LlmSettings(
                    activeProviderId = LlmProviderPresets.ollama.id,
                    providers = mapOf(
                        LlmProviderPresets.ollama.id to LlmProviderConfig(
                            apiKey = "",
                            baseUrl = LlmProviderPresets.ollama.defaultBaseUrl,
                            model = "qwen2.5:7b"
                        )
                    )
                )
            )
            first.state.saveConfig(ollamaConfig)
            assertFalse(first.state.ui.value.aiConsentGranted)
            assertFalse(first.state.needsCloudAiConsent())

            val cloudConfig = AppConfig(
                llm = LlmSettings(
                    activeProviderId = LlmProviderPresets.gemini.id,
                    providers = mapOf(
                        LlmProviderPresets.gemini.id to LlmProviderConfig(
                            apiKey = "unit-test-placeholder",
                            baseUrl = LlmProviderPresets.gemini.defaultBaseUrl,
                            model = LlmProviderPresets.gemini.defaultModel
                        )
                    )
                )
            )
            first.state.saveConfig(cloudConfig)
            assertTrue(first.state.needsCloudAiConsent())
            assertEquals(LlmProviderPresets.gemini.displayName, first.state.activeProviderDisplayName())

            first.state.markAiConsentGranted()
            assertTrue(first.state.ui.value.aiConsentGranted)
            assertFalse(first.state.needsCloudAiConsent())

            runCatching { first.state.player.release() }
            runCatching { first.state.rangeProxy.stop() }
            first.mainDriver.close()
            first.intelDriver.close()

            second = createFixture(existingDir = sharedDir, existingPrefs = sharedPrefs)
            second.state.initialize()
            assertTrue(second.state.ui.value.aiConsentGranted)
            assertFalse(second.state.needsCloudAiConsent())
        } finally {
            second?.close() ?: run {
                runCatching { sharedPrefs.removeNode() }
                sharedDir.deleteRecursively()
            }
        }
    }

    @Test
    fun `libvlc jna player emits fault tolerant state flow when native library is missing`() = runBlocking {
        assertEquals("libvlc.dll", LibVlcLibraryDiscovery.libraryFileName("Windows 11"))
        assertEquals("libvlc.dylib", LibVlcLibraryDiscovery.libraryFileName("Mac OS X"))
        assertEquals("libvlc.so", LibVlcLibraryDiscovery.libraryFileName("Linux"))

        val player = createUnavailablePlayer()
        assertEquals(PlaybackEngineKind.LIBVLC, player.kind)
        assertFalse(player.availability.available)
        assertEquals(PlaybackStatus.IDLE, player.snapshotFlow.value.status)
        assertNull(player.frameBitmap.value)

        player.load(
            PlaybackSourceDescriptor(
                urlOrPath = "demo://missing_vlc_demo.mkv",
                title = "Demo",
                startPositionMs = 15_000L
            )
        )
        val afterLoad = player.snapshotFlow.value
        assertEquals(PlaybackStatus.ERROR, afterLoad.status)
        assertFalse(afterLoad.isBuffering)
        assertEquals(15_000L, afterLoad.positionMs)
        assertNotNull(afterLoad.errorMessage)
        assertTrue(afterLoad.errorMessage!!.contains("libvlc.dll"))
        assertNull(player.frameBitmap.value)

        player.play()
        player.pause()
        player.seekTo(42_000L)
        assertEquals(42_000L, player.snapshotFlow.value.positionMs)
        player.seekTo(-500L)
        assertEquals(0L, player.snapshotFlow.value.positionMs)

        player.setSpeed(1.5f)
        assertEquals(1.5f, player.snapshotFlow.value.playbackSpeed, 0.001f)
        player.setSpeed(9.0f)
        assertEquals(4.0f, player.snapshotFlow.value.playbackSpeed, 0.001f)

        player.setVolume(65)
        assertEquals(65, player.snapshotFlow.value.volume)
        player.setVolume(200)
        assertEquals(100, player.snapshotFlow.value.volume)

        player.selectAudioTrack("1")
        player.addExternalSubtitle("/tmp/demo.srt", "简体中文")
        assertEquals("/tmp/demo.srt", player.snapshotFlow.value.selectedExternalSubtitleUri)
        player.selectSubtitleTrack(null)
        assertNull(player.snapshotFlow.value.selectedExternalSubtitleUri)

        player.stop()
        assertEquals(PlaybackStatus.IDLE, player.snapshotFlow.value.status)

        player.release()
        player.release()
    }

    @Test
    fun `openlist source and sentry diagnostics config persist and export archive`() = runBlocking {
        val sharedDir = Files.createTempDirectory("filmly_desktop_openlist_diag_").toFile()
        val sharedPrefs = Preferences.userNodeForPackage(DesktopAppStateEndToEndTests::class.java)
            .node("ol-diag-${UUID.randomUUID()}")
        val first = createFixture(existingDir = sharedDir, existingPrefs = sharedPrefs)
        var second: TestFixture? = null
        try {
            first.state.initialize()
            val dsnSample = listOf("https://", "demo", "@", "example.invalid", "/789").joinToString("")
            first.state.saveConfig(
                first.state.ui.value.config.copy(
                    crashReportingEnabled = false,
                    sentryDsn = dsnSample
                )
            )
            val openListSource = ResourceSource(
                id = "ol-desktop-1",
                name = "家庭 OpenList",
                type = ResourceSourceType.OPENLIST,
                endpoint = "http://openlist.example.invalid:5244",
                protocolScheme = "http",
                port = "5244",
                username = "",
                password = "demo-pass",
                path = "/Movies"
            )
            first.state.saveResourceSource(openListSource)
            awaitCondition {
                // saveConfig updates UI before the asynchronous write completes.
                first.state.ui.value.config.resourceSources.any { it.id == openListSource.id } &&
                    first.state.configRepository.loadConfig().resourceSources.any { it.id == openListSource.id }
            }

            val exportZip = File(sharedDir, "diagnostics-export.zip")
            first.state.exportDiagnostics(exportZip)
            awaitCondition { exportZip.exists() && exportZip.length() > 0L }
            assertTrue(exportZip.length() > 0L)

            runCatching { first.state.player.release() }
            runCatching { first.state.rangeProxy.stop() }
            first.mainDriver.close()
            first.intelDriver.close()

            second = createFixture(existingDir = sharedDir, existingPrefs = sharedPrefs)
            second.state.initialize()
            val reloaded = second.state.ui.value.config
            assertFalse(reloaded.crashReportingEnabled)
            assertEquals(dsnSample, reloaded.sentryDsn)
            assertTrue(reloaded.resourceSources.any { it.id == openListSource.id && it.type == ResourceSourceType.OPENLIST })
        } finally {
            second?.close() ?: run {
                runCatching { sharedPrefs.removeNode() }
                sharedDir.deleteRecursively()
            }
        }
    }
}
