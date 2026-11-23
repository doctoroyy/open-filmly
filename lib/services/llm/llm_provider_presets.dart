/// 大模型协议类型分类。
enum LlmProviderKind { gemini, openaiCompatible, anthropic }

/// 内置模型服务商预设定义。
class LlmProviderPreset {
  const LlmProviderPreset({
    required this.id,
    required this.displayName,
    required this.kind,
    required this.defaultBaseUrl,
    required this.defaultModel,
    required this.suggestedModels,
    this.requiresApiKey = true,
  });

  /// 服务商唯一标识（持久化键名）。
  final String id;

  /// 面向用户的服务商展示名称。
  final String displayName;

  /// 底层协议适配器类型。
  final LlmProviderKind kind;

  /// 默认 API 基址。
  final String defaultBaseUrl;

  /// 默认推荐模型名。
  final String defaultModel;

  /// 设置页快捷模型列表。
  final List<String> suggestedModels;

  /// 是否强制要求填写 API Key（Ollama 本地服务为 false）。
  final bool requiresApiKey;
}

/// 全部 11 个内置模型服务商预设目录。
class LlmProviderPresets {
  LlmProviderPresets._();

  static const LlmProviderPreset gemini = LlmProviderPreset(
    id: 'gemini',
    displayName: 'Gemini',
    kind: LlmProviderKind.gemini,
    defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    defaultModel: 'gemini-2.5-flash',
    suggestedModels: [
      'gemini-2.5-flash',
      'gemini-2.5-pro',
      'gemini-2.0-flash',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset openai = LlmProviderPreset(
    id: 'openai',
    displayName: 'OpenAI',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    suggestedModels: [
      'gpt-4o-mini',
      'gpt-4o',
      'gpt-4.1-mini',
      'o4-mini',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset anthropic = LlmProviderPreset(
    id: 'anthropic',
    displayName: 'Anthropic',
    kind: LlmProviderKind.anthropic,
    defaultBaseUrl: 'https://api.anthropic.com',
    defaultModel: 'claude-3-5-haiku-latest',
    suggestedModels: [
      'claude-3-5-haiku-latest',
      'claude-sonnet-4-20250514',
      'claude-3-7-sonnet-latest',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset deepseek = LlmProviderPreset(
    id: 'deepseek',
    displayName: 'DeepSeek',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
    suggestedModels: [
      'deepseek-chat',
      'deepseek-reasoner',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset openrouter = LlmProviderPreset(
    id: 'openrouter',
    displayName: 'OpenRouter',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://openrouter.ai/api/v1',
    defaultModel: 'openai/gpt-4o-mini',
    suggestedModels: [
      'openai/gpt-4o-mini',
      'anthropic/claude-3.5-sonnet',
      'google/gemini-2.5-flash',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset qwen = LlmProviderPreset(
    id: 'qwen',
    displayName: '通义千问',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-plus',
    suggestedModels: [
      'qwen-plus',
      'qwen-turbo',
      'qwen-max',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset moonshot = LlmProviderPreset(
    id: 'moonshot',
    displayName: 'Moonshot',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://api.moonshot.cn/v1',
    defaultModel: 'moonshot-v1-8k',
    suggestedModels: [
      'moonshot-v1-8k',
      'moonshot-v1-32k',
      'kimi-latest',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset zhipu = LlmProviderPreset(
    id: 'zhipu',
    displayName: '智谱',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModel: 'glm-4-flash',
    suggestedModels: [
      'glm-4-flash',
      'glm-4-plus',
      'glm-4-air',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset siliconflow = LlmProviderPreset(
    id: 'siliconflow',
    displayName: '硅基流动',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'https://api.siliconflow.cn/v1',
    defaultModel: 'Qwen/Qwen2.5-72B-Instruct',
    suggestedModels: [
      'Qwen/Qwen2.5-72B-Instruct',
      'deepseek-ai/DeepSeek-V3',
    ],
    requiresApiKey: true,
  );

  static const LlmProviderPreset ollama = LlmProviderPreset(
    id: 'ollama',
    displayName: 'Ollama 本地',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: 'http://localhost:11434/v1',
    defaultModel: 'llama3.2',
    suggestedModels: [
      'llama3.2',
      'qwen2.5:7b',
      'deepseek-r1:8b',
    ],
    requiresApiKey: false,
  );

  static const LlmProviderPreset custom = LlmProviderPreset(
    id: 'custom',
    displayName: '自定义 OpenAI 兼容',
    kind: LlmProviderKind.openaiCompatible,
    defaultBaseUrl: '',
    defaultModel: '',
    suggestedModels: [],
    requiresApiKey: true,
  );

  /// 全部 11 个预设，按产品推荐顺序排列。
  static const List<LlmProviderPreset> all = [
    gemini,
    openai,
    anthropic,
    deepseek,
    openrouter,
    qwen,
    moonshot,
    zhipu,
    siliconflow,
    ollama,
    custom,
  ];

  /// 根据 [id] 查找预设，未找到返回 `null`。
  static LlmProviderPreset? findById(String id) {
    for (final preset in all) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  /// 根据 [id] 查找预设，未匹配时回退至 [custom]。
  static LlmProviderPreset byIdOrCustom(String id) {
    return findById(id) ?? custom;
  }
}
