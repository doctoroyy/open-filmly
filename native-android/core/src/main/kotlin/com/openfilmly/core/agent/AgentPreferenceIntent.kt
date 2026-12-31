package com.openfilmly.core.agent

/** 只有明确的长期指令才写入。未命名的口味与排除项分别保存，字幕、设备等可指定键名。 */
internal object AgentPreferenceIntent {
    private val list = Regex("""(?:查看|看看|列出|显示)?(?:我的|已保存的?)?(?:长期)?(?:观影)?偏好(?:有哪些|是什么)?[?？]?""")
    private val forget = Regex("""(?:忘记|忘掉|删除偏好|删除记忆)[:：\s]*(.+)""")
    private val update = Regex("""(?:把|将|更新|修改)(.+?)(?:改成|改为|换成|设为|为|[:：])(.+)""")
    private val save = Regex("""(?:记住|记一下|保存偏好)[:：，,\s]*(.+)""")
    private val stable = Regex("""以后(?:也)?(?:别再?|不要再?|不再|优先|多)(?:给我)?推荐.+""")
    internal val negative = Regex("避免|避雷|不喜欢|讨厌|不看|不想看|不爱看|不要|排除|(?:别再?|不再|不)(?:给我)?推荐")
    private val positive = Regex("喜欢|偏爱|优先推荐|多推荐")
    internal val clauseBreak = Regex("""[，,。；;\n]|但是?|不过|可是|却""")
    private val genre = Regex(AgentDiscovery.GENRES)

    private fun key(raw: String): String {
        val name = raw.removePrefix("我的").trim()
        if (name in setOf("偏好", "长期偏好", "观影偏好", "长期观影偏好")) return "观影偏好"
        val type = genre.find(name)?.value
        if (type != null && name in setOf(type, type + "片", type + "偏好", type + "片偏好")) return "排除" + type
        return name
    }

    fun route(prompt: String): AgentTurnLoop.LocalToolRoute? {
        val text = prompt.replace(Regex("""^(?:请|帮我)+|[。！!]+$"""), "").trim()
        fun command(action: String, name: String? = null, content: String? = null, mode: String? = null): AgentTurnLoop.LocalToolRoute {
            val args = linkedMapOf("action" to action)
            if (mode != null) args["mode"] = mode
            if (name != null) args["key"] = name
            if (content != null) args["content"] = content
            return AgentTurnLoop.LocalToolRoute("remember_preference", AgentJson.obj(*args.toList().toTypedArray()))
        }
        if (list.matches(text)) return command("list")
        if (text.endsWith("？") || text.endsWith("?") || text.endsWith("吗")) return null
        forget.matchEntire(text)?.let { return command("delete", key(it.groupValues[1])) }
        update.matchEntire(text)?.let {
            val (name, content) = it.destructured
            if ("偏好" in name || name.startsWith("排除")) {
                return command("save", key(name), content, "replace")
            }
        }
        val content = save.matchEntire(text)?.groupValues?.get(1) ?: text.takeIf(stable::matches) ?: return null
        val pair = content.split('：', ':', limit = 2)
        if (pair.size == 2) return command("save", key(pair[0]), pair[1])
        val types = genre.findAll(content).map { it.value }.toList()
        val name = if (types.size == 1 && !clauseBreak.containsMatchIn(content) && negative.containsMatchIn(content)) "排除" + types.first() else "观影偏好"
        return command("save", name, content, "append")
    }

    data class Genres(val liked: Set<String>, val excluded: Set<String>)

    /** 只从明确偏好中提取类型，避免把“字幕”“设备”等设置当成筛选条件。 */
    fun genres(entries: List<AgentMemoryEntry>, requested: String): Genres {
        val liked = mutableSetOf<String>()
        val excluded = mutableSetOf<String>()
        for (entry in entries) {
            if (entry.category != "preference" && entry.category != "rule") continue
            if ("字幕" in entry.key || "音轨" in entry.key || "设备" in entry.key) continue
            for (clause in entry.content.split(clauseBreak)) {
                val types = genre.findAll(clause).map { it.value }
                if (entry.key.startsWith("排除") || negative.containsMatchIn(clause)) {
                    excluded.addAll(types)
                } else if ("偏好" in entry.key || positive.containsMatchIn(clause)) {
                    liked.addAll(types)
                }
            }
        }
        excluded.remove(requested)
        return Genres(liked, excluded)
    }
}
