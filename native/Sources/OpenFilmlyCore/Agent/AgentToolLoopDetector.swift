import CryptoKit
import Foundation

public enum AgentToolLoopLevel: Equatable, Sendable {
    case none
    case warning
    case critical
}

public struct AgentToolLoopCheckResult: Equatable, Sendable {
    public let level: AgentToolLoopLevel
    public let message: String?

    public static let pass = AgentToolLoopCheckResult(level: .none, message: nil)

    public init(level: AgentToolLoopLevel, message: String?) {
        self.level = level
        self.message = message
    }
}

public struct AgentToolLoopConfig: Sendable, Equatable {
    public let historySize: Int
    public let warningThreshold: Int
    public let criticalThreshold: Int
    public let unknownToolThreshold: Int

    public init(
        historySize: Int = 24,
        warningThreshold: Int = 2,
        criticalThreshold: Int = 3,
        unknownToolThreshold: Int = 2
    ) {
        let warn = max(1, warningThreshold)
        let crit = max(warn + 1, criticalThreshold)
        self.warningThreshold = warn
        self.criticalThreshold = crit
        self.unknownToolThreshold = max(1, unknownToolThreshold)
        self.historySize = max(historySize, crit * 2)
    }
}

/// 借鉴 OpenMinis `ToolLoopDetector` 的工具循环检测与熔断器：
/// - 未知工具重复熔断；
/// - 相同工具 + 相同参数无进展重复警告与熔断；
/// - A → B → A → B 无进展乒乓循环检测。
public final class AgentToolLoopDetector: @unchecked Sendable {
    private struct Record {
        let toolName: String
        let argsHash: String
        let resultHash: String
        let isUnknown: Bool
    }

    private let config: AgentToolLoopConfig
    private let lock = NSLock()
    private var records: [Record] = []

    public init(config: AgentToolLoopConfig = AgentToolLoopConfig()) {
        self.config = config
    }

    public func check(toolName: String, arguments: [String: AnyCodableValue]) -> AgentToolLoopCheckResult {
        lock.withLock {
            let unknownStreak = tailUnknownStreak(for: toolName)
            if unknownStreak >= config.unknownToolThreshold {
                return AgentToolLoopCheckResult(
                    level: .critical,
                    message: "[LOOP BLOCKED] 已连续 \(unknownStreak) 次调用不存在的工具「\(toolName)」，已停止重试；请基于现有信息直接回答用户。"
                )
            }

            let argsHash = Self.hash(AgentJson.encode(arguments))
            if isPingPongLoop(nextTool: toolName, nextArgsHash: argsHash) {
                return AgentToolLoopCheckResult(
                    level: .critical,
                    message: "[LOOP BLOCKED] 检测到工具交替重复且结果无变化，已熔断本次调用；请直接总结已有结果回复用户。"
                )
            }

            let streak = noProgressStreak(toolName: toolName, argsHash: argsHash)
            if streak >= config.criticalThreshold {
                return AgentToolLoopCheckResult(
                    level: .critical,
                    message: "[LOOP BLOCKED] 工具「\(toolName)」已使用相同参数重复返回无进展结果 \(streak) 次，已阻断继续重试；请直接基于已有信息回答。"
                )
            }
            if streak >= config.warningThreshold {
                return AgentToolLoopCheckResult(
                    level: .warning,
                    message: "提示：工具「\(toolName)」近期已使用相同参数调用 \(streak) 次且结果一致，如无需新信息请直接汇总回复。"
                )
            }
            return .pass
        }
    }

    public func record(
        toolName: String,
        arguments: [String: AnyCodableValue],
        resultSummary: String,
        isUnknown: Bool
    ) {
        lock.withLock {
            let entry = Record(
                toolName: toolName,
                argsHash: Self.hash(AgentJson.encode(arguments)),
                resultHash: Self.hash(resultSummary),
                isUnknown: isUnknown
            )
            records.append(entry)
            if records.count > config.historySize {
                records.removeFirst(records.count - config.historySize)
            }
        }
    }

    private func tailUnknownStreak(for toolName: String) -> Int {
        var count = 0
        for item in records.reversed() {
            guard item.isUnknown && item.toolName == toolName else { break }
            count += 1
        }
        return count
    }

    private func noProgressStreak(toolName: String, argsHash: String) -> Int {
        let matching = records.filter { !$0.isUnknown && $0.toolName == toolName && $0.argsHash == argsHash }
        guard let latestHash = matching.last?.resultHash else { return 0 }
        var count = 0
        for item in matching.reversed() {
            guard item.resultHash == latestHash else { break }
            count += 1
        }
        return count
    }

    private func isPingPongLoop(nextTool: String, nextArgsHash: String) -> Bool {
        guard records.count >= 4 else { return false }
        let tail = Array(records.suffix(4))
        let pairMatches = tail[0].toolName == tail[2].toolName
            && tail[0].argsHash == tail[2].argsHash
            && tail[0].resultHash == tail[2].resultHash
            && tail[1].toolName == tail[3].toolName
            && tail[1].argsHash == tail[3].argsHash
            && tail[1].resultHash == tail[3].resultHash
            && tail[0].toolName != tail[1].toolName
        return pairMatches && nextTool == tail[0].toolName && nextArgsHash == tail[0].argsHash
    }

    private static func hash(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
