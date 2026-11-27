package com.openfilmly.core.media

import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import java.util.concurrent.ConcurrentHashMap

/**
 * 互斥的媒体库货架分类器，逐条移植自 Flutter `lib/data/models/library_shelf.dart`
 * 的 `LibraryShelfClassifier`：路径特征优先，其次 zh-CN TMDB 题材，最后按 MediaType 兜底。
 *
 * 未匹配 TMDB 的条目与明显的非影音内容（课程 / 源码 / 样片）统一归入「其他」，
 * 不允许污染「电影 / 电视剧」主墙。
 *
 * 正则移植说明（保证 JVM 单测与 Android ICU 引擎下的判定都与 Dart 一致）：
 * - Dart（非 unicode 模式）的 `\b` / `\d` 只认 ASCII 词字符与数字，而 Android（ICU）与旧版 JDK 的 `\b`
 *   会把中日韩文字也当作词字符（导致「学习vue教程」这类标题漏判），这里统一改写成显式的 ASCII 环视断言与 `[0-9]`；
 * - Dart 的 `\s` 是 Unicode 空白，而 JDK 默认只认 ASCII 空白，这里展开成显式字符集；
 * - Dart 的忽略大小写只在 ASCII 范围内折叠：这里先把待匹配文本的 `A-Z` 折成小写，再用全小写、
 *   不带忽略大小写标志的模式去匹配，避免各引擎的 Unicode 大小写折叠差异。
 */
object LibraryShelfClassifier {
    /** ASCII 词字符前界（等价于 Dart `\b` 出现在词字符之前）。 */
    private const val WB = "(?<![A-Za-z0-9_])"

    /** ASCII 词字符后界（等价于 Dart `\b` 出现在词字符之后）。 */
    private const val WE = "(?![A-Za-z0-9_])"

    /** Dart `\s`（ECMAScript 的 WhiteSpace + LineTerminator）包含的字符，可直接放进字符集。 */
    private const val S_CHARS =
        "\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"

    /** Dart `\s`。 */
    private const val S = "[$S_CHARS]"

    // 仅目录级动漫信号。裸「动画」不用于自由文本，否则会误伤 CSS/Vue/React 教程
    //（「过渡和动画」「动画插件」）。
    private val pathAnimeFolder = Regex("""(?:^|[/\\])(?:动漫|动画片|番剧|anime|アニメ)(?:[/\\]|$)""")
    private val pathVariety = Regex("综艺|variety|真人秀")
    private val pathConcert = Regex("演唱会|concert|live$S*tour|巡演")
    private val pathDocumentary = Regex("纪录片|documentary")

    // 课程 / 编程教学 / 非影音杂项 → 其他。
    private val nonMediaCourse = Regex(
        "课件|教程|教育|大师课|源码|前端|后端|小程序|编程|有声书|听书|软件|系统镜像|" +
            "${WB}css3?$WE|${WB}html5?$WE|${WB}vue$WE|${WB}react$WE|" +
            "${WB}javascript$WE|${WB}typescript$WE|" +
            "${WB}node\\.?js$WE|${WB}webpack$WE|${WB}nuxt$WE|${WB}scss$WE|" +
            "${WB}animate\\.css$WE|" +
            "${WB}ubuntu$WE|${WB}windows$WE|\\.iso$WE|${WB}sample$WE|${WB}trailer$WE|" +
            "渡一|慕课|网易云课堂|极客时间"
    )

    // 标题级动漫信号（题材本身较弱时使用）。
    private val titleAnime = Regex("anime|アニメ|番剧|ova|oad")
    private val titleConcert = Regex("演唱会|concert|live$S*(in|at|tour)|巡演|live album")

    /** UI / Web 语境下的「动画」措辞，并非动漫。 */
    private val uiAnimationNoise = Regex(
        "过渡和动画|动画插件|动画事件|动画案例|简单动画|" +
            "css3?$S*动画|react$S*动画|vue$S*动画|js$S*动画|" +
            "路由切换动画|交互动画"
    )

    /** 带编号的课时 / 章节标题：「02 CSS3…」「1 1 React…」「第3讲」。原模式区分大小写，且不含字母。 */
    private val lessonTitle = Regex(
        "^(?:[0-9]{1,2}(?:[$S_CHARS._\\-]+[0-9]{1,2}){0,3}[$S_CHARS._\\-]+|" +
            "第[一二三四五六七八九十百0-9]+[讲章节课课次])"
    )

    /** TMDB `language=zh-CN` 下存储的题材名。 */
    private val genreAnime = listOf("动画", "animation")
    private val genreDocumentary = listOf("纪录", "纪录片", "documentary")
    private val genreVariety = listOf("真人秀", "脱口秀", "reality", "talk show", "talk-show")
    private val genreMusic = listOf("音乐", "music")

    // ── 结果缓存（对应 Dart 侧的 Expando 缓存）：每次重建媒体库快照都会对全库分类，相同输入直接复用 ──

    private data class CacheKey(
        val title: String,
        val path: String,
        val fullPath: String?,
        val genres: List<String>,
        val hasTmdbMatch: Boolean,
        val type: MediaType,
    )

    private const val MAX_CACHE_ENTRIES = 40_000
    private val cache = ConcurrentHashMap<CacheKey, LibraryShelf>()

    /** 为 [media] 指定唯一的互斥货架。纯函数（带结果缓存），可在任意线程调用。 */
    fun classify(media: Media): LibraryShelf {
        val key = CacheKey(media.title, media.path, media.fullPath, media.genres, media.tmdbId != null, media.type)
        cache[key]?.let { return it }
        val computed = computeShelf(media)
        if (cache.size > MAX_CACHE_ENTRIES) cache.clear()
        cache[key] = computed
        return computed
    }

    private fun computeShelf(media: Media): LibraryShelf {
        val pathBlob = listOfNotNull(media.path, media.fullPath).joinToString(" ")
        val title = media.title.trim()
        // 仅用于正则匹配的 ASCII 小写副本（见类注释）。
        val pathBlobFolded = foldAscii(pathBlob)
        val titleFolded = foldAscii(title)
        val haystackFolded = "$pathBlobFolded $titleFolded"
        val genres = media.genres.map { it.trim().lowercase() }.filter { it.isNotEmpty() }

        // 0) 非娱乐类课程 / 杂项 / 样片一律 → 其他。
        if (nonMediaCourse.containsMatchIn(haystackFolded) ||
            uiAnimationNoise.containsMatchIn(haystackFolded) ||
            lessonTitle.containsMatchIn(title)
        ) {
            return LibraryShelf.OTHER
        }

        // 1) 路径特征（刮削前即可生效），题材专属目录优先。
        if (pathAnimeFolder.containsMatchIn(pathBlobFolded)) return LibraryShelf.ANIME
        if (pathVariety.containsMatchIn(pathBlobFolded)) return LibraryShelf.VARIETY
        if (pathConcert.containsMatchIn(pathBlobFolded)) return LibraryShelf.CONCERT
        if (pathDocumentary.containsMatchIn(pathBlobFolded)) return LibraryShelf.DOCUMENTARY

        // 2) 题材规则仅在 TMDB（或同等刮削）命中后生效，
        //    未匹配条目不能借助残留的空题材混进「电影」。
        if (media.tmdbId != null) {
            // Flutter 这里先判「动画题材 + 标题/路径/类型佐证」再判「动画题材」，两步结果相同，合并为一步。
            if (hasAnyGenre(genres, genreAnime)) return LibraryShelf.ANIME
            if (hasAnyGenre(genres, genreDocumentary)) return LibraryShelf.DOCUMENTARY
            if (hasAnyGenre(genres, genreVariety)) return LibraryShelf.VARIETY
            if (hasAnyGenre(genres, genreMusic) &&
                (titleConcert.containsMatchIn(titleFolded) || titleConcert.containsMatchIn(pathBlobFolded))
            ) {
                return LibraryShelf.CONCERT
            }

            // 3) 已匹配：按 MediaType 落位。
            return when (media.type) {
                MediaType.MOVIE -> LibraryShelf.MOVIE
                MediaType.TV -> LibraryShelf.TV
                MediaType.UNKNOWN -> LibraryShelf.OTHER
            }
        }

        // 4) 严格模式：没有 TMDB id → 其他。
        //    上面的目录标签（动漫 / 综艺 / …）仍然优先，保证整理好的目录在刮削完成前可用；
        //    「电影 / 电视剧」主货架必须有匹配。
        return LibraryShelf.OTHER
    }

    fun matches(media: Media, shelf: LibraryShelf): Boolean = classify(media) == shelf

    private fun hasAnyGenre(genres: List<String>, needles: List<String>): Boolean {
        for (genre in genres) {
            for (needle in needles) {
                if (genre == needle || genre.contains(needle)) return true
            }
        }
        return false
    }

    /** 只把 ASCII 大写字母折成小写，其余字符原样保留（等价于 Dart 非 unicode 正则的忽略大小写范围）。 */
    private fun foldAscii(text: String): String {
        var needsFold = false
        for (ch in text) {
            if (ch in 'A'..'Z') {
                needsFold = true
                break
            }
        }
        if (!needsFold) return text
        val out = CharArray(text.length)
        for (i in text.indices) {
            val ch = text[i]
            out[i] = if (ch in 'A'..'Z') ch + 32 else ch
        }
        return String(out)
    }
}
