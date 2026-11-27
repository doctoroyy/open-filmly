import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 设置页「数据迁移」、本地 AI 字幕格式化与「问 Filmly」检索的核心逻辑测试。
final class SearchMeConfigCoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("smc_core_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    private func media(_ id: String, title: String, favorite: Bool = false, type: MediaType = .movie) -> Media {
        Media(
            id: id,
            title: title,
            year: "2024",
            type: type,
            path: "/library/\(id).mkv",
            dateAdded: "2026-01-01T00:00:00.000Z",
            lastUpdated: "2026-01-01T00:00:00.000Z",
            isFavorite: favorite
        )
    }

    // MARK: - 合并式导入 / 快照导出

    func testMergeImportKeepsLocalRowsMergesFavoritesAndPrefersNewerProgress() async throws {
        // 源设备
        let sourcePath = tempDirectory.appendingPathComponent("source.db").path
        let source = try await AppDatabase.open(path: sourcePath)
        let sourceMedia = MediaRepository(appDatabase: source)
        try await sourceMedia.upsertAllMedia([
            media("shared", title: "共有（源标题）", favorite: false),
            media("remote-only", title: "仅源设备", favorite: true),
            media("show", title: "剧集", type: .tv),
        ])
        try await EpisodeRepository(appDatabase: source).upsertEpisodes([
            Episode(id: "ep1", showId: "show", seasonNumber: 1, episodeNumber: 1, title: "第一集", path: "/show/e1.mkv"),
            Episode(id: "ep2", showId: "show", seasonNumber: 1, episodeNumber: 2, title: "第二集", path: "/show/e2.mkv"),
        ])
        let sourceProgress = PlaybackProgressRepository(appDatabase: source)
        try await sourceProgress.upsertProgress(
            PlaybackProgress(mediaId: "shared", positionMs: 100_000, durationMs: 600_000, updatedAt: Date(timeIntervalSince1970: 1_000))
        )
        try await sourceProgress.upsertProgress(
            PlaybackProgress(mediaId: "remote-only", positionMs: 200_000, durationMs: 600_000, updatedAt: Date(timeIntervalSince1970: 5_000))
        )
        try await ConfigRepository(appDatabase: source).saveAppConfig(AppConfig(tmdbApiKey: "source-key", themeMode: "light"))

        // 导出快照（走 tmp → 改名流程），用快照做导入源
        let snapshotPath = tempDirectory.appendingPathComponent("export/open_filmly-backup.sqlite").path
        let exported = try await DatabaseTransferService(appDatabase: source).exportSnapshot(toPath: snapshotPath)
        XCTAssertEqual(exported.lastPathComponent, "open_filmly-backup.sqlite")
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotPath + ".tmp"))
        await source.close()

        // 目标设备
        let target = try await AppDatabase.open(path: ":memory:")
        let targetMedia = MediaRepository(appDatabase: target)
        try await targetMedia.upsertAllMedia([
            media("shared", title: "共有（本地标题）", favorite: true),
            media("local-only", title: "仅本机"),
        ])
        let targetConfig = ConfigRepository(appDatabase: target)
        try await targetConfig.saveAppConfig(AppConfig(tmdbApiKey: "local-key"))
        let targetProgress = PlaybackProgressRepository(appDatabase: target)
        // 本机这条进度比源设备新，应当保留。
        try await targetProgress.upsertProgress(
            PlaybackProgress(mediaId: "shared", positionMs: 300_000, durationMs: 600_000, updatedAt: Date(timeIntervalSince1970: 9_000))
        )

        let result = try await DatabaseTransferService(appDatabase: target).mergeImport(
            fromPath: snapshotPath,
            configRepository: targetConfig,
            progressRepository: targetProgress
        )
        XCTAssertEqual(result.mediaRows, 3)
        XCTAssertEqual(result.episodeRows, 2)
        XCTAssertGreaterThanOrEqual(result.configRows, 3)

        let all = try await targetMedia.fetchAllMedia()
        let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        XCTAssertEqual(Set(byId.keys), ["shared", "remote-only", "local-only", "show"], "合并而不是替换：本机独有条目必须保留")
        XCTAssertEqual(byId["shared"]?.title, "共有（源标题）", "同一媒体整行以导入方为准")
        XCTAssertEqual(byId["shared"]?.isFavorite, true, "收藏取两端并集")
        XCTAssertEqual(byId["remote-only"]?.isFavorite, true)

        let episodes = try await EpisodeRepository(appDatabase: target).fetchEpisodes(showId: "show")
        XCTAssertEqual(episodes.map(\.id), ["ep1", "ep2"])

        let sharedProgress = try await targetProgress.getProgress(mediaId: "shared")
        XCTAssertEqual(sharedProgress?.positionMs, 300_000, "播放进度取较新的一条（本机更新）")
        let remoteProgress = try await targetProgress.getProgress(mediaId: "remote-only")
        XCTAssertEqual(remoteProgress?.positionMs, 200_000)

        let mergedConfig = try await targetConfig.loadAppConfig()
        XCTAssertEqual(mergedConfig.tmdbApiKey, "source-key", "非进度配置以导入方为准，且缓存已失效")
        XCTAssertEqual(mergedConfig.themeMode, "light")

        // 导入的条目可被全文检索命中（FTS 同步写入）
        let hits = try await targetMedia.searchMedia(query: "仅源设备")
        XCTAssertEqual(hits.map(\.id), ["remote-only"])
        await target.close()
    }

    func testMergeImportRejectsMissingOrForeignFiles() async throws {
        let target = try await AppDatabase.open(path: ":memory:")
        let transfer = DatabaseTransferService(appDatabase: target)

        do {
            _ = try await transfer.mergeImport(fromPath: tempDirectory.appendingPathComponent("nope.sqlite").path)
            XCTFail("不存在的文件应当抛错")
        } catch let error as DatabaseTransferError {
            XCTAssertTrue(error.localizedDescription.contains("迁移文件不存在"))
        }

        let foreignPath = tempDirectory.appendingPathComponent("foreign.sqlite").path
        let foreign = try SQLiteDatabase(path: foreignPath)
        try await foreign.executeBatch("CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);")
        await foreign.close()
        do {
            _ = try await transfer.mergeImport(fromPath: foreignPath)
            XCTFail("非 Open Filmly 数据库应当抛错")
        } catch let error as DatabaseTransferError {
            XCTAssertEqual(error.localizedDescription, "所选文件不是 Open Filmly 数据库")
        }
        let count = try await MediaRepository(appDatabase: target).countMedia()
        XCTAssertEqual(count, 0)
        await target.close()
    }

    // MARK: - 本地 AI 字幕格式化

    func testSubtitleCorrectionAndRendering() throws {
        let raw = [
            LocalAiTranscriptLine(startMs: 5_000, endMs: 4_000, text: "  第二句！！！  ", language: "zh"),
            LocalAiTranscriptLine(startMs: 1_000, endMs: 2_500, text: "Hello   world..", language: "en"),
            LocalAiTranscriptLine(startMs: 3_000, endMs: 3_500, text: "   ", language: "en"),
            LocalAiTranscriptLine(startMs: -20, endMs: 900, text: "开场", language: ""),
        ]
        var lines = LocalAiSubtitleFormatter.correct(raw)
        XCTAssertEqual(lines.map(\.text), ["开场", "Hello world.", "第二句！"])
        XCTAssertEqual(lines.map(\.startMs), [0, 1_000, 5_000])
        XCTAssertEqual(lines[2].endMs, 5_001, "结束早于开始时修正为开始 + 1ms")

        let srt = LocalAiSubtitleFormatter.toSrt(lines)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:00,000 --> 00:00:00,900\n开场\n\n2\n00:00:01,000 --> 00:00:02,500\nHello world.\n\n"))
        let vtt = LocalAiSubtitleFormatter.toVtt(lines)
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:00.900\n开场\n\n"))

        lines[1].translatedText = "你好，世界。"
        XCTAssertTrue(LocalAiSubtitleFormatter.toSrt(lines, translated: true).contains("你好，世界。"))
        XCTAssertTrue(LocalAiSubtitleFormatter.toSrt(lines, translated: true).contains("开场"), "没有译文的行回退原文")
        XCTAssertFalse(LocalAiSubtitleFormatter.toSrt(lines, translated: false).contains("你好，世界。"))

        XCTAssertTrue(LocalAiSubtitleFormatter.sameLanguage("zh-CN", "zh_TW"))
        XCTAssertFalse(LocalAiSubtitleFormatter.sameLanguage("en", "zh-CN"))
        XCTAssertFalse(LocalAiSubtitleFormatter.sameLanguage("", "zh-CN"))

        let artifacts = try LocalAiSubtitleFormatter.writeArtifacts(
            lines: lines,
            assetId: "asset",
            language: "zh-CN",
            translated: true,
            directory: tempDirectory.appendingPathComponent("subtitles", isDirectory: true)
        )
        XCTAssertEqual(artifacts.map { URL(fileURLWithPath: $0).lastPathComponent }, ["asset.zh-CN.srt", "asset.zh-CN.vtt"])
        XCTAssertEqual(try String(contentsOfFile: artifacts[0], encoding: .utf8), LocalAiSubtitleFormatter.toSrt(lines, translated: true))

        let video = tempDirectory.appendingPathComponent("clip.mkv")
        try Data("x".utf8).write(to: video)
        let first = LocalAiSubtitleFormatter.assetId(forLocalFile: video.path)
        XCTAssertEqual(first.count, 64)
        XCTAssertEqual(first, LocalAiSubtitleFormatter.assetId(forLocalFile: video.path), "同一文件的资产标识稳定")
    }

    #if os(macOS)
    /// 用一个 shell 脚本充当 Worker，验证 JSON Lines 协议、进度回调、翻译与字幕写出的完整流水线。
    func testLocalWorkerPipelineWithScriptedWorker() async throws {
        let worker = tempDirectory.appendingPathComponent("fake-worker.sh")
        let script = """
        #!/bin/sh
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -E 's/.*"id":"([^"]+)".*/\\1/')
          case "$line" in
            *'"method":"transcribe"'*)
              printf '{"id":"%s","type":"progress","progress":0.5}\\n' "$id"
              printf 'not json noise\\n'
              printf '{"id":"%s","type":"result","result":{"language":"en","segments":[{"startMs":2000,"endMs":3000,"text":"Second"},{"startMs":0,"endMs":1500.4,"text":" First  line "}]}}\\n' "$id"
              ;;
            *'"method":"translate"'*)
              printf '{"id":"%s","type":"result","result":{"language":"zh-CN","texts":["第一行","第二行"]}}\\n' "$id"
              ;;
            *)
              printf '{"id":"%s","type":"error","error":{"message":"unsupported"}}\\n' "$id"
              ;;
          esac
        done
        """
        try script.write(to: worker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worker.path)

        let video = tempDirectory.appendingPathComponent("movie.mkv")
        try Data("video".utf8).write(to: video)
        let output = tempDirectory.appendingPathComponent("out", isDirectory: true)

        let progress = ProgressBox()
        let result = try await LocalAiSubtitleGenerator(workerPath: worker.path).generateSubtitles(
            forLocalFile: video.path,
            model: "tiny",
            targetLanguage: "zh-CN",
            outputDirectory: output,
            onProgress: { progress.record($0) }
        )

        XCTAssertEqual(result.sourceLanguage, "en")
        XCTAssertEqual(result.outputLanguage, "zh-CN")
        XCTAssertTrue(result.translated)
        XCTAssertFalse(result.translationFailed)
        XCTAssertEqual(result.lines.map(\.text), ["First line", "Second"], "按时间排序并清洗空白")
        XCTAssertEqual(result.lines.map(\.translatedText), ["第一行", "第二行"])
        XCTAssertEqual(result.lines.first?.endMs, 1500)
        XCTAssertEqual(progress.values, [0.5])
        XCTAssertEqual(result.artifactPaths.count, 2)
        let srt = try String(contentsOfFile: result.artifactPaths[0], encoding: .utf8)
        XCTAssertEqual(srt, "1\n00:00:00,000 --> 00:00:01,500\n第一行\n\n2\n00:00:02,000 --> 00:00:03,000\n第二行\n\n")

        // 目标语言与识别语言相同：不翻译，输出原语言字幕。
        let same = try await LocalAiSubtitleGenerator(workerPath: worker.path).generateSubtitles(
            forLocalFile: video.path,
            model: "tiny",
            targetLanguage: "en-US",
            outputDirectory: output
        )
        XCTAssertFalse(same.translated)
        XCTAssertEqual(same.outputLanguage, "en")

        // Worker 路径无效时给出可读错误。
        do {
            _ = try await LocalAiSubtitleGenerator(workerPath: "/nonexistent/worker").generateSubtitles(
                forLocalFile: video.path,
                model: "tiny",
                targetLanguage: "zh-CN"
            )
            XCTFail("无效 Worker 路径应当抛错")
        } catch let error as LocalAiWorkerError {
            XCTAssertTrue(error.message.contains("本地 Worker 不存在或不可执行"))
        }
    }
    #endif

    // MARK: - 问 Filmly 检索

    func testAskFilmlySearchMergesMetadataDialogueAndSceneHits() async throws {
        let appDb = try await AppDatabase.open(path: ":memory:")
        let store = try await IntelligenceStore.open(path: ":memory:")
        let mediaRepo = MediaRepository(appDatabase: appDb)
        try await mediaRepo.upsertAllMedia([
            Media(id: "chang-an", title: "长安三万里", year: "2023", type: .movie, path: "/m/changan.mkv", overview: "盛唐诗人的故事"),
            Media(id: "other", title: "无关影片", year: "2020", type: .movie, path: "/m/other.mkv"),
        ])
        try await store.transcripts.replaceSegments(mediaId: "other", segments: [
            TranscriptSegment(id: "t1", mediaId: "other", sequence: 0, startMs: 61_000, endMs: 64_000, text: "今夜我们在长安城门等你"),
        ])
        try await store.contentSegments.replaceSegments(mediaId: "chang-an", segments: [
            ContentSegment(id: "c1", mediaId: "chang-an", kind: "scene", startMs: 120_000, endMs: 180_000, title: "Scene 3", summary: "雨夜的长安街头"),
            ContentSegment(id: "c2", mediaId: "chang-an", kind: "intro", startMs: 0, endMs: 30_000, title: "Intro", summary: "片头"),
            // 原生索引器的写法：类型在 kind，标题为中文。
            ContentSegment(id: "c3", mediaId: "chang-an", kind: "scene", startMs: 300_000, endMs: 360_000, title: "长安三万里 · 片段 2", summary: "黄鹤楼送别"),
            ContentSegment(id: "c4", mediaId: "chang-an", kind: "credits", startMs: 900_000, endMs: 960_000, title: "片尾演职员表", summary: "可自动跳转至片尾彩蛋前"),
        ])

        let results = try await AskFilmlySearch.search("长安", mediaRepository: mediaRepo, intelligenceStore: store)
        XCTAssertEqual(results.first?.reason, "媒体库元数据匹配", "片名命中分数最高")
        XCTAssertEqual(results.first?.mediaId, "chang-an")
        XCTAssertFalse(results.first?.isScene ?? true)

        let scene = try XCTUnwrap(results.first { $0.reason == "场景分段匹配" })
        XCTAssertEqual(scene.mediaId, "chang-an")
        XCTAssertEqual(scene.startMs, 120_000)
        XCTAssertEqual(scene.snippet, "雨夜的长安街头")
        XCTAssertTrue(scene.isScene)

        let dialogue = try XCTUnwrap(results.first { $0.reason == "对白时间轴匹配" })
        XCTAssertEqual(dialogue.mediaId, "other")
        XCTAssertEqual(dialogue.startMs, 61_000)
        XCTAssertFalse(results.contains { $0.reason.hasPrefix("结构标记") }, "未命中的结构片段不应出现")

        // 中文短语按字序命中（“雨夜长安” ⊂ “雨夜的长安街头”）
        let cjk = try await AskFilmlySearch.searchContentSegments("雨夜长安", limit: 24, intelligenceStore: store)
        XCTAssertEqual(cjk.map(\.id), ["c1"])

        let structural = try await AskFilmlySearch.search("片头", mediaRepository: mediaRepo, intelligenceStore: store)
        XCTAssertEqual(structural.first?.reason, "结构标记 · Intro")

        let nativeScene = try await AskFilmlySearch.search("黄鹤楼", mediaRepository: mediaRepo, intelligenceStore: store)
        XCTAssertEqual(nativeScene.first?.reason, "场景分段匹配", "kind == scene 的中文标题片段也算场景分段")
        let nativeCredits = try await AskFilmlySearch.search("片尾彩蛋", mediaRepository: mediaRepo, intelligenceStore: store)
        XCTAssertEqual(nativeCredits.first?.reason, "结构标记 · 片尾演职员表")
        XCTAssertEqual(nativeCredits.first?.score, 3.5)

        let empty = try await AskFilmlySearch.search("   ", mediaRepository: mediaRepo, intelligenceStore: store)
        XCTAssertTrue(empty.isEmpty)
        await appDb.close()
    }
}

/// 线程安全地收集进度回调。
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    func record(_ value: Double) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
