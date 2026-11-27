import Foundation

// MARK: - 播放器内 AI 伴看（1:1 对齐 Flutter `MediaContextService` / `LlmCompanionResponder`）

/// 伴看回答引用的一条「可回看依据」。
public struct PlayerCompanionCitation: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { "\(startMs)-\(endMs)-\(text)" }
    public let startMs: Int
    public let endMs: Int
    public let text: String

    public init(startMs: Int, endMs: Int, text: String) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }
}

/// 伴看回答。
public struct PlayerCompanionAnswer: Equatable, Sendable {
    public let text: String
    public let citations: [PlayerCompanionCitation]

    public init(text: String, citations: [PlayerCompanionCitation]) {
        self.text = text
        self.citations = citations
    }
}

/// 防剧透伴看问答：只使用 **当前播放位置之前已经结束** 的字幕与场景作为上下文。
///
/// - 已配置模型（传入 `llmClient`）时调用模型作答；模型返回空文本时退回摘录式回答。
/// - 模型调用抛出的错误会原样向上抛出，由面板区分「鉴权 / 未配置 / 超时 / 网络」并给出修复入口。
///   （Flutter 版在服务层把模型错误静默吞掉后退回摘录，面板里的错误卡片因此永远不会出现；这里修正为可见。）
public final class PlayerCompanionService: Sendable {
    public static let emptyContextText = "当前播放位置之前还没有可用的 AI 内容。可以先导入字幕旁车，或在设置里对影片生成 AI 字幕。"

    private let intelligenceStore: IntelligenceStore

    public init(intelligenceStore: IntelligenceStore) {
        self.intelligenceStore = intelligenceStore
    }

    public func answer(
        assetId: String,
        question: String,
        positionMs: Int,
        llmClient: LlmClient? = nil
    ) async throws -> PlayerCompanionAnswer {
        let all = try await intelligenceStore.transcripts.fetchSegments(mediaId: assetId)
        let safe = Self.visibleBefore(all, positionMs: positionMs)
        guard !safe.isEmpty else {
            return PlayerCompanionAnswer(text: Self.emptyContextText, citations: [])
        }

        let terms = Self.terms(from: question)
        let lineMatches = Array(Self.rankLines(safe, terms: terms).prefix(5))
        let scenes = (try? await intelligenceStore.contentSegments.fetchSegments(mediaId: assetId)) ?? []
        let visibleScenes = scenes.filter { $0.endMs <= positionMs }
        let sceneMatches = Array(Self.rankScenes(visibleScenes, terms: terms).prefix(2))

        var citations: [PlayerCompanionCitation] = []
        for scene in sceneMatches {
            let summary = scene.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            citations.append(
                PlayerCompanionCitation(startMs: scene.startMs, endMs: scene.endMs, text: summary.isEmpty ? scene.title : summary)
            )
        }
        for segment in lineMatches {
            citations.append(PlayerCompanionCitation(startMs: segment.startMs, endMs: segment.endMs, text: segment.text))
        }
        if citations.isEmpty {
            for segment in safe.suffix(4) {
                citations.append(PlayerCompanionCitation(startMs: segment.startMs, endMs: segment.endMs, text: segment.text))
            }
        }

        let safeContext = citations
            .map { "[\(PlayerFormatting.formatLongClock(milliseconds: $0.startMs))-\(PlayerFormatting.formatLongClock(milliseconds: $0.endMs))] \($0.text)" }
            .joined(separator: "\n")

        if let llmClient {
            let response = try await llmClient.complete(
                LlmRequest(
                    messages: [
                        LlmMessage(
                            role: .user,
                            text: Self.prompt(question: question, safeContext: safeContext, positionMs: positionMs)
                        ),
                    ],
                    temperature: 0.2,
                    maxOutputTokens: 512
                )
            )
            let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return PlayerCompanionAnswer(text: text, citations: citations)
            }
        }

        return PlayerCompanionAnswer(
            text: "根据你已经看到的内容：" + citations.map(\.text).joined(separator: " "),
            citations: citations
        )
    }

    // MARK: 纯函数（便于测试）

    /// 只保留在 [positionMs] 之前已经播完的字幕。
    static func visibleBefore(_ segments: [TranscriptSegment], positionMs: Int) -> [TranscriptSegment] {
        segments.filter { $0.endMs <= positionMs }
    }

    static func prompt(question: String, safeContext: String, positionMs: Int) -> String {
        "你是 Open Filmly 的 AI Companion。用户当前播放到 \(PlayerFormatting.formatLongClock(milliseconds: positionMs))。\n"
            + "你只能根据“已看过的内容”回答，严禁剧透后续剧情。\n"
            + "如果上下文不足以回答，就明确说不知道，并建议回看相关时间点。\n"
            + "用简洁中文回答。\n\n"
            + "已看过的内容：\n\(safeContext)\n\n"
            + "用户问题：\(question)"
    }

    /// 问题分词：中文片段保留整段（≥2 字）并拆成单字，其余语言保留长度 > 1 的词。
    static func terms(from question: String) -> [String] {
        let lower = question.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，。？?！!、"))
        var tokens: [String] = []
        var seen = Set<String>()
        func add(_ token: String) {
            if seen.insert(token).inserted { tokens.append(token) }
        }
        for part in lower.components(separatedBy: separators) where !part.isEmpty {
            let hasCjk = part.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
            if hasCjk {
                if part.count >= 2 { add(part) }
                for character in part { add(String(character)) }
            } else if part.count > 1 {
                add(part)
            }
        }
        return tokens
    }

    static func rankLines(_ lines: [TranscriptSegment], terms: [String]) -> [TranscriptSegment] {
        if terms.isEmpty { return Array(lines.suffix(3)) }
        var scored: [(segment: TranscriptSegment, score: Int, order: Int)] = []
        for (order, line) in lines.enumerated() {
            let haystack = line.text.lowercased()
            var score = 0
            for term in terms where haystack.contains(term) {
                score += term.count > 1 ? 2 : 1
            }
            if score > 0 { scored.append((line, score, order)) }
        }
        // 稳定排序：同分保持时间先后。
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .map(\.segment)
    }

    static func rankScenes(_ scenes: [ContentSegment], terms: [String]) -> [ContentSegment] {
        if scenes.isEmpty { return [] }
        if terms.isEmpty { return Array(scenes.suffix(1)) }
        var scored: [(scene: ContentSegment, score: Int, order: Int)] = []
        for (order, scene) in scenes.enumerated() {
            let haystack = "\(scene.title) \(scene.summary)".lowercased()
            var score = 0
            for term in terms where haystack.contains(term) {
                score += term.count > 1 ? 2 : 1
            }
            if score > 0 { scored.append((scene, score, order)) }
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .map(\.scene)
    }
}

// MARK: - 由已索引字幕导出 SRT（播放器字幕面板里的「AI 转录」条目）

public enum PlayerTranscriptSubtitleExporter {
    /// 把字幕片段写成 UTF-8 SRT 文件并返回其路径；没有片段时返回 `nil`。
    public static func writeSrt(
        segments: [TranscriptSegment],
        assetId: String,
        directory: URL
    ) throws -> URL? {
        let usable = segments
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.startMs < $1.startMs }
        guard !usable.isEmpty else { return nil }

        var body = ""
        for (index, segment) in usable.enumerated() {
            body += "\(index + 1)\n"
            body += "\(timestamp(segment.startMs)) --> \(timestamp(max(segment.endMs, segment.startMs + 1)))\n"
            body += segment.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = assetId.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }
            .joined()
        let target = directory.appendingPathComponent("\(String(safeName.suffix(80))).ai.srt")
        try Data(body.utf8).write(to: target, options: .atomic)
        return target
    }

    static func timestamp(_ milliseconds: Int) -> String {
        let ms = max(0, milliseconds)
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms % 3_600_000) / 60_000, (ms % 60_000) / 1000, ms % 1000)
    }
}
