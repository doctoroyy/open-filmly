import '../intelligence/agent_event.dart';

/// 多模型统一对话角色枚举。
enum LlmRole { system, user, assistant, tool }

/// 统一对话消息结构，支持文本、模型发起的工具调用以及工具执行结果回传。
class LlmMessage {
  const LlmMessage({
    required this.role,
    this.text = '',
    this.toolCalls = const [],
    this.toolCallId,
    this.toolName,
  });

  /// 消息角色。
  final LlmRole role;

  /// 消息文本内容；当 [role] 为 [LlmRole.tool] 时存放工具返回内容（通常为 JSON 字符串）。
  final String text;

  /// 当 [role] 为 [LlmRole.assistant] 且触发函数调用时携带的工具调用列表。
  final List<LlmToolCall> toolCalls;

  /// 当 [role] 为 [LlmRole.tool] 时对应的工具调用 ID。
  final String? toolCallId;

  /// 当 [role] 为 [LlmRole.tool] 时对应的工具名称。
  final String? toolName;
}

/// 统一工具声明（Function Calling Schema）。
class LlmToolSpec {
  const LlmToolSpec({
    required this.name,
    required this.description,
    required this.parameters,
  });

  /// 工具名称（需符合各模型函数命名规范）。
  final String name;

  /// 工具功能描述，用于指导模型选择。
  final String description;

  /// JSON Schema 格式的参数定义。
  final Map<String, dynamic> parameters;
}

/// 模型在响应中请求执行的一次工具调用。
class LlmToolCall {
  const LlmToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });

  /// 工具调用唯一标识（由服务商返回或在缺省时本地生成）。
  final String id;

  /// 目标工具名称。
  final String name;

  /// 解析后的结构化调用参数。
  final Map<String, dynamic> arguments;
}

/// 统一模型推理请求参数。
class LlmRequest {
  const LlmRequest({
    required this.messages,
    this.tools = const [],
    this.temperature,
    this.maxOutputTokens = 2048,
    this.jsonMode = false,
    this.responseSchema,
    this.cancelToken,
  });

  /// 按时间顺序排列的对话消息。
  final List<LlmMessage> messages;

  /// 可用工具列表；为空时不附带工具声明。
  final List<LlmToolSpec> tools;

  /// 采样温度；为空时由服务商采用默认值。
  final double? temperature;

  /// 最大输出 Token 数，默认 2048。
  final int maxOutputTokens;

  /// 是否强制要求输出 JSON 格式。
  final bool jsonMode;

  /// 可选的结构化输出 JSON Schema（Gemini 等支持的模型会透传）。
  final Map<String, dynamic>? responseSchema;

  /// 用于中止本次请求或流式读取的取消令牌。
  final AgentCancellationToken? cancelToken;
}

/// Token 用量统计（若服务商未返回则字段可为空）。
class LlmUsage {
  const LlmUsage({
    this.inputTokens,
    this.outputTokens,
    this.totalTokens,
  });

  /// 输入 Token 数。
  final int? inputTokens;

  /// 输出 Token 数。
  final int? outputTokens;

  /// 总 Token 数。
  final int? totalTokens;
}

/// 统一非流式/流式汇总响应。
class LlmResponse {
  const LlmResponse({
    this.text = '',
    this.toolCalls = const [],
    this.finishReason,
    this.usage,
  });

  /// 模型生成的文本内容。
  final String text;

  /// 模型请求调用的工具列表。
  final List<LlmToolCall> toolCalls;

  /// 结束原因（如 stop / tool_calls / max_tokens）。
  final String? finishReason;

  /// 本次请求的 Token 用量统计。
  final LlmUsage? usage;
}

/// 模型流式输出事件协议。
sealed class LlmStreamEvent {
  const LlmStreamEvent();
}

/// 流式文本增量片段。
final class LlmTextDelta extends LlmStreamEvent {
  const LlmTextDelta(this.delta);

  /// 新增的文本片段。
  final String delta;
}

/// 流式解析完成的工具调用事件。
final class LlmToolCallEvent extends LlmStreamEvent {
  const LlmToolCallEvent(this.call);

  /// 完整的工具调用对象。
  final LlmToolCall call;
}

/// 整个流式响应完成事件，携带汇总后的完整响应。
final class LlmDone extends LlmStreamEvent {
  const LlmDone(this.response);

  /// 完整的响应汇总。
  final LlmResponse response;
}

/// 统一模型错误分类，用于驱动 UI 展示精准的操作引导。
enum LlmErrorKind {
  auth,
  rateLimit,
  network,
  timeout,
  badRequest,
  server,
  notConfigured,
  notEntitled,
  unknown,
}

/// 统一模型调用异常，错误信息使用简体中文且严禁包含任何 API Key。
class LlmException implements Exception {
  const LlmException({
    required this.kind,
    required this.message,
    this.statusCode,
  });

  /// 错误分类。
  final LlmErrorKind kind;

  /// 面向用户的简体中文错误说明（已脱敏）。
  final String message;

  /// 关联的 HTTP 状态码（若有）。
  final int? statusCode;

  @override
  String toString() =>
      'LlmException(${kind.name}${statusCode != null ? ', HTTP $statusCode' : ''}): $message';
}
