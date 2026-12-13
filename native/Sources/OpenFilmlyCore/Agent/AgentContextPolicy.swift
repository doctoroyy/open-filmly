import Foundation

/// 借鉴 OpenMinis `ContextPolicy` 的上下文预算估算、工具输出裁剪与历史压缩器。
public enum AgentContextPolicy {
    public static let defaultHistoryBudgetTokens = 6_000
    public static let defaultKeepRecentMessages = 10
    public static let defaultToolResultMaxChars = 6_000

    /// 估算文本 token 数：CJK 字符按 ~1.5 char/token，其余按 ~3.8 char/token 粗略估算。
    public static func estimateTokens(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var cjk = 0
        var other = 0
        for scalar in text.unicodeScalars {
            if scalar.value >= 0x4E00 && scalar.value <= 0x9FFF {
                cjk += 1
            } else {
                other += 1
            }
        }
        return max(1, Int(ceil(Double(cjk) / 1.4 + Double(other) / 3.8)))
    }

    /// 序列化工具输出并在超限时结构化裁剪，保留 `success` / `summary` 并标注 `truncated: true`。
    public static func encodeToolResult(
        _ payload: [String: AnyCodableValue],
        maxChars: Int = defaultToolResultMaxChars
    ) -> String {
        let encoded = AgentJson.encode(payload)
        guard encoded.count > maxChars else { return encoded }

        var reduced = shrinkArrays(in: payload)
        reduced["truncated"] = .bool(true)
        let afterArrayShrink = AgentJson.encode(reduced)
        if afterArrayShrink.count <= maxChars {
            return afterArrayShrink
        }

        var minimal: [String: AnyCodableValue] = [
            "success": payload["success"] ?? .bool(true),
            "summary": payload["summary"] ?? .string("工具返回内容较长已自动裁剪"),
            "truncated": .bool(true),
        ]
        if let count = payload["count"] { minimal["count"] = count }
        if let planId = payload["planId"] { minimal["planId"] = planId }
        let minimalEncoded = AgentJson.encode(minimal)
        if minimalEncoded.count <= maxChars {
            return minimalEncoded
        }
        let budget = max(120, maxChars - 80)
        let clippedSummary = String((minimal["summary"]?.stringValue ?? "").prefix(budget))
        minimal["summary"] = .string(clippedSummary + "…")
        return AgentJson.encode(minimal)
    }

    /// 当历史消息超出 token 预算时，保留最近 `keepRecentCount` 条原文，将更早消息压缩为一条要点摘要。
    public static func compactHistory(
        _ history: [AgentModelContextMessage],
        budgetTokens: Int = defaultHistoryBudgetTokens,
        keepRecentCount: Int = defaultKeepRecentMessages
    ) -> [AgentModelContextMessage] {
        let cleaned = history.filter { !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let totalTokens = cleaned.reduce(0) { $0 + estimateTokens($1.content) }
        guard totalTokens > budgetTokens, cleaned.count > keepRecentCount else {
            return cleaned
        }

        let splitIndex = cleaned.count - keepRecentCount
        let older = cleaned[..<splitIndex]
        let recent = Array(cleaned[splitIndex...])
        let digestLines = older.suffix(12).map { item -> String in
            let speaker = item.isModel ? "助手" : "用户"
            let condensed = item.content
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = condensed.count > 90 ? String(condensed.prefix(90)) + "…" : condensed
            return "- \(speaker)：\(clipped)"
        }
        let summaryMessage = AgentModelContextMessage(
            isModel: true,
            content: "【早期对话要点（共压缩 \(older.count) 条）】\n" + digestLines.joined(separator: "\n")
        )
        return [summaryMessage] + recent
    }

    private static func shrinkArrays(in payload: [String: AnyCodableValue]) -> [String: AnyCodableValue] {
        var result: [String: AnyCodableValue] = [:]
        for (key, value) in payload {
            if case .array(let list) = value, list.count > 6 {
                let preview = list.prefix(6).map(shrinkObjectStrings)
                result[key] = .array(preview)
                result["\(key)TotalCount"] = .int(list.count)
            } else {
                result[key] = shrinkObjectStrings(value)
            }
        }
        return result
    }

    private static func shrinkObjectStrings(_ value: AnyCodableValue) -> AnyCodableValue {
        switch value {
        case .string(let text) where text.count > 140:
            return .string(String(text.prefix(140)) + "…")
        case .object(let map):
            return .object(map.mapValues(shrinkObjectStrings))
        default:
            return value
        }
    }
}
