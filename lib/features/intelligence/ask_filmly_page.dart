import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/open_player.dart';
import '../../core/platform/platform_capabilities.dart';
import '../../core/router/app_router.dart';
import '../../features/player/player_page.dart';
import '../../providers/intelligence_providers.dart';
import '../../services/intelligence/semantic_search_service.dart';
import '../../services/llm/llm_client.dart';
import '../../services/llm/llm_types.dart';
import '../../services/purchase/pro_entitlement_service.dart';
import '../../widgets/filmly_design.dart';
import '../purchase/ai_pro_paywall.dart';

/// 「问 Filmly」自然语言对白与场景语义检索页。
///
/// 接入 [proEntitlementProvider] 门控：未解锁时展示引导解锁卡片；
/// 已解锁后支持区分未配置 Key 与网络异常，并提供前往 `/config/ai` 或一键重试操作。
class AskFilmlyPage extends ConsumerStatefulWidget {
  const AskFilmlyPage({super.key, this.initialQuery});

  final String? initialQuery;

  @override
  ConsumerState<AskFilmlyPage> createState() => _AskFilmlyPageState();
}

class _AskFilmlyPageState extends ConsumerState<AskFilmlyPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  String _query = '';

  @override
  void initState() {
    super.initState();
    final initialQuery = widget.initialQuery?.trim() ?? '';
    if (initialQuery.isNotEmpty) {
      _controller.text = initialQuery;
      _query = initialQuery;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(proEntitlementProvider).isUnlocked) {
        _focusNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _pushLocation(String location) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push(location);
    }
  }

  void _goHomeOrPop() {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      if (router.canPop()) {
        router.pop();
      } else {
        router.go('/');
      }
      return;
    }
    Navigator.of(context).maybePop();
  }

  Future<void> _openResult(AskFilmlyResult result) async {
    if (result.isScene && result.uri != null) {
      await openPlayer(
        context,
        PlayerArgs(
          uri: result.uri!,
          title: result.title,
          mediaId: result.mediaId,
          startAt: Duration(milliseconds: result.startMs!),
        ),
      );
      return;
    }
    final mediaId = result.mediaId;
    if (mediaId != null && mounted) {
      _pushLocation(mediaDetailLocation(mediaId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final entitlement = ref.watch(proEntitlementProvider);
    final aiAccess = ref.watch(aiAccessProvider);
    final query = _query.trim();
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final results = (!entitlement.isUnlocked || query.isEmpty)
        ? const AsyncData<List<AskFilmlyResult>>([])
        : ref.watch(askFilmlyProvider(query));

    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, isMobile ? 14 : 28, hPad, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      FilmlyIconButton(
                        icon: Icons.chevron_left_rounded,
                        onTap: _goHomeOrPop,
                      ),
                      const SizedBox(width: 14),
                      Text(
                        '问 Filmly',
                        style: TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: isMobile ? 24 : 28,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '描述一个场景、对白、人物或主题，直接跳到影片中的对应时刻。',
                    style: TextStyle(
                      color: FilmlyPalette.textMuted,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (!entitlement.isUnlocked)
                    Expanded(child: _proGateView(context))
                  else ...[
                    if (aiAccess == AiAccess.notConfigured) ...[
                      _notConfiguredHint(),
                      const SizedBox(height: 12),
                    ],
                    Container(
                      decoration: BoxDecoration(
                        color: FilmlyPalette.card,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: FilmlyPalette.divider),
                        boxShadow: FilmlyPalette.cardShadow,
                      ),
                      child: TextField(
                        key: const Key('ask_filmly_search_input'),
                        controller: _controller,
                        focusNode: _focusNode,
                        onChanged: (value) => setState(() => _query = value),
                        onSubmitted: (_) => setState(() {}),
                        style: const TextStyle(
                          color: FilmlyPalette.textPrimary,
                          fontSize: 16,
                        ),
                        decoration: const InputDecoration(
                          hintText: '例如：找所有雨夜等待、纽约夜景或关于时间的对白',
                          prefixIcon: Icon(
                            Icons.auto_awesome_rounded,
                            color: FilmlyPalette.accent,
                          ),
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 14,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Expanded(child: _results(results, query)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _proGateView(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: FilmlyGlassPanel(
          key: const Key('ask_filmly_pro_gate'),
          borderRadius: BorderRadius.circular(20),
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.auto_awesome_outlined,
                    size: 20,
                    color: FilmlyPalette.accent,
                  ),
                  SizedBox(width: 8),
                  Text(
                    '解锁 Filmly AI Pro',
                    style: TextStyle(
                      color: FilmlyPalette.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                '一次性买断即可启用自然语言场景检索、跨库对白精准定位与全套 Filmly Agent 工具。',
                style: TextStyle(
                  color: FilmlyPalette.textSecondary,
                  fontSize: 13.5,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 18),
              FilmlyGlassButton(
                key: const Key('ask_filmly_unlock_pro_button'),
                label: '解锁 AI Pro',
                accent: true,
                onTap: () => AiProPaywallSheet.show(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _notConfiguredHint() {
    return Container(
      key: const Key('ask_filmly_not_configured_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: FilmlyPalette.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: FilmlyPalette.divider),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              '尚未配置 AI 模型，当前使用本地语义索引检索；配置模型可启用更深入的自然语言理解。',
              style: TextStyle(
                color: FilmlyPalette.textSecondary,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ),
          const SizedBox(width: 10),
          TextButton(
            key: const Key('ask_filmly_open_ai_settings'),
            onPressed: () => _pushLocation('/config/ai'),
            style: TextButton.styleFrom(
              foregroundColor: FilmlyPalette.accent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text(
              '前往设置',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _results(AsyncValue<List<AskFilmlyResult>> results, String query) {
    return results.when(
      loading: () => const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilmlyLoadingIndicator(),
            SizedBox(height: 12),
            Text(
              '正在检索影视库与字幕索引…',
              style: TextStyle(color: FilmlyPalette.textMuted, fontSize: 13),
            ),
          ],
        ),
      ),
      error: (error, _) => _errorStateView(error, query),
      data: (items) {
        if (query.isEmpty) {
          return ListView(
            children: [
              const SizedBox(height: 28),
              const Text(
                '输入自然语言开始搜索你的影视库',
                textAlign: TextAlign.center,
                style: TextStyle(color: FilmlyPalette.textMuted),
              ),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final example in const [
                    '雨夜 长安',
                    '宫崎骏',
                    '关于时间的对白',
                    '赛博朋克但不沉重',
                  ])
                    ActionChip(
                      label: Text(example),
                      backgroundColor: FilmlyPalette.card,
                      side: const BorderSide(color: FilmlyPalette.divider),
                      onPressed: () => setState(() {
                        _controller.text = example;
                        _query = example;
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 22),
              Center(
                child: TextButton.icon(
                  onPressed: () => _pushLocation('/intelligence'),
                  icon: const Icon(Icons.hub_outlined, size: 16),
                  label: const Text('还没有字幕结果？先建立媒体智能引擎索引'),
                ),
              ),
            ],
          );
        }
        if (items.isEmpty) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '暂时没有找到匹配内容',
                  style: TextStyle(color: FilmlyPalette.textSecondary),
                ),
                const SizedBox(height: 10),
                TextButton(
                  onPressed: () => _pushLocation('/intelligence'),
                  child: const Text('去索引本地字幕旁车'),
                ),
              ],
            ),
          );
        }
        return ListView.separated(
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) => _resultTile(items[index]),
        );
      },
    );
  }

  Widget _errorStateView(Object error, String query) {
    var title = '搜索失败';
    var message = LlmHttpSupport.sanitizeErrorText('$error');
    var needsConfig = false;

    if (error is LlmException) {
      message = error.message;
      needsConfig =
          error.kind == LlmErrorKind.auth ||
          error.kind == LlmErrorKind.notConfigured;
      title = needsConfig ? '模型配置无效或未填写' : '模型服务暂不可用';
    } else if (error is TimeoutException) {
      title = '请求超时';
      message = '连接超时，请检查网络或代理设置后重试。';
    } else if (error is SocketException) {
      title = '网络连接异常';
      message = '无法连接到网络或模型服务，请检查网络后重试。';
    } else {
      final lower = message.toLowerCase();
      if (lower.contains('api key') ||
          lower.contains('not configured') ||
          lower.contains('未配置')) {
        title = '尚未配置 AI 服务';
        message = '请先在 AI 服务设置中填写有效的凭证或连接本地服务。';
        needsConfig = true;
      } else if (message.isEmpty) {
        message = '检索发生异常，请稍后重试。';
      }
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: FilmlyGlassPanel(
          key: const Key('ask_filmly_error_card'),
          borderRadius: BorderRadius.circular(18),
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                size: 28,
                color: Color(0xFF9A3D21),
              ),
              const SizedBox(height: 10),
              Text(
                title,
                style: const TextStyle(
                  color: FilmlyPalette.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: FilmlyPalette.textSecondary,
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (needsConfig)
                    FilmlyGlassButton(
                      key: const Key('ask_filmly_error_settings_button'),
                      label: '前往 AI 设置',
                      accent: true,
                      onTap: () => _pushLocation('/config/ai'),
                    ),
                  FilmlyGlassButton(
                    key: const Key('ask_filmly_error_retry_button'),
                    label: '重试',
                    accent: !needsConfig,
                    onTap: () => ref.invalidate(askFilmlyProvider(query)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultTile(AskFilmlyResult result) {
    final timestamp = result.startMs == null
        ? ''
        : _formatTimestamp(Duration(milliseconds: result.startMs!));
    return InkWell(
      onTap: () => _openResult(result),
      borderRadius: BorderRadius.circular(16),
      child: FilmlyGlassPanel(
        borderRadius: BorderRadius.circular(16),
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(
              result.isScene
                  ? Icons.play_circle_outline_rounded
                  : Icons.movie_outlined,
              color: FilmlyPalette.accent,
              size: 30,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  if (result.snippet.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(
                        result.snippet,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      [
                        result.reason,
                        if (timestamp.isNotEmpty) timestamp,
                      ].join(' · '),
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (result.isScene) const Icon(Icons.chevron_right_rounded),
          ],
        ),
      ),
    );
  }

  String _formatTimestamp(Duration value) {
    String two(int number) => number.toString().padLeft(2, '0');
    return '${two(value.inHours)}:${two(value.inMinutes.remainder(60))}:${two(value.inSeconds.remainder(60))}';
  }
}
