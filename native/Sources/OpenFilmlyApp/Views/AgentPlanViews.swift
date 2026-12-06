import OpenFilmlyCore
import SwiftUI

private struct AgentPlanStatusVisual {
    let dotColor: Color
    let textColor: Color
    let label: String

    init(_ t: FilmlyThemeTokens, _ status: AgentPlanRunStatus) {
        switch status {
        case .planned: (dotColor, textColor, label) = (t.accent, t.accent, "待审批")
        case .confirmed: (dotColor, textColor, label) = (t.accent, t.accent, "已确认")
        case .running: (dotColor, textColor, label) = (t.accent, t.accent, "执行中")
        case .succeeded: (dotColor, textColor, label) = (t.success, t.success, "已完成")
        case .partial: (dotColor, textColor, label) = (t.accent, t.accent, "部分完成")
        case .failed: (dotColor, textColor, label) = (t.danger, t.danger, "执行失败")
        case .cancelled: (dotColor, textColor, label) = (t.textMuted, t.textMuted, "已取消")
        case .undone: (dotColor, textColor, label) = (t.textMuted, t.textMuted, "已撤销")
        }
    }
}

private extension AgentPlanRun {
    /// 计划内的预览优先；为空时回退到运行记录保存的预览。
    var effectivePreview: [AgentPlanPreviewItem] {
        plan.preview.isEmpty ? preview : plan.preview
    }
}

/// 结构化 Action Plan 审批卡片（双主题语义适配）。移植自 Flutter `AgentPlanCard`。
struct AgentPlanCard: View {
    @Environment(\.filmlyTokens) private var t

    let run: AgentPlanRun
    var isBusy = false
    let onApprove: () -> Void
    let onExecute: () -> Void
    let onCancel: () -> Void
    let onUndo: () -> Void
    let onOpenDetail: () -> Void

    var body: some View {
        let plan = run.plan
        let preview = run.effectivePreview
        let status = AgentPlanStatusVisual(t, run.status)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(status.dotColor).frame(width: 7, height: 7)
                Text(plan.title)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(t.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(status.label) · \(preview.count) 项")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(status.textColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if !plan.description.isEmpty {
                Text(plan.description)
                    .font(.system(size: 12))
                    .foregroundStyle(t.textSecondary)
                    .lineSpacing(12 * 0.25)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            if !preview.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(preview.prefix(4).enumerated()), id: \.offset) { index, item in
                        if index > 0 {
                            Rectangle().fill(t.divider).frame(height: 0.5).padding(.horizontal, 10)
                        }
                        HStack(spacing: 8) {
                            Text(item.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(t.textPrimary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !item.detail.isEmpty {
                                Text(item.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(t.textMuted)
                                    .lineLimit(1)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                    }
                }
                .frame(maxWidth: .infinity)
                .filmlyInsetDecoration(radius: 10)
                .padding(.top, 10)

                Button(action: onOpenDetail) {
                    Text(preview.count > 4 ? "查看全部 \(preview.count) 项" : "查看计划详情")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.top, 6)
                        .padding(.bottom, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent_open_plan_detail_\(run.id)")
            }

            AgentPlanActionBar(
                run: run,
                hasMatches: !preview.isEmpty,
                isBusy: isBusy,
                onApprove: onApprove,
                onExecute: onExecute,
                onCancel: onCancel,
                onUndo: onUndo
            )
            .padding(.top, 10)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .filmlyCardDecoration(radius: 14)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_plan_panel")
    }
}

/// 计划详情抽屉/底部面板（桌面右侧内联或移动端底部弹层）。移植自 Flutter `AgentPlanDetailPanel`。
struct AgentPlanDetailPanel: View {
    @Environment(\.filmlyTokens) private var t

    let run: AgentPlanRun
    var isBusy = false
    let onClose: () -> Void
    let onApprove: () -> Void
    let onExecute: () -> Void
    let onCancel: () -> Void
    let onUndo: () -> Void
    let onTapMedia: (String) -> Void
    let onExcludeItem: (String) -> Void

    var body: some View {
        let plan = run.plan
        let preview = run.effectivePreview
        let status = AgentPlanStatusVisual(t, run.status)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("变更详情")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(t.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(t.textSecondary)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("关闭")
                .accessibilityIdentifier("agent_close_plan_detail")
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 8, trailing: 8))

            Text(plan.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(t.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))

            Text(status.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(status.textColor)
                .lineLimit(1)
                .padding(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))

            if !plan.description.isEmpty {
                Text(plan.description)
                    .font(.system(size: 12))
                    .foregroundStyle(t.textSecondary)
                    .lineSpacing(12 * 0.25)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
            }

            Rectangle().fill(t.divider).frame(height: 0.5)

            if preview.isEmpty {
                Text("该计划暂无受影响的影片条目。")
                    .font(.system(size: 12))
                    .foregroundStyle(t.textMuted)
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(preview.enumerated()), id: \.offset) { index, item in
                            previewRow(item, index: index)
                        }
                    }
                    .padding(EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12))
                }
                .frame(maxHeight: .infinity)
            }

            Rectangle().fill(t.divider).frame(height: 0.5)

            AgentPlanActionBar(
                run: run,
                hasMatches: !preview.isEmpty,
                isBusy: isBusy,
                onApprove: onApprove,
                onExecute: onExecute,
                onCancel: onCancel,
                onUndo: onUndo
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 12, leading: 14, bottom: 16, trailing: 14))
        }
        .background(t.surface1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_plan_detail_drawer")
    }

    private func previewRow(_ item: AgentPlanPreviewItem, index: Int) -> some View {
        let mediaId = item.mediaId ?? ""
        let canExclude = run.status == .planned && run.operation.supportsPreviewExclusion && !mediaId.isEmpty

        return HStack(alignment: .top, spacing: 6) {
            Button {
                if !mediaId.isEmpty { onTapMedia(mediaId) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(t.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !item.detail.isEmpty {
                        Text(item.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(t.textMuted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(mediaId.isEmpty)
            .accessibilityIdentifier("agent_plan_preview_\(index)")

            if canExclude {
                Button {
                    onExcludeItem(mediaId)
                } label: {
                    Text("排除")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(t.danger)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent_plan_exclude_\(run.id)_\(mediaId)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
    }
}

private struct AgentPlanActionBar: View {
    @Environment(\.filmlyTokens) private var t

    let run: AgentPlanRun
    let hasMatches: Bool
    let isBusy: Bool
    let onApprove: () -> Void
    let onExecute: () -> Void
    let onCancel: () -> Void
    let onUndo: () -> Void

    var body: some View {
        if !hasMatches && run.status == .planned {
            note("暂未匹配到本地条目，因此不会执行任何改动。", color: t.textMuted)
        } else {
            switch run.status {
            case .planned:
                HStack(spacing: 8) {
                    planButton(
                        run.operation == .namingDryRun ? "批准预检" : "批准执行",
                        primary: true,
                        identifier: "agent_approve_plan_button",
                        action: onApprove
                    )
                    planButton("取消", primary: false, identifier: "agent_cancel_plan_button", action: onCancel)
                }
            case .confirmed:
                HStack(spacing: 8) {
                    planButton(
                        run.operation == .namingDryRun ? "验证 dry-run 日志" : "执行计划",
                        primary: true,
                        identifier: "agent_execute_plan_button",
                        action: onExecute
                    )
                    planButton("取消", primary: false, identifier: "agent_cancel_plan_button", action: onCancel)
                }
            case .running:
                HStack(spacing: 8) {
                    FilmlyLoadingIndicator(radius: 7)
                    Text("正在执行…")
                        .font(.system(size: 12))
                        .foregroundStyle(t.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            case .succeeded:
                receipt(partial: false)
            case .partial:
                receipt(partial: true)
            case .cancelled:
                note(run.resultSummary ?? "已取消，未做任何改动。", color: t.textMuted)
            case .undone:
                note("已撤销", color: t.textMuted)
            case .failed:
                note((run.error?.isEmpty == false) ? run.error! : "计划未能完成。", color: t.danger)
            }
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func planButton(
        _ label: String,
        primary: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        FilmlyButton(
            label,
            variant: primary ? .primary : .secondary,
            isEnabled: !isBusy,
            height: 34,
            radius: 10,
            horizontalPadding: 14,
            action: action
        )
        .accessibilityIdentifier(identifier)
    }

    private func receipt(partial: Bool) -> some View {
        let summary = run.resultSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(partial ? "部分完成（含异常）" : "已验证")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(partial ? t.accent : t.success)
                    .lineLimit(1)
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(t.textMuted)
                        .lineSpacing(11.5 * 0.15)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if run.operation.canUndo {
                planButton("撤销", primary: false, identifier: "agent_rollback_button", action: onUndo)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agent_plan_receipt")
    }
}
