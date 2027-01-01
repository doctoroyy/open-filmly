package com.openfilmly.core.agent

import com.openfilmly.core.database.MediaRepository
import com.openfilmly.core.database.PlaybackProgressRepository
import com.openfilmly.core.models.Media
import com.openfilmly.core.models.PlaybackProgress
import kotlin.math.pow
import kotlin.math.sqrt

/** 按现有播放进度重算，清除进度即撤回相应信号。类型仅为排序加分，不能过滤影片。 */
internal class AgentViewingProfile private constructor(private val scores: Map<String, Double>) {
    fun score(media: Media): Double = genres(media).maxOfOrNull { scores[it] ?: 0.0 } ?: 0.0

    fun summary(): String = scores.entries.filter { it.value >= 0.1 }
        .sortedWith(compareByDescending<Map.Entry<String, Double>> { it.value }.thenBy { it.key })
        .take(3)
        .joinToString("、") { (genre, score) ->
            val strength = when {
                score >= 2.5 -> "强"
                score >= 1.0 -> "中"
                else -> "弱"
            }
            "$genre（$strength）"
        }

    companion object {
        // 只输出受控类型名。原始标签即便混有片名、路径或自定义分类，也不能出现在摘要中。
        private val labels = AgentDiscovery.GENRES.split('|').toSet()
        private val aliases = mapOf(
            "science fiction" to "科幻", "sci-fi" to "科幻", "mystery" to "悬疑", "crime" to "犯罪",
            "thriller" to "惊悚", "horror" to "恐怖", "action" to "动作", "comedy" to "喜剧",
            "romance" to "爱情", "animation" to "动画", "adventure" to "冒险", "fantasy" to "奇幻",
            "drama" to "剧情", "war" to "战争", "history" to "历史", "family" to "家庭",
            "music" to "音乐", "western" to "西部", "documentary" to "纪录", "纪录片" to "纪录",
        )

        private fun genres(media: Media): Set<String> = media.genres.mapNotNullTo(mutableSetOf()) {
            val label = it.trim().lowercase()
            if (label in labels) label else aliases[label]
        }

        private fun weight(record: PlaybackProgress, now: Long): Double {
            if (record.updatedAtEpochMs <= 0) return 0.0
            val fraction = record.fractionWatched
            val completion = when {
                record.completed -> 1.0
                record.positionMs < 300_000 || fraction < 0.25 -> return 0.0
                fraction >= 0.90 -> 1.0
                else -> fraction * fraction
            }
            val ageDays = (now - record.updatedAtEpochMs).coerceAtLeast(0L) / 86_400_000.0
            return completion * 0.5.pow(ageDays / 90.0)
        }

        suspend fun load(media: MediaRepository, progress: PlaybackProgressRepository): AgentViewingProfile {
            val now = System.currentTimeMillis()
            val records = progress.getAll()
            if (records.isEmpty()) return AgentViewingProfile(emptyMap())
            val parents = progress.episodeParentsWithProgress()
            val weights = mutableMapOf<String, Double>()
            for ((id, record) in records) {
                val mediaId = parents[id] ?: id
                val signal = weight(record, now)
                if (signal > (weights[mediaId] ?: 0.0)) weights[mediaId] = signal
            }
            val distinct = mutableMapOf<String, Pair<Set<String>, Double>>()
            for (item in media.findByIds(weights.keys)) {
                val genres = genres(item)
                if (genres.isEmpty()) continue
                val key = item.tmdbId?.takeIf { it > 0 }?.let { "tmdb:" + item.type.rawValue + ":" + it } ?: "id:" + item.id
                val weight = weights.getValue(item.id)
                if (weight > (distinct[key]?.second ?: 0.0)) distinct[key] = genres to weight
            }

            val evidence = mutableMapOf<String, MutableList<Double>>()
            for ((genres, weight) in distinct.values) {
                val contribution = weight / sqrt(genres.size.toDouble())
                for (genre in genres) evidence.getOrPut(genre) { mutableListOf() }.add(contribution)
            }
            return AgentViewingProfile(evidence.mapValues { (_, signals) ->
                // 一部作品最多贡献 0.75 分。多部不同作品的共同类型才能明显影响排序。
                val strongest = signals.max()
                minOf(4.0, 0.75 * strongest + 2.5 * (signals.sum() - strongest))
            })
        }
    }
}
