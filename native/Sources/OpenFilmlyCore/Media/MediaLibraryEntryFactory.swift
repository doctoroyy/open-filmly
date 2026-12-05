import Foundation

/// 单个视频文件的入库解析结果：独立电影 [Media]，或剧集父条目 [Media] + 所属 [Episode]。
///
/// 1:1 对应 Flutter `LibraryEntry`（`media_library_entry_factory.dart`）。
public struct LibraryEntry: Sendable {
    public let media: Media
    public let episode: Episode?

    public init(media: Media, episode: Episode? = nil) {
        self.media = media
        self.episode = episode
    }

    public var hasEpisode: Bool { episode != nil }
}

/// 把本地 / SMB / WebDAV / Emby 文件转换为媒体库条目的统一工厂。
///
/// 逐行移植自 Flutter `MediaLibraryEntryFactory`：条目 `id`、`path`、`fullPath`、
/// `detailsJson["source"]` 结构、剧集拆分与标题清洗规则都必须与 Flutter 版保持一致，
/// 这样旧版数据库迁移过来的条目与原生重新扫描出的条目才会落在同一条记录上，
/// 播放器也才能按同一套字段解析片源。
public enum MediaLibraryEntryFactory {
    // MARK: - 常量与正则

    public static let videoExtensions: Set<String> = [
        ".mkv", ".mp4", ".avi", ".mov", ".wmv", ".flv", ".webm", ".m4v",
        ".mpg", ".mpeg", ".ts", ".m2ts", ".rmvb", ".rm", ".vob", ".iso",
    ]

    /// Dart 正则的 `\b` 只按 ASCII 单词字符判定边界（中文不算单词字符），
    /// 而 ICU 的 `\b` 会把 CJK 当作单词字符，所以这里显式用环视模拟 ASCII 边界。
    private static let wb = "(?<![A-Za-z0-9_])"
    private static let we = "(?![A-Za-z0-9_])"

    private static func regex(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // 所有模式都是编译期常量，构造失败属于编程错误。
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static let episodePattern = regex("\(wb)S(\\d{1,2})E(\\d{1,2})\(we)", caseInsensitive: true)

    /// 纯数字集数文件名（`09.mkv`、`01-长安红茶.mkv`），仅当所在目录像真实剧集目录时才当作分集。
    private static let numericEpisodePattern = regex(
        #"^(?:ep(?:isode)?[ ._-]*)?(\d{1,3})(?:[ ._-].*)?$"#,
        caseInsensitive: true
    )

    /// 纯季目录：`S01.第一季`、`S02 第二季`、`第一季`、`Season 1`、`S01`。
    private static let seasonPattern = regex(
        #"^(?:season\s*\d+|s\d{1,2}(?:\s*[.\-_\s]\s*第[一二三四五六七八九十百\d]+季)?|第[一二三四五六七八九十百\d]+季)$"#,
        caseInsensitive: true
    )

    private static let seasonOnlyTitlePattern = regex(
        #"^(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$"#,
        caseInsensitive: true
    )

    /// 发布组风格的整季包目录：`Game.Of.Thrones.S05.1080p.Bluray.AC3.x265.10bit`。
    private static let releaseStyleSeasonFolderPattern = regex(
        #"[\s._\-]s\d{1,2}(?!\s*e\s*\d)[\s._\-].*(?:\d{3,4}p|4k|uhd|bluray|blu-ray|web-?dl|webrip|hdtv|remux|x26[45]|h\.?26[45]|hevc|avc|dts|ac3|eac3|aac|truehd|atmos|10bit|8bit|bdrip|brrip)"#,
        caseInsensitive: true
    )

    /// 媒体库根目录 / 类型目录 / 挂载点名称，永远不能当作剧名。
    private static let libraryRootNamePattern = regex(
        #"^(?:电视剧|电影|动漫|综艺|纪录片|剧集|影视|动画片|tv|tvs|shows?|series|movies?|films?|anime|media|videos?|娱乐|volumes?|mnt|mount|shares?|nas|disk\d*|drive|users|home|var|private|data|wd|wd-?downloads?|btsync|samba|smb)$"#,
        caseInsensitive: true
    )

    /// 下载目录 / 收件箱目录。
    private static let dumpOrInboxFolderPattern = regex(
        #"^(?:aria2(?:downloads?)?|downloads?|download|downloading|incomplete|complete|completed|incoming|inbox|torrent|torrents|btsync(?:data)?|transmission|qbittorrent|rtorrent|deluge|nzb|usenet|临时|下载|下载中|已完成|未完成|种子)$"#,
        caseInsensitive: true
    )

    /// 单集容器目录（`…/异星灾变.第1季/S01E10/file.mkv`）。
    private static let episodeFolderPattern = regex(#"^s\d{1,2}e\d{1,2}$"#, caseInsensitive: true)

    /// 文件名中 `SxxExx` 之前的剧名前缀。
    private static let showTitleFromFilenamePattern = regex(
        #"^(.+?)\s*[.\s_\-]S\d{1,2}E\d{1,2}"#,
        caseInsensitive: true
    )

    private static let yearPattern = regex(#"(19|20)\d{2}"#)

    /// 发布名噪声：分辨率、片源、编码、音轨、HDR 标签与常见压制组。
    private static let cleanupPattern = regex(
        "\(wb)(2160p|1080p|720p|480p|4k|uhd|bluray|blu-ray|brrip|bdrip|dvdrip|"
            + #"webrip|web-dl|webdl|web|hdtv|remux|encode|"#
            + #"x264|x265|h264|h265|h\.264|h\.265|hevc|avc|av1|10bit|8bit|"#
            + #"aac|aac2\.0|ddp?5\.1|dd5\.1|eac3|ac3|dts|dts-hd|truehd|flac|atmos|ma|"#
            + #"\d+audios?|"#
            + #"hdr|hdr10|hdr10\+|dovi|dv|sdr|60fps|hq|"#
            + #"proper|repack|extended|unrated|imax|remastered|"#
            + #"dc|director'?s\.?cut|theatrical|criterion|"#
            + "mnhd|frds|cmct|wiki|chd|hds|tlf|sparks|rarbg|yts|yify|fgt)\(we)",
        caseInsensitive: true
    )

    private static let cjkCleanupPattern = regex("(国语|粤语|中字|双语|简繁|内封|内嵌|特效字幕)")

    private static let nonEntertainmentPattern = regex(
        #"课件|教程|教育|大师课|源码|前端|后端|小程序|编程|有声书|听书|"#
            + #"渡一|慕课|ubuntu|windows\.iso|\.iso"# + we + #"|/sample|/trailer|"#
            + "\(wb)css3?\(we)|\(wb)html5?\(we)|\(wb)vue\(we)|\(wb)react\(we)|\(wb)javascript\(we)",
        caseInsensitive: true
    )

    private static let seasonPackFolderPattern = regex(
        #"(?:\d+\s*[-~到至]\s*\d+\s*季|全[一二三四五六七八九十百\d]+\s*季|第[一二三四五六七八九十百\d]+季)"#,
        caseInsensitive: true
    )

    private static let numericSeasonInPathPattern = regex(
        #"(?:^|[^a-z0-9])s(\d{1,2})(?:$|[^a-z0-9e])|season\s*(\d+)|第(\d+)季"#,
        caseInsensitive: true
    )
    private static let chineseSeasonInPathPattern = regex("第([一二三四五六七八九十百]+)季")

    private static let leftoverSeasonTokenPattern = regex(
        #"(?:^|[\s._\-])(?:s\d{1,2}|season\s*\d+|第[一二三四五六七八九十百\d]+季)$"#,
        caseInsensitive: true
    )
    private static let digitsOnlyPattern = regex(#"^[\d\s.\-_]+$"#)
    private static let latinOrCjkPattern = regex(#"[A-Za-z\u4e00-\u9fff]"#)

    private static let trailingYearPattern = regex(#"[\s._\-]*[\(\[]?\s*(?:19|20)\d{2}\s*[\)\]]?\s*$"#)
    private static let seasonRangePattern = regex(#"\s*\d+\s*[-~到至]\s*\d+\s*季\s*$"#)
    private static let seasonDigitsPattern = regex(#"\s*[\d\-~]+季\s*$"#)
    private static let allSeasonsPattern = regex(#"\s*全[一二三四五六七八九十百\d]+\s*季\s*$"#)
    private static let embeddedSeasonPattern = regex(
        #"[\s._\-]+(第[一二三四五六七八九十百\d]+季|season\s*\d+|s\d{1,2}(?!\s*e\s*\d))(?=[\s._\-]*(?:\d{3,4}p|4k|uhd|bluray|blu-ray|web-?dl|webrip|hdtv|remux|encode|x26[45]|h\.?26[45]|hevc|avc|dts|ac3|eac3|aac|truehd|atmos|10bit|8bit|bdrip|brrip|proper|repack|extended|$))"#,
        caseInsensitive: true
    )
    private static let trailingSeasonPattern = regex(
        #"[\s._\-]*(第[一二三四五六七八九十百\d]+季|season\s*\d+|s\d{1,2}(?!\s*e\s*\d))\s*$"#,
        caseInsensitive: true
    )
    private static let leadingSeasonPattern = regex(#"^s\d{1,2}[\s._\-]+"#, caseInsensitive: true)

    private static let dotsUnderscoresPattern = regex(#"[._]+"#)
    private static let bareSeasonTokenPattern = regex(
        "\(wb)(?:s\\d{1,2}|season\\s*\\d+)\(we)",
        caseInsensitive: true
    )
    private static let chineseSeasonTokenPattern = regex("第[一二三四五六七八九十百\\d]+季")
    private static let bracketsPattern = regex(#"[\(\)\[\]-]"#)
    private static let whitespacePattern = regex(#"\s+"#)
    private static let separatorsPattern = regex(#"[._\-]+"#)
    private static let compactSeparatorsPattern = regex(#"[\s._\-]+"#)
    private static let slugNonWordPattern = regex(#"[^\u4e00-\u9fff\u3400-\u4dbfa-z0-9]+"#)
    private static let slugDashesPattern = regex("-+")
    private static let slugEdgeDashPattern = regex("^-|-$")

    // MARK: - 文件过滤

    /// 发布名噪声仍残留在标题里（供启动清洗流程判断是否需要重新命名）。
    public static func titleLooksDirty(_ title: String) -> Bool {
        hasMatch(cleanupPattern, title) || hasMatch(cjkCleanupPattern, title)
    }

    public static func isVideoPath(_ filePath: String) -> Bool {
        videoExtensions.contains(PathUtil.extension(filePath).lowercased())
    }

    /// 看起来像视频、实际是系统垃圾 / 元数据的文件：macOS AppleDouble（`._foo.mkv`）、
    /// 点文件、样片、回收站。
    public static func isJunkPath(_ filePath: String) -> Bool {
        let name = PathUtil.basename(filePath)
        if name.hasPrefix("._") || name.hasPrefix(".") { return true }
        let lower = filePath.lowercased()
        if lower.contains("/.trash") || lower.contains("/$recycle.bin") || lower.contains("/@eadir") {
            return true
        }
        let base = PathUtil.basenameWithoutExtension(name).lowercased()
        if base == "sample" || base.hasSuffix("-sample") || base.hasSuffix(".sample") || base == "trailer" {
            return true
        }
        return false
    }

    /// 值得入库的路径：真实视频且不是系统垃圾文件。
    public static func isImportableVideo(_ filePath: String) -> Bool {
        isVideoPath(filePath) && !isJunkPath(filePath)
    }

    // MARK: - 本地文件

    /// - Parameter libraryRoot: 扫描根目录。传入后年份只从「根目录名 + 根内相对路径」里提取，
    ///   避免根目录之上的祖先路径（如 iOS 沙盒容器 UUID、`/Users/x/Backup2019/`）里碰巧出现的
    ///   `19xx/20xx` 数字被误当成影片年份。Flutter 原实现对整条绝对路径取首个匹配，存在该缺陷。
    public static func fromLocalPath(_ filePath: String, libraryRoot: String? = nil) -> LibraryEntry {
        let normalized = PathUtil.normalize(filePath)
        let logical = logicalPath(normalized)
        let basename = PathUtil.basenameWithoutExtension(normalized)
        let type = detectType(logical, basename)
        let title = titleFor(type, logical, basename)
        let year = extractYear(yearScope(logical, libraryRoot: libraryRoot))

        if type == .tv {
            let showId = tvShowId(title)
            let showDir = tvShowDirectory(normalized)
            let media = Media(
                id: showId,
                title: title,
                year: year,
                type: .tv,
                path: showDir,
                fullPath: showDir
            )
            let episode = parseEpisode(
                id: normalized,
                showId: showId,
                logicalPath: logical,
                basename: basename,
                filePath: normalized,
                fullPath: normalized
            )
            return LibraryEntry(media: media, episode: episode)
        }

        let media = Media(
            id: normalized,
            title: title,
            year: year,
            type: type,
            path: normalized,
            fullPath: normalized
        )
        return LibraryEntry(media: media)
    }

    // MARK: - SMB

    /// [path] 是包含共享名的服务器路径（`/share/dir/file.mkv`），[share] 是共享名。
    public static func fromSmbFile(
        host: String,
        domain: String,
        username: String,
        path filePath: String,
        share: String
    ) -> LibraryEntry {
        let logical = logicalPath(filePath)
        let basename = PathUtil.basenameWithoutExtension(filePath)
        let type = detectType(logical, basename)
        let title = titleFor(type, logical, basename)
        let year = extractYear(logical)
        let smbUri = "smb://\(host)\(ensureLeadingSlash(filePath))"

        if type == .tv {
            let showId = sourceScopedTvShowId(
                kind: "smb",
                sourceScope: "\(host.lowercased())|\(share.lowercased())",
                title: title
            )
            let showDir = tvShowDirectoryFromPath(logical)
            let media = Media(
                id: showId,
                title: title,
                year: year,
                type: .tv,
                path: showId,
                fullPath: showDir,
                detailsJson: encodeJson([
                    "source": [
                        "kind": "smb",
                        "host": host,
                        "path": showDir,
                        "share": share,
                        "domain": domain,
                        "username": username,
                    ],
                ])
            )
            let episode = parseEpisode(
                id: smbUri,
                showId: showId,
                logicalPath: logical,
                basename: basename,
                filePath: smbUri,
                fullPath: filePath
            )
            return LibraryEntry(media: media, episode: episode)
        }

        let media = Media(
            id: smbUri,
            title: title,
            year: year,
            type: type,
            path: smbUri,
            fullPath: filePath,
            detailsJson: encodeJson([
                "source": [
                    "kind": "smb",
                    "host": host,
                    "path": filePath,
                    "share": share,
                    "domain": domain,
                    "username": username,
                ],
            ])
        )
        return LibraryEntry(media: media)
    }

    public static func fromSmbFile(config: SmbConfig, file: SmbFileEntry) -> LibraryEntry {
        fromSmbFile(
            host: config.host,
            domain: config.domain,
            username: config.username,
            path: file.path,
            share: file.share
        )
    }

    // MARK: - WebDAV

    /// [relativePath] 是相对 WebDAV 根地址的服务器路径（`/Movies/Dune.2021.mkv`）。
    public static func fromWebDavFile(baseUrl: String, relativePath: String) -> LibraryEntry {
        let logical = logicalPath(relativePath)
        let basename = PathUtil.basenameWithoutExtension(relativePath)
        let type = detectType(logical, basename)
        let title = titleFor(type, logical, basename)
        let year = extractYear(logical)
        let id = webDavId(baseUrl: baseUrl, relativePath: relativePath)

        if type == .tv {
            let showDir = tvShowDirectoryFromPath(logical)
            let showId = sourceScopedTvShowId(
                kind: "webdav",
                sourceScope: baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                title: title
            )
            let media = Media(
                id: showId,
                title: title,
                year: year,
                type: .tv,
                path: showId,
                fullPath: showDir,
                detailsJson: encodeJson([
                    "source": ["kind": "webdav", "base": baseUrl, "path": "/\(showDir)"],
                ])
            )
            let episode = parseEpisode(
                id: id,
                showId: showId,
                logicalPath: logical,
                basename: basename,
                filePath: id,
                fullPath: relativePath
            )
            return LibraryEntry(media: media, episode: episode)
        }

        let media = Media(
            id: id,
            title: title,
            year: year,
            type: type,
            path: id,
            fullPath: relativePath,
            detailsJson: encodeJson([
                "source": ["kind": "webdav", "base": baseUrl, "path": relativePath],
            ])
        )
        return LibraryEntry(media: media)
    }

    public static func webDavId(baseUrl: String, relativePath: String) -> String {
        "webdav|\(baseUrl)|\(relativePath)"
    }

    // MARK: - OpenList

    /// [relativePath] 是相对 OpenList 根地址的服务器路径（`/Movies/Dune.2021.mkv`）。
    public static func fromOpenListFile(baseUrl: String, relativePath: String) -> LibraryEntry {
        let logical = logicalPath(relativePath)
        let basename = PathUtil.basenameWithoutExtension(relativePath)
        let type = detectType(logical, basename)
        let title = titleFor(type, logical, basename)
        let year = extractYear(logical)
        let id = openListId(baseUrl: baseUrl, relativePath: relativePath)

        if type == .tv {
            let showDir = tvShowDirectoryFromPath(logical)
            let showId = sourceScopedTvShowId(
                kind: "openlist",
                sourceScope: baseUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                title: title
            )
            let media = Media(
                id: showId,
                title: title,
                year: year,
                type: .tv,
                path: showId,
                fullPath: showDir,
                detailsJson: encodeJson([
                    "source": ["kind": "openlist", "base": baseUrl, "path": "/\(showDir)"],
                ])
            )
            let episode = parseEpisode(
                id: id,
                showId: showId,
                logicalPath: logical,
                basename: basename,
                filePath: id,
                fullPath: relativePath
            )
            return LibraryEntry(media: media, episode: episode)
        }

        let media = Media(
            id: id,
            title: title,
            year: year,
            type: type,
            path: id,
            fullPath: relativePath,
            detailsJson: encodeJson([
                "source": ["kind": "openlist", "base": baseUrl, "path": relativePath],
            ])
        )
        return LibraryEntry(media: media)
    }

    public static func openListId(baseUrl: String, relativePath: String) -> String {
        let cleanBase = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return "openlist|\(cleanBase)|\(relativePath)"
    }

    // MARK: - Emby / Jellyfin

    public static func fromEmbyMovieOrShow(
        baseUrl: String,
        itemId: String,
        title: String,
        year: String,
        isSeries: Bool,
        posterUrl: String? = nil,
        overview: String? = nil
    ) -> Media {
        var details: [String: Any] = [
            "source": ["kind": "emby", "base": baseUrl, "itemId": itemId],
        ]
        if let overview, !overview.isEmpty {
            details["overview"] = overview
        }
        return Media(
            id: "emby|\(baseUrl)|\(itemId)",
            title: title,
            year: year,
            type: isSeries ? .tv : .movie,
            path: "emby|\(baseUrl)|\(itemId)",
            fullPath: itemId,
            posterPath: posterUrl,
            detailsJson: encodeJson(details),
            overview: (overview?.isEmpty == false) ? overview : nil
        )
    }

    public static func fromEmbyEpisode(
        showId: String,
        itemId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String
    ) -> Episode {
        Episode(
            id: "emby-ep|\(itemId)",
            showId: showId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            title: title,
            path: itemId,
            fullPath: itemId
        )
    }

    // MARK: - 来源作用域（供剧集合并判定）

    /// 下载目录 / 收件箱目录名，永远不能提升为剧名。
    public static func isDumpOrInboxFolderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        if hasMatch(dumpOrInboxFolderPattern, trimmed) { return true }
        let compact = replace(compactSeparatorsPattern, in: trimmed.lowercased(), with: "")
        if hasMatch(dumpOrInboxFolderPattern, compact) { return true }
        if compact.hasSuffix("downloads") || compact.hasSuffix("download") { return true }
        return false
    }

    // MARK: - 分集解析

    private static func parseEpisode(
        id: String,
        showId: String,
        logicalPath: String,
        basename: String,
        filePath: String,
        fullPath: String
    ) -> Episode? {
        let match = firstMatch(episodePattern, basename) ?? firstMatch(episodePattern, logicalPath)
        guard let match else {
            if let numericEpisode = numericEpisodeNumber(basename) {
                return Episode(
                    id: id,
                    showId: showId,
                    seasonNumber: inferSeasonFromPath(logicalPath) ?? 1,
                    episodeNumber: numericEpisode,
                    title: episodeTitleFromBasename(basename),
                    path: filePath,
                    fullPath: fullPath
                )
            }
            if let seasonNum = inferSeasonFromPath(logicalPath) {
                return Episode(
                    id: id,
                    showId: showId,
                    seasonNumber: seasonNum,
                    episodeNumber: 0,
                    title: cleanTitle(basename),
                    path: filePath,
                    fullPath: fullPath
                )
            }
            return nil
        }

        let seasonNum = Int(match.group(1) ?? "") ?? 0
        let episodeNum = Int(match.group(2) ?? "") ?? 0
        return Episode(
            id: id,
            showId: showId,
            seasonNumber: seasonNum,
            episodeNumber: episodeNum,
            title: episodeTitleFromBasename(basename),
            path: filePath,
            fullPath: fullPath
        )
    }

    private static func inferSeasonFromPath(_ logicalPath: String) -> Int? {
        for segment in logicalPath.components(separatedBy: "/") {
            if let match = firstMatch(numericSeasonInPathPattern, segment) {
                let n = match.group(1) ?? match.group(2) ?? match.group(3)
                if let n, let parsed = Int(n) { return parsed }
            }
            if let cMatch = firstMatch(chineseSeasonInPathPattern, segment),
               let numeral = cMatch.group(1),
               let parsed = chineseNumeral(numeral) {
                return parsed
            }
        }
        return nil
    }

    private static func chineseNumeral(_ s: String) -> Int? {
        let map: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
        ]
        let chars = Array(s)
        if chars.count == 1, let value = map[chars[0]] { return value }
        if chars.count == 2, chars[0] == "十" {
            return 10 + (map[chars[1]] ?? 0)
        }
        return Int(s)
    }

    private static func episodeTitleFromBasename(_ basename: String) -> String {
        if numericEpisodeNumber(basename) != nil { return "" }
        var title = replace(episodePattern, in: basename, with: "")
        title = replace(yearPattern, in: title, with: "")
        title = replace(cleanupPattern, in: title, with: "")
        title = replace(separatorsPattern, in: title, with: " ")
        title = replace(whitespacePattern, in: title, with: " ")
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 剧集 id 与目录

    private static func tvShowId(_ title: String) -> String { "tv:\(tvSlug(title))" }

    private static func sourceScopedTvShowId(kind: String, sourceScope: String, title: String) -> String {
        let encodedScope = Data(sourceScope.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "tv:\(kind):\(encodedScope):\(tvSlug(title))"
    }

    private static func tvSlug(_ title: String) -> String {
        var slug = replace(slugNonWordPattern, in: title.lowercased(), with: "-")
        slug = replace(slugDashesPattern, in: slug, with: "-")
        slug = replace(slugEdgeDashPattern, in: slug, with: "")
        return slug
    }

    private static func tvShowDirectory(_ filePath: String) -> String {
        var dir = PathUtil.dirname(filePath)
        for _ in 0..<6 {
            let dirName = PathUtil.basename(dir)
            if isEpisodeFolderName(dirName) || isSeasonFolderName(dirName) {
                let parent = PathUtil.dirname(dir)
                if parent == dir || parent.isEmpty { break }
                let parentName = PathUtil.basename(parent)
                if isDumpOrInboxFolderName(parentName)
                    || hasMatch(libraryRootNamePattern, parentName.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    break
                }
                dir = parent
                continue
            }
            break
        }
        return dir
    }

    private static func tvShowDirectoryFromPath(_ logicalPath: String) -> String {
        let segments = logicalPath.components(separatedBy: "/").filter { !$0.isEmpty }
        var end = segments.count
        if end > 0, isVideoPath(segments[end - 1]) {
            end -= 1
        }
        while end > 0 {
            let name = segments[end - 1]
            if isEpisodeFolderName(name) || isSeasonFolderName(name) {
                if end >= 2 {
                    let parent = segments[end - 2]
                    if isDumpOrInboxFolderName(parent)
                        || hasMatch(libraryRootNamePattern, parent.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        break
                    }
                }
                end -= 1
                continue
            }
            break
        }
        if end <= 0 {
            return segments.count >= 2
                ? segments[0..<(segments.count - 1)].joined(separator: "/")
                : logicalPath
        }
        return segments[0..<end].joined(separator: "/")
    }

    private static func isSeasonFolderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        if hasMatch(seasonPattern, trimmed) { return true }
        if hasMatch(releaseStyleSeasonFolderPattern, trimmed) { return true }
        let stripped = stripSeasonSuffix(trimmed)
        return stripped.isEmpty || hasMatch(seasonOnlyTitlePattern, stripped)
    }

    private static func isEpisodeFolderName(_ name: String) -> Bool {
        hasMatch(episodeFolderPattern, name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func logicalPath(_ rawPath: String) -> String {
        rawPath.replacingOccurrences(of: "\\", with: "/")
    }

    private static func ensureLeadingSlash(_ rawPath: String) -> String {
        rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)"
    }

    // MARK: - 类型判定

    private static func detectType(_ logicalPath: String, _ basename: String) -> MediaType {
        let lower = logicalPath.lowercased()
        let numericEpisode = looksLikeNumericEpisodePath(logicalPath, basename)
        if !numericEpisode, looksLikeNonEntertainment(logicalPath, basename) {
            return .unknown
        }
        if hasMatch(episodePattern, basename)
            || numericEpisode
            || lower.contains("/tv/")
            || lower.contains("/shows/")
            || lower.contains("/series/")
            || lower.contains("/电视剧")
            || lower.contains("/剧集")
            || lower.contains("/season ")
            || lower.contains("/season")
            || pathHasSeasonFolder(logicalPath)
            || looksLikeSeasonPackFolder(logicalPath) {
            return .tv
        }
        return .movie
    }

    /// 课程、ISO、样片、有声书等非影视内容。
    private static func looksLikeNonEntertainment(_ logicalPath: String, _ basename: String) -> Bool {
        let blob = "\(logicalPath) \(basename)".lowercased()
        if hasMatch(nonEntertainmentPattern, blob) { return true }
        if numericEpisodeNumber(basename) != nil, !looksLikeNumericEpisodePath(logicalPath, basename) {
            return true
        }
        return false
    }

    private static func numericEpisodeNumber(_ basename: String) -> Int? {
        let trimmed = basename.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = firstMatch(numericEpisodePattern, trimmed),
              let raw = match.group(1),
              let value = Int(raw), value > 0 else {
            return nil
        }
        return value
    }

    private static func looksLikeNumericEpisodePath(_ logicalPath: String, _ basename: String) -> Bool {
        if numericEpisodeNumber(basename) == nil { return false }
        let segments = logicalPath.components(separatedBy: "/").filter { !$0.isEmpty }
        if segments.count < 2 { return false }

        let parent = segments[segments.count - 2].trimmingCharacters(in: .whitespacesAndNewlines)
        if parent.isEmpty
            || isSeasonFolderName(parent)
            || isEpisodeFolderName(parent)
            || isDumpOrInboxFolderName(parent)
            || hasMatch(libraryRootNamePattern, parent) {
            return false
        }

        let candidate = cleanTitle(stripSeasonSuffix(parent))
        return isUsableShowTitle(candidate) && hasMatch(latinOrCjkPattern, candidate)
    }

    private static func pathHasSeasonFolder(_ logicalPath: String) -> Bool {
        logicalPath.components(separatedBy: "/")
            .filter { !$0.isEmpty }
            .contains(where: isSeasonFolderName)
    }

    private static func looksLikeSeasonPackFolder(_ logicalPath: String) -> Bool {
        hasMatch(seasonPackFolderPattern, logicalPath)
    }

    // MARK: - 标题提取

    private static func titleFor(_ type: MediaType, _ logicalPath: String, _ fallbackBasename: String) -> String {
        switch type {
        case .tv: return extractTvTitle(logicalPath, fallbackBasename)
        case .movie, .unknown: return cleanTitle(fallbackBasename)
        }
    }

    private static func extractTvTitle(_ logicalPath: String, _ fallback: String) -> String {
        let segmentList = logicalPath.components(separatedBy: "/").filter { !$0.isEmpty }

        // 策略 0：下载目录下的发布组整季包（…/aria2-downloads/Genius.S01.1080p…/ep → "Genius"）。
        var i = segmentList.count - 1
        while i >= 0 {
            defer { i -= 1 }
            let seg = segmentList[i]
            if !isSeasonFolderName(seg) || isEpisodeFolderName(seg) { continue }
            let fromSeason = cleanTitle(stripSeasonSuffix(seg))
            if !isUsableShowTitle(fromSeason) { continue }
            if i == 0 { return fromSeason }
            let parent = segmentList[i - 1]
            let parentTitle = cleanTitle(stripSeasonSuffix(parent))
            if isDumpOrInboxFolderName(parent)
                || hasMatch(libraryRootNamePattern, parent.trimmingCharacters(in: .whitespacesAndNewlines))
                || !isUsableShowTitle(parentTitle) {
                return fromSeason
            }
        }

        // 策略 1：纯季 / 单集容器目录（S01 / S01E10 / Season 1 / 第一季）的最近可用父目录即剧名。
        for index in segmentList.indices {
            let seg = segmentList[index]
            if (!isSeasonFolderName(seg) && !isEpisodeFolderName(seg)) || index == 0 { continue }
            var j = index - 1
            while j >= 0 {
                defer { j -= 1 }
                if isSeasonFolderName(segmentList[j]) || isEpisodeFolderName(segmentList[j]) { continue }
                if isDumpOrInboxFolderName(segmentList[j]) { continue }
                let candidate = cleanTitle(stripSeasonSuffix(segmentList[j]))
                if isUsableShowTitle(candidate) { return candidate }
            }
        }

        // 策略 2：父目录带季后缀（"怪奇物语 第一季" / "异星灾变.第1季" / "良医1-2季"）。
        if segmentList.count >= 2 {
            for offset in 2...segmentList.count {
                let dir = segmentList[segmentList.count - offset]
                if isSeasonFolderName(dir) || isEpisodeFolderName(dir) { continue }
                if isDumpOrInboxFolderName(dir) { continue }
                let candidate = cleanTitle(stripSeasonSuffix(dir))
                if isUsableShowTitle(candidate) { return candidate }
            }
        }

        // 策略 3：文件名中 SxxExx 之前的剧名（平铺目录 …/aria2/severance.s01e01.mkv）。
        if let match = firstMatch(showTitleFromFilenamePattern, fallback), let prefix = match.group(1) {
            let candidate = cleanTitle(prefix)
            if isUsableShowTitle(candidate) { return candidate }
        }

        // 兜底：最近的非季 / 非单集 / 非下载目录。
        if segmentList.count >= 2 {
            var k = segmentList.count - 2
            while k >= 0 {
                defer { k -= 1 }
                if isSeasonFolderName(segmentList[k])
                    || isEpisodeFolderName(segmentList[k])
                    || isDumpOrInboxFolderName(segmentList[k]) {
                    continue
                }
                let candidate = cleanTitle(stripSeasonSuffix(segmentList[k]))
                if isUsableShowTitle(candidate) { return candidate }
            }
        }
        return cleanTitle(fallback)
    }

    private static func isUsableShowTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        if hasMatch(seasonOnlyTitlePattern, trimmed) { return false }
        if hasMatch(episodeFolderPattern, trimmed) { return false }
        if hasMatch(libraryRootNamePattern, trimmed) { return false }
        if isDumpOrInboxFolderName(trimmed) { return false }
        if hasMatch(leftoverSeasonTokenPattern, trimmed) { return false }
        if hasMatch(digitsOnlyPattern, trimmed) { return false }
        return true
    }

    /// 剥离目录名尾部 / 内嵌的季标记以还原剧名。
    private static func stripSeasonSuffix(_ name: String) -> String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)

        // 纯季容器直接归空，调用方会继续向上找。
        if hasMatch(seasonPattern, result) { return "" }

        // 先去掉末尾年份，让季标记成为结尾："The Expanse 第一季 (2015)" → "The Expanse 第一季"
        result = replace(trailingYearPattern, in: result, with: "")

        // 合集标记："1-4季"、"1-10 季"、"1~12季"、"1到10季"、"全4季"
        result = replace(seasonRangePattern, in: result, with: "")
        result = replace(seasonDigitsPattern, in: result, with: "")
        result = replace(allSeasonsPattern, in: result, with: "")

        // 发布标签之前的内嵌季标记："Game.Of.Thrones.S05.1080p.Bluray…" → "Game.Of.Thrones"
        result = replace(embeddedSeasonPattern, in: result, with: "")

        // 结尾的单季标记。
        result = replace(trailingSeasonPattern, in: result, with: "")

        // "S01.Show Name" 开头残留的季标记（少见）。
        result = replace(leadingSeasonPattern, in: result, with: "")

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractYear(_ text: String) -> String {
        firstMatch(yearPattern, text)?.group(0) ?? ""
    }

    /// 年份提取范围：有扫描根目录且文件位于其下时，只取「根目录名/相对路径」；否则退回整条路径。
    private static func yearScope(_ logical: String, libraryRoot: String?) -> String {
        guard let libraryRoot else { return logical }
        let trimmedRoot = libraryRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRoot.isEmpty else { return logical }
        var root = logicalPath(PathUtil.normalize(trimmedRoot))
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }
        guard root != "/", root != ".", logical.hasPrefix(root + "/") else { return logical }
        let rootName = root.split(separator: "/").last.map(String.init) ?? ""
        return rootName + String(logical.dropFirst(root.count))
    }

    /// 标题清洗（与 Flutter `_cleanTitle` 逐步一致）。
    public static func cleanTitle(_ raw: String) -> String {
        var title = replace(dotsUnderscoresPattern, in: raw, with: " ")
        title = replace(episodePattern, in: title, with: "")
        title = replace(bareSeasonTokenPattern, in: title, with: "")
        title = replace(chineseSeasonTokenPattern, in: title, with: "")
        title = replace(yearPattern, in: title, with: "")
        title = replace(bracketsPattern, in: title, with: " ")
        title = replace(cleanupPattern, in: title, with: "")
        title = replace(cjkCleanupPattern, in: title, with: "")
        title = replace(whitespacePattern, in: title, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? raw : title
    }

    // MARK: - 正则与 JSON 小工具

    private struct Match {
        let result: NSTextCheckingResult
        let source: NSString

        func group(_ index: Int) -> String? {
            guard index < result.numberOfRanges else { return nil }
            let range = result.range(at: index)
            guard range.location != NSNotFound else { return nil }
            return source.substring(with: range)
        }
    }

    private static func firstMatch(_ regex: NSRegularExpression, _ text: String) -> Match? {
        let ns = text as NSString
        guard let result = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return Match(result: result, source: ns)
    }

    private static func hasMatch(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
        )
    }

    private static func encodeJson(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

/// POSIX 风格路径小工具，语义对齐 Dart `package:path`（不触碰文件系统、不解析符号链接）。
enum PathUtil {
    static func basename(_ path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        guard let slash = trimmed.lastIndex(of: "/") else { return String(trimmed) }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    /// 含前导点的扩展名（`.mkv`）；点文件与无扩展名返回空串。
    static func `extension`(_ path: String) -> String {
        let name = basename(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[dot...])
    }

    static func basenameWithoutExtension(_ path: String) -> String {
        let name = basename(path)
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        return String(name[..<dot])
    }

    static func dirname(_ path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        guard let slash = trimmed.lastIndex(of: "/") else { return "." }
        if slash == trimmed.startIndex { return "/" }
        var head = trimmed[..<slash]
        while head.count > 1, head.hasSuffix("/") { head = head.dropLast() }
        return String(head)
    }

    /// 折叠重复分隔符并消去 `.` / `..`，不访问磁盘。
    static func normalize(_ path: String) -> String {
        if path.isEmpty { return "." }
        let isAbsolute = path.hasPrefix("/")
        var parts: [String] = []
        for part in path.components(separatedBy: "/") {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                if let last = parts.last, last != ".." {
                    parts.removeLast()
                } else if !isAbsolute {
                    parts.append(part)
                }
                continue
            }
            parts.append(part)
        }
        let joined = parts.joined(separator: "/")
        if isAbsolute { return "/" + joined }
        return joined.isEmpty ? "." : joined
    }
}
