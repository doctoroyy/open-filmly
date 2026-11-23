import 'package:http/http.dart' as http;

import 'anthropic_llm_client.dart';
import 'gemini_llm_client.dart';
import 'llm_client.dart';
import 'llm_provider_presets.dart';
import 'llm_settings.dart';
import 'openai_llm_client.dart';

/// 根据 [LlmSettings] 或指定服务商凭证构建对应的 [LlmClient] 实例。
class LlmClientFactory {
  LlmClientFactory._();

  /// 根据当前激活的服务商构建可用客户端；若未配置或配置不完整则返回 `null`。
  static LlmClient? createActive(
    LlmSettings settings, {
    required http.Client httpClient,
  }) {
    final activeId = settings.activeProviderId.trim();
    if (activeId.isEmpty) return null;
    return createForProvider(
      settings,
      activeId,
      httpClient: httpClient,
    );
  }

  /// 为指定 [providerId] 构建客户端（可选传入未落盘的 [overrideCredential] 用于连接测试）。
  static LlmClient? createForProvider(
    LlmSettings settings,
    String providerId, {
    required http.Client httpClient,
    LlmProviderCredential? overrideCredential,
  }) {
    final id = providerId.trim();
    if (id.isEmpty) return null;

    if (overrideCredential != null) {
      return createFromCredential(
        providerId: id,
        credential: overrideCredential,
        httpClient: httpClient,
      );
    }

    if (!settings.isProviderConfigured(id)) return null;
    final resolved = settings.resolveCredential(id);
    if (resolved == null) return null;

    return createFromCredential(
      providerId: id,
      credential: resolved,
      httpClient: httpClient,
    );
  }

  /// 直接从单组凭证构建客户端；若必填字段缺失则返回 `null`。
  static LlmClient? createFromCredential({
    required String providerId,
    required LlmProviderCredential credential,
    required http.Client httpClient,
  }) {
    final id = providerId.trim();
    if (id.isEmpty) return null;

    final preset = LlmProviderPresets.byIdOrCustom(id);
    final apiKey = credential.apiKey.trim();
    final baseUrl = credential.baseUrl.trim().isNotEmpty
        ? credential.baseUrl.trim()
        : preset.defaultBaseUrl;
    final model = credential.model.trim().isNotEmpty
        ? credential.model.trim()
        : preset.defaultModel;

    if (preset.requiresApiKey && apiKey.isEmpty) return null;
    if (baseUrl.isEmpty || model.isEmpty) return null;

    return switch (preset.kind) {
      LlmProviderKind.gemini => GeminiLlmClient(
        providerId: id,
        apiKey: apiKey,
        baseUrl: baseUrl,
        model: model,
        httpClient: httpClient,
      ),
      LlmProviderKind.openaiCompatible => OpenAiLlmClient(
        providerId: id,
        apiKey: apiKey,
        baseUrl: baseUrl,
        model: model,
        httpClient: httpClient,
        requiresApiKey: preset.requiresApiKey,
      ),
      LlmProviderKind.anthropic => AnthropicLlmClient(
        providerId: id,
        apiKey: apiKey,
        baseUrl: baseUrl,
        model: model,
        httpClient: httpClient,
      ),
    };
  }
}
