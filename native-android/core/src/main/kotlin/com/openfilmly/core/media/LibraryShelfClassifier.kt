package com.openfilmly.core.media

import com.openfilmly.core.models.LibraryShelf
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType

/**
 * 媒体库智能书架分类器。
 * 结合影片类型（movie/tv）、类型标签（genres）以及路径关键词自动划分书架。
 */
object LibraryShelfClassifier {
    private val animeKeywords = setOf("animation", "anime", "动画", "动漫", "番剧")
    private val documentaryKeywords = setOf("documentary", "纪录", "纪录片")
    private val varietyKeywords = setOf("variety", "reality", "talk", "game show", "综艺", "真人秀")
    private val concertKeywords = setOf("music", "concert", "live", "演唱会", "音乐会")

    fun classify(media: Media): LibraryShelf {
        val haystacks = (media.genres + media.path + media.title).joinToString(" ").lowercase()

        if (animeKeywords.any { haystacks.contains(it) }) return LibraryShelf.ANIME
        if (documentaryKeywords.any { haystacks.contains(it) }) return LibraryShelf.DOCUMENTARY
        if (concertKeywords.any { haystacks.contains(it) }) return LibraryShelf.CONCERT
        if (varietyKeywords.any { haystacks.contains(it) }) return LibraryShelf.VARIETY

        return when (media.type) {
            MediaType.MOVIE -> LibraryShelf.MOVIE
            MediaType.TV -> LibraryShelf.TV
            MediaType.UNKNOWN -> LibraryShelf.OTHER
        }
    }

    fun matches(media: Media, shelf: LibraryShelf): Boolean = classify(media) == shelf
}
