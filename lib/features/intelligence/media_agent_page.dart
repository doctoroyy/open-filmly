import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../../widgets/media_command_palette.dart';

/// Provider replies can include lightweight Markdown. The conversation surface
/// is intentionally editorial rather than a document renderer, so formatting
/// markers are removed before painting a compact answer.
String normalizeAgentReply(String value) {
  return value
      .replaceAll('\r\n', '\n')
      .replaceAll(RegExp(r'^[ \t]{0,3}#{1,6}[ \t]+', multiLine: true), '')
      .replaceAll('**', '')
      .replaceAll('__', '')
      .replaceAll('`', '')
      .trim();
}

/// A durable conversation workspace. `Cmd/Ctrl+K` remains the lightweight
/// command palette; this route is for questions, evidence, and safe plans
/// that need to survive navigation and application relaunch.
class MediaAgentPage extends ConsumerStatefulWidget {
  const MediaAgentPage({super.key, this.initialPrompt, this.conversationId});

  final String? initialPrompt;
  final String? conversationId;

  @override
  ConsumerState<MediaAgentPage> createState() => _MediaAgentPageState();
}

class _MediaAgentPageState extends ConsumerState<MediaAgentPage> {
  static const _railWidth = 248.0;
  static const _drawerWidth = 300.0;
  static const _collapsedResultCount = 12;

  final _inputController = TextEditingController();
  final _scrollController = ScrollController();

  List<AgentConversation> _conversations = const [];
  List<AgentConversationMessage> _messages = const [];
  Map<String, MediaAgentRun> _runs = const {};
  Set<String> _conversationsWithPlans = const {};
  /// Message ids whose result lists are fully expanded beyond the collapse cap.
  final Set<String> _expandedResultLists = {};
  /// Per-result activation errors keyed by `messageId:index`.
  final Map<String, String> _resultActionErrors = {};
  /// Result rows currently re-resolving a playback or open action.
  final Set<String> _resultActionLoading = {};
  String? _activeConversationId;
  MediaAgentRun? _detailRun;
  bool _showArchived = false;
  bool _loading = true;
  bool _thinking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final initialPrompt = widget.initialPrompt?.trim();
      await _loadWorkspace(
        preferredConversationId: widget.conversationId,
        selectLatest: initialPrompt == null || initialPrompt.isEmpty,
      );
      if (initialPrompt?.isNotEmpty == true && mounted) {
        await _startNewConversation();
        await _sendMessage(initialPrompt);
      }
    });
  }

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  AgentConversation? get _activeConversation {
    final id = _activeConversationId;
    if (id == null) return null;
    for (final conversation in _conversations) {
      if (conversation.id == id) return conversation;
    }
    return null;
  }

  Future<void> _loadWorkspace({
    String? preferredConversationId,
    bool selectLatest = true,
    bool showLoading = true,
  }) async {
    if (showLoading && mounted) setState(() => _loading = true);
    final service = ref.read(agentConversationServiceProvider);
    final conversations = await service.listConversations(
      includeArchived: _showArchived,
    );
    final visible = _showArchived
        ? conversations.where((item) => item.isArchived).toList(growable: false)
        : conversations;
    final conversationsWithPlans = await service.conversationIdsWithPlans();
    final requestedId = preferredConversationId ?? _activeConversationId;
    final activeId = visible.any((item) => item.id == requestedId)
        ? requestedId
        : (selectLatest && visible.isNotEmpty ? visible.first.id : null);
    final messages = activeId == null
        ? const <AgentConversationMessage>[]
        : await service.listMessages(activeId);
    final runs = await _loadRuns(messages);
    final detailRun = _detailRun == null
        ? null
        : (runs[_detailRun!.id] ?? _detailRun);

    if (!mounted) return;
    setState(() {
      _conversations = visible;
      _conversationsWithPlans = conversationsWithPlans;
      _activeConversationId = activeId;
      _messages = messages;
      _runs = runs;
      _detailRun = detailRun;
      _loading = false;
    });
    _scrollToBottom();
  }

  Future<Map<String, MediaAgentRun>> _loadRuns(
    List<AgentConversationMessage> messages,
  ) async {
    final ids = messages
        .map((message) => message.planId)
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet();
    if (ids.isEmpty) return const {};
    final repository = ref.read(agentRunRepositoryProvider);
    final entries = await Future.wait(
      ids.map((id) async => MapEntry(id, await repository.getById(id))),
    );
    return {
      for (final entry in entries)
        if (entry.value != null) entry.key: entry.value!,
    };
  }

  Future<void> _selectConversation(String id) =>
      _loadWorkspace(preferredConversationId: id, selectLatest: false);

  Future<void> _startNewConversation() async {
    final leaveArchive = _showArchived;
    setState(() {
      _activeConversationId = null;
      _messages = const [];
      _runs = const {};
      _detailRun = null;
      _error = null;
      if (_showArchived) _showArchived = false;
    });
    if (leaveArchive) {
      await _loadWorkspace(selectLatest: false, showLoading: false);
    }
  }

  Future<void> _toggleArchivedView() async {
    setState(() {
      _showArchived = !_showArchived;
      _activeConversationId = null;
      _messages = const [];
      _runs = const {};
      _detailRun = null;
    });
    await _loadWorkspace(selectLatest: true, showLoading: true);
  }

  void _openPlanDetail(MediaAgentRun run) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 1120) {
      setState(() => _detailRun = run);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.82,
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            child: _planDetailPanel(run, sheet: true),
          ),
        ),
      ),
    );
  }

  void _closePlanDetail() {
    if (_detailRun == null) return;
    setState(() => _detailRun = null);
  }

  Future<void> _sendMessage([String? override]) async {
    final text = (override ?? _inputController.text).trim();
    if (text.isEmpty || _thinking) return;
    _inputController.clear();

    final pending = AgentConversationMessage(
      id: 'pending-${DateTime.now().microsecondsSinceEpoch}',
      conversationId: _activeConversationId ?? 'new',
      sequence: _messages.length,
      role: AgentConversationRole.user,
      content: text,
      status: AgentConversationMessageStatus.complete,
      createdAt: DateTime.now(),
    );
    setState(() {
      _messages = [..._messages, pending];
      _thinking = true;
      _error = null;
    });
    _scrollToBottom();

    try {
      final service = ref.read(agentConversationServiceProvider);
      final turn = await service.send(
        conversationId: _activeConversationId,
        text: text,
      );
      await _loadWorkspace(
        preferredConversationId: turn.conversation.id,
        selectLatest: false,
        showLoading: false,
      );
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _thinking = false);
      _scrollToBottom();
    }
  }

  String _resultActionKey(String messageId, int index) => '$messageId:$index';

  Future<void> _activateResultItem(
    AgentConversationMessage message,
    AgentResultItem item,
    int index,
  ) async {
    final key = _resultActionKey(message.id, index);
    if (_resultActionLoading.contains(key)) return;

    setState(() {
      _resultActionLoading.add(key);
      _resultActionErrors.remove(key);
      _error = null;
    });

    try {
      if (!item.isPlayable) {
        final media = await ref
            .read(mediaRepositoryProvider)
            .getById(item.mediaId);
        if (media == null) {
          throw StateError('媒体条目已不存在，可能已被移出媒体库');
        }
        if (!mounted) return;
        context.push(mediaDetailLocation(item.mediaId));
        return;
      }

      await withPlayerLaunchLoading(context, () async {
        final media = await ref
            .read(mediaRepositoryProvider)
            .getById(item.mediaId);
        if (media == null) {
          throw StateError('媒体条目已不存在，可能已被移出媒体库');
        }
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
        _resultActionErrors[key] = _friendlyResultActionError(error);
      });
    } finally {
      if (mounted) {
        setState(() => _resultActionLoading.remove(key));
      }
    }
  }

  String _friendlyResultActionError(Object error) {
    final text = '$error';
    final lower = text.toLowerCase();
    if (lower.contains('socket') ||
        lower.contains('network') ||
        lower.contains('connection') ||
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        text.contains('离线') ||
        text.contains('不可达') ||
        text.contains('无法连接') ||
        text.contains('连接失败')) {
      return '来源暂时离线或不可达，请检查挂载/网络后重试';
    }
    if (text.contains('不存在') || lower.contains('not found')) {
      return '媒体条目或文件已不可用';
    }
    // Keep the UI short; raw exception stacks never go into conversation history.
    final compact = text
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .replaceFirst(RegExp(r'^StateError:\s*'), '')
        .replaceFirst(RegExp(r'^Bad state:\s*'), '')
        .trim();
    if (compact.length <= 80) return compact;
    return '${compact.substring(0, 77)}…';
  }

  Future<void> _confirmPlan(MediaAgentRun run) async {
    try {
      final service = await ref.read(mediaAgentServiceProvider.future);
      final updated = await service.confirm(run.id);
      if (!mounted) return;
      setState(() {
        _runs = {..._runs, updated.id: updated};
        if (_detailRun?.id == updated.id) _detailRun = updated;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _excludePlanItem(MediaAgentRun run, String mediaId) async {
    try {
      final service = await ref.read(mediaAgentServiceProvider.future);
      final updated = await service.excludeFromPlan(run.id, mediaId);
      if (!mounted) return;
      setState(() {
        _runs = {..._runs, updated.id: updated};
        if (_detailRun?.id == updated.id) _detailRun = updated;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _executePlan(MediaAgentRun run) async {
    try {
      final service = await ref.read(mediaAgentServiceProvider.future);
      final updated = await service.execute(run.id);
      if (!mounted) return;
      setState(() {
        _runs = {..._runs, updated.id: updated};
        if (_detailRun?.id == updated.id) _detailRun = updated;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _cancelPlan(MediaAgentRun run) async {
    try {
      final service = await ref.read(mediaAgentServiceProvider.future);
      final updated = await service.cancel(run.id);
      if (!mounted) return;
      setState(() => _runs = {..._runs, updated.id: updated});
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _undoRun(MediaAgentRun run) async {
    try {
      final service = await ref.read(mediaAgentServiceProvider.future);
      final updated = await service.undo(run.id);
      if (!mounted) return;
      setState(() => _runs = {..._runs, updated.id: updated});
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _handleConversationAction(
    _ConversationAction action,
    AgentConversation conversation,
  ) async {
    final service = ref.read(agentConversationServiceProvider);
    switch (action) {
      case _ConversationAction.rename:
        final value = await _promptRename(conversation);
        if (value != null && value.trim().isNotEmpty) {
          await service.rename(conversation.id, value);
        }
      case _ConversationAction.pin:
        await service.setPinned(conversation.id, pinned: true);
      case _ConversationAction.unpin:
        await service.setPinned(conversation.id, pinned: false);
      case _ConversationAction.archive:
        await service.setArchived(conversation.id, archived: true);
      case _ConversationAction.unarchive:
        await service.setArchived(conversation.id, archived: false);
      case _ConversationAction.delete:
        final confirmed = await _confirmDelete(conversation);
        if (!confirmed) return;
        await service.delete(conversation.id);
        if (_detailRun?.conversationId == conversation.id) {
          _detailRun = null;
        }
    }
    if (!mounted) return;
    await _loadWorkspace(selectLatest: true, showLoading: false);
  }

  Future<String?> _promptRename(AgentConversation conversation) async {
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
    return result;
  }

  Future<bool> _confirmDelete(AgentConversation conversation) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('删除此对话？'),
            content: Text(
              '将移除“${conversation.title}”及其本地对话记录。你的媒体文件、智能合集和已完成的计划不会受影响。',
            ),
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final railVisible = constraints.maxWidth >= 780;
            final drawerInline =
                constraints.maxWidth >= 1120 && _detailRun != null;
            return Row(
              children: [
                if (railVisible) ...[
                  SizedBox(
                    width: constraints.maxWidth >= 1120 ? _railWidth : 232,
                    child: _conversationRail(),
                  ),
                  const VerticalDivider(width: 1, color: FilmlyPalette.divider),
                ],
                Expanded(child: _thread(railVisible: railVisible)),
                if (drawerInline) ...[
                  const VerticalDivider(width: 1, color: FilmlyPalette.divider),
                  SizedBox(
                    width: _drawerWidth,
                    child: _planDetailPanel(_detailRun!),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _conversationRail({bool sheet = false}) {
    final children = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 12, 14),
        child: Row(
          children: [
            const Expanded(
              child: Text(
                '对话列表',
                style: TextStyle(
                  color: FilmlyPalette.textMuted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const Key('agent_new_conversation'),
            onPressed: () async {
              if (sheet) Navigator.of(context).pop();
              await _startNewConversation();
            },
            icon: const Icon(Icons.edit_outlined, size: 16),
            label: const Text('新对话'),
            style: OutlinedButton.styleFrom(
              foregroundColor: FilmlyPalette.textPrimary,
              side: const BorderSide(color: FilmlyPalette.divider),
              padding: const EdgeInsets.symmetric(vertical: 11),
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('agent_toggle_archived'),
            onPressed: () async {
              if (sheet) Navigator.of(context).pop();
              await _toggleArchivedView();
            },
            icon: Icon(
              _showArchived ? Icons.inbox_outlined : Icons.archive_outlined,
              size: 15,
            ),
            label: Text(_showArchived ? '进行中' : '已归档'),
            style: TextButton.styleFrom(
              foregroundColor: FilmlyPalette.textSecondary,
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
          ),
        ),
      ),
    ];

    if (_loading) {
      children.add(
        const Expanded(child: Center(child: FilmlyLoadingIndicator())),
      );
    } else if (_conversations.isEmpty) {
      children.add(
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Align(
              alignment: Alignment.topLeft,
              child: Text(
                _showArchived
                    ? '暂无已归档的对话。'
                    : '你保存的提问与整理计划都会出现在这里。',
                style: const TextStyle(
                  color: FilmlyPalette.textMuted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      children.add(Expanded(child: _conversationList(sheet: sheet)));
    }

    return DecoratedBox(
      decoration: const BoxDecoration(color: FilmlyPalette.card),
      child: Column(children: children),
    );
  }

  Widget _conversationList({required bool sheet}) {
    final items = <Widget>[];
    String? section;
    for (final conversation in _conversations) {
      final nextSection = _sectionFor(conversation);
      if (section != nextSection) {
        section = nextSection;
        items.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 6),
            child: Text(
              nextSection.toUpperCase(),
              style: const TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.0,
              ),
            ),
          ),
        );
      }
      items.add(_conversationRow(conversation, sheet: sheet));
    }
    return ListView(
      key: const Key('agent_conversation_history'),
      padding: const EdgeInsets.only(bottom: 18),
      children: items,
    );
  }

  Widget _conversationRow(
    AgentConversation conversation, {
    required bool sheet,
  }) {
    final active = conversation.id == _activeConversationId;
    final hasPlan = _conversationsWithPlans.contains(conversation.id);
    return InkWell(
      key: Key('agent_conversation_${conversation.id}'),
      onTap: () {
        if (sheet) Navigator.of(context).pop();
        _selectConversation(conversation.id);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        padding: const EdgeInsets.fromLTRB(10, 9, 6, 9),
        decoration: BoxDecoration(
          color: active ? const Color(0xFFEAF1FF) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border(
            left: BorderSide(
              color: active ? const Color(0xFF246BDE) : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            if (hasPlan)
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: Icon(
                  Icons.brightness_1_rounded,
                  size: 7,
                  color: Color(0xFFA85C16),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (conversation.isPinned) ...[
                        const Icon(
                          Icons.push_pin_rounded,
                          size: 12,
                          color: FilmlyPalette.textMuted,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          conversation.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: FilmlyPalette.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (conversation.preview.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      conversation.preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                  const SizedBox(height: 3),
                  Text(
                    _relativeTime(conversation.updatedAt),
                    style: const TextStyle(
                      color: FilmlyPalette.textMuted,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
            PopupMenuButton<_ConversationAction>(
              tooltip: '对话操作',
              icon: const Icon(
                Icons.more_horiz_rounded,
                size: 18,
                color: FilmlyPalette.textMuted,
              ),
              onSelected: (action) =>
                  _handleConversationAction(action, conversation),
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _ConversationAction.rename,
                  child: Text('重命名'),
                ),
                PopupMenuItem(
                  value: conversation.isPinned
                      ? _ConversationAction.unpin
                      : _ConversationAction.pin,
                  child: Text(conversation.isPinned ? '取消置顶' : '置顶'),
                ),
                PopupMenuItem(
                  value: conversation.isArchived
                      ? _ConversationAction.unarchive
                      : _ConversationAction.archive,
                  child: Text(
                    conversation.isArchived ? '取消归档' : '归档',
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: _ConversationAction.delete,
                  child: Text('删除'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _thread({required bool railVisible}) {
    final conversation = _activeConversation;
    return Column(
      children: [
        _threadHeader(conversation, railVisible: railVisible),
        const Divider(height: 1, color: FilmlyPalette.divider),
        Expanded(child: _threadBody()),
        if (_error != null) _errorPanel(),
        _composer(),
      ],
    );
  }

  Widget _threadHeader(
    AgentConversation? conversation, {
    required bool railVisible,
  }) {
    final isMobile = PlatformCapabilities.isMobile;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        isMobile ? 16 : 22,
        isMobile ? 12 : 16,
        isMobile ? 12 : 20,
        12,
      ),
      child: Row(
        children: [
          if (!railVisible) ...[
            FilmlyIconButton(
              icon: Icons.chevron_left_rounded,
              size: 36,
              radius: 18,
              onTap: () => context.canPop() ? context.pop() : context.go('/me'),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: '对话列表',
              onPressed: _openConversationSheet,
              icon: const Icon(Icons.forum_outlined),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  key: const Key('agent_thread_title'),
                  onTap: conversation == null
                      ? null
                      : () async {
                          final value = await _promptRename(conversation);
                          if (value == null || value.trim().isEmpty) return;
                          await ref
                              .read(agentConversationServiceProvider)
                              .rename(conversation.id, value);
                          if (!mounted) return;
                          await _loadWorkspace(
                            preferredConversationId: conversation.id,
                            selectLatest: false,
                            showLoading: false,
                          );
                        },
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            conversation?.title ?? '新对话',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FilmlyPalette.textPrimary,
                              fontSize: 18,
                              letterSpacing: -0.35,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (conversation != null) ...[
                          const SizedBox(width: 6),
                          const Icon(
                            Icons.edit_outlined,
                            size: 14,
                            color: FilmlyPalette.textMuted,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  conversation == null
                      ? '本地草稿 · 发送首条消息后自动保存'
                      : '本地对话 · ${_relativeTime(conversation.updatedAt)}',
                  style: const TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          if (conversation != null)
            PopupMenuButton<_ConversationAction>(
              tooltip: '对话操作',
              onSelected: (action) =>
                  _handleConversationAction(action, conversation),
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _ConversationAction.rename,
                  child: Text('重命名'),
                ),
                PopupMenuItem(
                  value: conversation.isPinned
                      ? _ConversationAction.unpin
                      : _ConversationAction.pin,
                  child: Text(conversation.isPinned ? '取消置顶' : '置顶'),
                ),
                PopupMenuItem(
                  value: conversation.isArchived
                      ? _ConversationAction.unarchive
                      : _ConversationAction.archive,
                  child: Text(
                    conversation.isArchived ? '取消归档' : '归档',
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: _ConversationAction.delete,
                  child: Text('删除'),
                ),
              ],
            ),
          if (isMobile)
            IconButton(
              key: const Key('agent_open_command_palette'),
              tooltip: '搜索影片',
              onPressed: () => MediaCommandPalette.show(context),
              icon: const Icon(
                Icons.search_rounded,
                size: 20,
                color: FilmlyPalette.textSecondary,
              ),
            )
          else
            TextButton.icon(
              key: const Key('agent_open_command_palette'),
              onPressed: () => MediaCommandPalette.show(context),
              icon: const Icon(Icons.search_rounded, size: 17),
              label: const Text('搜索  ⌘K'),
              style: TextButton.styleFrom(
                foregroundColor: FilmlyPalette.textSecondary,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _threadBody() {
    if (_loading) return const Center(child: FilmlyLoadingIndicator());
    if (_messages.isEmpty) return _emptyThread();
    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );
    return ListView.builder(
      controller: _scrollController,
      key: const Key('agent_conversation_thread'),
      padding: EdgeInsets.fromLTRB(hPad, 22, hPad, 20),
      itemCount: _messages.length + (_thinking ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == _messages.length) return _thinkingIndicator();
        return _messageView(_messages[index]);
      },
    );
  }

  Widget _emptyThread() {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    return Align(
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        key: const Key('agent_conversation_empty'),
        padding: EdgeInsets.fromLTRB(hPad, isMobile ? 36 : 54, hPad, 28),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '从你想找的影片或问题开始',
                style: TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 24,
                  letterSpacing: -0.55,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                isMobile
                    ? '通过对话快速找片、分析观影记录或生成安全的影视库整理计划。'
                    : '通过对话获取带上下文的回答或安全的影视库整理计划；快速检索片名或台词可按 ⌘K。',
                style: const TextStyle(
                  color: FilmlyPalette.textSecondary,
                  height: 1.5,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _starterPrompt('分析我的影视库健康度'),
                  _starterPrompt('找出没看过的科幻片'),
                  _starterPrompt('给缺字幕的片子生成计划'),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _starterPrompt(String text) => TextButton(
    onPressed: _thinking ? null : () => _sendMessage(text),
    style: TextButton.styleFrom(
      foregroundColor: FilmlyPalette.textPrimary,
      backgroundColor: FilmlyPalette.card,
      side: const BorderSide(color: FilmlyPalette.divider),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    ),
    child: Text(
      text,
      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
    ),
  );

  Widget _messageView(AgentConversationMessage message) {
    final user = message.role == AgentConversationRole.user;
    final system = message.role == AgentConversationRole.system;
    final latestResponse =
        !user && _messages.isNotEmpty && _messages.last.id == message.id;
    final run = message.planId == null ? null : _runs[message.planId];
    final content = user
        ? message.content
        : normalizeAgentReply(message.content);
    return Align(
      alignment: Alignment.center,
      child: ConstrainedBox(
        key: latestResponse ? const Key('agent_latest_response') : null,
        constraints: const BoxConstraints(maxWidth: 720),
        child: Container(
          key: message.status == AgentConversationMessageStatus.failed
              ? const Key('agent_error_text')
              : Key('agent_message_${message.id}'),
          margin: const EdgeInsets.only(bottom: 24),
          padding: EdgeInsets.only(left: user ? 13 : 0),
          decoration: BoxDecoration(
            border: user
                ? const Border(
                    left: BorderSide(color: Color(0xFF4D4A45), width: 2),
                  )
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                user ? '我' : (system ? 'FILMLY · 提示' : 'FILMLY'),
                style: TextStyle(
                  color: system
                      ? const Color(0xFFA85C16)
                      : FilmlyPalette.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.05,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                content,
                style: TextStyle(
                  color: system
                      ? const Color(0xFF754411)
                      : FilmlyPalette.textPrimary,
                  fontSize: 14,
                  height: 1.55,
                ),
              ),
              if (!user && message.resultItems.isNotEmpty) ...[
                const SizedBox(height: 13),
                _resultList(message),
              ],
              if (message.toolsUsed.isNotEmpty) ...[
                const SizedBox(height: 9),
                Text(
                  '数据来源：${message.toolsUsed.map(_toolLabel).join(' · ')}',
                  style: const TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
              if (run != null) ...[const SizedBox(height: 14), _planCard(run)],
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultList(AgentConversationMessage message) {
    final total = message.resultItems.length;
    final expanded = _expandedResultLists.contains(message.id);
    final visibleCount = expanded || total <= _collapsedResultCount
        ? total
        : _collapsedResultCount;
    final hiddenCount = total - visibleCount;

    return Container(
      key: Key('agent_result_list_${message.id}'),
      decoration: const BoxDecoration(
        border: Border(
          top: BorderSide(color: FilmlyPalette.divider),
          bottom: BorderSide(color: FilmlyPalette.divider),
        ),
      ),
      child: Column(
        children: [
          for (var index = 0; index < visibleCount; index++) ...[
            if (index > 0)
              const Divider(
                height: 1,
                thickness: 1,
                color: FilmlyPalette.divider,
              ),
            _resultRow(message, message.resultItems[index], index),
          ],
          if (total > _collapsedResultCount) ...[
            const Divider(
              height: 1,
              thickness: 1,
              color: FilmlyPalette.divider,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: Key('agent_result_expand_${message.id}'),
                onPressed: () {
                  setState(() {
                    if (expanded) {
                      _expandedResultLists.remove(message.id);
                    } else {
                      _expandedResultLists.add(message.id);
                    }
                  });
                },
                style: TextButton.styleFrom(
                  foregroundColor: FilmlyPalette.accent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 10,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  expanded
                      ? '收起结果列表（共 $total 项）'
                      : '展开其余 $hiddenCount 项（共 $total 项）',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultRow(
    AgentConversationMessage message,
    AgentResultItem item,
    int index,
  ) {
    final playable = item.isPlayable;
    final actionKey = _resultActionKey(message.id, index);
    final loading = _resultActionLoading.contains(actionKey);
    final error = _resultActionErrors[actionKey];
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('agent_result_${message.id}_$index'),
        onTap: loading
            ? null
            : () => _activateResultItem(message, item, index),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: error == null
                      ? const Color(0xFFEAF1FF)
                      : const Color(0xFFFFE9E4),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: loading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        error != null
                            ? Icons.cloud_off_rounded
                            : playable
                            ? Icons.play_arrow_rounded
                            : Icons.movie_outlined,
                        size: 19,
                        color: error != null
                            ? const Color(0xFF9A3D21)
                            : FilmlyPalette.accent,
                      ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FilmlyPalette.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (item.evidence != AgentResultEvidence.info) ...[
                          const SizedBox(width: 7),
                          _resultEvidenceBadge(
                            item.evidence,
                            key: Key(
                              'agent_result_evidence_${message.id}_$index',
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (item.subtitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text.rich(
                        TextSpan(
                          children: [
                            if (item.category.isNotEmpty)
                              TextSpan(
                                text: '${item.category} · ',
                                style: const TextStyle(
                                  color: FilmlyPalette.accent,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            TextSpan(text: item.subtitle),
                          ],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: FilmlyPalette.textMuted,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                    if (error != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        key: Key('agent_result_error_${message.id}_$index'),
                        error,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF9A3D21),
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              if (error != null)
                TextButton(
                  key: Key('agent_result_retry_${message.id}_$index'),
                  onPressed: loading
                      ? null
                      : () => _activateResultItem(message, item, index),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF9A3D21),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    '重试',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              else ...[
                Text(
                  playable ? '播放 ${_formatResultTime(item.startMs!)}' : '查看',
                  style: const TextStyle(
                    color: FilmlyPalette.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: FilmlyPalette.accent,
                  size: 17,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultEvidenceBadge(
    AgentResultEvidence evidence, {
    required Key key,
  }) {
    final colors = switch (evidence) {
      AgentResultEvidence.confirmed => (
        background: const Color(0xFFFFE9DD),
        foreground: const Color(0xFF9B4517),
      ),
      AgentResultEvidence.candidate => (
        background: const Color(0xFFFFF3D6),
        foreground: const Color(0xFF866016),
      ),
      AgentResultEvidence.unavailable => (
        background: const Color(0xFFEDEBE7),
        foreground: FilmlyPalette.textSecondary,
      ),
      AgentResultEvidence.info => (
        background: const Color(0xFFEAF1FF),
        foreground: FilmlyPalette.accent,
      ),
    };
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        evidence.label,
        style: TextStyle(
          color: colors.foreground,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  String _formatResultTime(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    String two(int value) => value.toString().padLeft(2, '0');
    if (duration.inHours > 0) {
      return '${duration.inHours}:'
          '${two(duration.inMinutes.remainder(60))}:'
          '${two(duration.inSeconds.remainder(60))}';
    }
    return '${two(duration.inMinutes)}:'
        '${two(duration.inSeconds.remainder(60))}';
  }

  Widget _thinkingIndicator() => Align(
    key: const Key('agent_thinking_indicator'),
    alignment: Alignment.center,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: const Padding(
        padding: EdgeInsets.only(bottom: 22),
        child: Row(
          children: [
            FilmlyLoadingIndicator(radius: 7),
            SizedBox(width: 9),
            Text(
              '正在检索你的影视库…',
              style: TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _planCard(MediaAgentRun run) {
    final plan = run.plan;
    final hasMatches = plan.preview.isNotEmpty;
    final preview = plan.preview.isNotEmpty ? plan.preview : run.preview;
    return Container(
      key: const Key('agent_plan_panel'),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: FilmlyPalette.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.fact_check_outlined,
                color: Color(0xFF246BDE),
                size: 18,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  plan.title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '共 ${preview.length} 项',
                style: const TextStyle(
                  color: FilmlyPalette.textMuted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _planStatusLabel(run.status),
            style: const TextStyle(
              color: FilmlyPalette.textMuted,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            plan.description,
            style: const TextStyle(
              color: FilmlyPalette.textSecondary,
              fontSize: 12,
            ),
          ),
          if (hasMatches) ...[
            const SizedBox(height: 11),
            DecoratedBox(
              decoration: BoxDecoration(
                color: FilmlyPalette.background,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Column(
                children: preview
                    .take(3)
                    .map(
                      (item) => Padding(
                        padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '${item.title} · ${item.detail}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FilmlyPalette.textSecondary,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    )
                    .toList(growable: false),
              ),
            ),
            if (preview.length > 3 || hasMatches)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: Key('agent_open_plan_detail_${run.id}'),
                  onPressed: () => _openPlanDetail(run),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF246BDE),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                    padding: const EdgeInsets.only(top: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(
                    preview.length > 3
                        ? '查看全部 ${preview.length} 项'
                        : '查看计划详情',
                  ),
                ),
              ),
          ],
          const SizedBox(height: 13),
          _planAction(run, hasMatches: hasMatches),
        ],
      ),
    );
  }

  Widget _planDetailPanel(MediaAgentRun run, {bool sheet = false}) {
    final plan = run.plan;
    final preview = plan.preview.isNotEmpty ? plan.preview : run.preview;
    final hasMatches = preview.isNotEmpty;
    return DecoratedBox(
      key: const Key('agent_plan_detail_drawer'),
      decoration: const BoxDecoration(color: FilmlyPalette.card),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 8, 10),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '计划详情',
                    style: TextStyle(
                      color: FilmlyPalette.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('agent_close_plan_detail'),
                  tooltip: '关闭',
                  onPressed: () {
                    if (sheet) {
                      Navigator.of(context).pop();
                    } else {
                      _closePlanDetail();
                    }
                  },
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              plan.title,
              style: const TextStyle(
                color: FilmlyPalette.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              _planStatusLabel(run.status),
              style: const TextStyle(
                color: FilmlyPalette.textMuted,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text(
              plan.description,
              style: const TextStyle(
                color: FilmlyPalette.textSecondary,
                fontSize: 12,
                height: 1.45,
              ),
            ),
          ),
          const Divider(height: 1, color: FilmlyPalette.divider),
          Expanded(
            child: preview.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(18),
                      child: Text(
                        '该计划暂无受影响的影片条目。',
                        style: TextStyle(
                          color: FilmlyPalette.textMuted,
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
                            : () => context.push(
                                mediaDetailLocation(item.mediaId!),
                              ),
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
                                      style: const TextStyle(
                                        color: FilmlyPalette.textPrimary,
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
                                        style: const TextStyle(
                                          color: FilmlyPalette.textMuted,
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
                                  onPressed: () =>
                                      _excludePlanItem(run, item.mediaId!),
                                  style: TextButton.styleFrom(
                                    foregroundColor: const Color(0xFF9A3D21),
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
          const Divider(height: 1, color: FilmlyPalette.divider),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
            child: _planAction(run, hasMatches: hasMatches),
          ),
        ],
      ),
    );
  }

  Widget _planAction(MediaAgentRun run, {required bool hasMatches}) {
    if (!hasMatches && run.status == MediaAgentRunStatus.planned) {
      return const Text(
        '暂未匹配到本地条目，因此不会执行任何改动。',
        style: TextStyle(color: FilmlyPalette.textMuted, fontSize: 12),
      );
    }
    return switch (run.status) {
      MediaAgentRunStatus.planned => _pendingPlanActions(
        run,
        primaryKey: const Key('agent_confirm_plan_button'),
        primaryLabel: run.operation == MediaAgentOperation.namingDryRun
            ? '复核指纹并确认'
            : '复核并确认',
        primaryIcon: Icons.check_circle_outline_rounded,
        onPrimaryTap: () => _confirmPlan(run),
      ),
      MediaAgentRunStatus.confirmed => _pendingPlanActions(
        run,
        primaryKey: const Key('agent_execute_plan_button'),
        primaryLabel: run.operation == MediaAgentOperation.namingDryRun
            ? '验证 dry-run 日志'
            : '执行计划',
        primaryIcon: run.operation == MediaAgentOperation.namingDryRun
            ? Icons.fact_check_outlined
            : Icons.play_arrow_rounded,
        onPrimaryTap: () => _executePlan(run),
      ),
      MediaAgentRunStatus.succeeded => _completedPlanAction(run),
      MediaAgentRunStatus.partial => _completedPlanAction(run, partial: true),
      MediaAgentRunStatus.cancelled => Text(
        run.result['summary']?.toString() ?? '已取消，未做任何改动。',
        style: const TextStyle(color: FilmlyPalette.textMuted, fontSize: 12),
      ),
      MediaAgentRunStatus.undone => const Text(
        '已撤销',
        style: TextStyle(color: FilmlyPalette.textMuted, fontSize: 12),
      ),
      MediaAgentRunStatus.running => const Row(
        children: [
          FilmlyLoadingIndicator(radius: 7),
          SizedBox(width: 8),
          Text('正在执行…', style: TextStyle(fontSize: 12)),
        ],
      ),
      MediaAgentRunStatus.failed => Text(
        run.error?.isNotEmpty == true ? run.error! : '计划未能完成。',
        style: const TextStyle(color: Color(0xFF9A3D21), fontSize: 12),
      ),
    };
  }

  Widget _pendingPlanActions(
    MediaAgentRun run, {
    required Key primaryKey,
    required String primaryLabel,
    required IconData primaryIcon,
    required VoidCallback onPrimaryTap,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilmlyGlassButton(
          key: primaryKey,
          label: primaryLabel,
          icon: primaryIcon,
          accent: true,
          onTap: onPrimaryTap,
        ),
        FilmlyGlassButton(
          key: const Key('agent_cancel_plan_button'),
          label: '取消计划',
          icon: Icons.close_rounded,
          onTap: () => _cancelPlan(run),
        ),
      ],
    );
  }

  Widget _completedPlanAction(MediaAgentRun run, {bool partial = false}) {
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
                  color: partial
                      ? const Color(0xFFA85C16)
                      : const Color(0xFF26733F),
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
              if (summary.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  summary,
                  style: const TextStyle(
                    color: FilmlyPalette.textMuted,
                    fontSize: 11,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (run.operation.canUndo) ...[
          const SizedBox(width: 12),
          FilmlyGlassButton(
            key: const Key('agent_undo_plan_button'),
            label: '撤销',
            icon: Icons.undo_rounded,
            onTap: () => _undoRun(run),
          ),
        ],
      ],
    );
  }

  Widget _composer() {
    final hPad = FilmlyMetrics.pageHorizontalPadding(
      PlatformCapabilities.isMobile,
    );
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): () {
          if (!_thinking) _sendMessage();
        },
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
          if (!_thinking) _sendMessage();
        },
      },
      child: Container(
        padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 16),
        decoration: const BoxDecoration(color: FilmlyPalette.background),
        child: Align(
          alignment: Alignment.center,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Container(
              constraints: const BoxConstraints(minHeight: 54),
              padding: const EdgeInsets.fromLTRB(13, 6, 8, 6),
              decoration: BoxDecoration(
                color: FilmlyPalette.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: FilmlyPalette.divider),
                boxShadow: FilmlyPalette.cardShadow,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('agent_request_input'),
                      controller: _inputController,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.newline,
                      onSubmitted: (_) => _sendMessage(),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        hintText: '问点关于影视库的问题，或下达整理任务…',
                        hintStyle: TextStyle(color: FilmlyPalette.textMuted),
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 9,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilmlyGlassButton(
                    key: const Key('agent_gemini_plan_button'),
                    label: '发送',
                    icon: Icons.arrow_upward_rounded,
                    accent: true,
                    height: 40,
                    padding: const EdgeInsets.symmetric(horizontal: 13),
                    onTap: _thinking ? null : () => _sendMessage(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _errorPanel() => Container(
    width: double.infinity,
    margin: EdgeInsets.fromLTRB(
      FilmlyMetrics.pageHorizontalPadding(PlatformCapabilities.isMobile),
      0,
      FilmlyMetrics.pageHorizontalPadding(PlatformCapabilities.isMobile),
      8,
    ),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    decoration: BoxDecoration(
      color: const Color(0xFFFFECEB),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      _error!,
      style: const TextStyle(color: Color(0xFF8B1E17), fontSize: 12),
    ),
  );

  void _openConversationSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.78,
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            child: _conversationRail(sheet: true),
          ),
        ),
      ),
    );
  }

  String _sectionFor(AgentConversation conversation) {
    if (_showArchived) return '已归档';
    if (conversation.isPinned) return '置顶';
    final now = DateTime.now();
    final updated = conversation.updatedAt.toLocal();
    if (DateUtils.isSameDay(now, updated)) return '今天';
    if (DateUtils.isSameDay(now.subtract(const Duration(days: 1)), updated)) {
      return '昨天';
    }
    if (now.difference(updated).inDays < 7) return '最近 7 天';
    return '更早';
  }

  String _relativeTime(DateTime value) {
    final delta = DateTime.now().difference(value.toLocal());
    if (delta.inMinutes < 1) return '刚刚更新';
    if (delta.inHours < 1) return '${delta.inMinutes} 分钟前更新';
    if (delta.inDays < 1) return '${delta.inHours} 小时前更新';
    return '${delta.inDays} 天前更新';
  }

  String _planStatusLabel(MediaAgentRunStatus status) => switch (status) {
    MediaAgentRunStatus.planned => '待复核 · 确认后执行',
    MediaAgentRunStatus.confirmed => '已确认 · 等待执行',
    MediaAgentRunStatus.running => '执行中',
    MediaAgentRunStatus.succeeded => '已完成',
    MediaAgentRunStatus.partial => '部分完成 · 请查看异常',
    MediaAgentRunStatus.failed => '执行失败',
    MediaAgentRunStatus.cancelled => '已取消',
    MediaAgentRunStatus.undone => '已撤销',
  };

  String _toolLabel(String tool) => tool.replaceAll('_', ' ');
}

enum _ConversationAction { rename, pin, unpin, archive, unarchive, delete }
