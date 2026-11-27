package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.InMemorySecretStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.media.MediaDetailLibrary
import com.openfilmly.core.media.MediaDetailMetadataSync
import com.openfilmly.core.media.MediaDetailSeason
import com.openfilmly.core.media.TmdbCacheTimestamp
import com.openfilmly.core.media.TmdbCastMember
import com.openfilmly.core.media.TmdbCreditsCacheService
import com.openfilmly.core.media.TmdbCreditsErrorKind
import com.openfilmly.core.media.TmdbCreditsFetchException
import com.openfilmly.core.media.TmdbDetailParsing
import com.openfilmly.core.media.TmdbEpisodeDetails
import com.openfilmly.core.media.TmdbMetadataService
import com.openfilmly.core.media.TmdbSeasonCacheService
import com.openfilmly.core.media.fetchCreditsForDetail
import com.openfilmly.core.media.fetchEpisodeDetailsIfAvailable
import com.openfilmly.core.media.fetchManualMatchPayload
import com.openfilmly.core.media.fetchSeasonEpisodes
import com.openfilmly.core.media.searchAll
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.network.HttpRequest
import com.openfilmly.core.network.HttpResponse
import com.openfilmly.core.network.HttpTransport
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.SocketTimeoutException
import java.time.ZoneOffset

/**
 * 作品详情页 Core 逻辑单测：
 * 涵盖分集去重与进度合并、相关推荐、片源路径反推、图片候选与镜像改写、
 * TMDB 详情 / 搜索 / 演员 / 整季解析、持久化缓存与手动修正匹配落库。
 */
class MediaDetailCoreTests {

    private fun sampleMedia(
        id: String,
        title: String,
        type: MediaType = MediaType.MOVIE,
        tmdbId: Int? = null,
        genres: List<String> = emptyList(),
        rating: String? = null,
        posterPath: String? = null,
        backdropPath: String? = null,
        detailsJson: String? = null,
        path: String = "/Movies/$id.mkv",
        fullPath: String? = null,
        isFavorite: Boolean = false,
    ) = Media(
        id = id,
        title = title,
        type = type,
        path = path,
        fullPath = fullPath,
        posterPath = posterPath,
        backdropPath = backdropPath,
        rating = rating,
        detailsJson = detailsJson,
        genres = genres,
        tmdbId = tmdbId,
        isFavorite = isFavorite,
    )

    // ───────────────────────── 分集去重与播放进度合并 ─────────────────────────

    @Test
    fun `deduplicatedEpisodes prefers real playable files over placeholders and AppleDouble`() {
        val rows = listOf(
            Episode("ep-junk", "s1", 1, 1, "junk", "/tv/Show/S01/._Show.S01E01.mkv"),
            Episode("ep-synth", "s1", 1, 1, "placeholder", "tv:s1:1:1"),
            Episode("ep-real", "s1", 1, 1, "第一集", "smb://nas/tv/Show/S01/Show.S01E01.mkv", fullPath = "//nas/tv/Show/S01/Show.S01E01.mkv"),
            Episode("ep-s2", "s1", 2, 1, "S2E1", "/tv/Show/S02/Show.S02E01.mp4"),
            Episode("ep-s1e2", "s1", 1, 2, "第二集", "/tv/Show/S01/Show.S01E02.mkv"),
        )

        val seasons = MediaDetailLibrary.groupedSeasons(rows)
        assertEquals(listOf(1, 2), seasons.map { it.number })
        assertEquals(listOf("ep-real", "ep-s1e2"), seasons[0].episodes.map { it.id })
        assertEquals(listOf("ep-s2"), seasons[1].episodes.map { it.id })
    }

    @Test
    fun `episodeFractions and tvPlaybackTarget merge progress accurately`() {
        val ep1 = Episode("ep1", "show", 1, 1, "E1", "/tv/s1e1.mkv")
        val ep2 = Episode("ep2", "show", 1, 2, "E2", "/tv/s1e2.mkv")
        val ep3 = Episode("ep3", "show", 1, 3, "E3", "/tv/s1e3.mkv")
        val episodes = listOf(ep1, ep2, ep3)

        // 从未播放：返回第一集且从头开始。
        val freshTarget = MediaDetailLibrary.tvPlaybackTarget(episodes, emptyMap())
        assertEquals("ep1", freshTarget?.episode?.id)
        assertNull(freshTarget?.resumeAtMs)
        assertNull(MediaDetailLibrary.tvPlaybackTarget(emptyList(), emptyMap()))

        // 多集有进度：选 updatedAt 最新的 ep2，带有效续播断点。
        val progressMap = mapOf(
            "ep1" to PlaybackProgress("ep1", positionMs = 2_400_000, durationMs = 2_400_000, updatedAtEpochMs = 1_000L, completed = true),
            "ep2" to PlaybackProgress("ep2", positionMs = 600_000, durationMs = 2_400_000, updatedAtEpochMs = 5_000L, completed = false),
            "ep3" to PlaybackProgress("ep3", positionMs = 0, durationMs = 2_400_000, updatedAtEpochMs = 500L, completed = false),
        )
        val fractions = MediaDetailLibrary.episodeFractions(episodes, progressMap)
        assertEquals(1.0, fractions["ep1"]!!, 1e-6)
        assertEquals(0.25, fractions["ep2"]!!, 1e-6)
        assertFalse(fractions.containsKey("ep3"))

        val resumeTarget = MediaDetailLibrary.tvPlaybackTarget(episodes, progressMap)
        assertEquals("ep2", resumeTarget?.episode?.id)
        assertEquals(600_000, resumeTarget?.resumeAtMs)

        // 最近一集已播完或不足 30 秒时，resumeAtMs 为 null。
        val completedMap = mapOf(
            "ep1" to PlaybackProgress("ep1", positionMs = 2_400_000, durationMs = 2_400_000, updatedAtEpochMs = 10_000L, completed = true),
        )
        val doneTarget = MediaDetailLibrary.tvPlaybackTarget(episodes, completedMap)
        assertEquals("ep1", doneTarget?.episode?.id)
        assertNull(doneTarget?.resumeAtMs)
    }

    // ───────────────────────── 相关推荐取数 ─────────────────────────

    @Test
    fun `relatedMedia ranks by genre overlap, poster presence and rating while deduplicating`() {
        val current = sampleMedia(
            id = "cur",
            title = "教父3",
            tmdbId = 242,
            genres = listOf("Crime", "Drama"),
            rating = "7.4",
            posterPath = "/cur.jpg",
        )
        val candidates = listOf(
            // 同 id 与同 tmdbId 都应被过滤掉。
            current,
            sampleMedia("dup-tmdb", "教父3 蓝光", tmdbId = 242, genres = listOf("Crime", "Drama"), rating = "9.0", posterPath = "/dup.jpg"),
            // 无题材重合且无元数据：有 currentGenres 时被跳过。
            sampleMedia("no-meta", "路人片", genres = emptyList(), rating = "9.9"),
            // 有海报 + 1 个题材重合 + 高分。
            sampleMedia("one-match", "低俗小说", tmdbId = 680, genres = listOf("Crime"), rating = "8.9", posterPath = "/pf.jpg"),
            // 2 个题材重合但无海报。
            sampleMedia("two-no-poster", "爱尔兰人", tmdbId = 398978, genres = listOf("Crime", "Drama"), rating = "7.8", posterPath = null),
            // 2 个题材重合 + 有海报。
            sampleMedia("two-match", "好家伙", tmdbId = 769, genres = listOf("crime", "drama"), rating = "8.7", posterPath = "/gf.jpg"),
            // 无重合但有元数据：当存在 overlap > 0 候选时应被截断过滤。
            sampleMedia("zero-overlap", "星际穿越", tmdbId = 157336, genres = listOf("Sci-Fi"), rating = "9.4", posterPath = "/is.jpg"),
        )

        val related = MediaDetailLibrary.relatedMedia(current, candidates)
        assertEquals(listOf("two-match", "two-no-poster", "one-match"), related.map { it.id })

        // 超过 10 条时最多返回 10 条。
        val many = (1..15).map { idx ->
            sampleMedia("m$idx", "Movie $idx", tmdbId = 1000 + idx, genres = listOf("Drama"), rating = "8.0", posterPath = "/$idx.jpg")
        }
        assertEquals(10, MediaDetailLibrary.relatedMedia(current, many).size)
    }

    // ───────────────────────── 片源路径与图片候选 ─────────────────────────

    @Test
    fun `displaySourcePath recovers show root across single and multi-pack TV paths`() {
        val movie = sampleMedia("m1", "Dune", path = "/nas/Movies/Dune.mkv", fullPath = "//nas/Movies//Dune.mkv")
        assertEquals("//nas/Movies/Dune.mkv", MediaDetailLibrary.displaySourcePath(movie, emptyList()))

        val tvSinglePack = sampleMedia("tv1", "异星灾变", type = MediaType.TV, path = "//wd/电视剧")
        val seasonsSingle = listOf(
            MediaDetailSeason(
                1,
                listOf(
                    Episode("e1", "tv1", 1, 1, path = "//wd/电视剧/异星灾变.第1季/S01E01/ep1.mkv"),
                    Episode("e2", "tv1", 1, 2, path = "//wd/电视剧/异星灾变.第1季/S01/ep2.mkv"),
                )
            )
        )
        assertEquals("//wd/电视剧/异星灾变.第1季", MediaDetailLibrary.displaySourcePath(tvSinglePack, seasonsSingle))

        val tvMultiPack = sampleMedia("tv2", "良医", type = MediaType.TV, path = "//wd/电视剧")
        val seasonsMulti = listOf(
            MediaDetailSeason(1, listOf(Episode("e1", "tv2", 1, 1, path = "//wd/电视剧/良医/第1季/S01E01.mkv"))),
            MediaDetailSeason(2, listOf(Episode("e2", "tv2", 2, 1, path = "//wd/电视剧/良医/第2季/S02E01.mkv"))),
        )
        assertEquals("//wd/电视剧/良医", MediaDetailLibrary.displaySourcePath(tvMultiPack, seasonsMulti))
    }

    @Test
    fun `image URL helpers respect custom mirror and fallback chains`() {
        val mirror = "https://img-mirror.example/t/p/"
        assertEquals(
            "https://img-mirror.example/t/p/w500/abc.jpg",
            MediaDetailLibrary.networkImageUrl("/abc.jpg", size = "w500", imageBaseUrl = mirror)
        )
        assertEquals(
            "https://img-mirror.example/t/p/w780/old.jpg",
            MediaDetailLibrary.networkImageUrl("https://image.tmdb.org/t/p/w780/old.jpg", imageBaseUrl = mirror)
        )
        assertNull(MediaDetailLibrary.networkImageUrl("/storage/emulated/0/posters/local.jpg", imageBaseUrl = mirror))

        assertEquals(
            "https://img-mirror.example/t/p/w185/cast.jpg",
            MediaDetailLibrary.castProfileUrl("https://image.tmdb.org/t/p/w500/cast.jpg", imageBaseUrl = mirror)
        )

        val show = sampleMedia(
            id = "tv",
            title = "Show",
            type = MediaType.TV,
            posterPath = "/poster.jpg",
            detailsJson = """{"backdrop_path":"/from_details.jpg"}""",
        )
        assertEquals(
            listOf(
                "https://img-mirror.example/t/p/w500/still.jpg",
                "https://img-mirror.example/t/p/w780/from_details.jpg",
                "https://img-mirror.example/t/p/w500/poster.jpg",
            ),
            MediaDetailLibrary.episodeStillCandidates("/still.jpg", show, imageBaseUrl = mirror)
        )

        assertEquals(
            listOf(
                "https://image.tmdb.org/t/p/w1280/bg.jpg",
                "https://image.tmdb.org/t/p/w500/p.jpg",
            ),
            MediaDetailLibrary.coverImageCandidates("/bg.jpg", "/p.jpg")
        )
        assertEquals(
            listOf("https://image.tmdb.org/t/p/w500/p.jpg"),
            MediaDetailLibrary.coverImageCandidates("/p.jpg", "/p.jpg")
        )
    }

    // ───────────────────────── TMDB 详情 / 搜索 / 演员 / 季集解析 ─────────────────────────

    @Test
    fun `tmdb detail endpoints parse search, season, episode, credits errors and manual match payload`() = runTest {
        val requests = mutableListOf<String>()
        val transport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                requests += request.url
                return when {
                    request.url.contains("/search/movie") && request.url.contains("language=en-US") -> {
                        val body = """
                            {"results":[
                              {"id":10,"title":"No Poster","overview":"A","poster_path":null,"release_date":"2025-01-01"},
                              {"id":11,"title":"Older Poster","overview":"B","poster_path":"/old.jpg","release_date":"2020-05-01"}
                            ]}
                        """.trimIndent()
                        HttpResponse(200, body = body.encodeToByteArray())
                    }
                    request.url.contains("/search/movie") && request.url.contains("language=zh-CN") -> {
                        val body = """
                            {"results":[
                              {"id":11,"title":"重复条目","overview":"Dup","poster_path":"/old.jpg","release_date":"2020-05-01"},
                              {"id":12,"title":"最新海报","overview":"C","poster_path":"/new.jpg","release_date":"2024-06-01"}
                            ]}
                        """.trimIndent()
                        HttpResponse(200, body = body.encodeToByteArray())
                    }
                    request.url.contains("/tv/66732/season/1/episode/2") -> {
                        val body = """{"name":"梅普尔街上的怪人","overview":"第二集简介","still_path":"/ep2.jpg","air_date":"2016-07-15","vote_average":8.456}"""
                        HttpResponse(200, body = body.encodeToByteArray())
                    }
                    request.url.contains("/tv/66732/season/1") -> {
                        val body = """
                            {"episodes":[
                              {"episode_number":1,"name":"威尔·拜尔斯失踪","overview":"第一集","still_path":"/ep1.jpg","air_date":"2016-07-15","vote_average":8.51}
                            ]}
                        """.trimIndent()
                        HttpResponse(200, body = body.encodeToByteArray())
                    }
                    request.url.contains("/tv/66732/credits") -> {
                        val body = """{"cast":[{"name":"Winona Ryder","character":"Joyce Byers","profile_path":"/wr.jpg"}]}"""
                        HttpResponse(200, body = body.encodeToByteArray())
                    }
                    request.url.contains("/movie/401/credits") -> HttpResponse(401)
                    request.url.contains("/movie/408/credits") -> throw SocketTimeoutException("timed out")
                    request.url.contains("/season/") -> HttpResponse(404)
                    request.url.contains("/tv/66732") -> {
                        val body = """
                            {
                              "id":66732,
                              "name":"怪奇物语",
                              "first_air_date":"2016-07-15",
                              "overview":"1983年霍金斯小镇",
                              "poster_path":"/st.jpg",
                              "backdrop_path":"/st_bg.jpg",
                              "vote_average":8.612,
                              "genres":[{"id":18,"name":"Drama"},{"id":9648,"name":"Mystery"}]
                            }
                        """.trimIndent()
                        HttpResponse(200, body = body.encodeToByteArray())
                    }
                    else -> HttpResponse(404)
                }
            }
        }

        val tmdb = TmdbMetadataService.configured(
            http = transport,
            apiBaseUrl = "https://api.example/3/",
            imageBaseUrl = "https://img.example/t/p/"
        )

        // ASCII 搜索会先 en-US 再 zh-CN，按 id+type 去重并把有海报 + 新日期排前面。
        val searchResults = tmdb.searchAll(query = "Dune", apiKey = "k", type = MediaType.MOVIE)
        assertEquals(listOf(12, 11, 10), searchResults.map { it.id })
        assertEquals("https://img.example/t/p/w500/new.jpg", searchResults.first().posterPath)

        // 非 ASCII 查询只发 zh-CN 请求。
        requests.clear()
        tmdb.searchAll(query = "教父", apiKey = "k", type = MediaType.MOVIE)
        assertEquals(1, requests.size)
        assertTrue(requests.single().contains("language=zh-CN"))

        // 整季 + 单集解析与评分格式化。
        val season = tmdb.fetchSeasonEpisodes(tvId = 66732, seasonNumber = 1, apiKey = "k")
        assertEquals("威尔·拜尔斯失踪", season[1]?.name)
        assertEquals("8.5", season[1]?.rating)
        assertEquals("https://img.example/t/p/w500/ep1.jpg", season[1]?.stillUrl)

        val ep2 = tmdb.fetchEpisodeDetailsIfAvailable(tvId = 66732, seasonNumber = 1, episodeNumber = 2, apiKey = "k")
        assertEquals("8.5", ep2?.rating)
        assertNull(tmdb.fetchEpisodeDetailsIfAvailable(tvId = 66732, seasonNumber = 99, episodeNumber = 1, apiKey = "k"))

        // 演员请求与错误分类。
        val cast = tmdb.fetchCreditsForDetail(tmdbId = 66732, type = MediaType.TV, apiKey = "k")
        assertEquals("Winona Ryder", cast.single().name)
        assertEquals("https://img.example/t/p/w185/wr.jpg", cast.single().profileUrl)

        try {
            tmdb.fetchCreditsForDetail(tmdbId = 401, type = MediaType.MOVIE, apiKey = "bad")
            fail("Expected TmdbCreditsFetchException for 401")
        } catch (ex: TmdbCreditsFetchException) {
            assertEquals(TmdbCreditsErrorKind.INVALID_API_KEY, ex.kind)
        }

        try {
            tmdb.fetchCreditsForDetail(tmdbId = 408, type = MediaType.MOVIE, apiKey = "k")
            fail("Expected TmdbCreditsFetchException for timeout")
        } catch (ex: TmdbCreditsFetchException) {
            assertEquals(TmdbCreditsErrorKind.TIMEOUT, ex.kind)
        }

        // 手动匹配保留原 source，同时写入 TMDB 元数据。
        val original = sampleMedia(
            id = "show-1",
            title = "Stranger.Things",
            type = MediaType.TV,
            detailsJson = """{"source":{"kind":"smb","host":"10.0.0.2","share":"video"},"tmdbId":1}"""
        )
        val payload = tmdb.fetchManualMatchPayload(original, tmdbId = 66732, type = MediaType.TV, apiKey = "k")
        assertNotNull(payload)
        assertEquals("怪奇物语", payload!!.title)
        assertEquals("2016", payload.year)
        assertEquals("8.6", payload.rating)
        assertEquals("https://img.example/t/p/w500/st.jpg", payload.posterPath)
        val detailsObj = Json.parseToJsonElement(payload.detailsJson).jsonObject
        assertEquals("smb", detailsObj["source"]!!.jsonObject["kind"]!!.jsonPrimitive.content)
        assertEquals("/st_bg.jpg", detailsObj["backdrop_path"]!!.jsonPrimitive.content)
        assertEquals(listOf("Drama", "Mystery"), detailsObj["genres"]!!.jsonArray.map { it.jsonPrimitive.content })
    }

    // ───────────────────────── 持久化缓存与手动匹配落库 ─────────────────────────

    @Test
    fun `credits and season caches persist, respect TTL and ignore empty fresh results`() = runTest {
        var now = 1_000_000_000_000L
        var returnEmpty = false
        val transport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse {
                if (returnEmpty) return HttpResponse(200, body = """{"cast":[],"episodes":[]}""".encodeToByteArray())
                return when {
                    request.url.contains("/credits") -> HttpResponse(
                        200,
                        body = """{"cast":[{"name":"Al Pacino","character":"Michael","profile_path":"/ap.jpg"}]}""".encodeToByteArray()
                    )
                    request.url.contains("/season/") -> HttpResponse(
                        200,
                        body = """{"episodes":[{"episode_number":1,"name":"Pilot","overview":"Intro","still_path":"/s1.jpg","air_date":"2020-01-01","vote_average":8.1}]}""".encodeToByteArray()
                    )
                    else -> HttpResponse(404)
                }
            }
        }

        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val configRepo = ConfigRepository(db, InMemorySecretStore())
        val tmdb = TmdbMetadataService(transport)
        val creditsCache = TmdbCreditsCacheService(configRepo, tmdb, ttlMs = 1_000L, clock = { now })
        val seasonCache = TmdbSeasonCacheService(configRepo, tmdb, ttlMs = 1_000L, clock = { now })

        // Timestamp roundtrip
        val encodedTs = TmdbCacheTimestamp.encode(now, ZoneOffset.UTC)
        assertEquals(now, TmdbCacheTimestamp.decode(encodedTs, ZoneOffset.UTC))

        val cast = creditsCache.fetchAndCache(242, MediaType.MOVIE, "k")
        assertEquals(1, cast.size)
        val cachedCredits = creditsCache.readCache(242, MediaType.MOVIE)
        assertNotNull(cachedCredits)
        assertFalse(creditsCache.isExpired(cachedCredits!!))

        val season = seasonCache.fetchAndCache(66732, 1, "k")
        assertEquals("Pilot", season[1]?.name)
        val cachedSeason = seasonCache.readCache(66732, 1)
        assertNotNull(cachedSeason)
        assertFalse(seasonCache.isExpired(cachedSeason!!))

        // 过期后若远端返回空列表，不应覆盖有效旧缓存。
        now += 2_000L
        assertTrue(creditsCache.isExpired(cachedCredits))
        assertTrue(seasonCache.isExpired(cachedSeason))
        returnEmpty = true
        creditsCache.fetchAndCache(242, MediaType.MOVIE, "k")
        seasonCache.fetchAndCache(66732, 1, "k")
        assertEquals("Al Pacino", creditsCache.readCache(242, MediaType.MOVIE)?.cast?.single()?.name)
        assertEquals("Pilot", seasonCache.readCache(66732, 1)?.episodes?.get(1)?.name)

        db.driver.close()
    }

    @Test
    fun `manualMatch consolidates TV show duplicates and cleans episodes when switched to movie`() = runTest {
        val transport = object : HttpTransport {
            override suspend fun execute(request: HttpRequest): HttpResponse = when {
                request.url.contains("/tv/95396") -> HttpResponse(
                    200,
                    body = """{"id":95396,"name":"人生切割术","first_air_date":"2022-02-18","overview":"记忆分离","poster_path":"/sev.jpg","backdrop_path":"/sev_bg.jpg","vote_average":8.7,"genres":[{"name":"Sci-Fi & Fantasy"}]}""".encodeToByteArray()
                )
                request.url.contains("/movie/157336") -> HttpResponse(
                    200,
                    body = """{"id":157336,"title":"星际穿越","release_date":"2014-11-05","overview":"穿越虫洞","poster_path":"/is.jpg","backdrop_path":"/is_bg.jpg","vote_average":8.4,"genres":[{"name":"Sci-Fi"}]}""".encodeToByteArray()
                )
                else -> HttpResponse(404)
            }
        }

        val db = AppDatabase(JdbcSqlDriver(":memory:"))
        val mediaRepo = MediaRepository(db)
        val epRepo = EpisodeRepository(db)
        val sync = MediaDetailMetadataSync(db, TmdbMetadataService(transport), mediaRepo, epRepo)

        val showA = Media.fromStored(
            id = "show-a",
            title = "Severance S01",
            year = "2022",
            type = "tv",
            path = "//nas/tv/Severance S01",
            details = """{"source":{"kind":"smb","host":"nas","share":"tv"}}""",
        )
        val showB = Media.fromStored(
            id = "show-b",
            title = "Severance S02",
            year = "2025",
            type = "tv",
            path = "//nas/tv/Severance S02",
            details = """{"source":{"kind":"smb","host":"nas","share":"tv"},"tmdbId":95396}""",
            isFavorite = true,
        )
        // 不同来源的同剧不应被合并。
        val showOtherSource = Media.fromStored(
            id = "show-other",
            title = "Severance S01",
            year = "2022",
            type = "tv",
            path = "/local/Severance",
            details = """{"tmdbId":95396}""",
        )
        mediaRepo.upsertAll(listOf(showA, showB, showOtherSource))
        epRepo.upsert(Episode("e1", "show-a", 1, 1, "E1", "//nas/tv/Severance S01/S01E01.mkv"))
        epRepo.upsert(Episode("e2", "show-b", 2, 1, "E1", "//nas/tv/Severance S02/S02E01.mkv"))

        // showATitle 与 showB 在同一来源下，手动匹配后触发合并：showB 并入 showA。
        assertTrue(sync.manualMatch("show-a", 95396, MediaType.TV, "k"))
        // 把 showA 的标题再调成弱标题测试一下同来源按 tmdbId 合并；由于 manualMatch 先把 showA 改成了「人生切割术」且 tmdbId=95396，
        // 它与 showB（同来源、tmdbId=95396）会命中 `canonicalTmdb == item.tmdbId` 而合并。
        val afterTvMatch = mediaRepo.findById("show-a")
        assertNotNull(afterTvMatch)
        assertTrue(afterTvMatch!!.isFavorite)
        assertNull(mediaRepo.findById("show-b"))
        assertNotNull(mediaRepo.findById("show-other"))
        assertEquals(listOf("e1", "e2"), epRepo.listByShowId("show-a").map { it.id })

        // 改判为电影时清空关联分集。
        assertTrue(sync.manualMatch("show-a", 157336, MediaType.MOVIE, "k"))
        val afterMovieMatch = mediaRepo.findById("show-a")
        assertEquals(MediaType.MOVIE, afterMovieMatch?.type)
        assertEquals("星际穿越", afterMovieMatch?.title)
        assertTrue(epRepo.listByShowId("show-a").isEmpty())

        db.driver.close()
    }
}
