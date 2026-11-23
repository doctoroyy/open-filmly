import 'package:flutter/material.dart';

import '../../../data/intelligence/agent_models.dart';
import '../../../widgets/filmly_design.dart';

/// 结构化 Action Plan 审批卡片（双主题语义适配）。
class AgentPlanCard extends StatelessWidget {
  const AgentPlanCard({
    super.key,
    required this.run,
    required this.onApprove,
    required this.onExecute,
    required this.onCancel,
    required this.onUndo,
    required this.onOpenDetail,
  });

  final MediaAgentRun run;
  final VoidCallback onApprove;
  final VoidCallback onExecute;
  final VoidCallback onCancel;
  final VoidCallback onUndo;
  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final plan = run.plan;
    final preview = plan.preview.isNotEmpty ? plan.preview : run.preview;
    final hasMatches = preview.isNotEmpty;
    final statusStyle = _statusVisual(t, run.status);

    return Container(
      key: const Key('agent_plan_panel'),
      padding: const EdgeInsets.all(14),
      decoration: t.cardDecoration(radius: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: statusStyle.dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  plan.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: t.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${statusStyle.label} · ${preview.length} 项',
                style: TextStyle(
                  color: statusStyle.textColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          if (plan.description.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              plan.description,
              style: TextStyle(
                color: t.textSecondary,
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ],
          if (hasMatches) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              decoration: t.insetDecoration(radius: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < preview.take(4).length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 0.5,
                        indent: 10,
                        endIndent: 10,
                        color: t.divider,
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              preview[i].title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: t.textPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          if (preview[i].detail.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                preview[i].detail,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  color: t.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: Key('agent_open_plan_detail_${run.id}'),
                onPressed: onOpenDetail,
                style: TextButton.styleFrom(
                  foregroundColor: t.accent,
                  padding: const EdgeInsets.only(top: 6, bottom: 2),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  preview.length > 4
                      ? '查看全部 ${preview.length} 项'
                      : '查看计划详情',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          _PlanActionBar(
            run: run,
            hasMatches: hasMatches,
            onApprove: onApprove,
            onExecute: onExecute,
            onCancel: onCancel,
            onUndo: onUndo,
          ),
        ],
      ),
    );
  }
}

/// 计划详情抽屉/底部面板（桌面右侧内联或移动端 BottomSheet）。
class AgentPlanDetailPanel extends StatelessWidget {
  const AgentPlanDetailPanel({
    super.key,
    required this.run,
    required this.onClose,
    required this.onApprove,
    required this.onExecute,
    required this.onCancel,
    required this.onUndo,
    required this.onTapMedia,
    required this.onExcludeItem,
  });

  final MediaAgentRun run;
  final VoidCallback onClose;
  final VoidCallback onApprove;
  final VoidCallback onExecute;
  final VoidCallback onCancel;
  final VoidCallback onUndo;
  final ValueChanged<String> onTapMedia;
  final ValueChanged<String> onExcludeItem;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    final plan = run.plan;
    final preview = plan.preview.isNotEmpty ? plan.preview : run.preview;
    final hasMatches = preview.isNotEmpty;
    final statusStyle = _statusVisual(t, run.status);

    return DecoratedBox(
      key: const Key('agent_plan_detail_drawer'),
      decoration: BoxDecoration(color: t.surface1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '变更详情',
                    style: TextStyle(
                      color: t.textMuted,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('agent_close_plan_detail'),
                  tooltip: '关闭',
                  onPressed: onClose,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: t.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              plan.title,
              style: TextStyle(
                color: t.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              statusStyle.label,
              style: TextStyle(
                color: statusStyle.textColor,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (plan.description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                plan.description,
                style: TextStyle(
                  color: t.textSecondary,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          Divider(height: 1, thickness: 0.5, color: t.divider),
          Expanded(
            child: preview.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(
                        '该计划暂无受影响的影片条目。',
                        style: TextStyle(
                          color: t.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                    itemCount: preview.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 4),
                    itemBuilder: (context, index) {
                      final item = preview[index];
                      final canExclude =
                          run.status == MediaAgentRunStatus.planned &&
                          run.operation.supportsPreviewExclusion &&
                          item.mediaId != null &&
                          item.mediaId!.isNotEmpty;
                      return InkWell(
                        key: Key('agent_plan_preview_$index'),
                        onTap: item.mediaId == null
                            ? null
                            : () => onTapMedia(item.mediaId!),
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 9,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: t.textPrimary,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (item.detail.isNotEmpty) ...[
                                      const SizedBox(height: 3),
                                      Text(
                                        item.detail,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: t.textMuted,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              if (canExclude) ...[
                                const SizedBox(width: 6),
                                TextButton(
                                  key: Key(
                                    'agent_plan_exclude_${run.id}_${item.mediaId}',
                                  ),
                                  onPressed: () => onExcludeItem(item.mediaId!),
                                  style: TextButton.styleFrom(
                                    foregroundColor: t.danger,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  child: const Text(
                                    '排除',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Divider(height: 1, thickness: 0.5, color: t.divider),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
            child: _PlanActionBar(
              run: run,
              hasMatches: hasMatches,
              onApprove: onApprove,
              onExecute: onExecute,
              onCancel: onCancel,
              onUndo: onUndo,
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanActionBar extends StatelessWidget {
  const _PlanActionBar({
    required this.run,
    required this.hasMatches,
    required this.onApprove,
    required this.onExecute,
    required this.onCancel,
    required this.onUndo,
  });

  final MediaAgentRun run;
  final bool hasMatches;
  final VoidCallback onApprove;
  final VoidCallback onExecute;
  final VoidCallback onCancel;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final t = context.filmly;
    if (!hasMatches && run.status == MediaAgentRunStatus.planned) {
      return Text(
        '暂未匹配到本地条目，因此不会执行任何改动。',
        style: TextStyle(color: t.textMuted, fontSize: 12),
      );
    }

    return switch (run.status) {
      MediaAgentRunStatus.planned => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _PlanButton(
            key: const Key('agent_confirm_plan_button'),
            label: run.operation == MediaAgentOperation.namingDryRun
                ? '批准预检'
                : '批准执行',
            primary: true,
            onTap: onApprove,
          ),
          _PlanButton(
            key: const Key('agent_cancel_plan_button'),
            label: '取消',
            primary: false,
            onTap: onCancel,
          ),
        ],
      ),
      MediaAgentRunStatus.confirmed => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _PlanButton(
            key: const Key('agent_execute_plan_button'),
            label: run.operation == MediaAgentOperation.namingDryRun
                ? '验证 dry-run 日志'
                : '执行计划',
            primary: true,
            onTap: onExecute,
          ),
          _PlanButton(
            key: const Key('agent_cancel_plan_button'),
            label: '取消',
            primary: false,
            onTap: onCancel,
          ),
        ],
      ),
      MediaAgentRunStatus.running => Row(
        children: [
          const FilmlyLoadingIndicator(radius: 7),
          const SizedBox(width: 8),
          Text(
            '正在执行…',
            style: TextStyle(
              color: t.textSecondary,
              fontSize: 12,
            ),
          ),
        ],
      ),
      MediaAgentRunStatus.succeeded => _receipt(context, partial: false),
      MediaAgentRunStatus.partial => _receipt(context, partial: true),
      MediaAgentRunStatus.cancelled => Text(
        run.result['summary']?.toString() ?? '已取消，未做任何改动。',
        style: TextStyle(color: t.textMuted, fontSize: 12),
      ),
      MediaAgentRunStatus.undone => Text(
        '已撤销',
        style: TextStyle(color: t.textMuted, fontSize: 12),
      ),
      MediaAgentRunStatus.failed => Text(
        run.error?.isNotEmpty == true ? run.error! : '计划未能完成。',
        style: TextStyle(color: t.danger, fontSize: 12),
      ),
    };
  }

  Widget _receipt(BuildContext context, {required bool partial}) {
    final t = context.filmly;
    final summary = run.result['summary']?.toString().trim() ?? '';
    return Row(
      key: const Key('agent_plan_receipt'),
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                partial ? '部分完成（含异常）' : '已验证',
                style: TextStyle(
                  color: partial ? t.accent : t.success,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
              if (summary.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  summary,
                  style: TextStyle(
                    color: t.textMuted,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (run.operation.canUndo) ...[
          const SizedBox(width: 10),
          _PlanButton(
            key: const Key('agent_undo_plan_button'),
            label: '撤销',
            primary: false,
            onTap: onUndo,
          ),
        ],
      ],
    );
  }
}

class _PlanButton extends StatelessWidget {
  const _PlanButton({
    super.key,
    required this.label,
    required this.primary,
    required this.onTap,
  });

  final String label;
  final bool primary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return FilmlyButton(
      label: label,
      variant: primary
          ? FilmlyButtonVariant.primary
          : FilmlyButtonVariant.secondary,
      height: 34,
      radius: 10,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      onTap: onTap,
    );
  }
}

({Color dotColor, Color textColor, String label}) _statusVisual(
  FilmlyThemeTokens t,
  MediaAgentRunStatus status,
) {
  return switch (status) {
    MediaAgentRunStatus.planned => (
      dotColor: t.accent,
      textColor: t.accent,
      label: '待审批',
    ),
    MediaAgentRunStatus.confirmed => (
      dotColor: t.accent,
      textColor: t.accent,
      label: '已确认',
    ),
    MediaAgentRunStatus.running => (
      dotColor: t.accent,
      textColor: t.accent,
      label: '执行中',
    ),
    MediaAgentRunStatus.succeeded => (
      dotColor: t.success,
      textColor: t.success,
      label: '已完成',
    ),
    MediaAgentRunStatus.partial => (
      dotColor: t.accent,
      textColor: t.accent,
      label: '部分完成',
    ),
    MediaAgentRunStatus.failed => (
      dotColor: t.danger,
      textColor: t.danger,
      label: '执行失败',
    ),
    MediaAgentRunStatus.cancelled => (
      dotColor: t.textMuted,
      textColor: t.textMuted,
      label: '已取消',
    ),
    MediaAgentRunStatus.undone => (
      dotColor: t.textMuted,
      textColor: t.textMuted,
      label: '已撤销',
    ),
  };
}
