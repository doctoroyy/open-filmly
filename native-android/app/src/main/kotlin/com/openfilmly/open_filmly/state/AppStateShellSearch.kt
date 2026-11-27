package com.openfilmly.open_filmly.state

import com.openfilmly.core.intelligence.LibraryQuickSearchResult
import com.openfilmly.core.intelligence.LibraryQuickSearchService
import com.openfilmly.core.media.MediaSort
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.MediaType
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * 全局搜索浮层与命令面板的取数（对应 Flutter `mediaSearchProvider` / `askFilmlyProvider` /
 * `recentlyWatchedMediaProvider` + `recentMediaProvider`）。
 *
 * 片名检索走 `appState.librarySnapshot`，与首页 / 海报墙同一口径（同一剧集多来源已去重）。
 * 一次浮层会话持有一个实例：向量表只加载一次，之后每次按键都在内存里检索。
 */
internal class ShellSearchSession(private val state: AppState) {
    private val quickSearch = LibraryQuickSearchService(state.mediaRepository, state.intelStore)

    /**
     * 等价 `mediaSearchProvider(query)`（Flutter `MediaRepository.search`）：
     * 在去重后的媒体库里按关键词检索，按最近入库排序，最多 24 条。
     */
    suspend fun searchMedia(query: String, limit: Int = 24): List<Media> {
        val term = query.trim()
        if (term.isEmpty()) return emptyList()
        val snapshot = state.librarySnapshot
        return withContext(Dispatchers.Default) {
            snapshot.browse(searchTerm = term, sort = MediaSort.RECENTLY_ADDED, limit = limit)
        }
    }

    /** 等价 `askFilmlyProvider(query)`（Flutter `SemanticSearchService.search`）：纯本地混合检索。 */
    suspend fun quickSearch(query: String, limit: Int = 24): List<LibraryQuickSearchResult> {
        val matches = searchMedia(query, limit)
        return withContext(Dispatchers.Default) {
            quickSearch.search(query, mediaMatches = matches, limit = limit)
        }
    }

    /** 命令面板空状态的「RECENT」：最近观看优先，其次最近入库，去重后最多 [limit] 条。 */
    fun recentDestinations(limit: Int = 3): List<LibraryQuickSearchResult> {
        val seen = HashSet<String>()
        val output = ArrayList<LibraryQuickSearchResult>()
        val candidates = state.libraryContinueWatching.map { it.media } + state.librarySnapshot.recentlyAdded
        for (media in candidates) {
            if (!seen.add(media.id)) continue
            output += LibraryQuickSearchResult(
                title = media.title,
                snippet = media.overview?.trim()?.takeIf { it.isNotEmpty() }
                    ?: if (media.type == MediaType.TV) "TV series" else "Movie",
                reason = "Recent destination",
                score = 1.0,
                mediaId = media.id,
                year = media.year.takeIf { it.isNotEmpty() },
            )
            if (output.size >= limit) break
        }
        return output
    }
}
