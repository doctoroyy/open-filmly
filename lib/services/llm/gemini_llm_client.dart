import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'llm_client.dart';
import 'llm_types.dart';

/// Google Gemini 原生协议适配器。
/// 使用 `x-goog-api-key` 请求头鉴权（严禁将 Key 拼入 URL 查询参数），
/// 支持 `generateContent` 与 `streamGenerateContent?alt=sse`。
class GeminiLlmClient implements LlmClient {
  GeminiLlmClient({
    required String apiKey,
    required String model,
    required this.httpClient,
    String baseUrl = 'https://generativelanguage.googleapis.com/v1beta',
    this.providerId = 'gemini',
    this.requestTimeout = const Duration(seconds: 60),
  }) : _apiKey = apiKey.trim(),
       _model = model.trim(),
       _baseUrl = _normalizeBaseUrl(baseUrl);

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
      uri: _buildUri(streaming: false),
      headers: _buildHeaders(),
      body: _buildRequestBody(request),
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
          message: 'Gemini 返回格式异常，无法解析响应。',
        );
      }
      final map = LlmHttpSupport.asStringDynamicMap(decoded);
      _throwIfUpstreamError(map);
      final parsed = _parseChunk(map, toolCallIndexOffset: 0);
      return LlmResponse(
        text: parsed.text,
        toolCalls: parsed.toolCalls,
        finishReason: parsed.finishReason,
        usage: parsed.usage,
      );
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
      uri: _buildUri(streaming: true),
      headers: _buildHeaders(),
      body: _buildRequestBody(request),
      timeout: requestTimeout,
      cancelToken: request.cancelToken,
      apiKeyForSanitize: _apiKey,
    );
    if (result == null || request.cancelToken?.isCancelled == true) return;

    // 兼容返回普通 application/json 的代理或测试 MockClient
    if (result.contentType.contains('application/json')) {
      final map = await LlmHttpSupport.readJsonMapFromStream(
        result.byteStream,
        timeout: requestTimeout,
        invalidFormatMessage: 'Gemini 返回格式异常，无法解析响应。',
        cancelToken: request.cancelToken,
        apiKeyForSanitize: _apiKey,
      );
      if (map == null || request.cancelToken?.isCancelled == true) return;
      _throwIfUpstreamError(map);
      final parsed = _parseChunk(map, toolCallIndexOffset: 0);
      if (parsed.text.isNotEmpty) {
        yield LlmTextDelta(parsed.text);
      }
      for (final call in parsed.toolCalls) {
        yield LlmToolCallEvent(call);
      }
      yield LlmDone(
        LlmResponse(
          text: parsed.text,
          toolCalls: parsed.toolCalls,
          finishReason: parsed.finishReason,
          usage: parsed.usage,
        ),
      );
      return;
    }

    final textBuffer = StringBuffer();
    final toolCalls = <LlmToolCall>[];
    String? finishReason;
    LlmUsage? usage;
    final dataBuffer = StringBuffer();

    Future<List<LlmStreamEvent>> flushDataBuffer() async {
      final raw = dataBuffer.toString().trim();
      dataBuffer.clear();
      if (raw.isEmpty || raw == '[DONE]') return const [];
      final decoded = LlmHttpSupport.decodeJsonPayload(raw, apiKey: _apiKey);
      if (decoded is! Map) return const [];
      final map = LlmHttpSupport.asStringDynamicMap(decoded);
      _throwIfUpstreamError(map);
      final parsed = _parseChunk(map, toolCallIndexOffset: toolCalls.length);
      final events = <LlmStreamEvent>[];
      if (parsed.text.isNotEmpty) {
        textBuffer.write(parsed.text);
        events.add(LlmTextDelta(parsed.text));
      }
      if (parsed.toolCalls.isNotEmpty) {
        toolCalls.addAll(parsed.toolCalls);
        for (final call in parsed.toolCalls) {
          events.add(LlmToolCallEvent(call));
        }
      }
      if (parsed.finishReason != null && parsed.finishReason!.isNotEmpty) {
        finishReason = parsed.finishReason;
      }
      if (parsed.usage != null) {
        usage = parsed.usage;
      }
      return events;
    }

    try {
      await for (final line in LlmHttpSupport.decodeUtf8Lines(
        result.byteStream,
        inactivityTimeout: requestTimeout,
        cancelToken: request.cancelToken,
        apiKeyForSanitize: _apiKey,
      )) {
        if (request.cancelToken?.isCancelled == true) return;

        if (line.isEmpty) {
          for (final ev in await flushDataBuffer()) {
            yield ev;
          }
          continue;
        }
        if (line.startsWith(':')) continue;
        if (line.startsWith('data:')) {
          final payload = line.substring(5).trimLeft();
          if (payload == '[DONE]') {
            for (final ev in await flushDataBuffer()) {
              yield ev;
            }
            break;
          }
          dataBuffer.writeln(payload);
          // 仅探测 JSON 是否完整，避免吞掉 flushDataBuffer 抛出的业务 LlmException
          var isCompleteJson = false;
          try {
            jsonDecode(dataBuffer.toString());
            isCompleteJson = true;
          } catch (_) {
            // 等待后续跨行 SSE data 片段或空行分隔符
          }
          if (isCompleteJson) {
            for (final ev in await flushDataBuffer()) {
              yield ev;
            }
          }
        }
      }

      if (request.cancelToken?.isCancelled == true) return;
      if (dataBuffer.isNotEmpty) {
        for (final ev in await flushDataBuffer()) {
          yield ev;
        }
      }

      yield LlmDone(
        LlmResponse(
          text: textBuffer.toString(),
          toolCalls: List.unmodifiable(toolCalls),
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
        maxOutputTokens: 16,
      ),
    );
  }

  void _ensureConfigured() {
    if (_apiKey.isEmpty) {
      throw const LlmException(
        kind: LlmErrorKind.notConfigured,
        message: '尚未配置 Gemini API Key，请先在 AI 设置中填写。',
      );
    }
    if (_baseUrl.isEmpty || _model.isEmpty) {
      throw const LlmException(
        kind: LlmErrorKind.notConfigured,
        message: 'Gemini 模型或接口地址配置不完整，请先检查 AI 设置。',
      );
    }
  }

  static String _normalizeBaseUrl(String baseUrl) {
    final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) {
      return 'https://generativelanguage.googleapis.com/v1beta';
    }
    return trimmed;
  }

  Uri _buildUri({required bool streaming}) {
    final normalizedModel = _model.startsWith('models/')
        ? _model
        : 'models/$_model';
    final action = streaming
        ? 'streamGenerateContent?alt=sse'
        : 'generateContent';
    return Uri.parse('$_baseUrl/$normalizedModel:$action');
  }

  Map<String, String> _buildHeaders() => {
    'Content-Type': 'application/json',
    'x-goog-api-key': _apiKey,
  };

  Map<String, dynamic> _buildRequestBody(LlmRequest request) {
    final systemParts = <String>[];
    final contents = <Map<String, dynamic>>[];
    final pendingToolParts = <Map<String, dynamic>>[];

    void flushToolParts() {
      if (pendingToolParts.isEmpty) return;
      contents.add({
        'role': 'user',
        'parts': List<Map<String, dynamic>>.from(pendingToolParts),
      });
      pendingToolParts.clear();
    }

    for (final msg in request.messages) {
      switch (msg.role) {
        case LlmRole.system:
          if (msg.text.trim().isNotEmpty) {
            systemParts.add(msg.text.trim());
          }
        case LlmRole.user:
          flushToolParts();
          contents.add({
            'role': 'user',
            'parts': [
              {'text': msg.text},
            ],
          });
        case LlmRole.assistant:
          flushToolParts();
          final parts = <Map<String, dynamic>>[
            if (msg.text.trim().isNotEmpty) {'text': msg.text.trim()},
            for (final tc in msg.toolCalls)
              {
                'functionCall': {
                  'name': tc.name,
                  'args': tc.arguments,
                },
              },
          ];
          if (parts.isEmpty) {
            parts.add({'text': ''});
          }
          contents.add({'role': 'model', 'parts': parts});
        case LlmRole.tool:
          // Gemini 要求同轮多次函数调用的结果打包在同一个 user turn 的 parts 中
          pendingToolParts.add({
            'functionResponse': {
              'name': msg.toolName ?? '',
              'response': _decodeToolResponseMap(msg.text),
            },
          });
      }
    }
    flushToolParts();

    final generationConfig = <String, dynamic>{
      'maxOutputTokens': request.maxOutputTokens,
      if (request.temperature != null) 'temperature': request.temperature,
      if (request.jsonMode) 'responseMimeType': 'application/json',
      if (request.responseSchema != null)
        'responseSchema': request.responseSchema,
    };

    return {
      if (systemParts.isNotEmpty)
        'systemInstruction': {
          'parts': [
            {'text': systemParts.join('\n\n')},
          ],
        },
      'contents': contents,
      if (request.tools.isNotEmpty)
        'tools': [
          {
            'functionDeclarations': [
              for (final tool in request.tools)
                {
                  'name': tool.name,
                  'description': tool.description,
                  'parameters': tool.parameters,
                },
            ],
          },
        ],
      'generationConfig': generationConfig,
    };
  }

  Map<String, dynamic> _decodeToolResponseMap(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const {'ok': true};
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map) {
        return LlmHttpSupport.asStringDynamicMap(decoded);
      }
      return {'result': decoded};
    } catch (_) {
      return {'result': raw};
    }
  }

  void _throwIfUpstreamError(Map<String, dynamic> decoded) {
    final error = decoded['error'];
    if (error is Map) {
      final code = (error['code'] as num?)?.toInt();
      if (code != null && code >= 400) {
        throw LlmHttpSupport.mapStatusError(
          statusCode: code,
          body: jsonEncode(decoded),
          apiKey: _apiKey,
        );
      }
      final rawMsg = error['message']?.toString() ?? 'Gemini 服务端返回错误';
      throw LlmException(
        kind: LlmErrorKind.unknown,
        message: LlmHttpSupport.sanitizeErrorText(rawMsg, apiKey: _apiKey),
      );
    }
  }

  _GeminiParsedChunk _parseChunk(
    Map<String, dynamic> decoded, {
    required int toolCallIndexOffset,
  }) {
    final candidates = decoded['candidates'];
    final candidate = candidates is List && candidates.isNotEmpty
        ? LlmHttpSupport.asStringDynamicMap(candidates.first)
        : const <String, dynamic>{};

    final content = candidate['content'] is Map
        ? LlmHttpSupport.asStringDynamicMap(candidate['content'])
        : const <String, dynamic>{};
    final parts = content['parts'] is List ? content['parts'] as List : const [];

    final textBuffer = StringBuffer();
    final calls = <LlmToolCall>[];
    var callIdx = toolCallIndexOffset;

    for (final rawPart in parts) {
      if (rawPart is! Map) continue;
      final part = LlmHttpSupport.asStringDynamicMap(rawPart);
      if (part['text'] != null) {
        textBuffer.write(part['text'].toString());
      }
      if (part['functionCall'] is Map) {
        final fc = LlmHttpSupport.asStringDynamicMap(part['functionCall']);
        final name = fc['name']?.toString() ?? '';
        final id = fc['id']?.toString().trim();
        final resolvedId = (id != null && id.isNotEmpty)
            ? id
            : 'gemini_call_$callIdx';
        callIdx++;
        calls.add(
          LlmToolCall(
            id: resolvedId,
            name: name,
            arguments: LlmHttpSupport.asStringDynamicMap(fc['args']),
          ),
        );
      }
    }

    LlmUsage? usage;
    if (decoded['usageMetadata'] is Map) {
      final u = LlmHttpSupport.asStringDynamicMap(decoded['usageMetadata']);
      usage = LlmUsage(
        inputTokens: (u['promptTokenCount'] as num?)?.toInt(),
        outputTokens: (u['candidatesTokenCount'] as num?)?.toInt(),
        totalTokens: (u['totalTokenCount'] as num?)?.toInt(),
      );
    }

    return _GeminiParsedChunk(
      text: textBuffer.toString(),
      toolCalls: calls,
      finishReason: candidate['finishReason']?.toString(),
      usage: usage,
    );
  }
}

class _GeminiParsedChunk {
  const _GeminiParsedChunk({
    required this.text,
    required this.toolCalls,
    this.finishReason,
    this.usage,
  });

  final String text;
  final List<LlmToolCall> toolCalls;
  final String? finishReason;
  final LlmUsage? usage;
}
