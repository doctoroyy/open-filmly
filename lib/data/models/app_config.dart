import '../../services/llm/llm_provider_presets.dart';
import '../../services/llm/llm_settings.dart';
import 'resource_source.dart';

/// Persisted application configuration, serialized as JSON under the
/// `app_config` config key. [fromJson] accepts both the new field names and the
/// Electron-era aliases so an exported old config can be imported as-is.

class AppConfig {
  const AppConfig({
    this.smbHost = '',
    this.smbUsername = 'guest',
    this.smbPassword = '',
    this.smbDomain = '',
    this.smbShare = '',
    this.selectedFolders = const [],
    this.tmdbApiKey = '',
    this.tmdbApiBaseUrl = '',
    this.tmdbImageBaseUrl = '',
    this.geminiApiKey = '',
    this.llm = const LlmSettings(),
    this.aiExecutionMode = 'local',
    this.aiWorkerPath = '',
    this.aiModelDirectory = '',
    this.aiModel = 'tiny',
    this.aiTargetLanguage = 'zh-CN',
    this.aiAllowRemoteText = false,
    this.aiIndexDirectory = '',
    this.aiRemoteProvider = '',
    this.aiRemoteEndpoint = '',
    this.aiMemoryEnabled = true,
    this.autoScanOnStartup = true,
    this.webdavUrl = '',
    this.webdavUsername = '',
    this.webdavPassword = '',
    this.embyUrl = '',
    this.embyUsername = '',
    this.embyPassword = '',
    this.resourceSources = const [],
    this.themeMode = 'dark',
  });

  final String smbHost;
  final String smbUsername;
  final String smbPassword;
  final String smbDomain;
  final String smbShare;
  final List<String> selectedFolders;
  final String tmdbApiKey;
  final String tmdbApiBaseUrl;
  final String tmdbImageBaseUrl;
  final String geminiApiKey;
  /// 多模型服务商配置；旧版仅配置 [geminiApiKey] 时会在读取与解析时自动迁移到此字段。
  final LlmSettings llm;
  final String aiExecutionMode;
  final String aiWorkerPath;
  final String aiModelDirectory;
  final String aiModel;
  final String aiTargetLanguage;
  final bool aiAllowRemoteText;
  final String aiIndexDirectory;
  final String aiRemoteProvider;
  final String aiRemoteEndpoint;
  final bool aiMemoryEnabled;
  final bool autoScanOnStartup;
  final String webdavUrl;
  final String webdavUsername;
  final String webdavPassword;
  final String embyUrl;
  final String embyUsername;
  final String embyPassword;
  final List<ResourceSource> resourceSources;

  /// 外观主题偏好：'dark'（默认暗夜影院）、'light'（暖纸浅色）或 'system'（跟随系统）。
  final String themeMode;

  /// 获取生效的多模型配置；若 [llm] 尚未写入任何服务商且旧 [geminiApiKey] 非空，则自动兼容迁移。
  LlmSettings get effectiveLlmSettings {
    if (llm.providers.isNotEmpty || llm.hasAnyConfiguredProvider) {
      return llm;
    }
    final legacyKey = geminiApiKey.trim();
    if (legacyKey.isEmpty) return llm;
    return LlmSettings(
      activeProviderId: LlmProviderPresets.gemini.id,
      providers: {
        LlmProviderPresets.gemini.id: LlmProviderCredential(
          apiKey: legacyKey,
          baseUrl: LlmProviderPresets.gemini.defaultBaseUrl,
          model: LlmProviderPresets.gemini.defaultModel,
        ),
      },
    );
  }

  factory AppConfig.fromJson(Map<String, dynamic> json) {
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = json[k];
        if (v is String && v.isNotEmpty) return v;
      }
      return '';
    }

    final folders = json['selectedFolders'];
    final autoScan = json['autoScanOnStartup'];
    final rawSources = json['resourceSources'];
    final sources = rawSources is List
        ? rawSources
              .whereType<Map>()
              .map(
                (value) =>
                    ResourceSource.fromJson(Map<String, dynamic>.from(value)),
              )
              .toList(growable: false)
        : <ResourceSource>[];
    final migratedSources = [...sources];
    if (migratedSources.isEmpty) {
      final webdav = pick(['webdavUrl', 'webdavHost']);
      if (webdav.isNotEmpty) {
        migratedSources.add(
          ResourceSource(
            id: 'legacy-webdav',
            name: '我的 WebDAV',
            type: ResourceSourceType.webdav,
            endpoint: webdav,
            username: pick(['webdavUsername']),
            password: pick(['webdavPassword']),
          ),
        );
      }
      final smb = pick(['smbHost', 'host', 'ip']);
      if (smb.isNotEmpty) {
        migratedSources.add(
          ResourceSource(
            id: 'legacy-smb',
            name: '我的 SMB',
            type: ResourceSourceType.smb,
            endpoint: smb,
            port: '445',
            username: pick(['smbUsername', 'username']),
            password: pick(['smbPassword', 'password']),
            domain: pick(['smbDomain', 'domain']),
            path: pick(['smbShare', 'sharePath', 'share']),
          ),
        );
      }
    }
    final legacyGeminiKey = pick(['geminiApiKey', 'geminiApi']);
    final rawLlm = json['llm'];
    var parsedLlm = rawLlm is Map
        ? LlmSettings.fromJson(Map<String, dynamic>.from(rawLlm))
        : const LlmSettings();
    // 若新版 llm 为空/未配置且旧版 geminiApiKey 非空，自动迁移生成 Gemini 凭证并激活
    if (!parsedLlm.hasAnyConfiguredProvider &&
        parsedLlm.providers.isEmpty &&
        legacyGeminiKey.trim().isNotEmpty) {
      parsedLlm = LlmSettings(
        activeProviderId: LlmProviderPresets.gemini.id,
        providers: {
          LlmProviderPresets.gemini.id: LlmProviderCredential(
            apiKey: legacyGeminiKey.trim(),
            baseUrl: LlmProviderPresets.gemini.defaultBaseUrl,
            model: LlmProviderPresets.gemini.defaultModel,
          ),
        },
      );
    }
    return AppConfig(
      smbHost: pick(['smbHost', 'host', 'ip']),
      smbUsername: pick(['smbUsername', 'username']).isEmpty
          ? 'guest'
          : pick(['smbUsername', 'username']),
      smbPassword: pick(['smbPassword', 'password']),
      smbDomain: pick(['smbDomain', 'domain']),
      smbShare: pick(['smbShare', 'sharePath', 'share']),
      selectedFolders: folders is List
          ? folders.map((e) => e.toString()).toList(growable: false)
          : const [],
      tmdbApiKey: pick(['tmdbApiKey', 'tmdbApi']),
      tmdbApiBaseUrl: pick(['tmdbApiBaseUrl']),
      tmdbImageBaseUrl: pick(['tmdbImageBaseUrl']),
      geminiApiKey: legacyGeminiKey,
      llm: parsedLlm,
      aiExecutionMode: pick(['aiExecutionMode']).isEmpty
          ? 'local'
          : pick(['aiExecutionMode']),
      aiWorkerPath: pick(['aiWorkerPath']),
      aiModelDirectory: pick(['aiModelDirectory']),
      aiModel: pick(['aiModel']).isEmpty ? 'tiny' : pick(['aiModel']),
      aiTargetLanguage: pick(['aiTargetLanguage']).isEmpty
          ? 'zh-CN'
          : pick(['aiTargetLanguage']),
      aiAllowRemoteText: json['aiAllowRemoteText'] is bool
          ? json['aiAllowRemoteText'] as bool
          : false,
      aiIndexDirectory: pick(['aiIndexDirectory']),
      aiRemoteProvider: pick(['aiRemoteProvider']),
      aiRemoteEndpoint: pick(['aiRemoteEndpoint']),
      aiMemoryEnabled: json['aiMemoryEnabled'] is bool
          ? json['aiMemoryEnabled'] as bool
          : true,
      autoScanOnStartup: autoScan is bool ? autoScan : true,
      webdavUrl: pick(['webdavUrl', 'webdavHost']),
      webdavUsername: pick(['webdavUsername']),
      webdavPassword: pick(['webdavPassword']),
      embyUrl: pick(['embyUrl', 'embyHost']),
      embyUsername: pick(['embyUsername']),
      embyPassword: pick(['embyPassword']),
      resourceSources: migratedSources,
      themeMode: pick(['themeMode']).isEmpty ? 'dark' : pick(['themeMode']),
    );
  }

  Map<String, dynamic> toJson() => {
    'smbHost': smbHost,
    'smbUsername': smbUsername,
    'smbPassword': smbPassword,
    'smbDomain': smbDomain,
    'smbShare': smbShare,
    'selectedFolders': selectedFolders,
    'tmdbApiKey': tmdbApiKey,
    'tmdbApiBaseUrl': tmdbApiBaseUrl,
    'tmdbImageBaseUrl': tmdbImageBaseUrl,
    'geminiApiKey': geminiApiKey,
    'llm': llm.toJson(),
    'aiExecutionMode': aiExecutionMode,
    'aiWorkerPath': aiWorkerPath,
    'aiModelDirectory': aiModelDirectory,
    'aiModel': aiModel,
    'aiTargetLanguage': aiTargetLanguage,
    'aiAllowRemoteText': aiAllowRemoteText,
    'aiIndexDirectory': aiIndexDirectory,
    'aiRemoteProvider': aiRemoteProvider,
    'aiRemoteEndpoint': aiRemoteEndpoint,
    'aiMemoryEnabled': aiMemoryEnabled,
    'autoScanOnStartup': autoScanOnStartup,
    'webdavUrl': webdavUrl,
    'webdavUsername': webdavUsername,
    'webdavPassword': webdavPassword,
    'embyUrl': embyUrl,
    'embyUsername': embyUsername,
    'embyPassword': embyPassword,
    'resourceSources': resourceSources
        .map((source) => source.toJson())
        .toList(),
    'themeMode': themeMode,
  };

  AppConfig copyWith({
    String? smbHost,
    String? smbUsername,
    String? smbPassword,
    String? smbDomain,
    String? smbShare,
    List<String>? selectedFolders,
    String? tmdbApiKey,
    String? tmdbApiBaseUrl,
    String? tmdbImageBaseUrl,
    String? geminiApiKey,
    LlmSettings? llm,
    String? aiExecutionMode,
    String? aiWorkerPath,
    String? aiModelDirectory,
    String? aiModel,
    String? aiTargetLanguage,
    bool? aiAllowRemoteText,
    String? aiIndexDirectory,
    String? aiRemoteProvider,
    String? aiRemoteEndpoint,
    bool? aiMemoryEnabled,
    bool? autoScanOnStartup,
    String? webdavUrl,
    String? webdavUsername,
    String? webdavPassword,
    String? embyUrl,
    String? embyUsername,
    String? embyPassword,
    List<ResourceSource>? resourceSources,
    String? themeMode,
  }) {
    return AppConfig(
      smbHost: smbHost ?? this.smbHost,
      smbUsername: smbUsername ?? this.smbUsername,
      smbPassword: smbPassword ?? this.smbPassword,
      smbDomain: smbDomain ?? this.smbDomain,
      smbShare: smbShare ?? this.smbShare,
      selectedFolders: selectedFolders ?? this.selectedFolders,
      tmdbApiKey: tmdbApiKey ?? this.tmdbApiKey,
      tmdbApiBaseUrl: tmdbApiBaseUrl ?? this.tmdbApiBaseUrl,
      tmdbImageBaseUrl: tmdbImageBaseUrl ?? this.tmdbImageBaseUrl,
      geminiApiKey: geminiApiKey ?? this.geminiApiKey,
      llm: llm ?? this.llm,
      aiExecutionMode: aiExecutionMode ?? this.aiExecutionMode,
      aiWorkerPath: aiWorkerPath ?? this.aiWorkerPath,
      aiModelDirectory: aiModelDirectory ?? this.aiModelDirectory,
      aiModel: aiModel ?? this.aiModel,
      aiTargetLanguage: aiTargetLanguage ?? this.aiTargetLanguage,
      aiAllowRemoteText: aiAllowRemoteText ?? this.aiAllowRemoteText,
      aiIndexDirectory: aiIndexDirectory ?? this.aiIndexDirectory,
      aiRemoteProvider: aiRemoteProvider ?? this.aiRemoteProvider,
      aiRemoteEndpoint: aiRemoteEndpoint ?? this.aiRemoteEndpoint,
      aiMemoryEnabled: aiMemoryEnabled ?? this.aiMemoryEnabled,
      autoScanOnStartup: autoScanOnStartup ?? this.autoScanOnStartup,
      webdavUrl: webdavUrl ?? this.webdavUrl,
      webdavUsername: webdavUsername ?? this.webdavUsername,
      webdavPassword: webdavPassword ?? this.webdavPassword,
      embyUrl: embyUrl ?? this.embyUrl,
      embyUsername: embyUsername ?? this.embyUsername,
      embyPassword: embyPassword ?? this.embyPassword,
      resourceSources: resourceSources ?? this.resourceSources,
      themeMode: themeMode ?? this.themeMode,
    );
  }
}
