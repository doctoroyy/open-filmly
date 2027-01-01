package com.openfilmly.core.agent

import kotlin.math.sqrt

/**
 * Sparse projection of model-generated hypothetical synopses. Matching runs locally,
 * not by transmitting a user's library to a second provider. Hashes are feature IDs,
 * not encryption. One chat contributes at most one vote per direction per candidate.
 */
internal class AgentSceneMemory(private val examples: List<Example>) {
    data class Example(val session: String, val direction: Int, val weight: Double, val terms: Set<Long>)

    private val postings = buildMap<Long, MutableList<Int>> {
        for ((index, example) in examples.withIndex()) {
            for (term in example.terms) getOrPut(term) { mutableListOf() }.add(index)
        }
    }

    val available get() = postings.isNotEmpty()

    fun score(overview: String?): Double {
        if (!available || overview.isNullOrBlank()) return 0.0
        val query = features(overview)
        val matches = mutableMapOf<Int, Int>()
        for (term in query) for (index in postings[term].orEmpty()) {
            matches[index] = (matches[index] ?: 0) + 1
        }
        val votes = mutableMapOf<Pair<String, Int>, Double>()
        for ((index, count) in matches) {
            val example = examples[index]
            val cosine = count / sqrt(query.size.toDouble() * example.terms.size)
            val signal = example.weight * minOf(1.0, cosine / 0.14)
            val key = example.session to example.direction
            votes[key] = maxOf(votes[key] ?: 0.0, signal)
        }
        fun support(sign: Int): Double {
            val values = votes.filterKeys { it.second == sign }.values
            if (values.size < 2) return 0.0
            val strongest = values.maxOrNull() ?: return 0.0
            return minOf(4.0, 0.65 * strongest + 3.0 * (values.sum() - strongest))
        }
        return support(1) - support(-1)
    }

    companion object {
        fun features(text: String): Set<Long> {
            val tokens = mutableSetOf<Long>()
            val chars = text.take(180).lowercase()
            // Character and adjacent-pair features also handle scripts without word boundaries.
            for (c in chars) if (c.isLetter() && c.code > 127) {
                tokens += (-3750763034362895579L xor c.code.toLong()) * 1099511628211L
            }
            for (i in 1 until chars.length) {
                val a = chars[i - 1]
                val b = chars[i]
                if (a.isLetterOrDigit() && b.isLetterOrDigit()) {
                    val prime = 1099511628211L
                    val prefix = (-3750763034362895579L xor a.code.toLong()) * prime
                    tokens += (prefix xor b.code.toLong()) * prime
                }
            }
            return tokens
        }
    }
}
