import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/intelligence/agent_conversation_repository.dart';
import '../../data/intelligence/agent_models.dart';
import '../../data/intelligence/agent_run_repository.dart';
import '../llm/llm_client.dart';
import '../llm/llm_types.dart';
import 'agent_event.dart';
import 'agent_loop.dart';
import 'media_agent_service.dart';

/// Filmly Agent 工作台统一状态快照，供 iOS 与 macOS UI 直接消费。
class AgentSessionState {
  const AgentSessionState({
    this.conversationId,
    this.conversations = const [],
    this.messages = const [],
    this.isRunning = false,
    this.liveToolTraces = const [],
    this.liveText = '',
    this.livePlan,
    this.liveResultItems = const [],
    this.hasApiKey = false,
    this.modeLabel = '本地模式',
    this.activeProviderId = '',
    this.activeModel = '',
    this.errorMessage,
    this.errorKind,
    this.isErrorMissingKey = false,
    this.liveThinkingText,
    this.planRuns = const {},
    this.busyPlanIds = const {},
  });

  final String? conversationId;
  final List<AgentConversation> conversations;
  final List<AgentConversationMessage> messages;
  final bool isRunning;
  final List<AgentToolTrace> liveToolTraces;
  final String liveText;
  final MediaAgentPlan? livePlan;
  final List<AgentResultItem> liveResultItems;
  final bool hasApiKey;
  final String modeLabel;
  final String activeProviderId;
  final String activeModel;
  final String? errorMessage;
  final AgentErrorKind? errorKind;
  final bool isErrorMissingKey;
  final String? liveThinkingText;

  /// 当前会话关联的审批计划最新执行态（按 `planId` 索引）。
  final Map<String, MediaAgentRun> planRuns;

  /// 正在审批/取消中的计划 ID 集合，用于按钮防连点。
  final Set<String> busyPlanIds;

  AgentConversation? get activeConversation {
    final id = conversationId;
    if (id == null) return null;
    for (final item in conversations) {
      if (item.id == id) return item;
    }
    return null;
  }

  AgentSessionState copyWith({
    Object? conversationId = _unset,
    List<AgentConversation>? conversations,
    List<AgentConversationMessage>? messages,
    bool? isRunning,
    List<AgentToolTrace>? liveToolTraces,
    String? liveText,
    Object? livePlan = _unset,
    List<AgentResultItem>? liveResultItems,
    bool? hasApiKey,
    String? modeLabel,
    String? activeProviderId,
    String? activeModel,
    Object? errorMessage = _unset,
    Object? errorKind = _unset,
    bool? isErrorMissingKey,
    Object? liveThinkingText = _unset,
    Map<String, MediaAgentRun>? planRuns,
    Set<String>? busyPlanIds,
  }) {
    return AgentSessionState(
      conversationId: identical(conversationId, _unset)
          ? this.conversationId
          : conversationId as String?,
      conversations: conversations ?? this.conversations,
      messages: messages ?? this.messages,
      isRunning: isRunning ?? this.isRunning,
      liveToolTraces: liveToolTraces ?? this.liveToolTraces,
      liveText: liveText ?? this.liveText,
      livePlan: identical(livePlan, _unset)
          ? this.livePlan
          : livePlan as MediaAgentPlan?,
      liveResultItems: liveResultItems ?? this.liveResultItems,
      hasApiKey: hasApiKey ?? this.hasApiKey,
      modeLabel: modeLabel ?? this.modeLabel,
      activeProviderId: activeProviderId ?? this.activeProviderId,
      activeModel: activeModel ?? this.activeModel,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
      errorKind: identical(errorKind, _unset)
          ? this.errorKind
          : errorKind as AgentErrorKind?,
      isErrorMissingKey: isErrorMissingKey ?? this.isErrorMissingKey,
      liveThinkingText: identical(liveThinkingText, _unset)
          ? this.liveThinkingText
          : liveThinkingText as String?,
      planRuns: planRuns ?? this.planRuns,
      busyPlanIds: busyPlanIds ?? this.busyPlanIds,
    );
  }

  static const Object _unset = Object();
}

/// 依赖注入集合，便于 Riverpod Provider 与纯单测共用同一个控制器实现。
class AgentSessionDependencies {
  const AgentSessionDependencies({
    required this.conversations,
    required this.runs,
    required this.resolveLoop,
    required this.resolveAgentService,
    required this.hasApiKey,
    required this.modeLabel,
    this.activeProviderId = '',
    this.activeModel = '',
  });

  final AgentConversationRepository conversations;
  final AgentRunRepository runs;
  final Future<AgentLoop> Function() resolveLoop;
  final Future<MediaAgentService> Function() resolveAgentService;
  final bool hasApiKey;
  final String modeLabel;
  final String activeProviderId;
  final String activeModel;
}

/// Filmly Agent 会话与流式运行控制器。
class AgentSessionNotifier extends Notifier<AgentSessionState> {
  AgentSessionNotifier(this._depsProvider);

  final Provider<AgentSessionDependencies> _depsProvider;

  AgentCancellationToken? _cancelToken;
  StreamSubscription<AgentEvent>? _subscription;
  Completer<void>? _activeTurnCompleter;
  String? _lastInitialPrompt;
  String? _lastUserPrompt;
  bool _initialized = false;

  AgentSessionDependencies get _deps => ref.read(_depsProvider);

  void _completeActiveTurn() {
    final completer = _activeTurnCompleter;
    _activeTurnCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  @override
  AgentSessionState build() {
    final deps = ref.watch(_depsProvider);
    ref.onDispose(() {
      _cancelToken?.cancel();
      unawaited(_subscription?.cancel());
      _completeActiveTurn();
    });

    if (!_initialized) {
      _initialized = true;
      unawaited(_loadConversations());
    }

    final current = stateOrNull;
    if (current != null) {
      return current.copyWith(
        hasApiKey: deps.hasApiKey,
        modeLabel: deps.modeLabel,
        activeProviderId: deps.activeProviderId,
        activeModel: deps.activeModel,
      );
    }
    return AgentSessionState(
      hasApiKey: deps.hasApiKey,
      modeLabel: deps.modeLabel,
      activeProviderId: deps.activeProviderId,
      activeModel: deps.activeModel,
    );
  }

  Future<void> _loadConversations() async {
    try {
      final list = await _deps.conversations.list();
      if (!ref.mounted) return;
      state = state.copyWith(conversations: list);
    } catch (_) {
      // 忽略首次读取失败，不影响空态渲染
    }
  }

  /// 处理来自路由查询参数（如 `/agent?prompt=%2Fmemory`）的初始提示词。
  Future<void> loadInitialPrompt(String prompt) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty || trimmed == _lastInitialPrompt) return;
    _lastInitialPrompt = trimmed;
    await newSession();
    await sendMessage(trimmed);
  }

  /// 开启一段新对话（不删除历史会话）。
  Future<void> newSession() async {
    stopGeneration();
    final list = await _deps.conversations.list();
    if (!ref.mounted) return;
    state = state.copyWith(
      conversationId: null,
      conversations: list,
      messages: const [],
      isRunning: false,
      liveToolTraces: const [],
      liveText: '',
      livePlan: null,
      liveResultItems: const [],
      liveThinkingText: null,
      errorMessage: null,
      errorKind: null,
      isErrorMissingKey: false,
      planRuns: const {},
    );
  }

  /// 切换到指定历史会话并加载消息与关联的审批计划状态。
  Future<void> selectSession(String id) async {
    stopGeneration();
    final messages = await _deps.conversations.listMessages(id);
    final runsMap = <String, MediaAgentRun>{};
    for (final message in messages) {
      final planId = message.planId;
      if (planId != null && planId.isNotEmpty) {
        final run = await _deps.runs.getById(planId);
        if (run != null) {
          runsMap[planId] = run;
        }
      }
    }
    final list = await _deps.conversations.list();
    if (!ref.mounted) return;
    state = state.copyWith(
      conversationId: id,
      conversations: list,
      messages: messages,
      isRunning: false,
      liveToolTraces: const [],
      liveText: '',
      livePlan: null,
      liveResultItems: const [],
      liveThinkingText: null,
      errorMessage: null,
      errorKind: null,
      isErrorMissingKey: false,
      planRuns: runsMap,
    );
  }

  /// 重命名指定会话。
  Future<void> renameSession(String id, String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return;
    await _deps.conversations.rename(id, trimmed);
    final list = await _deps.conversations.list();
    if (!ref.mounted) return;
    state = state.copyWith(conversations: list);
  }

  /// 删除指定会话；若删除的是当前会话则回到空态。
  Future<void> deleteSession(String id) async {
    if (state.conversationId == id) {
      stopGeneration();
    }
    await _deps.conversations.deleteById(id);
    final list = await _deps.conversations.list();
    if (!ref.mounted) return;
    if (state.conversationId == id) {
      state = state.copyWith(
        conversationId: null,
        conversations: list,
        messages: const [],
        planRuns: const {},
        errorMessage: null,
        errorKind: null,
        isErrorMissingKey: false,
      );
    } else {
      state = state.copyWith(conversations: list);
    }
  }

  /// 一键重试最近一条用户消息（供错误卡片快速恢复）。
  Future<void> retryLastMessage() async {
    if (state.isRunning) return;
    String? targetPrompt;
    for (final msg in state.messages.reversed) {
      if (msg.role == AgentConversationRole.user &&
          msg.content.trim().isNotEmpty) {
        targetPrompt = msg.content.trim();
        break;
      }
    }
    targetPrompt ??= _lastUserPrompt;
    if (targetPrompt == null || targetPrompt.isEmpty) return;
    await sendMessage(targetPrompt);
  }

  /// 发送一条自然语言或 `/` 斜杠命令消息并流式消费 `AgentEvent`。
  Future<void> sendMessage(String text) async {
    final prompt = text.trim();
    if (prompt.isEmpty || state.isRunning) return;

    // `/clear` 直接开启新会话
    final slash = AgentSlashCommands.parse(prompt);
    if (slash?.type == AgentSlashCommandType.clear) {
      await newSession();
      return;
    }

    _lastUserPrompt = prompt;

    var conversationId = state.conversationId;
    if (conversationId == null) {
      final now = DateTime.now();
      final created = await _deps.conversations.create(
        id: _newId('conversation', now),
        title: _titleFrom(prompt),
        createdAt: now,
      );
      conversationId = created.id;
    }

    final userMsg = await _deps.conversations.appendMessage(
      conversationId: conversationId,
      id: _newId('message', DateTime.now()),
      role: AgentConversationRole.user,
      content: prompt,
    );

    final historyMessages = await _deps.conversations.listMessages(
      conversationId,
    );
    final boundedHistory = _boundedContext(
      historyMessages.where((m) => m.id != userMsg.id),
    );
    final conversations = await _deps.conversations.list();
    if (!ref.mounted) return;

    final token = AgentCancellationToken();
    _cancelToken = token;

    state = state.copyWith(
      conversationId: conversationId,
      conversations: conversations,
      messages: historyMessages,
      isRunning: true,
      liveToolTraces: const [],
      liveText: '',
      livePlan: null,
      liveResultItems: const [],
      liveThinkingText: '正在准备…',
      errorMessage: null,
      errorKind: null,
      isErrorMissingKey: false,
    );

    final activeConversationId = conversationId;
    late final AgentLoop loop;
    try {
      loop = await _deps.resolveLoop();
    } catch (error) {
      if (!ref.mounted || token.isCancelled) return;
      final kind = error is LlmException
          ? _mapLlmErrorKind(error.kind)
          : AgentErrorKind.unknown;
      final message = error is LlmException
          ? error.message
          : '初始化 Agent 失败：${LlmHttpSupport.sanitizeErrorText('$error')}';
      await _finishWithError(
        activeConversationId,
        message,
        isMissingKey: kind == AgentErrorKind.notConfigured,
        errorKind: kind,
      );
      return;
    }
    if (!ref.mounted || token.isCancelled) return;

    final completer = Completer<void>();
    _activeTurnCompleter = completer;
    var eventChain = Future<void>.value();

    _subscription = loop
        .runTurn(
          prompt: prompt,
          history: boundedHistory,
          cancelToken: token,
        )
        .listen(
          (event) {
            if (!ref.mounted || token.isCancelled) return;
            eventChain = eventChain.then((_) async {
              if (!ref.mounted || token.isCancelled) return;
              await _handleEvent(activeConversationId, event);
            });
          },
          onError: (Object error, StackTrace _) {
            eventChain = eventChain.then((_) async {
              if (!ref.mounted || token.isCancelled) return;
              final kind = error is LlmException
                  ? _mapLlmErrorKind(error.kind)
                  : AgentErrorKind.unknown;
              final message = error is LlmException
                  ? error.message
                  : 'Agent 执行异常：${LlmHttpSupport.sanitizeErrorText('$error')}';
              await _finishWithError(
                activeConversationId,
                message,
                isMissingKey: kind == AgentErrorKind.notConfigured,
                errorKind: kind,
              );
            });
            eventChain.whenComplete(() {
              if (identical(_activeTurnCompleter, completer)) {
                _completeActiveTurn();
              } else if (!completer.isCompleted) {
                completer.complete();
              }
            });
          },
          onDone: () {
            eventChain.whenComplete(() {
              if (identical(_activeTurnCompleter, completer)) {
                _completeActiveTurn();
              } else if (!completer.isCompleted) {
                completer.complete();
              }
            });
          },
          cancelOnError: true,
        );

    await completer.future;
    if (identical(_activeTurnCompleter, completer)) {
      _activeTurnCompleter = null;
    }
    if (ref.mounted && state.isRunning && !token.isCancelled) {
      state = state.copyWith(isRunning: false, liveThinkingText: null);
    }
  }

  /// 中途停止当前正在生成的 Turn。
  void stopGeneration() {
    final token = _cancelToken;
    if (token == null || token.isCancelled) {
      if (state.isRunning) {
        state = state.copyWith(isRunning: false, liveThinkingText: null);
      }
      _completeActiveTurn();
      return;
    }
    token.cancel();
    _cancelToken = null;
    unawaited(_subscription?.cancel());
    _subscription = null;

    final convId = state.conversationId;
    final partialText = state.liveText.trim();
    final traces = state.liveToolTraces
        .map(
          (t) => t.isRunning
              ? t.copyWith(isRunning: false, success: false, summary: '已中止')
              : t,
        )
        .toList(growable: false);
    final items = state.liveResultItems;
    final planId = state.livePlan?.id;

    state = state.copyWith(
      isRunning: false,
      liveToolTraces: const [],
      liveText: '',
      livePlan: null,
      liveResultItems: const [],
      liveThinkingText: null,
    );

    if (convId != null && (partialText.isNotEmpty || traces.isNotEmpty)) {
      unawaited(
        _persistCancelledPartial(
          conversationId: convId,
          content: partialText.isEmpty ? '已停止生成。' : partialText,
          toolTraces: traces,
          resultItems: items,
          planId: planId,
        ).whenComplete(_completeActiveTurn),
      );
    } else {
      _completeActiveTurn();
    }
  }

  /// 批准并执行一个写操作审批计划，实时刷新计划状态。
  Future<void> approvePlan(MediaAgentPlan plan) async {
    if (state.busyPlanIds.contains(plan.id)) return;
    state = state.copyWith(busyPlanIds: {...state.busyPlanIds, plan.id});

    try {
      final service = await _deps.resolveAgentService();
      var run = await _deps.runs.getById(plan.id);
      if (run == null) {
        state = state.copyWith(errorMessage: '找不到对应的审批计划');
        return;
      }
      if (run.status == MediaAgentRunStatus.planned) {
        run = await service.confirm(plan.id);
      }
      if (run.status == MediaAgentRunStatus.confirmed) {
        run = await service.execute(plan.id);
      }
      if (!ref.mounted) return;
      state = state.copyWith(
        planRuns: {...state.planRuns, plan.id: run},
        errorMessage: null,
      );
    } catch (error) {
      if (!ref.mounted) return;
      final refreshed = await _deps.runs.getById(plan.id);
      if (!ref.mounted) return;
      state = state.copyWith(
        planRuns: refreshed == null
            ? state.planRuns
            : {...state.planRuns, plan.id: refreshed},
        errorMessage: '执行计划失败：$error',
      );
    } finally {
      if (ref.mounted) {
        final nextBusy = {...state.busyPlanIds}..remove(plan.id);
        state = state.copyWith(busyPlanIds: nextBusy);
      }
    }
  }

  /// 取消一个待审批的写操作计划，实时刷新计划状态。
  Future<void> cancelPlan(MediaAgentPlan plan) async {
    if (state.busyPlanIds.contains(plan.id)) return;
    state = state.copyWith(busyPlanIds: {...state.busyPlanIds, plan.id});

    try {
      final service = await _deps.resolveAgentService();
      final run = await service.cancel(plan.id);
      if (!ref.mounted) return;
      state = state.copyWith(
        planRuns: {...state.planRuns, plan.id: run},
        errorMessage: null,
      );
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(errorMessage: '取消计划失败：$error');
    } finally {
      if (ref.mounted) {
        final nextBusy = {...state.busyPlanIds}..remove(plan.id);
        state = state.copyWith(busyPlanIds: nextBusy);
      }
    }
  }

  Future<void> _handleEvent(String conversationId, AgentEvent event) async {
    switch (event) {
      case AgentThinkingEvent(:final text):
        state = state.copyWith(liveThinkingText: text ?? '思考中…');

      case AgentToolCallStartEvent(
        :final callId,
        :final toolName,
        :final displayName,
        :final arguments,
      ):
        final runningTrace = AgentToolTrace(
          callId: callId,
          toolName: toolName,
          displayName: displayName,
          arguments: arguments,
          isRunning: true,
        );
        state = state.copyWith(
          liveToolTraces: [...state.liveToolTraces, runningTrace],
          liveThinkingText: '正在执行 $displayName…',
        );

      case AgentToolCallResultEvent(
        :final callId,
        :final toolName,
        :final displayName,
        :final success,
        :final summary,
        :final durationMs,
        :final output,
        :final resultItems,
      ):
        final updatedTraces = <AgentToolTrace>[];
        var replaced = false;
        for (final trace in state.liveToolTraces) {
          if (trace.callId == callId) {
            replaced = true;
            updatedTraces.add(
              trace.copyWith(
                isRunning: false,
                success: success,
                summary: summary,
                durationMs: durationMs,
                output: output,
              ),
            );
          } else {
            updatedTraces.add(trace);
          }
        }
        if (!replaced) {
          updatedTraces.add(
            AgentToolTrace(
              callId: callId,
              toolName: toolName,
              displayName: displayName,
              isRunning: false,
              success: success,
              summary: summary,
              durationMs: durationMs,
              output: output,
            ),
          );
        }
        state = state.copyWith(
          liveToolTraces: updatedTraces,
          liveResultItems: _mergeResultItems(state.liveResultItems, resultItems),
        );

      case AgentPlanProposalEvent(:final plan):
        await _deps.runs.assignConversation(plan.id, conversationId);
        final run = await _deps.runs.getById(plan.id);
        if (!ref.mounted) return;
        state = state.copyWith(
          livePlan: plan,
          planRuns: run == null
              ? state.planRuns
              : {...state.planRuns, plan.id: run},
        );

      case AgentTextDeltaEvent(:final delta):
        state = state.copyWith(
          liveText: '${state.liveText}$delta',
          liveThinkingText: null,
        );

      case AgentTurnCompleteEvent(
        :final finalText,
        :final toolTraces,
        :final resultItems,
        :final plan,
      ):
        final planId = plan?.id;
        if (planId != null && planId.isNotEmpty) {
          await _deps.runs.assignConversation(planId, conversationId);
        }
        await _deps.conversations.appendMessage(
          conversationId: conversationId,
          id: _newId('message', DateTime.now()),
          role: AgentConversationRole.model,
          content: finalText,
          toolsUsed: toolTraces.map((t) => t.toolName).toList(growable: false),
          toolTraces: toolTraces,
          resultItems: resultItems,
          planId: planId,
        );
        final messages = await _deps.conversations.listMessages(conversationId);
        final conversations = await _deps.conversations.list();
        MediaAgentRun? latestRun;
        if (planId != null && planId.isNotEmpty) {
          latestRun = await _deps.runs.getById(planId);
        }
        if (!ref.mounted) return;
        state = state.copyWith(
          conversations: conversations,
          messages: messages,
          isRunning: false,
          liveToolTraces: const [],
          liveText: '',
          livePlan: null,
          liveResultItems: const [],
          liveThinkingText: null,
          errorMessage: null,
          errorKind: null,
          isErrorMissingKey: false,
          planRuns: latestRun == null
              ? state.planRuns
              : {...state.planRuns, planId!: latestRun},
        );

      case AgentErrorEvent(:final message, :final isMissingKey):
        final effectiveKind = event.effectiveKind;
        await _finishWithError(
          conversationId,
          message,
          isMissingKey:
              isMissingKey || effectiveKind == AgentErrorKind.notConfigured,
          errorKind: effectiveKind,
        );
    }
  }

  Future<void> _finishWithError(
    String conversationId,
    String message, {
    required bool isMissingKey,
    AgentErrorKind errorKind = AgentErrorKind.unknown,
  }) async {
    await _deps.conversations.appendMessage(
      conversationId: conversationId,
      id: _newId('message', DateTime.now()),
      role: AgentConversationRole.system,
      content: message,
      toolTraces: state.liveToolTraces
          .map((t) => t.isRunning ? t.copyWith(isRunning: false) : t)
          .toList(growable: false),
      status: AgentConversationMessageStatus.failed,
    );
    final messages = await _deps.conversations.listMessages(conversationId);
    final conversations = await _deps.conversations.list();
    if (!ref.mounted) return;
    state = state.copyWith(
      conversations: conversations,
      messages: messages,
      isRunning: false,
      liveToolTraces: const [],
      liveText: '',
      livePlan: null,
      liveResultItems: const [],
      liveThinkingText: null,
      errorMessage: message,
      errorKind: errorKind,
      isErrorMissingKey: isMissingKey,
    );
  }

  AgentErrorKind _mapLlmErrorKind(LlmErrorKind kind) {
    return switch (kind) {
      LlmErrorKind.auth => AgentErrorKind.auth,
      LlmErrorKind.rateLimit => AgentErrorKind.rateLimit,
      LlmErrorKind.network => AgentErrorKind.network,
      LlmErrorKind.timeout => AgentErrorKind.timeout,
      LlmErrorKind.badRequest => AgentErrorKind.badRequest,
      LlmErrorKind.server => AgentErrorKind.server,
      LlmErrorKind.notConfigured => AgentErrorKind.notConfigured,
      LlmErrorKind.notEntitled => AgentErrorKind.notEntitled,
      LlmErrorKind.unknown => AgentErrorKind.unknown,
    };
  }

  Future<void> _persistCancelledPartial({
    required String conversationId,
    required String content,
    required List<AgentToolTrace> toolTraces,
    required List<AgentResultItem> resultItems,
    String? planId,
  }) async {
    try {
      await _deps.conversations.appendMessage(
        conversationId: conversationId,
        id: _newId('message', DateTime.now()),
        role: AgentConversationRole.model,
        content: content,
        toolsUsed: toolTraces.map((t) => t.toolName).toList(growable: false),
        toolTraces: toolTraces,
        resultItems: resultItems,
        planId: planId,
        status: AgentConversationMessageStatus.cancelled,
      );
      final messages = await _deps.conversations.listMessages(conversationId);
      final conversations = await _deps.conversations.list();
      if (!ref.mounted) return;
      if (state.conversationId == conversationId) {
        state = state.copyWith(conversations: conversations, messages: messages);
      } else {
        state = state.copyWith(conversations: conversations);
      }
    } catch (_) {
      // 若底层数据库已随页面或容器销毁而关闭，则静默忽略部分落盘失败
    }
  }

  List<AgentModelContextMessage> _boundedContext(
    Iterable<AgentConversationMessage> messages,
  ) {
    final visible = messages
        .where(
          (m) =>
              m.status == AgentConversationMessageStatus.complete &&
              (m.role == AgentConversationRole.user ||
                  m.role == AgentConversationRole.model) &&
              m.content.trim().isNotEmpty,
        )
        .toList(growable: false);
    final start = visible.length > 12 ? visible.length - 12 : 0;
    return visible
        .skip(start)
        .map((m) => AgentModelContextMessage(role: m.role, content: m.content))
        .toList(growable: false);
  }

  List<AgentResultItem> _mergeResultItems(
    List<AgentResultItem> existing,
    List<AgentResultItem> incoming,
  ) {
    if (incoming.isEmpty) return existing;
    final seen = <String>{
      for (final item in existing)
        '${item.mediaId}|${item.action.name}|${item.startMs ?? ''}',
    };
    final merged = [...existing];
    for (final item in incoming) {
      final key = '${item.mediaId}|${item.action.name}|${item.startMs ?? ''}';
      if (seen.add(key)) {
        merged.add(item);
      }
    }
    return merged;
  }

  String _newId(String prefix, DateTime timestamp) =>
      '$prefix-${timestamp.microsecondsSinceEpoch}';

  String _titleFrom(String prompt) {
    final normalized = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (normalized.isEmpty) return '新对话';
    return normalized.length <= 36 ? normalized : normalized.substring(0, 36);
  }
}
