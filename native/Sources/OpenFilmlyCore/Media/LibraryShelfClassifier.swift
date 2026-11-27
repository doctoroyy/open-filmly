import Foundation

/// 互斥的媒体库货架分类器，逐条移植自 Flutter `lib/data/models/library_shelf.dart`
/// 的 `LibraryShelfClassifier`：路径特征优先，其次 zh-CN TMDB 题材，最后按 MediaType 兜底。
///
/// 未匹配 TMDB 的条目与明显的非影音内容（课程 / 源码 / 样片）统一归入「其他」，
/// 不允许污染「电影 / 电视剧」主墙。
///
/// 正则移植说明：Dart（非 unicode 模式）的 `\b` / `\d` 只认 ASCII 词字符与数字，
/// 而 ICU 的 `\b` 会把中日韩文字也当作词字符（导致「学习vue教程」这类标题漏判），
/// 因此这里统一改写成显式的 ASCII 环视断言与 `[0-9]`，保证与 Flutter 判定结果一致。
public enum LibraryShelfClassifier {
    /// ASCII 词字符前界（等价于 Dart `\b` 出现在词字符之前）。
    private static let wb = #"(?<![A-Za-z0-9_])"#
    /// ASCII 词字符后界（等价于 Dart `\b` 出现在词字符之后）。
    private static let we = #"(?![A-Za-z0-9_])"#

    private static func regex(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        // 模式均为编译期常量，构造失败属于编程错误。
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    // 仅目录级动漫信号。裸「动画」不用于自由文本，否则会误伤 CSS/Vue/React 教程
    //（「过渡和动画」「动画插件」）。
    private static let pathAnimeFolder = regex(#"(?:^|[/\\])(?:动漫|动画片|番剧|anime|アニメ)(?:[/\\]|$)"#)
    private static let pathVariety = regex(#"综艺|variety|真人秀"#)
    private static let pathConcert = regex(#"演唱会|concert|live\s*tour|巡演"#)
    private static let pathDocumentary = regex(#"纪录片|documentary"#)

    // 课程 / 编程教学 / 非影音杂项 → 其他。
    private static let nonMediaCourse = regex(
        #"课件|教程|教育|大师课|源码|前端|后端|小程序|编程|有声书|听书|软件|系统镜像|"#
            + "\(wb)css3?\(we)|\(wb)html5?\(we)|\(wb)vue\(we)|\(wb)react\(we)|"
            + "\(wb)javascript\(we)|\(wb)typescript\(we)|"
            + "\(wb)node\\.?js\(we)|\(wb)webpack\(we)|\(wb)nuxt\(we)|\(wb)scss\(we)|"
            + "\(wb)animate\\.css\(we)|"
            + "\(wb)ubuntu\(we)|\(wb)windows\(we)|\\.iso\(we)|\(wb)sample\(we)|\(wb)trailer\(we)|"
            + #"渡一|慕课|网易云课堂|极客时间"#
    )

    // 标题级动漫信号（题材本身较弱时使用）。
    private static let titleAnime = regex(#"anime|アニメ|番剧|OVA|OAD"#)
    private static let titleConcert = regex(#"演唱会|concert|live\s*(in|at|tour)|巡演|live album"#)

    /// UI / Web 语境下的「动画」措辞，并非动漫。
    private static let uiAnimationNoise = regex(
        #"过渡和动画|动画插件|动画事件|动画案例|简单动画|"#
            + #"css3?\s*动画|react\s*动画|vue\s*动画|js\s*动画|"#
            + #"路由切换动画|交互动画"#
    )

    /// 带编号的课时 / 章节标题：「02 CSS3…」「1 1 React…」「第3讲」。
    private static let lessonTitle = regex(
        #"^(?:[0-9]{1,2}(?:[\s._\-]+[0-9]{1,2}){0,3}[\s._\-]+|"#
            + #"第[一二三四五六七八九十百0-9]+[讲章节课课次])"#,
        caseInsensitive: false
    )

    private static let japaneseKana = regex(#"[\u3040-\u30ff]"#, caseInsensitive: false)

    /// TMDB `language=zh-CN` 下存储的题材名。
    private static let genreAnime: [String] = ["动画", "animation"]
    private static let genreDocumentary: [String] = ["纪录", "纪录片", "documentary"]
    private static let genreVariety: [String] = ["真人秀", "脱口秀", "reality", "talk show", "talk-show"]
    private static let genreMusic: [String] = ["音乐", "music"]

    // MARK: 结果缓存（对应 Dart 侧的 Expando 缓存）

    private struct CacheKey: Hashable {
        let title: String
        let path: String
        let fullPath: String?
        let genres: [String]
        let hasTmdbMatch: Bool
        let type: MediaType
    }

    private final class ShelfCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [CacheKey: LibraryShelf] = [:]

        func value(for key: CacheKey) -> LibraryShelf? {
            lock.lock()
            defer { lock.unlock() }
            return storage[key]
        }

        func set(_ value: LibraryShelf, for key: CacheKey) {
            lock.lock()
            defer { lock.unlock() }
            if storage.count > 40_000 { storage.removeAll(keepingCapacity: true) }
            storage[key] = value
        }
    }

    private static let cache = ShelfCache()

    /// 为 [media] 指定唯一的互斥货架。
    public static func classify(_ media: Media) -> LibraryShelf {
        let key = CacheKey(
            title: media.title,
            path: media.path,
            fullPath: media.fullPath,
            genres: media.genres,
            hasTmdbMatch: media.tmdbId != nil,
            type: media.type
        )
        if let cached = cache.value(for: key) { return cached }
        let computed = computeShelf(media)
        cache.set(computed, for: key)
        return computed
    }

    private static func computeShelf(_ media: Media) -> LibraryShelf {
        let pathBlob = [media.path, media.fullPath].compactMap { $0 }.joined(separator: " ")
        let title = media.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let haystack = "\(pathBlob) \(title)"
        let genres = media.genres
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        // 0) 非娱乐类课程 / 杂项 / 样片一律 → 其他。
        if matches(nonMediaCourse, in: haystack)
            || matches(uiAnimationNoise, in: haystack)
            || matches(lessonTitle, in: title) {
            return .other
        }

        // 1) 路径特征（刮削前即可生效），题材专属目录优先。
        if matches(pathAnimeFolder, in: pathBlob) { return .anime }
        if matches(pathVariety, in: pathBlob) { return .variety }
        if matches(pathConcert, in: pathBlob) { return .concert }
        if matches(pathDocumentary, in: pathBlob) { return .documentary }

        // 2) 题材规则仅在 TMDB（或同等刮削）命中后生效，
        //    未匹配条目不能借助残留的空题材混进「电影」。
        if media.tmdbId != nil {
            if hasAnyGenre(genres, needles: genreAnime),
               matches(titleAnime, in: title)
                || matches(titleAnime, in: pathBlob)
                || media.type == .tv
                || looksLikeAnimeTitle(title) {
                return .anime
            }
            if hasAnyGenre(genres, needles: genreAnime) { return .anime }
            if hasAnyGenre(genres, needles: genreDocumentary) { return .documentary }
            if hasAnyGenre(genres, needles: genreVariety) { return .variety }
            if hasAnyGenre(genres, needles: genreMusic),
               matches(titleConcert, in: title) || matches(titleConcert, in: pathBlob) {
                return .concert
            }

            // 3) 已匹配：按 MediaType 落位。
            switch media.type {
            case .movie: return .movie
            case .tv: return .tv
            case .unknown: return .other
            }
        }

        // 4) 严格模式：没有 TMDB id → 其他。
        //    上面的目录标签（动漫 / 综艺 / …）仍然优先，保证整理好的目录在刮削完成前可用；
        //    「电影 / 电视剧」主货架必须有匹配。
        return .other
    }

    public static func matches(_ media: Media, shelf: LibraryShelf) -> Bool {
        classify(media) == shelf
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func hasAnyGenre(_ genres: [String], needles: [String]) -> Bool {
        for genre in genres {
            for needle in needles where genre == needle || genre.contains(needle) {
                return true
            }
        }
        return false
    }

    private static func looksLikeAnimeTitle(_ title: String) -> Bool {
        matches(japaneseKana, in: title)
    }
}
