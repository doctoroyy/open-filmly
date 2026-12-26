package com.openfilmly.core.agent

import kotlinx.serialization.json.JsonObject

/** 把明确的筛选条件与用于排序的口味词分开。带书名号的片名不拆词。 */
internal object AgentDiscovery {
    private const val GENRES = "科幻|悬疑|犯罪|惊悚|恐怖|动作|喜剧|爱情|动画|冒险|奇幻|剧情|战争|历史|家庭|音乐|西部|纪录"
    private val refinementPrefix = Regex("""^(?:(?:这几部|这些|上面这些)(?:里|中)(?:面)?[，, ]*|其中)?(?:只保留|只要|只看|筛出)\s*""")

    /** 仅处理明确针对上一轮的筛选，不能把无法理解的追问变成全库操作。 */
    fun refinement(prompt: String): JsonObject? {
        val prefix = refinementPrefix.find(prompt) ?: return null
        return parse(prompt.removeRange(prefix.range)).takeIf { it.isNotEmpty() && "query" !in it }
    }

    fun parse(input: String, recommendation: Boolean = false, stripIntent: Boolean = true): JsonObject {
        val args = linkedMapOf<String, Any>()
        var text = input.trim()
        fun take(pattern: String): String? {
            val match = Regex(pattern, RegexOption.IGNORE_CASE).find(text) ?: return null
            text = text.removeRange(match.range).trim()
            return match.groupValues.getOrNull(1) ?: match.value
        }

        val title = take("""[《「“"](.+?)[》」”"]""")
        if (stripIntent) take("""^(?:请|帮我|给我|我想看|想看|我想|想要|推荐|找一下|找找|查找|找|搜索|搜一下|查一下|有没有|关于|今晚看|看什么|片荒|一下|recommend\b|search\b|find\b|\s)+""")
        val count = take("""(\d{1,2}|[一二两三四五六七八九十几])\s*部""")
        if (count != null && count != "几") {
            args["limit"] = count.toIntOrNull() ?: "零一二三四五六七八九十".indexOf(count.replace("两", "二"))
        }
        if (take("""不要看过|排除看过|未观看过|未观看|还没看过|没看过|没看|未看过|未看|unwatched\b""") != null) {
            args["unwatchedOnly"] = true
        }
        val rating = take("""(?<![\d.])(?:评分|至少|不低于)?\s*(10|[1-9](?:\.\d+)?)\s*分(?!钟)(?:以上|及以上|起)?""")
        val high = take("高评分|高分")
        if (rating != null) args["minRating"] = rating.toDouble()
        else if (high != null) args["minRating"] = 8.0

        val year = take("""((?:19|20)\d{2})年""")
        if (year != null) {
            if (take("以前|之前|及以前") == null) args["minYear"] = year.toInt()
            if (take("以后|之后|以来|及以后") == null) args["maxYear"] = year.toInt()
        }
        if (!recommendation) {
            if (take("""最近加入|新加入|新入库|recently\s*added""") != null) args["sortBy"] = "recent"
            else if ("unwatchedOnly" in args || "minRating" in args) args["sortBy"] = "rating"
        }
        take("""(?:不要|排除|不想看|不看)\s*($GENRES)(?:片)?""")?.let { args["excludeGenre"] = it }
        text = text.trim(' ', '，', '。', '？', '！', '?', '!', ',')
        val genre = take("""($GENRES)(?=片|电影|电视剧|剧集|剧$|的|\s|$)""")
        if (genre != null) args["genre"] = genre
        if (take("电视剧|剧集|^的*剧$") != null) args["mediaType"] = "tv"
        else if (take("电影|^的*片$") != null) args["mediaType"] = "movie"
        val rest = title ?: text.trim(' ', '的', '，', '。', '？', '?', '吧')
        if (rest.isNotEmpty()) args[if (recommendation) "preference" else "query"] = rest
        return AgentJson.wrap(args) as JsonObject
    }
}
