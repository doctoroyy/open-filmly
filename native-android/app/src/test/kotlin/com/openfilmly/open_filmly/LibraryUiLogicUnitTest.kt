package com.openfilmly.open_filmly

import androidx.compose.ui.unit.dp
import com.openfilmly.open_filmly.ui.screens.LibraryArtworkSource
import com.openfilmly.open_filmly.ui.screens.LibraryTmdbImageSize
import com.openfilmly.open_filmly.ui.screens.libraryPosterGridColumnCount
import com.openfilmly.open_filmly.ui.screens.libraryRatingBadgeText
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** 首页 / 海报墙里与 Flutter 对齐的纯逻辑：图片地址解析、网格列数、评分角标。 */
class LibraryUiLogicUnitTest {

    @Test
    fun `artwork url resolution matches flutter networkUrl`() {
        // 完整 URL 原样使用。
        assertEquals(
            "https://image.tmdb.org/t/p/w500/abc.jpg",
            LibraryArtworkSource.networkUrl("https://image.tmdb.org/t/p/w500/abc.jpg")
        )
        // 单段相对路径按尺寸拼接。
        assertEquals(
            "https://image.tmdb.org/t/p/w780/bd.jpg",
            LibraryArtworkSource.networkUrl(" /bd.jpg ", LibraryTmdbImageSize.W780)
        )
        // 自定义镜像：相对路径与历史库里的官方地址都重写到镜像，尾部斜杠被归一化。
        val mirror = "https://img.example.cn/tmdb//"
        assertEquals(
            "https://img.example.cn/tmdb/w500/abc.jpg",
            LibraryArtworkSource.networkUrl("/abc.jpg", imageBaseUrl = mirror)
        )
        assertEquals(
            "https://img.example.cn/tmdb/w500/abc.jpg",
            LibraryArtworkSource.networkUrl("https://image.tmdb.org/t/p/w500/abc.jpg", imageBaseUrl = mirror)
        )
        assertEquals(
            "https://img.example.cn/tmdb/original/abc.jpg",
            LibraryArtworkSource.networkUrl("http://image.tmdb.org/t/p/original/abc.jpg", imageBaseUrl = mirror)
        )
        // 非 TMDB 的地址不重写；不合法的镜像地址回退官方域名。
        assertEquals(
            "https://emby.local/Items/1/Images/Primary",
            LibraryArtworkSource.networkUrl("https://emby.local/Items/1/Images/Primary", imageBaseUrl = mirror)
        )
        assertEquals(
            "https://image.tmdb.org/t/p/w500/abc.jpg",
            LibraryArtworkSource.networkUrl("/abc.jpg", imageBaseUrl = "ftp://bad")
        )
        assertNull(LibraryArtworkSource.normalizeImageBaseUrl("   "))
        assertNull(LibraryArtworkSource.normalizeImageBaseUrl("not a url"))
        assertEquals("http://10.0.0.2:8080/t/p", LibraryArtworkSource.normalizeImageBaseUrl(" http://10.0.0.2:8080/t/p/ "))

        // 多段绝对路径是本地文件，不是网络地址。
        assertNull(LibraryArtworkSource.networkUrl("/storage/emulated/0/Movies/poster.jpg"))
        assertEquals(
            LibraryArtworkSource.LocalFile("/storage/emulated/0/Movies/poster.jpg"),
            LibraryArtworkSource.resolve("/storage/emulated/0/Movies/poster.jpg")
        )
        assertEquals(
            LibraryArtworkSource.LocalFile("/data/a b/poster.jpg"),
            LibraryArtworkSource.resolve("file:///data/a%20b/poster.jpg")
        )
        assertEquals(
            LibraryArtworkSource.Remote("https://image.tmdb.org/t/p/w500/abc.jpg"),
            LibraryArtworkSource.resolve("/abc.jpg")
        )
        // 空串 / 占位协议没有可加载的图片。
        assertNull(LibraryArtworkSource.resolve(null))
        assertNull(LibraryArtworkSource.resolve("  "))
        assertNull(LibraryArtworkSource.resolve("poster://interstellar"))
        assertNull(LibraryArtworkSource.networkUrl("/"))
    }

    @Test
    fun `poster grid column count matches flutter responsive grid`() {
        fun mobile(width: Int) =
            libraryPosterGridColumnCount(width.dp, targetItemWidth = 106.dp, spacing = 12.dp, minColumns = 3)
        // 402dp 宽的手机：内容区 370 → 3 列。
        assertEquals(3, mobile(370))
        assertEquals(3, mobile(328))
        assertEquals(3, mobile(200))
        assertEquals(4, mobile(460))
        assertEquals(5, mobile(578))
        assertEquals(8, mobile(2000))
        assertEquals(3, mobile(0))
        // 默认参数（目标 160、间距 16、2～8 列）。
        assertEquals(2, libraryPosterGridColumnCount(300.dp))
        assertEquals(4, libraryPosterGridColumnCount(700.dp))
    }

    @Test
    fun `rating badge text is one decimal and hidden when unrated`() {
        assertEquals("8.4", libraryRatingBadgeText("8.381"))
        assertEquals("7.0", libraryRatingBadgeText("7"))
        assertEquals("N/A", libraryRatingBadgeText("N/A"))
        assertNull(libraryRatingBadgeText(null))
        assertNull(libraryRatingBadgeText(""))
        assertNull(libraryRatingBadgeText("0"))
        assertNull(libraryRatingBadgeText("0.0"))
    }
}
