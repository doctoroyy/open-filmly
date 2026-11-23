import 'dart:convert';

import 'package:flutter/material.dart';

import '../../../data/intelligence/agent_models.dart';
import '../../../widgets/filmly_design.dart';

/// 单次工具调用在 UI 中的紧凑展示模型。
class AgentToolTraceViewModel {
  const AgentToolTraceViewModel({
    required this.callId,
    required this.toolName,
    required this.displayName,
    this.arguments = const {},
    this.summary = '',
    this.isRunning = false,
    this.isError = false,
    this.durationMs,
  });

  final String callId;
  final String toolName;
  final String displayName;
  final Map<String, dynamic> arguments;
  final String summary;
  final bool isRunning;
  final bool isError;
  final int? durationMs;

  /// 从核心运行时 [AgentToolTrace] 转换为 UI 视图模型。
  factory AgentToolTraceViewModel.fromTrace(AgentToolTrace trace) {
    final label = trace.displayName.trim().isNotEmpty
        ? trace.displayName.trim()
        : friendlyToolName(trace.toolName);
    return AgentToolTraceViewModel(
      callId: trace.callId,
      toolName: trace.toolName,
      displayName: label,
      arguments: trace.arguments,
      summary: trace.summary,
      isRunning: trace.isRunning,
      isError: !trace.isRunning && !trace.success,
      durationMs: trace.durationMs > 0 ? trace.durationMs : null,
    );
  }

  /// 兼容旧版仅存有 `toolsUsed` 名称列表的历史消息。
  static List<AgentToolTraceViewModel> fromLegacyNames(
    List<String> toolsUsed,
  ) {
    return [
      for (var i = 0; i < toolsUsed.length; i++)
        AgentToolTraceViewModel(
          callId: 'legacy-$i-${toolsUsed[i]}',
          toolName: toolsUsed[i],
          displayName: friendlyToolName(toolsUsed[i]),
        ),
    ];
  }

  /// 将工具内部名称映射为简洁中文显示名（用于历史消息仅有工具名时）。
  static String friendlyToolName(String raw) {
    return switch (raw.trim()) {
      'search_library' => '检索影视库',
      'get_library_overview' => '媒体库体检',
      'get_watch_memory' => '读取观看记忆',
      'recommend_media' => '生成观影推荐',
      'search_dialogue' => '检索字幕对白',
      'list_collections' => '读取智能合集',
      'propose_smart_collection' => '规划智能合集',
      'propose_fix_metadata' => '规划元数据修复',
      'propose_library_maintenance' => '规划媒体库整理',
      'library_audit' => '媒体库体检',
      'media_search' => '检索影视库',
      'find_duplicates' => '排查重复媒体',
      'list_unwatched' => '筛选未看影片',
      'naming_dry_run' => '命名规范预检',
      _ => raw.replaceAll('_', ' '),
    };
  }
}

/// 紧凑可折叠 Tool Call 步骤条（参考 opencode / pi agent）：
/// 默认折叠为单行轨迹（状态微点/加载圈 + 工具中文名/数量 + 摘要 + 耗时），
/// 点击平滑展开查看每步的参数与返回摘要，多工具调用自动归组折叠不刷屏。
class AgentToolTraceBar extends StatefulWidget {
  const AgentToolTraceBar({
    super.key,
    required this.traces,
    this.groupId = 'live',
    this.initiallyExpanded = false,
  });

  final List<AgentToolTraceViewModel> traces;
  final String groupId;
  final bool initiallyExpanded;

  @override
  State<AgentToolTraceBar> createState() => _AgentToolTraceBarState();
}

class _AgentToolTraceBarState extends State<AgentToolTraceBar> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.traces.isEmpty) return const SizedBox.shrink();

    final anyRunning = widget.traces.any((t) => t.isRunning);
    final anyError = widget.traces.any((t) => t.isError);
    final totalDurationMs = widget.traces.fold<int>(
      0,
      (sum, item) => sum + (item.durationMs ?? 0),
    );

    final headerLabel = _buildHeaderLabel(anyRunning);
    final headerSummary = _buildHeaderSummary(anyRunning);

    return Container(
      key: Key('agent_tool_trace_${widget.groupId}'),
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: FilmlyPalette.borderSubtle,
          width: FilmlyPalette.cardBorderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: Key('agent_tool_trace_toggle_${widget.groupId}'),
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(11),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              child: Row(
                children: [
                  _StatusDot(isRunning: anyRunning, isError: anyError),
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 0,
                    child: Text(
                      headerLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: FilmlyPalette.textPrimary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (headerSummary.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        headerSummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: FilmlyPalette.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  if (totalDurationMs > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      _formatToolDuration(totalDurationMs),
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 10.5,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: FilmlyPalette.textMuted,
                  ),
                ],
              ),
            ),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox.shrink(),
            secondChild: Container(
              key: Key('agent_tool_trace_details_${widget.groupId}'),
              decoration: const BoxDecoration(
                border: Border(
                  top: BorderSide(color: FilmlyPalette.divider),
                ),
              ),
              padding: const EdgeInsets.fromLTRB(11, 8, 11, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < widget.traces.length; i++) ...[
                    if (i > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 7),
                        child: Divider(height: 1, color: FilmlyPalette.divider),
                      ),
                    _TraceDetailItem(trace: widget.traces[i]),
                  ],
                ],
              ),
            ),
            crossFadeState: _expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: const Duration(milliseconds: 160),
          ),
        ],
      ),
    );
  }

  String _buildHeaderLabel(bool anyRunning) {
    if (anyRunning) {
      final active = widget.traces.lastWhere(
        (t) => t.isRunning,
        orElse: () => widget.traces.last,
      );
      return '正在${active.displayName}…';
    }
    if (widget.traces.length == 1) {
      return widget.traces.first.displayName;
    }
    return '已执行 ${widget.traces.length} 步工具调用';
  }

  String _buildHeaderSummary(bool anyRunning) {
    if (anyRunning) return '';
    if (widget.traces.length == 1) {
      return widget.traces.first.summary;
    }
    final names = widget.traces.map((t) => t.displayName).toSet().join(' · ');
    return names;
  }
}

String _formatToolDuration(int ms) {
  if (ms < 1000) return '${ms}ms';
  return '${(ms / 1000).toStringAsFixed(1)}s';
}

class _TraceDetailItem extends StatelessWidget {
  const _TraceDetailItem({required this.trace});

  final AgentToolTraceViewModel trace;

  @override
  Widget build(BuildContext context) {
    final hasArgs = trace.arguments.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _StatusDot(isRunning: trace.isRunning, isError: trace.isError),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                trace.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (trace.durationMs != null && trace.durationMs! > 0)
              Text(
                _formatToolDuration(trace.durationMs!),
                style: const TextStyle(
                  color: FilmlyPalette.textMuted,
                  fontSize: 10.5,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        if (hasArgs) ...[
          const SizedBox(height: 5),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: FilmlyPalette.background,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              _formatArguments(trace.arguments),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: FilmlyPalette.textSecondary,
                fontSize: 11,
                fontFamily: 'Menlo',
                height: 1.35,
              ),
            ),
          ),
        ],
        if (trace.summary.isNotEmpty) ...[
          const SizedBox(height: 5),
          Text(
            trace.summary,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: trace.isError
                  ? const Color(0xFF9A3D21)
                  : FilmlyPalette.textSecondary,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
        ],
      ],
    );
  }

  String _formatArguments(Map<String, dynamic> args) {
    try {
      return jsonEncode(args);
    } catch (_) {
      return args.toString();
    }
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.isRunning, required this.isError});

  final bool isRunning;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    if (isRunning) {
      return const SizedBox(
        width: 11,
        height: 11,
        child: CircularProgressIndicator(
          strokeWidth: 1.6,
          color: FilmlyPalette.accent,
        ),
      );
    }
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: isError ? const Color(0xFFFF3B30) : const Color(0xFF34C759),
        shape: BoxShape.circle,
      ),
    );
  }
}
