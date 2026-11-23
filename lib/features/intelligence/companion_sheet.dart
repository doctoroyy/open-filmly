import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/intelligence_providers.dart';
import '../../services/intelligence/media_context_service.dart';
import '../../services/llm/llm_client.dart';
import '../../services/llm/llm_types.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';
import '../purchase/ai_pro_paywall.dart';
import 'widgets/agent_markdown_view.dart';

/// 播放器内防剧透 AI 伴看面板。
///
/// 接入 [proEntitlementProvider] 门控，未解锁时引导打开 [AiProPaywallSheet]；
/// 已解锁后支持区分模型配置状态、加载态与网络/鉴权异常，并提供直达 `/config/ai` 的修复入口。
class CompanionSheet extends ConsumerStatefulWidget {
  const CompanionSheet({
    super.key,
    required this.assetId,
    required this.positionMs,
    required this.title,
    this.onJumpTo,
  });

  final String assetId;
  final int positionMs;
  final String title;
  final Future<void> Function(int positionMs)? onJumpTo;

  @override
  ConsumerState<CompanionSheet> createState() => _CompanionSheetState();
}

class _CompanionSheetState extends ConsumerState<CompanionSheet> {
  final _controller = TextEditingController();
  CompanionResponse? _response;
  bool _loading = false;
  String? _errorMessage;
  LlmErrorKind? _errorKind;
  String _lastQuestion = '';

  static const _starters = <String>[
    '他是谁？',
    '前面发生了什么？',
    '这里为什么这样说？',
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _openAiSettings() {
    final router = GoRouter.maybeOf(context);
    Navigator.of(context).pop();
    router?.push('/config/ai');
  }

  Future<void> _ask([String? override]) async {
    final question = (override ?? _controller.text).trim();
    if (question.isEmpty || _loading) return;
    if (override != null) _controller.text = override;
    _lastQuestion = question;

    setState(() {
      _loading = true;
      _errorMessage = null;
      _errorKind = null;
    });

    try {
      final response = await ref
          .read(mediaContextServiceProvider)
          .answer(
            assetId: widget.assetId,
            question: question,
            positionMs: widget.positionMs,
          );
      if (mounted) {
        setState(() => _response = response);
      }
    } on LlmException catch (error) {
      if (mounted) {
        setState(() {
          _errorMessage = error.message;
          _errorKind = error.kind;
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _errorMessage = '连接模型服务超时，请检查网络或代理设置后重试。';
          _errorKind = LlmErrorKind.timeout;
        });
      }
    } on SocketException {
      if (mounted) {
        setState(() {
          _errorMessage = '网络不可达，无法连接到模型服务，请检查网络后重试。';
          _errorKind = LlmErrorKind.network;
        });
      }
    } catch (error) {
      if (mounted) {
        final safe = LlmHttpSupport.sanitizeErrorText('$error');
        final lower = safe.toLowerCase();
        final isMissingKey =
            lower.contains('api key') ||
            lower.contains('not configured') ||
            lower.contains('未配置');
        setState(() {
          _errorKind = isMissingKey
              ? LlmErrorKind.notConfigured
              : LlmErrorKind.unknown;
          _errorMessage = isMissingKey
              ? '尚未配置可用的 AI 服务 Key，请前往 AI 设置完成配置。'
              : (safe.isEmpty ? '伴看回答生成失败，请稍后重试。' : '生成失败：$safe');
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entitlement = ref.watch(proEntitlementProvider);
    final aiAccess = ref.watch(aiAccessProvider);
    final t = context.filmly;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Container(
      decoration: BoxDecoration(
        color: t.surface1,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(
          top: BorderSide(
            color: t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(18, 12, 18, 18 + bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: t.surface3,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Text(
                'AI Companion · ${widget.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '仅基于当前播放进度之前的内容回答，严防剧透 · ${_format(widget.positionMs)}',
                style: TextStyle(
                  color: t.textMuted,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 14),
              if (!entitlement.isUnlocked)
                _buildProGateCard(context, t)
              else ...[
                if (aiAccess == AiAccess.notConfigured)
                  _buildNotConfiguredBanner(t),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final starter in _starters)
                      FilmlyChip(
                        label: starter,
                        onTap: _loading ? null : () => _ask(starter),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  decoration: t.insetDecoration(radius: 14),
                  padding: const EdgeInsets.only(left: 12, right: 4),
                  child: TextField(
                    key: const Key('companion_question_input'),
                    controller: _controller,
                    autofocus: true,
                    onSubmitted: (_) => _ask(),
                    cursorColor: t.accent,
                    style: TextStyle(
                      color: t.textPrimary,
                      fontSize: 14.5,
                    ),
                    decoration: InputDecoration(
                      hintText: '他是谁？前面发生了什么？',
                      hintStyle: TextStyle(
                        color: t.textMuted,
                        fontSize: 13.5,
                      ),
                      border: InputBorder.none,
                      suffixIcon: IconButton(
                        key: const Key('companion_send_button'),
                        onPressed: _loading ? null : _ask,
                        icon: _loading
                            ? const FilmlyLoadingIndicator(radius: 8)
                            : Icon(
                                Icons.arrow_upward_rounded,
                                color: t.accent,
                              ),
                      ),
                    ),
                  ),
                ),
                if (_loading) ...[
                  const SizedBox(height: 12),
                  Row(
                    key: const Key('companion_loading_indicator'),
                    children: [
                      const FilmlyLoadingIndicator(radius: 7),
                      const SizedBox(width: 8),
                      Text(
                        '正在结合已看过的情节与字幕思考…',
                        style: TextStyle(
                          color: t.textMuted,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ],
                if (_errorMessage != null) ...[
                  const SizedBox(height: 12),
                  _buildErrorBanner(t),
                ],
                if (_response != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: t.insetDecoration(radius: 14),
                    child: AgentMarkdownView(
                      data: _response!.text,
                      selectable: true,
                    ),
                  ),
                  if (_response!.citations.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      '可回看依据',
                      style: TextStyle(
                        color: t.textMuted,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final citation in _response!.citations)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.play_circle_outline_rounded,
                          color: t.accent,
                        ),
                        title: Text(
                          citation.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: t.textPrimary,
                            fontSize: 13,
                          ),
                        ),
                        subtitle: Text(
                          _format(citation.startMs),
                          style: TextStyle(
                            color: t.textMuted,
                            fontSize: 11.5,
                          ),
                        ),
                        onTap: widget.onJumpTo == null
                            ? null
                            : () async {
                                await widget.onJumpTo!(citation.startMs);
                                if (context.mounted) Navigator.of(context).pop();
                              },
                      ),
                  ],
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProGateCard(BuildContext context, FilmlyThemeTokens t) {
    return FilmlyCard(
      key: const Key('companion_pro_gate'),
      radius: 16,
      glowAccent: true,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.auto_awesome_outlined,
                color: t.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '解锁 Filmly AI Pro 伴看',
                  style: TextStyle(
                    color: t.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '一次性买断即可在播放中随时提问剧情脉络与人物关系，严格屏蔽未观看片段，不剧透。',
            style: TextStyle(
              color: t.textSecondary,
              fontSize: 13,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 14),
          FilmlyButton(
            key: const Key('companion_unlock_pro_button'),
            label: '解锁 AI Pro',
            variant: FilmlyButtonVariant.accent,
            expanded: true,
            onTap: () => AiProPaywallSheet.show(context),
          ),
        ],
      ),
    );
  }

  Widget _buildNotConfiguredBanner(FilmlyThemeTokens t) {
    return Container(
      key: const Key('companion_not_configured_banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: t.insetDecoration(radius: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '尚未配置模型服务，当前使用本地字幕摘录回答',
              style: TextStyle(
                color: t.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            key: const Key('companion_open_ai_settings'),
            onPressed: _openAiSettings,
            style: TextButton.styleFrom(
              foregroundColor: t.accent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '去配置',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(FilmlyThemeTokens t) {
    final needsSettings =
        _errorKind == LlmErrorKind.auth ||
        _errorKind == LlmErrorKind.notConfigured;

    return Container(
      key: const Key('companion_error_card'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: t.dangerSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: t.danger.withValues(alpha: 0.35),
          width: FilmlyThemeTokens.borderWidth,
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: t.danger,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _errorMessage!,
              style: TextStyle(
                color: t.danger,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (needsSettings)
            TextButton(
              key: const Key('companion_error_settings_button'),
              onPressed: _openAiSettings,
              style: TextButton.styleFrom(
                foregroundColor: t.accent,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '前往设置',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            )
          else if (_lastQuestion.isNotEmpty)
            TextButton(
              key: const Key('companion_error_retry_button'),
              onPressed: () => _ask(_lastQuestion),
              style: TextButton.styleFrom(
                foregroundColor: t.accent,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '重试',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }

  String _format(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(duration.inHours)}:${two(duration.inMinutes.remainder(60))}:${two(duration.inSeconds.remainder(60))}';
  }
}
