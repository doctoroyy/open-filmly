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
    final t = context.filmly;
    final configAsync = ref.watch(configProvider);

    return Scaffold(
      backgroundColor: t.canvas,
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
                style: TextStyle(color: t.textSecondary),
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
                            child: _wideProviderList(context, persistedLlm),
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: SingleChildScrollView(
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              physics: const BouncingScrollPhysics(),
                              child: _formPanel(context, config, persistedLlm),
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
                  _narrowProviderSelector(context, persistedLlm),
                  const SizedBox(height: 16),
                  _formPanel(context, config, persistedLlm),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _header(BuildContext context, {required bool isMobile}) {
    return FilmlyPageHeader(
      title: 'AI 服务',
      subtitle: '配置模型服务商凭证、端点与默认模型，支持即测即用。',
      onBack: () => context.canPop() ? context.pop() : context.go('/config'),
    );
  }

  Widget _wideProviderList(BuildContext context, LlmSettings persistedLlm) {
    final t = context.filmly;
    return FilmlyCard(
      key: const Key('ai_provider_list'),
      radius: 18,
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
            color: selected ? t.accentSoft : Colors.transparent,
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
                            ? t.accent
                            : isConfigured
                            ? t.success
                            : t.surface3,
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
                              color: selected ? t.accent : t.textPrimary,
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
                            style: TextStyle(
                              color: t.textMuted,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (isActive)
                      _statusPill(context, '当前', active: true)
                    else if (isConfigured)
                      _statusPill(context, '已配置', active: false)
                    else if (!preset.requiresApiKey)
                      _statusPill(context, '本地', active: false, muted: true),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _narrowProviderSelector(
    BuildContext context,
    LlmSettings persistedLlm,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const FilmlySectionHeader(title: '选择模型服务商'),
        FilmlyCard(
          key: const Key('ai_provider_list'),
          radius: 18,
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in LlmProviderPresets.all)
                _buildNarrowProviderChip(context, preset, persistedLlm),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNarrowProviderChip(
    BuildContext context,
    LlmProviderPreset preset,
    LlmSettings persistedLlm,
  ) {
    final t = context.filmly;
    final selected = preset.id == _selectedProviderId;
    final isActive =
        persistedLlm.activeProviderId == preset.id &&
        persistedLlm.isProviderConfigured(preset.id);
    final isConfigured = persistedLlm.isProviderConfigured(preset.id);

    return GestureDetector(
      key: Key('ai_provider_item_${preset.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _selectProvider(preset.id),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? t.primary : t.surface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? t.primary : t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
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
                  color: selected
                      ? (isActive ? t.onPrimary : t.success)
                      : (isActive ? t.accent : t.success),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Text(
              preset.displayName,
              style: TextStyle(
                color: selected ? t.onPrimary : t.textPrimary,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            if (isActive) ...[
              const SizedBox(width: 5),
              Text(
                '当前',
                style: TextStyle(
                  color: selected
                      ? t.onPrimary.withValues(alpha: 0.85)
                      : t.accent,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _formPanel(
    BuildContext context,
    AppConfig baseConfig,
    LlmSettings persistedLlm,
  ) {
    final t = context.filmly;
    final preset = _selectedPreset;
    final isSaved = persistedLlm.providers.containsKey(preset.id);
    final isConfigured = persistedLlm.isProviderConfigured(preset.id);
    final isActive = persistedLlm.activeProviderId == preset.id && isConfigured;
    final currentModelText = _modelController.text.trim();

    return FilmlyCard(
      radius: 18,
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
                            style: TextStyle(
                              color: t.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (isActive)
                          _statusPill(context, '当前激活', active: true)
                        else if (isConfigured)
                          _statusPill(context, '已配置', active: false),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _protocolSubtitle(preset),
                      style: TextStyle(
                        color: t.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (isSaved)
                FilmlyButton(
                  key: const Key('ai_provider_clear_button'),
                  label: '清除配置',
                  variant: FilmlyButtonVariant.ghost,
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  onTap: _saving ? null : () => _clearProvider(baseConfig),
                ),
            ],
          ),
          const SizedBox(height: 18),
          if (!preset.requiresApiKey) ...[
            Container(
              key: const Key('ai_provider_no_key_notice'),
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: t.insetDecoration(radius: 12),
              child: Row(
                children: [
                  Icon(
                    Icons.dns_outlined,
                    size: 16,
                    color: t.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '本地服务无需 API Key，确保本机或局域网服务已启动即可直接测试连接与保存。',
                      style: TextStyle(
                        color: t.textSecondary,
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
            context,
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
                color: t.textMuted,
                size: 20,
              ),
              onPressed: () => setState(() => _obscureApiKey = !_obscureApiKey),
            ),
          ),
          _formField(
            context,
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
                    child: Text(
                      '恢复默认地址',
                      style: TextStyle(
                        color: t.accent,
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
              Text(
                '模型名称',
                style: TextStyle(
                  color: t.textSecondary,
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
                context,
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
            _testStatusBanner(context),
          ],
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.end,
            children: [
              FilmlyButton(
                key: const Key('ai_provider_test_button'),
                label: _testPhase == _ConnectionTestPhase.testing
                    ? '测试中…'
                    : '测试连接',
                variant: FilmlyButtonVariant.secondary,
                icon: _testPhase == _ConnectionTestPhase.testing
                    ? null
                    : Icons.network_check_rounded,
                loading: _testPhase == _ConnectionTestPhase.testing,
                onTap: _testPhase == _ConnectionTestPhase.testing || _saving
                    ? null
                    : _testConnection,
              ),
              FilmlyButton(
                key: const Key('ai_provider_save_button'),
                label: _saving ? '保存中…' : '保存并设为当前模型',
                variant: FilmlyButtonVariant.primary,
                icon: _saving ? null : Icons.check_rounded,
                loading: _saving,
                onTap: _saving ? null : () => _saveAndActivate(baseConfig),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'API Key 仅保存在本地应用配置中，请求直连所选服务商，不经过任何第三方中转服务器。',
            style: TextStyle(
              color: t.textMuted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _testStatusBanner(BuildContext context) {
    final t = context.filmly;
    final (bg, border, fg, icon) = switch (_testPhase) {
      _ConnectionTestPhase.testing => (
        t.surface2,
        t.borderSubtle,
        t.textSecondary,
        null,
      ),
      _ConnectionTestPhase.success => (
        t.successSoft,
        t.success.withValues(alpha: 0.35),
        t.success,
        Icons.check_circle_outline_rounded,
      ),
      _ConnectionTestPhase.failure => (
        t.dangerSoft,
        t.danger.withValues(alpha: 0.35),
        t.danger,
        Icons.error_outline_rounded,
      ),
      _ConnectionTestPhase.idle => (
        t.surface2,
        t.borderSubtle,
        t.textSecondary,
        null,
      ),
    };

    return Container(
      key: const Key('ai_provider_test_status'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: border, width: FilmlyThemeTokens.borderWidth),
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

  Widget _formField(
    BuildContext context, {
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
    final t = context.filmly;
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
                  style: TextStyle(
                    color: t.textSecondary,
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
            context,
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

  Widget _formInputBox(
    BuildContext context, {
    required TextEditingController controller,
    required FocusNode focusNode,
    required Key fieldKey,
    required String hint,
    bool obscure = false,
    Widget? suffixIcon,
    ValueChanged<String>? onChanged,
  }) {
    final t = context.filmly;
    return Container(
      decoration: t.insetDecoration(radius: 12),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 2),
      child: TextField(
        key: fieldKey,
        controller: controller,
        focusNode: focusNode,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        onChanged: onChanged,
        style: TextStyle(
          color: t.textPrimary,
          fontSize: 14.5,
        ),
        cursorColor: t.accent,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(
            color: t.textMuted,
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

  Widget _statusPill(
    BuildContext context,
    String text, {
    required bool active,
    bool muted = false,
  }) {
    final t = context.filmly;
    final bg = active
        ? t.accentSoft
        : muted
        ? t.surface2
        : t.successSoft;
    final fg = active
        ? t.accent
        : muted
        ? t.textMuted
        : t.success;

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
    final t = context.filmly;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? t.accentSoft : t.surface2,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? t.accent.withValues(alpha: 0.45)
                : t.borderSubtle,
            width: FilmlyThemeTokens.borderWidth,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? t.accent : t.textSecondary,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
