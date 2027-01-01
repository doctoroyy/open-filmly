package com.openfilmly.core

import com.openfilmly.core.agent.AgentViewingProfile
import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.sqrt

class AgentViewingProfileTests {
    private class Library(db: AppDatabase) {
        val media = MediaRepository(db)
        val progress = PlaybackProgressRepository(db)
        val episodes = EpisodeRepository(db)
        val now = System.currentTimeMillis()

        fun film(id: String, vararg genres: String, tmdbId: Int? = null) = Media(
            id = id, title = "Private film $id", path = "/private/$id", type = MediaType.MOVIE,
            genres = genres.toList(), tmdbId = tmdbId,
        )

        suspend fun finish(id: String, daysAgo: Int = 0) {
            progress.upsert(PlaybackProgress(id, 7_200_000, 7_200_000, now - daysAgo * 86_400_000L, completed = true))
        }

        suspend fun profile() = AgentViewingProfile.load(media, progress)
    }

    private suspend fun withLibrary(test: suspend Library.() -> Unit) {
        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        try {
            Library(db).test()
        } finally {
            db.driver.close()
        }
    }

    @Test
    fun repeatedIndependentCompletionsIncreaseRankUpToFourAndClearingHistoryResetsIt() = runTest {
        withLibrary {
            val target = film("target", "科幻", "喜剧")
            media.upsertAll(listOf(
                film("a", " SCI-FI ", "科幻", tmdbId = 42), film("duplicate", "科幻", tmdbId = 42),
                film("b", "Science Fiction"), film("c", "科幻"),
            ))
            assertEquals("", profile().summary())
            finish("a")
            finish("duplicate")
            assertEquals(0.75, profile().score(target), 0.001)
            assertEquals("科幻（弱）", profile().summary())
            finish("b")
            assertEquals(3.25, profile().score(target), 0.001)
            finish("c")
            assertEquals(4.0, profile().score(target), 0.0)
            assertEquals(0.0, profile().score(film("other", "爱情")), 0.0)
            assertEquals("科幻（强）", profile().summary())
            progress.clearAll()
            assertEquals(0.0, profile().score(target), 0.0)
        }
    }

    @Test
    fun previewsAndMissingMediaAreIgnoredAndRecentCompletionsOutweighOldAndPartialViews() = runTest {
        withLibrary {
            val preview = film("preview", "喜剧")
            val partial = film("partial", "动作")
            val recent = film("recent", "剧情")
            val old = film("old", "恐怖")
            media.upsertAll(listOf(preview, partial, recent, old, film("brief", "喜剧")))
            progress.upsert(PlaybackProgress("preview", 45_000, 46_000))
            progress.upsert(PlaybackProgress("brief", 350_000, 7_200_000))
            finish("missing")
            assertEquals("", profile().summary())
            progress.upsert(PlaybackProgress("partial", 3_600_000, 7_200_000))
            finish("recent")
            finish("old", daysAgo = 90)
            val result = profile()
            assertEquals(0.0, result.score(preview), 0.0)
            assertEquals(0.1875, result.score(partial), 0.001)
            assertEquals(0.375, result.score(old), 0.001)
            assertTrue(result.score(recent) > result.score(old))
            assertEquals("剧情（弱）、恐怖（弱）、动作（弱）", result.summary())
        }
    }

    @Test
    fun repeatedEpisodesCountAsOneSeriesAndOnlySafeGenreNamesReachSummary() = runTest {
        withLibrary {
            val show = film("show", "纪录片", "documentary", "音乐", "私人标签", "smb://private").copy(type = MediaType.TV)
            media.upsert(show)
            for (number in 1..5) {
                val id = "episode-$number"
                episodes.upsert(Episode(id, show.id, 1, number, path = "/private/$id"))
                finish(id)
            }
            val result = profile()
            assertEquals(0.75 / sqrt(2.0), result.score(film("target", "纪录")), 0.001)
            assertEquals(0.0, result.score(film("other", "私人标签")), 0.0)
            assertEquals("纪录（弱）、音乐（弱）", result.summary())
        }
    }
}
