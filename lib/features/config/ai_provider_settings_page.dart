import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../data/models/app_config.dart';
import '../../providers/data_providers.dart';
import '../../services/llm/llm_client.dart';
import '../../services/llm/llm_client_factory.dart';
import '../../services/llm/llm_provider_presets.dart';
import '../../services/llm/llm_settings.dart';
import '../../services/llm/llm_types.dart';
import '../../widgets/filmly_design.dart';

/// 多 Provider AI 服务配置页（路由 `/config/ai`）。
///
/// 支持切换全部 11 个预设服务商（Gemini、OpenAI、Anthropic、DeepSeek、OpenRouter、
/// 通义千问、Moonshot、智谱、硅基流动、Ollama 本地与自定义 OpenAI 兼容），
/// 提供凭证表单、快捷模型选择、「测试连接」与「保存并设为当前模型」。
class AiProviderSettingsPage extends ConsumerStatefulWidget {
  const AiProviderSettingsPage({super.key, this.initialProviderId});

  /// 可选初始选中的服务商 ID；未传时默认聚焦当前激活服务商。
  final String? initialProviderId;

  @override
  ConsumerState<AiProviderSettingsPage> createState() =>
      _AiProviderSettingsPageState();
}

enum _ConnectionTestPhase { idle, testing, success, failure }

class _AiProviderSettingsPageState
    extends ConsumerState<AiProviderSettingsPage> {
  final _apiKeyController = TextEditingController();
  final _baseUrlController = TextEditingController();
  final _modelController = TextEditingController();

  final _apiKeyFocusNode = FocusNode();
  final _baseUrlFocusNode = FocusNode();
  final _modelFocusNode = FocusNode();

  /// 每个服务商未落盘的表单草稿，切换服务商时保留当前已编辑内容。
  final Map<String, LlmProviderCredential> _drafts = {};

  bool _initialized = false;
  bool _obscureApiKey = true;
  bool _saving = false;
  String _selectedProviderId = LlmProviderPresets.gemini.id;

  _ConnectionTestPhase _testPhase = _ConnectionTestPhase.idle;
  String _testMessage = '';
  int? _testLatencyMs;
  int _testRequestSeq = 0;

  @override
  void dispose() {
    _testRequestSeq++;
    _apiKeyController.dispose();
    _baseUrlController.dispose();
    _modelController.dispose();
    _apiKeyFocusNode.dispose();
    _baseUrlFocusNode.dispose();
    _modelFocusNode.dispose();
    super.dispose();
  }

  void _initFromConfig(AppConfig config) {
    if (_initialized) return;
    final effective = config.effectiveLlmSettings;
    final initialId = widget.initialProviderId?.trim();
    final targetId = (initialId != null && initialId.isNotEmpty)
        ? initialId
        : effective.activeProviderId.trim();
    _selectedProviderId =
        LlmProviderPresets.findById(targetId)?.id ??
        LlmProviderPresets.gemini.id;

    for (final entry in effective.providers.entries) {
      _drafts[entry.key] = entry.value;
    }
    _applyDraftToControllers(_selectedProviderId);
    _initialized = true;
  }

  LlmProviderPreset get _selectedPreset =>
      LlmProviderPresets.byIdOrCustom(_selectedProviderId);

  LlmProviderCredential _currentFormCredential() {
    return LlmProviderCredential(
      apiKey: _apiKeyController.text.trim(),
      baseUrl: _baseUrlController.text.trim(),
      model: _modelController.text.trim(),
    );
  }

  void _commitCurrentDraft() {
    _drafts[_selectedProviderId] = _currentFormCredential();
  }

  void _applyDraftToControllers(String providerId) {
    final preset = LlmProviderPresets.byIdOrCustom(providerId);
    final savedOrDraft = _drafts[providerId];
    _apiKeyController.text = savedOrDraft?.apiKey ?? '';
    _baseUrlController.text =
        (savedOrDraft != null && savedOrDraft.baseUrl.trim().isNotEmpty)
        ? savedOrDraft.baseUrl
        : preset.defaultBaseUrl;
    _modelController.text =
        (savedOrDraft != null && savedOrDraft.model.trim().isNotEmpty)
        ? savedOrDraft.model
        : preset.defaultModel;
  }

  void _selectProvider(String providerId) {
    if (_selectedProviderId == providerId) return;
    _commitCurrentDraft();
    _testRequestSeq++;
    setState(() {
      _selectedProviderId = providerId;
      _obscureApiKey = true;
      _testPhase = _ConnectionTestPhase.idle;
      _testMessage = '';
      _testLatencyMs = null;
      _applyDraftToControllers(providerId);
    });
  }

  void _resetTestFeedback() {
    if (_testPhase != _ConnectionTestPhase.idle || _testMessage.isNotEmpty) {
      setState(() {
        _testPhase = _ConnectionTestPhase.idle;
        _testMessage = '';
        _testLatencyMs = null;
      });
    }
  }

  String? _validateForm(
    LlmProviderPreset preset,
    LlmProviderCredential cred,
  ) {
    if (preset.requiresApiKey && cred.apiKey.trim().isEmpty) {
      return '请先填写 ${preset.displayName} 的 API Key';
    }
    if (cred.baseUrl.trim().isEmpty) {
      return '请先填写 Base URL';
    }
    final parsedUri = Uri.tryParse(cred.baseUrl.trim());
    if (parsedUri == null ||
        !parsedUri.hasScheme ||
        (parsedUri.scheme != 'http' && parsedUri.scheme != 'https') ||
        parsedUri.host.trim().isEmpty) {
      return 'Base URL 格式不正确，请使用 http:// 或 https:// 开头的地址';
    }
    if (cred.model.trim().isEmpty) {
      return '请先填写或选择一个模型名称';
    }
    return null;
  }

  Future<void> _testConnection() async {
    final preset = _selectedPreset;
    final draft = _currentFormCredential();
    _commitCurrentDraft();

    final validationError = _validateForm(preset, draft);
    if (validationError != null) {
      setState(() {
        _testPhase = _ConnectionTestPhase.failure;
        _testMessage = validationError;
        _testLatencyMs = null;
      });
      return;
    }

    final client = LlmClientFactory.createFromCredential(
      providerId: preset.id,
      credential: draft,
      httpClient: ref.read(tmdbHttpClientProvider),
    );
    if (client == null) {
      setState(() {
        _testPhase = _ConnectionTestPhase.failure;
        _testMessage = '无法构建模型客户端，请检查参数配置';
        _testLatencyMs = null;
      });
      return;
    }

    final requestSeq = ++_testRequestSeq;
    setState(() {
      _testPhase = _ConnectionTestPhase.testing;
      _testMessage = '正在连接 ${preset.displayName}…';
      _testLatencyMs = null;
    });

    final stopwatch = Stopwatch()..start();
    try {
      await client.testConnection();
      stopwatch.stop();
      if (!mounted || requestSeq != _testRequestSeq) return;
      final latency = stopwatch.elapsedMilliseconds;
      setState(() {
        _testPhase = _ConnectionTestPhase.success;
        _testLatencyMs = latency;
        _testMessage = '连接成功 · $latency ms';
      });
    } on LlmException catch (error) {
      stopwatch.stop();
      if (!mounted || requestSeq != _testRequestSeq) return;
      setState(() {
        _testPhase = _ConnectionTestPhase.failure;
        _testLatencyMs = null;
        _testMessage = error.message;
      });
    } catch (error) {
      stopwatch.stop();
      if (!mounted || requestSeq != _testRequestSeq) return;
      final safe = LlmHttpSupport.sanitizeErrorText(
        '$error',
        apiKey: draft.apiKey,
      );
      setState(() {
        _testPhase = _ConnectionTestPhase.failure;
        _testLatencyMs = null;
        _testMessage = safe.isEmpty ? '连接失败，请检查网络或配置' : '连接失败：$safe';
      });
    }
  }

  Future<void> _saveAndActivate(AppConfig baseConfig) async {
    final preset = _selectedPreset;
    final draft = _currentFormCredential();
    _commitCurrentDraft();

    final validationError = _validateForm(preset, draft);
    if (validationError != null) {
      setState(() {
        _testPhase = _ConnectionTestPhase.failure;
        _testMessage = validationError;
        _testLatencyMs = null;
      });
      return;
    }

    setState(() => _saving = true);
    try {
      final currentLlm = baseConfig.effectiveLlmSettings;
      final nextLlm = currentLlm.withProviderCredential(
        preset.id,
        draft,
        activate: true,
      );
      final syncedGeminiKey = preset.id == LlmProviderPresets.gemini.id
          ? draft.apiKey
          : baseConfig.geminiApiKey;
      await ref
          .read(configProvider.notifier)
          .save(baseConfig.copyWith(llm: nextLlm, geminiApiKey: syncedGeminiKey));
      if (!mounted) return;
      _showSnack('已保存并切换至 ${preset.displayName}（${draft.model}）');
    } catch (error) {
      if (!mounted) return;
      final safe = LlmHttpSupport.sanitizeErrorText(
        '$error',
        apiKey: draft.apiKey,
      );
      _showSnack('保存失败：$safe');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clearProvider(AppConfig baseConfig) async {
    final preset = _selectedPreset;
    final currentLlm = baseConfig.effectiveLlmSettings;
    final nextProviders = Map<String, LlmProviderCredential>.from(
      currentLlm.providers,
    )..remove(preset.id);

    var nextActive = currentLlm.activeProviderId;
    if (nextActive == preset.id) {
      final fallback = nextProviders.keys.firstWhere(
        (id) => LlmSettings(
          activeProviderId: id,
          providers: nextProviders,
        ).isProviderConfigured(id),
        orElse: () => LlmProviderPresets.gemini.id,
      );
      nextActive = fallback;
    }

    final nextLlm = currentLlm.copyWith(
      activeProviderId: nextActive,
      providers: Map.unmodifiable(nextProviders),
    );
    final syncedGeminiKey = preset.id == LlmProviderPresets.gemini.id
        ? ''
        : baseConfig.geminiApiKey;

    setState(() => _saving = true);
    try {
      await ref
          .read(configProvider.notifier)
          .save(baseConfig.copyWith(llm: nextLlm, geminiApiKey: syncedGeminiKey));
      if (!mounted) return;
      _drafts.remove(preset.id);
      setState(() {
        _applyDraftToControllers(preset.id);
        _testPhase = _ConnectionTestPhase.idle;
        _testMessage = '';
        _testLatencyMs = null;
      });
      _showSnack('已清除 ${preset.displayName} 配置');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final configAsync = ref.watch(configProvider);

    return Scaffold(
      backgroundColor: FilmlyPalette.background,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        bottom: true,
        child: configAsync.when(
          loading: () => const Center(child: FilmlyLoadingIndicator()),
          error: (error, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                '加载 AI 配置失败：$error',
                style: const TextStyle(color: FilmlyPalette.textSecondary),
              ),
            ),
          ),
          data: (config) {
            _initFromConfig(config);
            return _buildBody(context, config);
          },
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, AppConfig config) {
    final isMobile = PlatformCapabilities.isMobile;
    final hPad = FilmlyMetrics.pageHorizontalPadding(isMobile);
    final persistedLlm = config.effectiveLlmSettings;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 760;

        if (isWide) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: Padding(
                padding: EdgeInsets.fromLTRB(hPad, 24, hPad, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(context, isMobile: isMobile),
                    const SizedBox(height: 20),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 268,
                            child: _wideProviderList(persistedLlm),
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: SingleChildScrollView(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              physics: const BouncingScrollPhysics(),
                              child: _formPanel(config, persistedLlm),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        // iOS / 窄屏采用上下流式布局，兼顾横竖屏及键盘弹出避让
        return SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(hPad, isMobile ? 12 : 20, hPad, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(context, isMobile: isMobile),
                  const SizedBox(height: 18),
                  _narrowProviderSelector(persistedLlm),
                  const SizedBox(height: 16),
                  _formPanel(config, persistedLlm),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context, {required bool isMobile}) {
    return FilmlyInlineHeader(
      leading: FilmlyIconButton(
        icon: Icons.chevron_left_rounded,
        size: isMobile ? 38 : 40,
        radius: isMobile ? 19 : 12,
        onTap: () => context.canPop() ? context.pop() : context.go('/config'),
      ),
      title: 'AI 服务',
      subtitle: '配置模型服务商凭证、端点与默认模型，支持即测即用。',
    );
  }

  Widget _wideProviderList(LlmSettings persistedLlm) {
    return FilmlyGlassPanel(
      key: const Key('ai_provider_list'),
      borderRadius: BorderRadius.circular(18),
      color: FilmlyPalette.card,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      child: ListView.separated(
        shrinkWrap: true,
        physics: const BouncingScrollPhysics(),
        itemCount: LlmProviderPresets.all.length,
        separatorBuilder: (_, _) => const SizedBox(height: 2),
        itemBuilder: (context, index) {
          final preset = LlmProviderPresets.all[index];
          final selected = preset.id == _selectedProviderId;
          final isActive =
              persistedLlm.activeProviderId == preset.id &&
              persistedLlm.isProviderConfigured(preset.id);
          final isConfigured = persistedLlm.isProviderConfigured(preset.id);

          return Material(
            color: selected ? FilmlyPalette.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(11),
            child: InkWell(
              key: Key('ai_provider_item_${preset.id}'),
              borderRadius: BorderRadius.circular(11),
              onTap: () => _selectProvider(preset.id),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isActive
                            ? FilmlyPalette.accent
                            : isConfigured
                            ? const Color(0xFF34C759)
                            : FilmlyPalette.surfaceStrong,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            preset.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected
                                  ? FilmlyPalette.accent
                                  : FilmlyPalette.textPrimary,
                              fontSize: 13.5,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            _protocolLabel(preset.kind),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FilmlyPalette.textMuted,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (isActive)
                      _statusPill('当前', active: true)
                    else if (isConfigured)
                      _statusPill('已配置', active: false)
                    else if (!preset.requiresApiKey)
                      _statusPill('本地', active: false, muted: true),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _narrowProviderSelector(LlmSettings persistedLlm) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(left: 4, bottom: 10),
          child: Text(
            '选择模型服务商',
            style: TextStyle(
              color: FilmlyPalette.textMuted,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        FilmlyGlassPanel(
          key: const Key('ai_provider_list'),
          borderRadius: BorderRadius.circular(18),
          color: FilmlyPalette.card,
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in LlmProviderPresets.all)
                _buildNarrowProviderChip(preset, persistedLlm),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNarrowProviderChip(
    LlmProviderPreset preset,
    LlmSettings persistedLlm,
  ) {
    final selected = preset.id == _selectedProviderId;
    final isActive =
        persistedLlm.activeProviderId == preset.id &&
        persistedLlm.isProviderConfigured(preset.id);
    final isConfigured = persistedLlm.isProviderConfigured(preset.id);

    return Material(
      color: selected ? FilmlyPalette.accentSoft : FilmlyPalette.background,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: Key('ai_provider_item_${preset.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => _selectProvider(preset.id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? FilmlyPalette.accent : FilmlyPalette.divider,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isActive || isConfigured) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isActive
                        ? FilmlyPalette.accent
                        : const Color(0xFF34C759),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                preset.displayName,
                style: TextStyle(
                  color: selected
                      ? FilmlyPalette.accent
                      : FilmlyPalette.textPrimary,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              if (isActive) ...[
                const SizedBox(width: 5),
                const Text(
                  '当前',
                  style: TextStyle(
                    color: FilmlyPalette.accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _formPanel(AppConfig baseConfig, LlmSettings persistedLlm) {
    final preset = _selectedPreset;
    final isSaved = persistedLlm.providers.containsKey(preset.id);
    final isConfigured = persistedLlm.isProviderConfigured(preset.id);
    final isActive = persistedLlm.activeProviderId == preset.id && isConfigured;
    final currentModelText = _modelController.text.trim();

    return FilmlyGlassPanel(
      borderRadius: BorderRadius.circular(18),
      color: FilmlyPalette.card,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            preset.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FilmlyPalette.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (isActive)
                          _statusPill('当前激活', active: true)
                        else if (isConfigured)
                          _statusPill('已配置', active: false),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _protocolSubtitle(preset),
                      style: const TextStyle(
                        color: FilmlyPalette.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (isSaved)
                TextButton(
                  key: const Key('ai_provider_clear_button'),
                  onPressed: _saving ? null : () => _clearProvider(baseConfig),
                  style: TextButton.styleFrom(
                    foregroundColor: FilmlyPalette.textMuted,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('清除配置', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          const SizedBox(height: 18),
          if (!preset.requiresApiKey) ...[
            Container(
              key: const Key('ai_provider_no_key_notice'),
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: FilmlyPalette.background,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: FilmlyPalette.divider),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.dns_outlined,
                    size: 16,
                    color: FilmlyPalette.textSecondary,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '本地服务无需 API Key，确保本机或局域网服务已启动即可直接测试连接与保存。',
                      style: TextStyle(
                        color: FilmlyPalette.textSecondary,
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          _formField(
            controller: _apiKeyController,
            focusNode: _apiKeyFocusNode,
            fieldKey: const Key('ai_provider_api_key_input'),
            label: preset.requiresApiKey ? 'API Key' : 'API Key（可选）',
            hint: preset.requiresApiKey ? '输入服务商提供的 API Key' : '本地服务通常留空即可',
            obscure: _obscureApiKey,
            onChanged: (_) {
              _commitCurrentDraft();
              _resetTestFeedback();
            },
            suffixIcon: IconButton(
              key: const Key('ai_provider_toggle_obscure'),
              tooltip: _obscureApiKey ? '显示明文' : '隐藏密钥',
              icon: Icon(
                _obscureApiKey
                    ? Icons.visibility_rounded
                    : Icons.visibility_off_rounded,
                color: FilmlyPalette.textMuted,
                size: 20,
              ),
              onPressed: () => setState(() => _obscureApiKey = !_obscureApiKey),
            ),
          ),
          _formField(
            controller: _baseUrlController,
            focusNode: _baseUrlFocusNode,
            fieldKey: const Key('ai_provider_base_url_input'),
            label: 'Base URL',
            hint: preset.defaultBaseUrl.isNotEmpty
                ? preset.defaultBaseUrl
                : '例如：https://api.example.com/v1',
            labelTrailing:
                preset.defaultBaseUrl.isNotEmpty &&
                    _baseUrlController.text.trim() != preset.defaultBaseUrl
                ? GestureDetector(
                    onTap: () {
                      setState(() {
                        _baseUrlController.text = preset.defaultBaseUrl;
                      });
                      _commitCurrentDraft();
                      _resetTestFeedback();
                    },
                    child: const Text(
                      '恢复默认地址',
                      style: TextStyle(
                        color: FilmlyPalette.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  )
                : null,
            onChanged: (_) {
              _commitCurrentDraft();
              _resetTestFeedback();
            },
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '模型名称',
                style: TextStyle(
                  color: FilmlyPalette.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (preset.suggestedModels.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final suggested in preset.suggestedModels)
                      _ModelQuickChip(
                        key: Key('ai_provider_model_chip_$suggested'),
                        label: suggested,
                        selected: currentModelText == suggested,
                        onTap: () {
                          setState(() {
                            _modelController.text = suggested;
                          });
                          _commitCurrentDraft();
                          _resetTestFeedback();
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              _formInputBox(
                controller: _modelController,
                focusNode: _modelFocusNode,
                fieldKey: const Key('ai_provider_model_input'),
                hint: preset.defaultModel.isNotEmpty
                    ? preset.defaultModel
                    : '输入模型标识，例如 gpt-4o-mini',
                onChanged: (_) {
                  setState(() {});
                  _commitCurrentDraft();
                  _resetTestFeedback();
                },
              ),
            ],
          ),
          if (_testPhase != _ConnectionTestPhase.idle) ...[
            const SizedBox(height: 14),
            _testStatusBanner(),
          ],
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.end,
            children: [
              FilmlyGlassButton(
                key: const Key('ai_provider_test_button'),
                label: _testPhase == _ConnectionTestPhase.testing
                    ? '测试中…'
                    : '测试连接',
                icon: _testPhase == _ConnectionTestPhase.testing
                    ? null
                    : Icons.network_check_rounded,
                leading: _testPhase == _ConnectionTestPhase.testing
                    ? const FilmlyLoadingIndicator(radius: 8)
                    : null,
                onTap: _testPhase == _ConnectionTestPhase.testing || _saving
                    ? null
                    : _testConnection,
              ),
              FilmlyGlassButton(
                key: const Key('ai_provider_save_button'),
                label: _saving ? '保存中…' : '保存并设为当前模型',
                icon: _saving ? null : Icons.check_rounded,
                accent: true,
                leading: _saving
                    ? const FilmlyLoadingIndicator(
                        radius: 8,
                        color: Colors.white,
                      )
                    : null,
                onTap: _saving ? null : () => _saveAndActivate(baseConfig),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'API Key 仅保存在本地应用配置中，请求直连所选服务商，不经过任何第三方中转服务器。',
            style: TextStyle(
              color: FilmlyPalette.textMuted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _testStatusBanner() {
    final (bg, border, fg, icon) = switch (_testPhase) {
      _ConnectionTestPhase.testing => (
        FilmlyPalette.background,
        FilmlyPalette.divider,
        FilmlyPalette.textSecondary,
        null,
      ),
      _ConnectionTestPhase.success => (
        const Color(0xFFF0FAF2),
        const Color(0xFFC8EBD0),
        const Color(0xFF1E7E3E),
        Icons.check_circle_outline_rounded,
      ),
      _ConnectionTestPhase.failure => (
        const Color(0xFFFFF0EE),
        const Color(0xFFF6CFCB),
        const Color(0xFF9A3D21),
        Icons.error_outline_rounded,
      ),
      _ConnectionTestPhase.idle => (
        FilmlyPalette.background,
        FilmlyPalette.divider,
        FilmlyPalette.textSecondary,
        null,
      ),
    };

    return Container(
      key: const Key('ai_provider_test_status'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          if (_testPhase == _ConnectionTestPhase.testing)
            const FilmlyLoadingIndicator(radius: 7)
          else if (icon != null)
            Icon(icon, size: 16, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _testLatencyMs != null &&
                      _testPhase == _ConnectionTestPhase.success
                  ? '连接成功 · $_testLatencyMs ms'
                  : _testMessage,
              style: TextStyle(
                color: fg,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _formField({
    required TextEditingController controller,
    required FocusNode focusNode,
    required Key fieldKey,
    required String label,
    required String hint,
    bool obscure = false,
    Widget? suffixIcon,
    Widget? labelTrailing,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    color: FilmlyPalette.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              ?labelTrailing,
            ],
          ),
          const SizedBox(height: 8),
          _formInputBox(
            controller: controller,
            focusNode: focusNode,
            fieldKey: fieldKey,
            hint: hint,
            obscure: obscure,
            suffixIcon: suffixIcon,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _formInputBox({
    required TextEditingController controller,
    required FocusNode focusNode,
    required Key fieldKey,
    required String hint,
    bool obscure = false,
    Widget? suffixIcon,
    ValueChanged<String>? onChanged,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: FilmlyPalette.background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: FilmlyPalette.divider),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 2),
      child: TextField(
        key: fieldKey,
        controller: controller,
        focusNode: focusNode,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: onChanged,
        style: const TextStyle(
          color: FilmlyPalette.textPrimary,
          fontSize: 14.5,
        ),
        cursorColor: FilmlyPalette.accent,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: const TextStyle(
            color: FilmlyPalette.textMuted,
            fontSize: 13.5,
          ),
          border: InputBorder.none,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          suffixIcon: suffixIcon,
        ),
      ),
    );
  }

  Widget _statusPill(String text, {required bool active, bool muted = false}) {
    final bg = active
        ? FilmlyPalette.accentSoft
        : muted
        ? FilmlyPalette.surface
        : const Color(0x1834C759);
    final fg = active
        ? FilmlyPalette.accent
        : muted
        ? FilmlyPalette.textMuted
        : const Color(0xFF1E7E3E);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(color: fg, fontSize: 10.5, fontWeight: FontWeight.w600),
      ),
    );
  }

  String _protocolLabel(LlmProviderKind kind) => switch (kind) {
    LlmProviderKind.gemini => 'Gemini API',
    LlmProviderKind.openaiCompatible => 'OpenAI 兼容',
    LlmProviderKind.anthropic => 'Anthropic API',
  };

  String _protocolSubtitle(LlmProviderPreset preset) => switch (preset.kind) {
    LlmProviderKind.gemini => 'Google Gemini REST / SSE 流式协议',
    LlmProviderKind.anthropic => 'Anthropic Messages 流式协议',
    LlmProviderKind.openaiCompatible =>
      preset.requiresApiKey
          ? 'OpenAI Chat Completions 兼容协议'
          : '本地 OpenAI 兼容协议（免 Key）',
  };
}

class _ModelQuickChip extends StatelessWidget {
  const _ModelQuickChip({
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
      color: selected ? FilmlyPalette.accentSoft : FilmlyPalette.background,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? FilmlyPalette.accent : FilmlyPalette.divider,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected
                  ? FilmlyPalette.accent
                  : FilmlyPalette.textSecondary,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
