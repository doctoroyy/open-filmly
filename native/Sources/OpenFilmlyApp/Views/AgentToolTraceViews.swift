import OpenFilmlyCore
import SwiftUI

/// 单次工具调用在 UI 中的紧凑展示模型（对应 Flutter `AgentToolTraceViewModel`）。
struct AgentToolTraceViewModel: Identifiable, Equatable {
    let callId: String
    let toolName: String
    let displayName: String
    /// 已序列化的调用参数 JSON；无参数时为空串。
    let argumentsJson: String
    let summary: String
    let isRunning: Bool
    let isError: Bool
    let durationMs: Int?

    var id: String { callId }

    private static func normalizedArguments(_ json: String) -> String {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed == "{}") ? "" : trimmed
    }

    /// 从已落库的 `AgentToolTrace` 转换。
    init(trace: AgentToolTrace) {
        callId = trace.id
        toolName = trace.toolName
        displayName = AgentToolbox.displayName(for: trace.toolName)
        argumentsJson = Self.normalizedArguments(trace.argumentsJson)
        summary = trace.outputSummary
        isRunning = false
        isError = !trace.succeeded
        durationMs = trace.durationMs > 0 ? trace.durationMs : nil
    }

    /// 从流式进行中的工具调用转换。
    init(live: AgentLiveToolTrace) {
        callId = live.trace.id
        toolName = live.trace.toolName
        let label = live.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        displayName = label.isEmpty ? AgentToolbox.displayName(for: live.trace.toolName) : label
        argumentsJson = Self.normalizedArguments(live.trace.argumentsJson)
        summary = live.trace.outputSummary
        isRunning = live.isRunning
        isError = !live.isRunning && !live.trace.succeeded
        durationMs = live.trace.durationMs > 0 ? live.trace.durationMs : nil
    }
}

private func agentFormatToolDuration(_ ms: Int) -> String {
    ms < 1000 ? "\(ms)ms" : String(format: "%.1fs", Double(ms) / 1000)
}

/// 紧凑可折叠 Tool Call 步骤条（移植自 Flutter `AgentToolTraceBar`）：
/// 默认折叠为单行轨迹（状态微点/加载圈 + 工具中文名/数量 + 摘要 + 耗时），
/// 点击平滑展开查看每步的参数与返回摘要，多工具调用自动归组折叠不刷屏。
struct AgentToolTraceBar: View {
    @Environment(\.filmlyTokens) private var t

    let traces: [AgentToolTraceViewModel]
    var groupId = "live"

    @State private var expanded = false

    private var anyRunning: Bool { traces.contains(where: \.isRunning) }
    private var anyError: Bool { traces.contains(where: \.isError) }
    private var totalDurationMs: Int { traces.reduce(0) { $0 + ($1.durationMs ?? 0) } }

    private var headerLabel: String {
        if anyRunning {
            let active = traces.last(where: \.isRunning) ?? traces[traces.count - 1]
            return "正在\(active.displayName)…"
        }
        if traces.count == 1 { return traces[0].displayName }
        return "已执行 \(traces.count) 步工具调用"
    }

    private var headerSummary: String {
        if anyRunning { return "" }
        if traces.count == 1 { return traces[0].summary }
        var seen: Set<String> = []
        return traces.map(\.displayName).filter { seen.insert($0).inserted }.joined(separator: " · ")
    }

    var body: some View {
        if !traces.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                } label: {
                    header
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent_tool_trace_toggle_\(groupId)")

                if expanded {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(traces.enumerated()), id: \.element.id) { index, trace in
                            if index > 0 {
                                Rectangle().fill(t.divider).frame(height: 0.5).padding(.vertical, 7)
                            }
                            AgentToolTraceDetailItem(trace: trace)
                        }
                    }
                    .padding(EdgeInsets(top: 8, leading: 11, bottom: 9, trailing: 11))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) {
                        Rectangle().fill(t.divider).frame(height: 0.5)
                    }
                    .transition(.opacity)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("agent_tool_trace_details_\(groupId)")
                }
            }
            .filmlyCardDecoration(radius: 12, withShadow: false)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent_tool_trace_\(groupId)")
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            AgentToolStatusDot(isRunning: anyRunning, isError: anyError)
            Text(headerLabel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(t.textPrimary)
                .lineLimit(1)
                .padding(.leading, 8)
                .layoutPriority(1)
            if !headerSummary.isEmpty {
                Text(headerSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
                    .padding(.leading, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }
            if totalDurationMs > 0 {
                Text(agentFormatToolDuration(totalDurationMs))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(t.textMuted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.leading, 8)
            }
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(t.textMuted)
                .frame(width: 16, height: 16)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct AgentToolTraceDetailItem: View {
    @Environment(\.filmlyTokens) private var t

    let trace: AgentToolTraceViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 0) {
                AgentToolStatusDot(isRunning: trace.isRunning, isError: trace.isError)
                Text(trace.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                    .padding(.leading, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let durationMs = trace.durationMs, durationMs > 0 {
                    Text(agentFormatToolDuration(durationMs))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(t.textMuted)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            if !trace.argumentsJson.isEmpty {
                Text(trace.argumentsJson)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(t.textSecondary)
                    .lineSpacing(11 * 0.15)
                    .lineLimit(4)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .filmlyInsetDecoration(radius: 7)
            }
            if !trace.summary.isEmpty {
                Text(trace.summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(trace.isError ? t.danger : t.textSecondary)
                    .lineSpacing(11.5 * 0.2)
                    .lineLimit(3)
            }
        }
    }
}

private struct AgentToolStatusDot: View {
    @Environment(\.filmlyTokens) private var t

    let isRunning: Bool
    let isError: Bool

    var body: some View {
        if isRunning {
            FilmlySpinner(size: 11, lineWidth: 1.6, color: t.accent)
        } else {
            Circle()
                .fill(isError ? t.danger : t.success)
                .frame(width: 7, height: 7)
        }
    }
}
