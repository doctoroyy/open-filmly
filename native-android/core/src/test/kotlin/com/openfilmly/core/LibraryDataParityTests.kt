package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.InMemorySecretStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.LegacyDatabaseMigrator
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.media.LibraryEpisodeStats
import com.openfilmly.core.media.LibraryShelfClassifier
import com.openfilmly.core.media.LibrarySnapshot
import com.openfilmly.core.media.MediaLibraryBrowser
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.media.fetchResumeShelf
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.time.ZoneId
import kotlin.io.path.createTempDirectory

/**
 * 媒体库数据口径（分类 / 去重 / 计数 / 货架取数 / 最近播放）与旧库迁移的对照测试。
 * 规则来源：Flutter `library_shelf.dart`、`media_repository.dart`、`playback_progress_repository.dart`；
 * 用例移植自 Swift `MediaPipelineTests` / `DatabaseAndModelsTests`。
 */
class LibraryDataParityTests {

    private fun media(
        id: String,
        title: String,
        type: MediaType = MediaType.MOVIE,
        path: String = "/Movies/$id.mkv",
        fullPath: String? = null,
        genres: List<String> = emptyList(),
        tmdbId: Int? = null,
        year: String = "",
        rating: String? = null,
        posterPath: String? = null,
        dateAdded: String = "",
        isFavorite: Boolean = false,
    ) = Media(
        id = id, title = title, year = year, type = type, path = path, fullPath = fullPath,
        posterPath = posterPath, rating = rating, genres = genres, tmdbId = tmdbId,
        dateAdded = dateAdded, isFavorite = isFavorite,
    )

    private fun shelf(media: Media) = LibraryShelfClassifier.classify(media)

    // ── 分类器 ──

    @Test
    fun `shelf classifier follows flutter rules`() {
        // 未匹配 TMDB 的条目不进电影 / 电视剧主墙。
        assertEquals(LibraryShelf.OTHER, shelf(media("u1", "Random", path = "/Movies/random.mkv")))
        assertEquals(LibraryShelf.OTHER, shelf(media("u2", "Some Show", type = MediaType.TV, path = "/TV/show")))

        // 目录级动漫信号在刮削前就生效。
        assertEquals(
            LibraryShelf.ANIME,
            shelf(media("a1", "葬送的芙莉莲", type = MediaType.TV, path = "/Anime/Frieren/S01E01.mkv"))
        )
        assertEquals(LibraryShelf.ANIME, shelf(media("a2", "x", path = "D:\\动漫\\x.mkv")))
        assertEquals(LibraryShelf.ANIME, shelf(media("a3", "x", path = "/nas/x.mkv", fullPath = "/nas/番剧")))
        // 「动漫」只是目录名的一部分时不算目录信号。
        assertEquals(LibraryShelf.OTHER, shelf(media("a4", "x", path = "/nas/我的动漫收藏/x.mkv")))

        assertEquals(
            LibraryShelf.DOCUMENTARY,
            shelf(media("d1", "Planet Earth", type = MediaType.TV, path = "/TV/pe", genres = listOf("Documentary"), tmdbId = 1044))
        )
        assertEquals(LibraryShelf.DOCUMENTARY, shelf(media("d2", "x", path = "/nas/纪录片/x.mkv")))
        assertEquals(LibraryShelf.VARIETY, shelf(media("v1", "x", type = MediaType.TV, path = "/nas/综艺/x")))
        assertEquals(
            LibraryShelf.VARIETY,
            shelf(media("v2", "x", type = MediaType.TV, path = "/tv/x", genres = listOf(" Reality "), tmdbId = 1))
        )
        assertEquals(LibraryShelf.CONCERT, shelf(media("c0", "x", path = "/nas/Live  Tour 2019/x.mkv")))

        // 与 Flutter `_titleConcert`（演唱会|concert|live (in|at|tour)|巡演|live album）对齐。
        assertEquals(
            LibraryShelf.CONCERT,
            shelf(media("c1", "Taylor Swift The Eras Tour Concert", path = "/Movies/eras.mkv", genres = listOf("音乐"), tmdbId = 1160164))
        )
        // 仅有「Tour Live」而不含上述关键词的音乐片，落入电影货架。
        assertEquals(
            LibraryShelf.MOVIE,
            shelf(media("c2", "Taylor Swift The Eras Tour Live", path = "/Movies/eras.mkv", genres = listOf("音乐"), tmdbId = 1160164))
        )

        assertEquals(
            LibraryShelf.MOVIE,
            shelf(media("m1", "Dune Part Two", path = "/Movies/dune2.mkv", genres = listOf("Sci-Fi"), tmdbId = 693134))
        )
        assertEquals(
            LibraryShelf.TV,
            shelf(media("t1", "怪奇物语", type = MediaType.TV, path = "/TV/st", genres = listOf("悬疑"), tmdbId = 66732))
        )
        assertEquals(
            LibraryShelf.OTHER,
            shelf(media("k1", "Unknown Kind", type = MediaType.UNKNOWN, path = "/x/y.mkv", tmdbId = 5))
        )
        // 已匹配 + 动画题材 → 动漫（电影与剧集都算）。
        assertEquals(
            LibraryShelf.ANIME,
            shelf(media("an1", "千与千寻", path = "/Movies/spirited.mkv", genres = listOf("动画", "奇幻"), tmdbId = 129))
        )
        // 题材没有刮削结果（无 TMDB id）时不生效。
        assertEquals(
            LibraryShelf.OTHER,
            shelf(media("an2", "千与千寻", path = "/Movies/spirited.mkv", genres = listOf("动画")))
        )

        // 带编号的课时标题 → 其他。
        assertEquals(
            LibraryShelf.OTHER,
            shelf(media("l1", "第1课 Swift 并发模型", path = "/Movies/lesson1.mp4", genres = listOf("Sci-Fi"), tmdbId = 999))
        )
        assertEquals(LibraryShelf.OTHER, shelf(media("l2", "02 布局基础", path = "/Movies/l2.mp4", tmdbId = 999)))
        assertEquals(LibraryShelf.OTHER, shelf(media("l3", "1 1 入门", path = "/Movies/l3.mp4", tmdbId = 999)))
        // 「24：逆转时空」「2001太空漫游」这类数字开头的正片不是课时。
        assertEquals(LibraryShelf.MOVIE, shelf(media("n1", "24：逆转时空", path = "/Movies/24.mkv", tmdbId = 1)))
        assertEquals(LibraryShelf.MOVIE, shelf(media("n2", "2001太空漫游", path = "/Movies/2001.mkv", tmdbId = 2)))
        assertEquals(LibraryShelf.MOVIE, shelf(media("n3", "08/15", path = "/Movies/0815.mkv", tmdbId = 3)))
        // 「03年夏天」数字后面没有分隔符，也不是课时。
        assertEquals(LibraryShelf.MOVIE, shelf(media("n4", "03年夏天", path = "/Movies/summer03.mkv", tmdbId = 4)))
        // 「12 怒汉」数字 + 空格开头：Flutter 规则下按课时处理（原版行为，保持一致）。
        assertEquals(LibraryShelf.OTHER, shelf(media("n5", "12 怒汉", path = "/Movies/12am.mkv", tmdbId = 5)))
    }

    @Test
    fun `shelf classifier word boundaries are ascii only like dart`() {
        // Dart 的 `\b` 只认 ASCII 词字符：紧贴中文的 vue / css 仍算独立单词。
        assertEquals(LibraryShelf.OTHER, shelf(media("w1", "学习vue实战", path = "/dl/a.mp4", tmdbId = 1)))
        assertEquals(LibraryShelf.OTHER, shelf(media("w2", "尚硅谷CSS3入门", path = "/dl/b.mp4", tmdbId = 1)))
        assertEquals(LibraryShelf.OTHER, shelf(media("w3", "x", path = "/dl/Node.JS 实战/b.mp4", tmdbId = 1)))
        assertEquals(LibraryShelf.OTHER, shelf(media("w4", "Movie", path = "/dl/movie-sample.mkv", tmdbId = 1)))
        assertEquals(LibraryShelf.OTHER, shelf(media("w5", "x", path = "/dl/ubuntu-24.04.iso", tmdbId = 1)))
        // 夹在 ASCII 词字符中间的不算。
        assertEquals(LibraryShelf.MOVIE, shelf(media("w6", "Revue", path = "/Movies/revue.mkv", tmdbId = 1)))
        assertEquals(LibraryShelf.MOVIE, shelf(media("w7", "Reactor", path = "/Movies/reactor.mkv", tmdbId = 1)))
        assertEquals(LibraryShelf.MOVIE, shelf(media("w8", "Sampler", path = "/Movies/sampler_x.mkv", tmdbId = 1)))
        // 中文关键词直接子串匹配。
        assertEquals(LibraryShelf.OTHER, shelf(media("w9", "x", path = "/dl/极客时间/x.mp4", tmdbId = 1)))
        assertEquals(LibraryShelf.OTHER, shelf(media("w10", "过渡和动画", path = "/dl/x.mp4", genres = listOf("动画"), tmdbId = 1)))
        // 课程关键词优先于目录级动漫信号。
        assertEquals(LibraryShelf.OTHER, shelf(media("w11", "x", path = "/动漫/教程/x.mp4")))
    }

    // ── 去重 / 浏览 / 排序 / 计数 ──

    @Test
    fun `deduplicate shows keeps row with most distinct episodes`() {
        val smb = media("tv:smb", "怪奇物语", type = MediaType.TV, path = "smb://nas/st", tmdbId = 66732, posterPath = "/a.jpg")
        val local = media("tv:local", "怪奇物语", type = MediaType.TV, path = "/Volumes/nas/st", tmdbId = 66732)
        val other = media("tv:other", "绝命毒师", type = MediaType.TV, path = "/tv/bb", tmdbId = 1396)
        val unmatched = media("tv:raw", "怪奇物语", type = MediaType.TV, path = "/tv/raw")
        val movieSameId = media("m:66732", "同号电影", path = "/m/x.mkv", tmdbId = 66732)
        val items = listOf(smb, unmatched, local, movieSameId, other)

        // 集数多的胜出；未匹配的剧与电影不参与去重；独立条目在前、分组结果按首次出现顺序在后。
        val byEpisodes = MediaLibraryBrowser.deduplicateShows(items, mapOf("tv:smb" to 3, "tv:local" to 8))
        assertEquals(listOf("tv:raw", "m:66732", "tv:local", "tv:other"), byEpisodes.map { it.id })

        // 集数相同 → 元数据质量（有海报）胜出。
        val byQuality = MediaLibraryBrowser.deduplicateShows(items, mapOf("tv:smb" to 8, "tv:local" to 8))
        assertTrue(byQuality.any { it.id == "tv:smb" } && byQuality.none { it.id == "tv:local" })

        // 全部相同 → 收藏优先，再按 id 码元序。
        val favLocal = local.copy(posterPath = "/a.jpg", isFavorite = true)
        val byFavorite = MediaLibraryBrowser.deduplicateShows(listOf(smb, favLocal), emptyMap())
        assertEquals(listOf("tv:local"), byFavorite.map { it.id })
        val byId = MediaLibraryBrowser.deduplicateShows(listOf(smb, local.copy(posterPath = "/a.jpg")), emptyMap())
        assertEquals(listOf("tv:local"), byId.map { it.id })
    }

    @Test
    fun `browse filters searches sorts and limits like flutter`() {
        val items = listOf(
            media("1", "banana", tmdbId = 1, year = "2001", rating = "7.5", dateAdded = "2026-07-12T21:25:06.179106"),
            media("2", "Apple", tmdbId = 2, year = "1999", rating = "8.381", dateAdded = "2026-07-13T08:00:00.000"),
            media("3", "cherry", tmdbId = 3, year = "", rating = null, dateAdded = ""),
            media("4", "教父", tmdbId = 4, year = "1972", rating = "8.7", dateAdded = "2026-07-12T21:25:06.533007"),
            media("5", "Zeta", type = MediaType.TV, path = "/tv/zeta", tmdbId = 5, year = "2010", rating = "abc", dateAdded = "2026-07-14T00:00:00Z"),
            media("6", "未匹配", path = "/x/raw.mkv", year = "2020"),
        )

        // 标题：小写后按 UTF-16 码元序（ASCII 在中文之前）。
        assertEquals(listOf("Apple", "banana", "cherry", "Zeta", "教父", "未匹配"), MediaLibraryBrowser.browse(items).map { it.title })
        // 货架筛选优先于 type。
        assertEquals(
            listOf("Apple", "banana", "cherry", "教父"),
            MediaLibraryBrowser.browse(items, type = MediaType.TV, shelf = LibraryShelf.MOVIE).map { it.title }
        )
        assertEquals(listOf("Zeta"), MediaLibraryBrowser.browse(items, type = MediaType.TV).map { it.title })
        // 最近添加倒序；解析不了的日期当作 0 排最后，并列按标题。
        assertEquals(
            listOf("Zeta", "Apple", "教父", "banana", "cherry", "未匹配"),
            MediaLibraryBrowser.browse(items, sort = MediaSort.RECENTLY_ADDED).map { it.title }
        )
        // 年份倒序，空年份当 0。
        assertEquals(
            listOf("未匹配", "Zeta", "banana", "Apple", "教父", "cherry"),
            MediaLibraryBrowser.browse(items, sort = MediaSort.YEAR).map { it.title }
        )
        // 评分倒序，缺失 / 非数字当 -1。
        assertEquals(
            listOf("教父", "Apple", "banana", "cherry", "Zeta", "未匹配"),
            MediaLibraryBrowser.browse(items, sort = MediaSort.RATING).map { it.title }
        )
        assertEquals(
            listOf("Zeta", "Apple"),
            MediaLibraryBrowser.browse(items, sort = MediaSort.RECENTLY_ADDED, limit = 2).map { it.title }
        )
        // 搜索：大小写不敏感，多个词（含全角空格分隔）需全部命中，路径与年份也参与。
        assertEquals(listOf("Apple"), MediaLibraryBrowser.browse(items, searchTerm = "  APPLE 1999 ").map { it.title })
        assertEquals(listOf("教父"), MediaLibraryBrowser.browse(items, searchTerm = "教父\u30001972").map { it.title })
        assertEquals(listOf("未匹配"), MediaLibraryBrowser.browse(items, searchTerm = "raw.mkv").map { it.title })
        assertTrue(MediaLibraryBrowser.browse(items, searchTerm = "apple 2001").isEmpty())

        val counts = MediaLibraryBrowser.countByShelf(items)
        assertEquals(4, counts[LibraryShelf.MOVIE])
        assertEquals(1, counts[LibraryShelf.TV])
        assertEquals(1, counts[LibraryShelf.OTHER])
        assertEquals(0, counts[LibraryShelf.ANIME])
        assertEquals(5, MediaLibraryBrowser.countByType(items)[MediaType.MOVIE])

        // 收藏取自原始行，最近入库在前。
        val favs = MediaLibraryBrowser.favorites(items.map { if (it.id in setOf("1", "2", "6")) it.copy(isFavorite = true) else it })
        assertEquals(listOf("Apple", "banana", "未匹配"), favs.map { it.title })
    }

    @Test
    fun `rating format and dart date parsing`() {
        assertEquals("8.4", MediaLibraryBrowser.formatRating("8.381"))
        assertEquals("7.0", MediaLibraryBrowser.formatRating(" 7 "))
        assertEquals("0.0", MediaLibraryBrowser.formatRating("0"))
        assertEquals("N/A", MediaLibraryBrowser.formatRating("N/A"))
        assertNull(MediaLibraryBrowser.formatRating("  "))
        assertNull(MediaLibraryBrowser.formatRating(null))

        val shanghai = ZoneId.of("Asia/Shanghai")
        // 无时区：按本地时区解释，微秒截到毫秒。
        assertEquals(1_783_862_706_179L, MediaLibraryBrowser.parseDateMillis("2026-07-12T21:25:06.179106", shanghai))
        assertEquals(1_783_862_706_179L, MediaLibraryBrowser.parseDateMillis("2026-07-12 21:25:06.179", shanghai))
        // 带 Z / 偏移量。
        assertEquals(1_783_862_706_000L, MediaLibraryBrowser.parseDateMillis("2026-07-12T13:25:06Z", shanghai))
        assertEquals(1_783_862_706_000L, MediaLibraryBrowser.parseDateMillis("2026-07-12T21:25:06+08:00", shanghai))
        assertEquals(1_783_814_400_000L, MediaLibraryBrowser.parseDateMillis("2026-07-12", ZoneId.of("UTC")))
        assertEquals(0L, MediaLibraryBrowser.parseDateMillis("", shanghai))
        assertEquals(0L, MediaLibraryBrowser.parseDateMillis("昨天", shanghai))
    }

    @Test
    fun `snapshot shelves and resume shelf take top twelve before filtering`() = runTest {
        val dir = createTempDirectory("filmly-snapshot-test").toFile()
        try {
            val db = AppDatabase(JdbcSqlDriver(File(dir, "main.db").absolutePath))
            val mediaRepo = MediaRepository(db)
            val episodeRepo = EpisodeRepository(db)
            val progressRepo = PlaybackProgressRepository(db)

            val movies = (1..10).map { i ->
                media("m$i", "电影$i", path = "/m/$i.mkv", tmdbId = i, dateAdded = "2026-07-%02dT10:00:00.000".format(i), isFavorite = i == 3)
            }
            val showA = media("tv:a", "剧", type = MediaType.TV, path = "/tv/a", tmdbId = 500, dateAdded = "2026-07-01T10:00:00.000")
            val showB = media("tv:b", "剧", type = MediaType.TV, path = "smb://tv/b", tmdbId = 500, dateAdded = "2026-07-02T10:00:00.000")
            mediaRepo.upsertAll(movies + showA + showB)
            episodeRepo.upsertAll(
                listOf(
                    Episode("a1", "tv:a", 1, 1, "", "/tv/a/1.mkv"),
                    Episode("b1", "tv:b", 1, 1, "", "smb://tv/b/1.mkv"),
                    Episode("b1dup", "tv:b", 1, 1, "", "smb://tv/b/1.1080p.mkv"),
                    Episode("b2", "tv:b", 1, 2, "", "smb://tv/b/2.mkv"),
                )
            )

            val raw = mediaRepo.fetchAllRaw()
            assertEquals((movies + showA + showB).map { it.id }, raw.map { it.id })
            val episodeCounts = LibraryEpisodeStats(db).distinctEpisodeCounts()
            assertEquals(mapOf("tv:a" to 1, "tv:b" to 2), episodeCounts)

            val snapshot = LibrarySnapshot.build(raw, episodeCounts)
            assertTrue(snapshot.isLoaded)
            assertFalse(LibrarySnapshot.EMPTY.isLoaded)
            assertEquals(12, snapshot.rawMedia.size)
            assertEquals(11, snapshot.totalCount)
            assertEquals(10, snapshot.count(LibraryShelf.MOVIE))
            assertEquals(1, snapshot.count(LibraryShelf.TV))
            assertEquals(listOf("tv:b"), snapshot.featuredTv.map { it.id })
            assertEquals(2, snapshot.episodeCount("tv:b"))
            // 首页电影货架：入库时间倒序取前 8。
            assertEquals((10 downTo 3).map { "m$it" }, snapshot.featuredMovies.map { it.id })
            assertEquals(12.coerceAtMost(11), snapshot.recentlyAdded.size)
            assertEquals("m10", snapshot.recentlyAdded.first().id)
            assertEquals(listOf("m3"), snapshot.favorites.map { it.id })
            assertEquals(listOf("电影1", "电影10", "电影2"), snapshot.browse(shelf = LibraryShelf.MOVIE, limit = 3).map { it.title })
            assertEquals("tv:a", snapshot.mediaById("tv:a")?.id)

            // 最近播放：14 条可续播记录里，最新的 5 条指向库里不存在的条目（按分集路径记的进度）。
            // Flutter 是「先取前 12 条再过滤」，所以只剩 7 条，而不是往后补满 12 条。
            for (i in 1..14) {
                val mediaId = if (i > 9) "/tv/a/episode$i.mkv" else "m$i"
                progressRepo.upsert(PlaybackProgress(mediaId, 60_000 * i, 3_600_000, updatedAtEpochMs = 1_000_000L * i))
            }
            // 不足 30 秒 / 已看完的不出现。
            progressRepo.upsert(PlaybackProgress("m10", 10_000, 3_600_000, updatedAtEpochMs = 99_000_000L))
            progressRepo.upsert(PlaybackProgress("tv:a", 3_600_000, 3_600_000, updatedAtEpochMs = 98_000_000L, completed = true))

            val shelf = progressRepo.fetchResumeShelf(mediaRepo, limit = 12)
            assertEquals((9 downTo 3).map { "m$it" }, shelf.map { it.media.id })
            assertEquals("09:00 / 1:00:00", shelf.first().progress.progressLabel)
            val viaLookup = progressRepo.fetchResumeShelf(mediaRepo, limit = 12, lookup = snapshot::mediaById)
            assertEquals(shelf.map { it.media.id }, viaLookup.map { it.media.id })
            // 旧的取法（跳过找不到的再凑满）仍可用于别处，但口径不同。
            assertEquals(9, progressRepo.listContinueWatching(mediaRepo, limit = 12).size)

            // 进度按 Flutter 的键与 JSON 形状落在 config 表里。
            val stored = db.driver.query(
                "SELECT value FROM config WHERE key = ?",
                listOf(SqlValue.of("playback_progress:m3"))
            ).first().string("value")!!
            assertTrue(stored.contains("\"positionMs\":180000") && stored.contains("\"updatedAt\":\"") && stored.contains("\"completed\":false"))
            assertEquals(180_000, progressRepo.get("m3")?.positionMs)

            db.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    // ── 表结构兼容 ──

    @Test
    fun `media rows round trip through flutter details json`() = runTest {
        val dir = createTempDirectory("filmly-details-test").toFile()
        try {
            val db = AppDatabase(JdbcSqlDriver(File(dir, "main.db").absolutePath))
            val repo = MediaRepository(db)
            db.ensureInitialized()
            assertEquals(
                setOf("id", "title", "year", "type", "path", "full_path", "poster_path", "rating", "details", "file_hash", "date_added", "last_updated", "is_favorite"),
                db.driver.query("PRAGMA table_info(media);").map { it.string("name")!! }.toSet()
            )
            assertEquals(3, db.driver.query("PRAGMA user_version;").first().columns.values.first().asIntOrNull)

            // 旧库原样的 details（蛇形键 + 未建模的 source）写回时保持字节级不变。
            val legacyDetails = """{"tmdbId":66732,"overview":"霍金斯小镇","backdrop_path":"/bd.jpg","release_date":"2016-07-15","genres":["悬疑","Sci-Fi & Fantasy"],"source":{"kind":"smb","host":"nas"}}"""
            val stored = Media.fromStored(
                id = "tv:怪奇物语", title = "怪奇物语", year = "2016", type = "tv", path = "/nas/st",
                details = legacyDetails, dateAdded = "2026-07-12T21:25:06.179106", lastUpdated = "2026-07-12T21:25:06.179106"
            )
            assertEquals(66732, stored.tmdbId)
            assertEquals("/bd.jpg", stored.backdropPath)
            assertEquals(listOf("悬疑", "Sci-Fi & Fantasy"), stored.genres)
            repo.upsert(stored)
            fun rawDetails(id: String) = kotlinx.coroutines.runBlocking {
                db.driver.query("SELECT details FROM media WHERE id = ?", listOf(SqlValue.of(id))).first().string("details")
            }
            assertEquals(legacyDetails, rawDetails("tv:怪奇物语"))

            // 改了模型字段：叠加进原 JSON，保留 source 与原有键名风格。
            repo.upsert(stored.copy(overview = "新的简介", genres = listOf("悬疑")))
            val merged = repo.findById("tv:怪奇物语")!!
            assertEquals("新的简介", merged.overview)
            assertEquals(listOf("悬疑"), merged.genres)
            assertEquals("/bd.jpg", merged.backdropPath)
            assertTrue(merged.detailsJson!!.contains("\"source\":{\"kind\":\"smb\""))
            assertTrue(merged.detailsJson!!.contains("\"backdrop_path\":\"/bd.jpg\""))

            // 没有 details 的条目：由模型字段生成 Flutter 口径的 JSON。
            repo.upsert(media("m1", "沙丘2", genres = listOf("科幻"), tmdbId = 693134).copy(overview = "厄拉科斯"))
            val built = repo.findById("m1")!!
            assertEquals(693134, built.tmdbId)
            assertEquals(listOf("科幻"), built.genres)
            assertEquals("厄拉科斯", built.overview)
            assertEquals(built.id, repo.findByTmdbId(693134)?.id)
            assertNull(repo.findByTmdbId(69313))

            // 全文索引 + LIKE 兜底。
            assertEquals(listOf("m1"), repo.searchFts("厄拉科斯").map { it.id })
            assertEquals(listOf("tv:怪奇物语"), repo.searchFts("怪奇").map { it.id })

            repo.deleteById("tv:怪奇物语")
            assertNull(repo.findById("tv:怪奇物语"))
            assertTrue(repo.searchFts("怪奇").isEmpty())
            db.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `early native android schema is folded into flutter schema`() = runTest {
        val dir = createTempDirectory("filmly-early-native-test").toFile()
        try {
            val path = File(dir, "open_filmly.db").absolutePath
            val old = JdbcSqlDriver(path)
            old.open()
            old.execute(
                """
                CREATE TABLE media (
                    id TEXT PRIMARY KEY, title TEXT NOT NULL, year TEXT NOT NULL DEFAULT '', type TEXT NOT NULL DEFAULT 'unknown',
                    path TEXT NOT NULL UNIQUE, full_path TEXT, poster_path TEXT, rating TEXT, details_json TEXT, overview TEXT,
                    backdrop_path TEXT, release_date TEXT, genres TEXT NOT NULL DEFAULT '[]', tmdb_id INTEGER, file_hash TEXT,
                    date_added TEXT NOT NULL, last_updated TEXT NOT NULL, is_favorite INTEGER NOT NULL DEFAULT 0
                );
                """.trimIndent()
            )
            old.execute("CREATE TABLE app_config (key TEXT PRIMARY KEY, value TEXT NOT NULL);")
            old.execute(
                "CREATE TABLE playback_progress (media_id TEXT PRIMARY KEY, position_ms INTEGER NOT NULL, duration_ms INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL, completed INTEGER NOT NULL DEFAULT 0);"
            )
            old.execute("CREATE TABLE media_search_index (media_id TEXT PRIMARY KEY, searchable TEXT NOT NULL);")
            old.execute("CREATE VIRTUAL TABLE media_fts USING fts5(media_id UNINDEXED, title, overview, genres);")
            old.execute(
                "INSERT INTO media (id, title, year, type, path, overview, genres, tmdb_id, date_added, last_updated, is_favorite) " +
                    "VALUES ('x1', '星际穿越', '2014', 'movie', '/m/i.mkv', '虫洞', '[\"科幻\",\"冒险\"]', 157336, '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z', 1)"
            )
            old.execute("INSERT INTO app_config (key, value) VALUES ('app_config_json', '{\"themeMode\":\"light\"}')")
            old.execute("INSERT INTO app_config (key, value) VALUES ('filmly.pref.player', 'libvlc')")
            old.execute("INSERT INTO playback_progress VALUES ('x1', 120000, 7200000, 1767225600000, 0)")
            old.close()

            val db = AppDatabase(JdbcSqlDriver(path))
            val repo = MediaRepository(db)
            val migrated = repo.findById("x1")!!
            assertEquals(157336, migrated.tmdbId)
            assertEquals("虫洞", migrated.overview)
            assertEquals(listOf("科幻", "冒险"), migrated.genres)
            assertTrue(migrated.isFavorite)
            assertEquals(LibraryShelf.MOVIE, LibraryShelfClassifier.classify(migrated))

            val tables = db.tableNames()
            assertTrue("config" in tables && "app_config" !in tables && "playback_progress" !in tables && "media_search_index" !in tables)
            val configRepo = ConfigRepository(db, InMemorySecretStore())
            assertEquals("light", configRepo.loadConfig().themeMode)
            assertEquals("libvlc", configRepo.getPreferredPlayer())
            val progress = PlaybackProgressRepository(db).get("x1")!!
            assertEquals(120_000, progress.positionMs)
            assertEquals(1_767_225_600_000L, progress.updatedAtEpochMs)
            assertEquals(listOf("x1"), repo.searchFts("星际穿越").map { it.id })
            db.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    // ── 旧库迁移 ──

    private suspend fun createLegacyFlutterDatabase(file: File) {
        val legacy = JdbcSqlDriver(file.absolutePath)
        legacy.open()
        // 与 drift 生成的建表语句一致（episodes 外键不带 ON DELETE CASCADE）。
        legacy.execute(
            """CREATE TABLE "media" ("id" TEXT NOT NULL, "title" TEXT NOT NULL, "year" TEXT NOT NULL DEFAULT '', "type" TEXT NOT NULL, "path" TEXT NOT NULL, "full_path" TEXT NULL, "poster_path" TEXT NULL, "rating" TEXT NULL, "details" TEXT NULL, "file_hash" TEXT NULL, "date_added" TEXT NOT NULL, "last_updated" TEXT NOT NULL, "is_favorite" INTEGER NOT NULL DEFAULT 0 CHECK ("is_favorite" IN (0, 1)), PRIMARY KEY ("id"));"""
        )
        legacy.execute(
            """CREATE TABLE "episodes" ("id" TEXT NOT NULL, "show_id" TEXT NOT NULL REFERENCES media (id), "season_number" INTEGER NOT NULL, "episode_number" INTEGER NOT NULL, "title" TEXT NOT NULL DEFAULT '', "path" TEXT NOT NULL, "full_path" TEXT NULL, "date_added" TEXT NOT NULL, PRIMARY KEY ("id"));"""
        )
        legacy.execute("""CREATE TABLE "config" ("key" TEXT NOT NULL, "value" TEXT NOT NULL, PRIMARY KEY ("key"));""")
        legacy.execute("PRAGMA user_version = 3;")
        val insertMedia = "INSERT INTO media (id, title, year, type, path, full_path, poster_path, rating, details, file_hash, date_added, last_updated, is_favorite) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?)"
        legacy.execute(
            insertMedia,
            listOf(
                "tv:怪奇物语", "怪奇物语", "2016", "tv", "/Volumes/nas/StrangerThings", "/Volumes/nas/StrangerThings",
                "https://image.tmdb.org/t/p/w500/stranger.jpg", "8.6",
                """{"tmdbId":66732,"overview":"霍金斯小镇奇异事件","genres":["科幻","悬疑"]}""",
                "2026-07-12T21:25:06.179106", "2026-07-19T15:17:59.098612",
            ).map { SqlValue.of(it) } + SqlValue.of(1)
        )
        legacy.execute(
            insertMedia,
            listOf(
                "/Volumes/nas/Shawshank.mkv", "肖申克的救赎", "1994", "movie", "/Volumes/nas/Shawshank.mkv", "/Volumes/nas/Shawshank.mkv",
                "https://image.tmdb.org/t/p/w500/shawshank.jpg", "8.7",
                """{"tmdbId":278,"overview":"监狱救赎经典"}""",
                "2026-07-12T21:25:06.531620", "2026-07-19T15:17:59.729767",
            ).map { SqlValue.of(it) } + SqlValue.of(0)
        )
        legacy.execute(
            "INSERT INTO episodes (id, show_id, season_number, episode_number, title, path, full_path, date_added) VALUES (?, ?, 1, 1, ?, ?, ?, ?)",
            listOf(
                "/Volumes/nas/StrangerThings/S01E01.mp4", "tv:怪奇物语", "消失的威尔",
                "/Volumes/nas/StrangerThings/S01E01.mp4", "/Volumes/nas/StrangerThings/S01E01.mp4", "2026-07-19T15:17:59.054175",
            ).map { SqlValue.of(it) }
        )
        legacy.execute(
            "INSERT INTO config (key, value) VALUES (?, ?)",
            listOf(
                SqlValue.of("app_config"),
                SqlValue.of(
                    """{"smbHost":"192.168.31.252","smbUsername":"xiaoyu","smbPassword":"legacy-smb-pass","tmdbApiKey":"tmdb-legacy-key","geminiApiKey":"AIza-legacy-key","resourceSources":[{"id":"legacy-smb","name":"我的 SMB","type":"smb","endpoint":"192.168.31.252","port":"445","username":"xiaoyu","password":"src-pass","path":"/","enabled":true}]}"""
                ),
            )
        )
        legacy.execute(
            "INSERT INTO config (key, value) VALUES (?, ?)",
            listOf(
                SqlValue.of("playback_progress:/Volumes/nas/Shawshank.mkv"),
                SqlValue.of("""{"positionMs":252410,"durationMs":2896416,"updatedAt":"2026-07-18T20:30:48.904577","completed":false}"""),
            )
        )
        legacy.close()
    }

    @Test
    fun `legacy flutter database migrates losslessly and idempotently`() = runTest {
        val dir = createTempDirectory("filmly-legacy-test").toFile()
        try {
            val legacyFile = File(dir, "app_flutter/open_filmly.sqlite")
            createLegacyFlutterDatabase(legacyFile)
            val originalBytes = legacyFile.readBytes()
            assertEquals(listOf(legacyFile), LegacyDatabaseMigrator.defaultCandidatePaths(dir))

            // 模拟用户已启动过一次新版 App 并创建了空的原生库。
            val db = AppDatabase(JdbcSqlDriver(File(dir, "filmly_db/open_filmly.db").absolutePath))
            val secrets = InMemorySecretStore()
            val configRepo = ConfigRepository(db, secrets)
            db.ensureInitialized()

            val migration = LegacyDatabaseMigrator.migrateIfNeeded(
                into = db,
                candidatePaths = listOf(File(dir, "missing.sqlite"), legacyFile),
                configRepository = configRepo,
                tempDirectory = File(dir, "tmp"),
            )
            assertTrue(migration.migrated)
            assertEquals(legacyFile.canonicalPath, migration.sourcePath)
            assertEquals(2, migration.mediaCount)
            assertEquals(1, migration.episodeCount)
            assertEquals(2, migration.configCount)
            assertFalse(migration.replacedDemoData)
            assertEquals("已自动恢复旧版媒体库：2 部影片、1 集剧集与播放记录", migration.bannerMessage)

            // 原始旧库文件保持字节级无损，临时副本已清理。
            assertArrayEquals(originalBytes, legacyFile.readBytes())
            assertTrue(File(dir, "tmp").listFiles().isNullOrEmpty())

            // 全文索引自动重建并可搜索。
            val mediaRepo = MediaRepository(db)
            assertEquals(listOf("/Volumes/nas/Shawshank.mkv"), mediaRepo.searchFts("肖申克").map { it.id })
            val show = mediaRepo.findById("tv:怪奇物语")!!
            assertTrue(show.isFavorite)
            assertEquals(66732, show.tmdbId)
            assertEquals(LibraryShelf.TV, LibraryShelfClassifier.classify(show))

            // 旧版 app_config（明文密钥、不含 themeMode / llm）完整恢复。
            val loaded = configRepo.loadConfig()
            assertEquals("192.168.31.252", loaded.smbHost)
            assertEquals("tmdb-legacy-key", loaded.tmdbApiKey)
            assertEquals("dark", loaded.themeMode)
            assertEquals("192.168.31.252", loaded.resourceSources.first().endpoint)
            assertEquals(ResourceSourceType.SMB, loaded.resourceSources.first().type)
            assertEquals("src-pass", loaded.resourceSources.first().password)
            assertEquals("AIza-legacy-key", loaded.effectiveLlmSettings.providers["gemini"]?.apiKey)

            // 首次保存：密钥移入 SecretStore、数据库里脱敏，但旧版顶层密码不丢。
            configRepo.saveConfig(loaded)
            val raw = configRepo.readRawStoredJson().orEmpty()
            assertFalse(raw.contains("tmdb-legacy-key") || raw.contains("legacy-smb-pass") || raw.contains("src-pass"))
            val reloaded = configRepo.loadConfig()
            assertEquals("tmdb-legacy-key", reloaded.tmdbApiKey)
            assertEquals("legacy-smb-pass", reloaded.smbPassword)
            assertEquals("src-pass", reloaded.resourceSources.first().password)

            // 旧版 playback_progress:*（无时区微秒时间戳）兼容解码。
            val progressRepo = PlaybackProgressRepository(db)
            val restored = progressRepo.getAll()["/Volumes/nas/Shawshank.mkv"]
            assertNotNull(restored)
            assertEquals(252_410, restored!!.positionMs)
            assertEquals(2_896_416, restored.durationMs)
            assertFalse(restored.completed)
            assertTrue(restored.updatedAtEpochMs > 1_750_000_000_000L)
            assertEquals(listOf("/Volumes/nas/Shawshank.mkv"), progressRepo.fetchResumeShelf(mediaRepo).map { it.id })

            // 旧库的分集外键没有级联删除：删剧时分集一并清掉，不报外键错误。
            mediaRepo.deleteById("tv:怪奇物语")
            assertTrue(EpisodeRepository(db).listByShowId("tv:怪奇物语").isEmpty())

            // 幂等：目标库已有数据时再次调用不会覆盖。
            val second = LegacyDatabaseMigrator.migrateIfNeeded(db, listOf(legacyFile), configRepo, File(dir, "tmp"))
            assertFalse(second.migrated)
            assertEquals(1, second.mediaCount)
            assertNull(second.bannerMessage)
            assertArrayEquals(originalBytes, legacyFile.readBytes())
            db.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `legacy migration replaces demo only database but protects real user data`() = runTest {
        val dir = createTempDirectory("filmly-demo-replace-test").toFile()
        try {
            val legacyFile = File(dir, "open_filmly.sqlite")
            createLegacyFlutterDatabase(legacyFile)

            // 1. 目标库仅有演示数据（demo-* 与早期开发版的展示条目）与演示配置：自动替换为真实旧库。
            val demoDb = AppDatabase(JdbcSqlDriver(File(dir, "target_demo.db").absolutePath))
            val demoMedia = MediaRepository(demoDb)
            demoMedia.upsertAll(
                listOf(
                    media("demo-dune2", "沙丘2", path = "/NAS/Dune2.mkv"),
                    media("tv-severance", "人生切割术", type = MediaType.TV, path = "/NAS/TV/Severance"),
                )
            )
            EpisodeRepository(demoDb).upsert(Episode("ep-sev-1", "tv-severance", 1, 1, "S01E01", "/NAS/S01E01.mkv"))
            PlaybackProgressRepository(demoDb).upsert(PlaybackProgress("demo-dune2", 120_000, 3_600_000))
            val demoConfigRepo = ConfigRepository(demoDb, InMemorySecretStore())
            demoConfigRepo.saveConfig(
                AppConfig(
                    smbHost = "nas.home.local",
                    selectedFolders = listOf("/Users/xiaoyu/Movies"),
                    resourceSources = listOf(
                        ResourceSource(name = "家庭 NAS", type = ResourceSourceType.SMB, endpoint = "nas.home.local"),
                        ResourceSource(id = "demo-smb", name = "客厅 NAS", type = ResourceSourceType.SMB, endpoint = "192.168.31.252"),
                    )
                )
            )
            val replaced = LegacyDatabaseMigrator.migrateIfNeeded(demoDb, listOf(legacyFile), demoConfigRepo, File(dir, "tmp"))
            assertTrue(replaced.migrated)
            assertTrue(replaced.replacedDemoData)
            assertEquals(2, replaced.mediaCount)
            assertEquals("肖申克的救赎", demoMedia.findById("/Volumes/nas/Shawshank.mkv")?.title)
            assertNull(demoMedia.findById("demo-dune2"))
            assertNull(demoMedia.findById("tv-severance"))
            demoDb.driver.close()

            // 2. 目标库包含用户真实配置（TMDB Key 已移入 SecretStore、数据库里是空串）：即使没有影片也不得覆盖。
            val protectedDb = AppDatabase(JdbcSqlDriver(File(dir, "target_protected.db").absolutePath))
            val protectedConfigRepo = ConfigRepository(protectedDb, InMemorySecretStore())
            protectedConfigRepo.saveConfig(AppConfig(tmdbApiKey = "user-entered-tmdb-key"))
            val blocked = LegacyDatabaseMigrator.migrateIfNeeded(protectedDb, listOf(legacyFile), protectedConfigRepo, File(dir, "tmp"))
            assertFalse(blocked.migrated)
            assertFalse(blocked.replacedDemoData)
            assertEquals("user-entered-tmdb-key", protectedConfigRepo.loadConfig().tmdbApiKey)
            assertEquals(0, MediaRepository(protectedDb).count())
            protectedDb.driver.close()

            // 3. 目标库有真实影片：不迁移。
            val realDb = AppDatabase(JdbcSqlDriver(File(dir, "target_real.db").absolutePath))
            MediaRepository(realDb).upsert(media("real-1", "盗梦空间", path = "/nas/inception.mkv"))
            assertFalse(LegacyDatabaseMigrator.migrateIfNeeded(realDb, listOf(legacyFile), tempDirectory = File(dir, "tmp")).migrated)
            realDb.driver.close()

            // 4. 候选文件不是数据库：回滚并保持目标库可用。
            val garbage = File(dir, "garbage.sqlite").apply { writeText("this is not a sqlite database, just some text ".repeat(40)) }
            val emptyDb = AppDatabase(JdbcSqlDriver(File(dir, "target_empty.db").absolutePath))
            val failed = LegacyDatabaseMigrator.migrateIfNeeded(emptyDb, listOf(garbage), tempDirectory = File(dir, "tmp"))
            assertFalse(failed.migrated)
            MediaRepository(emptyDb).upsert(media("after-1", "仍可写入", path = "/nas/after.mkv"))
            assertEquals(1, MediaRepository(emptyDb).count())
            emptyDb.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    // ── 真实库副本的只读对照 ──

    /**
     * 用真实媒体库（旧 Flutter 格式 `open_filmly.sqlite`）的**副本**核对迁移行数与 Flutter 界面上的数字。
     * 只在设置了环境变量 `FILMLY_REAL_LEGACY_DB`（或 Swift 侧同用途的 `FILMLY_AUTOSCAN_REAL_DB`）时运行；
     * 源文件先复制到临时目录再打开，全程不写源文件。
     */
    @Test
    fun `real library copy matches flutter counts`() = runTest {
        val source = (System.getenv("FILMLY_REAL_LEGACY_DB") ?: System.getenv("FILMLY_AUTOSCAN_REAL_DB")).orEmpty()
        assumeTrue("未设置 FILMLY_REAL_LEGACY_DB，跳过真实数据对照", source.isNotEmpty() && File(source).isFile)
        val dir = createTempDirectory("filmly-real-parity").toFile()
        try {
            val legacyCopy = File(dir, "app_flutter/open_filmly.sqlite")
            File(source).copyTo(legacyCopy)
            for (suffix in listOf("-wal", "-shm")) {
                File(source + suffix).takeIf { it.isFile }?.copyTo(File(legacyCopy.path + suffix))
            }
            val copyBytes = legacyCopy.readBytes()

            val db = AppDatabase(JdbcSqlDriver(File(dir, "filmly_db/open_filmly.db").absolutePath))
            val configRepo = ConfigRepository(db, InMemorySecretStore())
            val migration = LegacyDatabaseMigrator.migrateIfNeeded(db, listOf(legacyCopy), configRepo, File(dir, "tmp"))
            assertTrue(migration.migrated)
            assertEquals(2280, migration.mediaCount)
            assertEquals(843, migration.episodeCount)
            assertEquals(61, migration.configCount)
            assertArrayEquals(copyBytes, legacyCopy.readBytes())

            val mediaRepo = MediaRepository(db)
            val raw = mediaRepo.fetchAllRaw()
            val snapshot = LibrarySnapshot.build(raw, LibraryEpisodeStats(db).distinctEpisodeCounts())
            println(
                "[real-library] total=${snapshot.totalCount} shelves=${snapshot.countsByShelf} types=${snapshot.countsByType} " +
                    "featuredMovies=${snapshot.featuredMovies.map { it.title }} featuredTv=${snapshot.featuredTv.map { it.title }}"
            )
            // Flutter 首页：「已整理 2278 部影音」、电影 264、电视剧 10、动漫 28、纪录片 2。
            assertEquals(2280, snapshot.rawMedia.size)
            assertEquals(2278, snapshot.totalCount)
            assertEquals(264, snapshot.count(LibraryShelf.MOVIE))
            assertEquals(10, snapshot.count(LibraryShelf.TV))
            assertEquals(28, snapshot.count(LibraryShelf.ANIME))
            assertEquals(2, snapshot.count(LibraryShelf.DOCUMENTARY))
            assertEquals(2278, snapshot.countsByShelf.values.sum())
            assertEquals(2278, snapshot.countsByType.values.sum())

            // 首页电影货架第一屏、电影海报墙（标题 A-Z）前几项。
            assertEquals(8, snapshot.featuredMovies.size)
            assertEquals(listOf("教父3", "Realengo 18", "勇闯16街区"), snapshot.featuredMovies.take(3).map { it.title })
            assertEquals(
                listOf("03年夏天", "08/15", "15年", "2001太空漫游", "24：逆转时空", "27套礼服", "29", "31分钟：热火朝天过圣诞", "35杯朗姆酒").map { it.take(5) },
                snapshot.browse(shelf = LibraryShelf.MOVIE).take(9).map { it.title.take(5) }
            )
            assertEquals(264, snapshot.browse(shelf = LibraryShelf.MOVIE).size)
            assertEquals(10, snapshot.browse(shelf = LibraryShelf.TV, sort = MediaSort.RATING).size)

            // 最近播放：先取前 12 条进度再过滤掉库里没有的条目。
            val resume = PlaybackProgressRepository(db).fetchResumeShelf(mediaRepo, limit = 12, lookup = snapshot::mediaById)
            println("[real-library] resume=${resume.map { it.media.title + " " + it.progress.progressLabel }}")
            assertEquals(6, resume.size)
            assertEquals(listOf("教父3", "数码宝贝02：最初的召唤"), resume.take(2).map { it.media.title })
            assertEquals("1:33:14 / 2:50:15", resume.first().progress.progressLabel)
            assertEquals("22:59", resume[1].progress.progressLabel)

            // 配置完整恢复（只核对非敏感字段与密钥是否非空）。
            val config = configRepo.loadConfig()
            assertTrue(config.tmdbApiKey.isNotEmpty())
            assertEquals(1, config.resourceSources.size)
            db.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }
}
