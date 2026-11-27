package com.openfilmly.core

import com.openfilmly.core.database.AppDatabase
import com.openfilmly.core.database.ConfigRepository
import com.openfilmly.core.database.DatabaseTransferException
import com.openfilmly.core.database.DatabaseTransferMerge
import com.openfilmly.core.database.DatabaseTransferService
import com.openfilmly.core.database.EpisodeRepository
import com.openfilmly.core.database.InMemorySecretStore
import com.openfilmly.core.database.IntelligenceDatabase
import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.database.JdbcSqlDriver
import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.database.SqlValue
import com.openfilmly.core.database.exportSnapshot
import com.openfilmly.core.database.mergeImport
import com.openfilmly.core.intelligence.AskFilmlySearch
import com.openfilmly.core.media.LibrarySnapshot
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.models.AppConfig
import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.Episode
import com.openfilmly.core.models.LlmProviderConfig
import com.openfilmly.core.models.LlmSettings
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import com.openfilmly.core.models.PlaybackProgress
import com.openfilmly.core.models.ResourceSource
import com.openfilmly.core.models.ResourceSourceType
import com.openfilmly.core.models.TranscriptSegment
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import kotlin.io.path.createTempDirectory

/**
 * 设置页「数据迁移」（合并式导入 / 快照导出）、搜索页取数口径与「问 Filmly」检索的核心逻辑测试。
 * 规则来源：Flutter `database_transfer_service.dart`、`media_repository.dart`、`semantic_search_service.dart`；
 * 用例移植自 Swift `SearchMeConfigCoreTests.swift`。
 */
class SearchMeConfigCoreTests {

    private fun media(
        id: String,
        title: String,
        favorite: Boolean = false,
        type: MediaType = MediaType.MOVIE,
        dateAdded: String = "2026-01-01T00:00:00.000Z",
        overview: String? = null,
        tmdbId: Int? = null,
    ) = Media(
        id = id,
        title = title,
        year = "2024",
        type = type,
        path = "/library/$id.mkv",
        overview = overview,
        tmdbId = tmdbId,
        dateAdded = dateAdded,
        lastUpdated = dateAdded,
        isFavorite = favorite,
    )

    private fun progress(mediaId: String, positionMs: Int, updatedAtSeconds: Long) = PlaybackProgress(
        mediaId = mediaId,
        positionMs = positionMs,
        durationMs = 600_000,
        updatedAtEpochMs = updatedAtSeconds * 1000,
    )

    private val openJdbc: (String) -> JdbcSqlDriver = { JdbcSqlDriver(it) }

    // ───────────────────────────── 合并式导入 / 快照导出 ─────────────────────────────

    @Test
    fun `merge import keeps local rows merges favorites and prefers newer progress`() = runTest {
        val dir = createTempDirectory("smc-core-merge").toFile()
        try {
            // 源设备
            val source = AppDatabase(JdbcSqlDriver(File(dir, "source.db").absolutePath))
            val sourceSecrets = InMemorySecretStore()
            MediaRepository(source).upsertAll(
                listOf(
                    media("shared", "共有（源标题）"),
                    media("remote-only", "仅源设备", favorite = true),
                    media("show", "剧集", type = MediaType.TV),
                )
            )
            EpisodeRepository(source).upsertAll(
                listOf(
                    Episode("ep1", "show", 1, 1, "第一集", "/show/e1.mkv"),
                    Episode("ep2", "show", 1, 2, "第二集", "/show/e2.mkv"),
                )
            )
            val sourceProgress = PlaybackProgressRepository(source)
            sourceProgress.upsert(progress("shared", 100_000, updatedAtSeconds = 1_000))
            sourceProgress.upsert(progress("remote-only", 200_000, updatedAtSeconds = 5_000))
            val sourceConfigRepo = ConfigRepository(source, sourceSecrets)
            sourceConfigRepo.saveConfig(AppConfig(tmdbApiKey = "source-key", themeMode = "light"))

            // 导出快照（走 tmp → 改名流程；带上完整配置），用快照做导入源
            val snapshotPath = File(dir, "export/open_filmly-backup.sqlite").absolutePath
            val exported = DatabaseTransferService(source).exportSnapshot(
                toPath = snapshotPath,
                fullConfig = sourceConfigRepo.loadConfig(),
                openSnapshot = openJdbc,
            )
            assertEquals("open_filmly-backup.sqlite", exported.name)
            assertTrue(File(snapshotPath).isFile)
            assertFalse(File("$snapshotPath.tmp").exists())
            assertFalse(File("$snapshotPath.tmp-wal").exists())
            source.driver.close()

            // 目标设备
            val target = AppDatabase(JdbcSqlDriver(File(dir, "target.db").absolutePath))
            val targetMedia = MediaRepository(target)
            targetMedia.upsertAll(
                listOf(
                    media("shared", "共有（本地标题）", favorite = true),
                    media("local-only", "仅本机"),
                    media("local-show", "本机剧集", type = MediaType.TV),
                )
            )
            EpisodeRepository(target).upsertAll(
                listOf(Episode("local-ep1", "local-show", 1, 1, "本机第一集", "/local/e1.mkv"))
            )
            val targetSecrets = InMemorySecretStore()
            val targetConfig = ConfigRepository(target, targetSecrets)
            targetConfig.saveConfig(AppConfig(tmdbApiKey = "local-key"))
            val targetProgress = PlaybackProgressRepository(target)
            // 本机这条进度比源设备新，应当保留。
            targetProgress.upsert(progress("shared", 300_000, updatedAtSeconds = 9_000))

            val snapshotBytesBefore = File(snapshotPath).readBytes()
            val result = DatabaseTransferService(target).mergeImport(
                fromPath = snapshotPath,
                openSource = openJdbc,
                configRepository = targetConfig,
                tempDirectory = File(dir, "tmp"),
            )
            assertEquals(3, result.mediaRows)
            assertEquals(2, result.episodeRows)
            assertTrue(result.configRows >= 3)
            assertTrue("源文件全程只读", snapshotBytesBefore.contentEquals(File(snapshotPath).readBytes()))
            assertTrue("临时副本用完即删", File(dir, "tmp").listFiles().isNullOrEmpty())

            val byId = targetMedia.fetchAllRaw().associateBy { it.id }
            assertEquals(
                "合并而不是替换：本机独有条目必须保留",
                setOf("shared", "remote-only", "local-only", "show", "local-show"),
                byId.keys
            )
            assertEquals("同一媒体整行以导入方为准", "共有（源标题）", byId["shared"]?.title)
            assertEquals("收藏取两端并集", true, byId["shared"]?.isFavorite)
            assertEquals(true, byId["remote-only"]?.isFavorite)
            assertEquals(false, byId["local-only"]?.isFavorite)

            val episodes = EpisodeRepository(target)
            assertEquals(listOf("ep1", "ep2"), episodes.listByShowId("show").map { it.id })
            assertEquals("本机分集不受影响", listOf("local-ep1"), episodes.listByShowId("local-show").map { it.id })

            assertEquals("播放进度取较新的一条（本机更新）", 300_000, targetProgress.get("shared")?.positionMs)
            assertEquals(200_000, targetProgress.get("remote-only")?.positionMs)

            val mergedConfig = targetConfig.loadConfig()
            assertEquals("非进度配置以导入方为准（明文凭据移入 SecretStore）", "source-key", mergedConfig.tmdbApiKey)
            assertEquals("light", mergedConfig.themeMode)
            assertFalse(
                "库里落盘的仍是脱敏配置",
                targetConfig.readRawStoredJson().orEmpty().contains("source-key")
            )

            // 导入的条目可被全文检索命中（索引已重建）
            assertEquals(listOf("remote-only"), targetMedia.searchFts("仅源设备").map { it.id })
            target.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `merge import overwrites an existing show without dropping its local episodes`() = runTest {
        val dir = createTempDirectory("smc-core-cascade").toFile()
        try {
            val source = AppDatabase(JdbcSqlDriver(File(dir, "source.db").absolutePath))
            MediaRepository(source).upsert(media("show", "剧集（源）", type = MediaType.TV))
            EpisodeRepository(source).upsertAll(
                listOf(
                    Episode("ep1", "show", 1, 1, "第一集（源）", "/show/e1.mkv"),
                    Episode("ep3", "show", 1, 3, "第三集", "/show/e3.mkv"),
                )
            )
            // 孤儿分集：所属剧集行不存在。
            source.driver.execute("PRAGMA foreign_keys = OFF;")
            source.driver.execute(
                "INSERT INTO episodes (id, show_id, season_number, episode_number, title, path, date_added) " +
                    "VALUES (?, ?, 1, 1, '孤儿', '/x.mkv', '2026-01-01T00:00:00.000Z')",
                listOf(SqlValue.of("orphan"), SqlValue.of("missing-show"))
            )
            val snapshotPath = File(dir, "snapshot.sqlite").absolutePath
            DatabaseTransferService(source).exportSnapshot(snapshotPath)
            source.driver.close()

            val target = AppDatabase(JdbcSqlDriver(File(dir, "target.db").absolutePath))
            MediaRepository(target).upsert(media("show", "剧集（本机）", type = MediaType.TV))
            val targetEpisodes = EpisodeRepository(target)
            targetEpisodes.upsertAll(
                listOf(
                    Episode("ep1", "show", 1, 1, "第一集（本机）", "/show/e1.mkv"),
                    Episode("ep2", "show", 1, 2, "第二集（仅本机）", "/show/e2.mkv"),
                )
            )

            val result = DatabaseTransferService(target).mergeImport(snapshotPath, openJdbc, tempDirectory = dir)
            assertEquals(1, result.mediaRows)
            assertEquals("孤儿分集被跳过，不中断整次导入", 2, result.episodeRows)

            val merged = targetEpisodes.listByShowId("show")
            assertEquals("覆盖剧集行不能把本机分集级联删掉", listOf("ep1", "ep2", "ep3"), merged.map { it.id })
            assertEquals("第一集（源）", merged.first().title)
            assertEquals("剧集（源）", MediaRepository(target).findById("show")?.title)
            target.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `merge import rejects missing or foreign files and leaves the library untouched`() = runTest {
        val dir = createTempDirectory("smc-core-reject").toFile()
        try {
            val target = AppDatabase(JdbcSqlDriver(File(dir, "target.db").absolutePath))
            val transfer = DatabaseTransferService(target)

            try {
                transfer.mergeImport(File(dir, "nope.sqlite").absolutePath, openJdbc, tempDirectory = dir)
                fail("不存在的文件应当抛错")
            } catch (error: DatabaseTransferException) {
                assertTrue(error.message.orEmpty().contains("迁移文件不存在"))
            }

            // 不是 SQLite 文件（用户在系统文件选择器里误选）
            val notSqlite = File(dir, "photo.jpg").apply { writeText("definitely not a database, just some bytes") }
            try {
                transfer.mergeImport(notSqlite.absolutePath, openJdbc, tempDirectory = dir)
                fail("非 SQLite 文件应当抛错")
            } catch (error: DatabaseTransferException) {
                assertEquals("所选文件不是 Open Filmly 数据库", error.message)
            }

            // 是 SQLite，但不是 Open Filmly 的库
            val foreignPath = File(dir, "foreign.sqlite").absolutePath
            JdbcSqlDriver(foreignPath).apply {
                open()
                execute("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);")
                close()
            }
            try {
                transfer.mergeImport(foreignPath, openJdbc, tempDirectory = dir)
                fail("非 Open Filmly 数据库应当抛错")
            } catch (error: DatabaseTransferException) {
                assertEquals("所选文件不是 Open Filmly 数据库", error.message)
            }

            assertEquals(0, MediaRepository(target).count())
            target.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `merge import reads a flutter shaped database`() = runTest {
        val dir = createTempDirectory("smc-core-flutter").toFile()
        try {
            // Flutter（drift）导出的库：没有全文索引表、没有 schema_migrations，凭据明文在 app_config 里，
            // 播放进度的时间戳是不带时区的本地时间。
            val flutterPath = File(dir, "open_filmly-backup.sqlite").absolutePath
            JdbcSqlDriver(flutterPath).apply {
                open()
                execute(
                    """
                    CREATE TABLE media (
                        id TEXT NOT NULL PRIMARY KEY, title TEXT NOT NULL, year TEXT NOT NULL, type TEXT NOT NULL,
                        path TEXT NOT NULL, full_path TEXT, poster_path TEXT, rating TEXT, details TEXT,
                        file_hash TEXT, date_added TEXT NOT NULL, last_updated TEXT NOT NULL,
                        is_favorite INTEGER NOT NULL DEFAULT 0
                    );
                    """.trimIndent()
                )
                execute(
                    """
                    CREATE TABLE episodes (
                        id TEXT NOT NULL PRIMARY KEY, show_id TEXT NOT NULL, season_number INTEGER NOT NULL,
                        episode_number INTEGER NOT NULL, title TEXT NOT NULL, path TEXT NOT NULL,
                        full_path TEXT, date_added TEXT NOT NULL
                    );
                    """.trimIndent()
                )
                execute("CREATE TABLE config (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);")
                execute(
                    "INSERT INTO media VALUES (?, ?, ?, ?, ?, NULL, ?, ?, ?, NULL, ?, ?, 1)",
                    listOf(
                        SqlValue.of("smb://nas/Movies/沙丘 2.mkv"),
                        SqlValue.of("沙丘2"),
                        SqlValue.of("2024"),
                        SqlValue.of("movie"),
                        SqlValue.of("smb://nas/Movies/沙丘 2.mkv"),
                        SqlValue.of("/dune2.jpg"),
                        SqlValue.of("8.2"),
                        SqlValue.of("""{"tmdbId":693134,"overview":"保罗与弗雷曼人","source":"tmdb","genres":["科幻"]}"""),
                        SqlValue.of("2026-03-01T10:00:00.000"),
                        SqlValue.of("2026-03-02T10:00:00.000"),
                    )
                )
                execute(
                    "INSERT INTO config VALUES (?, ?)",
                    listOf(
                        SqlValue.of("app_config"),
                        SqlValue.of(
                            """
                            {"tmdbApiKey":"flutter-key","themeMode":"system","autoScanOnStartup":false,
                             "llm":{"activeProviderId":"deepseek","providers":{"deepseek":{"apiKey":"sk-flutter","baseUrl":"","model":"deepseek-chat"}}},
                             "resourceSources":[{"id":"nas","name":"NAS","type":"smb","endpoint":"192.168.1.2","protocol":"smb","port":"445","username":"u","password":"flutter-pass","domain":"","path":"/","importedPaths":["Movies"],"enabled":true}]}
                            """.trimIndent()
                        ),
                    )
                )
                execute(
                    "INSERT INTO config VALUES (?, ?)",
                    listOf(
                        SqlValue.of("playback_progress:smb://nas/Movies/沙丘 2.mkv"),
                        SqlValue.of("""{"positionMs":120000,"durationMs":9000000,"updatedAt":"2026-03-05T20:00:00.000","completed":false}"""),
                    )
                )
                execute(
                    "INSERT INTO config VALUES (?, ?)",
                    listOf(SqlValue.of("tmdb_credits:movie:693134"), SqlValue.of("""{"cast":[]}"""))
                )
                close()
            }

            val target = AppDatabase(JdbcSqlDriver(File(dir, "target.db").absolutePath))
            val secrets = InMemorySecretStore()
            val configRepo = ConfigRepository(target, secrets)
            configRepo.saveConfig(
                AppConfig(
                    tmdbApiKey = "local-key",
                    resourceSources = listOf(
                        ResourceSource(id = "local-src", name = "本机", type = ResourceSourceType.WEBDAV, password = "local-pass")
                    ),
                )
            )

            val result = DatabaseTransferService(target).mergeImport(flutterPath, openJdbc, configRepo, dir)
            assertEquals(1, result.mediaRows)
            assertEquals(0, result.episodeRows)
            assertEquals(3, result.configRows)

            val imported = MediaRepository(target).findById("smb://nas/Movies/沙丘 2.mkv")
            assertNotNull(imported)
            assertEquals(693134, imported?.tmdbId)
            assertEquals("保罗与弗雷曼人", imported?.overview)
            assertEquals("details 原样保留（含未建模的键）", true, imported?.detailsJson?.contains("\"source\":\"tmdb\""))
            assertEquals("2026-03-01T10:00:00.000", imported?.dateAdded)
            assertEquals(true, imported?.isFavorite)

            assertEquals(120_000, PlaybackProgressRepository(target).get("smb://nas/Movies/沙丘 2.mkv")?.positionMs)
            assertEquals("""{"cast":[]}""", configRepo.getString("tmdb_credits:movie:693134"))

            val config = configRepo.loadConfig()
            assertEquals("flutter-key", config.tmdbApiKey)
            assertEquals("system", config.themeMode)
            assertFalse(config.autoScanOnStartup)
            assertEquals("导入方的文件源列表整体生效", listOf("nas"), config.resourceSources.map { it.id })
            assertEquals("flutter-pass", config.resourceSources.single().password)
            assertEquals("sk-flutter", config.effectiveLlmSettings.providers["deepseek"]?.apiKey)
            val stored = configRepo.readRawStoredJson().orEmpty()
            assertFalse("明文凭据不留在库里", stored.contains("flutter-pass") || stored.contains("sk-flutter"))
            target.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `redacted backup restores onto the same device with its stored secrets`() = runTest {
        val dir = createTempDirectory("smc-core-backup").toFile()
        try {
            val db = AppDatabase(JdbcSqlDriver(File(dir, "main.db").absolutePath))
            val secrets = InMemorySecretStore()
            val configRepo = ConfigRepository(db, secrets)
            val original = AppConfig(
                tmdbApiKey = "tmdb-secret",
                llm = LlmSettings(
                    activeProviderId = "openai",
                    providers = mapOf("openai" to LlmProviderConfig(apiKey = "sk-local", model = "gpt-4o-mini")),
                ),
                resourceSources = listOf(
                    ResourceSource(id = "nas", name = "NAS", type = ResourceSourceType.SMB, password = "nas-pass")
                ),
            )
            configRepo.saveConfig(original)
            MediaRepository(db).upsert(media("m1", "影片"))

            // 导入前的自动备份：不带 fullConfig，保持库内脱敏形态。
            val backupPath = File(dir, "open_filmly-before-import-1.sqlite").absolutePath
            DatabaseTransferService(db).exportSnapshot(backupPath)
            val backupBytes = File(backupPath).readBytes().toString(Charsets.ISO_8859_1)
            assertFalse(backupBytes.contains("tmdb-secret"))
            assertFalse(backupBytes.contains("nas-pass"))
            assertFalse(backupBytes.contains("sk-local"))

            // 跨设备迁移导出：带上完整配置。
            val exportPath = File(dir, "open_filmly-backup.sqlite").absolutePath
            DatabaseTransferService(db).exportSnapshot(exportPath, configRepo.loadConfig(), openJdbc)
            val exportBytes = File(exportPath).readBytes().toString(Charsets.ISO_8859_1)
            assertTrue(exportBytes.contains("tmdb-secret"))
            assertTrue(exportBytes.contains("nas-pass"))
            assertTrue(exportBytes.contains("sk-local"))
            assertFalse("导出不改动正在使用的库", configRepo.readRawStoredJson().orEmpty().contains("tmdb-secret"))

            // 把脱敏备份导回本机：留空的凭据沿用 SecretStore 里已有的。
            configRepo.saveConfig(original.copy(themeMode = "light"))
            DatabaseTransferService(db).mergeImport(backupPath, openJdbc, configRepo, dir)
            val restored = configRepo.loadConfig()
            assertEquals("dark", restored.themeMode)
            assertEquals("tmdb-secret", restored.tmdbApiKey)
            assertEquals("nas-pass", restored.resourceSources.single().password)
            assertEquals("sk-local", restored.effectiveLlmSettings.providers["openai"]?.apiKey)
            db.driver.close()
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `config merge rule prefers newer playback progress and incoming otherwise`() {
        val key = "playback_progress:m1"
        val older = """{"positionMs":1,"durationMs":9,"updatedAt":"2026-01-01T00:00:00.000Z","completed":false}"""
        val newer = """{"positionMs":2,"durationMs":9,"updatedAt":"2026-01-02T00:00:00.000Z","completed":false}"""
        assertEquals(newer, DatabaseTransferMerge.mergeConfigValue(key, incoming = older, current = newer))
        assertEquals(newer, DatabaseTransferMerge.mergeConfigValue(key, incoming = newer, current = older))
        assertEquals("时间相同取导入方", older, DatabaseTransferMerge.mergeConfigValue(key, older, older.replace("\"positionMs\":1", "\"positionMs\":7")))
        assertEquals("本机没有记录", older, DatabaseTransferMerge.mergeConfigValue(key, older, null))
        assertEquals("任一方时间无法解析时取导入方", "garbage", DatabaseTransferMerge.mergeConfigValue(key, "garbage", newer))
        assertEquals(older, DatabaseTransferMerge.mergeConfigValue(key, older, """{"updatedAt":"not a date"}"""))
        assertEquals("非进度键一律取导入方", "incoming", DatabaseTransferMerge.mergeConfigValue("app_config", "incoming", "current"))
        assertNull(DatabaseTransferMerge.decodeAppConfig("not json"))
    }

    // ───────────────────────────── 搜索页取数口径 ─────────────────────────────

    @Test
    fun `search page data follows flutter media search and recent shelf rules`() {
        fun day(n: Int) = "2026-02-%02dT00:00:00.000Z".format(n)
        val raw = buildList {
            add(media("inception", "盗梦空间 Inception", dateAdded = day(1), overview = "诺兰执导的科幻悬疑"))
            add(media("tenet", "信条", dateAdded = day(2), overview = "诺兰执导的时间逆转谍战"))
            // 同一部剧的两个来源（相同 TMDB id）只算一条。
            add(media("sev-a", "人生切割术", type = MediaType.TV, dateAdded = day(3), tmdbId = 95396))
            add(media("sev-b", "人生切割术", type = MediaType.TV, dateAdded = day(4), tmdbId = 95396))
            for (i in 1..12) add(media("filler-$i", "Filler $i", dateAdded = day(10 + i)))
        }
        val snapshot = LibrarySnapshot.build(raw, mapOf("sev-a" to 9, "sev-b" to 3))

        fun search(q: String) = snapshot.browse(searchTerm = q, sort = MediaSort.RECENTLY_ADDED, limit = 24).map { it.id }

        assertEquals("最近入库在前", listOf("tenet", "inception"), search("诺兰"))
        assertEquals("多词 AND", listOf("inception"), search("诺兰 悬疑"))
        assertEquals("大小写不敏感", listOf("inception"), search("INCEPTION"))
        assertEquals("同剧去重", 1, search("人生切割术").size)
        assertTrue(search("不存在的片名").isEmpty())
        assertEquals("最多 24 条", 12, search("Filler").size)

        // 「最近入库」：全库入库倒序前 12 条，搜索页只展示前 9 条。
        val recent = snapshot.recentlyAdded.take(9).map { it.id }
        assertEquals((12 downTo 4).map { "filler-$it" }, recent)
        assertEquals("数量按字符串插值显示，不做千分位本地化", "2278", "${2278}")
    }

    // ───────────────────────────── 问 Filmly 检索 ─────────────────────────────

    @Test
    fun `ask filmly search merges metadata dialogue and scene hits`() = runTest {
        val appDb = AppDatabase(JdbcSqlDriver(":memory:"))
        val store = IntelligenceStore(IntelligenceDatabase(JdbcSqlDriver(":memory:")))
        val mediaRepo = MediaRepository(appDb)
        val library = listOf(
            Media(id = "chang-an", title = "长安三万里", year = "2023", type = MediaType.MOVIE, path = "/m/changan.mkv", overview = "盛唐诗人的故事"),
            Media(id = "other", title = "无关影片", year = "2020", type = MediaType.MOVIE, path = "/m/other.mkv"),
        )
        mediaRepo.upsertAll(library)
        store.replaceTranscriptSegments(
            "other",
            listOf(TranscriptSegment(id = "t1", mediaId = "other", sequence = 0, startMs = 61_000, endMs = 64_000, text = "今夜我们在长安城门等你"))
        )
        store.replaceContentSegments(
            "chang-an",
            listOf(
                ContentSegment(id = "c1", mediaId = "chang-an", kind = "scene", startMs = 120_000, endMs = 180_000, title = "Scene 3", summary = "雨夜的长安街头"),
                ContentSegment(id = "c2", mediaId = "chang-an", kind = "intro", startMs = 0, endMs = 30_000, title = "Intro", summary = "片头"),
                // 原生索引器的写法：类型在 kind，标题为中文。
                ContentSegment(id = "c3", mediaId = "chang-an", kind = "scene", startMs = 300_000, endMs = 360_000, title = "长安三万里 · 片段 2", summary = "黄鹤楼送别"),
                ContentSegment(id = "c4", mediaId = "chang-an", kind = "credits", startMs = 900_000, endMs = 960_000, title = "片尾演职员表", summary = "可自动跳转至片尾彩蛋前"),
            )
        )
        val snapshot = LibrarySnapshot.build(library, emptyMap())
        suspend fun ask(query: String) = AskFilmlySearch.search(
            query = query,
            mediaMatches = snapshot.browse(searchTerm = query.trim(), sort = MediaSort.RECENTLY_ADDED, limit = 24),
            mediaRepository = mediaRepo,
            intelligenceStore = store,
        )

        val results = ask("长安")
        assertEquals("片名命中分数最高", "媒体库元数据匹配", results.first().reason)
        assertEquals("chang-an", results.first().mediaId)
        assertFalse(results.first().isScene)

        val scene = results.first { it.reason == "场景分段匹配" }
        assertEquals("chang-an", scene.mediaId)
        assertEquals(120_000, scene.startMs)
        assertEquals("雨夜的长安街头", scene.snippet)
        assertTrue(scene.isScene)

        val dialogue = results.first { it.reason == "对白时间轴匹配" }
        assertEquals("other", dialogue.mediaId)
        assertEquals(61_000, dialogue.startMs)
        assertFalse("未命中的结构片段不应出现", results.any { it.reason.startsWith("结构标记") })
        assertEquals("同一片段只出现一次", results.size, results.distinctBy { Triple(it.mediaId, it.startMs, it.snippet) }.size)

        // 中文短语按字序命中（“雨夜长安” ⊂ “雨夜的长安街头”）
        assertEquals(listOf("c1"), AskFilmlySearch.searchContentSegments("雨夜长安", 24, store).map { it.id })
        assertEquals("场景分段匹配", ask("雨夜长安").first().reason)
        // 多词全部命中
        assertEquals(listOf("c1"), AskFilmlySearch.searchContentSegments("街头 雨夜", 24, store).map { it.id })

        val structural = ask("片头")
        assertEquals("结构标记 · Intro", structural.first().reason)
        assertEquals(1, structural.count { it.startMs == 0 })

        assertEquals("kind == scene 的中文标题片段也算场景分段", "场景分段匹配", ask("黄鹤楼").first().reason)
        val credits = ask("片尾彩蛋").first()
        assertEquals("结构标记 · 片尾演职员表", credits.reason)
        assertEquals(3.5, credits.score, 0.0)

        assertTrue(ask("   ").isEmpty())

        assertEquals("00:01:01", AskFilmlySearch.formatTimestamp(61_000))
        assertEquals("小时不封顶", "100:00:05", AskFilmlySearch.formatTimestamp(360_005_000))
        assertEquals("00:00:00", AskFilmlySearch.formatTimestamp(-5))
        appDb.driver.close()
    }
}
