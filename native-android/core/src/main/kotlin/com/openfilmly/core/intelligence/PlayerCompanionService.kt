package com.openfilmly.core.intelligence

import com.openfilmly.core.database.IntelligenceStore
import com.openfilmly.core.models.ContentSegment
import com.openfilmly.core.models.TranscriptSegment
import com.openfilmly.core.playback.PlayerFormatting
import java.io.File
import java.util.Locale

// 播放器内 AI 伴看（1:1 对齐 Flutter `MediaContextService` / `LlmCompanionResponder`，与 Swift `PlayerCompanionService` 一致）。

/** 伴看回答引用的一条「可回看依据」。 */
data class PlayerCompanionCitation(
    val startMs: Int,
    val endMs: Int,
    val text: String
)

/** 伴看回答。 */
data class PlayerCompanionAnswer(
    val text: String,
    val citations: List<PlayerCompanionCitation>
)

/**
 * 模型回答器：入参是拼好的完整提示词，返回模型文本。
 * 由 App 层用当前生效的 LLM 客户端适配（temperature 0.2、最多 512 个输出 token）。
 */
typealias PlayerCompanionResponder = suspend (prompt: String) -> String

/**
 * 防剧透伴看问答：只使用 **当前播放位置之前已经结束** 的字幕与场景作为上下文。
 *
 * - 传入 [PlayerCompanionResponder]（已配置模型）时调用模型作答；模型返回空文本时退回摘录式回答。
 * - 模型调用抛出的错误会原样向上抛出，由面板区分「鉴权 / 未配置 / 超时 / 网络」并给出修复入口。
 *   （Flutter 版在服务层把模型错误静默吞掉后退回摘录，面板里的错误卡片因此永远不会出现；这里修正为可见。）
 */
class PlayerCompanionService(private val store: IntelligenceStore) {
    companion object {
        const val EMPTY_CONTEXT_TEXT = "当前播放位置之前还没有可用的 AI 内容。可以先导入字幕旁车，或在设置里对影片生成 AI 字幕。"

        private val termSeparators = Regex("[\\s,，。？?！!、]+")

        /** 只保留在 [positionMs] 之前已经播完的字幕。 */
        fun visibleBefore(segments: List<TranscriptSegment>, positionMs: Int): List<TranscriptSegment> =
            segments.filter { it.endMs <= positionMs }

        fun prompt(question: String, safeContext: String, positionMs: Int): String =
            "你是 Open Filmly 的 AI Companion。用户当前播放到 ${PlayerFormatting.formatLongClock(positionMs.toLong())}。\n" +
                "你只能根据“已看过的内容”回答，严禁剧透后续剧情。\n" +
                "如果上下文不足以回答，就明确说不知道，并建议回看相关时间点。\n" +
                "用简洁中文回答。\n\n" +
                "已看过的内容：\n$safeContext\n\n" +
                "用户问题：$question"

        /** 问题分词：中文片段保留整段（≥2 字）并拆成单字，其余语言保留长度 > 1 的词。 */
        fun terms(question: String): List<String> {
            val lower = question.lowercase(Locale.ROOT).trim()
            val tokens = LinkedHashSet<String>()
            for (part in lower.split(termSeparators)) {
                if (part.isEmpty()) continue
                val hasCjk = part.any { it.code in 0x3400..0x9FFF }
                if (hasCjk) {
                    if (part.codePointCount(0, part.length) >= 2) tokens += part
                    var index = 0
                    while (index < part.length) {
                        val cp = part.codePointAt(index)
                        tokens += String(Character.toChars(cp))
                        index += Character.charCount(cp)
                    }
                } else if (part.length > 1) {
                    tokens += part
                }
            }
            return tokens.toList()
        }

        fun rankLines(lines: List<TranscriptSegment>, terms: List<String>): List<TranscriptSegment> {
            if (terms.isEmpty()) return lines.takeLast(3)
            return lines.mapIndexedNotNull { order, line ->
                val haystack = line.text.lowercase(Locale.ROOT)
                val score = terms.fold(0) { acc, term ->
                    acc + if (haystack.contains(term)) (if (term.length > 1) 2 else 1) else 0
                }
                if (score > 0) Triple(line, score, order) else null
            }
                // 稳定排序：同分保持时间先后。
                .sortedWith(compareByDescending<Triple<TranscriptSegment, Int, Int>> { it.second }.thenBy { it.third })
                .map { it.first }
        }

        fun rankScenes(scenes: List<ContentSegment>, terms: List<String>): List<ContentSegment> {
            if (scenes.isEmpty()) return emptyList()
            if (terms.isEmpty()) return scenes.takeLast(1)
            return scenes.mapIndexedNotNull { order, scene ->
                val haystack = "${scene.title} ${scene.summary}".lowercase(Locale.ROOT)
                val score = terms.fold(0) { acc, term ->
                    acc + if (haystack.contains(term)) (if (term.length > 1) 2 else 1) else 0
                }
                if (score > 0) Triple(scene, score, order) else null
            }
                .sortedWith(compareByDescending<Triple<ContentSegment, Int, Int>> { it.second }.thenBy { it.third })
                .map { it.first }
        }
    }

    suspend fun answer(
        assetId: String,
        question: String,
        positionMs: Int,
        responder: PlayerCompanionResponder? = null
    ): PlayerCompanionAnswer {
        val all = store.listTranscriptSegments(assetId)
        val safe = visibleBefore(all, positionMs)
        if (safe.isEmpty()) return PlayerCompanionAnswer(EMPTY_CONTEXT_TEXT, emptyList())

        val terms = terms(question)
        val lineMatches = rankLines(safe, terms).take(5)
        val scenes = runCatching { store.listContentSegments(assetId) }.getOrDefault(emptyList())
        val sceneMatches = rankScenes(scenes.filter { it.endMs <= positionMs }, terms).take(2)

        val citations = mutableListOf<PlayerCompanionCitation>()
        for (scene in sceneMatches) {
            val summary = scene.summary.trim()
            citations += PlayerCompanionCitation(scene.startMs, scene.endMs, summary.ifEmpty { scene.title })
        }
        for (segment in lineMatches) {
            citations += PlayerCompanionCitation(segment.startMs, segment.endMs, segment.text)
        }
        if (citations.isEmpty()) {
            for (segment in safe.takeLast(4)) {
                citations += PlayerCompanionCitation(segment.startMs, segment.endMs, segment.text)
            }
        }

        val safeContext = citations.joinToString("\n") {
            "[${PlayerFormatting.formatLongClock(it.startMs.toLong())}-${PlayerFormatting.formatLongClock(it.endMs.toLong())}] ${it.text}"
        }

        if (responder != null) {
            val text = responder(prompt(question, safeContext, positionMs)).trim()
            if (text.isNotEmpty()) return PlayerCompanionAnswer(text, citations)
        }
        return PlayerCompanionAnswer(
            text = "根据你已经看到的内容：" + citations.joinToString(" ") { it.text },
            citations = citations
        )
    }
}

/** 由已索引字幕导出 SRT（播放器字幕面板里的「AI 转录」条目）。 */
object PlayerTranscriptSubtitleExporter {
    /** 把字幕片段写成 UTF-8 SRT 文件并返回；没有可用片段时返回 `null`。 */
    fun writeSrt(segments: List<TranscriptSegment>, assetId: String, directory: File): File? {
        val usable = segments.filter { it.text.isNotBlank() }.sortedBy { it.startMs }
        if (usable.isEmpty()) return null
        val body = buildString {
            usable.forEachIndexed { index, segment ->
                append(index + 1).append('\n')
                append(timestamp(segment.startMs)).append(" --> ")
                append(timestamp(maxOf(segment.endMs, segment.startMs + 1))).append('\n')
                append(segment.text.trim()).append("\n\n")
            }
        }
        directory.mkdirs()
        val safeName = assetId.map { if (it.isLetterOrDigit()) it else '_' }.joinToString("").takeLast(80)
        val target = File(directory, "$safeName.ai.srt")
        target.writeText(body, Charsets.UTF_8)
        return target
    }

    fun timestamp(milliseconds: Int): String {
        val ms = maxOf(0, milliseconds)
        return String.format(
            Locale.ROOT, "%02d:%02d:%02d,%03d",
            ms / 3_600_000, (ms % 3_600_000) / 60_000, (ms % 60_000) / 1000, ms % 1000
        )
    }
}
