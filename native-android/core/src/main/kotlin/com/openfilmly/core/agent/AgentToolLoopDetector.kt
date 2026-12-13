package com.openfilmly.core.agent

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import java.security.MessageDigest

/** 循环检测告警级别。 */
enum class AgentLoopSeverity {
    NONE,
    WARNING,
    CRITICAL,
}

/** 循环检测单次判定结果。 */
data class AgentLoopCheckResult(
    val level: AgentLoopSeverity,
    val message: String? = null,
)

/**
 * 工具调用死循环检测器（移植自 OpenMinis `AgentToolLoopDetector`）：
 * - 连续未知工具调用熔断；
 * - 相同工具+参数连续无进展调用告警（3 次）与熔断（5 次）；
 * - `A -> B -> A -> B` 乒乓交替死循环熔断。
 *
 * 线程安全：支持在并发只读工具批次中安全读取与记录。
 */
class AgentToolLoopDetector(
    private val warningThreshold: Int = 3,
    private val criticalThreshold: Int = 5,
    private val unknownStreakLimit: Int = 3,
    private val windowSize: Int = 20,
) {
    private data class Record(
        val toolName: String,
        val argsHash: String,
        val resultHash: String,
    )

    private val lock = Any()
    private val records = ArrayDeque<Record>()
    private var unknownToolStreak = 0

    /** 在实际执行工具前检查是否已落入死循环或无进展重复调用。 */
    fun check(toolName: String, arguments: JsonObject): AgentLoopCheckResult = synchronized(lock) {
        if (unknownToolStreak >= unknownStreakLimit) {
            return AgentLoopCheckResult(
                level = AgentLoopSeverity.CRITICAL,
                message = "连续多次调用未声明的工具，已中止重复尝试；请直接基于已有信息回答用户。",
            )
        }

        val argsHash = hashArgs(toolName, arguments)

        // 1. 相同工具+参数且返回结果无变化的重复调用次数
        val matching = records.filter { it.toolName == toolName && it.argsHash == argsHash }
        if (matching.isNotEmpty()) {
            val latestResultHash = matching.last().resultHash
            var noProgressCount = 0
            for (item in matching.asReversed()) {
                if (item.resultHash == latestResultHash) {
                    noProgressCount += 1
                } else {
                    break
                }
            }
            if (noProgressCount >= criticalThreshold) {
                return AgentLoopCheckResult(
                    level = AgentLoopSeverity.CRITICAL,
                    message = "检测到工具 $toolName 使用相同参数连续 $noProgressCount 次未产生新进展，已阻止本次重复调用；请换一种查询方式或直接总结现有结果。",
                )
            }
            if (noProgressCount >= warningThreshold) {
                return AgentLoopCheckResult(
                    level = AgentLoopSeverity.WARNING,
                    message = "提示：工具 $toolName 已使用相同参数连续调用 $noProgressCount 次且结果一致，若无必要请直接基于已有结果回复。",
                )
            }
        }

        // 2. 乒乓死循环检测：最近 4 条呈 A -> B -> A -> B 且当前准备再次调用 A
        if (records.size >= 4) {
            val tail = records.toList().takeLast(4)
            val sig0 = "${tail[0].toolName}:${tail[0].argsHash}"
            val sig1 = "${tail[1].toolName}:${tail[1].argsHash}"
            val sig2 = "${tail[2].toolName}:${tail[2].argsHash}"
            val sig3 = "${tail[3].toolName}:${tail[3].argsHash}"
            val incoming = "$toolName:$argsHash"
            if (sig0 != sig1 && sig0 == sig2 && sig1 == sig3 && incoming == sig0) {
                return AgentLoopCheckResult(
                    level = AgentLoopSeverity.CRITICAL,
                    message = "检测到工具 ${tail[0].toolName} 与 ${tail[1].toolName} 陷入交替循环调用，已拦截本次调用；请直接整合当前已知信息回答用户。",
                )
            }
        }

        return AgentLoopCheckResult(AgentLoopSeverity.NONE)
    }

    /** 记录一次工具调用及返回摘要哈希。 */
    fun record(
        toolName: String,
        arguments: JsonObject,
        resultSummary: String,
        isUnknown: Boolean,
    ) = synchronized(lock) {
        if (isUnknown) {
            unknownToolStreak += 1
        } else {
            unknownToolStreak = 0
        }
        val entry = Record(
            toolName = toolName,
            argsHash = hashArgs(toolName, arguments),
            resultHash = sha256(resultSummary.trim()),
        )
        records.addLast(entry)
        while (records.size > windowSize) {
            records.removeFirst()
        }
    }

    private fun hashArgs(toolName: String, arguments: JsonObject): String =
        sha256("$toolName|${canonicalJson(arguments)}")

    private fun canonicalJson(element: JsonElement): String = when (element) {
        is JsonObject -> element.entries
            .sortedBy { it.key }
            .joinToString(prefix = "{", postfix = "}", separator = ",") { (k, v) ->
                "\"$k\":${canonicalJson(v)}"
            }
        is JsonArray -> element.joinToString(prefix = "[", postfix = "]", separator = ",") { canonicalJson(it) }
        else -> element.toString()
    }

    private fun sha256(input: String): String {
        val bytes = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
        return buildString(bytes.size * 2) {
            for (b in bytes) {
                val i = b.toInt() and 0xFF
                if (i < 16) append('0')
                append(i.toString(16))
            }
        }
    }
}
