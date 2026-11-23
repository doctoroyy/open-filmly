import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/platform/platform_capabilities.dart';
import '../../../services/intelligence/agent_slash_command.dart';
import '../../../widgets/filmly_design.dart';
import 'agent_slash_menu.dart';

/// 底部统一悬浮 Composer（参考 Claude / ChatGPT / opencode 极简输入栏）：
/// - 输入 `/` 自动在上方弹出轻量斜杠命令面板；
/// - 底部内置克制的模式微标（点击快速前往 AI 服务配置页）；
/// - 运行中将发送按钮切换为「停止生成」按钮；
/// - 桌面端支持 `Enter` 发送、`Shift+Enter` 换行、`Esc` 停止生成，并兼容 `Cmd/Ctrl+Enter` 发送；
/// - iOS 适配底部安全区与键盘弹起空间压缩。
class AgentComposer extends StatefulWidget {
  const AgentComposer({
    super.key,
    required this.controller,
    required this.isRunning,
    required this.hasApiKey,
    required this.modeLabel,
    required this.onSend,
    required this.onStop,
    required this.onTapModeBadge,
    this.onClearSession,
  });

  final TextEditingController controller;
  final bool isRunning;
  final bool hasApiKey;
  final String modeLabel;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;
  final VoidCallback onTapModeBadge;
  final VoidCallback? onClearSession;

  @override
  State<AgentComposer> createState() => _AgentComposerState();
}

class _AgentComposerState extends State<AgentComposer> {
  late final FocusNode _inputFocusNode;
  List<AgentSlashCommandSpec> _slashMatches = const [];
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    _inputFocusNode = FocusNode(onKeyEvent: _handleInputKeyEvent);
    widget.controller.addListener(_onTextChanged);
    _syncFromController();
  }

  @override
  void didUpdateWidget(covariant AgentComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
      _syncFromController();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _inputFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (widget.isRunning) {
        widget.onStop();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // 输入法组词选词期间不拦截 Enter，避免打断中文输入确认候选词
    final composing = widget.controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;

    final keyboard = HardwareKeyboard.instance;
    final isCmdOrCtrl = keyboard.isMetaPressed || keyboard.isControlPressed;
    if (isCmdOrCtrl) {
      _handleSubmit();
      return KeyEventResult.handled;
    }

    if (!PlatformCapabilities.isMobile) {
      // 桌面端：Shift+Enter 插入换行，纯 Enter 直接发送
      if (keyboard.isShiftPressed) {
        _insertNewline();
        return KeyEventResult.handled;
      }
      if (keyboard.isAltPressed) {
        return KeyEventResult.ignored;
      }
      _handleSubmit();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _insertNewline() {
    final value = widget.controller.value;
    final text = value.text;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final nextText = text.replaceRange(start, end, '\n');
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + 1),
    );
  }

  void _onTextChanged() {
    _syncFromController();
  }

  void _syncFromController() {
    final text = widget.controller.text;
    final nextHasText = text.trim().isNotEmpty;
    final nextMatches = AgentSlashCommands.matchSuggestions(text);
    if (nextHasText != _hasText ||
        nextMatches.length != _slashMatches.length ||
        !_sameCommands(nextMatches, _slashMatches)) {
      if (mounted) {
        setState(() {
          _hasText = nextHasText;
          _slashMatches = nextMatches;
        });
      }
    }
  }

  bool _sameCommands(
    List<AgentSlashCommandSpec> a,
    List<AgentSlashCommandSpec> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].command != b[i].command) return false;
    }
    return true;
  }

  void _handleSubmit() {
    if (widget.isRunning) return;
    final text = widget.controller.text.trim();
    if (text.isEmpty) return;
    if (text == '/clear' && widget.onClearSession != null) {
      widget.controller.clear();
      widget.onClearSession!();
      return;
    }
    widget.controller.clear();
    widget.onSend(text);
  }

  void _handleSelectSlash(AgentSlashCommandSpec item) {
    if (item.type == AgentSlashCommandType.clear &&
        widget.onClearSession != null) {
      widget.controller.clear();
      widget.onClearSession!();
      return;
    }
    if (shouldSendSlashImmediately(item.type)) {
      widget.controller.clear();
      widget.onSend(item.command);
      return;
    }
    final fill = '${item.command} ';
    widget.controller.value = TextEditingValue(
      text: fill,
      selection: TextSelection.collapsed(offset: fill.length),
    );
    _inputFocusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final compactHeight = MediaQuery.sizeOf(context).height < 480;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.enter, meta: true):
            _handleSubmit,
        const SingleActivator(LogicalKeyboardKey.enter, control: true):
            _handleSubmit,
      },
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            hPad,
            compactHeight ? 4 : 8,
            hPad,
            isMobile ? (compactHeight ? 6 : 10) : 16,
          ),
          child: Align(
            alignment: Alignment.center,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_slashMatches.isNotEmpty && !widget.isRunning)
                    AgentSlashMenu(
                      commands: _slashMatches,
                      onSelect: _handleSelectSlash,
                    ),
                  Container(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      compactHeight ? 6 : 10,
                      10,
                      compactHeight ? 6 : 8,
                    ),
                    decoration: BoxDecoration(
                      color: FilmlyPalette.card,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: FilmlyPalette.divider),
                      boxShadow: FilmlyPalette.cardShadow,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextField(
                          key: const Key('agent_request_input'),
                          controller: widget.controller,
                          focusNode: _inputFocusNode,
                          minLines: 1,
                          maxLines: compactHeight ? 3 : 5,
                          textInputAction: isMobile
                              ? TextInputAction.send
                              : TextInputAction.newline,
                          onSubmitted: (_) => _handleSubmit(),
                          style: const TextStyle(
                            color: FilmlyPalette.textPrimary,
                            fontSize: 14.5,
                            height: 1.45,
                          ),
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            isDense: true,
                            hintText: '输入问题，或键入 / 使用快捷指令…',
                            hintStyle: TextStyle(
                              color: FilmlyPalette.textMuted,
                              fontSize: 14,
                            ),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 4,
                            ),
                          ),
                        ),
                        SizedBox(height: compactHeight ? 4 : 8),
                        Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: _ModeBadge(
                                  hasApiKey: widget.hasApiKey,
                                  modeLabel: widget.modeLabel,
                                  onTap: widget.onTapModeBadge,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (!isMobile && !widget.isRunning)
                              const Padding(
                                padding: EdgeInsets.only(right: 10),
                                child: Text(
                                  'Enter 发送 · Shift+Enter 换行',
                                  style: TextStyle(
                                    color: FilmlyPalette.textMuted,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            if (widget.isRunning)
                              _ActionCircleButton(
                                key: const Key('agent_stop_button'),
                                tooltip: '停止生成 (Esc)',
                                background: FilmlyPalette.primary,
                                foreground: Colors.white,
                                icon: Icons.stop_rounded,
                                onTap: widget.onStop,
                              )
                            else
                              _ActionCircleButton(
                                key: const Key('agent_gemini_plan_button'),
                                tooltip: '发送',
                                background: _hasText
                                    ? FilmlyPalette.accent
                                    : FilmlyPalette.surface,
                                foreground: _hasText
                                    ? Colors.white
                                    : FilmlyPalette.textMuted,
                                icon: Icons.arrow_upward_rounded,
                                onTap: _hasText ? _handleSubmit : null,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ModeBadge extends StatelessWidget {
  const _ModeBadge({
    required this.hasApiKey,
    required this.modeLabel,
    required this.onTap,
  });

  final bool hasApiKey;
  final String modeLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = hasApiKey ? '模型已就绪' : '离线规则 · 配置 AI';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('agent_mode_badge'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: FilmlyPalette.background,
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
                  color: hasApiKey
                      ? const Color(0xFF34C759)
                      : FilmlyPalette.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: FilmlyPalette.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionCircleButton extends StatelessWidget {
  const _ActionCircleButton({
    super.key,
    required this.tooltip,
    required this.background,
    required this.foreground,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final Color background;
  final Color foreground;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(17),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: background,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 18, color: foreground),
        ),
      ),
    );
  }
}
