package com.openfilmly.core.agent

/** 针对上一条助手回复结果卡片的序号追问动作。 */
enum class AgentResultSelectionAction {
    PLAY,
    FAVORITE,
    UNFAVORITE,
}

/**
 * 解析针对上一轮结果卡片的短序号指令（如「播放第1部」「放第二部」「收藏第2个」「取消收藏第3部」）。
 * 仅在整句构成明确序号指令时命中，避免误拦截普通自然语言提问。
 */
data class AgentResultSelection(
    val action: AgentResultSelectionAction,
    /** 0-based 卡片下标。 */
    val ordinalIndex: Int,
) {
    companion object {
        private val PLAY_PREFIX = Regex(
            """^(?:帮我|请)?(?:直接|立刻|马上)?(?:播放|放|打开|看|接着看|继续看|继续播放|play)\s*第?\s*([1-9]|10|[一二两三四五六七八九十])\s*(?:部|个|条|项|位)?[吧啊呀！!。.]?$""",
            RegexOption.IGNORE_CASE,
        )
        private val PLAY_SUFFIX = Regex(
            """^第\s*([1-9]|10|[一二两三四五六七八九十])\s*(?:部|个|条|项|位)\s*(?:直接)?(?:播放|放|打开|看)[吧啊呀！!。.]?$""",
            RegexOption.IGNORE_CASE,
        )
        private val UNFAV_PREFIX = Regex(
            """^(?:帮我|请)?(?:把|将)?(?:取消收藏|移出收藏|unfavorite)\s*第?\s*([1-9]|10|[一二两三四五六七八九十])\s*(?:部|个|条|项|位)?[吧啊呀！!。.]?$""",
            RegexOption.IGNORE_CASE,
        )
        private val UNFAV_SUFFIX = Regex(
            """^(?:帮我|请)?(?:把|将)?第\s*([1-9]|10|[一二两三四五六七八九十])\s*(?:部|个|条|项|位)\s*(?:取消收藏|移出收藏)[吧啊呀！!。.]?$""",
            RegexOption.IGNORE_CASE,
        )
        private val FAV_PREFIX = Regex(
            """^(?:帮我|请)?(?:把|将)?(?:加入收藏|收藏|favorite)\s*第?\s*([1-9]|10|[一二两三四五六七八九十])\s*(?:部|个|条|项|位)?[吧啊呀！!。.]?$""",
            RegexOption.IGNORE_CASE,
        )
        private val FAV_SUFFIX = Regex(
            """^(?:帮我|请)?(?:把|将)?第\s*([1-9]|10|[一二两三四五六七八九十])\s*(?:部|个|条|项|位)\s*(?:加入收藏|收藏)[吧啊呀！!。.]?$""",
            RegexOption.IGNORE_CASE,
        )

        fun parse(input: String): AgentResultSelection? {
            val trimmed = input.trim()
            if (trimmed.isEmpty() || trimmed.length > 24) return null

            UNFAV_PREFIX.matchEntire(trimmed)?.let { m ->
                parseOrdinal(m.groupValues[1])?.let { return AgentResultSelection(AgentResultSelectionAction.UNFAVORITE, it - 1) }
            }
            UNFAV_SUFFIX.matchEntire(trimmed)?.let { m ->
                parseOrdinal(m.groupValues[1])?.let { return AgentResultSelection(AgentResultSelectionAction.UNFAVORITE, it - 1) }
            }
            FAV_PREFIX.matchEntire(trimmed)?.let { m ->
                parseOrdinal(m.groupValues[1])?.let { return AgentResultSelection(AgentResultSelectionAction.FAVORITE, it - 1) }
            }
            FAV_SUFFIX.matchEntire(trimmed)?.let { m ->
                parseOrdinal(m.groupValues[1])?.let { return AgentResultSelection(AgentResultSelectionAction.FAVORITE, it - 1) }
            }
            PLAY_PREFIX.matchEntire(trimmed)?.let { m ->
                parseOrdinal(m.groupValues[1])?.let { return AgentResultSelection(AgentResultSelectionAction.PLAY, it - 1) }
            }
            PLAY_SUFFIX.matchEntire(trimmed)?.let { m ->
                parseOrdinal(m.groupValues[1])?.let { return AgentResultSelection(AgentResultSelectionAction.PLAY, it - 1) }
            }
            return null
        }

        private fun parseOrdinal(token: String): Int? = when (token) {
            "1", "一" -> 1
            "2", "二", "两" -> 2
            "3", "三" -> 3
            "4", "四" -> 4
            "5", "五" -> 5
            "6", "六" -> 6
            "7", "七" -> 7
            "8", "八" -> 8
            "9", "九" -> 9
            "10", "十" -> 10
            else -> null
        }
    }
}
