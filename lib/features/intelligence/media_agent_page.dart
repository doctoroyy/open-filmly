import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/open_player.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../data/intelligence/agent_models.dart';
import '../../features/player/player_page.dart';
import '../../features/purchase/ai_pro_paywall.dart';
import '../../providers/data_providers.dart';
import '../../providers/intelligence_providers.dart';
import '../../providers/smb_providers.dart';
import '../../services/llm/llm_provider_presets.dart';
import '../../widgets/filmly_design.dart';
import 'widgets/agent_composer.dart';
import 'widgets/agent_markdown_view.dart';
import 'widgets/agent_plan_card.dart';
import 'widgets/agent_poster_strip.dart';
import 'widgets/agent_tool_trace.dart';

/// 兼容旧版单测的纯文本清洗函数；UI 主渲染已升级为 [AgentMarkdownView]。
@Deprecated('已改用 AgentMarkdownView 完整渲染 Markdown，保留以兼容旧测试')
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
/// - 顶栏提供轻量 Provider / 模型快捷切换入口；
/// - 基于 `flutter_markdown_plus` 完整渲染流式与最终 Markdown 回复；
/// - 精准区分 5 类错误状态并提供直达操作按钮（去配置、重试、切换模型、解锁 Pro）。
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
  double _lastViewInsetsBottom = 0;
  String? _dismissedErrorKey;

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

  void _pushRoute(String location) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push(location);
    }
  }

  Future<void> _sendPrompt(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _dismissedErrorKey = null;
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
        _pushRoute(mediaDetailLocation(item.mediaId));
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
                    _pushRoute(mediaDetailLocation(mediaId));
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

  void _openProviderSwitcher() {
    final useDialog =
        !PlatformCapabilities.isMobile &&
        MediaQuery.sizeOf(context).width >= 640;

    if (useDialog) {
      showDialog<void>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.28),
        builder: (dialogContext) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 24,
            vertical: 28,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560),
            child: _ProviderSwitcherPanel(
              isSheet: false,
              onClose: () => Navigator.of(dialogContext).pop(),
              onOpenSettings: () {
                Navigator.of(dialogContext).pop();
                _pushRoute('/config/ai');
              },
            ),
          ),
        ),
      );
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.72,
          ),
          child: _ProviderSwitcherPanel(
            isSheet: true,
            onClose: () => Navigator.of(sheetContext).pop(),
            onOpenSettings: () {
              Navigator.of(sheetContext).pop();
              _pushRoute('/config/ai');
            },
          ),
        ),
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

    // 监听 iOS 键盘弹起，自动滚到底部避免最新回复被遮挡
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    if (viewInsetsBottom > _lastViewInsetsBottom &&
        viewInsetsBottom > 0 &&
        session.messages.isNotEmpty) {
      _scrollToBottom();
    }
    _lastViewInsetsBottom = viewInsetsBottom;

    final currentErrorSig = session.errorMessage == null
        ? null
        : '${session.errorKind?.name ?? ''}|${session.errorMessage}';
    if (currentErrorSig != null &&
        _dismissedErrorKey != null &&
        _dismissedErrorKey != currentErrorSig) {
      _dismissedErrorKey = null;
    }

    final detailRun = _detailPlanId == null
        ? null
        : session.planRuns[_detailPlanId!];

    final showErrorCard =
        session.errorMessage != null &&
        session.errorMessage!.trim().isNotEmpty &&
        _dismissedErrorKey != currentErrorSig;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (ref.read(agentSessionProvider).isRunning) {
            ref.read(agentSessionProvider.notifier).stopGeneration();
          }
        },
      },
      child: Scaffold(
        backgroundColor: FilmlyPalette.background,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 手机端即使横屏也不弹出桌面侧边栏，避免挤压聊天视口
              final isPhone =
                  PlatformCapabilities.isMobile &&
                  MediaQuery.sizeOf(context).shortestSide < 600;
              final railVisible = !isPhone && constraints.maxWidth >= 820;
              final detailInline =
                  !isPhone && constraints.maxWidth >= 1120 && detailRun != null;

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
                        if (showErrorCard)
                          _errorCard(session, currentErrorSig!),
                        AgentComposer(
                          controller: _inputController,
                          isRunning: session.isRunning,
                          hasApiKey: session.hasApiKey,
                          modeLabel: session.modeLabel,
                          onSend: _sendPrompt,
                          onStop: () => ref
                              .read(agentSessionProvider.notifier)
                              .stopGeneration(),
                          onTapModeBadge: () => _pushRoute('/config/ai'),
                          onClearSession: () {
                            setState(() {
                              _detailPlanId = null;
                              _dismissedErrorKey = null;
                            });
                            ref
                                .read(agentSessionProvider.notifier)
                                .newSession();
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
                            _pushRoute(mediaDetailLocation(mediaId)),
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
      ),
    );
  }

  Widget _topBar(AgentSessionState session, {required bool railVisible}) {
    final isMobile = PlatformCapabilities.isMobile;
    final title = session.activeConversation?.title ?? 'Filmly Agent';
    final chipLabel = session.hasApiKey ? session.modeLabel : '本地模式';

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
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: isMobile ? 148 : 220),
            child: Material(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                key: const Key('agent_provider_chip'),
                onTap: _openProviderSwitcher,
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: FilmlyPalette.divider),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: session.hasApiKey
                              ? const Color(0xFF34C759)
                              : FilmlyPalette.textMuted,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          chipLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: FilmlyPalette.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: FilmlyPalette.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!railVisible) ...[
            const SizedBox(width: 4),
            IconButton(
              key: const Key('agent_new_conversation'),
              tooltip: '新对话',
              onPressed: () {
                setState(() {
                  _detailPlanId = null;
                  _dismissedErrorKey = null;
                });
                ref.read(agentSessionProvider.notifier).newSession();
              },
              icon: const Icon(
                Icons.edit_square,
                color: FilmlyPalette.textPrimary,
                size: 19,
              ),
            ),
          ],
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
                setState(() {
                  _detailPlanId = null;
                  _dismissedErrorKey = null;
                });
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
            setState(() {
              _detailPlanId = null;
              _dismissedErrorKey = null;
            });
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
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 20),
      itemCount: totalCount,
      itemBuilder: (context, index) {
        if (index == session.messages.length) {
          return _liveTurnView(session);
        }
        return _persistedMessageView(
          session,
          session.messages[index],
          isLastMessage: index == session.messages.length - 1,
        );
      },
    );
  }

  /// 极简空态：居中标题 + 轻盈副标题 + 纯文字轻描边建议提示，无彩色 icon 堆砌。
  Widget _emptyState(AgentSessionState session) {
    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );
    final compact = MediaQuery.sizeOf(context).height < 480;
    return Center(
      child: SingleChildScrollView(
        key: const Key('agent_conversation_empty'),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.symmetric(
          horizontal: hPad,
          vertical: compact ? 14 : 32,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Filmly Agent',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: compact ? 22 : 28,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.7,
                ),
              ),
              SizedBox(height: compact ? 4 : 8),
              const Text(
                '用自然语言找片、体检媒体库或规划整理任务',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: FilmlyPalette.textSecondary,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
              SizedBox(height: compact ? 16 : 28),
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
    AgentConversationMessage message, {
    required bool isLastMessage,
  }) {
    final isUser = message.role == AgentConversationRole.user;
    if (isUser) {
      return _userBubble(message.id, message.content);
    }

    // 当底部结构化错误卡已呈现同一条最新错误时，避免在列表末尾重复展示两条相同错误文本
    final isRedundantActiveError =
        isLastMessage &&
        message.status == AgentConversationMessageStatus.failed &&
        session.errorMessage != null &&
        session.errorMessage!.trim() == message.content.trim() &&
        _dismissedErrorKey == null;
    if (isRedundantActiveError &&
        message.toolTraces.isEmpty &&
        message.resultItems.isEmpty &&
        message.planId == null) {
      return const SizedBox.shrink();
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
    final content = message.content.trim();

    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: Padding(
          key: Key('agent_message_${message.id}'),
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (traces.isNotEmpty) ...[
                AgentToolTraceBar(groupId: message.id, traces: traces),
                const SizedBox(height: 10),
              ],
              if (content.isNotEmpty && !isRedundantActiveError)
                AgentMarkdownView(
                  data: content,
                  textColor: isSystem
                      ? const Color(0xFF9A3D21)
                      : FilmlyPalette.textPrimary,
                ),
              if (message.status == AgentConversationMessageStatus.cancelled) ...[
                const SizedBox(height: 6),
                const Text(
                  '已停止生成',
                  style: TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 11.5,
                  ),
                ),
              ],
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
    final liveText = session.liveText.trimRight();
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
              if (liveText.isNotEmpty) ...[
                AgentMarkdownView(data: liveText, isStreaming: true),
                if (session.isRunning) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AgentStreamingPulseBar(
                      onStop: () => ref
                          .read(agentSessionProvider.notifier)
                          .stopGeneration(),
                    ),
                  ),
                ],
              ] else if (session.isRunning)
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

  AgentErrorKind _resolveEffectiveErrorKind(AgentSessionState session) {
    final kind = session.errorKind;
    if ((kind == null || kind == AgentErrorKind.unknown) &&
        session.isErrorMissingKey) {
      return AgentErrorKind.notConfigured;
    }
    return kind ?? AgentErrorKind.unknown;
  }

  Widget _errorCard(AgentSessionState session, String errorSig) {
    final message = session.errorMessage!.trim();
    final kind = _resolveEffectiveErrorKind(session);
    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );

    final (title, icon) = switch (kind) {
      AgentErrorKind.auth => ('API Key 无效或无访问权限', Icons.key_off_outlined),
      AgentErrorKind.rateLimit => ('请求限流或配额已耗尽', Icons.speed_outlined),
      AgentErrorKind.network => ('无法连接到模型服务', Icons.wifi_off_rounded),
      AgentErrorKind.timeout => ('连接模型服务超时', Icons.schedule_rounded),
      AgentErrorKind.notConfigured => ('尚未配置 AI 服务', Icons.tune_rounded),
      AgentErrorKind.notEntitled => (
        '需要解锁 Filmly AI Pro',
        Icons.lock_outline_rounded,
      ),
      AgentErrorKind.badRequest => ('模型请求参数有误', Icons.error_outline_rounded),
      AgentErrorKind.server => ('模型服务暂时异常', Icons.cloud_off_outlined),
      AgentErrorKind.unknown => ('对话未能完成', Icons.error_outline_rounded),
    };

    final actions = <Widget>[];
    switch (kind) {
      case AgentErrorKind.auth:
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_settings'),
            label: '前往 AI 设置',
            primary: true,
            onTap: () => _pushRoute('/config/ai'),
          ),
        );
      case AgentErrorKind.rateLimit:
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_retry'),
            label: '重试',
            primary: true,
            onTap: () {
              setState(() => _dismissedErrorKey = errorSig);
              ref.read(agentSessionProvider.notifier).retryLastMessage();
            },
          ),
        );
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_switch_model'),
            label: '切换模型',
            primary: false,
            onTap: _openProviderSwitcher,
          ),
        );
      case AgentErrorKind.network:
      case AgentErrorKind.timeout:
      case AgentErrorKind.server:
      case AgentErrorKind.unknown:
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_retry'),
            label: '重试',
            primary: true,
            onTap: () {
              setState(() => _dismissedErrorKey = errorSig);
              ref.read(agentSessionProvider.notifier).retryLastMessage();
            },
          ),
        );
      case AgentErrorKind.badRequest:
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_retry'),
            label: '重试',
            primary: false,
            onTap: () {
              setState(() => _dismissedErrorKey = errorSig);
              ref.read(agentSessionProvider.notifier).retryLastMessage();
            },
          ),
        );
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_settings'),
            label: '前往 AI 设置',
            primary: true,
            onTap: () => _pushRoute('/config/ai'),
          ),
        );
      case AgentErrorKind.notConfigured:
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_settings'),
            label: '配置 AI 服务',
            primary: true,
            onTap: () => _pushRoute('/config/ai'),
          ),
        );
      case AgentErrorKind.notEntitled:
        actions.add(
          _ErrorActionChip(
            key: const Key('agent_error_action_unlock_pro'),
            label: '立即解锁 Pro',
            primary: true,
            onTap: () async {
              final unlocked = await AiProPaywallSheet.show(context);
              if (unlocked && mounted) {
                setState(() => _dismissedErrorKey = errorSig);
              }
            },
          ),
        );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
      child: Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxContentWidth),
          child: Container(
            key: const Key('agent_error_card'),
            padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
            decoration: BoxDecoration(
              color: FilmlyPalette.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFF3C6C0)),
              boxShadow: FilmlyPalette.cardShadow,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 16, color: const Color(0xFF9A3D21)),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭提示',
                      onPressed: () =>
                          setState(() => _dismissedErrorKey = errorSig),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 26,
                        minHeight: 26,
                      ),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: FilmlyPalette.textMuted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  message,
                  key: const Key('agent_error_text'),
                  style: const TextStyle(
                    color: Color(0xFF9A3D21),
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: actions),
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

class _ProviderSwitcherPanel extends ConsumerWidget {
  const _ProviderSwitcherPanel({
    required this.isSheet,
    required this.onClose,
    required this.onOpenSettings,
  });

  final bool isSheet;
  final VoidCallback onClose;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(llmSettingsProvider);
    final configuredIds = settings.configuredProviderIds;

    return Container(
      key: const Key('agent_provider_switcher'),
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: isSheet
            ? const BorderRadius.vertical(top: Radius.circular(22))
            : BorderRadius.circular(20),
        border: Border.all(color: FilmlyPalette.divider),
        boxShadow: FilmlyPalette.cardShadow,
      ),
      padding: EdgeInsets.fromLTRB(18, isSheet ? 10 : 18, 18, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isSheet)
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: FilmlyPalette.surfaceStrong,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '切换模型服务',
                  style: TextStyle(
                    color: FilmlyPalette.textPrimary,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: onClose,
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: FilmlyPalette.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            '可直接在已配置的服务商或推荐模型间切换。',
            style: TextStyle(color: FilmlyPalette.textMuted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          if (configuredIds.isEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: FilmlyPalette.background,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: FilmlyPalette.divider),
              ),
              child: const Text(
                '当前还没有已配置凭证的模型服务商。请先前往 AI 服务配置页填入 API Key 或连接本地 Ollama。',
                style: TextStyle(
                  color: FilmlyPalette.textSecondary,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: configuredIds.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final id = configuredIds[index];
                  final preset = LlmProviderPresets.byIdOrCustom(id);
                  final resolved = settings.resolveCredential(id);
                  final active = settings.activeProviderId == id;
                  final currentModel = resolved?.model.isNotEmpty == true
                      ? resolved!.model
                      : preset.defaultModel;
                  final models = <String>{
                    if (currentModel.isNotEmpty) currentModel,
                    ...preset.suggestedModels,
                  }.toList(growable: false);

                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: active
                          ? FilmlyPalette.accentSoft
                          : FilmlyPalette.background,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(
                        color: active
                            ? FilmlyPalette.accent
                            : FilmlyPalette.divider,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        InkWell(
                          key: Key('agent_switch_provider_${preset.id}'),
                          borderRadius: BorderRadius.circular(8),
                          onTap: () async {
                            await ref
                                .read(llmSettingsProvider.notifier)
                                .setActiveProvider(preset.id);
                            onClose();
                          },
                          child: Row(
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: active
                                      ? FilmlyPalette.accent
                                      : const Color(0xFF34C759),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  preset.displayName,
                                  style: TextStyle(
                                    color: active
                                        ? FilmlyPalette.accent
                                        : FilmlyPalette.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (active)
                                const Text(
                                  '当前使用',
                                  style: TextStyle(
                                    color: FilmlyPalette.accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )
                              else
                                const Text(
                                  '切换',
                                  style: TextStyle(
                                    color: FilmlyPalette.textSecondary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (models.isNotEmpty && resolved != null) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final model in models)
                                _SwitcherModelChip(
                                  key: Key(
                                    'agent_switch_model_${preset.id}_$model',
                                  ),
                                  label: model,
                                  selected: active && currentModel == model,
                                  onTap: () async {
                                    await ref
                                        .read(llmSettingsProvider.notifier)
                                        .saveCredential(
                                          preset.id,
                                          resolved.copyWith(model: model),
                                          activate: true,
                                        );
                                    onClose();
                                  },
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          const SizedBox(height: 14),
          FilmlyGlassButton(
            key: const Key('agent_switcher_open_settings'),
            label: configuredIds.isEmpty ? '前往配置 AI 服务' : '管理 AI 服务设置',
            icon: Icons.tune_rounded,
            accent: configuredIds.isEmpty,
            onTap: onOpenSettings,
          ),
        ],
      ),
    );
  }
}

class _SwitcherModelChip extends StatelessWidget {
  const _SwitcherModelChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? FilmlyPalette.accent : FilmlyPalette.card,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? FilmlyPalette.accent : FilmlyPalette.divider,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : FilmlyPalette.textSecondary,
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorActionChip extends StatelessWidget {
  const _ErrorActionChip({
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
    return Material(
      color: primary ? FilmlyPalette.accent : FilmlyPalette.background,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: primary ? null : Border.all(color: FilmlyPalette.divider),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: primary ? Colors.white : FilmlyPalette.textPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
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
