import Foundation

// 播放器页的纯逻辑部分（1:1 对齐 Flutter `player_page.dart` / `subtitle_preference.dart` /
// `external_subtitle_finder.dart` / `smart_skip_service.dart`），放在 Core 里以便单元测试。

// MARK: - 外挂字幕标签

public extension ExternalSubtitleFinder {
    /// 播放器字幕面板里的外挂字幕标签，例如 `外挂 · 简体中文 (Movie.chs.srt)`。
    static func playerLabel(fileName: String, language: String?) -> String {
        let langLabel: String?
        switch language?.lowercased() {
        case "chs", "zh", "zh-cn", "chi", "cn", "sc": langLabel = "简体中文"
        case "cht", "zh-tw", "zh-hk", "tc": langLabel = "繁体中文"
        case "en", "eng": langLabel = "English"
        case "ja", "jp", "jpn": langLabel = "日本語"
        case "ko", "kor": langLabel = "한국어"
        case .some(let other): langLabel = other
        case nil: langLabel = nil
        }
        guard let langLabel else { return "外挂 · \(fileName)" }
        return "外挂 · \(langLabel) (\(fileName))"
    }
}

// MARK: - 字幕自动选择

/// 新打开一个媒体时自动选中的字幕（内嵌轨或外挂文件）。
public enum PreferredSubtitleSelection: Equatable, Sendable {
    case embedded(PlaybackTrack)
    case external(PlaybackSubtitleSource)

    /// 用于避免对同一条字幕重复应用。
    public var key: String {
        switch self {
        case .embedded(let track): return "embedded:\(track.id)"
        case .external(let source): return "external:\(source.uri)"
        }
    }
}

public extension SubtitlePreference {
    /// 综合语言与标题给内嵌 / 外挂字幕打分并选出最优项（对齐 Flutter `SubtitlePreference.choose`）：
    /// 简体中文 > 其他中文 > 任意外挂；没有中文内嵌轨时不去替换播放器默认选择。
    static func choose(
        embedded: [PlaybackTrack],
        external: [PlaybackSubtitleSource]
    ) -> PreferredSubtitleSelection? {
        var best: (selection: PreferredSubtitleSelection, score: Int)?
        func consider(_ selection: PreferredSubtitleSelection, _ score: Int) {
            guard score > 0 else { return }
            // 严格大于：同分时保留先出现的候选（外挂优先于内嵌，且各自保持原有顺序）。
            if best == nil || score > best!.score {
                best = (selection, score)
            }
        }
        for file in external {
            consider(.external(file), score(language: file.language, title: file.title, external: true))
        }
        for track in embedded where !track.isExternal {
            guard track.id != "-1", track.id != "no", track.id != "auto" else { continue }
            consider(.embedded(track), score(language: track.language, title: track.title, external: false))
        }
        return best?.selection
    }

    internal static func score(language: String?, title: String?, external: Bool) -> Int {
        let metadata = "\(language ?? "") \(title ?? "")".lowercased()
        let compact = metadata.replacingOccurrences(of: #"[\s_.\-]+"#, with: "", options: .regularExpression)

        let simplifiedHints = ["chs", "zhcn", "zhhans", "hans", "sc", "simplified", "简体", "简中"]
        if simplifiedHints.contains(where: compact.contains) {
            return external ? 420 : 400
        }
        let chineseHints = [
            "cht", "zhtw", "zhhant", "hant", "tc", "traditional", "繁体", "繁中", "中文", "chinese", "chi", "zho", "zh",
        ]
        if chineseHints.contains(where: compact.contains) {
            return external ? 320 : 300
        }
        // 没有中文可选时仍然加载同目录外挂字幕，但不要用任意语言的内嵌轨替换播放器默认值。
        return external ? 100 : 0
    }
}

// MARK: - 本地字幕文件编码归一化

/// 把本地外挂字幕转成 UTF-8 临时文件再交给播放内核。
///
/// VLC 被固定为 `subsdec-encoding=UTF-8`，直接喂 GBK / GB18030 文件会渲染成乱码并拖慢字幕渲染。
public final class SubtitleFileNormalizer: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: URL] = [:]
    private let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("open-filmly-subtitles", isDirectory: true)
    }

    /// 返回 [source] 的 UTF-8 副本路径（同一源文件只转码一次）。
    public func normalizedCopy(of source: URL) throws -> URL {
        let key = source.standardizedFileURL.path
        lock.lock()
        if let cached = cache[key], FileManager.default.fileExists(atPath: cached.path) {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let raw = try Data(contentsOf: source)
        let normalized = SubtitleTextNormalizer.toUtf8Data(raw)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = source.lastPathComponent.isEmpty ? "subtitle.srt" : source.lastPathComponent
        let target = directory.appendingPathComponent("\(Self.stableHash(key))-\(name)")
        try normalized.write(to: target, options: .atomic)

        lock.lock()
        cache[key] = target
        lock.unlock()
        return target
    }

    /// 删除本次会话生成的全部临时字幕。
    public func cleanup() {
        lock.lock()
        let files = Array(cache.values)
        cache.removeAll()
        lock.unlock()
        for file in files {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func stableHash(_ text: String) -> String {
        // FNV-1a 64 位：只为生成稳定且不冲突的临时文件名。
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }
}

// MARK: - 播放地址分类

public enum PlaybackUriClassifier {
    /// 是否为网络地址（决定是否显示传输速率等）。
    public static func isNetworkUri(_ uri: String) -> Bool {
        let lower = uri.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("smb://")
            || lower.hasPrefix("webdav://") || lower.hasPrefix("webdavs://")
    }

    /// 本地媒体返回文件系统路径，网络地址返回 `nil`。
    public static func localFilePath(_ uri: String) -> String? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("file://") {
            return URL(string: trimmed)?.path ?? String(trimmed.dropFirst("file://".count)).removingPercentEncoding
        }
        if trimmed.hasPrefix("/") { return trimmed }
        if let scheme = URL(string: trimmed)?.scheme, !scheme.isEmpty { return nil }
        if trimmed.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*://"#, options: .regularExpression) != nil { return nil }
        return trimmed
    }
}

// MARK: - 文案格式化

public enum PlayerFormatting {
    public static let speedPresets: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]
    public static let minRate: Double = 0.25
    public static let maxRate: Double = 4.0
    public static let rateStep: Double = 0.1

    /// 把倍速限制到 0.25–4.0 并保留两位小数。
    public static func clampRate(_ rate: Double) -> Double {
        let clamped = min(maxRate, max(minRate, rate))
        return (clamped * 100).rounded() / 100
    }

    /// `1x` / `1.25x` / `0.5x`（对齐 Flutter `_formatRate`：整数不带小数，其余固定两位）。
    public static func formatRate(_ rate: Double) -> String {
        if rate == rate.rounded() {
            return "\(Int(rate))x"
        }
        return String(format: "%.2fx", rate)
    }

    /// `mm:ss`，超过一小时为 `h:mm:ss`。
    public static func formatDuration(milliseconds: Int) -> String {
        PlaybackProgress.formatClock(milliseconds: milliseconds)
    }

    /// 伴看面板里的 `hh:mm:ss`（始终带小时）。
    public static func formatLongClock(milliseconds: Int) -> String {
        let total = max(0, milliseconds / 1000)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// 顶栏 / 加载浮层的传输速率文案。`bytesPerSecond <= 0` 且 [showZero] 为假时返回空串。
    public static func formatTransferRate(bytesPerSecond bps: Double, showZero: Bool) -> String {
        if bps >= 1024 * 1024 {
            return String(format: "%.1f MB/s", bps / (1024 * 1024))
        }
        if bps >= 1024 {
            return String(format: "%.0f KB/s", bps / 1024)
        }
        if bps > 0 {
            // 不足 1KB 也用 KB 作单位，避免单位来回跳。
            return String(format: "%.1f KB/s", bps / 1024)
        }
        return showZero ? "0 KB/s" : ""
    }

    /// `S01E03 - 标题`（与 Flutter `Episode.displayLabel` 一致，用连字符而非间隔号）。
    public static func episodeLabel(_ episode: Episode) -> String {
        let code = String(format: "S%02dE%02d", episode.seasonNumber, episode.episodeNumber)
        return episode.title.isEmpty ? code : "\(code) - \(episode.title)"
    }

    /// 选集面板里的分集标题：优先 TMDB 中文名；文件名里带压制组噪声时回退为「第N集」。
    public static func displayEpisodeTitle(_ episode: Episode, tmdbName: String?) -> String {
        if let tmdbName, !tmdbName.isEmpty { return tmdbName }
        let raw = episode.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return "第\(episode.episodeNumber)集" }
        if raw.range(
            of: "(rovers|amzn|ntb|web-?dl|bluray|x264|x265|1080p|720p)",
            options: [.regularExpression, .caseInsensitive]
        ) != nil {
            return "第\(episode.episodeNumber)集"
        }
        return raw
    }

    /// 音轨 / 字幕轨标签（对齐 Flutter `_audioTrackLabel` / `_subtitleTrackLabel`）。
    public static func trackLabel(_ track: PlaybackTrack, fallbackPrefix: String) -> String {
        if track.id == "-1" || track.id == "no" { return "关闭" }
        if track.id == "auto" { return "自动" }
        var parts: [String] = []
        if !track.title.isEmpty { parts.append(track.title) }
        if let language = track.language, !language.isEmpty { parts.append("(\(language))") }
        return parts.isEmpty ? "\(fallbackPrefix) \(track.id)" : parts.joined(separator: " ")
    }
}

// MARK: - 传输速率估算

/// 顶栏传输速率的估算器（对齐 Flutter `_sampleTransferRate`）。
///
/// 播放内核不暴露真实下载字节数，这里按「缓冲/播放时长增量 × 8 Mbps 名义码率」估算并做指数平滑。
public struct TransferRateEstimator: Sendable {
    public private(set) var bytesPerSecond: Double = 0
    private var lastSampleAt: Date?
    private var lastBufferMs: Int = 0
    private var lastPositionMs: Int = 0

    public init() {}

    public mutating func reset() {
        bytesPerSecond = 0
        lastSampleAt = nil
        lastBufferMs = 0
        lastPositionMs = 0
    }

    public mutating func sample(
        now: Date = Date(),
        bufferMs: Int,
        positionMs: Int,
        isPlaying: Bool,
        isBuffering: Bool,
        isOpening: Bool
    ) {
        let previousAt = lastSampleAt
        let previousBuffer = lastBufferMs
        let previousPosition = lastPositionMs
        lastSampleAt = now
        lastBufferMs = bufferMs
        lastPositionMs = positionMs
        guard let previousAt else { return }
        let dtMs = now.timeIntervalSince(previousAt) * 1000
        guard dtMs > 0 else { return }

        // 优先用缓冲前沿的增长（打开 / seek 时的真实下载进度），平稳播放时退回播放时长增长。
        let deltaBuffer = bufferMs - previousBuffer
        let deltaPosition = positionMs - previousPosition
        let advanceMs: Int
        if deltaBuffer > 0 {
            advanceMs = deltaBuffer
        } else if isPlaying, !isBuffering, deltaPosition > 0 {
            advanceMs = deltaPosition
        } else {
            advanceMs = 0
        }

        guard advanceMs > 0 else {
            // 加载中短暂保留上一次采样，卡顿超过 1.5s 才归零，避免在两个数据包之间闪成 0。
            if (isBuffering || isOpening), dtMs > 1500, bytesPerSecond != 0 {
                bytesPerSecond = 0
            }
            return
        }

        let assumedBitsPerSecond = 8.0 * 1000 * 1000
        let bytes = (Double(advanceMs) / 1000.0) * (assumedBitsPerSecond / 8.0)
        let bps = bytes / (dtMs / 1000.0)
        let smoothed = bytesPerSecond <= 0 ? bps : (bytesPerSecond * 0.55 + bps * 0.45)
        bytesPerSecond = min(max(0, smoothed), 200 * 1024 * 1024)
    }
}

// MARK: - 选集面板分页

/// 选集面板的季 / 页计算（按 **集号** 每 10 集一页，而不是按列表下标）。
public struct PlayerEpisodePanelLayout: Equatable, Sendable {
    public let seasonNumbers: [Int]
    public let panelSeason: Int
    public let seasonEpisodes: [Episode]
    public let maxEpisodeNumber: Int
    public let pageCount: Int
    public let page: Int
    public let pageEpisodes: [Episode]

    public init(episodes: [Episode], requestedSeason: Int, requestedPage: Int) {
        var bySeason: [Int: [Episode]] = [:]
        for episode in episodes {
            bySeason[episode.seasonNumber, default: []].append(episode)
        }
        let numbers = bySeason.keys.sorted()
        seasonNumbers = numbers
        let season = numbers.contains(requestedSeason) ? requestedSeason : (numbers.first ?? requestedSeason)
        panelSeason = season
        let sorted = (bySeason[season] ?? []).sorted { $0.episodeNumber < $1.episodeNumber }
        seasonEpisodes = sorted
        let maxNumber = sorted.map(\.episodeNumber).max() ?? 0
        maxEpisodeNumber = maxNumber
        let count = maxNumber <= 0 ? 1 : min(99, max(1, (maxNumber + 9) / 10))
        pageCount = count
        let clampedPage = min(max(0, requestedPage), count - 1)
        page = clampedPage
        let start = clampedPage * 10 + 1
        let end = (clampedPage + 1) * 10
        pageEpisodes = sorted.filter { $0.episodeNumber >= start && $0.episodeNumber <= end }
    }

    /// 第 [index] 页的标签，例如 `1-10`、`21-24`。
    public func pageLabel(_ index: Int) -> String {
        let start = index * 10 + 1
        let end = min((index + 1) * 10, max(1, maxEpisodeNumber))
        return "\(start)-\(max(1, end))"
    }

    /// 某一集所在的页下标。
    public static func pageIndex(forEpisodeNumber number: Int) -> Int {
        number > 0 ? min(99, (number - 1) / 10) : 0
    }
}

// MARK: - 智能跳过片头片尾

/// 片头 / 片尾跳过区间。
public struct PlayerSmartSkipMarker: Equatable, Sendable {
    public let kind: String
    public let startMs: Int
    public let endMs: Int
    public let label: String

    public init(kind: String, startMs: Int, endMs: Int, label: String) {
        self.kind = kind
        self.startMs = startMs
        self.endMs = endMs
        self.label = label
    }

    /// 从结构片段推导可跳过区间（对齐 Flutter `SmartSkipService`，并兼容原生索引写入的 `kind`）。
    public static func markers(from segments: [ContentSegment]) -> [PlayerSmartSkipMarker] {
        segments.compactMap { segment in
            let title = segment.title.lowercased()
            let kind = segment.kind.lowercased()
            if kind == "intro" || kind == "recap" || kind == "opening"
                || title.contains("intro") || title.contains("opening") || title.contains("recap") {
                return PlayerSmartSkipMarker(kind: "intro", startMs: segment.startMs, endMs: segment.endMs, label: "跳过片头")
            }
            if kind == "credits" || kind == "outro"
                || title.contains("end credits") || title.contains("closing") {
                return PlayerSmartSkipMarker(kind: "outro", startMs: segment.startMs, endMs: segment.endMs, label: "跳过片尾")
            }
            return nil
        }
    }

    /// 当前位置命中的跳过区间（区间末尾留 1.5s，避免按钮一闪而过）。
    public static func active(in markers: [PlayerSmartSkipMarker], positionMs: Int) -> PlayerSmartSkipMarker? {
        markers.first { positionMs >= $0.startMs && positionMs < $0.endMs - 1500 }
    }
}

// MARK: - 起播分集选择

public enum PlayerEpisodeSelection {
    /// 在剧集详情页点「播放」时该打开哪一集：有进度则取最近观看的一集，否则取排序后的第一集。
    public static func episodeToOpen(
        episodes: [Episode],
        progressByMediaId: [String: PlaybackProgress]
    ) -> (episode: Episode, resumeMs: Int?)? {
        guard var target = episodes.first else { return nil }
        var resume: Int?
        var latest: Date?
        for episode in episodes {
            guard let progress = progressByMediaId[episode.id] else { continue }
            if latest == nil || progress.updatedAt > latest! {
                latest = progress.updatedAt
                target = episode
                resume = progress.hasResumePoint ? progress.positionMs : nil
            }
        }
        return (target, resume)
    }
}
