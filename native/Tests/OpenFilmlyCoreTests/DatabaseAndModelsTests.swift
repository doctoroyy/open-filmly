import Foundation
import XCTest
@testable import OpenFilmlyCore

final class DatabaseAndModelsTests: XCTestCase {
    // MARK: - 模型解析与边界测试

    func testMediaFromStoredParsesCamelAndSnakeDetails() {
        let camel = Media.fromStored(
            id: "m1",
            title: "沙丘2",
            year: "2024",
            type: "movie",
            path: "/movies/dune2.mkv",
            details: """
            {"tmdbId":693134,"overview":"保罗与弗雷曼人并肩作战","backdropPath":"/bd.jpg","releaseDate":"2024-03-01","genres":["科幻","冒险"]}
            """,
            dateAdded: "2026-01-01T00:00:00Z",
            lastUpdated: "2026-01-02T00:00:00Z",
            isFavorite: true
        )
        XCTAssertEqual(camel.tmdbId, 693134)
        XCTAssertEqual(camel.overview, "保罗与弗雷曼人并肩作战")
        XCTAssertEqual(camel.backdropPath, "/bd.jpg")
        XCTAssertEqual(camel.releaseDate, "2024-03-01")
        XCTAssertEqual(camel.genres, ["科幻", "冒险"])
        XCTAssertTrue(camel.isFavorite)

        let snake = Media.fromStored(
            id: "m2",
            title: "Severance",
            year: "2022",
            type: "tv",
            path: "/tv/severance",
            details: """
            {"tmdbId":"95396","backdrop_path":"/sev.jpg","release_date":"2022-02-18","genres":[{"id":18,"name":"Drama"}]}
            """,
            dateAdded: "2026-01-01T00:00:00Z",
            lastUpdated: "2026-01-02T00:00:00Z"
        )
        XCTAssertEqual(snake.tmdbId, 95396)
        XCTAssertEqual(snake.type, .tv)
        XCTAssertEqual(snake.backdropPath, "/sev.jpg")
        XCTAssertEqual(snake.releaseDate, "2022-02-18")
        XCTAssertEqual(snake.genres, ["Drama"])
    }

    func testEpisodeDisplayAndPlaybackProgressRules() {
        let ep = Episode(id: "e1", showId: "s1", seasonNumber: 1, episodeNumber: 3, title: "重逢", path: "/e03.mkv")
        XCTAssertEqual(ep.displayLabel, "S01E03 · 重逢")

        let epNoTitle = Episode(id: "e2", showId: "s1", seasonNumber: 2, episodeNumber: 12, title: " ", path: "/e12.mkv")
        XCTAssertEqual(epNoTitle.displayLabel, "S02E12")

        XCTAssertNil(PlaybackProgress.capture(mediaId: "m1", positionMs: 4_000, durationMs: 3_600_000))

        let tooShortForResume = PlaybackProgress.capture(mediaId: "m1", positionMs: 15_000, durationMs: 3_600_000)
        XCTAssertNotNil(tooShortForResume)
        XCTAssertFalse(tooShortForResume?.hasResumePoint ?? true)

        let resume = PlaybackProgress.capture(mediaId: "m1", positionMs: 120_000, durationMs: 3_600_000)
        XCTAssertTrue(resume?.shouldSurface ?? false)
        XCTAssertEqual(resume?.progressLabel, "02:00 / 1:00:00")

        let nearEnd = PlaybackProgress.capture(mediaId: "m1", positionMs: 96_000, durationMs: 100_000)
        XCTAssertTrue(nearEnd?.completed ?? false)
        XCTAssertEqual(nearEnd?.positionMs, 100_000)
        XCTAssertFalse(nearEnd?.shouldSurface ?? true)
    }

    func testConfigModelsPresetsAndLegacyMigration() throws {
        XCTAssertEqual(LlmProviderPresets.all.count, 11)
        XCTAssertEqual(Set(LlmProviderPresets.all.map(\.id)).count, 11)
        XCTAssertFalse(LlmProviderPresets.ollama.requiresApiKey)
        XCTAssertTrue(LlmProviderPresets.openai.requiresApiKey)

        let flutterLegacyJson = """
        {
          "geminiApiKey": "AIza-legacy-key",
          "autoScanOnStartup": false,
          "resourceSources": [
            {"id": "src-1", "name": "客厅 NAS", "type": "smb", "config": {"host": "192.168.1.10"}}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(flutterLegacyJson.utf8))
        XCTAssertEqual(decoded.themeMode, "dark")
        XCTAssertFalse(decoded.autoScanOnStartup)
        XCTAssertEqual(decoded.resourceSources.first?.type, .smb)

        let effective = decoded.effectiveLlmSettings
        XCTAssertEqual(effective.activeProviderId, "gemini")
        XCTAssertEqual(effective.providers["gemini"]?.apiKey, "AIza-legacy-key")
    }

    // MARK: - SQLite v1 -> v3 迁移与仓储测试

    func testLegacyV1DatabaseMigratesToV3AndBackfillsFts() async throws {
        let sqlite = try SQLiteDatabase(path: ":memory:")
        try await sqlite.inTransaction { tx in
            try tx.executeBatch("""
            CREATE TABLE media (
                id TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL,
                year TEXT NOT NULL DEFAULT '',
                type TEXT NOT NULL,
                path TEXT NOT NULL,
                full_path TEXT,
                poster_path TEXT,
                rating TEXT,
                details TEXT,
                file_hash TEXT,
                date_added TEXT NOT NULL,
                last_updated TEXT NOT NULL
            );
            INSERT INTO media (id, title, year, type, path, date_added, last_updated)
            VALUES ('legacy-1', 'Blade Runner 2049', '2017', 'movie', '/movies/br2049.mkv', '2025-01-01', '2025-01-01');
            PRAGMA user_version = 1;
            """)
        }

        let appDb = AppDatabase(db: sqlite)
        try await appDb.migrate()

        let version = try await sqlite.scalarInt("PRAGMA user_version;")
        XCTAssertEqual(version, 3)

        let tables = try await sqlite.tableNames()
        XCTAssertTrue(tables.contains("episodes"))
        XCTAssertTrue(tables.contains("config"))
        XCTAssertTrue(tables.contains("media_fts"))

        let mediaRepo = MediaRepository(appDatabase: appDb)
        let results = try await mediaRepo.searchMedia(query: "Blade")
        XCTAssertEqual(results.map(\.id), ["legacy-1"])
        XCTAssertFalse(results.first?.isFavorite ?? true)

        await appDb.close()
    }

    func testMediaEpisodeConfigAndProgressRepositories() async throws {
        let appDb = try await AppDatabase.open()
        let mediaRepo = MediaRepository(appDatabase: appDb)
        let episodeRepo = EpisodeRepository(appDatabase: appDb)
        let configRepo = ConfigRepository(appDatabase: appDb)
        let progressRepo = PlaybackProgressRepository(appDatabase: appDb)

        let movie = Media(
            id: "mov-1",
            title: "奥本海默",
            year: "2023",
            type: .movie,
            path: "/movies/oppenheimer.mkv",
            rating: "8.8",
            overview: "理论物理学家传记",
            genres: ["剧情", "历史"],
            isFavorite: true
        )
        let show = Media(
            id: "tv-1",
            title: "三体",
            year: "2023",
            type: .tv,
            path: "/tv/three-body",
            rating: "8.7"
        )
        try await mediaRepo.upsertAllMedia([movie, show])

        let totalMedia = try await mediaRepo.countMedia()
        let foundByPath = try await mediaRepo.findByPath("/movies/oppenheimer.mkv")
        let favorites = try await mediaRepo.fetchFavorites()
        XCTAssertEqual(totalMedia, 2)
        XCTAssertEqual(foundByPath?.id, "mov-1")
        XCTAssertEqual(favorites.map(\.id), ["mov-1"])

        let cnSearch = try await mediaRepo.searchMedia(query: "奥本海默")
        XCTAssertEqual(cnSearch.map(\.id), ["mov-1"])

        let favQuery = try await mediaRepo.queryMedia(MediaLibraryQuery(favoritesOnly: true))
        XCTAssertEqual(favQuery.map(\.id), ["mov-1"])

        try await episodeRepo.upsertEpisodes([
            Episode(id: "ep-2", showId: "tv-1", seasonNumber: 1, episodeNumber: 2, title: "台球", path: "/s01e02.mkv"),
            Episode(id: "ep-1", showId: "tv-1", seasonNumber: 1, episodeNumber: 1, title: "科学边界", path: "/s01e01.mkv"),
        ])
        let episodes = try await episodeRepo.fetchEpisodes(showId: "tv-1")
        XCTAssertEqual(episodes.map(\.episodeNumber), [1, 2])

        let updatedConfig = try await configRepo.updateAppConfig { cfg in
            cfg.themeMode = "light"
            cfg.tmdbApiKey = "tmdb-demo"
        }
        XCTAssertEqual(updatedConfig.themeMode, "light")
        let loadedConfig = try await configRepo.loadAppConfig()
        XCTAssertEqual(loadedConfig.tmdbApiKey, "tmdb-demo")

        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_600)
        _ = try await progressRepo.saveProgress(mediaId: "mov-1", positionMs: 600_000, durationMs: 7_200_000, now: t1)
        _ = try await progressRepo.saveProgress(mediaId: "tv-1", positionMs: 300_000, durationMs: 2_700_000, now: t2)

        let continueWatching = try await progressRepo.fetchContinueWatching(mediaRepository: mediaRepo)
        XCTAssertEqual(continueWatching.map(\.id), ["tv-1", "mov-1"])

        try await mediaRepo.deleteMedia(id: "tv-1")
        let remainingEpisodes = try await episodeRepo.fetchEpisodes(showId: "tv-1")
        XCTAssertTrue(remainingEpisodes.isEmpty)
        await appDb.close()
    }

    func testDatabaseBackupRestoreJsonExportAndSecretStore() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_db_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("primary.db").path
        let backupPath = tempDir.appendingPathComponent("backup.db").path

        let appDb = try await AppDatabase.open(path: dbPath)
        let mediaRepo = MediaRepository(appDatabase: appDb)
        let transfer = DatabaseTransferService(appDatabase: appDb)

        try await mediaRepo.upsertMedia(Media(id: "keep-1", title: "星际穿越", year: "2014", type: .movie, path: "/interstellar.mkv"))
        try await transfer.exportSQLiteBackup(to: backupPath)

        let bundle = try await transfer.exportJsonBundle()
        XCTAssertEqual(bundle.media.count, 1)

        try await mediaRepo.deleteAllMedia()
        let emptyCount = try await mediaRepo.countMedia()
        XCTAssertEqual(emptyCount, 0)

        try await transfer.restoreSQLiteBackup(from: backupPath)
        let restoredCount = try await mediaRepo.countMedia()
        let restoredMedia = try await mediaRepo.findById("keep-1")
        XCTAssertEqual(restoredCount, 1)
        XCTAssertEqual(restoredMedia?.title, "星际穿越")

        let secretStore = InMemorySecretStore()
        try await secretStore.setSecret("sk-proj-1234567890", forAccount: "openai")
        let storedSecret = try await secretStore.getSecret(forAccount: "openai")
        XCTAssertEqual(storedSecret, "sk-proj-1234567890")
        XCTAssertEqual(KeychainStore.maskSecret("sk-proj-1234567890"), "sk-p••••7890")
        try await secretStore.deleteSecret(forAccount: "openai")
        let clearedSecret = try await secretStore.getSecret(forAccount: "openai")
        XCTAssertNil(clearedSecret)

        await appDb.close()
    }

    func testIntelligenceDatabaseAndAllRepositories() async throws {
        let store = try await IntelligenceStore.open()

        let asset = IntelligenceAsset(mediaId: "m1", transcriptCount: 2, segmentCount: 1, embeddingCount: 1)
        try await store.assets.upsert(asset)
        let assets = try await store.assets.fetchForMedia("m1")
        XCTAssertEqual(assets.count, 1)

        let job = AiJob(id: "job-1", taskType: .indexLibrary, mediaId: "m1", status: .running, progress: 0.5, message: "正在建立字幕向量")
        try await store.jobs.upsert(job)
        let fetchedJob = try await store.jobs.findById("job-1")
        XCTAssertEqual(fetchedJob?.status, .running)

        try await store.transcripts.replaceSegments(mediaId: "m1", segments: [
            TranscriptSegment(id: "t1", mediaId: "m1", sequence: 0, startMs: 10_000, endMs: 14_000, text: "不要温和地走进那个良夜"),
            TranscriptSegment(id: "t2", mediaId: "m1", sequence: 1, startMs: 3_000_000, endMs: 3_005_000, text: "墨菲定律的真相揭晓"),
        ])
        let safeSegments = try await store.transcripts.fetchSegments(mediaId: "m1", upToMs: 60_000)
        XCTAssertEqual(safeSegments.map(\.id), ["t1"])
        let foundByText = try await store.transcripts.searchText("良夜")
        XCTAssertEqual(foundByText.map(\.id), ["t1"])

        try await store.contentSegments.replaceSegments(mediaId: "m1", segments: [
            ContentSegment(mediaId: "m1", kind: "intro", startMs: 0, endMs: 85_000, title: "片头曲")
        ])
        let contentSegs = try await store.contentSegments.fetchSegments(mediaId: "m1")
        XCTAssertEqual(contentSegs.first?.kind, "intro")

        let vec: [Double] = [0.6, 0.8]
        try await store.embeddings.replaceEmbeddings(mediaId: "m1", items: [
            EmbeddingItem(mediaId: "m1", segmentId: "t1", text: "不要温和地走进那个良夜", vector: vec)
        ])
        let embeddings = try await store.embeddings.fetchAll()
        XCTAssertEqual(embeddings.first?.vector ?? [], vec)

        try await store.technicalProfiles.upsert(
            MediaTechnicalProfile(
                mediaId: "m1",
                container: "mkv",
                videoCodec: "hevc",
                audioCodec: "truehd",
                width: 3840,
                height: 2160,
                bitDepth: 10,
                isHdr: true,
                hdrFormat: "Dolby Vision",
                compatibilityLevel: "vlc_recommended"
            )
        )
        let profile = try await store.technicalProfiles.find(mediaId: "m1")
        XCTAssertEqual(profile?.resolutionLabel, "4K UHD")

        try await store.watchEvents.record(WatchEvent(mediaId: "m1", kind: .skippedIntro, positionMs: 85_000, durationMs: 9_000_000))
        let recentEvents = try await store.watchEvents.fetchRecent()
        XCTAssertEqual(recentEvents.count, 1)

        try await store.memoryNotes.upsertNote(key: "genre_pref", summary: "偏爱硬科幻与高码率蓝光")
        let notes = try await store.memoryNotes.fetchNotes()
        XCTAssertEqual(notes.count, 1)

        let plan = MediaAgentPlan(
            operation: .fixNaming,
            title: "文件名规范化计划",
            summary: "重命名 1 项电影",
            items: [AgentPreviewItem(mediaId: "m1", title: "Interstellar", action: "rename", beforeValue: "interstellar.2014.x265.mkv", afterValue: "Interstellar (2014).mkv")]
        )
        let run = MediaAgentRun(id: "run-1", operation: .fixNaming, status: .awaitingApproval, prompt: "/rename", plan: plan)
        try await store.agentRuns.upsert(run)
        let fetchedRun = try await store.agentRuns.findById("run-1")
        XCTAssertEqual(fetchedRun?.plan?.items.count, 1)

        let conv = try await store.conversations.createConversation(id: "conv-1", title: "片库体检")
        try await store.conversations.appendMessage(
            AgentConversationMessage(
                conversationId: conv.id,
                role: .assistant,
                content: "已完成检查",
                items: [AgentResultItem(title: "未命中海报", subtitle: "1 部电影", mediaId: "m1", badge: "warning")],
                actions: [AgentResultAction(label: "补全元数据", actionType: "sync_metadata", targetId: "m1")]
            )
        )
        let conversations = try await store.conversations.fetchConversations()
        let messages = try await store.conversations.fetchMessages(conversationId: conv.id)
        XCTAssertEqual(conversations.first?.messageCount, 1)
        XCTAssertEqual(messages.first?.actions.first?.actionType, "sync_metadata")

        let collection = SmartCollection(name: "4K 科幻臻选", query: "4k hdr scifi", mediaIds: ["m1"], isPinned: true)
        try await store.smartCollections.upsert(collection)
        let collections = try await store.smartCollections.fetchAll()
        XCTAssertEqual(collections.first?.mediaIds, ["m1"])

        await store.database.close()
    }
}
