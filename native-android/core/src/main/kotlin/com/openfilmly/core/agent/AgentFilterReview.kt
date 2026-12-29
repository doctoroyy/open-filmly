package com.openfilmly.core.agent

import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonObject

/** Check omissions independently. Never override a value, apply a patch to a batch,
 * or carry it forward to a later search (which may be an authorized fallback). */
internal object AgentFilterReview {
    val discovery = setOf("search_library", "recommend_media")
    private val fields = setOf("genre", "excludeGenre", "mediaType", "minYear", "maxYear", "minRating", "unwatchedOnly")
    private const val instruction = "把用户最后一条请求转换为完整的检索条件。先还原省略的历史要求，然后逐个维度检查。只提取明确条件，不猜测。忽略排序和数量。只输出 JSON 对象，不要解释。支持字段：genre(类型名)、excludeGenre、mediaType(movie或tv)、minYear、maxYear、minRating、unwatchedOnly、favoritesOnly。"

    // The planner and tool caller can disagree. Only use a step that independently
    // names a filter present in the user request. Never change a supplied category.
    fun fromPlan(step: String?, prompt: String, previous: String?, call: AgentModelToolCall): JsonObject? {
        if (step == null || call.name !in discovery) return null
        val requested = AgentDiscovery.parse(prompt, recommendation = true)
        val planned = AgentDiscovery.parse(step, recommendation = true)
        val grounded = planned.filter { (key, field) ->
            val value = field.agentString ?: return@filter false
            when (key) {
                "genre" -> value in prompt && requested["excludeGenre"] != field
                "excludeGenre" -> requested[key] == field
                else -> false
            }
        }
        if (grounded.isEmpty()) return null
        val args = AgentToolPreflight.repair(call.name, call.argumentsJson).arguments
        val prior = previous.orEmpty()
        val priorArgs = AgentDiscovery.parse(prior, recommendation = true)
        val verified = (grounded + args).toMutableMap()
        for (key in listOf("minRating", "minYear", "maxYear")) {
            val value = args[key].agentString?.removeSuffix(".0") ?: continue
            if (key !in planned && key !in requested && key !in priorArgs &&
                listOf(step, prompt, prior).none { value in it }) verified.remove(key)
        }
        return JsonObject(verified)
    }

    suspend fun review(client: AgentModelGateway, call: AgentModelToolCall, prompt: String,
                       history: List<AgentModelContextMessage>): JsonObject? {
        val args = AgentToolPreflight.repair(call.name, call.argumentsJson).arguments
        if (call.name !in discovery || args.keys.none { it in fields }) return null
        val turns = listOfNotNull(history.lastOrNull { !it.isModel }?.content, prompt)
            .filterNot(AgentContextPolicy.hasLocation::containsMatchIn).map { it.take(512) }
        if (turns.lastOrNull() != prompt) return null
        val possible = turns.flatMap { AgentDiscovery.parse(it, recommendation = true).entries }
            .associate { it.key to it.value }.filterKeys { it in fields && it !in args }
        if (possible.isEmpty()) return null
        val request = AgentModelRequest(listOf(
            AgentModelMessage(AgentModelRole.SYSTEM, instruction),
            AgentModelMessage(AgentModelRole.USER, "用户请求（从旧到新）\n" + turns.joinToString("\n")),
        ), temperature = 0.0, maxOutputTokens = 180)
        val output = try {
            client.complete(request)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) { return null }
        if (output.toolCalls.isNotEmpty()) return null
        val extracted = AgentJson.decodeObject(output.text.trim().removePrefix("```json").removePrefix("```").removeSuffix("```").trim())
        // The reviewer may copy a superseded value. For the same confirmed field,
        // prefer an explicit replacement from the newest user turn.
        val prior = turns.dropLast(1).lastOrNull()?.let { AgentDiscovery.parse(it, recommendation = true) }
        val latest = AgentDiscovery.parse(prompt, recommendation = true)
        val agreed = possible.filter { (key, candidate) ->
            val proposed = extracted[key]
            fun matches(value: kotlinx.serialization.json.JsonElement?) = proposed != null &&
                (value == proposed || (value.agentDouble != null && value.agentDouble == proposed.agentDouble))
            matches(candidate) || (matches(prior?.get(key)) && latest[key] == candidate)
        }
        return agreed.takeIf { it.isNotEmpty() }?.let(::JsonObject)
    }
}
