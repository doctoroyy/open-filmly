import 'dart:async';

import '../../data/intelligence/agent_models.dart';

export '../../data/intelligence/agent_models.dart'
    show AgentResultItem, AgentToolTrace, MediaAgentPlan;
export 'agent_slash_command.dart';

/// 用于在 Agent Turn 执行中途取消生成的令牌。
class AgentCancellationToken {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  Future<void> get onCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }
}

/// Filmly Agent v2 统一流式事件协议。
/// 无论底层是 Gemini ReAct 多轮循环还是本地离线执行器，均严格产出同一套事件流。
sealed class AgentEvent {
  const AgentEvent();
}

/// 思考/规划阶段状态提示（轻量文案，不暴露内部隐藏提示词）。
final class AgentThinkingEvent extends AgentEvent {
  const AgentThinkingEvent({this.text});

  final String? text;
}

/// 工具开始调用事件。
final class AgentToolCallStartEvent extends AgentEvent {
  const AgentToolCallStartEvent({
    required this.callId,
    required this.toolName,
    required this.displayName,
    required this.arguments,
  });

  final String callId;
  final String toolName;
  final String displayName;
  final Map<String, dynamic> arguments;
}

/// 工具调用完成事件。
final class AgentToolCallResultEvent extends AgentEvent {
  const AgentToolCallResultEvent({
    required this.callId,
    required this.toolName,
    required this.displayName,
    required this.success,
    required this.summary,
    required this.durationMs,
    this.output,
    this.resultItems = const [],
  });

  final String callId;
  final String toolName;
  final String displayName;
  final bool success;
  final String summary;
  final int durationMs;
  final Map<String, dynamic>? output;
  final List<AgentResultItem> resultItems;
}

/// 写操作工具生成的审批提案事件（禁止静默写盘，必须经用户确认）。
final class AgentPlanProposalEvent extends AgentEvent {
  const AgentPlanProposalEvent({required this.plan});

  final MediaAgentPlan plan;
}

/// 最终回答文本增量事件。
final class AgentTextDeltaEvent extends AgentEvent {
  const AgentTextDeltaEvent({required this.delta});

  final String delta;
}

/// 单轮 Agent Turn 正常完成事件。
final class AgentTurnCompleteEvent extends AgentEvent {
  const AgentTurnCompleteEvent({
    required this.finalText,
    required this.toolTraces,
    required this.resultItems,
    this.plan,
  });

  final String finalText;
  final List<AgentToolTrace> toolTraces;
  final List<AgentResultItem> resultItems;
  final MediaAgentPlan? plan;
}

/// Agent 运行错误细分类型，用于前端错误卡片展示针对性的修复操作。
enum AgentErrorKind {
  auth,
  rateLimit,
  network,
  timeout,
  badRequest,
  server,
  notConfigured,
  notEntitled,
  unknown,
}

/// 错误或能力受限事件。
final class AgentErrorEvent extends AgentEvent {
  const AgentErrorEvent({
    required this.message,
    this.isMissingKey = false,
    this.kind = AgentErrorKind.unknown,
  });

  final String message;
  final bool isMissingKey;
  final AgentErrorKind kind;

  /// 兼容仅设置了 [isMissingKey] 的旧调用方，返回有效的错误分类。
  AgentErrorKind get effectiveKind =>
      (kind == AgentErrorKind.unknown && isMissingKey)
      ? AgentErrorKind.notConfigured
      : kind;
}
