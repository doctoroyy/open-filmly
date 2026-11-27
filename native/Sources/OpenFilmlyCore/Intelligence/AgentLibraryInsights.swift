import Foundation

// MARK: - 正则与路径辅助

enum AgentRegex {
    static func make(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // 模式均为编译期常量，构造失败属于编程错误。
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 首个匹配的捕获组（下标 0 为整体匹配）。
    static func groups(_ regex: NSRegularExpression, _ text: String) -> [String?]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }

    static func allMatches(_ regex: NSRegularExpression, _ text: String) -> [String] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    static func replacing(_ regex: NSRegularExpression, in text: String, with template: String = "") -> String {
        regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: template
        )
    }
}

enum AgentMediaPath {
    private static let schemeRegex = AgentRegex.make(#"^[A-Za-z][A-Za-z0-9+.\-]*:"#)

    /// 优先 `fullPath`，否则 `path`（均去除首尾空白）。
    static func source(_ media: Media) -> String {
        let full = media.fullPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return full.isEmpty ? media.path.trimmingCharacters(in: .whitespacesAndNewlines) : full
    }

    /// 本机可直接访问的文件路径；网络来源（smb / webdav / emby / http …）返回 nil。
    static func localPath(_ media: Media) -> String? {
        let raw = source(media)
        guard !raw.isEmpty else { return nil }
        if raw.lowercased().hasPrefix("file://") {
            return URL(string: raw)?.path ?? String(raw.dropFirst("file://".count))
        }
        if AgentRegex.matches(schemeRegex, raw) { return nil }
        return raw
    }

    static func basename(_ path: String) -> String { (path as NSString).lastPathComponent }
    static func stem(_ path: String) -> String { (basename(path) as NSString).deletingPathExtension }
    static func dirname(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

    /// 含前导点的小写扩展名（对应 Dart `p.extension`）。
    static func dottedExtension(_ path: String) -> String {
        let ext = (basename(path) as NSString).pathExtension.lowercased()
        return ext.isEmpty ? "" : ".\(ext)"
    }
}

// MARK: - 命名规范建议（移植自 Flutter `media_naming_service.dart`）

/// 只读命名建议：仅用于诊断与审批预览，绝不改名。
/// `blocked` 表示元数据身份太弱，不能作为文件名来源。
public struct MediaNamingProposal: Hashable, Sendable {
    public let mediaId: String
    public let title: String
    public let currentName: String
    public let proposedName: String
    public let ruleId: String
    public let confidence: Double
    public let evidence: String
    public let blocked: Bool
    public let blockReason: String
    public let collisionRisk: Bool
    public let sidecars: [String]

    public var needsRename: Bool {
        !blocked && !currentName.isEmpty && !proposedName.isEmpty && currentName != proposedName
    }

    func toJson() -> [String: Any] {
        var json: [String: Any] = [
            "id": mediaId,
            "title": title,
            "currentName": currentName,
            "proposedName": proposedName,
            "ruleId": ruleId,
            "confidence": confidence,
            "evidence": evidence,
            "blocked": blocked,
            "collisionRisk": collisionRisk,
            "status": blocked ? "blocked" : (needsRename ? "needsRename" : "ok"),
        ]
        if !blockReason.isEmpty { json["blockReason"] = blockReason }
        if !sidecars.isEmpty { json["sidecars"] = sidecars }
        return json
    }

    func withCollision() -> MediaNamingProposal {
        MediaNamingProposal(
            mediaId: mediaId,
            title: title,
            currentName: currentName,
            proposedName: proposedName,
            ruleId: ruleId,
            confidence: confidence,
            evidence: "\(evidence) · 批量内目标名冲突",
            blocked: blocked,
            blockReason: blockReason,
            collisionRisk: true,
            sidecars: sidecars
        )
    }
}

/// 为电影与剧集生成仅供审核的文件名建议。
///
/// 规则：
/// - 带年份的电影 → `Title (Year).ext`
/// - 带 SxxEyy 的剧集 → `Show - SxxEyy.ext`
/// - 发布组 / 画质标记只作为证据保留，绝不进入建议文件名
/// - 身份缺失或有歧义时拦截建议，而不是猜测
public enum MediaNamingAdvisor {
    private static let episodeToken = AgentRegex.make(
        #"(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^a-z0-9]|$)"#,
        caseInsensitive: true
    )
    private static let chineseEpisodeToken = AgentRegex.make(#"第?\s*(\d{1,2})\s*季.*?第?\s*(\d{1,3})\s*集"#)
    private static let releaseNoise = AgentRegex.make(
        #"\b(?:1080p|2160p|720p|480p|4k|uhd|hdr10\+|hdr10|hdr|dv|web-?dl|webrip|bluray|blu-?ray|remux|x264|x265|h\.?264|h\.?265|hevc|aac|dts|atmos|proper|repack|extended|theatrical)\b|[._\-](?:chn|chs|cht|eng|jpn)"#,
        caseInsensitive: true
    )
    private static let showStemSuffix = AgentRegex.make(
        #"[\s._\-]*(?:s\d{1,2}e\d{1,3}|第?\s*\d+\s*季.*?第?\s*\d+\s*集)\s*$"#,
        caseInsensitive: true
    )
    private static let illegalStemChars = AgentRegex.make(#"[<>:"/\\|?*\x00-\x1f]"#)
    private static let whitespaceRun = AgentRegex.make(#"\s+"#)
    private static let reservedStem = AgentRegex.make(#"^(con|prn|aux|nul|com\d|lpt\d)$"#, caseInsensitive: true)
    private static let leadingSeparators = AgentRegex.make(#"^[._\-]+"#)

    /// 针对当前文件系统的稳定观察指纹：媒体 ID、来源路径、当前 / 建议文件名，
    /// 以及本地可达文件的大小与修改时间。确认与执行阶段会重新计算并拒绝已变化的条目。
    public static func fingerprint(_ media: Media, _ proposal: MediaNamingProposal) -> String {
        let source = AgentMediaPath.source(media)
        var size: Int64 = -1
        var mtime: Int64 = -1
        if !source.isEmpty, !source.contains("://"), !source.hasPrefix("smb:"),
           let attributes = try? FileManager.default.attributesOfItem(atPath: source) {
            if let value = attributes[.size] as? NSNumber { size = value.int64Value }
            if let date = attributes[.modificationDate] as? Date {
                mtime = Int64((date.timeIntervalSince1970 * 1000).rounded())
            }
        }
        return [
            media.id,
            source,
            proposal.currentName,
            proposal.proposedName,
            String(size),
            String(mtime),
        ].joined(separator: "\u{1f}")
    }

    public static func propose(_ media: Media) -> MediaNamingProposal {
        let source = AgentMediaPath.source(media)
        let currentName = source.isEmpty ? "" : AgentMediaPath.basename(source)
        let ext = currentName.isEmpty ? "" : AgentMediaPath.dottedExtension(currentName)
        let sidecars = relatedSidecarLabels(source)
        let episode = episodeIdentity(media)

        if media.type == .tv || episode != nil {
            return proposeEpisode(media, currentName: currentName, ext: ext, episode: episode, sidecars: sidecars)
        }
        return proposeMovie(media, currentName: currentName, ext: ext, sidecars: sidecars)
    }

    public static func scan(_ items: [Media], limit: Int = 48) -> [MediaNamingProposal] {
        var proposals: [MediaNamingProposal] = []
        var proposedCounts: [String: Int] = [:]
        for item in items {
            let proposal = propose(item)
            if !proposal.needsRename && !proposal.blocked { continue }
            proposals.append(proposal)
            if !proposal.proposedName.isEmpty {
                proposedCounts[proposal.proposedName, default: 0] += 1
            }
        }

        let flagged = proposals.map { item -> MediaNamingProposal in
            let collisions = proposedCounts[item.proposedName] ?? 0
            if collisions <= 1 || item.blocked { return item }
            return item.withCollision()
        }

        func rank(_ item: MediaNamingProposal) -> Int {
            if item.blocked { return 2 }
            if item.collisionRisk { return 1 }
            return 0
        }
        let sorted = flagged.enumerated().sorted { lhs, rhs in
            let lr = rank(lhs.element), rr = rank(rhs.element)
            if lr != rr { return lr < rr }
            let lt = lhs.element.title.lowercased(), rt = rhs.element.title.lowercased()
            if lt != rt { return lt < rt }
            return lhs.offset < rhs.offset
        }.map(\.element)
        return Array(sorted.prefix(max(0, limit)))
    }

    private static func proposeMovie(
        _ media: Media,
        currentName: String,
        ext: String,
        sidecars: [String]
    ) -> MediaNamingProposal {
        let title = media.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = media.year.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasIdentity = media.tmdbId != nil || !year.isEmpty

        if title.isEmpty {
            return MediaNamingProposal(
                mediaId: media.id, title: media.title, currentName: currentName, proposedName: "",
                ruleId: "movie.title_year", confidence: 0, evidence: "缺少可用标题",
                blocked: true, blockReason: "missingTitle", collisionRisk: false, sidecars: sidecars
            )
        }
        if !hasIdentity {
            return MediaNamingProposal(
                mediaId: media.id, title: media.title, currentName: currentName, proposedName: "",
                ruleId: "movie.title_year", confidence: 0.2, evidence: "未匹配元数据身份，拒绝用猜测标题改名",
                blocked: true, blockReason: "missingIdentity", collisionRisk: false, sidecars: sidecars
            )
        }

        let safeTitle = sanitizeStem(title)
        let proposedStem = year.isEmpty ? safeTitle : "\(safeTitle) (\(year))"
        let proposedName = ext.isEmpty ? proposedStem : "\(proposedStem)\(ext)"
        let releaseBits = releaseTokens(AgentMediaPath.stem(currentName))

        var evidence = ["规则 Title (Year)"]
        if media.tmdbId != nil { evidence.append("已匹配 TMDB") }
        if !year.isEmpty { evidence.append("年份 \(year)") }
        if !releaseBits.isEmpty { evidence.append("保留证据: \(releaseBits)") }
        if !sidecars.isEmpty { evidence.append("关联旁车 \(sidecars.count)") }

        return MediaNamingProposal(
            mediaId: media.id, title: media.title, currentName: currentName, proposedName: proposedName,
            ruleId: "movie.title_year",
            confidence: media.tmdbId != nil ? (year.isEmpty ? 0.78 : 0.92) : 0.62,
            evidence: evidence.joined(separator: " · "),
            blocked: false, blockReason: "", collisionRisk: false, sidecars: sidecars
        )
    }

    private static func proposeEpisode(
        _ media: Media,
        currentName: String,
        ext: String,
        episode: (season: Int, episode: Int, label: String)?,
        sidecars: [String]
    ) -> MediaNamingProposal {
        let title = media.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let episode else {
            return MediaNamingProposal(
                mediaId: media.id, title: media.title, currentName: currentName, proposedName: "",
                ruleId: "tv.show_sxxexx", confidence: 0.15, evidence: "缺少剧集 SxxEyy 身份，拒绝猜测集号",
                blocked: true, blockReason: "missingEpisodeIdentity", collisionRisk: false, sidecars: sidecars
            )
        }
        if media.tmdbId == nil && media.year.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return MediaNamingProposal(
                mediaId: media.id, title: media.title, currentName: currentName, proposedName: "",
                ruleId: "tv.show_sxxexx", confidence: 0.25, evidence: "未匹配剧集元数据，拒绝把不确定标题写入文件名",
                blocked: true, blockReason: "missingIdentity", collisionRisk: false, sidecars: sidecars
            )
        }

        let show = sanitizeStem(
            AgentRegex.replacing(showStemSuffix, in: title).trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let proposedStem = "\(show) - \(episode.label)"
        let proposedName = ext.isEmpty ? proposedStem : "\(proposedStem)\(ext)"
        let releaseBits = releaseTokens(AgentMediaPath.stem(currentName))

        var evidence = ["规则 Show - SxxEyy", episode.label]
        if media.tmdbId != nil { evidence.append("已匹配 TMDB") }
        if !releaseBits.isEmpty { evidence.append("保留证据: \(releaseBits)") }
        if !sidecars.isEmpty { evidence.append("关联旁车 \(sidecars.count)") }

        return MediaNamingProposal(
            mediaId: media.id, title: media.title, currentName: currentName, proposedName: proposedName,
            ruleId: "tv.show_sxxexx",
            confidence: media.tmdbId != nil ? 0.9 : 0.65,
            evidence: evidence.joined(separator: " · "),
            blocked: false, blockReason: "", collisionRisk: false, sidecars: sidecars
        )
    }

    static func episodeIdentity(_ media: Media) -> (season: Int, episode: Int, label: String)? {
        let value = "\(media.title) \(media.path) \(media.fullPath ?? "")"
        guard let groups = AgentRegex.groups(episodeToken, value) ?? AgentRegex.groups(chineseEpisodeToken, value),
              groups.count >= 3,
              let season = groups[1].flatMap(Int.init),
              let episode = groups[2].flatMap(Int.init) else {
            return nil
        }
        return (season, episode, String(format: "S%02dE%02d", season, episode))
    }

    private static func sanitizeStem(_ value: String) -> String {
        var stem = AgentRegex.replacing(illegalStemChars, in: value, with: " ")
        stem = AgentRegex.replacing(whitespaceRun, in: stem, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.isEmpty { stem = "Untitled" }
        if AgentRegex.matches(reservedStem, stem) { stem = "_\(stem)" }
        return stem
    }

    private static func releaseTokens(_ stem: String) -> String {
        var seen: Set<String> = []
        var ordered: [String] = []
        for raw in AgentRegex.allMatches(releaseNoise, stem) {
            let token = AgentRegex.replacing(leadingSeparators, in: raw)
            if token.isEmpty || !seen.insert(token).inserted { continue }
            ordered.append(token)
            if ordered.count == 4 { break }
        }
        return ordered.joined(separator: " ")
    }

    /// 标注视频旁的关联旁车类型；不做任何文件系统写入。
    private static func relatedSidecarLabels(_ sourcePath: String) -> [String] {
        guard !sourcePath.isEmpty, !sourcePath.contains("://"), !sourcePath.hasPrefix("smb:") else { return [] }
        let directory = AgentMediaPath.dirname(sourcePath)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        let stem = AgentMediaPath.stem(sourcePath).lowercased()
        var labels: Set<String> = []
        for name in names {
            let lower = name.lowercased()
            guard lower.hasPrefix(stem) else { continue }
            switch AgentMediaPath.dottedExtension(lower) {
            case ".srt", ".vtt", ".ass", ".ssa", ".sub": labels.insert("subtitle")
            case ".nfo": labels.insert("nfo")
            case ".jpg", ".jpeg", ".png", ".webp": labels.insert("artwork")
            case ".sfv", ".md5", ".sha256": labels.insert("checksum")
            default: break
            }
        }
        return labels.sorted()
    }
}

// MARK: - 媒体库只读体检（移植自 Flutter `library_health_service.dart`）

public enum LibraryHealthEvidence: Int, Sendable {
    case confirmed
    case candidate
    case unavailable

    public var name: String {
        switch self {
        case .confirmed: return "confirmed"
        case .candidate: return "candidate"
        case .unavailable: return "unavailable"
        }
    }

    public var label: String {
        switch self {
        case .confirmed: return "确定问题"
        case .candidate: return "待确认候选"
        case .unavailable: return "暂时无法检查"
        }
    }
}

public enum LibraryHealthCategory: String, CaseIterable, Sendable {
    case duplicates
    case metadata
    case subtitles
    case quality
    case access

    public var label: String {
        switch self {
        case .duplicates: return "重复媒体"
        case .metadata: return "元数据"
        case .subtitles: return "字幕"
        case .quality: return "画质"
        case .access: return "来源可达性"
        }
    }
}

public enum DuplicateDiagnosis: String, Sendable {
    case exactCopy
    case sameSourceAlias
    case scrapeMismatch
    case relatedExtra
    case needsVerification

    public var label: String {
        switch self {
        case .exactCopy: return "相同文件副本"
        case .sameSourceAlias: return "同一资源的双入口"
        case .scrapeMismatch: return "刮削身份错配"
        case .relatedExtra: return "花絮或短片误归正片"
        case .needsVerification: return "需要补充证据"
        }
    }

    public var recommendation: String {
        switch self {
        case .exactCopy: return "比较位置和质量后再决定保留项，删除前必须确认"
        case .sameSourceAlias: return "优先移除一个媒体库入口，不要删除实际文件"
        case .scrapeMismatch: return "先重新匹配元数据，禁止进入删除计划"
        case .relatedExtra: return "将花絮或短片拆分为独立条目，不要按重复文件删除"
        case .needsVerification: return "恢复来源连接或补齐技术画像后再判断"
        }
    }
}

public struct LibraryHealthFinding: Hashable, Sendable {
    public let mediaId: String
    public let title: String
    public let category: LibraryHealthCategory
    public let evidence: LibraryHealthEvidence
    public let detail: String
    public let groupId: String?
    public let relatedCount: Int
    public let duplicateDiagnosis: DuplicateDiagnosis?

    public init(
        mediaId: String,
        title: String,
        category: LibraryHealthCategory,
        evidence: LibraryHealthEvidence,
        detail: String,
        groupId: String? = nil,
        relatedCount: Int = 1,
        duplicateDiagnosis: DuplicateDiagnosis? = nil
    ) {
        self.mediaId = mediaId
        self.title = title
        self.category = category
        self.evidence = evidence
        self.detail = detail
        self.groupId = groupId
        self.relatedCount = relatedCount
        self.duplicateDiagnosis = duplicateDiagnosis
    }

    func toJson() -> [String: Any] {
        var json: [String: Any] = [
            "id": mediaId,
            "title": title,
            "category": category.rawValue,
            "categoryLabel": category.label,
            "evidence": evidence.name,
            "evidenceLabel": evidence.label,
            "detail": detail,
            "relatedCount": relatedCount,
        ]
        if let groupId { json["groupId"] = groupId }
        if let duplicateDiagnosis {
            json["duplicateDiagnosis"] = duplicateDiagnosis.rawValue
            json["duplicateDiagnosisLabel"] = duplicateDiagnosis.label
            json["recommendation"] = duplicateDiagnosis.recommendation
        }
        return json
    }
}

public struct LibraryHealthInspection: Sendable {
    public let totalChecked: Int
    public let findings: [LibraryHealthFinding]
    public let featuredFindings: [LibraryHealthFinding]
    public let matchedMetadataCount: Int
    public let unmatchedLikelyMediaCount: Int
    public let unclassifiedMediaCount: Int
    public let indexedMediaCount: Int
    public let indexCheckAvailable: Bool

    public var confirmedIssueCount: Int { findings.filter { $0.evidence == .confirmed }.count }
    public var candidateCount: Int { findings.filter { $0.evidence == .candidate }.count }
    public var unavailableCheckCount: Int {
        findings.filter { $0.evidence == .unavailable }.count + (indexCheckAvailable ? 0 : 1)
    }
    public var affectedMediaCount: Int {
        Set(findings.filter { $0.evidence != .unavailable }.map(\.mediaId)).count
    }

    func toPayload() -> [String: Any] {
        var categoryCounts: [String: Int] = [:]
        for category in LibraryHealthCategory.allCases {
            categoryCounts[category.rawValue] = findings.filter { $0.category == category }.count
        }
        return [
            "totalChecked": totalChecked,
            "totalFindingCount": findings.count,
            "affectedMediaCount": affectedMediaCount,
            "confirmedIssueCount": confirmedIssueCount,
            "candidateCount": candidateCount,
            "unavailableCheckCount": unavailableCheckCount,
            "matchedMetadataCount": matchedMetadataCount,
            "unmatchedLikelyMediaCount": unmatchedLikelyMediaCount,
            "unclassifiedMediaCount": unclassifiedMediaCount,
            "categoryCounts": categoryCounts,
            "indexCheckAvailable": indexCheckAvailable,
            "indexStatus": ["mediaCount": totalChecked, "indexedMediaCount": indexedMediaCount],
            "findings": featuredFindings.map { $0.toJson() },
            "returnedFindingCount": featuredFindings.count,
            "readOnly": true,
        ]
    }
}

/// 对核心媒体库做一次只读巡检。
///
/// 报告刻意区分直接证据与启发式推断：不会声称没有旁车字幕的文件一定没有内嵌字幕，
/// 也不会把文件名里的 "720p" 当成真实视频流分辨率的证明。
/// 原生端没有 ffprobe 技术画像，因此画质 / 字幕 / 同身份重复一律按「候选」处理。
public struct LibraryHealthInspector: Sendable {
    private let mediaRepository: MediaRepository
    private let intelligenceStore: IntelligenceStore?

    public init(mediaRepository: MediaRepository, intelligenceStore: IntelligenceStore? = nil) {
        self.mediaRepository = mediaRepository
        self.intelligenceStore = intelligenceStore
    }

    private static let lowResolutionName = AgentRegex.make(
        #"(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])|(^|[ ._\-])sd($|[ ._\-])"#
    )
    private static let relatedExtraName = AgentRegex.make(
        #"(^|[ ._\-])(sp|extra|extras|bonus|sample|featurette|trailer|behind[ ._\-]*the[ ._\-]*scenes|花絮|特典|彩蛋)([ ._\-]|$)"#,
        caseInsensitive: true
    )
    private static let numberedEpisodeStem = AgentRegex.make(#"^\d{1,3}$"#)
    private static let partMarker = AgentRegex.make(#"(?:part|pt|chapter)[ ._\-]*(\d{1,2})"#, caseInsensitive: true)
    private static let standardEpisode = AgentRegex.make(
        #"(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^a-z0-9]|$)"#,
        caseInsensitive: true
    )
    private static let chineseEpisode = AgentRegex.make(#"第?\s*(\d{1,2})\s*季.*?第?\s*(\d{1,3})\s*集"#)
    private static let seasonFolder = AgentRegex.make(#"season\s*\d+|第?\s*\d+\s*季"#)
    private static let nonShowChars = AgentRegex.make(#"[^a-z0-9㐀-鿿]+"#)
    private static let volumesPrefix = AgentRegex.make(#"^/Volumes/"#, caseInsensitive: true)
    private static let leadingSlashes = AgentRegex.make(#"^/+"#)
    private static let slashRun = AgentRegex.make(#"/+"#)
    private static let trailingSlashes = AgentRegex.make(#"/+$"#)

    public func inspect() async throws -> LibraryHealthInspection {
        let media = try await mediaRepository.fetchAllMedia()
        var findings: [LibraryHealthFinding] = []

        let metadata = Self.inspectMetadata(media, &findings)
        Self.inspectDuplicates(media, &findings)
        Self.inspectFiles(media, &findings)

        var indexedCount = 0
        var indexAvailable = false
        if let intelligenceStore {
            if let assets = try? await intelligenceStore.assets.fetchAll() {
                indexedCount = Set(assets.map(\.mediaId)).count
                indexAvailable = true
            }
        }

        return LibraryHealthInspection(
            totalChecked: media.count,
            findings: findings,
            featuredFindings: Self.balancedSample(findings, limit: 60),
            matchedMetadataCount: metadata.matched,
            unmatchedLikelyMediaCount: metadata.unmatchedLikelyMedia,
            unclassifiedMediaCount: metadata.unclassified,
            indexedMediaCount: indexedCount,
            indexCheckAvailable: indexAvailable
        )
    }

    private static func inspectMetadata(
        _ media: [Media],
        _ findings: inout [LibraryHealthFinding]
    ) -> (matched: Int, unmatchedLikelyMedia: Int, unclassified: Int) {
        var matched = 0, unmatchedLikelyMedia = 0, unclassified = 0
        func isBlank(_ value: String?) -> Bool {
            (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        for item in media {
            let hasIdentity = item.tmdbId != nil || !isBlank(item.posterPath) || !isBlank(item.rating)
                || !isBlank(item.overview) || !item.genres.isEmpty
            if !hasIdentity {
                if let year = Int(item.year.trimmingCharacters(in: .whitespacesAndNewlines)),
                   (1888...2100).contains(year) {
                    unmatchedLikelyMedia += 1
                    findings.append(
                        LibraryHealthFinding(
                            mediaId: item.id, title: item.title, category: .metadata, evidence: .candidate,
                            detail: "有可识别年份，但尚未建立 TMDB/媒体身份；需要确认是否为影视内容"
                        )
                    )
                } else {
                    unclassified += 1
                }
                continue
            }

            matched += 1
            var missing: [String] = []
            if isBlank(item.posterPath) { missing.append("海报") }
            if isBlank(item.rating) { missing.append("评分") }
            if isBlank(item.overview) { missing.append("简介") }
            if missing.isEmpty { continue }
            findings.append(
                LibraryHealthFinding(
                    mediaId: item.id, title: item.title, category: .metadata, evidence: .confirmed,
                    detail: "当前媒体库缺少\(missing.joined(separator: "、"))"
                )
            )
        }
        return (matched, unmatchedLikelyMedia, unclassified)
    }

    private static func inspectDuplicates(_ media: [Media], _ findings: inout [LibraryHealthFinding]) {
        // 1. 文件指纹完全相同
        var exactOrder: [String] = []
        var exactGroups: [String: [Media]] = [:]
        for item in media {
            let hash = item.fileHash?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            if hash.isEmpty { continue }
            if exactGroups[hash] == nil { exactOrder.append(hash) }
            exactGroups[hash, default: []].append(item)
        }
        var exactIds: Set<String> = []
        for hash in exactOrder {
            guard let group = exactGroups[hash], group.count > 1 else { continue }
            for item in group {
                exactIds.insert(item.id)
                findings.append(
                    LibraryHealthFinding(
                        mediaId: item.id, title: item.title, category: .duplicates, evidence: .confirmed,
                        detail: "与组内 \(group.count - 1) 项使用相同文件指纹",
                        groupId: "hash:\(hash)", relatedCount: group.count, duplicateDiagnosis: .exactCopy
                    )
                )
            }
        }

        // 2. TMDB 身份相同
        var identityOrder: [String] = []
        var identityGroups: [String: [Media]] = [:]
        for item in media where !exactIds.contains(item.id) {
            guard let tmdbId = item.tmdbId else { continue }
            let identity = "\(item.type.rawValue):tmdb:\(tmdbId)"
            if identityGroups[identity] == nil { identityOrder.append(identity) }
            identityGroups[identity, default: []].append(item)
        }
        var identityIds: Set<String> = []
        for identity in identityOrder {
            guard let group = identityGroups[identity], group.count > 1 else { continue }
            let assessment = assessIdentityDuplicate(group)
            for item in group {
                identityIds.insert(item.id)
                findings.append(
                    LibraryHealthFinding(
                        mediaId: item.id, title: item.title, category: .duplicates,
                        evidence: assessment.diagnosis == .sameSourceAlias ? .confirmed : .candidate,
                        detail: assessment.detail,
                        groupId: "identity:\(identity)", relatedCount: group.count,
                        duplicateDiagnosis: assessment.diagnosis
                    )
                )
            }
        }

        // 3. 同一剧集标识
        var episodeOrder: [String] = []
        var episodeGroups: [String: [Media]] = [:]
        var episodeLabels: [String: String] = [:]
        for item in media where !exactIds.contains(item.id) && !identityIds.contains(item.id) {
            guard let identity = episodeIdentity(item) else { continue }
            if episodeGroups[identity.key] == nil {
                episodeOrder.append(identity.key)
                episodeLabels[identity.key] = identity.label
            }
            episodeGroups[identity.key, default: []].append(item)
        }
        for key in episodeOrder {
            guard let group = episodeGroups[key], group.count > 1 else { continue }
            let label = episodeLabels[key] ?? "同一集"
            for item in group {
                findings.append(
                    LibraryHealthFinding(
                        mediaId: item.id, title: item.title, category: .duplicates, evidence: .candidate,
                        detail: "解析到相同剧集标识 \(label)；需要确认是否为重复文件或不同版本",
                        groupId: "episode:\(key)", relatedCount: group.count,
                        duplicateDiagnosis: .needsVerification
                    )
                )
            }
        }
    }

    private static func assessIdentityDuplicate(_ group: [Media]) -> (diagnosis: DuplicateDiagnosis, detail: String) {
        let identities = Set(group.map(normalizedSourceIdentity).filter { !$0.isEmpty })
        if identities.count == 1 && group.count > 1 {
            return (.sameSourceAlias, "同一来源路径同时通过网络地址和本地挂载点进入媒体库；这是双入口，不是两份文件")
        }

        let extraCount = group.filter {
            AgentRegex.matches(relatedExtraName, AgentMediaPath.stem(AgentMediaPath.source($0)).lowercased())
        }.count
        if extraCount > 0 && extraCount < group.count {
            return (.relatedExtra, "同一目录中有 \(extraCount) 项带花絮、短片或特别内容标记；它们可能继承了正片的 TMDB 身份")
        }

        var parts: Set<Int> = []
        for item in group {
            if let groups = AgentRegex.groups(partMarker, AgentMediaPath.source(item).lowercased()),
               groups.count > 1, let part = groups[1].flatMap(Int.init) {
                parts.insert(part)
            }
        }
        let hasNumberedEpisode = group.contains {
            AgentRegex.matches(
                numberedEpisodeStem,
                AgentMediaPath.stem(AgentMediaPath.source($0)).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        if parts.count > 1 || hasNumberedEpisode {
            return (.scrapeMismatch, "来源名称包含互相冲突的分部编号或纯集数文件；更像刮削身份错配，不应进入删除流程")
        }
        return (.needsVerification, "TMDB 媒体身份相同；缺少完整时长画像，暂不能区分编码版与不同剪辑版")
    }

    private static func normalizedSourceIdentity(_ media: Media) -> String {
        var raw = AgentMediaPath.source(media)
        if raw.isEmpty { return "" }
        let lower = raw.lowercased()
        if lower.hasPrefix("file://") || lower.hasPrefix("smb://") || lower.hasPrefix("webdav://") {
            if let components = URLComponents(string: raw) {
                raw = components.path
            } else if let range = raw.range(of: "://") {
                let rest = raw[range.upperBound...]
                raw = rest.firstIndex(of: "/").map { String(rest[$0...]) } ?? ""
            }
        }
        raw = raw.removingPercentEncoding ?? raw
        raw = raw.replacingOccurrences(of: "\\", with: "/")
        raw = AgentRegex.replacing(volumesPrefix, in: raw)
        raw = AgentRegex.replacing(leadingSlashes, in: raw)
        raw = AgentRegex.replacing(slashRun, in: raw, with: "/")
        raw = AgentRegex.replacing(trailingSlashes, in: raw)
        return raw.lowercased()
    }

    private static func episodeIdentity(_ media: Media) -> (key: String, label: String)? {
        let value = "\(media.title) \(media.path) \(media.fullPath ?? "")"
        guard let groups = AgentRegex.groups(standardEpisode, value) ?? AgentRegex.groups(chineseEpisode, value),
              groups.count >= 3,
              let season = groups[1].flatMap(Int.init),
              let episode = groups[2].flatMap(Int.init) else {
            return nil
        }
        let parent = AgentMediaPath.basename(AgentMediaPath.dirname(AgentMediaPath.localPath(media) ?? media.path))
        var show = AgentRegex.replacing(seasonFolder, in: parent.lowercased())
        show = AgentRegex.replacing(nonShowChars, in: show)
        if show.isEmpty { return nil }
        return ("\(show):\(season):\(episode)", String(format: "S%02dE%02d", season, episode))
    }

    private static func inspectFiles(_ media: [Media], _ findings: inout [LibraryHealthFinding]) {
        var directoryOrder: [String] = []
        var byDirectory: [String: [(media: Media, path: String)]] = [:]
        let fileManager = FileManager.default

        for item in media {
            let searchableName = "\(item.title) \(item.path)".lowercased()
            if AgentRegex.matches(lowResolutionName, searchableName) {
                findings.append(
                    LibraryHealthFinding(
                        mediaId: item.id, title: item.title, category: .quality, evidence: .candidate,
                        detail: "名称标记为较低分辨率；需要 ffprobe 验证实际视频流"
                    )
                )
            }

            guard let localPath = AgentMediaPath.localPath(item) else {
                findings.append(
                    LibraryHealthFinding(
                        mediaId: item.id, title: item.title, category: .access, evidence: .unavailable,
                        detail: "远程来源尚未执行在线可达性与字幕探测"
                    )
                )
                continue
            }
            guard fileManager.fileExists(atPath: localPath) else {
                findings.append(
                    LibraryHealthFinding(
                        mediaId: item.id, title: item.title, category: .access, evidence: .unavailable,
                        detail: "本地文件当前不可访问"
                    )
                )
                continue
            }
            let directory = AgentMediaPath.dirname(localPath)
            if byDirectory[directory] == nil { directoryOrder.append(directory) }
            byDirectory[directory, default: []].append((item, localPath))
        }

        for directory in directoryOrder {
            guard let entries = byDirectory[directory] else { continue }
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory) else {
                for entry in entries {
                    findings.append(
                        LibraryHealthFinding(
                            mediaId: entry.media.id, title: entry.media.title, category: .access,
                            evidence: .unavailable, detail: "可以看到视频文件，但暂时无法读取所在目录"
                        )
                    )
                }
                continue
            }
            let siblings = names.map { (directory as NSString).appendingPathComponent($0) }
            for entry in entries {
                let subtitles = ExternalSubtitleFinder.findAmongSiblings(mediaPath: entry.path, siblingPaths: siblings)
                if !subtitles.isEmpty { continue }
                findings.append(
                    LibraryHealthFinding(
                        mediaId: entry.media.id, title: entry.media.title, category: .subtitles,
                        evidence: .candidate, detail: "未发现同目录字幕旁车；文件仍可能包含内嵌字幕"
                    )
                )
            }
        }
    }

    private static func balancedSample(_ findings: [LibraryHealthFinding], limit: Int) -> [LibraryHealthFinding] {
        let categoryOrder: [LibraryHealthCategory] = [.duplicates, .metadata, .subtitles, .quality, .access]
        var buckets: [LibraryHealthCategory: [LibraryHealthFinding]] = [:]
        for category in categoryOrder {
            buckets[category] = findings
                .filter { $0.category == category }
                .enumerated()
                .sorted {
                    $0.element.evidence.rawValue != $1.element.evidence.rawValue
                        ? $0.element.evidence.rawValue < $1.element.evidence.rawValue
                        : $0.offset < $1.offset
                }
                .map(\.element)
        }
        var sample: [LibraryHealthFinding] = []
        var index = 0
        while sample.count < limit {
            var added = false
            for category in categoryOrder {
                guard let bucket = buckets[category], index < bucket.count else { continue }
                sample.append(bucket[index])
                added = true
                if sample.count == limit { break }
            }
            if !added { break }
            index += 1
        }
        return sample
    }
}

// MARK: - 观看记忆摘要（移植自 Flutter `PersonalMemoryService.summary`）

public struct WatchMemoryRecentItem: Hashable, Sendable {
    public let title: String
    public let kind: WatchEventKind
    public let positionMs: Int
    public let occurredAt: Date
    public let mediaId: String
}

public struct WatchMemorySummary: Sendable {
    public let totalEvents: Int
    public let watchedAssets: Int
    public let completedAssets: Int
    public let repeatAssets: Int
    /// 常看类型及出现次数，已按次数从高到低排序。
    public let topics: [(name: String, count: Int)]
    public let recent: [WatchMemoryRecentItem]
}

public extension PersonalMemoryService {
    /// 仅基于本机观看事件的记忆摘要：累计观看 / 看完 / 重看数量、常看类型与最近记录。
    static func summarize(
        mediaRepository: MediaRepository,
        intelligenceStore: IntelligenceStore
    ) async throws -> WatchMemorySummary {
        let rows = try await intelligenceStore.watchEvents.fetchRecent(limit: 10_000)
        var mediaById: [String: Media?] = [:]
        for mediaId in Set(rows.map(\.mediaId)) {
            mediaById[mediaId] = try await mediaRepository.findById(mediaId)
        }

        let watchKinds: Set<WatchEventKind> = [.started, .resumed, .paused, .seeked, .completed]
        let watched = Set(rows.filter { watchKinds.contains($0.kind) }.map(\.mediaId))
        let completed = Set(rows.filter { $0.kind == .completed }.map(\.mediaId))
        var playCounts: [String: Int] = [:]
        for event in rows where event.kind == .started {
            playCounts[event.mediaId, default: 0] += 1
        }
        let repeatAssets = playCounts.filter { $0.value > 1 }.count

        var topicOrder: [String] = []
        var topicCounts: [String: Int] = [:]
        for mediaId in watched.sorted() {
            guard let media = mediaById[mediaId] ?? nil else { continue }
            for genre in media.genres {
                let topic = genre.trimmingCharacters(in: .whitespacesAndNewlines)
                if topic.isEmpty { continue }
                if topicCounts[topic] == nil { topicOrder.append(topic) }
                topicCounts[topic, default: 0] += 1
            }
        }
        let topics = topicOrder.enumerated()
            .map { (offset: $0.offset, name: $0.element, count: topicCounts[$0.element] ?? 0) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.offset < $1.offset }
            .map { (name: $0.name, count: $0.count) }

        let recent = rows.prefix(20).map { event in
            WatchMemoryRecentItem(
                title: (mediaById[event.mediaId] ?? nil)?.title ?? "未匹配媒体",
                kind: event.kind,
                positionMs: event.positionMs,
                occurredAt: event.createdAt,
                mediaId: event.mediaId
            )
        }
        return WatchMemorySummary(
            totalEvents: rows.count,
            watchedAssets: watched.count,
            completedAssets: completed.count,
            repeatAssets: repeatAssets,
            topics: topics,
            recent: Array(recent)
        )
    }
}

// MARK: - AI 索引状态评估（对应 Flutter `LibraryIntelligenceIndexer.assessMedia`）

public enum IntelligenceIndexState: String, Sendable {
    case current
    case missing
    case stale
    case unsupported
    case unavailable
}

public struct IntelligenceIndexAssessment: Hashable, Sendable {
    public let state: IntelligenceIndexState
    public let reason: String

    public var needsRepair: Bool { state == .missing || state == .stale }
}

public extension LibraryIntelligenceIndexer {
    /// 判断单个媒体的本机 AI 索引是否完整；网络来源不支持本机索引修复。
    static func assess(_ media: Media, intelligenceStore: IntelligenceStore) async -> IntelligenceIndexAssessment {
        guard let path = AgentMediaPath.localPath(media) else {
            return IntelligenceIndexAssessment(state: .unsupported, reason: "网络来源暂不支持本机索引修复")
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return IntelligenceIndexAssessment(state: .unavailable, reason: "本地文件当前不可访问")
        }
        let assets = (try? await intelligenceStore.assets.fetchForMedia(media.id)) ?? []
        guard let asset = assets.first else {
            return IntelligenceIndexAssessment(state: .missing, reason: "尚未建立 AI 索引")
        }
        if asset.status != "ready" || asset.embeddingCount == 0 {
            return IntelligenceIndexAssessment(state: .stale, reason: "AI 索引不完整，需要重新建立")
        }
        return IntelligenceIndexAssessment(state: .current, reason: "AI 索引完整")
    }
}
