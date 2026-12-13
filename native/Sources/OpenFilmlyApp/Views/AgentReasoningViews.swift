import SwiftUI

#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// 可折叠的模型思考 / 推理过程卡片（借鉴 OpenMinis Thinking Block）：
/// - 推理流式进行时默认展示紧凑单行摘要，点击可展开实时推理全文；
/// - 正文开始输出或完成后自动柔和折叠，不刷屏干扰主回答阅读。
struct AgentReasoningCard: View {
    @Environment(\.filmlyTokens) private var t

    let reasoningText: String
    let isStreaming: Bool
    var identifier: String = "live"

    @State private var expanded = false

    private var trimmed: String {
        reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var headerTitle: String {
        isStreaming ? "深度思考中…" : "已思考"
    }

    private var compactPreview: String {
        let singleLine = trimmed
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if singleLine.count <= 44 { return singleLine }
        return String(singleLine.suffix(44))
    }

    var body: some View {
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        if isStreaming {
                            FilmlySpinner(size: 11, lineWidth: 1.6, color: t.accent)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(t.textMuted)
                        }
                        Text(headerTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(t.textPrimary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if !expanded {
                            Text(isStreaming ? compactPreview : "\(trimmed.count) 字")
                                .font(.system(size: 11.5))
                                .foregroundStyle(t.textMuted)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Spacer(minLength: 0)
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(t.textMuted)
                            .frame(width: 16, height: 16)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent_reasoning_toggle_\(identifier)")

                if expanded {
                    ScrollView {
                        Text(trimmed)
                            .font(.system(size: 12))
                            .foregroundStyle(t.textSecondary)
                            .lineSpacing(12 * 0.3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    .padding(EdgeInsets(top: 8, leading: 11, bottom: 9, trailing: 11))
                    .overlay(alignment: .top) {
                        Rectangle().fill(t.divider).frame(height: 0.5)
                    }
                    .transition(.opacity)
                }
            }
            .filmlyCardDecoration(radius: 12, withShadow: false)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent_reasoning_\(identifier)")
        }
    }
}

/// 运行中待发消息队列条（借鉴 OpenMinis PromptQueue）：
/// 用户可在 Agent 回复期间继续输入并排队，每条均支持一键移除。
struct AgentPromptQueueBar: View {
    @Environment(\.filmlyTokens) private var t

    let prompts: [String]
    let onRemove: (Int) -> Void

    var body: some View {
        if !prompts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "text.badge.plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(t.accent)
                    Text("待发送队列（\(prompts.count)）· 当前回复完成后自动继续")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(t.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                ForEach(Array(prompts.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 8) {
                        Text(item)
                            .font(.system(size: 12.5))
                            .foregroundStyle(t.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            onRemove(index)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(t.textMuted)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("移出队列")
                        .accessibilityLabel("移出队列")
                        .accessibilityIdentifier("agent_queue_remove_\(index)")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .filmlyInsetDecoration(radius: 9)
                }
            }
            .padding(10)
            .filmlyCardDecoration(radius: 14, withShadow: false)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("agent_prompt_queue")
        }
    }
}

/// 助手消息底部的轻量快捷操作栏（复制全文 + 末条重新生成）。
struct AgentAssistantActionBar: View {
    @Environment(\.filmlyTokens) private var t

    let content: String
    let canRegenerate: Bool
    let onRegenerate: () -> Void

    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Button {
                Self.copyToPasteboard(content)
                copied = true
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    copied = false
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                    Text(copied ? "已复制" : "复制")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(copied ? t.success : t.textMuted)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent_copy_reply")

            if canRegenerate {
                Button(action: onRegenerate) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("重新生成")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(t.textMuted)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent_regenerate_reply")
            }

            Spacer(minLength: 0)
        }
    }

    static func copyToPasteboard(_ text: String) {
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
}
