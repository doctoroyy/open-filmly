package com.openfilmly.core.agent

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.math.ceil

/**
 * 上下文预算与工具结果结构化裁剪策略（移植自 OpenMinis `AgentContextPolicy`）：
 * - 对超长工具结果执行结构化裁剪，保留 `success` / `summary` / `loopWarning` 并标记 `truncated: true`；
 * - 按 Token 预算与最大条数压缩多轮历史消息，防止长会话溢出上下文窗口。
 */
object AgentContextPolicy {
    const val MAX_TOOL_RESULT_CHARS: Int = 6_000
    const val HISTORY_TOKEN_BUDGET: Int = 12_000
    const val MAX_HISTORY_MESSAGES: Int = 16

    /** 估算文本 Token 数量（中文/全角约 1.5 token/字，ASCII 约 0.25 token/字符）。 */
    fun estimateTokens(text: String): Int {
        if (text.isEmpty()) return 0
        var cjk = 0
        var other = 0
        for (ch in text) {
            if (ch.code > 0x7F) cjk += 1 else other += 1
        }
        return maxOf(1, ceil(cjk * 1.5 + other * 0.25).toInt())
    }

    /**
     * 编码工具结果 JSON；若超过 `maxChars` 则执行结构化裁剪，
     * 保留关键状态字段并写入 `truncated: true`，确保回传给模型的仍是合法 JSON。
     */
    fun encodeToolResult(payload: JsonObject, maxChars: Int = MAX_TOOL_RESULT_CHARS): String {
        val raw = AgentJson.encode(payload)
        if (raw.length <= maxChars) return raw

        val trimmed = LinkedHashMap<String, JsonElement>()
        payload["success"]?.let { trimmed["success"] = it }
        payload["summary"]?.let { trimmed["summary"] = it }
        payload["loopWarning"]?.let { trimmed["loopWarning"] = it }
        payload["count"]?.let { trimmed["count"] = it }
        payload["planId"]?.let { trimmed["planId"] = it }
        payload["operation"]?.let { trimmed["operation"] = it }
        payload["requiresApproval"]?.let { trimmed["requiresApproval"] = it }

        // 对数组字段保留前若干条，对超长字符串截断
        val preserveKeys = setOf("success", "summary", "loopWarning", "count", "planId", "operation", "requiresApproval")
        for ((key, value) in payload) {
            if (key in preserveKeys) continue
            when (value) {
                is JsonArray -> {
                    val sample = value.take(6).map { trimElement(it, maxStringLen = 180) }
                    trimmed[key] = JsonArray(sample)
                }
                is JsonPrimitive -> {
                    if (value.isString && value.content.length > 320) {
                        trimmed[key] = JsonPrimitive(value.content.take(320) + "…")
                    } else {
                        trimmed[key] = value
                    }
                }
                is JsonObject -> {
                    trimmed[key] = trimElement(value, maxStringLen = 180)
                }
            }
        }

        trimmed["truncated"] = JsonPrimitive(true)
        trimmed["originalChars"] = JsonPrimitive(raw.length)

        var encoded = AgentJson.encode(JsonObject(trimmed))
        if (encoded.length <= maxChars) return encoded

        // 二次兜底：仅保留核心摘要与受限片段，保证合法 JSON 且不超预算
        val budget = maxOf(256, maxChars - 240)
        val minimal = LinkedHashMap<String, JsonElement>()
        payload["success"]?.let { minimal["success"] = it }
        payload["summary"]?.let { minimal["summary"] = it }
        payload["loopWarning"]?.let { minimal["loopWarning"] = it }
        minimal["truncated"] = JsonPrimitive(true)
        minimal["originalChars"] = JsonPrimitive(raw.length)
        minimal["preview"] = JsonPrimitive(raw.take(budget) + "…")
        encoded = AgentJson.encode(JsonObject(minimal))
        return encoded
    }

    /**
     * 按最大条数与 Token 预算从最新消息向前裁剪历史上下文（至少保留最新 1 条）。
     */
    fun compactHistory(
        history: List<AgentModelContextMessage>,
        tokenBudget: Int = HISTORY_TOKEN_BUDGET,
        maxMessages: Int = MAX_HISTORY_MESSAGES,
    ): List<AgentModelContextMessage> {
        val nonEmpty = history.filter { it.content.trim().isNotEmpty() }
        if (nonEmpty.isEmpty()) return emptyList()

        val recent = nonEmpty.takeLast(maxOf(1, maxMessages))
        val kept = ArrayList<AgentModelContextMessage>(recent.size)
        var usedTokens = 0

        for (index in recent.lastIndex downTo 0) {
            val msg = recent[index]
            val cost = estimateTokens(msg.content) + 12
            if (kept.isNotEmpty() && usedTokens + cost > tokenBudget) {
                break
            }
            kept += msg
            usedTokens += cost
        }
        kept.reverse()
        return kept
    }

    private fun trimElement(element: JsonElement, maxStringLen: Int): JsonElement = when (element) {
        is JsonPrimitive -> {
            if (element.isString && element.content.length > maxStringLen) {
                JsonPrimitive(element.content.take(maxStringLen) + "…")
            } else {
                element
            }
        }
        is JsonObject -> JsonObject(
            element.entries.take(12).associate { (k, v) -> k to trimElement(v, maxStringLen) }
        )
        is JsonArray -> JsonArray(
            element.take(6).map { trimElement(it, maxStringLen) }
        )
    }
}
