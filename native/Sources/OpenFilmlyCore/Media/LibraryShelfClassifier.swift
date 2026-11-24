import Foundation

/// 互斥的媒体库侧边栏货架分类器（严格复刻 4 步优先分类规则）。
public enum LibraryShelfClassifier {
    private static let uiAnimationNoise = try! NSRegularExpression(
        pattern: #"(?i)\b(lottie|loading|spinner|splash|placeholder)\b"#
    )
    private static let lessonTitle = try! NSRegularExpression(
        pattern: #"(?i)(第\s*\d+\s*课|教程|公开课|lecture|tutorial)"#
    )
    private static let pathAnimeFolder = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[/\\])(动漫|动画|番剧|国漫|日漫|anime|bangumi|ova)(?:[/\\]|$)"#
    )
    private static let pathVariety = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[/\\])(综艺|真人秀|脱口秀|晚会|variety|talk.?show)(?:[/\\]|$)"#
    )
    private static let pathConcert = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[/\\])(演唱会|音乐会|live.?tour|concert)(?:[/\\]|$)"#
    )
    private static let pathDocumentary = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[/\\])(纪录片|记录片|documentary|bbc|nhk)(?:[/\\]|$)"#
    )

    private static let titleAnime = try! NSRegularExpression(
        pattern: #"(?i)(剧场版|番外|ova|oad|sp|anime)"#
    )
    private static let titleConcert = try! NSRegularExpression(
        pattern: #"(?i)(演唱会|音乐会|巡演|live|concert|tour)"#
    )

    private static let genreAnime: Set<String> = ["动画", "动漫", "animation", "anime"]
    private static let genreDocumentary: Set<String> = ["纪录", "纪录片", "documentary"]
    private static let genreVariety: Set<String> = ["真人秀", "脱口秀", "综艺", "reality", "talk", "variety"]
    private static let genreMusic: Set<String> = ["音乐", "music"]

    /// 按路径、刮削类型标签和媒体类型对单条 [Media] 进行互斥分类。
    public static func classify(_ media: Media) -> LibraryShelf {
        let pathBlob = [media.path, media.fullPath].compactMap { $0 }.joined(separator: " ")
        let haystack = "\(media.title) \(pathBlob)"

        // 0) 屏蔽明显的动效素材、教学课程视频噪声
        if matches(uiAnimationNoise, in: haystack) || matches(lessonTitle, in: media.title) {
            return .other
        }

        // 1) 目录结构特征优先（即使尚未完成 TMDB 刮削也能立即归类）
        if matches(pathAnimeFolder, in: pathBlob) { return .anime }
        if matches(pathVariety, in: pathBlob) { return .variety }
        if matches(pathConcert, in: pathBlob) { return .concert }
        if matches(pathDocumentary, in: pathBlob) { return .documentary }

        // 2) 仅在命中 TMDB（或同源元数据）后使用标签规则
        if let tmdbId = media.tmdbId, tmdbId > 0 {
            let genres = media.genres
            if hasAnyGenre(genres, needles: genreAnime) {
                if matches(titleAnime, in: media.title)
                    || matches(titleAnime, in: pathBlob)
                    || media.type == .tv
                    || looksLikeAnimeTitle(media.title) {
                    return .anime
                }
                return .anime
            }
            if hasAnyGenre(genres, needles: genreDocumentary) { return .documentary }
            if hasAnyGenre(genres, needles: genreVariety) { return .variety }
            if hasAnyGenre(genres, needles: genreMusic),
               matches(titleConcert, in: media.title) || matches(titleConcert, in: pathBlob) {
                return .concert
            }

            // 3) 按基本类型落入主货架
            switch media.type {
            case .movie: return .movie
            case .tv: return .tv
            case .unknown: return .other
            }
        }

        // 4) 未完成刮削的主媒体默认归入「其他」，防止未整理目录污染电影/剧集主墙
        return .other
    }

    public static func matches(_ media: Media, shelf: LibraryShelf) -> Bool {
        classify(media) == shelf
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func hasAnyGenre(_ genres: [String], needles: Set<String>) -> Bool {
        for g in genres {
            let lower = g.lowercased()
            for needle in needles {
                if lower == needle || lower.contains(needle) {
                    return true
                }
            }
        }
        return false
    }

    private static func looksLikeAnimeTitle(_ title: String) -> Bool {
        title.range(of: #"[\u3040-\u30ff]"#, options: .regularExpression) != nil
    }
}
