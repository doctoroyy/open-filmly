import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';
import 'llm_types.dart';

/// OpenAI 及 OpenAI 兼容服务商统一协议适配器。
/// 支持 OpenAI、DeepSeek、OpenRouter、通义千问、Moonshot、智谱、硅基流动、Ollama 及自定义端点。
class OpenAiLlmClient implements LlmClient {
  OpenAiLlmClient({
    required this.providerId,
    required String apiKey,
    required String baseUrl,
    required String model,
    required this.httpClient,
    this.requiresApiKey = true,
    this.requestTimeout = const Duration(seconds: 60),
  }) : _apiKey = apiKey.trim(),
       _baseUrl = _normalizeBaseUrl(baseUrl),
       _model = model.trim();

  @override
  final String providerId;

  final String _apiKey;
  final String _baseUrl;
  final String _model;
  final http.Client httpClient;

  /// 是否强制要求 API Key（本地 Ollama 为 false）。
  final bool requiresApiKey;

  /// 单次请求或流式空闲超时时间。
  final Duration requestTimeout;

  @override
  String get model => _model;

  @override
  Future<LlmResponse> complete(LlmRequest request) async {
    _ensureConfigured();
    if (request.cancelToken?.isCancelled == true) {
      return const LlmResponse();
    }

    final bodyText = await LlmHttpSupport.postJson(
      client: httpClient,
      uri: _buildUri(),
      headers: _buildHeaders(),
      body: _buildRequestBody(request, stream: false),
      timeout: requestTimeout,
      cancelToken: request.cancelToken,
      apiKeyForSanitize: _apiKey,
    );
    if (bodyText == null) {
      return const LlmResponse();
    }

    try {
      final decoded = jsonDecode(bodyText);
      if (decoded is! Map) {
        throw const LlmException(
          kind: LlmErrorKind.unknown,
          message: '模型返回格式异常，无法解析响应。',
        );
      }
      final map = LlmHttpSupport.asStringDynamicMap(decoded);
      _throwIfErrorPayload(map);
      return _parseCompleteResponse(map);
    } on LlmException {
      rethrow;
    } catch (error) {
      throw LlmHttpSupport.mapTransportError(error, apiKey: _apiKey);
    }
  }

  @override
  Stream<LlmStreamEvent> stream(LlmRequest request) async* {
    _ensureConfigured();
    if (request.cancelToken?.isCancelled == true) return;

    final result = await LlmHttpSupport.openStream(
      client: httpClient,
      uri: _buildUri(),
      headers: _buildHeaders(),
      body: _buildRequestBody(request, stream: true),
      timeout: requestTimeout,
      cancelToken: request.cancelToken,
      apiKeyForSanitize: _apiKey,
    );
    if (result == null || request.cancelToken?.isCancelled == true) return;

    // 兼容部分未返回 SSE 流而是直接返回 JSON 的兼容网关
    if (result.contentType.contains('application/json')) {
      final map = await LlmHttpSupport.readJsonMapFromStream(
        result.byteStream,
        timeout: requestTimeout,
        invalidFormatMessage: '模型返回格式异常，无法解析响应。',
        cancelToken: request.cancelToken,
        apiKeyForSanitize: _apiKey,
      );
      if (map == null || request.cancelToken?.isCancelled == true) return;
      _throwIfErrorPayload(map);
      final response = _parseCompleteResponse(map);
      if (response.text.isNotEmpty) {
        yield LlmTextDelta(response.text);
      }
      for (final call in response.toolCalls) {
        yield LlmToolCallEvent(call);
      }
      yield LlmDone(response);
      return;
    }

    final textBuffer = StringBuffer();
    final pendingCalls = <int, _PendingToolCall>{};
    String? finishReason;
    LlmUsage? usage;

    try {
      await for (final line in LlmHttpSupport.decodeUtf8Lines(
        result.byteStream,
        inactivityTimeout: requestTimeout,
        cancelToken: request.cancelToken,
        apiKeyForSanitize: _apiKey,
      )) {
        if (request.cancelToken?.isCancelled == true) return;
        if (line.isEmpty || line.startsWith(':')) continue;
        if (!line.startsWith('data:')) continue;

        final payload = line.substring(5).trim();
        if (payload.isEmpty) continue;
        if (payload == '[DONE]') break;

        final decoded = LlmHttpSupport.decodeJsonPayload(
          payload,
          apiKey: _apiKey,
        );
        if (decoded is! Map) continue;
        final map = LlmHttpSupport.asStringDynamicMap(decoded);
        _throwIfErrorPayload(map);

        if (map['usage'] is Map) {
          usage = _parseUsage(LlmHttpSupport.asStringDynamicMap(map['usage']));
        }

        final choices = map['choices'];
        if (choices is! List || choices.isEmpty) continue;
        final choice = LlmHttpSupport.asStringDynamicMap(choices.first);
        final rawFinish = choice['finish_reason']?.toString();
        if (rawFinish != null && rawFinish.isNotEmpty && rawFinish != 'null') {
          finishReason = rawFinish;
        }

        if (choice['delta'] is! Map) continue;
        final delta = LlmHttpSupport.asStringDynamicMap(choice['delta']);

        final contentDelta = delta['content']?.toString() ?? '';
        if (contentDelta.isNotEmpty) {
          textBuffer.write(contentDelta);
          yield LlmTextDelta(contentDelta);
        }

        final rawToolCalls = delta['tool_calls'];
        if (rawToolCalls is List) {
          for (final rawCall in rawToolCalls) {
            if (rawCall is! Map) continue;
            final chunk = LlmHttpSupport.asStringDynamicMap(rawCall);
            final index = (chunk['index'] as num?)?.toInt() ?? 0;
            final acc = pendingCalls.putIfAbsent(index, _PendingToolCall.new);

            final id = chunk['id']?.toString().trim() ?? '';
            if (id.isNotEmpty) {
              acc.id = id;
            }

            if (chunk['function'] is Map) {
              final fn = LlmHttpSupport.asStringDynamicMap(chunk['function']);
              final nameChunk = fn['name']?.toString() ?? '';
              if (nameChunk.isNotEmpty) {
                acc.appendName(nameChunk);
              }
              final argsChunk = fn['arguments']?.toString() ?? '';
              if (argsChunk.isNotEmpty) {
                acc.argumentsBuffer.write(argsChunk);
              }
            }
          }
        }
      }

      if (request.cancelToken?.isCancelled == true) return;

      final sortedIndices = pendingCalls.keys.toList()..sort();
      final completedCalls = <LlmToolCall>[];
      for (final index in sortedIndices) {
        final acc = pendingCalls[index]!;
        final call = acc.toToolCall(index);
        completedCalls.add(call);
        yield LlmToolCallEvent(call);
      }

      yield LlmDone(
        LlmResponse(
          text: textBuffer.toString(),
          toolCalls: List.unmodifiable(completedCalls),
          finishReason: finishReason,
          usage: usage,
        ),
      );
    } on LlmException {
      rethrow;
    } catch (error) {
      if (request.cancelToken?.isCancelled == true) return;
      throw LlmHttpSupport.mapTransportError(error, apiKey: _apiKey);
    }
  }

  @override
  Future<void> testConnection() async {
    await complete(
      const LlmRequest(
        messages: [LlmMessage(role: LlmRole.user, text: 'OK')],
        maxOutputTokens: 32,
      ),
    );
  }

  void _ensureConfigured() {
    if (requiresApiKey && _apiKey.isEmpty) {
      throw const LlmException(
        kind: LlmErrorKind.notConfigured,
        message: '尚未配置 API Key，请先在 AI 设置中填写。',
      );
    }
    if (_baseUrl.isEmpty || _model.isEmpty) {
      throw const LlmException(
        kind: LlmErrorKind.notConfigured,
        message: '模型名称或服务地址未配置完整，请先检查 AI 设置。',
      );
    }
  }

  static String _normalizeBaseUrl(String baseUrl) {
    return baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  }

  Uri _buildUri() {
    if (_baseUrl.endsWith('/chat/completions')) {
      return Uri.parse(_baseUrl);
    }
    return Uri.parse('$_baseUrl/chat/completions');
  }

  Map<String, String> _buildHeaders() => {
    'Content-Type': 'application/json',
    // 本地服务（如 Ollama）无 Key 时省略 Authorization 头
    if (_apiKey.isNotEmpty) 'Authorization': 'Bearer $_apiKey',
  };

  bool get _isOpenAiReasoningModel =>
      providerId == 'openai' && RegExp(r'^o[134](-|$)').hasMatch(_model);

  Map<String, dynamic> _buildRequestBody(
    LlmRequest request, {
    required bool stream,
  }) {
    final messages = <Map<String, dynamic>>[];

    for (final msg in request.messages) {
      switch (msg.role) {
        case LlmRole.system:
          messages.add({'role': 'system', 'content': msg.text});
        case LlmRole.user:
          messages.add({'role': 'user', 'content': msg.text});
        case LlmRole.assistant:
          messages.add({
            'role': 'assistant',
            'content': (msg.text.isEmpty && msg.toolCalls.isNotEmpty)
                ? null
                : msg.text,
            if (msg.toolCalls.isNotEmpty)
              'tool_calls': [
                for (final tc in msg.toolCalls)
                  {
                    'id': tc.id,
                    'type': 'function',
                    'function': {
                      'name': tc.name,
                      'arguments': jsonEncode(tc.arguments),
                    },
                  },
              ],
          });
        case LlmRole.tool:
          messages.add({
            'role': 'tool',
            if (msg.toolCallId != null && msg.toolCallId!.isNotEmpty)
              'tool_call_id': msg.toolCallId,
            if (msg.toolName != null && msg.toolName!.isNotEmpty)
              'name': msg.toolName,
            'content': msg.text,
          });
      }
    }

    return {
      'model': _model,
      'messages': messages,
      if (_isOpenAiReasoningModel)
        'max_completion_tokens': request.maxOutputTokens
      else ...{
        'max_tokens': request.maxOutputTokens,
        if (request.temperature != null) 'temperature': request.temperature,
      },
      if (request.tools.isNotEmpty)
        'tools': [
          for (final tool in request.tools)
            {
              'type': 'function',
              'function': {
                'name': tool.name,
                'description': tool.description,
                'parameters': tool.parameters,
              },
            },
        ],
      if (request.jsonMode) 'response_format': {'type': 'json_object'},
      if (stream) 'stream': true,
    };
  }

  void _throwIfErrorPayload(Map<String, dynamic> map) {
    final error = map['error'];
    if (error == null) return;
    if (error is Map) {
      final code = (error['status'] as num?)?.toInt() ??
          (error['code'] as num?)?.toInt();
      if (code != null && code >= 400) {
        throw LlmHttpSupport.mapStatusError(
          statusCode: code,
          body: jsonEncode(map),
          apiKey: _apiKey,
        );
      }
      final errorType = error['type']?.toString() ?? '';
      final kind = switch (errorType) {
        'authentication_error' || 'invalid_api_key' => LlmErrorKind.auth,
        'rate_limit_error' || 'insufficient_quota' => LlmErrorKind.rateLimit,
        'invalid_request_error' => LlmErrorKind.badRequest,
        _ => LlmErrorKind.unknown,
      };
      final rawMsg = error['message']?.toString() ?? '模型服务返回异常';
      throw LlmException(
        kind: kind,
        message: LlmHttpSupport.sanitizeErrorText(rawMsg, apiKey: _apiKey),
      );
    }
    throw LlmException(
      kind: LlmErrorKind.unknown,
      message: LlmHttpSupport.sanitizeErrorText('$error', apiKey: _apiKey),
    );
  }

  LlmResponse _parseCompleteResponse(Map<String, dynamic> map) {
    final choices = map['choices'];
    final choice = choices is List && choices.isNotEmpty
        ? LlmHttpSupport.asStringDynamicMap(choices.first)
        : const <String, dynamic>{};
    final message = choice['message'] is Map
        ? LlmHttpSupport.asStringDynamicMap(choice['message'])
        : const <String, dynamic>{};

    final text = _extractMessageText(message['content']);
    final toolCalls = <LlmToolCall>[];
    final rawCalls = message['tool_calls'];
    if (rawCalls is List) {
      for (var i = 0; i < rawCalls.length; i++) {
        final rawCall = rawCalls[i];
        if (rawCall is! Map) continue;
        final callMap = LlmHttpSupport.asStringDynamicMap(rawCall);
        final fn = callMap['function'] is Map
            ? LlmHttpSupport.asStringDynamicMap(callMap['function'])
            : const <String, dynamic>{};
        final id = callMap['id']?.toString().trim();
        toolCalls.add(
          LlmToolCall(
            id: (id != null && id.isNotEmpty) ? id : 'openai_call_$i',
            name: fn['name']?.toString() ?? '',
            arguments: LlmHttpSupport.asStringDynamicMap(fn['arguments']),
          ),
        );
      }
    }

    final usage = map['usage'] is Map
        ? _parseUsage(LlmHttpSupport.asStringDynamicMap(map['usage']))
        : null;

    return LlmResponse(
      text: text,
      toolCalls: List.unmodifiable(toolCalls),
      finishReason: choice['finish_reason']?.toString(),
      usage: usage,
    );
  }

  String _extractMessageText(Object? content) {
    if (content is String) return content;
    if (content is List) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is Map && part['text'] != null) {
          buffer.write(part['text'].toString());
        }
      }
      return buffer.toString();
    }
    return '';
  }

  LlmUsage _parseUsage(Map<String, dynamic> usageMap) {
    return LlmUsage(
      inputTokens: (usageMap['prompt_tokens'] as num?)?.toInt(),
      outputTokens: (usageMap['completion_tokens'] as num?)?.toInt(),
      totalTokens: (usageMap['total_tokens'] as num?)?.toInt(),
    );
  }
}

class _PendingToolCall {
  String id = '';
  String name = '';
  final StringBuffer argumentsBuffer = StringBuffer();

  void appendName(String chunk) {
    if (name.isEmpty) {
      name = chunk;
    } else if (chunk == name || name.endsWith(chunk)) {
      // 兼容重复下发完整函数名的网关
      return;
    } else if (chunk.startsWith(name)) {
      name = chunk;
    } else {
      name = '$name$chunk';
    }
  }

  LlmToolCall toToolCall(int index) {
    return LlmToolCall(
      id: id.isEmpty ? 'openai_call_$index' : id,
      name: name,
      arguments: LlmHttpSupport.asStringDynamicMap(argumentsBuffer.toString()),
    );
  }
}
