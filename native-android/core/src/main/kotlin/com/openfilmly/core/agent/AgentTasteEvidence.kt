package com.openfilmly.core.agent

/** Chinese bigrams supply auditable evidence when a short synopsis literally overlaps a preference.
 * A missing match is neutral. Never infer that an unknown synopsis is a dislike. */
internal class AgentTasteEvidence(entries: List<AgentMemoryEntry>) {
    private val liked = mutableSetOf<String>()
    private val disliked = mutableSetOf<String>()

    init {
        for (entry in entries.take(20)) {
            if (entry.category !in setOf("preference", "rule") ||
                !(entry.key.contains("偏好") || entry.key.startsWith("排除")) ||
                AgentContextPolicy.hasLocation.containsMatchIn(entry.content)) continue
            for (clause in entry.content.take(160).split(AgentPreferenceIntent.clauseBreak)) {
                val avoid = entry.key.startsWith("排除") || AgentPreferenceIntent.negative.containsMatchIn(clause)
                val destination = if (avoid) disliked else liked
                val subject = clause.replace(AgentPreferenceIntent.negative, " ")
                    .replace(Regex("喜欢|爱看|偏爱|推荐|电影|观影|偏好"), " ")
                for (pair in subject.windowed(2)) {
                    if (pair.all { it in '一'..'龥' && it !in "的了和与在是有我" }) destination.add(pair)
                }
            }
        }
        liked.removeAll(disliked)
    }

    fun match(overview: String?): Match {
        if (overview.isNullOrBlank() || (liked.isEmpty() && disliked.isEmpty())) return Match(emptySet(), emptySet())
        val text = overview.take(200)
        val hits = mutableSetOf<String>()
        val misses = mutableSetOf<String>()
        for (i in 1 until text.length) {
            val pair = text.substring(i - 1, i + 1)
            if (pair in liked) hits += pair
            if (pair in disliked) misses += pair
        }
        return Match(hits, misses)
    }

    data class Match(val hits: Set<String>, val misses: Set<String>) {
        val score: Int get() = (hits.size - misses.size).coerceIn(-3, 3)
        val supported: Boolean get() = hits.isNotEmpty() && misses.isEmpty()
    }
}
