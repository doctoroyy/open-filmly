import CryptoKit
import Foundation

// MARK: - 本地 AI Worker 字幕生成（设置页「选择视频生成 AI 字幕」）
//
// 对应 Flutter：
// - `lib/services/intelligence/ai_worker_client.dart`（JSON Lines over stdio 协议）
// - `lib/services/intelligence/ai_provider.dart`（`LocalWorkerProvider.transcribe / translate`）
// - `lib/services/intelligence/transcript_correction_service.dart`
// - `lib/services/intelligence/media_intelligence_service.dart`（`generateSubtitlesForLocalFile`）
// - `lib/services/intelligence/subtitle_generation_service.dart`（SRT / VTT 写出）
//
// Worker 是用户自行提供的本机可执行文件，只在桌面端可用（iOS 无法派生子进程，
// Flutter 版同样只在桌面端显示相关设置与按钮）。

/// Worker 返回的一条转录片段。
public struct LocalAiTranscriptLine: Equatable, Sendable {
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var language: String
    public var speaker: String?
    public var translatedText: String?

    public init(
        startMs: Int,
        endMs: Int,
        text: String,
        language: String = "",
        speaker: String? = nil,
        translatedText: String? = nil
    ) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.language = language
        self.speaker = speaker
        self.translatedText = translatedText
    }
}

/// 一次「转录 →（可选）翻译 → 写出 SRT/VTT」的结果。
public struct LocalAiSubtitleResult: Equatable, Sendable {
    /// 稳定的资产标识（来源 + 路径 + 大小 / 修改时间的 SHA-256），同时是字幕文件名前缀。
    public let assetId: String
    public let sourceLanguage: String
    public let outputLanguage: String
    /// 是否写出了译文字幕。
    public let translated: Bool
    /// 请求了翻译但翻译步骤失败（此时仍会写出原语言字幕）。
    public let translationFailed: Bool
    public let lines: [LocalAiTranscriptLine]
    /// 写出的字幕文件（先 `.srt` 后 `.vtt`）。
    public let artifactPaths: [String]
}

public struct LocalAiWorkerError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// 字幕转录结果的确定性清洗与 SRT / VTT 渲染（纯函数，全平台可用、可单测）。
public enum LocalAiSubtitleFormatter {
    /// 入库前的上下文安全清洗：按时间排序、修正倒退 / 负数时间戳、折叠空白与重复标点、丢弃空行。
    /// 不臆造文字，也不改动有效时间轴。
    public static func correct(_ input: [LocalAiTranscriptLine]) -> [LocalAiTranscriptLine] {
        let ordered = input.sorted { lhs, rhs in
            lhs.startMs == rhs.startMs ? lhs.endMs < rhs.endMs : lhs.startMs < rhs.startMs
        }
        var previousStart = 0
        var output: [LocalAiTranscriptLine] = []
        output.reserveCapacity(ordered.count)
        for segment in ordered {
            let start = segment.startMs < previousStart ? previousStart : segment.startMs
            let end = segment.endMs <= start ? start + 1 : segment.endMs
            let text = cleanText(segment.text)
            if text.isEmpty { continue }
            var next = segment
            next.startMs = start
            next.endMs = end
            next.text = text
            output.append(next)
            previousStart = start
        }
        return output
    }

    static func cleanText(_ value: String) -> String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"([.!?。！？])\1+"#, with: "$1", options: .regularExpression)
        return text
    }

    public static func toSrt(_ lines: [LocalAiTranscriptLine], translated: Bool = false) -> String {
        var output = ""
        var index = 1
        for line in lines {
            let text = displayText(line, translated: translated)
            if text.isEmpty || line.endMs <= line.startMs { continue }
            output += "\(index)\n"
            output += "\(timestamp(line.startMs, separator: ",")) --> \(timestamp(line.endMs, separator: ","))\n"
            output += "\(text)\n\n"
            index += 1
        }
        return output
    }

    public static func toVtt(_ lines: [LocalAiTranscriptLine], translated: Bool = false) -> String {
        var output = "WEBVTT\n\n"
        for line in lines {
            let text = displayText(line, translated: translated)
            if text.isEmpty || line.endMs <= line.startMs { continue }
            output += "\(timestamp(line.startMs, separator: ".")) --> \(timestamp(line.endMs, separator: "."))\n"
            output += "\(text)\n\n"
        }
        return output
    }

    private static func displayText(_ line: LocalAiTranscriptLine, translated: Bool) -> String {
        if translated, let translatedText = line.translatedText, !translatedText.isEmpty {
            return translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return line.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func timestamp(_ milliseconds: Int, separator: String) -> String {
        let clamped = max(0, milliseconds)
        let hours = clamped / 3_600_000
        let minutes = (clamped / 60_000) % 60
        let seconds = (clamped / 1000) % 60
        let millis = clamped % 1000
        return String(format: "%02d:%02d:%02d%@%03d", hours, minutes, seconds, separator, millis)
    }

    /// `zh-CN` 与 `zh_TW` 视为同一基础语言，此时无需翻译。
    public static func sameLanguage(_ left: String, _ right: String) -> Bool {
        func base(_ value: String) -> String {
            let lowered = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lowered.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        }
        let l = base(left)
        let r = base(right)
        return !l.isEmpty && !r.isEmpty && l == r
    }

    /// 本地文件的稳定资产标识（对应 Flutter `MediaIdentityService.fromFile(...).identityKey`）。
    public static func assetId(forLocalFile path: String) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
        let modified = (attributes?[.modificationDate] as? Date).map { date -> String in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            formatter.timeZone = TimeZone(identifier: "UTC")
            return formatter.string(from: date)
        } ?? ""
        let material = "local|\(path)|stat:\(size):\(modified)"
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 私有、可随时清理的 AI 缓存目录下的字幕输出目录。
    /// 刻意放在用户媒体目录之外：生成字幕既不改动媒体库内容，也不需要 NAS / WebDAV 的写权限。
    public static func defaultSubtitleDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support
            .appendingPathComponent("Open Filmly", isDirectory: true)
            .appendingPathComponent("intelligence", isDirectory: true)
            .appendingPathComponent("subtitles", isDirectory: true)
    }

    /// 把字幕写成 `<assetId>.<language>.srt` 与 `.vtt`，返回写出的文件路径。
    public static func writeArtifacts(
        lines: [LocalAiTranscriptLine],
        assetId: String,
        language: String,
        translated: Bool,
        directory: URL? = nil
    ) throws -> [String] {
        let output = directory ?? defaultSubtitleDirectory()
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let srt = output.appendingPathComponent("\(assetId).\(language).srt")
        let vtt = output.appendingPathComponent("\(assetId).\(language).vtt")
        try toSrt(lines, translated: translated).write(to: srt, atomically: true, encoding: .utf8)
        try toVtt(lines, translated: translated).write(to: vtt, atomically: true, encoding: .utf8)
        return [srt.path, vtt.path]
    }
}

#if os(macOS)

/// 与本机 AI Worker 子进程对话的会话：每行一个 JSON 请求 / 响应。
///
/// 请求：`{"id": "...", "method": "transcribe", "input": {...}}`
/// 响应：`{"id": "...", "type": "progress" | "result" | "error", ...}`
///
/// 非 `Sendable`：只在单个异步函数内部串行使用。
private final class LocalAiWorkerSession {
    private let process: Process
    private let stdinHandle: FileHandle
    private var lineIterator: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator
    private var counter = 0

    init(executablePath: String, arguments: [String] = []) throws {
        let trimmed = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.isExecutableFile(atPath: trimmed) else {
            throw LocalAiWorkerError("本地 Worker 不存在或不可执行：\(trimmed)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: trimmed)
        process.arguments = arguments
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw LocalAiWorkerError("无法启动本地 Worker：\(error.localizedDescription)")
        }
        self.process = process
        self.stdinHandle = stdin.fileHandleForWriting
        self.lineIterator = stdout.fileHandleForReading.bytes.lines.makeAsyncIterator()
    }

    /// 发送一次请求并等待其 `result` / `error`；期间的 `progress` 通过回调上报。
    func request(
        _ method: String,
        input: [String: Any],
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> [String: Any] {
        counter += 1
        let id = "\(Int(Date().timeIntervalSince1970 * 1_000_000))-\(counter)"
        let payload: [String: Any] = ["id": id, "method": method, "input": input]
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        do {
            try stdinHandle.write(contentsOf: data)
        } catch {
            throw LocalAiWorkerError("向 Worker 发送请求失败：\(error.localizedDescription)")
        }

        while true {
            let line: String?
            do {
                line = try await lineIterator.next()
            } catch {
                throw LocalAiWorkerError(error.localizedDescription)
            }
            guard let line else { throw LocalAiWorkerError("Worker exited") }
            guard let lineData = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let messageId = message["id"].map({ "\($0)" }), messageId == id
            else { continue }

            switch message["type"] as? String {
            case "progress":
                if let value = (message["progress"] as? NSNumber)?.doubleValue {
                    onProgress?(min(1, max(0, value)))
                }
            case "result":
                return (message["result"] as? [String: Any]) ?? [:]
            case "error":
                let error = message["error"]
                let text: String
                if let map = error as? [String: Any] {
                    text = (map["message"].map { "\($0)" }) ?? "Unknown worker error"
                } else {
                    text = error.map { "\($0)" } ?? "Unknown worker error"
                }
                throw LocalAiWorkerError(text)
            default:
                continue
            }
        }
    }

    func close() {
        try? stdinHandle.close()
        if process.isRunning { process.terminate() }
    }
}

/// 首发版完整字幕流水线：转录 → 清洗 →（语言不同则）翻译 → 写出外挂 SRT / VTT。
/// 全程不触碰用户的媒体目录。
public struct LocalAiSubtitleGenerator: Sendable {
    public let workerPath: String
    public let modelDirectory: String

    public init(workerPath: String, modelDirectory: String = "") {
        self.workerPath = workerPath
        self.modelDirectory = modelDirectory
    }

    public func generateSubtitles(
        forLocalFile path: String,
        model: String,
        sourceLanguage: String = "auto",
        targetLanguage: String,
        outputDirectory: URL? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> LocalAiSubtitleResult {
        let session = try LocalAiWorkerSession(executablePath: workerPath)
        defer { session.close() }
        let assetId = LocalAiSubtitleFormatter.assetId(forLocalFile: path)

        // 1. 转录
        let transcription: [String: Any]
        do {
            transcription = try await session.request(
                "transcribe",
                input: [
                    "path": path,
                    "language": sourceLanguage,
                    "model": model,
                    "modelDirectory": modelDirectory,
                ],
                onProgress: onProgress
            )
        } catch {
            throw LocalAiWorkerError("Transcription failed: \(error.localizedDescription)")
        }
        let resultLanguage = (transcription["language"].map { "\($0)" }) ?? sourceLanguage
        let rawSegments = (transcription["segments"] as? [Any]) ?? []
        let parsed: [LocalAiTranscriptLine] = rawSegments.compactMap { raw in
            guard let map = raw as? [String: Any] else { return nil }
            return LocalAiTranscriptLine(
                startMs: Int(((map["startMs"] as? NSNumber)?.doubleValue ?? 0).rounded()),
                endMs: Int(((map["endMs"] as? NSNumber)?.doubleValue ?? 0).rounded()),
                text: map["text"].map { "\($0)" } ?? "",
                language: (map["language"].map { "\($0)" }) ?? resultLanguage,
                speaker: map["speaker"].flatMap { $0 is NSNull ? nil : "\($0)" }
            )
        }
        var lines = LocalAiSubtitleFormatter.correct(parsed)

        // 2. 语言与目标语言不同才翻译；翻译失败不影响原语言字幕产出。
        let detectedLanguage = lines
            .map { $0.language.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? sourceLanguage
        let target = targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        var translationFailed = false
        if !lines.isEmpty, !target.isEmpty,
           !LocalAiSubtitleFormatter.sameLanguage(detectedLanguage, target) {
            do {
                let translation = try await session.request(
                    "translate",
                    input: [
                        "texts": lines.map(\.text),
                        "sourceLanguage": detectedLanguage,
                        "targetLanguage": target,
                        "model": model,
                    ],
                    onProgress: onProgress
                )
                let texts = ((translation["texts"] as? [Any]) ?? []).map { "\($0)" }
                for index in lines.indices {
                    lines[index].translatedText = index < texts.count
                        ? texts[index].trimmingCharacters(in: .whitespacesAndNewlines)
                        : nil
                }
            } catch {
                translationFailed = true
            }
        }

        // 3. 写出外挂字幕
        let translated = !target.isEmpty && lines.contains {
            !($0.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let outputLanguage = translated ? target : (detectedLanguage.isEmpty ? "source" : detectedLanguage)
        let artifacts = try LocalAiSubtitleFormatter.writeArtifacts(
            lines: lines,
            assetId: assetId,
            language: outputLanguage,
            translated: translated,
            directory: outputDirectory
        )

        return LocalAiSubtitleResult(
            assetId: assetId,
            sourceLanguage: detectedLanguage,
            outputLanguage: outputLanguage,
            translated: translated,
            translationFailed: translationFailed,
            lines: lines,
            artifactPaths: artifacts
        )
    }
}

#endif
