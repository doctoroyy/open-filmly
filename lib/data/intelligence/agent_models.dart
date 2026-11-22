import 'dart:convert';

enum MediaAgentOperation {
  batchSubtitles,
  findDuplicates,
  inspectLowQuality,
  smartCollection,
  rematchMetadata,
  rebuildIntelligenceIndex,
  listUnwatched,
  customFilter,
  libraryReport,
  /// Review-only naming proposals with fingerprints and a staged journal.
  /// Write/rename stays disabled until a rollback algorithm ships.
  namingDryRun;

  static MediaAgentOperation fromName(String value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => values.first,
  );

  String get label => switch (this) {
    MediaAgentOperation.batchSubtitles => '批量生成字幕',
    MediaAgentOperation.findDuplicates => '查找重复媒体',
    MediaAgentOperation.inspectLowQuality => '检查低画质文件',
    MediaAgentOperation.smartCollection => '建立智能合集',
    MediaAgentOperation.rematchMetadata => '修正元数据匹配',
    MediaAgentOperation.rebuildIntelligenceIndex => '修复 AI 索引',
    MediaAgentOperation.listUnwatched => '列出长期未观看内容',
    MediaAgentOperation.customFilter => '条件组合筛选报告',
    MediaAgentOperation.libraryReport => '影视库全盘统计与健康度分析',
    MediaAgentOperation.namingDryRun => '命名规范 dry-run',
  };

  bool get isReadOnly => switch (this) {
    MediaAgentOperation.findDuplicates ||
    MediaAgentOperation.inspectLowQuality ||
    MediaAgentOperation.listUnwatched ||
    MediaAgentOperation.customFilter ||
    MediaAgentOperation.libraryReport ||
    MediaAgentOperation.namingDryRun => true,
    MediaAgentOperation.batchSubtitles ||
    MediaAgentOperation.smartCollection ||
    MediaAgentOperation.rematchMetadata ||
    MediaAgentOperation.rebuildIntelligenceIndex => false,
  };

  bool get canUndo => this == MediaAgentOperation.smartCollection;

  /// Plans that allow excluding individual preview rows before confirmation.
  bool get supportsPreviewExclusion =>
      this == MediaAgentOperation.namingDryRun ||
      this == MediaAgentOperation.smartCollection ||
      this == MediaAgentOperation.batchSubtitles;
}

enum MediaAgentRunStatus {
  planned,
  confirmed,
  running,
  succeeded,
  partial,
  failed,
  cancelled,
  undone;

  static MediaAgentRunStatus fromName(String value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => MediaAgentRunStatus.planned,
  );
}

class AgentPreviewItem {
  const AgentPreviewItem({
    required this.title,
    required this.detail,
    this.mediaId,
    this.path,
  });

  final String title;
  final String detail;
  final String? mediaId;
  final String? path;

  Map<String, dynamic> toJson() => {
    'title': title,
    'detail': detail,
    if (mediaId != null) 'mediaId': mediaId,
    if (path != null) 'path': path,
  };

  factory AgentPreviewItem.fromJson(Map<String, dynamic> json) =>
      AgentPreviewItem(
        title: json['title']?.toString() ?? '',
        detail: json['detail']?.toString() ?? '',
        mediaId: json['mediaId']?.toString(),
        path: json['path']?.toString(),
      );
}

class MediaAgentPlan {
  const MediaAgentPlan({
    required this.id,
    required this.operation,
    required this.title,
    required this.description,
    required this.preview,
    this.parameters = const {},
    required this.createdAt,
  });

  final String id;
  final MediaAgentOperation operation;
  final String title;
  final String description;
  final List<AgentPreviewItem> preview;
  final Map<String, dynamic> parameters;
  final DateTime createdAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'operation': operation.name,
    'title': title,
    'description': description,
    'preview': preview.map((item) => item.toJson()).toList(),
    'parameters': parameters,
    'createdAt': createdAt.toIso8601String(),
  };

  factory MediaAgentPlan.fromJson(Map<String, dynamic> json) {
    final rawPreview = json['preview'];
    final rawParameters = json['parameters'];
    return MediaAgentPlan(
      id: json['id']?.toString() ?? '',
      operation: MediaAgentOperation.fromName(
        json['operation']?.toString() ?? '',
      ),
      title: json['title']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      preview: rawPreview is List
          ? rawPreview
                .whereType<Map>()
                .map(
                  (item) => AgentPreviewItem.fromJson(
                    Map<String, dynamic>.from(item),
                  ),
                )
                .toList(growable: false)
          : const [],
      parameters: rawParameters is Map
          ? Map<String, dynamic>.from(rawParameters)
          : const {},
      createdAt:
          DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class MediaAgentRun {
  const MediaAgentRun({
    required this.id,
    this.conversationId,
    required this.operation,
    required this.status,
    required this.plan,
    required this.preview,
    this.result = const {},
    this.error,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String? conversationId;
  final MediaAgentOperation operation;
  final MediaAgentRunStatus status;
  final MediaAgentPlan plan;
  final List<AgentPreviewItem> preview;
  final Map<String, dynamic> result;
  final String? error;
  final DateTime createdAt;
  final DateTime updatedAt;
}

class SmartCollection {
  const SmartCollection({
    required this.id,
    required this.name,
    required this.query,
    required this.mediaIds,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String query;
  final List<String> mediaIds;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'query': query,
    'mediaIds': mediaIds,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };
}

String encodeJson(Object value) => jsonEncode(value);

class MediaAgentChatMessage {
  const MediaAgentChatMessage({
    required this.id,
    required this.isUser,
    required this.content,
    this.plan,
    required this.timestamp,
  });

  final String id;
  final bool isUser;
  final String content;
  final MediaAgentPlan? plan;
  final DateTime timestamp;
}

/// A durable local conversation. Conversations are intentionally stored in the
/// intelligence database so they can be removed independently of the core
/// media library and playback data.
class AgentConversation {
  const AgentConversation({
    required this.id,
    required this.title,
    required this.preview,
    this.pinnedAt,
    this.archivedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String preview;
  final DateTime? pinnedAt;
  final DateTime? archivedAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get isPinned => pinnedAt != null;
  bool get isArchived => archivedAt != null;
}

enum AgentConversationRole {
  user,
  model,
  system;

  static AgentConversationRole fromName(String value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => AgentConversationRole.system,
  );
}

enum AgentConversationMessageStatus {
  complete,
  failed,
  cancelled;

  static AgentConversationMessageStatus fromName(String value) =>
      values.firstWhere(
        (item) => item.name == value,
        orElse: () => AgentConversationMessageStatus.complete,
      );
}

/// A durable, privacy-safe action rendered below an Agent answer.
///
/// The item stores only a core-library media id and an optional timestamp.
/// Playback URLs, credentials, and provider payloads are resolved again when
/// the person clicks the action, so conversation history never becomes a
/// second source of sensitive playback data.
enum AgentResultAction {
  openMedia,
  playAt;

  static AgentResultAction fromName(String value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => AgentResultAction.openMedia,
  );
}

enum AgentResultEvidence {
  info,
  confirmed,
  candidate,
  unavailable;

  static AgentResultEvidence fromName(String value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => AgentResultEvidence.info,
  );

  String get label => switch (this) {
    AgentResultEvidence.info => '',
    AgentResultEvidence.confirmed => '确定',
    AgentResultEvidence.candidate => '候选',
    AgentResultEvidence.unavailable => '无法检查',
  };
}

class AgentResultItem {
  const AgentResultItem({
    required this.action,
    required this.mediaId,
    required this.title,
    this.subtitle = '',
    this.category = '',
    this.evidence = AgentResultEvidence.info,
    this.posterPath,
    this.startMs,
    this.endMs,
  });

  final AgentResultAction action;
  final String mediaId;
  final String title;
  final String subtitle;
  final String category;
  final AgentResultEvidence evidence;
  final String? posterPath;
  final int? startMs;
  final int? endMs;

  bool get isPlayable => action == AgentResultAction.playAt && startMs != null;

  Map<String, dynamic> toJson() => {
    'action': action.name,
    'mediaId': mediaId,
    'title': title,
    if (subtitle.isNotEmpty) 'subtitle': subtitle,
    if (category.isNotEmpty) 'category': category,
    if (evidence != AgentResultEvidence.info) 'evidence': evidence.name,
    if (posterPath != null && posterPath!.isNotEmpty) 'posterPath': posterPath,
    if (startMs != null) 'startMs': startMs,
    if (endMs != null) 'endMs': endMs,
  };

  factory AgentResultItem.fromJson(Map<String, dynamic> json) {
    return AgentResultItem(
      action: AgentResultAction.fromName(json['action']?.toString() ?? ''),
      mediaId: json['mediaId']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      subtitle: json['subtitle']?.toString() ?? '',
      category: json['category']?.toString() ?? '',
      evidence: AgentResultEvidence.fromName(
        json['evidence']?.toString() ?? '',
      ),
      posterPath: json['posterPath']?.toString(),
      startMs: _jsonInt(json['startMs']),
      endMs: _jsonInt(json['endMs']),
    );
  }

  static int? _jsonInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }
}

/// 单次工具调用的结构化执行轨迹，用于 UI 折叠步骤条与会话持久化。
class AgentToolTrace {
  const AgentToolTrace({
    required this.callId,
    required this.toolName,
    required this.displayName,
    this.arguments = const {},
    this.isRunning = false,
    this.success = true,
    this.summary = '',
    this.durationMs = 0,
    this.output,
  });

  final String callId;
  final String toolName;
  final String displayName;
  final Map<String, dynamic> arguments;
  final bool isRunning;
  final bool success;
  final String summary;
  final int durationMs;
  final Map<String, dynamic>? output;

  AgentToolTrace copyWith({
    String? callId,
    String? toolName,
    String? displayName,
    Map<String, dynamic>? arguments,
    bool? isRunning,
    bool? success,
    String? summary,
    int? durationMs,
    Map<String, dynamic>? output,
  }) {
    return AgentToolTrace(
      callId: callId ?? this.callId,
      toolName: toolName ?? this.toolName,
      displayName: displayName ?? this.displayName,
      arguments: arguments ?? this.arguments,
      isRunning: isRunning ?? this.isRunning,
      success: success ?? this.success,
      summary: summary ?? this.summary,
      durationMs: durationMs ?? this.durationMs,
      output: output ?? this.output,
    );
  }

  Map<String, dynamic> toJson() => {
    'callId': callId,
    'toolName': toolName,
    'displayName': displayName,
    if (arguments.isNotEmpty) 'arguments': arguments,
    'success': success,
    if (summary.isNotEmpty) 'summary': summary,
    'durationMs': durationMs,
    if (output != null && output!.isNotEmpty) 'output': output,
  };

  factory AgentToolTrace.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['arguments'];
    final rawOutput = json['output'];
    final duration = json['durationMs'];
    return AgentToolTrace(
      callId: json['callId']?.toString() ?? '',
      toolName: json['toolName']?.toString() ?? '',
      displayName:
          json['displayName']?.toString() ??
          json['toolName']?.toString() ??
          '',
      arguments: rawArgs is Map
          ? rawArgs.map((key, value) => MapEntry(key.toString(), value))
          : const {},
      isRunning: false,
      success: json['success'] != false,
      summary: json['summary']?.toString() ?? '',
      durationMs: duration is int
          ? duration
          : (duration is num
                ? duration.toInt()
                : int.tryParse(duration?.toString() ?? '') ?? 0),
      output: rawOutput is Map
          ? rawOutput.map((key, value) => MapEntry(key.toString(), value))
          : null,
    );
  }
}

class AgentConversationMessage {
  const AgentConversationMessage({
    required this.id,
    required this.conversationId,
    required this.sequence,
    required this.role,
    required this.content,
    this.toolsUsed = const [],
    this.toolTraces = const [],
    this.resultItems = const [],
    this.planId,
    required this.status,
    required this.createdAt,
  });

  final String id;
  final String conversationId;
  final int sequence;
  final AgentConversationRole role;
  final String content;
  final List<String> toolsUsed;
  final List<AgentToolTrace> toolTraces;
  final List<AgentResultItem> resultItems;
  final String? planId;
  final AgentConversationMessageStatus status;
  final DateTime createdAt;
}

/// The only persisted information sent back to a provider for a prior turn.
/// Tool payloads and internal provider messages deliberately do not become
/// part of this model context.
class AgentModelContextMessage {
  const AgentModelContextMessage({required this.role, required this.content});

  final AgentConversationRole role;
  final String content;
}
