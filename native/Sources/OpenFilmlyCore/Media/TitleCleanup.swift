import CryptoKit
import Foundation

/// 媒体条目解析结果：电影返回单条 [Media]，剧集返回父级剧集 [Media] 及所属 [Episode]。
public struct ParsedLibraryEntry: Sendable {
    public let media: Media
    public let episode: Episode?

    public init(media: Media, episode: Episode? = nil) {
        self.media = media
        self.episode = episode
    }
}

/// 媒体文件名解析与发布噪声清洗引擎。
///
/// 精确识别电影、剧集季/集目录结构，剥离分辨率/编码/压制组标签，并过滤操作系统垃圾文件（如 macOS AppleDouble `._*`）。
public enum TitleCleanup {
    public static let videoExtensions: Set<String> = [
        "mkv", "mp4", "avi", "mov", "wmv", "flv", "webm",
        "m4v", "mpg", "mpeg", "ts", "m2ts", "rmvb", "rm", "vob", "iso",
    ]

    private static let noiseRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(2160p|1080p|720p|480p|4k|uhd|bluray|blu-ray|brrip|bdrip|dvdrip|webrip|web-dl|webdl|web|hdtv|remux|encode|x264|x265|h264|h265|h\.264|h\.265|hevc|avc|av1|10bit|8bit|aac|aac2\.0|ddp?5\.1|dd5\.1|eac3|ac3|dts|dts-hd|truehd|flac|atmos|ma|\d+audios?|hdr|hdr10|hdr10\+|dovi|dv|sdr|60fps|hq|proper|repack|extended|unrated|imax|remastered|dc|director'?s\.?cut|theatrical|criterion|mnhd|frds|cmct|wiki|chd|hds|tlf|sparks|rarbg|yts|yify|fgt)\b"#
    )

    private static let cjkNoiseRegex = try! NSRegularExpression(
        pattern: #"(国语|粤语|中字|双语|简繁|内封|内嵌|特效字幕|国粤双语|中英双字)"#
    )

    private static let yearRegex = try! NSRegularExpression(
        pattern: #"\b((?:19|20)\d{2})\b"#
    )

    private static let sxeRegex = try! NSRegularExpression(
        pattern: #"(?i)\bS(\d{1,2})\s*E(\d{1,3})\b"#
    )

    private static let numericEpisodeRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:ep(?:isode)?[ ._-]*)?(\d{1,3})(?:[ ._-].*)?$"#
    )

    private static let seasonFolderRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:season\s*\d+|s\d{1,2}(?:\s*[.\-_\s]\s*第[一二三四五六七八九十百\d]+季)?|第[一二三四五六七八九十百\d]+季)$"#
    )

    private static let episodeFolderRegex = try! NSRegularExpression(
        pattern: #"(?i)^s\d{1,2}e\d{1,3}$"#
    )

    private static let releaseSeasonFolderRegex = try! NSRegularExpression(
        pattern: #"(?i)[\s._\-]s\d{1,2}(?!\s*e\s*\d)[\s._\-].*(?:\d{3,4}p|4k|uhd|bluray|blu-ray|web-?dl|webrip|hdtv|remux|x26[45]|h\.?26[45]|hevc|avc|dts|ac3|eac3|aac|truehd|atmos|10bit|8bit|bdrip|brrip)"#
    )

    private static let libraryRootRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:电视剧|电影|动漫|综艺|纪录片|剧集|影视|动画片|tv|tvs|shows?|series|movies?|films?|anime|media|videos?|娱乐|volumes?|mnt|mount|shares?|nas|disk\d*|drive|users|home|var|private|data|wd|wd-?downloads?|btsync|samba|smb)$"#
    )

    private static let inboxFolderRegex = try! NSRegularExpression(
        pattern: #"(?i)^(?:aria2(?:downloads?)?|downloads?|download|downloading|incomplete|complete|completed|incoming|inbox|torrent|torrents|btsync(?:data)?|transmission|qbittorrent|rtorrent|deluge|nzb|usenet|临时|下载|下载中|已完成|未完成|种子)$"#
    )

    public static func isVideoPath(_ path: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return videoExtensions.contains(ext)
    }

    /// 过滤 macOS AppleDouble (`._*`)、隐藏点文件、Recycle/eaDir 与 Sample 样片。
    public static func isJunkOrSamplePath(_ path: String) -> Bool {
        let components = path.split(separator: "/").map(String.init)
        guard let filename = components.last, !filename.isEmpty else { return true }
        if filename.hasPrefix("._") || filename.hasPrefix(".") {
            return true
        }
        for segment in components.dropLast() {
            let lower = segment.lowercased()
            if lower.hasPrefix(".") || lower == "@eadir" || lower == "#recycle" || lower == "trash" || lower == ".trash" {
                return true
            }
        }
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent.lowercased()
        if stem == "sample" || stem.hasSuffix(".sample") || stem.hasSuffix("-sample") || stem.hasSuffix("_sample") {
            return true
        }
        return false
    }

    public static func isImportableVideo(_ path: String) -> Bool {
        isVideoPath(path) && !isJunkOrSamplePath(path)
    }

    public static func titleLooksDirty(_ title: String) -> Bool {
        matchesFirst(noiseRegex, in: title) != nil || matchesFirst(cjkNoiseRegex, in: title) != nil
    }

    /// 清洗发布组命名噪音并提炼可读作品名称。
    public static func cleanTitle(_ raw: String) -> String {
        var working = raw
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")

        // 移除方括号或圆括号包裹的纯技术/压制组标识（保留末尾合法年份会在后续抽取）
        if let bracketRegex = try? NSRegularExpression(pattern: #"[\[\(【（].*?[\]\)】）]"#) {
            let matches = bracketRegex.matches(in: working, range: NSRange(working.startIndex..., in: working))
            for match in matches.reversed() {
                if let range = Range(match.range, in: working) {
                    let inside = String(working[range])
                    if titleLooksDirty(inside) || inside.range(of: #"^(?:\(|\[|\【|\（)(?:19|20)\d{2}(?:\)|\]|\】|\）)$"#, options: .regularExpression) != nil {
                        working.removeSubrange(range)
                    }
                }
            }
        }

        // 若匹配到分辨率/编码起始标记，从首次出现的技术标记处截断（通常后面全部为发布后缀）
        if let noiseMatch = firstRange(of: noiseRegex, in: working) {
            let prefix = working[..<noiseMatch.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                working = String(prefix)
            }
        }

        working = replaceMatches(noiseRegex, in: working, with: " ")
        working = replaceMatches(cjkNoiseRegex, in: working, with: " ")
        working = replaceMatches(yearRegex, in: working, with: " ")

        let stripped = working
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:·")))
        return stripped.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : stripped
    }

    /// 提取 4 位影视年份（优先匹配括号中的年份或末尾年份）。
    public static func extractYear(from text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let matches = yearRegex.matches(in: text, range: range)
        return matches.compactMap { match -> String? in
            guard let r = Range(match.range(at: 1), in: text) else { return nil }
            let val = String(text[r])
            // 避免把 1080/2160 误当作年份，仅保留合理年份范围
            if let num = Int(val), (1900...2035).contains(num) {
                return val
            }
            return nil
        }.last ?? ""
    }

    /// 解析文件名中的 `S01E03` 季/集编号。
    public static func extractSeasonEpisode(from filenameOrStem: String) -> (season: Int, episode: Int)? {
        let range = NSRange(filenameOrStem.startIndex..., in: filenameOrStem)
        if let match = sxeRegex.firstMatch(in: filenameOrStem, range: range),
           let sRange = Range(match.range(at: 1), in: filenameOrStem),
           let eRange = Range(match.range(at: 2), in: filenameOrStem),
           let season = Int(filenameOrStem[sRange]),
           let episode = Int(filenameOrStem[eRange]) {
            return (season, episode)
        }
        return nil
    }

    /// 将本地文件路径转换为标准 [ParsedLibraryEntry]（电影或剧集+单集）。
    public static func parseLocalPath(
        _ filePath: String,
        rootPrefix: String? = nil,
        fullPathOverride: String? = nil
    ) -> ParsedLibraryEntry {
        let url = URL(fileURLWithPath: filePath)
        let stem = url.deletingPathExtension().lastPathComponent
        let pathComponents = url.deletingLastPathComponent().pathComponents.filter { $0 != "/" }

        // 1. 识别是否具备剧集特征
        var detectedSE = extractSeasonEpisode(from: stem)
        var seasonFromFolder: Int?
        if detectedSE == nil {
            if let numMatch = matchesCapture(numericEpisodeRegex, in: stem),
               let epNum = Int(numMatch), epNum > 0, epNum < 500,
               let parentName = pathComponents.last,
               !isLibraryRootOrInbox(parentName) {
                let s = extractSeasonNumber(from: parentName) ?? 1
                detectedSE = (s, epNum)
            }
        }

        if let se = detectedSE {
            seasonFromFolder = se.season
            let showFolderURL = resolveShowRootDirectory(for: url, rootPrefix: rootPrefix)
            var rawShowName = showFolderURL?.lastPathComponent ?? ""

            // 如果路径未能提供合法剧名，则从文件名前缀提取
            if rawShowName.isEmpty || isLibraryRootOrInbox(rawShowName) {
                if let match = firstRange(of: sxeRegex, in: stem) {
                    rawShowName = String(stem[..<match.lowerBound])
                } else {
                    rawShowName = stem
                }
            }

            let showTitle = cleanTitle(rawShowName)
            let showYear = extractYear(from: rawShowName).isEmpty ? extractYear(from: stem) : extractYear(from: rawShowName)
            let showPath = showFolderURL?.path ?? url.deletingLastPathComponent().path
            let showId = stableId(prefix: "tv", key: showPath.lowercased())

            let episodeId = stableId(prefix: "ep", key: filePath.lowercased())
            let episodeTitle = extractEpisodeSubtitle(from: stem, season: se.season, episode: se.episode)
            let now = FilmlyDateCoding.libraryString(from: Date())

            let show = Media(
                id: showId,
                title: showTitle,
                year: showYear,
                type: .tv,
                path: showPath,
                fullPath: fullPathOverride ?? showPath,
                dateAdded: now,
                lastUpdated: now
            )
            let episode = Episode(
                id: episodeId,
                showId: showId,
                seasonNumber: seasonFromFolder ?? se.season,
                episodeNumber: se.episode,
                title: episodeTitle,
                path: filePath,
                fullPath: fullPathOverride ?? filePath,
                dateAdded: now
            )
            return ParsedLibraryEntry(media: show, episode: episode)
        }

        // 2. 作为独立电影处理
        let cleanedTitle = cleanTitle(stem)
        let year = extractYear(from: stem).isEmpty
            ? extractYear(from: pathComponents.last ?? "")
            : extractYear(from: stem)
        let now = FilmlyDateCoding.libraryString(from: Date())
        let movieId = stableId(prefix: "mov", key: filePath.lowercased())

        let movie = Media(
            id: movieId,
            title: cleanedTitle,
            year: year,
            type: .movie,
            path: filePath,
            fullPath: fullPathOverride ?? filePath,
            dateAdded: now,
            lastUpdated: now
        )
        return ParsedLibraryEntry(media: movie, episode: nil)
    }

    public static func stableId(prefix: String, key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(hex)"
    }

    // MARK: 内部辅助

    private static func resolveShowRootDirectory(for fileURL: URL, rootPrefix: String?) -> URL? {
        var dir = fileURL.deletingLastPathComponent()
        var steps = 0
        while dir.path != "/" && steps < 4 {
            let name = dir.lastPathComponent
            if isLibraryRootOrInbox(name) {
                return nil
            }
            if matchesFirst(seasonFolderRegex, in: name) != nil
                || matchesFirst(episodeFolderRegex, in: name) != nil
                || matchesFirst(releaseSeasonFolderRegex, in: name) != nil {
                if let rootPrefix, dir.deletingLastPathComponent().path == rootPrefix {
                    return dir
                }
                dir = dir.deletingLastPathComponent()
                steps += 1
                continue
            }
            return dir
        }
        return nil
    }

    private static func isLibraryRootOrInbox(_ folderName: String) -> Bool {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let compact = trimmed.replacingOccurrences(of: #"[ _\-]+"#, with: "", options: .regularExpression)
        return matchesFirst(libraryRootRegex, in: trimmed) != nil
            || matchesFirst(inboxFolderRegex, in: trimmed) != nil
            || matchesFirst(inboxFolderRegex, in: compact) != nil
    }

    private static func extractSeasonNumber(from folderName: String) -> Int? {
        if let regex = try? NSRegularExpression(pattern: #"(?i)(?:season|s)\s*(\d{1,2})"#),
           let cap = matchesCapture(regex, in: folderName),
           let num = Int(cap) {
            return num
        }
        return nil
    }

    private static func extractEpisodeSubtitle(from stem: String, season: Int, episode: Int) -> String {
        if let matchRange = firstRange(of: sxeRegex, in: stem) {
            let trailing = String(stem[matchRange.upperBound...])
            let cleaned = cleanTitle(trailing)
            return cleaned
        }
        return ""
    }

    private static func matchesFirst(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func firstRange(of regex: NSRegularExpression, in text: String) -> Range<String.Index>? {
        guard let match = matchesFirst(regex, in: text) else { return nil }
        return Range(match.range, in: text)
    }

    private static func matchesCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        guard let match = matchesFirst(regex, in: text),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func replaceMatches(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
