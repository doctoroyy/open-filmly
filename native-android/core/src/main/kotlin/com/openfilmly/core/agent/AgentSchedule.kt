package com.openfilmly.core.agent

/** A schedule grants a bounded read per day. The model supplies genres, never titles or IDs. */
internal data class AgentSchedule(val slots: List<String>, val name: String?) {
    companion object {
        private val day = Regex("(?:星期|周)[一二三四五六日天]")
        private val quote = Regex("""[「“《"]([^」”》"]{1,64})[」”》"]""")
        private val genre = Regex(AgentDiscovery.GENRES)

        fun parse(prompt: String): AgentSchedule? {
            if (!Regex("安排|选|挑|推荐").containsMatchIn(prompt)) return null
            val named = Regex("片单|合集").containsMatchIn(prompt) &&
                Regex("建|生成|做|整理").containsMatchIn(prompt) &&
                !Regex("(?:不要|别|不).{0,2}(?:建|生成|做|整理)").containsMatchIn(prompt)
            val label = if (named) quote.findAll(prompt).lastOrNull() else null
            val body = label?.let { prompt.removeRange(it.range) } ?: prompt
            val days = day.findAll(body).toList()
            if (days.size !in 2..4) return null
            val slots = days.mapIndexed { index, match ->
                body.substring(match.range.first, days.getOrNull(index + 1)?.range?.first ?: body.length)
                    .split(Regex("[，,；;。]?\\s*(?:再|并|然后)?(?:创建|建个|建一|建成|生成|整理成|做成)"), limit = 2)
                    .first().trim('，', ',', '。', ' ', '；', ';', '\n')
            }
            if (slots.any { day.matches(it) || AgentContextPolicy.hasLocation.containsMatchIn(it) }) return null
            return AgentSchedule(slots, label?.groupValues?.get(1)?.trim()?.takeIf { it.isNotEmpty() })
        }
    }

    private val explicit = slots.map { slot ->
        val allowed = slot.replace(Regex("(?:不要|不看|不想看|不想要|排除)\\s*(?:${AgentDiscovery.GENRES})"), "")
        genre.find(allowed)?.value
    }
    val requiresModel get() = explicit.any { it == null }
    val request get() = AgentModelRequest(listOf(
        AgentModelMessage(AgentModelRole.SYSTEM, "你是排片助手。按顺序为每个时段选择一个最符合要求的电影类型。" +
            "只输出JSON对象，genres是与时段一一对应的字符串数组。只能使用这些类型：${AgentDiscovery.GENRES}。"),
        AgentModelMessage(AgentModelRole.USER, slots.joinToString("\n") { it.take(160) }),
    ), temperature = 0.0, maxOutputTokens = 96)

    fun resolve(text: String?): List<String>? {
        if (!requiresModel) return explicit.filterNotNull()
        val raw = text?.trim()?.removePrefix("```json")?.removePrefix("```")?.removeSuffix("```")?.trim() ?: return null
        val parsed = AgentJson.decodeElement(raw)
        val fields = parsed.agentObject
        val list = parsed.agentArray ?: fields?.get("genres").agentArray ?: run {
            // Some providers use weekday keys. Never trust object iteration order.
            val days = slots.map { day.find(it)?.value ?: return null }
            if (fields == null || days.distinct().size != slots.size || fields.keys != days.toSet()) return null
            days.map { fields.getValue(it) }
        }
        if (list.size != slots.size) return null
        return list.mapIndexed { index, field ->
            val value = field.agentString ?: field.agentArray?.singleOrNull().agentString ?: return null
            if (!genre.matches(value)) return null
            explicit[index] ?: value
        }
    }
}
