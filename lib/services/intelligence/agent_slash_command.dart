/// Filmly Agent 支持的斜杠命令类型。
enum AgentSlashCommandType {
  find,
  audit,
  recommend,
  rename,
  memory,
  clear;

  String get command => '/$name';
}

/// 斜杠命令元信息，用于命令面板提示与核心解析。
class AgentSlashCommandSpec {
  const AgentSlashCommandSpec({
    required this.type,
    required this.command,
    required this.title,
    required this.description,
    required this.usage,
    this.argumentHint = '',
  });

  final AgentSlashCommandType type;
  final String command;
  final String title;
  final String description;
  final String usage;
  final String argumentHint;
}

/// 解析后的斜杠命令调用。
class ParsedSlashCommand {
  const ParsedSlashCommand({
    required this.spec,
    required this.argument,
    required this.rawInput,
  });

  final AgentSlashCommandSpec spec;
  final String argument;
  final String rawInput;

  AgentSlashCommandType get type => spec.type;
}

/// 斜杠命令注册表与解析器。
class AgentSlashCommands {
  const AgentSlashCommands._();

  static const List<AgentSlashCommandSpec> all = [
    AgentSlashCommandSpec(
      type: AgentSlashCommandType.find,
      command: '/find',
      title: '找片与场景',
      description: '按关键词、类型或对白检索本地媒体库',
      usage: '/find <关键词>',
      argumentHint: '例如：科幻、诺兰、2024',
    ),
    AgentSlashCommandSpec(
      type: AgentSlashCommandType.audit,
      command: '/audit',
      title: '媒体库体检',
      description: '只读检查元数据、重复文件、字幕与低画质问题',
      usage: '/audit',
    ),
    AgentSlashCommandSpec(
      type: AgentSlashCommandType.recommend,
      command: '/recommend',
      title: '观影推荐',
      description: '结合观看记录与评分推荐值得看的影片',
      usage: '/recommend [偏好]',
      argumentHint: '可选：科幻、轻松、未观看',
    ),
    AgentSlashCommandSpec(
      type: AgentSlashCommandType.rename,
      command: '/rename',
      title: '命名规范整理',
      description: '生成文件名规范化审批计划（dry-run，不直接改盘）',
      usage: '/rename [影片名]',
      argumentHint: '可选：指定影片或剧集标题',
    ),
    AgentSlashCommandSpec(
      type: AgentSlashCommandType.memory,
      command: '/memory',
      title: '观看记忆',
      description: '回顾最近观看记录、常看类型与继续播放列表',
      usage: '/memory',
    ),
    AgentSlashCommandSpec(
      type: AgentSlashCommandType.clear,
      command: '/clear',
      title: '新对话',
      description: '清空当前上下文并开启一段新会话',
      usage: '/clear',
    ),
  ];

  /// 解析用户输入是否为斜杠命令；若不匹配已注册命令则返回 null。
  static ParsedSlashCommand? parse(String input) {
    final trimmed = input.trim();
    if (!trimmed.startsWith('/')) return null;

    final match = RegExp(r'^/([a-zA-Z0-9_-]+)(?:\s+([\s\S]*))?$').firstMatch(
      trimmed,
    );
    if (match == null) return null;

    final name = match.group(1)!.toLowerCase();
    final argument = (match.group(2) ?? '').trim();

    for (final spec in all) {
      if (spec.type.name == name) {
        return ParsedSlashCommand(
          spec: spec,
          argument: argument,
          rawInput: trimmed,
        );
      }
    }
    return null;
  }

  /// 根据当前输入框文本过滤匹配的斜杠命令，供 UI 弹出补全浮层。
  /// 当输入不是以 `/` 开头或已经包含空格（进入参数输入阶段）时返回空列表。
  static List<AgentSlashCommandSpec> matchSuggestions(String input) {
    final trimmedLeft = input.trimLeft();
    if (!trimmedLeft.startsWith('/')) return const [];
    if (trimmedLeft.contains(' ') || trimmedLeft.contains('\n')) {
      return const [];
    }
    final prefix = trimmedLeft.toLowerCase();
    return all
        .where((spec) => spec.command.startsWith(prefix))
        .toList(growable: false);
  }
}
