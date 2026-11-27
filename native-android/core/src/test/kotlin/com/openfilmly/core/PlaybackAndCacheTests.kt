package com.openfilmly.core

import com.openfilmly.core.cache.FilmlyImageCache
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import com.openfilmly.core.playback.FakePlaybackEngine
import com.openfilmly.core.playback.PlaybackEngineKind
import com.openfilmly.core.playback.PlaybackEngineRouter
import com.openfilmly.core.playback.PlaybackSnapshot
import com.openfilmly.core.playback.PlaybackSourceDescriptor
import com.openfilmly.core.playback.PlaybackStatus
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.io.path.createTempDirectory

class PlaybackAndCacheTests {

    @Test
    fun `playback engine router recommends libvlc for ass or iso and preserves position on switch`() = runTest {
        val router = PlaybackEngineRouter(
            factories = mapOf(
                PlaybackEngineKind.EXOPLAYER to { FakePlaybackEngine(PlaybackEngineKind.EXOPLAYER) },
                PlaybackEngineKind.LIBVLC to { FakePlaybackEngine(PlaybackEngineKind.LIBVLC) }
            )
        )

        val recAss = router.recommendEngine(
            urlOrPath = "/movies/Anime.mkv",
            externalSubtitles = listOf("/movies/Anime.chs.ass"),
            preferred = PlaybackEngineKind.EXOPLAYER
        )
        assertEquals(PlaybackEngineKind.LIBVLC, recAss)

        val active = router.open(
            PlaybackSourceDescriptor(
                urlOrPath = "/movies/Test.mp4",
                title = "Test",
                startPositionMs = 5_000L
            ),
            preferred = PlaybackEngineKind.EXOPLAYER
        )
        assertEquals(PlaybackEngineKind.EXOPLAYER, active.kind)
        active.play()
        active.seekTo(125_000L)
        assertEquals(PlaybackStatus.PLAYING, active.snapshotFlow.value.status)

        val switched = router.switchEngineKeepingPosition(PlaybackEngineKind.LIBVLC)
        assertNotNull(switched)
        assertEquals(PlaybackEngineKind.LIBVLC, switched?.kind)
        assertEquals(125_000L, switched?.snapshotFlow?.value?.positionMs)

        router.release()
    }

    @Test
    fun `switchEngineKeepingPosition preserves startPositionMs when active engine failed at zero`() = runTest {
        val failingExo = object : com.openfilmly.core.playback.PlaybackEngine {
            override val kind = PlaybackEngineKind.EXOPLAYER
            private val state = MutableStateFlow(PlaybackSnapshot(engine = PlaybackEngineKind.EXOPLAYER))
            override val snapshotFlow: StateFlow<PlaybackSnapshot> = state.asStateFlow()
            override val events = snapshotFlow
            override suspend fun load(source: PlaybackSourceDescriptor) {
                assertFalse(PlaybackSnapshot().fallbackToLibVlcRecommended)
                state.value = state.value.copy(
                    status = PlaybackStatus.ERROR,
                    positionMs = 0L,
                    errorMessage = "MediaCodecVideoDecoderException",
                    fallbackToLibVlcRecommended = true
                )
            }
            override suspend fun play() {}
            override suspend fun pause() {}
            override suspend fun seekTo(positionMs: Long) {}
            override suspend fun setSpeed(speed: Float) {}
            override suspend fun selectAudioTrack(trackId: String) {}
            override suspend fun selectSubtitleTrack(trackId: String?) {}
            override suspend fun addExternalSubtitle(pathOrUrl: String, label: String) {}
            override suspend fun release() {}
        }
        val router = PlaybackEngineRouter(
            factories = mapOf(
                PlaybackEngineKind.EXOPLAYER to { failingExo },
                PlaybackEngineKind.LIBVLC to { FakePlaybackEngine(PlaybackEngineKind.LIBVLC) }
            )
        )
        val first = router.open(
            PlaybackSourceDescriptor(
                urlOrPath = "http://127.0.0.1:9999/test.mkv",
                title = "HEVC 10bit",
                startPositionMs = 180_000L
            ),
            preferred = PlaybackEngineKind.EXOPLAYER
        )
        assertEquals(PlaybackStatus.ERROR, first.snapshotFlow.value.status)
        assertTrue(first.snapshotFlow.value.fallbackToLibVlcRecommended)

        val fallback = router.switchEngineKeepingPosition(PlaybackEngineKind.LIBVLC)
        assertNotNull(fallback)
        assertEquals(PlaybackEngineKind.LIBVLC, fallback?.kind)
        assertEquals(180_000L, fallback?.snapshotFlow?.value?.positionMs)

        router.release()
    }

    @Test
    fun `image cache stores remote image in disk and hits memory on second read`() = runTest {
        val dir = createTempDirectory("filmly-img-cache").toFile()
        try {
            var networkHits = 0
            val bytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 1, 2, 3, 4)
            val http = object : HttpTransport {
                override suspend fun execute(request: HttpRequest): HttpResponse {
                    networkHits++
                    return HttpResponse(200, body = bytes)
                }
            }

            val cache = FilmlyImageCache(dir, http)
            val first = cache.getOrFetch("https://image.tmdb.org/t/p/w500/poster.jpg")
            val second = cache.getOrFetch("https://image.tmdb.org/t/p/w500/poster.jpg")

            assertArrayEquals(bytes, first)
            assertArrayEquals(bytes, second)
            assertEquals(1, networkHits)

            // 模拟重新启动冷内存，从磁盘命中
            val coldCache = FilmlyImageCache(dir, http)
            val fromDisk = coldCache.getOrFetch("https://image.tmdb.org/t/p/w500/poster.jpg")
            assertArrayEquals(bytes, fromDisk)
            assertEquals(1, networkHits)
        } finally {
            dir.deleteRecursively()
        }
    }
}
