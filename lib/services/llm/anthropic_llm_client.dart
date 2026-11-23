import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';
import 'llm_types.dart';

/// Anthropic Claude Messages API (`/v1/messages`) 协议适配器。
class AnthropicLlmClient implements LlmClient {
  AnthropicLlmClient({
    required String apiKey,
    required String model,
    required this.httpClient,
    this.providerId = 'anthropic',
    String baseUrl = 'https://api.anthropic.com',
    this.requestTimeout = const Duration(seconds: 60),
  }) : _apiKey = apiKey.trim(),
       _model = model.trim(),
       _baseUrl = _normalizeBaseUrl(baseUrl);

  static const String _anthropicVersion = '2023-06-01';

  @override
  final String providerId;

  final String _apiKey;
  final String _model;
  final String _baseUrl;
  final http.Client httpClient;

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
          message: 'Anthropic 返回格式异常，无法解析响应。',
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

    // 兼容非流式直接返回 JSON 的测试场景或代理网关
    if (result.contentType.contains('application/json')) {
      final map = await LlmHttpSupport.readJsonMapFromStream(
        result.byteStream,
        timeout: requestTimeout,
        invalidFormatMessage: 'Anthropic 返回格式异常，无法解析响应。',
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
    final activeToolBlocks = <int, _PendingAnthropicToolBlock>{};
    final completedToolCalls = <LlmToolCall>[];
    String? finishReason;
    int? inputTokens;
    int? outputTokens;
    var currentEvent = '';
    var doneEmitted = false;

    try {
      await for (final line in LlmHttpSupport.decodeUtf8Lines(
        result.byteStream,
        inactivityTimeout: requestTimeout,
        cancelToken: request.cancelToken,
        apiKeyForSanitize: _apiKey,
      )) {
        if (request.cancelToken?.isCancelled == true) return;
        if (line.isEmpty) {
          currentEvent = '';
          continue;
        }
        if (line.startsWith(':')) continue;
        if (line.startsWith('event:')) {
          currentEvent = line.substring(6).trim();
          continue;
        }
        if (!line.startsWith('data:')) continue;

        final payload = line.substring(5).trim();
        if (payload.isEmpty) continue;

        final decoded = LlmHttpSupport.decodeJsonPayload(
          payload,
          apiKey: _apiKey,
        );
        if (decoded is! Map) continue;
        final map = LlmHttpSupport.asStringDynamicMap(decoded);
        final eventType = map['type']?.toString().trim().isNotEmpty == true
            ? map['type'].toString().trim()
            : currentEvent;

        switch (eventType) {
          case 'message_start':
            if (map['message'] is Map) {
              final msg = LlmHttpSupport.asStringDynamicMap(map['message']);
              if (msg['usage'] is Map) {
                final u = LlmHttpSupport.asStringDynamicMap(msg['usage']);
                inputTokens =
                    (u['input_tokens'] as num?)?.toInt() ?? inputTokens;
                outputTokens =
                    (u['output_tokens'] as num?)?.toInt() ?? outputTokens;
              }
            }

          case 'content_block_start':
            final index = (map['index'] as num?)?.toInt() ?? 0;
            if (map['content_block'] is Map) {
              final block = LlmHttpSupport.asStringDynamicMap(
                map['content_block'],
              );
              final blockType = block['type']?.toString() ?? '';
              if (blockType == 'text') {
                final initialText = block['text']?.toString() ?? '';
                if (initialText.isNotEmpty) {
                  textBuffer.write(initialText);
                  yield LlmTextDelta(initialText);
                }
              } else if (blockType == 'tool_use') {
                activeToolBlocks[index] = _PendingAnthropicToolBlock(
                  id: block['id']?.toString() ?? 'anthropic_call_$index',
                  name: block['name']?.toString() ?? '',
                  initialInput: block['input'] is Map
                      ? LlmHttpSupport.asStringDynamicMap(block['input'])
                      : null,
                );
              }
            }

          case 'content_block_delta':
            final index = (map['index'] as num?)?.toInt() ?? 0;
            if (map['delta'] is Map) {
              final delta = LlmHttpSupport.asStringDynamicMap(map['delta']);
              final deltaType = delta['type']?.toString() ?? '';
              if (deltaType == 'text_delta') {
                final text = delta['text']?.toString() ?? '';
                if (text.isNotEmpty) {
                  textBuffer.write(text);
                  yield LlmTextDelta(text);
                }
              } else if (deltaType == 'input_json_delta') {
                final partial = delta['partial_json']?.toString() ?? '';
                final pending = activeToolBlocks[index];
                if (pending != null && partial.isNotEmpty) {
                  pending.jsonBuffer.write(partial);
                }
              }
            }

          case 'content_block_stop':
            final index = (map['index'] as num?)?.toInt() ?? 0;
            final pending = activeToolBlocks.remove(index);
            if (pending != null) {
              final call = pending.build();
              completedToolCalls.add(call);
              yield LlmToolCallEvent(call);
            }

          case 'message_delta':
            if (map['delta'] is Map) {
              final delta = LlmHttpSupport.asStringDynamicMap(map['delta']);
              final stop = delta['stop_reason']?.toString();
              if (stop != null && stop.isNotEmpty) {
                finishReason = stop;
              }
            }
            if (map['usage'] is Map) {
              final u = LlmHttpSupport.asStringDynamicMap(map['usage']);
              outputTokens =
                  (u['output_tokens'] as num?)?.toInt() ?? outputTokens;
            }

          case 'message_stop':
            if (activeToolBlocks.isNotEmpty) {
              final remaining = activeToolBlocks.keys.toList()..sort();
              for (final idx in remaining) {
                final call = activeToolBlocks.remove(idx)!.build();
                completedToolCalls.add(call);
                yield LlmToolCallEvent(call);
              }
            }
            doneEmitted = true;
            yield LlmDone(
              LlmResponse(
                text: textBuffer.toString(),
                toolCalls: List.unmodifiable(completedToolCalls),
                finishReason: finishReason,
                usage: _buildUsage(inputTokens, outputTokens),
              ),
            );

          case 'error':
            _throwIfErrorPayload(map);
        }
      }

      if (request.cancelToken?.isCancelled == true) return;
      if (!doneEmitted) {
        if (activeToolBlocks.isNotEmpty) {
          final remaining = activeToolBlocks.keys.toList()..sort();
          for (final idx in remaining) {
            final call = activeToolBlocks.remove(idx)!.build();
            completedToolCalls.add(call);
            yield LlmToolCallEvent(call);
          }
        }
        yield LlmDone(
          LlmResponse(
            text: textBuffer.toString(),
            toolCalls: List.unmodifiable(completedToolCalls),
            finishReason: finishReason,
            usage: _buildUsage(inputTokens, outputTokens),
          ),
        );
      }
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
        maxOutputTokens: 16,
      ),
    );
  }

  void _ensureConfigured() {
    if (_apiKey.isEmpty) {
      throw const LlmException(
        kind: LlmErrorKind.notConfigured,
        message: '尚未配置 Anthropic API Key，请先在 AI 设置中填写。',
      );
    }
    if (_baseUrl.isEmpty || _model.isEmpty) {
      throw const LlmException(
        kind: LlmErrorKind.notConfigured,
        message: 'Anthropic 模型或接口地址配置不完整，请先检查 AI 设置。',
      );
    }
  }

  static String _normalizeBaseUrl(String baseUrl) {
    final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return 'https://api.anthropic.com';
    return trimmed;
  }

  Uri _buildUri() {
    if (_baseUrl.endsWith('/v1/messages')) {
      return Uri.parse(_baseUrl);
    }
    if (_baseUrl.endsWith('/v1')) {
      return Uri.parse('$_baseUrl/messages');
    }
    return Uri.parse('$_baseUrl/v1/messages');
  }

  Map<String, String> _buildHeaders() => {
    'Content-Type': 'application/json',
    'x-api-key': _apiKey,
    'anthropic-version': _anthropicVersion,
  };

  Map<String, dynamic> _buildRequestBody(
    LlmRequest request, {
    required bool stream,
  }) {
    final systemParts = <String>[];
    final messages = <Map<String, dynamic>>[];
    final pendingToolResults = <Map<String, dynamic>>[];

    void flushToolResults() {
      if (pendingToolResults.isEmpty) return;
      messages.add({
        'role': 'user',
        'content': List<Map<String, dynamic>>.from(pendingToolResults),
      });
      pendingToolResults.clear();
    }

    for (final msg in request.messages) {
      switch (msg.role) {
        case LlmRole.system:
          if (msg.text.trim().isNotEmpty) {
            systemParts.add(msg.text.trim());
          }
        case LlmRole.user:
          flushToolResults();
          messages.add({'role': 'user', 'content': msg.text});
        case LlmRole.assistant:
          flushToolResults();
          final blocks = <Map<String, dynamic>>[
            if (msg.text.trim().isNotEmpty)
              {'type': 'text', 'text': msg.text.trim()},
            for (final tc in msg.toolCalls)
              {
                'type': 'tool_use',
                'id': tc.id,
                'name': tc.name,
                'input': tc.arguments,
              },
          ];
          if (blocks.isEmpty) {
            blocks.add({'type': 'text', 'text': ''});
          }
          messages.add({'role': 'assistant', 'content': blocks});
        case LlmRole.tool:
          pendingToolResults.add({
            'type': 'tool_result',
            'tool_use_id': msg.toolCallId ?? '',
            'content': msg.text,
          });
      }
    }
    flushToolResults();

    if (request.jsonMode) {
      systemParts.add('请仅输出合法的 JSON 对象，不要附加 Markdown 代码块或额外解释。');
    }

    return {
      'model': _model,
      'max_tokens': request.maxOutputTokens,
      if (request.temperature != null) 'temperature': request.temperature,
      if (systemParts.isNotEmpty) 'system': systemParts.join('\n\n'),
      'messages': messages,
      if (request.tools.isNotEmpty)
        'tools': [
          for (final tool in request.tools)
            {
              'name': tool.name,
              'description': tool.description,
              'input_schema': tool.parameters,
            },
        ],
      if (stream) 'stream': true,
    };
  }

  void _throwIfErrorPayload(Map<String, dynamic> map) {
    final error = map['error'];
    if (error is! Map) return;
    final errorType = error['type']?.toString() ?? '';
    final kind = switch (errorType) {
      'authentication_error' || 'permission_error' => LlmErrorKind.auth,
      'rate_limit_error' => LlmErrorKind.rateLimit,
      'invalid_request_error' || 'not_found_error' => LlmErrorKind.badRequest,
      'overloaded_error' || 'api_error' => LlmErrorKind.server,
      _ => LlmErrorKind.unknown,
    };
    final rawMsg = error['message']?.toString() ?? 'Anthropic 服务返回错误';
    throw LlmException(
      kind: kind,
      message: LlmHttpSupport.sanitizeErrorText(rawMsg, apiKey: _apiKey),
    );
  }

  LlmResponse _parseCompleteResponse(Map<String, dynamic> map) {
    final content = map['content'] is List ? map['content'] as List : const [];
    final textBuffer = StringBuffer();
    final toolCalls = <LlmToolCall>[];

    for (var i = 0; i < content.length; i++) {
      final rawBlock = content[i];
      if (rawBlock is! Map) continue;
      final block = LlmHttpSupport.asStringDynamicMap(rawBlock);
      final type = block['type']?.toString() ?? '';
      if (type == 'text') {
        textBuffer.write(block['text']?.toString() ?? '');
      } else if (type == 'tool_use') {
        final id = block['id']?.toString().trim();
        toolCalls.add(
          LlmToolCall(
            id: (id != null && id.isNotEmpty) ? id : 'anthropic_call_$i',
            name: block['name']?.toString() ?? '',
            arguments: LlmHttpSupport.asStringDynamicMap(block['input']),
          ),
        );
      }
    }

    LlmUsage? usage;
    if (map['usage'] is Map) {
      final u = LlmHttpSupport.asStringDynamicMap(map['usage']);
      usage = _buildUsage(
        (u['input_tokens'] as num?)?.toInt(),
        (u['output_tokens'] as num?)?.toInt(),
      );
    }

    return LlmResponse(
      text: textBuffer.toString(),
      toolCalls: List.unmodifiable(toolCalls),
      finishReason: map['stop_reason']?.toString(),
      usage: usage,
    );
  }

  LlmUsage? _buildUsage(int? inputTokens, int? outputTokens) {
    if (inputTokens == null && outputTokens == null) return null;
    final total = (inputTokens ?? 0) + (outputTokens ?? 0);
    return LlmUsage(
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      totalTokens: total,
    );
  }
}

class _PendingAnthropicToolBlock {
  _PendingAnthropicToolBlock({
    required this.id,
    required this.name,
    this.initialInput,
  });

  final String id;
  final String name;
  final Map<String, dynamic>? initialInput;
  final StringBuffer jsonBuffer = StringBuffer();

  LlmToolCall build() {
    final raw = jsonBuffer.toString().trim();
    final args = raw.isNotEmpty
        ? LlmHttpSupport.asStringDynamicMap(raw)
        : (initialInput ?? const {});
    return LlmToolCall(id: id, name: name, arguments: args);
  }
}
