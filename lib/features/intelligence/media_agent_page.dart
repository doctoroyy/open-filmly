import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/open_player.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/intelligence/agent_models.dart';
import '../../features/player/player_page.dart';
import '../../providers/data_providers.dart';
import '../../providers/intelligence_providers.dart';
import '../../providers/smb_providers.dart';
import '../../widgets/filmly_design.dart';
import 'widgets/agent_composer.dart';
import 'widgets/agent_plan_card.dart';
import 'widgets/agent_poster_strip.dart';
import 'widgets/agent_tool_trace.dart';

/// 清理模型回复中的轻量 Markdown 标记，保持对话排版干净克制。
String normalizeAgentReply(String value) {
  return value
      .replaceAll('\r\n', '\n')
      .replaceAll(RegExp(r'^[ \t]{0,3}#{1,6}[ \t]+', multiLine: true), '')
      .replaceAll('**', '')
      .replaceAll('__', '')
      .replaceAll('`', '')
      .trim();
}

/// Filmly Agent 统一对话工作台（参考 opencode / pi agent / Claude 极简风格）。
///
/// 收敛找片、体检、观看记忆、智能合集与媒体库整理计划为单一流式会话界面：
/// - 浅珍珠灰底色 + 纯白组件 + `#007AFF` 克制点缀，无彩色 icon 堆砌；
/// - 支持 `/` 斜杠命令面板、单行可折叠 Tool Call 步骤条、内联海报横条与 Action Plan 审批卡。
class MediaAgentPage extends ConsumerStatefulWidget {
  const MediaAgentPage({super.key, this.initialPrompt, this.conversationId});

  final String? initialPrompt;
  final String? conversationId;

  @override
  ConsumerState<MediaAgentPage> createState() => _MediaAgentPageState();
}

class _MediaAgentPageState extends ConsumerState<MediaAgentPage> {
  static const _railWidth = 244.0;
  static const _detailDrawerWidth = 310.0;
  static const _maxContentWidth = 760.0;

  static const _starterSuggestions = <String>[
    '体检我的影视库健康度',
    '推荐几部高分未看的科幻片',
    '查看我的观看记忆与口味',
    '/rename 检查命名规范',
  ];

  final _inputController = TextEditingController();
  final _scrollController = ScrollController();

  final Set<String> _expandedResultLists = {};
  final Set<String> _resultActionLoading = {};
  final Map<String, String> _resultActionErrors = {};

  String? _detailPlanId;
  int _lastObservedScrollCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrapRouteArgs());
  }

  @override
  void didUpdateWidget(covariant MediaAgentPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialPrompt != oldWidget.initialPrompt &&
        widget.initialPrompt?.trim().isNotEmpty == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref
            .read(agentSessionProvider.notifier)
            .loadInitialPrompt(widget.initialPrompt!.trim());
      });
    } else if (widget.conversationId != oldWidget.conversationId &&
        widget.conversationId?.trim().isNotEmpty == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref
            .read(agentSessionProvider.notifier)
            .selectSession(widget.conversationId!.trim());
      });
    }
  }

  Future<void> _bootstrapRouteArgs() async {
    if (!mounted) return;
    final notifier = ref.read(agentSessionProvider.notifier);
    final initialPrompt = widget.initialPrompt?.trim();
    if (initialPrompt != null && initialPrompt.isNotEmpty) {
      await notifier.loadInitialPrompt(initialPrompt);
      return;
    }
    final conversationId = widget.conversationId?.trim();
    if (conversationId != null && conversationId.isNotEmpty) {
      await notifier.selectSession(conversationId);
    }
  }

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  Future<void> _sendPrompt(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await ref.read(agentSessionProvider.notifier).sendMessage(trimmed);
    _scrollToBottom();
  }

  Future<void> _activateResultItem(
    String messageId,
    AgentResultItem item,
    int index,
  ) async {
    final key = '$messageId:$index';
    if (_resultActionLoading.contains(key)) return;

    setState(() {
      _resultActionLoading.add(key);
      _resultActionErrors.remove(key);
    });

    try {
      final media = await ref
          .read(mediaRepositoryProvider)
          .getById(item.mediaId);
      if (media == null) {
        throw StateError('媒体条目已不存在，可能已被移出媒体库');
      }
      if (!item.isPlayable) {
        if (!mounted) return;
        context.push(mediaDetailLocation(item.mediaId));
        return;
      }

      if (!mounted) return;
      await withPlayerLaunchLoading(context, () async {
        final source = await ref
            .read(playbackSourceResolverProvider)
            .resolve(media);
        if (!mounted) return;
        await openPlayer(
          context,
          PlayerArgs(
            uri: source.uri,
            title: item.title,
            mediaId: item.mediaId,
            startAt: Duration(milliseconds: item.startMs!),
            httpHeaders: source.httpHeaders,
            subtitles: source.subtitles,
          ),
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _resultActionErrors[key] = _friendlyError(error);
      });
    } finally {
      if (mounted) {
        setState(() => _resultActionLoading.remove(key));
      }
    }
  }

  String _friendlyError(Object error) {
    final raw = '$error'
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .replaceFirst(RegExp(r'^StateError:\s*'), '')
        .replaceFirst(RegExp(r'^Bad state:\s*'), '')
        .trim();
    if (raw.length <= 48) return raw;
    return '${raw.substring(0, 45)}…';
  }

  Future<void> _undoPlan(MediaAgentRun run) async {
    final service = await ref.read(mediaAgentServiceProvider.future);
    await service.undo(run.id);
    if (!mounted) return;
    final convId = ref.read(agentSessionProvider).conversationId;
    if (convId != null) {
      await ref.read(agentSessionProvider.notifier).selectSession(convId);
    }
  }

  Future<void> _excludePlanItem(MediaAgentRun run, String mediaId) async {
    final service = await ref.read(mediaAgentServiceProvider.future);
    await service.excludeFromPlan(run.id, mediaId);
    if (!mounted) return;
    final convId = ref.read(agentSessionProvider).conversationId;
    if (convId != null) {
      await ref.read(agentSessionProvider.notifier).selectSession(convId);
    }
  }

  void _openPlanDetail(MediaAgentRun run) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 1120) {
      setState(() => _detailPlanId = run.id);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final latest =
              ref.watch(agentSessionProvider).planRuns[run.id] ?? run;
          return SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.8,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                child: AgentPlanDetailPanel(
                  run: latest,
                  onClose: () => Navigator.of(sheetContext).pop(),
                  onApprove: () => ref
                      .read(agentSessionProvider.notifier)
                      .approvePlan(latest.plan),
                  onExecute: () => ref
                      .read(agentSessionProvider.notifier)
                      .approvePlan(latest.plan),
                  onCancel: () => ref
                      .read(agentSessionProvider.notifier)
                      .cancelPlan(latest.plan),
                  onUndo: () => _undoPlan(latest),
                  onTapMedia: (mediaId) {
                    Navigator.of(sheetContext).pop();
                    context.push(mediaDetailLocation(mediaId));
                  },
                  onExcludeItem: (mediaId) => _excludePlanItem(latest, mediaId),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _openHistorySheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Consumer(
        builder: (context, ref, _) {
          final session = ref.watch(agentSessionProvider);
          return SafeArea(
            top: false,
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.76,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(20),
                ),
                child: _conversationRail(session, sheetContext: sheetContext),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _promptRename(AgentConversation conversation) async {
    final controller = TextEditingController(text: conversation.title);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名对话'),
        content: TextField(
          controller: controller,
          autofocus: true,
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          decoration: const InputDecoration(hintText: '输入对话标题'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null && result.trim().isNotEmpty && mounted) {
      await ref
          .read(agentSessionProvider.notifier)
          .renameSession(conversation.id, result.trim());
    }
  }

  Future<void> _confirmDelete(AgentConversation conversation) async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('删除此对话？'),
            content: Text('将删除“${conversation.title}”的本地记录，不影响媒体库与已执行计划。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('取消'),
              ),
              FilledButton.tonal(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (confirmed && mounted) {
      if (_detailPlanId != null) {
        setState(() => _detailPlanId = null);
      }
      await ref
          .read(agentSessionProvider.notifier)
          .deleteSession(conversation.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(agentSessionProvider);
    final scrollToken =
        session.messages.length * 10 +
        session.liveToolTraces.length +
        (session.isRunning ? 1 : 0);
    if (scrollToken != _lastObservedScrollCount) {
      _lastObservedScrollCount = scrollToken;
      if (session.messages.isNotEmpty || session.isRunning) {
        _scrollToBottom();
      }
    }

    final detailRun = _detailPlanId == null
        ? null
        : session.planRuns[_detailPlanId!];

    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final railVisible = constraints.maxWidth >= 820;
            final detailInline =
                constraints.maxWidth >= 1120 && detailRun != null;

            return Row(
              children: [
                if (railVisible) ...[
                  SizedBox(
                    width: _railWidth,
                    child: _conversationRail(session),
                  ),
                  const VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: FilmlyPalette.divider,
                  ),
                ],
                Expanded(
                  child: Column(
                    children: [
                      _topBar(session, railVisible: railVisible),
                      const Divider(height: 1, color: FilmlyPalette.divider),
                      Expanded(child: _conversationCanvas(session)),
                      if (session.errorMessage != null &&
                          session.errorMessage!.trim().isNotEmpty)
                        _errorBanner(
                          session.errorMessage!,
                          isMissingKey: session.isErrorMissingKey,
                        ),
                      AgentComposer(
                        controller: _inputController,
                        isRunning: session.isRunning,
                        hasApiKey: session.hasApiKey,
                        modeLabel: session.modeLabel,
                        onSend: _sendPrompt,
                        onStop: () => ref
                            .read(agentSessionProvider.notifier)
                            .stopGeneration(),
                        onTapModeBadge: () => context.push('/config'),
                        onClearSession: () {
                          setState(() => _detailPlanId = null);
                          ref.read(agentSessionProvider.notifier).newSession();
                        },
                      ),
                    ],
                  ),
                ),
                if (detailInline) ...[
                  const VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: FilmlyPalette.divider,
                  ),
                  SizedBox(
                    width: _detailDrawerWidth,
                    child: AgentPlanDetailPanel(
                      run: detailRun,
                      onClose: () => setState(() => _detailPlanId = null),
                      onApprove: () => ref
                          .read(agentSessionProvider.notifier)
                          .approvePlan(detailRun.plan),
                      onExecute: () => ref
                          .read(agentSessionProvider.notifier)
                          .approvePlan(detailRun.plan),
                      onCancel: () => ref
                          .read(agentSessionProvider.notifier)
                          .cancelPlan(detailRun.plan),
                      onUndo: () => _undoPlan(detailRun),
                      onTapMedia: (mediaId) =>
                          context.push(mediaDetailLocation(mediaId)),
                      onExcludeItem: (mediaId) =>
                          _excludePlanItem(detailRun, mediaId),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _topBar(AgentSessionState session, {required bool railVisible}) {
    final isMobile = PlatformCapabilities.isMobile;
    final title = session.activeConversation?.title ?? 'Filmly Agent';

    return Container(
      height: isMobile ? 52 : 54,
      padding: EdgeInsets.symmetric(horizontal: isMobile ? 10 : 20),
      color: FilmlyPalette.background,
      child: Row(
        children: [
          if (!railVisible) ...[
            if (Navigator.of(context).canPop())
              IconButton(
                tooltip: '返回',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(
                  Icons.chevron_left_rounded,
                  color: FilmlyPalette.textPrimary,
                  size: 24,
                ),
              ),
            IconButton(
              key: const Key('agent_open_history'),
              tooltip: '会话历史',
              onPressed: _openHistorySheet,
              icon: const Icon(
                Icons.menu_rounded,
                color: FilmlyPalette.textPrimary,
                size: 20,
              ),
            ),
          ],
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                title,
                key: const Key('agent_thread_title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
            ),
          ),
          if (!railVisible)
            IconButton(
              key: const Key('agent_new_conversation'),
              tooltip: '新对话',
              onPressed: () {
                setState(() => _detailPlanId = null);
                ref.read(agentSessionProvider.notifier).newSession();
              },
              icon: const Icon(
                Icons.edit_square,
                color: FilmlyPalette.textPrimary,
                size: 19,
              ),
            ),
        ],
      ),
    );
  }

  Widget _conversationRail(
    AgentSessionState session, {
    BuildContext? sheetContext,
  }) {
    final conversations = session.conversations;
    return DecoratedBox(
      decoration: const BoxDecoration(color: FilmlyPalette.card),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
            child: OutlinedButton.icon(
              key: sheetContext == null
                  ? const Key('agent_new_conversation')
                  : const Key('agent_sheet_new_conversation'),
              onPressed: () {
                if (sheetContext != null) Navigator.of(sheetContext).pop();
                setState(() => _detailPlanId = null);
                ref.read(agentSessionProvider.notifier).newSession();
              },
              icon: const Icon(Icons.add_rounded, size: 17),
              label: const Text('新对话'),
              style: OutlinedButton.styleFrom(
                foregroundColor: FilmlyPalette.textPrimary,
                side: const BorderSide(color: FilmlyPalette.divider),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: const EdgeInsets.symmetric(vertical: 11),
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const Divider(height: 1, color: FilmlyPalette.divider),
          if (conversations.isEmpty)
            const Expanded(
              child: Padding(
                padding: EdgeInsets.all(18),
                child: Text(
                  '暂无历史对话',
                  style: TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 12.5,
                  ),
                ),
              ),
            )
          else
            Expanded(
              child: ListView(
                key: const Key('agent_conversation_history'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                children: _buildGroupedHistory(
                  conversations,
                  activeId: session.conversationId,
                  sheetContext: sheetContext,
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildGroupedHistory(
    List<AgentConversation> conversations, {
    required String? activeId,
    BuildContext? sheetContext,
  }) {
    final widgets = <Widget>[];
    String? currentGroup;
    for (final conv in conversations) {
      final group = _dateGroup(conv.updatedAt);
      if (group != currentGroup) {
        currentGroup = group;
        widgets.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
            child: Text(
              group,
              style: const TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      }
      final active = conv.id == activeId;
      widgets.add(
        InkWell(
          key: Key('agent_conversation_${conv.id}'),
          borderRadius: BorderRadius.circular(9),
          onTap: () {
            if (sheetContext != null) Navigator.of(sheetContext).pop();
            setState(() => _detailPlanId = null);
            ref.read(agentSessionProvider.notifier).selectSession(conv.id);
          },
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
            decoration: BoxDecoration(
              color: active ? FilmlyPalette.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    conv.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active
                          ? FilmlyPalette.accent
                          : FilmlyPalette.textPrimary,
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '会话操作',
                  padding: EdgeInsets.zero,
                  iconSize: 16,
                  icon: const Icon(
                    Icons.more_horiz_rounded,
                    size: 16,
                    color: FilmlyPalette.textMuted,
                  ),
                  onSelected: (action) {
                    if (action == 'rename') {
                      _promptRename(conv);
                    } else if (action == 'delete') {
                      _confirmDelete(conv);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('重命名')),
                    PopupMenuItem(value: 'delete', child: Text('删除')),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    return widgets;
  }

  Widget _conversationCanvas(AgentSessionState session) {
    final hasLiveTurn =
        session.isRunning ||
        session.liveToolTraces.isNotEmpty ||
        session.liveText.isNotEmpty ||
        session.liveResultItems.isNotEmpty ||
        session.livePlan != null;

    if (session.messages.isEmpty && !hasLiveTurn) {
      return _emptyState(session);
    }

    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );
    final totalCount = session.messages.length + (hasLiveTurn ? 1 : 0);

    return ListView.builder(
      controller: _scrollController,
      key: const Key('agent_conversation_thread'),
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 20),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index == session.messages.length) {
          return _liveTurnView(session);
        }
        return _persistedMessageView(session, session.messages[index]);
      },
    );
  }

  /// 极简空态：居中标题 + 轻盈副标题 + 纯文字轻描边建议提示，无彩色 icon 堆砌。
  Widget _emptyState(AgentSessionState session) {
    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );
    return Center(
      child: SingleChildScrollView(
        key: const Key('agent_conversation_empty'),
        padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Filmly Agent',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.7,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '用自然语言找片、体检媒体库或规划整理任务',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: FilmlyPalette.textSecondary,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 28),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final suggestion in _starterSuggestions)
                    _SuggestionChip(
                      label: suggestion,
                      onTap: session.isRunning
                          ? null
                          : () => _sendPrompt(suggestion),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _persistedMessageView(
    AgentSessionState session,
    AgentConversationMessage message,
  ) {
    final isUser = message.role == AgentConversationRole.user;
    if (isUser) {
      return _userBubble(message.id, message.content);
    }

    final traces = message.toolTraces.isNotEmpty
        ? message.toolTraces
              .map(AgentToolTraceViewModel.fromTrace)
              .toList(growable: false)
        : AgentToolTraceViewModel.fromLegacyNames(message.toolsUsed);

    final run = message.planId == null
        ? null
        : session.planRuns[message.planId!];
    final isSystem = message.role == AgentConversationRole.system;
    final normalized = normalizeAgentReply(message.content);

    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: Padding(
          key: message.status == AgentConversationMessageStatus.failed
              ? const Key('agent_error_text')
              : Key('agent_message_${message.id}'),
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (traces.isNotEmpty) ...[
                AgentToolTraceBar(groupId: message.id, traces: traces),
                const SizedBox(height: 10),
              ],
              if (normalized.isNotEmpty)
                Text(
                  normalized,
                  style: TextStyle(
                    color: isSystem
                        ? const Color(0xFF9A3D21)
                        : FilmlyPalette.textPrimary,
                    fontSize: 14.5,
                    height: 1.6,
                  ),
                ),
              if (message.resultItems.isNotEmpty) ...[
                const SizedBox(height: 12),
                AgentPosterStrip(
                  messageId: message.id,
                  items: message.resultItems,
                  expanded: _expandedResultLists.contains(message.id),
                  loadingKeys: _resultActionLoading,
                  errorMessages: _resultActionErrors,
                  onTapItem: (item, index) =>
                      _activateResultItem(message.id, item, index),
                  onToggleExpand: () {
                    setState(() {
                      if (_expandedResultLists.contains(message.id)) {
                        _expandedResultLists.remove(message.id);
                      } else {
                        _expandedResultLists.add(message.id);
                      }
                    });
                  },
                ),
              ],
              if (run != null) ...[
                const SizedBox(height: 12),
                AgentPlanCard(
                  run: run,
                  onApprove: () => ref
                      .read(agentSessionProvider.notifier)
                      .approvePlan(run.plan),
                  onExecute: () => ref
                      .read(agentSessionProvider.notifier)
                      .approvePlan(run.plan),
                  onCancel: () => ref
                      .read(agentSessionProvider.notifier)
                      .cancelPlan(run.plan),
                  onUndo: () => _undoPlan(run),
                  onOpenDetail: () => _openPlanDetail(run),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _liveTurnView(AgentSessionState session) {
    final traces = session.liveToolTraces
        .map(AgentToolTraceViewModel.fromTrace)
        .toList(growable: false);
    final liveText = normalizeAgentReply(session.liveText);
    final livePlan = session.livePlan;
    final liveRun = livePlan == null ? null : session.planRuns[livePlan.id];

    return Align(
      key: const Key('agent_live_turn'),
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (traces.isNotEmpty) ...[
                AgentToolTraceBar(groupId: 'live', traces: traces),
                const SizedBox(height: 10),
              ],
              if (liveText.isNotEmpty)
                Text(
                  liveText,
                  style: const TextStyle(
                    color: FilmlyPalette.textPrimary,
                    fontSize: 14.5,
                    height: 1.6,
                  ),
                )
              else if (session.isRunning)
                Row(
                  key: const Key('agent_thinking_indicator'),
                  children: [
                    const FilmlyLoadingIndicator(radius: 7),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        session.liveThinkingText ?? '正在思考…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: FilmlyPalette.textMuted,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ],
                ),
              if (session.liveResultItems.isNotEmpty) ...[
                const SizedBox(height: 12),
                AgentPosterStrip(
                  messageId: 'live',
                  items: session.liveResultItems,
                  expanded: _expandedResultLists.contains('live'),
                  loadingKeys: _resultActionLoading,
                  errorMessages: _resultActionErrors,
                  onTapItem: (item, index) =>
                      _activateResultItem('live', item, index),
                  onToggleExpand: () {
                    setState(() {
                      if (_expandedResultLists.contains('live')) {
                        _expandedResultLists.remove('live');
                      } else {
                        _expandedResultLists.add('live');
                      }
                    });
                  },
                ),
              ],
              if (liveRun != null) ...[
                const SizedBox(height: 12),
                AgentPlanCard(
                  run: liveRun,
                  onApprove: () => ref
                      .read(agentSessionProvider.notifier)
                      .approvePlan(liveRun.plan),
                  onExecute: () => ref
                      .read(agentSessionProvider.notifier)
                      .approvePlan(liveRun.plan),
                  onCancel: () => ref
                      .read(agentSessionProvider.notifier)
                      .cancelPlan(liveRun.plan),
                  onUndo: () => _undoPlan(liveRun),
                  onOpenDetail: () => _openPlanDetail(liveRun),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _userBubble(String messageId, String text) {
    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: Padding(
          key: Key('agent_message_$messageId'),
          padding: const EdgeInsets.only(bottom: 18),
          child: Align(
            alignment: Alignment.centerRight,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: FilmlyPalette.accent,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  text,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _errorBanner(String message, {required bool isMissingKey}) {
    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
      child: Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxContentWidth),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF0EE),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFF6CFCB)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    message,
                    style: const TextStyle(
                      color: Color(0xFF9A3D21),
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ),
                if (isMissingKey) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => context.push('/config'),
                    style: TextButton.styleFrom(
                      foregroundColor: FilmlyPalette.accent,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      '去设置',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _dateGroup(DateTime value) {
    final now = DateTime.now();
    final local = value.toLocal();
    if (DateUtils.isSameDay(now, local)) return '今天';
    if (DateUtils.isSameDay(now.subtract(const Duration(days: 1)), local)) {
      return '昨天';
    }
    if (now.difference(local).inDays < 7) return '最近 7 天';
    return '更早';
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: FilmlyPalette.card,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: FilmlyPalette.divider),
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: FilmlyPalette.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
