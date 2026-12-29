import Foundation
import XCTest
@testable import OpenFilmlyCore

/// 资源库入库链路与 Flutter 版的一致性测试。
///
/// 断言移植自 Flutter 的 `tv_folder_grouping_test.dart`、`title_cleanup_test.dart`、
/// `junk_filter_test.dart`、`smb_library_import_service_test.dart`、
/// `library_scanner_service_test.dart` 与 `webdav_service_test.dart`。

private actor FakeSmbSession: SmbClientSession {
    private let directories: [String: [SmbFileEntry]]

    init(directories: [String: [SmbFileEntry]]) {
        self.directories = directories
    }

    func close() async {}

    func listShares() async throws -> [SmbFileEntry] { [] }

    func listDirectory(path: String) async throws -> [SmbFileEntry] {
        guard let entries = directories[path] else { throw SmbServiceError.fileNotFound(path) }
        return entries
    }

    func fileSize(path: String) async throws -> Int64 { 0 }

    func readRange(path: String, start: Int64, end: Int64) async throws -> Data { Data() }
}

private func smbDir(_ path: String) -> SmbFileEntry {
    SmbFileEntry(name: PathUtil.basename(path), path: path, share: "Media", isDirectory: true)
}

private func smbFile(_ path: String, size: Int64) -> SmbFileEntry {
    SmbFileEntry(name: PathUtil.basename(path), path: path, share: "Media", isDirectory: false, sizeBytes: size)
}

private struct PropfindTransport: HTTPTransport {
    let handler: @Sendable (URLRequest) -> HTTPResponseData

    func send(_ request: URLRequest) async throws -> HTTPResponseData {
        handler(request)
    }

    func stream(_ request: URLRequest) async throws -> (
        statusCode: Int, headers: [String: String], chunks: AsyncThrowingStream<Data, Error>
    ) {
        (404, [:], AsyncThrowingStream { $0.finish() })
    }
}

final class LibraryImportParityTests: XCTestCase {
    // MARK: 剧集目录分组（tv_folder_grouping_test.dart）

    func testEpisodeContainerFolderGroupsUnderShowTitle() {
        let ep10 = "/Volumes/wd/电视剧/异星灾变.第1季/S01E10/"
            + "Raised.by.Wolves.2020.S01E10.The.Beginning.1080p.HMAX.WEB-DL.DD5.1.H.264-NTG.mkv"
        let ep01 = "/Volumes/wd/电视剧/异星灾变.第1季/S01E01/"
            + "Raised.by.Wolves.2020.S01E01.Raised.by.Wolves.1080p.HMAX.WEB-DL.DD5.1.H.264-NTG.mkv"

        let e = MediaLibraryEntryFactory.fromLocalPath(ep10)
        XCTAssertEqual(e.media.type, .tv)
        XCTAssertEqual(e.episode?.seasonNumber, 1)
        XCTAssertEqual(e.episode?.episodeNumber, 10)
        XCTAssertNotEqual(e.media.title, "S01E10")
        XCTAssertTrue(e.media.title.contains("异星灾变"), e.media.title)
        XCTAssertTrue(e.media.fullPath?.hasSuffix("异星灾变.第1季") ?? false, e.media.fullPath ?? "")

        let a = MediaLibraryEntryFactory.fromLocalPath(ep01)
        XCTAssertEqual(a.media.id, e.media.id)
        XCTAssertEqual(a.media.title, e.media.title)
        // 分集 id / path 就是文件路径本身。
        XCTAssertEqual(e.episode?.id, ep10)
        XCTAssertEqual(e.episode?.path, ep10)
    }

    func testNestedSeasonAndSeasonSuffixFolders() {
        let nested = MediaLibraryEntryFactory.fromLocalPath(
            "/Volumes/wd/电视剧/良医1-2季/S01/S01E01/"
                + "The.Good.Doctor.S01E01.Burnt.Food.1080p.AMZN.WEB-DL.DD5.1.H.264-QOQ.mkv"
        )
        XCTAssertEqual(nested.media.type, .tv)
        XCTAssertEqual(nested.episode?.seasonNumber, 1)
        XCTAssertEqual(nested.episode?.episodeNumber, 1)
        XCTAssertTrue(nested.media.title.contains("良医"), nested.media.title)

        let s3 = MediaLibraryEntryFactory.fromLocalPath(
            "/Volumes/wd/电视剧/良医第3季/S03E01/"
                + "The.Good.Doctor.S03E01.Disaster.1080p.AMZN.WEB-DL.DDP5.1.H.264-TOMMY.mkv"
        )
        XCTAssertEqual(s3.episode?.seasonNumber, 3)
        XCTAssertTrue(s3.media.title.contains("良医"), s3.media.title)
        XCTAssertFalse(s3.media.title.contains("第3季"), s3.media.title)
        XCTAssertTrue(s3.media.fullPath?.hasSuffix("良医第3季") ?? false)

        let generic = MediaLibraryEntryFactory.fromLocalPath("/tv/Show.Name/S01E05/Show.Name.S01E05.Title.mkv")
        XCTAssertNotEqual(generic.media.title, "S01E05")
        XCTAssertTrue(generic.media.title.lowercased().contains("show"))
    }

    func testReleaseStyleSeasonPacksShareOneShow() {
        let pack = "/Volumes/wd/电视剧/权力的游戏1080p.Bluray.x265.10bit"
        let s01 = MediaLibraryEntryFactory.fromLocalPath(
            "\(pack)/Game.Of.Thrones.S01.1080p.Bluray.DTS.x265.10bit/"
                + "Game.of.Thrones.S01E01.Winter.is.Coming.1080p.Bluray.DTS.x265.10bit.mkv"
        )
        let s05 = MediaLibraryEntryFactory.fromLocalPath(
            "\(pack)/Game.Of.Thrones.S05.1080p.Bluray.AC3.x265.10bit/"
                + "Game.of.Thrones.S05E01.The.Wars.to.Come.1080p.Bluray.AC3.x265.10bit.mkv"
        )
        let s07 = MediaLibraryEntryFactory.fromLocalPath(
            "\(pack)/Game.Of.Thrones.S07.1080p.Bluray.AC3.x265.10bit/"
                + "Game.of.Thrones.S07E01.Dragonstone.1080p.Bluray.AC3.x265.10bit.mkv"
        )
        XCTAssertEqual(s01.media.type, .tv)
        XCTAssertTrue(s01.media.title.contains("权力的游戏"), s01.media.title)
        XCTAssertEqual(s01.media.id, s05.media.id)
        XCTAssertEqual(s05.media.id, s07.media.id)
        XCTAssertEqual(s01.media.title, s05.media.title)
        XCTAssertTrue(s01.media.fullPath?.hasSuffix("权力的游戏1080p.Bluray.x265.10bit") ?? false)
        XCTAssertEqual(s05.media.fullPath, s01.media.fullPath)
        XCTAssertEqual(s05.episode?.seasonNumber, 5)
        XCTAssertEqual(s07.episode?.seasonNumber, 7)
        XCTAssertEqual(s07.episode?.episodeNumber, 1)
    }

    func testDownloadDumpNeverBecomesShow() {
        let genius = MediaLibraryEntryFactory.fromLocalPath(
            "/Volumes/wd-downloads/aria2-downloads/"
                + "Genius.S01.1080p.AMZN.WEBRip.DDP5.1.x265-SiGMA[rartv]/"
                + "Genius.S01E02.Einstein.Chapter.Two.1080p.AMZN.WEB-DL.DD.5.1.H.265-SiGMA.mkv"
        )
        let severance = MediaLibraryEntryFactory.fromLocalPath(
            "/Volumes/wd-downloads/aria2-downloads/severance.s01e01.2160p.web.h265-glhf.mkv"
        )
        let billions = MediaLibraryEntryFactory.fromLocalPath(
            "/Volumes/wd-downloads/aria2-downloads/"
                + "Billions (2016) Season 1 S01 (1080p BluRay x265 HEVC 10bit AAC 5.1 Vyndros)/"
                + "Billions.S01E03.YumTime.1080p.10bit.BluRay.AAC5.1.HEVC-Vyndros.mkv"
        )
        XCTAssertEqual(genius.media.type, .tv)
        XCTAssertTrue(genius.media.title.lowercased().contains("genius"), genius.media.title)
        XCTAssertFalse(genius.media.title.lowercased().contains("aria2"))
        XCTAssertEqual(genius.episode?.seasonNumber, 1)
        XCTAssertEqual(genius.episode?.episodeNumber, 2)

        XCTAssertEqual(severance.media.type, .tv)
        XCTAssertTrue(severance.media.title.lowercased().contains("severance"), severance.media.title)

        XCTAssertNotEqual(genius.media.id, severance.media.id)
        XCTAssertNotEqual(severance.media.id, billions.media.id)
        XCTAssertNotEqual(genius.media.id, billions.media.id)

        XCTAssertTrue(MediaLibraryEntryFactory.isDumpOrInboxFolderName("aria2-downloads"))
        XCTAssertTrue(MediaLibraryEntryFactory.isDumpOrInboxFolderName("aria2 downloads"))
        XCTAssertTrue(MediaLibraryEntryFactory.isDumpOrInboxFolderName("btsync-data"))
        XCTAssertFalse(MediaLibraryEntryFactory.isDumpOrInboxFolderName("权力的游戏"))
    }

    // MARK: 标题清洗与垃圾过滤（title_cleanup_test.dart / junk_filter_test.dart）

    func testTitleCleanupStripsReleaseNoise() {
        let cases: [(String, String, String)] = [
            ("/m/Drishyam.2015.1080p.10bit.MNHD.FRDS.mkv", "Drishyam", "2015"),
            ("/m/Akira.1988.2160p.UHD.BluRay.HEVC.HDR10.TrueHD.Atmos.mkv", "Akira", "1988"),
            ("/m/寄生虫.2019.1080p.国语中字.mkv", "寄生虫", "2019"),
            ("/m/Dog Day Afternoon (1975).mkv", "Dog Day Afternoon", "1975"),
        ]
        for (path, title, year) in cases {
            let entry = MediaLibraryEntryFactory.fromLocalPath(path)
            XCTAssertEqual(entry.media.title, title, path)
            XCTAssertEqual(entry.media.year, year, path)
            XCTAssertEqual(entry.media.type, .movie, path)
            // 电影的 id / path / fullPath 都是文件路径本身。
            XCTAssertEqual(entry.media.id, path)
            XCTAssertEqual(entry.media.path, path)
            XCTAssertEqual(entry.media.fullPath, path)
        }
    }

    func testJunkFilter() {
        let sidecar = "/Volumes/wd/Movies/._Dune.2021.mkv"
        XCTAssertTrue(MediaLibraryEntryFactory.isVideoPath(sidecar))
        XCTAssertTrue(MediaLibraryEntryFactory.isJunkPath(sidecar))
        XCTAssertFalse(MediaLibraryEntryFactory.isImportableVideo(sidecar))
        XCTAssertTrue(MediaLibraryEntryFactory.isJunkPath("/m/Movie/sample.mkv"))
        XCTAssertTrue(MediaLibraryEntryFactory.isJunkPath("/m/Movie/Movie-sample.mkv"))
        XCTAssertTrue(MediaLibraryEntryFactory.isJunkPath("/m/@eaDir/Movie.mkv"))
        XCTAssertTrue(MediaLibraryEntryFactory.isImportableVideo("/m/Dune.2021.1080p.mkv"))
        XCTAssertFalse(MediaLibraryEntryFactory.isImportableVideo("/m/readme.txt"))
    }

    func testNumericEpisodeFilesInsideShowFolder() {
        // 中文剧集包常见的纯数字集数文件名：直接放在剧名目录下时识别为分集。
        let entry = MediaLibraryEntryFactory.fromLocalPath("/电视剧/繁花/02-夜宴.mkv")
        XCTAssertEqual(entry.media.type, .tv)
        XCTAssertEqual(entry.media.title, "繁花")
        XCTAssertEqual(entry.media.id, "tv:繁花")
        XCTAssertEqual(entry.episode?.seasonNumber, 1)
        XCTAssertEqual(entry.episode?.episodeNumber, 2)
        XCTAssertEqual(entry.episode?.title, "")

        // 课程 / 裸数字文件不应落进电影。
        let lesson = MediaLibraryEntryFactory.fromLocalPath("/Volumes/wd/downloads/01.mp4")
        XCTAssertEqual(lesson.media.type, .unknown)

        // 与 Flutter 保持一致的已知局限：数字文件名再套一层季目录时，Flutter 的
        // `_looksLikeNumericEpisodePath` 只看直接父目录，会判成「未识别」。这里刻意不改，
        // 否则同一个文件在两端会得到不同的条目 id。
        let nested = MediaLibraryEntryFactory.fromLocalPath("/电视剧/繁花/S01.第一季/02-夜宴.mkv")
        XCTAssertEqual(nested.media.type, .unknown)
        XCTAssertEqual(nested.media.id, "/电视剧/繁花/S01.第一季/02-夜宴.mkv")
    }

    // MARK: SMB / WebDAV / Emby 条目结构

    func testSmbEntryMatchesFlutterShape() throws {
        let movie = MediaLibraryEntryFactory.fromSmbFile(
            host: "nas", domain: "WORKGROUP", username: "guest",
            path: "/Media/Movies/Dune.2021.1080p.mkv", share: "Media"
        )
        XCTAssertEqual(movie.media.id, "smb://nas/Media/Movies/Dune.2021.1080p.mkv")
        XCTAssertEqual(movie.media.path, "smb://nas/Media/Movies/Dune.2021.1080p.mkv")
        XCTAssertEqual(movie.media.fullPath, "/Media/Movies/Dune.2021.1080p.mkv")
        XCTAssertEqual(movie.media.title, "Dune")
        XCTAssertEqual(movie.media.year, "2021")
        XCTAssertNil(movie.episode)

        let source = try XCTUnwrap(MediaSourceMetadata.smbSourceFor(movie.media))
        XCTAssertEqual(source.host, "nas")
        XCTAssertEqual(source.path, "/Media/Movies/Dune.2021.1080p.mkv")
        XCTAssertEqual(source.share, "Media")
        XCTAssertEqual(source.domain, "WORKGROUP")
        XCTAssertEqual(source.username, "guest")

        let show = MediaLibraryEntryFactory.fromSmbFile(
            host: "NAS", domain: "", username: "guest",
            path: "/Media/TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv", share: "Media"
        )
        XCTAssertEqual(show.media.type, .tv)
        XCTAssertEqual(show.media.title, "Breaking Bad")
        XCTAssertEqual(show.media.year, "2008")
        // `tv:smb:<base64url("nas|media")>:<slug>`
        XCTAssertEqual(show.media.id, "tv:smb:bmFzfG1lZGlh:breaking-bad")
        XCTAssertEqual(show.media.path, show.media.id)
        XCTAssertEqual(show.media.fullPath, "Media/TV/Breaking Bad (2008)")
        let episode = try XCTUnwrap(show.episode)
        XCTAssertEqual(episode.id, "smb://NAS/Media/TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv")
        XCTAssertEqual(episode.path, episode.id)
        XCTAssertEqual(episode.fullPath, "/Media/TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv")
        XCTAssertEqual(episode.showId, show.media.id)

        // 分集应能继承剧集的 SMB 来源并指向真实文件。
        let playable = MediaSourceMetadata.episodePlayableMedia(episode: episode, show: show.media)
        let playableSource = try XCTUnwrap(MediaSourceMetadata.smbSourceFor(playable))
        XCTAssertTrue(playableSource.path.hasSuffix("Breaking.Bad.S01E01.mkv"), playableSource.path)
    }

    func testWebDavAndEmbyEntriesMatchFlutterShape() throws {
        let base = "https://dav.example.com/dav"
        let movie = MediaLibraryEntryFactory.fromWebDavFile(baseUrl: base, relativePath: "/Movies/Dune.2021.mkv")
        XCTAssertEqual(movie.media.id, "webdav|https://dav.example.com/dav|/Movies/Dune.2021.mkv")
        XCTAssertEqual(movie.media.path, movie.media.id)
        XCTAssertEqual(movie.media.fullPath, "/Movies/Dune.2021.mkv")
        let dav = try XCTUnwrap(MediaSourceMetadata.webDavSourceFor(movie.media))
        XCTAssertEqual(dav.baseUrl, base)
        XCTAssertEqual(dav.path, "/Movies/Dune.2021.mkv")

        let show = MediaLibraryEntryFactory.fromWebDavFile(
            baseUrl: base,
            relativePath: "/TV/Dark/Season 1/Dark.S01E02.mkv"
        )
        XCTAssertEqual(show.media.type, .tv)
        XCTAssertEqual(show.media.title, "Dark")
        XCTAssertTrue(show.media.id.hasPrefix("tv:webdav:"), show.media.id)
        XCTAssertEqual(show.media.fullPath, "TV/Dark")
        XCTAssertEqual(MediaSourceMetadata.webDavSourceFor(show.media)?.path, "/TV/Dark")
        XCTAssertEqual(show.episode?.id, "webdav|https://dav.example.com/dav|/TV/Dark/Season 1/Dark.S01E02.mkv")
        XCTAssertEqual(show.episode?.fullPath, "/TV/Dark/Season 1/Dark.S01E02.mkv")

        let emby = MediaLibraryEntryFactory.fromEmbyMovieOrShow(
            baseUrl: "http://192.168.1.10:8096",
            itemId: "item-9",
            title: "奥本海默",
            year: "2023",
            isSeries: false,
            posterUrl: "http://192.168.1.10:8096/Items/item-9/Images/Primary",
            overview: "简介"
        )
        XCTAssertEqual(emby.id, "emby|http://192.168.1.10:8096|item-9")
        XCTAssertEqual(emby.path, emby.id)
        XCTAssertEqual(emby.fullPath, "item-9")
        let embySource = try XCTUnwrap(MediaSourceMetadata.embySourceFor(emby))
        XCTAssertEqual(embySource.itemId, "item-9")
        XCTAssertEqual(embySource.baseUrl, "http://192.168.1.10:8096")

        let ep = MediaLibraryEntryFactory.fromEmbyEpisode(
            showId: "emby|b|s", itemId: "ep-1", seasonNumber: 2, episodeNumber: 3, title: "第三集"
        )
        XCTAssertEqual(ep.id, "emby-ep|ep-1")
        XCTAssertEqual(ep.path, "ep-1")
        XCTAssertEqual(ep.fullPath, "ep-1")
    }

    // MARK: SMB 目录导入（smb_library_import_service_test.dart）

    private func makeSmb(_ directories: [String: [SmbFileEntry]]) async throws -> SmbService {
        let service = SmbService(sessionFactory: { _ in FakeSmbSession(directories: directories) })
        try await service.connect(SmbConfig(host: "nas", username: "guest"))
        return service
    }

    func testSmbImportRecursesAndWritesFlutterShapedRows() async throws {
        let db = try await AppDatabase.open()
        let repo = MediaRepository(appDatabase: db)
        let episodeRepo = EpisodeRepository(appDatabase: db)
        let smb = try await makeSmb([
            "/Media": [smbDir("/Media/Movies"), smbDir("/Media/TV")],
            "/Media/Movies": [
                smbFile("/Media/Movies/Dune.2021.1080p.mkv", size: 2048),
                smbFile("/Media/Movies/notes.txt", size: 128),
                smbFile("/Media/Movies/._Dune.2021.1080p.mkv", size: 4),
            ],
            "/Media/TV": [smbDir("/Media/TV/Breaking Bad (2008)")],
            "/Media/TV/Breaking Bad (2008)": [smbDir("/Media/TV/Breaking Bad (2008)/Season 01")],
            "/Media/TV/Breaking Bad (2008)/Season 01": [
                smbFile("/Media/TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv", size: 4096),
            ],
        ])
        let importer = SmbLibraryImportService(smb: smb, mediaRepository: repo, episodeRepository: episodeRepo)

        let result = try await importer.importFolder("/Media")
        XCTAssertEqual(result.rootPath, "/Media")
        XCTAssertEqual(result.scannedFiles, 2)
        XCTAssertEqual(result.importedItems, 2)
        XCTAssertEqual(result.movieCount, 1)
        XCTAssertEqual(result.tvCount, 1)
        XCTAssertEqual(result.episodeCount, 1)

        let all = try await repo.fetchAllMedia()
        let movies = all.filter { $0.type == .movie }
        XCTAssertEqual(movies.count, 1)
        XCTAssertEqual(movies.first?.title, "Dune")
        XCTAssertEqual(movies.first?.year, "2021")
        XCTAssertEqual(movies.first?.path, "smb://nas/Media/Movies/Dune.2021.1080p.mkv")
        XCTAssertEqual(
            movies.first.flatMap(MediaSourceMetadata.smbSourceFor)?.path,
            "/Media/Movies/Dune.2021.1080p.mkv"
        )

        let shows = all.filter { $0.type == .tv }
        XCTAssertEqual(shows.count, 1)
        XCTAssertEqual(shows.first?.title, "Breaking Bad")
        XCTAssertEqual(shows.first?.year, "2008")
        let episodes = try await episodeRepo.fetchEpisodes(showId: shows[0].id)
        XCTAssertEqual(episodes.count, 1)

        // 重复导入不产生重复条目，也不覆盖已匹配的 TMDB 元数据。
        var curated = movies[0]
        curated.title = "沙丘"
        curated.posterPath = "https://image.tmdb.org/t/p/w500/x.jpg"
        curated.detailsJson = #"{"tmdbId":438631,"source":{"kind":"smb","host":"nas","path":"/Media/Movies/Dune.2021.1080p.mkv","share":"Media","domain":"","username":"guest"}}"#
        try await repo.upsertMedia(curated)
        try await repo.setFavorite(id: curated.id, isFavorite: true)
        _ = try await importer.importFolder("/Media")
        let after = try await repo.findById(curated.id)
        XCTAssertEqual(after?.title, "沙丘")
        XCTAssertEqual(after?.posterPath, "https://image.tmdb.org/t/p/w500/x.jpg")
        XCTAssertEqual(after?.tmdbId, 438631)
        XCTAssertEqual(after?.isFavorite, true)
        let count = try await repo.countMedia()
        XCTAssertEqual(count, 2)
        await db.close()
    }

    func testSmbImportRequiresConnection() async throws {
        let db = try await AppDatabase.open()
        let importer = SmbLibraryImportService(
            smb: SmbService(sessionFactory: { _ in FakeSmbSession(directories: [:]) }),
            mediaRepository: MediaRepository(appDatabase: db)
        )
        do {
            _ = try await importer.importFolder("/Media")
            XCTFail("未连接时应抛错")
        } catch {
            XCTAssertTrue(error is LibraryImportError)
        }
        await db.close()
    }

    func testSmbImportMergesSeasonFoldersIntoOneShow() async throws {
        let db = try await AppDatabase.open()
        let repo = MediaRepository(appDatabase: db)
        let episodeRepo = EpisodeRepository(appDatabase: db)
        let smb = try await makeSmb([
            "/Media": [smbDir("/Media/Dark 第一季"), smbDir("/Media/Dark 第二季")],
            "/Media/Dark 第一季": [smbFile("/Media/Dark 第一季/Dark.S01E01.mkv", size: 4096)],
            "/Media/Dark 第二季": [smbFile("/Media/Dark 第二季/Dark.S02E01.mkv", size: 4096)],
        ])

        // 旧版按路径建的剧集行，应被合并进新的逻辑剧集。
        try await repo.upsertMedia(
            Media(
                id: "smb://nas/Media/Dark 第一季",
                title: "Dark",
                type: .tv,
                path: "smb://nas/Media/Dark 第一季",
                detailsJson: #"{"source":{"kind":"smb","host":"nas","share":"Media","path":"/Media/Dark 第一季"}}"#
            )
        )
        try await episodeRepo.upsertEpisode(
            Episode(
                id: "legacy-s01e01",
                showId: "smb://nas/Media/Dark 第一季",
                seasonNumber: 1,
                episodeNumber: 1,
                path: "/Media/Dark 第一季/Dark.S01E01.mkv"
            )
        )

        let importer = SmbLibraryImportService(smb: smb, mediaRepository: repo, episodeRepository: episodeRepo)
        _ = try await importer.importFolder("/Media")

        let shows = try await repo.fetchAllMedia().filter { $0.type == .tv }
        XCTAssertEqual(shows.count, 1)
        let episodes = try await episodeRepo.fetchEpisodes(showId: shows[0].id)
        XCTAssertEqual(Set(episodes.map(\.seasonNumber)), [1, 2])
        let legacy = try await repo.findById("smb://nas/Media/Dark 第一季")
        XCTAssertNil(legacy)
        await db.close()
    }

    // MARK: 本地扫描（library_scanner_service_test.dart）

    func testLocalScannerMatchesFlutterCountsAndIds() async throws {
        // 年份提取会考虑扫描根目录本身的名称，使用不含随机数字的根目录，避免 UUID 导致偶发失败。
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_parity_\(UUID().uuidString)")
        let root = base.appendingPathComponent("Library")
        defer { try? FileManager.default.removeItem(at: base) }
        func createFile(_ relative: String) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
        }
        try createFile("Movies/The.Matrix.1999.1080p.mkv")
        try createFile("TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv")
        try createFile("Movies/readme.txt")

        let db = try await AppDatabase.open()
        let repo = MediaRepository(appDatabase: db)
        let episodeRepo = EpisodeRepository(appDatabase: db)
        let scanner = LibraryScannerService(mediaRepository: repo, episodeRepository: episodeRepo)

        let result = try await scanner.scanFolders([root.path])
        XCTAssertEqual(result.scannedFiles, 2)
        XCTAssertEqual(result.importedItems, 2)
        XCTAssertEqual(result.movieCount, 1)
        XCTAssertEqual(result.tvCount, 1)
        XCTAssertEqual(result.missingFolders, 0)

        let all = try await repo.fetchAllMedia()
        let movie = try XCTUnwrap(all.first { $0.type == .movie })
        XCTAssertEqual(movie.title, "The Matrix")
        XCTAssertEqual(movie.year, "1999")
        XCTAssertTrue(movie.id.hasSuffix("Movies/The.Matrix.1999.1080p.mkv"), movie.id)
        XCTAssertEqual(movie.fullPath, movie.id)

        let show = try XCTUnwrap(all.first { $0.type == .tv })
        XCTAssertEqual(show.title, "Breaking Bad")
        XCTAssertEqual(show.year, "2008")
        XCTAssertEqual(show.id, "tv:breaking-bad")
        XCTAssertTrue(show.path.hasSuffix("TV/Breaking Bad (2008)"), show.path)

        let missing = try await scanner.scanFolders([root.appendingPathComponent("nope").path])
        XCTAssertEqual(missing.scannedFiles, 0)
        XCTAssertEqual(missing.missingFolders, 1)
        await db.close()
    }

    /// 回归：扫描根目录之上的祖先路径里出现 `19xx/20xx`（iOS 沙盒容器 UUID、备份目录名等）
    /// 不应被当成影片年份——曾导致上面的用例在临时目录 UUID 含年份数字时偶发失败。
    func testLocalYearIgnoresDigitsAboveLibraryRoot() async throws {
        // 纯函数层：祖先目录含 2019，文件名含 1999。
        let ancestorNoise = "/var/containers/AB2019CD-2020-1987-1999-000020010000/Documents/Library"
        let moviePath = "\(ancestorNoise)/Movies/The.Matrix.1999.1080p.mkv"
        XCTAssertEqual(MediaLibraryEntryFactory.fromLocalPath(moviePath, libraryRoot: ancestorNoise).media.year, "1999")
        // 根目录带尾斜杠同样生效。
        XCTAssertEqual(MediaLibraryEntryFactory.fromLocalPath(moviePath, libraryRoot: ancestorNoise + "/").media.year, "1999")
        // 文件名与根内目录都没有年份时，不再从祖先路径里捡一个错的。
        let noYear = "\(ancestorNoise)/Movies/Inception.mkv"
        XCTAssertEqual(MediaLibraryEntryFactory.fromLocalPath(noYear, libraryRoot: ancestorNoise).media.year, "")
        // 根目录自身的名字仍参与提取（用户直接把「片名 (年份)」目录加为媒体库）。
        let rootWithYear = "/Volumes/2001backup/Inception (2010)"
        XCTAssertEqual(
            MediaLibraryEntryFactory.fromLocalPath("\(rootWithYear)/Inception.mkv", libraryRoot: rootWithYear).media.year,
            "2010"
        )
        // 不传根目录或文件不在根目录下时，保持与 Flutter 相同的整条路径首个匹配。
        XCTAssertEqual(MediaLibraryEntryFactory.fromLocalPath(moviePath).media.year, "2019")
        XCTAssertEqual(MediaLibraryEntryFactory.fromLocalPath(moviePath, libraryRoot: "/elsewhere").media.year, "2019")

        // 扫描器层：真实目录树，祖先目录名里放一个会抢先匹配的年份。
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("filmly_yearscope_2031_\(UUID().uuidString)")
        let root = base.appendingPathComponent("Library")
        defer { try? FileManager.default.removeItem(at: base) }
        func createFile(_ relative: String) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
        }
        try createFile("Movies/The.Matrix.1999.1080p.mkv")
        try createFile("TV/Breaking Bad (2008)/Season 01/Breaking.Bad.S01E01.mkv")

        let db = try await AppDatabase.open()
        let repo = MediaRepository(appDatabase: db)
        let scanner = LibraryScannerService(mediaRepository: repo, episodeRepository: EpisodeRepository(appDatabase: db))
        _ = try await scanner.scanFolders([root.path])
        let all = try await repo.fetchAllMedia()
        XCTAssertEqual(all.first { $0.type == .movie }?.year, "1999")
        XCTAssertEqual(all.first { $0.type == .tv }?.year, "2008")
        await db.close()
    }

    // MARK: WebDAV（webdav_service_test.dart + 相对路径浏览）

    func testWebDavBuildFileUrl() {
        XCTAssertEqual(
            WebDavService.buildFileUrl(baseUrl: "https://dav.example.com/dav", relativePath: "/Movies/Dune 2021.mkv"),
            "https://dav.example.com/dav/Movies/Dune%202021.mkv"
        )
        XCTAssertEqual(
            WebDavService.buildFileUrl(baseUrl: "https://dav.example.com/dav/", relativePath: "/电影/沙丘.mkv"),
            "https://dav.example.com/dav/%E7%94%B5%E5%BD%B1/%E6%B2%99%E4%B8%98.mkv"
        )
        XCTAssertEqual(
            WebDavService.buildFileUrl(baseUrl: "dav.example.com", relativePath: "/a.mkv"),
            "https://dav.example.com/a.mkv"
        )
    }

    func testWebDavListDirReturnsBaseRelativePathsAndImportUsesThem() async throws {
        // 根地址自带 `/dav` 前缀：服务器返回的 href 是绝对路径，浏览与导入必须换算成相对根地址的路径。
        let transport = PropfindTransport { request in
            let path = request.url?.path ?? ""
            let body: String
            switch path {
            case "/dav", "/dav/":
                body = """
                <?xml version="1.0" encoding="utf-8"?>
                <D:multistatus xmlns:D="DAV:">
                  <D:response><D:href>/dav/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
                  <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
                </D:multistatus>
                """
            case "/dav/电影", "/dav/电影/":
                body = """
                <?xml version="1.0" encoding="utf-8"?>
                <D:multistatus xmlns:D="DAV:">
                  <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
                  <D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/Dune.2021.mkv</D:href><D:propstat><D:prop><D:getcontentlength>1024</D:getcontentlength><D:resourcetype/></D:prop></D:propstat></D:response>
                </D:multistatus>
                """
            default:
                return HTTPResponseData(statusCode: 404)
            }
            return HTTPResponseData(statusCode: 207, body: Data(body.utf8))
        }
        let dav = WebDavService(
            config: WebDavConfig(baseUrl: "https://nas.local/dav", username: "u", password: "p"),
            transport: transport
        )

        let rootEntries = try await dav.listDir("/")
        XCTAssertEqual(rootEntries.map(\.path), ["/电影/"])
        XCTAssertEqual(rootEntries.first?.name, "电影")
        XCTAssertEqual(rootEntries.first?.isDirectory, true)

        let children = try await dav.listDir("/电影/")
        XCTAssertEqual(children.map(\.path), ["/电影/Dune.2021.mkv"])
        XCTAssertEqual(dav.fileUrl("/电影/Dune.2021.mkv"), "https://nas.local/dav/%E7%94%B5%E5%BD%B1/Dune.2021.mkv")

        let db = try await AppDatabase.open()
        let repo = MediaRepository(appDatabase: db)
        let importer = WebDavLibraryImportService(
            dav: dav,
            mediaRepository: repo,
            episodeRepository: EpisodeRepository(appDatabase: db)
        )
        let result = try await importer.importFolder("/")
        XCTAssertEqual(result.scannedFiles, 1)
        XCTAssertEqual(result.movieCount, 1)
        let imported = try await repo.fetchAllMedia()
        XCTAssertEqual(imported.first?.id, "webdav|https://nas.local/dav|/电影/Dune.2021.mkv")
        XCTAssertEqual(imported.first?.title, "Dune")
        XCTAssertEqual(
            imported.first.flatMap(MediaSourceMetadata.webDavSourceFor)?.path,
            "/电影/Dune.2021.mkv"
        )
        await db.close()
    }
}
