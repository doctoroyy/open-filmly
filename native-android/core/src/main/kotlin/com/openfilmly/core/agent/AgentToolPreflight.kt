package com.openfilmly.core.agent

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlin.math.abs

/**
 * 工具参数前置校验与自愈结果（移植自 OpenMinis `AgentToolPreflight`）。
 */
data class AgentToolPreflightResult(
    val arguments: JsonObject,
    val repairedJson: Boolean = false,
    val repairedFields: List<String> = emptyList(),
)

/**
 * 工具调用前置自愈与 Schema 校验器：
 * 1. 截断/畸形 JSON 尾部补全（闭合未结束字符串、丢弃残缺键值对、补齐括号）；
 * 2. 必填字段 Damerau-Levenshtein 距离 <= 1 的拼写纠错；
 * 3. 按工具参数 Schema 做标量类型转换（字符串数字/布尔 -> 目标标量类型）；
 * 4. 校验未知工具、缺失必填项与枚举合法性。
 */
object AgentToolPreflight {

    fun repair(
        toolName: String,
        rawArgumentsJson: String,
        definitions: List<AgentToolDefinition> = AgentToolbox.definitions,
    ): AgentToolPreflightResult {
        val (decoded, repairedJson) = decodeObjectWithRepair(rawArgumentsJson)
        val definition = definitions.firstOrNull { it.name == toolName }
            ?: return AgentToolPreflightResult(arguments = decoded, repairedJson = repairedJson)

        val properties = definition.parametersSchema["properties"].agentObject ?: AgentJson.emptyObject
        val required = definition.parametersSchema["required"].agentStringList

        val working = LinkedHashMap<String, JsonElement>(decoded)
        val repairedFields = ArrayList<String>()

        // 1. 对缺失的必填字段尝试 Damerau-Levenshtein <= 1 模糊匹配
        if (required.isNotEmpty() && properties.isNotEmpty()) {
            val knownKeys = properties.keys
            for (reqKey in required) {
                if (working.containsKey(reqKey) && working[reqKey] !is JsonNull) continue
                val unknownKeys = working.keys.filter { it !in knownKeys }
                val candidate = unknownKeys.firstOrNull { key ->
                    damerauLevenshtein(key.lowercase(), reqKey.lowercase()) <= 1
                }
                if (candidate != null) {
                    val moved = working.remove(candidate)
                    if (moved != null) {
                        working[reqKey] = moved
                        repairedFields += "$candidate->$reqKey"
                    }
                }
            }
        }

        // 2. 标量类型转换（如 "10" -> 10, "true" -> true）
        for ((key, propSchemaElem) in properties) {
            val rawValue = working[key] ?: continue
            if (rawValue is JsonNull) continue
            val expectedType = propSchemaElem.agentObject?.get("type").agentString ?: continue
            val coerced = coerceScalar(rawValue, expectedType)
            if (coerced != null && coerced != rawValue) {
                working[key] = coerced
                repairedFields += key
            }
        }

        return AgentToolPreflightResult(
            arguments = JsonObject(working),
            repairedJson = repairedJson,
            repairedFields = repairedFields,
        )
    }

    /**
     * 校验工具是否存在、必填项是否齐全以及枚举值是否合法；通过返回 `null`。
     */
    fun validate(
        toolName: String,
        arguments: JsonObject,
        definitions: List<AgentToolDefinition> = AgentToolbox.definitions,
    ): String? {
        val definition = definitions.firstOrNull { it.name == toolName }
            ?: return "未知工具：$toolName。请仅调用当前已声明的工具列表。"

        val properties = definition.parametersSchema["properties"].agentObject ?: AgentJson.emptyObject
        val required = definition.parametersSchema["required"].agentStringList

        for (reqKey in required) {
            val value = arguments[reqKey]
            val isMissing = value == null || value is JsonNull ||
                (value is JsonPrimitive && value.isString && value.content.trim().isEmpty())
            if (isMissing) {
                return "工具 $toolName 缺少必填参数：$reqKey。"
            }
        }

        for ((key, value) in arguments) {
            if (value is JsonNull) continue
            val propSchema = properties[key].agentObject ?: continue
            val allowedEnum = propSchema["enum"].agentStringList
            if (allowedEnum.isNotEmpty()) {
                val strVal = value.agentString
                if (strVal == null || strVal !in allowedEnum) {
                    return "工具 $toolName 参数 $key 的取值无效（允许值：${allowedEnum.joinToString(", ")}）。"
                }
            }
        }

        return null
    }

    internal fun decodeObjectWithRepair(raw: String): Pair<JsonObject, Boolean> {
        val trimmed = raw.trim()
        if (trimmed.isEmpty() || trimmed == "{}") return AgentJson.emptyObject to false

        tryDecodeObject(trimmed)?.let { return it to false }

        // 剥离 Markdown 代码围栏
        var candidate = trimmed
        if (candidate.startsWith("```")) {
            candidate = candidate
                .removePrefix("```json")
                .removePrefix("```JSON")
                .removePrefix("```")
                .trim()
            if (candidate.endsWith("```")) {
                candidate = candidate.removeSuffix("```").trim()
            }
            tryDecodeObject(candidate)?.let { return it to true }
        }

        // 截断 JSON 尾部挽救
        val salvaged = salvageTruncatedJson(candidate)
        if (salvaged != null) {
            tryDecodeObject(salvaged)?.let { return it to true }
        }

        return AgentJson.emptyObject to true
    }

    private fun tryDecodeObject(text: String): JsonObject? {
        return runCatching {
            kotlinx.serialization.json.Json.parseToJsonElement(text) as? JsonObject
        }.getOrNull()
    }

    /**
     * 尝试修复被截断或末尾带逗号/未闭合引号的 JSON 对象文本。
     */
    private fun salvageTruncatedJson(input: String): String? {
        val start = input.indexOf('{')
        if (start < 0) return null
        var text = input.substring(start).trimEnd()
        if (text.isEmpty()) return null

        // 去除对象/数组末尾多余逗号
        text = text.replace(Regex(""",\s*([}\]])"""), "$1")
        tryDecodeObject(text)?.let { return text }

        // 扫描字符串与括号栈
        var inString = false
        var escaped = false
        val stack = ArrayDeque<Char>()
        for (ch in text) {
            if (inString) {
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == '"') {
                    inString = false
                }
            } else {
                when (ch) {
                    '"' -> inString = true
                    '{' -> stack.addLast('}')
                    '[' -> stack.addLast(']')
                    '}', ']' -> if (stack.isNotEmpty() && stack.last() == ch) stack.removeLast()
                }
            }
        }

        val sb = StringBuilder(text)
        if (escaped && sb.isNotEmpty()) {
            sb.setLength(sb.length - 1)
        }
        if (inString) {
            sb.append('"')
        }

        // 清理末尾悬空的逗号或冒号（如 `{"query":"星际", "limit":`）
        var cleaned = sb.toString().trimEnd()
        while (cleaned.endsWith(",") || cleaned.endsWith(":")) {
            if (cleaned.endsWith(":")) {
                // 丢弃最后悬空的 `"key":`
                val lastComma = cleaned.lastIndexOf(',')
                val lastBrace = cleaned.lastIndexOf('{')
                val cut = maxOf(lastComma, lastBrace)
                cleaned = if (cut == lastBrace) {
                    cleaned.substring(0, lastBrace + 1)
                } else if (cut > 0) {
                    cleaned.substring(0, cut)
                } else {
                    break
                }
            } else {
                cleaned = cleaned.dropLast(1).trimEnd()
            }
        }

        // 重新计算缺失的闭合括号
        val finalStack = ArrayDeque<Char>()
        var str = false
        var esc = false
        for (ch in cleaned) {
            if (str) {
                if (esc) esc = false
                else if (ch == '\\') esc = true
                else if (ch == '"') str = false
            } else {
                when (ch) {
                    '"' -> str = true
                    '{' -> finalStack.addLast('}')
                    '[' -> finalStack.addLast(']')
                    '}', ']' -> if (finalStack.isNotEmpty() && finalStack.last() == ch) finalStack.removeLast()
                }
            }
        }
        val completed = StringBuilder(cleaned)
        while (finalStack.isNotEmpty()) {
            completed.append(finalStack.removeLast())
        }
        return completed.toString()
    }

    private fun coerceScalar(value: JsonElement, expectedType: String): JsonElement? {
        val primitive = value as? JsonPrimitive ?: return null
        return when (expectedType) {
            "integer" -> {
                if (!primitive.isString && primitive.intOrNull != null) return null
                val raw = primitive.content.trim()
                val intVal = raw.toIntOrNull()
                    ?: raw.toDoubleOrNull()?.takeIf { it.isFinite() && abs(it - it.toInt()) < 1e-6 }?.toInt()
                intVal?.let { JsonPrimitive(it) }
            }

            "number" -> {
                if (!primitive.isString && primitive.doubleOrNull != null) return null
                primitive.content.trim().toDoubleOrNull()?.takeIf { it.isFinite() }?.let { JsonPrimitive(it) }
            }

            "boolean" -> {
                if (!primitive.isString && primitive.booleanOrNull != null) return null
                when (primitive.content.trim().lowercase()) {
                    "true", "1", "yes", "on" -> JsonPrimitive(true)
                    "false", "0", "no", "off" -> JsonPrimitive(false)
                    else -> null
                }
            }

            "string" -> {
                if (primitive.isString) return null
                JsonPrimitive(primitive.content)
            }

            else -> null
        }
    }

    /** Damerau-Levenshtein 编辑距离（支持相邻字符交换，如 `qurey` -> `query`）。 */
    internal fun damerauLevenshtein(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length

        val m = a.length
        val n = b.length
        val dp = Array(m + 1) { IntArray(n + 1) }
        for (i in 0..m) dp[i][0] = i
        for (j in 0..n) dp[0][j] = j

        for (i in 1..m) {
            for (j in 1..n) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                var best = minOf(
                    dp[i - 1][j] + 1,
                    dp[i][j - 1] + 1,
                    dp[i - 1][j - 1] + cost,
                )
                if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
                    best = minOf(best, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }
}
