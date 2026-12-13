import Foundation

/// 工具参数修复结果。
public struct AgentToolArgsRepairOutcome: Sendable, Equatable {
    public let arguments: [String: AnyCodableValue]
    public let repairs: [String]

    public init(arguments: [String: AnyCodableValue], repairs: [String]) {
        self.arguments = arguments
        self.repairs = repairs
    }
}

/// 借鉴 OpenMinis `ToolPreflight` 的工具参数修复与预检器：
/// 1. 截断 JSON 闭合修复（流式输出意外中断时挽救常见尾括号缺失）；
/// 2. 依据 Tool Schema 做标量类型规范化（如 `"5"` → `5`、`2024` → `"2024"`、`"true"` → `true`）；
/// 3. 缺失必填字段时按编辑距离 ≤ 1 模糊纠正键名拼写错误；
/// 4. 执行前阻断未知工具或缺失必填参数的调用，把明确错误返回给模型自纠。
public enum AgentToolPreflight {
    private static let truncationSuffixes = [
        "", "\"", "\"}", "\"]}", "}", "}}", "]}", "]}}", "]", "]]",
    ]

    public static func repair(
        toolName: String,
        rawArgumentsJson: String?,
        definitions: [AgentToolDefinition]
    ) -> AgentToolArgsRepairOutcome {
        var repairs: [String] = []
        var working = parseOrRepairJson(rawArgumentsJson, repairs: &repairs)
        guard let definition = definitions.first(where: { $0.name == toolName }) else {
            return AgentToolArgsRepairOutcome(arguments: working, repairs: repairs)
        }
        let properties = definition.parametersSchema["properties"]?.objectValue ?? [:]
        let requiredKeys = definition.parametersSchema["required"]?.stringListValue ?? []

        applyFuzzyRequiredKeyRepair(&working, requiredKeys: requiredKeys, knownKeys: Set(properties.keys), repairs: &repairs)
        applyScalarTypeCoercion(&working, properties: properties, repairs: &repairs)
        return AgentToolArgsRepairOutcome(arguments: working, repairs: repairs)
    }

    public static func validate(
        toolName: String,
        arguments: [String: AnyCodableValue],
        definitions: [AgentToolDefinition]
    ) -> String? {
        guard let definition = definitions.first(where: { $0.name == toolName }) else {
            let available = definitions.map(\.name).joined(separator: ", ")
            return "未知工具「\(toolName)」。请改用已注册工具之一：\(available)"
        }
        let requiredKeys = definition.parametersSchema["required"]?.stringListValue ?? []
        let missing = requiredKeys.filter { isMissingValue(arguments[$0]) }
        guard missing.isEmpty else {
            return "工具「\(toolName)」缺少必填参数：\(missing.joined(separator: ", "))。请补全有效值后重试。"
        }
        return nil
    }

    // MARK: - 内部修复步骤

    private static func parseOrRepairJson(
        _ rawJson: String?,
        repairs: inout [String]
    ) -> [String: AnyCodableValue] {
        guard let rawJson else { return [:] }
        let trimmed = rawJson.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        if let parsed = decodeJsonObject(trimmed) {
            return parsed
        }
        for suffix in truncationSuffixes where !suffix.isEmpty {
            if let salvaged = decodeJsonObject(trimmed + suffix) {
                repairs.append("truncation+\(suffix)")
                return salvaged
            }
        }
        return [:]
    }

    private static func decodeJsonObject(_ text: String) -> [String: AnyCodableValue]? {
        guard let data = text.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return AnyCodableValue.wrappingObject(dict)
    }

    private static func applyFuzzyRequiredKeyRepair(
        _ working: inout [String: AnyCodableValue],
        requiredKeys: [String],
        knownKeys: Set<String>,
        repairs: inout [String]
    ) {
        for required in requiredKeys where isMissingValue(working[required]) {
            let candidates = working.keys.filter { !knownKeys.contains($0) && editDistance($0, required) <= 1 }
            guard let matched = candidates.sorted().first, let value = working.removeValue(forKey: matched) else {
                continue
            }
            working[required] = value
            repairs.append("fuzzy:\(matched)->\(required)")
        }
    }

    private static func applyScalarTypeCoercion(
        _ working: inout [String: AnyCodableValue],
        properties: [String: AnyCodableValue],
        repairs: inout [String]
    ) {
        for (key, value) in working {
            guard let expectedType = properties[key]?.objectValue?["type"]?.stringValue,
                  let coerced = coerce(value, to: expectedType) else {
                continue
            }
            working[key] = coerced
            repairs.append("coerce:\(key)->\(expectedType)")
        }
    }

    private static func coerce(_ value: AnyCodableValue, to expectedType: String) -> AnyCodableValue? {
        switch expectedType {
        case "string":
            return coerceToString(value)
        case "integer":
            return coerceToInt(value)
        case "number":
            return coerceToDouble(value)
        case "boolean":
            return coerceToBool(value)
        default:
            return nil
        }
    }

    private static func coerceToString(_ value: AnyCodableValue) -> AnyCodableValue? {
        switch value {
        case .int(let v): return .string(String(v))
        case .double(let v): return .string(String(v))
        case .bool(let v): return .string(v ? "true" : "false")
        default: return nil
        }
    }

    private static func coerceToInt(_ value: AnyCodableValue) -> AnyCodableValue? {
        switch value {
        case .string(let s):
            guard let parsed = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            return .int(parsed)
        case .double(let d):
            return .int(Int(d))
        default:
            return nil
        }
    }

    private static func coerceToDouble(_ value: AnyCodableValue) -> AnyCodableValue? {
        guard case .string(let s) = value,
              let parsed = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return .double(parsed)
    }

    private static func coerceToBool(_ value: AnyCodableValue) -> AnyCodableValue? {
        guard case .string(let s) = value else { return nil }
        switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": return .bool(true)
        case "false", "0", "no": return .bool(false)
        default: return nil
        }
    }

    private static func isMissingValue(_ value: AnyCodableValue?) -> Bool {
        guard let value else { return true }
        switch value {
        case .null: return true
        case .string(let s): return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: return false
        }
    }

    /// Damerau-Levenshtein 编辑距离（支持单字符插入/删除/替换及相邻字符换位，如 `qurey` → `query` 距离为 1）。
    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs.lowercased())
        let b = Array(rhs.lowercased())
        let m = a.count
        let n = b.count
        if abs(m - n) > 2 { return abs(m - n) }
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = i }
        for j in 0...n { dp[0][j] = j }
        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }
}
