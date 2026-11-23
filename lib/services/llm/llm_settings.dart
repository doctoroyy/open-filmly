import 'package:flutter/foundation.dart';

import 'llm_provider_presets.dart';

/// 单个模型服务商的接入凭证与端点设置。
class LlmProviderCredential {
  const LlmProviderCredential({
    this.apiKey = '',
    this.baseUrl = '',
    this.model = '',
  });

  /// API 密钥（本地无鉴权服务如 Ollama 可为空）。
  final String apiKey;

  /// 服务基址（留空时由预设默认值兜底）。
  final String baseUrl;

  /// 模型名称（留空时由预设默认模型兜底）。
  final String model;

  /// 从 JSON Map 反序列化凭证。
  factory LlmProviderCredential.fromJson(Map<String, dynamic> json) {
    return LlmProviderCredential(
      apiKey: json['apiKey']?.toString() ?? '',
      baseUrl: json['baseUrl']?.toString() ?? '',
      model: json['model']?.toString() ?? '',
    );
  }

  /// 序列化为 JSON Map。
  Map<String, dynamic> toJson() => {
    'apiKey': apiKey,
    'baseUrl': baseUrl,
    'model': model,
  };

  /// 返回修改部分字段后的新副本。
  LlmProviderCredential copyWith({
    String? apiKey,
    String? baseUrl,
    String? model,
  }) {
    return LlmProviderCredential(
      apiKey: apiKey ?? this.apiKey,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LlmProviderCredential &&
          runtimeType == other.runtimeType &&
          apiKey == other.apiKey &&
          baseUrl == other.baseUrl &&
          model == other.model;

  @override
  int get hashCode => Object.hash(apiKey, baseUrl, model);
}

/// 多模型全局持久化配置，记录当前激活服务商及各服务商凭证映射。
class LlmSettings {
  const LlmSettings({
    this.activeProviderId = 'gemini',
    this.providers = const {},
  });

  /// 当前激活的 Provider ID。
  final String activeProviderId;

  /// 按 Provider ID 存储的凭证配置表。
  final Map<String, LlmProviderCredential> providers;

  /// 返回当前激活服务商保存的凭证（未保存过则返回 `null`）。
  LlmProviderCredential? get activeCredential {
    final id = activeProviderId.trim();
    if (id.isEmpty) return null;
    return providers[id];
  }

  /// 当前激活服务商是否已满足可用配置条件。
  bool get hasActiveProviderConfigured => isProviderConfigured(activeProviderId);

  /// 任意预设服务商是否已完成可用配置。
  bool get hasAnyConfiguredProvider {
    for (final id in providers.keys) {
      if (isProviderConfigured(id)) return true;
    }
    return false;
  }

  /// 返回所有已完成配置的 Provider ID 列表（按预设顺序优先排列）。
  List<String> get configuredProviderIds {
    final result = <String>[];
    for (final preset in LlmProviderPresets.all) {
      if (isProviderConfigured(preset.id)) {
        result.add(preset.id);
      }
    }
    for (final id in providers.keys) {
      if (!result.contains(id) && isProviderConfigured(id)) {
        result.add(id);
      }
    }
    return result;
  }

  /// 解析指定 Provider 生效的凭证（将空白 baseUrl / model 用预设默认值补全）。
  LlmProviderCredential? resolveCredential(String providerId) {
    final cred = providers[providerId];
    if (cred == null) return null;
    final preset = LlmProviderPresets.findById(providerId);
    final resolvedBaseUrl = cred.baseUrl.trim().isNotEmpty
        ? cred.baseUrl.trim()
        : (preset?.defaultBaseUrl ?? '');
    final resolvedModel = cred.model.trim().isNotEmpty
        ? cred.model.trim()
        : (preset?.defaultModel ?? '');
    return LlmProviderCredential(
      apiKey: cred.apiKey.trim(),
      baseUrl: resolvedBaseUrl,
      model: resolvedModel,
    );
  }

  /// 判断指定 Provider 是否已配置可用。
  /// 当服务商无需 API Key（如 Ollama）时，已保存的 baseUrl 与 model 均非空即算已配置。
  bool isProviderConfigured(String providerId) {
    final cred = providers[providerId];
    if (cred == null) return false;

    final preset = LlmProviderPresets.findById(providerId);
    final requiresKey = preset?.requiresApiKey ?? true;

    if (!requiresKey) {
      return cred.baseUrl.trim().isNotEmpty && cred.model.trim().isNotEmpty;
    }

    if (cred.apiKey.trim().isEmpty) return false;
    final effective = resolveCredential(providerId);
    if (effective == null) return false;
    return effective.baseUrl.isNotEmpty && effective.model.isNotEmpty;
  }

  /// 从 JSON 反序列化设置，遇到非标准类型时安全降级。
  factory LlmSettings.fromJson(Map<String, dynamic> json) {
    final rawActive = json['activeProviderId']?.toString().trim() ?? '';
    final rawProviders = json['providers'];
    final parsed = <String, LlmProviderCredential>{};
    if (rawProviders is Map) {
      rawProviders.forEach((key, value) {
        if (value is Map) {
          parsed[key.toString()] = LlmProviderCredential.fromJson(
            Map<String, dynamic>.from(value),
          );
        }
      });
    }
    return LlmSettings(
      activeProviderId: rawActive.isEmpty ? 'gemini' : rawActive,
      providers: Map.unmodifiable(parsed),
    );
  }

  /// 序列化为 JSON Map。
  Map<String, dynamic> toJson() => {
    'activeProviderId': activeProviderId,
    'providers': providers.map((key, value) => MapEntry(key, value.toJson())),
  };

  /// 更新或写入指定服务商凭证，并可选将其设为当前激活服务商。
  LlmSettings withProviderCredential(
    String providerId,
    LlmProviderCredential credential, {
    bool activate = false,
  }) {
    final nextProviders = Map<String, LlmProviderCredential>.from(providers)
      ..[providerId] = credential;
    return copyWith(
      activeProviderId: activate ? providerId : activeProviderId,
      providers: Map.unmodifiable(nextProviders),
    );
  }

  /// 返回修改指定字段后的新设置对象。
  LlmSettings copyWith({
    String? activeProviderId,
    Map<String, LlmProviderCredential>? providers,
  }) {
    return LlmSettings(
      activeProviderId: activeProviderId ?? this.activeProviderId,
      providers: providers ?? this.providers,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LlmSettings &&
          runtimeType == other.runtimeType &&
          activeProviderId == other.activeProviderId &&
          mapEquals(providers, other.providers);

  @override
  int get hashCode =>
      Object.hash(activeProviderId, Object.hashAllUnordered(providers.entries));
}
