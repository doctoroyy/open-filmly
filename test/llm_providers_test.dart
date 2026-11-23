import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/intelligence/smart_collection_repository.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/repositories/episode_repository.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/providers/intelligence_providers.dart';
import 'package:open_filmly/services/intelligence/media_agent_service.dart';
import 'package:open_filmly/services/library/library_auto_scan_service.dart';
import 'package:open_filmly/services/library/library_metadata_sync_service.dart';
import 'package:open_filmly/services/library/library_scanner_service.dart';
import 'package:open_filmly/services/llm/anthropic_llm_client.dart';
import 'package:open_filmly/services/llm/gemini_llm_client.dart';
import 'package:open_filmly/services/llm/llm_client.dart';
import 'package:open_filmly/services/llm/llm_client_factory.dart';
import 'package:open_filmly/services/llm/llm_provider_presets.dart';
import 'package:open_filmly/services/llm/llm_settings.dart';
import 'package:open_filmly/services/llm/llm_types.dart';
import 'package:open_filmly/services/llm/openai_llm_client.dart';
import 'package:open_filmly/services/metadata/intelligent_name_recognizer.dart';
import 'package:open_filmly/services/metadata/tmdb_metadata_service.dart';
import 'package:open_filmly/services/purchase/pro_entitlement_service.dart';

http.StreamedResponse _sseResponse(
  List<String> chunks, {
  int statusCode = 200,
}) {
  final byteStream = Stream<List<int>>.fromIterable(
    chunks.map(utf8.encode),
  );
  return http.StreamedResponse(
    byteStream,
    statusCode,
    headers: const {'content-type': 'text/event-stream; charset=utf-8'},
  );
}

http.Response _jsonResponse(
  Object body, {
  int statusCode = 200,
}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    statusCode,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}

void main() {
  group('LlmProviderPresets 与 LlmSettings', () {
    test('覆盖全部 11 个预设且字段完整准确', () {
      expect(LlmProviderPresets.all, hasLength(11));
      expect(
        LlmProviderPresets.all.map((p) => p.id),
        [
          'gemini',
          'openai',
          'anthropic',
          'deepseek',
          'openrouter',
          'qwen',
          'moonshot',
          'zhipu',
          'siliconflow',
          'ollama',
          'custom',
        ],
      );
      expect(LlmProviderPresets.gemini.kind, LlmProviderKind.gemini);
      expect(LlmProviderPresets.anthropic.kind, LlmProviderKind.anthropic);
      expect(LlmProviderPresets.ollama.requiresApiKey, isFalse);
      expect(LlmProviderPresets.custom.defaultBaseUrl, isEmpty);
      expect(LlmProviderPresets.custom.defaultModel, isEmpty);

      // 所有 11 个预设均可由 LlmClientFactory 正确构建对应适配器
      final dummyHttp = MockClient((_) async => _jsonResponse({}));
      for (final preset in LlmProviderPresets.all) {
        final client = LlmClientFactory.createFromCredential(
          providerId: preset.id,
          credential: LlmProviderCredential(
            apiKey: preset.requiresApiKey ? 'test-key' : '',
            baseUrl: preset.defaultBaseUrl.isEmpty
                ? 'https://custom.example.com/v1'
                : preset.defaultBaseUrl,
            model: preset.defaultModel.isEmpty
                ? 'custom-model'
                : preset.defaultModel,
          ),
          httpClient: dummyHttp,
        );
        expect(client, isNotNull, reason: 'preset ${preset.id} should build');
        switch (preset.kind) {
          case LlmProviderKind.gemini:
            expect(client, isA<GeminiLlmClient>());
          case LlmProviderKind.openaiCompatible:
            expect(client, isA<OpenAiLlmClient>());
          case LlmProviderKind.anthropic:
            expect(client, isA<AnthropicLlmClient>());
        }
      }
    });

    test('Ollama 无需 API Key，baseUrl 与 model 非空即判定已配置', () {
      const emptyOllama = LlmSettings(
        activeProviderId: 'ollama',
        providers: {
          'ollama': LlmProviderCredential(baseUrl: '', model: ''),
        },
      );
      expect(emptyOllama.isProviderConfigured('ollama'), isFalse);

      const configuredOllama = LlmSettings(
        activeProviderId: 'ollama',
        providers: {
          'ollama': LlmProviderCredential(
            baseUrl: 'http://localhost:11434/v1',
            model: 'llama3.2',
          ),
        },
      );
      expect(configuredOllama.isProviderConfigured('ollama'), isTrue);
      expect(configuredOllama.hasActiveProviderConfigured, isTrue);

      final client = LlmClientFactory.createActive(
        configuredOllama,
        httpClient: MockClient((_) async => _jsonResponse({})),
      );
      expect(client, isA<OpenAiLlmClient>());
      expect(client!.providerId, 'ollama');
      expect(client.model, 'llama3.2');
    });

    test('AppConfig.fromJson 自动迁移旧版 geminiApiKey 且不覆盖新版多模型设置', () {
      final migrated = AppConfig.fromJson(const {
        'geminiApiKey': 'legacy-gem-key-123',
      });
      expect(migrated.geminiApiKey, 'legacy-gem-key-123');
      expect(migrated.llm.activeProviderId, 'gemini');
      expect(migrated.llm.isProviderConfigured('gemini'), isTrue);
      expect(
        migrated.llm.activeCredential?.apiKey,
        'legacy-gem-key-123',
      );
      expect(
        migrated.llm.activeCredential?.model,
        'gemini-2.5-flash',
      );

      // 已存在新版 llm 配置时保留 activeProviderId
      final modern = AppConfig(
        geminiApiKey: 'legacy-gem-key-123',
        llm: const LlmSettings(
          activeProviderId: 'deepseek',
          providers: {
            'deepseek': LlmProviderCredential(
              apiKey: 'ds-key-abc',
              baseUrl: 'https://api.deepseek.com/v1',
              model: 'deepseek-chat',
            ),
          },
        ),
      );
      final restored = AppConfig.fromJson(modern.toJson());
      expect(restored.llm.activeProviderId, 'deepseek');
      expect(restored.llm.activeCredential?.apiKey, 'ds-key-abc');
      expect(restored.llm.activeCredential?.model, 'deepseek-chat');
    });
  });

  group('GeminiLlmClient', () {
    test('complete 使用 x-goog-api-key 请求头（绝不拼进 URL）并支持 tools 与 jsonMode', () async {
      Uri? capturedUri;
      Map<String, String>? capturedHeaders;
      Map<String, dynamic>? capturedBody;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedHeaders = request.headers;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return _jsonResponse({
          'candidates': [
            {
              'finishReason': 'STOP',
              'content': {
                'parts': [
                  {
                    'functionCall': {
                      'name': 'search_library',
                      'args': {'query': '星际穿越'},
                    },
                  },
                ],
              },
            },
          ],
          'usageMetadata': {
            'promptTokenCount': 12,
            'candidatesTokenCount': 8,
            'totalTokenCount': 20,
          },
        });
      });

      final client = GeminiLlmClient(
        apiKey: 'AIzaTestSecretKey999',
        model: 'gemini-2.5-flash',
        httpClient: mockClient,
      );

      final response = await client.complete(
        const LlmRequest(
          messages: [
            LlmMessage(role: LlmRole.system, text: '系统指令'),
            LlmMessage(role: LlmRole.user, text: '找星际穿越'),
            LlmMessage(
              role: LlmRole.assistant,
              toolCalls: [
                LlmToolCall(
                  id: 'c1',
                  name: 'search_library',
                  arguments: {'query': '星际穿越'},
                ),
              ],
            ),
            LlmMessage(
              role: LlmRole.tool,
              toolCallId: 'c1',
              toolName: 'search_library',
              text: '{"count":1}',
            ),
          ],
          tools: [
            LlmToolSpec(
              name: 'search_library',
              description: '检索媒体库',
              parameters: {
                'type': 'object',
                'properties': {
                  'query': {'type': 'string'},
                },
              },
            ),
          ],
          jsonMode: true,
          temperature: 0.1,
          maxOutputTokens: 512,
        ),
      );

      expect(
        capturedUri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent',
      );
      expect(capturedUri!.queryParameters.containsKey('key'), isFalse);
      expect(capturedUri.toString(), isNot(contains('AIzaTestSecretKey999')));
      expect(capturedHeaders!['x-goog-api-key'], 'AIzaTestSecretKey999');

      expect(
        capturedBody!['systemInstruction']['parts'][0]['text'],
        '系统指令',
      );
      expect(
        capturedBody!['generationConfig']['responseMimeType'],
        'application/json',
      );
      expect(
        capturedBody!['tools'][0]['functionDeclarations'][0]['name'],
        'search_library',
      );
      final contents = capturedBody!['contents'] as List;
      expect(contents.last['parts'][0]['functionResponse']['name'], 'search_library');
      expect(contents.last['parts'][0]['functionResponse']['response'], {'count': 1});

      expect(response.toolCalls, hasLength(1));
      expect(response.toolCalls.single.name, 'search_library');
      expect(response.toolCalls.single.arguments, {'query': '星际穿越'});
      expect(response.usage?.totalTokens, 20);
    });

    test('stream 解析 streamGenerateContent?alt=sse 增量文本与完成事件', () async {
      Uri? capturedUri;
      final mockClient = MockClient.streaming((request, _) async {
        capturedUri = request.url;
        expect(request.headers['x-goog-api-key'], 'AIzaStreamKey');
        return _sseResponse([
          'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': '你好，'}]}}]})}\n\n',
          'data: ${jsonEncode({'candidates': [{'content': {'parts': [{'text': '星际穿越！'}]}, 'finishReason': 'STOP'}]})}\n\n',
        ]);
      });

      final client = GeminiLlmClient(
        apiKey: 'AIzaStreamKey',
        model: 'gemini-2.5-flash',
        httpClient: mockClient,
      );

      final events = await client
          .stream(
            const LlmRequest(
              messages: [LlmMessage(role: LlmRole.user, text: '打招呼')],
            ),
          )
          .toList();

      expect(
        capturedUri.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
      );
      expect(capturedUri!.queryParameters.containsKey('key'), isFalse);
      final deltas = events.whereType<LlmTextDelta>().map((e) => e.delta).toList();
      expect(deltas, ['你好，', '星际穿越！']);
      final done = events.whereType<LlmDone>().single;
      expect(done.response.text, '你好，星际穿越！');
      expect(done.response.finishReason, 'STOP');
    });
  });

  group('OpenAiLlmClient', () {
    test('complete 请求体、tools/tool_calls 往返与 Ollama 无 Key 不发 Authorization', () async {
      Map<String, String>? ollamaHeaders;
      Map<String, dynamic>? capturedBody;

      final ollamaClient = OpenAiLlmClient(
        providerId: 'ollama',
        apiKey: '',
        baseUrl: 'http://localhost:11434/v1',
        model: 'llama3.2',
        requiresApiKey: false,
        httpClient: MockClient((request) async {
          ollamaHeaders = request.headers;
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResponse({
            'choices': [
              {
                'finish_reason': 'tool_calls',
                'message': {
                  'role': 'assistant',
                  'content': null,
                  'tool_calls': [
                    {
                      'id': 'call_abc',
                      'type': 'function',
                      'function': {
                        'name': 'recommend_media',
                        'arguments': '{"preference":"科幻"}',
                      },
                    },
                  ],
                },
              },
            ],
            'usage': {'prompt_tokens': 10, 'completion_tokens': 5, 'total_tokens': 15},
          });
        }),
      );

      final response = await ollamaClient.complete(
        const LlmRequest(
          messages: [
            LlmMessage(role: LlmRole.system, text: '你是助手'),
            LlmMessage(role: LlmRole.user, text: '推荐科幻片'),
            LlmMessage(
              role: LlmRole.assistant,
              toolCalls: [
                LlmToolCall(
                  id: 'call_prev',
                  name: 'get_watch_memory',
                  arguments: {},
                ),
              ],
            ),
            LlmMessage(
              role: LlmRole.tool,
              toolCallId: 'call_prev',
              toolName: 'get_watch_memory',
              text: '{"topGenres":["科幻"]}',
            ),
          ],
          tools: [
            LlmToolSpec(
              name: 'recommend_media',
              description: '推荐影片',
              parameters: {'type': 'object'},
            ),
          ],
          jsonMode: true,
        ),
      );

      expect(ollamaHeaders!.containsKey('Authorization'), isFalse);
      expect(capturedBody!['model'], 'llama3.2');
      expect(capturedBody!['response_format'], {'type': 'json_object'});
      expect(capturedBody!['tools'][0]['function']['name'], 'recommend_media');
      final sentMsgs = capturedBody!['messages'] as List;
      expect(sentMsgs[2]['tool_calls'][0]['id'], 'call_prev');
      expect(sentMsgs[3]['role'], 'tool');
      expect(sentMsgs[3]['tool_call_id'], 'call_prev');

      expect(response.toolCalls, hasLength(1));
      expect(response.toolCalls.single.id, 'call_abc');
      expect(response.toolCalls.single.name, 'recommend_media');
      expect(response.toolCalls.single.arguments, {'preference': '科幻'});
      expect(response.usage?.totalTokens, 15);
    });

    test('stream 解析增量 delta.content 与分片 delta.tool_calls 拼装', () async {
      final mockClient = MockClient.streaming((request, _) async {
        expect(request.url.toString(), 'https://api.openai.com/v1/chat/completions');
        expect(request.headers['Authorization'], 'Bearer sk-openai-test');
        return _sseResponse([
          'data: ${jsonEncode({'choices': [{'delta': {'content': '先查'}}]})}\n\n',
          'data: ${jsonEncode({'choices': [{'delta': {'content': '一下。'}}]})}\n\n',
          'data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'id': 'call_1', 'function': {'name': 'search_library', 'arguments': '{"qu'}}]}}]})}\n\n',
          'data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'arguments': 'ery":"盗梦'}}]}}]})}\n\n',
          'data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'arguments': '空间"}'}}]}, 'finish_reason': 'tool_calls'}]})}\n\n',
          'data: [DONE]\n\n',
        ]);
      });

      final client = OpenAiLlmClient(
        providerId: 'openai',
        apiKey: 'sk-openai-test',
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o-mini',
        httpClient: mockClient,
      );

      final events = await client
          .stream(
            const LlmRequest(
              messages: [LlmMessage(role: LlmRole.user, text: '找盗梦空间')],
            ),
          )
          .toList();

      expect(
        events.whereType<LlmTextDelta>().map((e) => e.delta).toList(),
        ['先查', '一下。'],
      );
      final toolEvents = events.whereType<LlmToolCallEvent>().toList();
      expect(toolEvents, hasLength(1));
      expect(toolEvents.single.call.id, 'call_1');
      expect(toolEvents.single.call.name, 'search_library');
      expect(toolEvents.single.call.arguments, {'query': '盗梦空间'});

      final done = events.whereType<LlmDone>().single;
      expect(done.response.text, '先查一下。');
      expect(done.response.toolCalls, hasLength(1));
      expect(done.response.finishReason, 'tool_calls');
    });
  });

  group('AnthropicLlmClient', () {
    test('complete 携带 x-api-key 与 anthropic-version 并处理 system 与 tool_use/tool_result', () async {
      Map<String, String>? capturedHeaders;
      Map<String, dynamic>? capturedBody;

      final client = AnthropicLlmClient(
        apiKey: 'sk-ant-test-key',
        model: 'claude-3-5-haiku-latest',
        httpClient: MockClient((request) async {
          expect(request.url.toString(), 'https://api.anthropic.com/v1/messages');
          capturedHeaders = request.headers;
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return _jsonResponse({
            'id': 'msg_1',
            'stop_reason': 'tool_use',
            'content': [
              {'type': 'text', 'text': '正在检索'},
              {
                'type': 'tool_use',
                'id': 'toolu_01',
                'name': 'library_overview',
                'input': {'scope': 'health'},
              },
            ],
            'usage': {'input_tokens': 30, 'output_tokens': 14},
          });
        }),
      );

      final response = await client.complete(
        const LlmRequest(
          messages: [
            LlmMessage(role: LlmRole.system, text: '严谨助理'),
            LlmMessage(role: LlmRole.user, text: '体检媒体库'),
            LlmMessage(
              role: LlmRole.assistant,
              toolCalls: [
                LlmToolCall(id: 't0', name: 'get_watch_memory', arguments: {}),
              ],
            ),
            LlmMessage(
              role: LlmRole.tool,
              toolCallId: 't0',
              toolName: 'get_watch_memory',
              text: '{"ok":true}',
            ),
          ],
          tools: [
            LlmToolSpec(
              name: 'library_overview',
              description: '媒体库体检',
              parameters: {'type': 'object'},
            ),
          ],
        ),
      );

      expect(capturedHeaders!['x-api-key'], 'sk-ant-test-key');
      expect(capturedHeaders!['anthropic-version'], '2023-06-01');
      expect(capturedBody!['system'], '严谨助理');
      expect(capturedBody!['tools'][0]['input_schema'], {'type': 'object'});
      final msgs = capturedBody!['messages'] as List;
      expect(msgs[1]['content'][0]['type'], 'tool_use');
      expect(msgs[2]['role'], 'user');
      expect(msgs[2]['content'][0]['type'], 'tool_result');
      expect(msgs[2]['content'][0]['tool_use_id'], 't0');

      expect(response.text, '正在检索');
      expect(response.toolCalls, hasLength(1));
      expect(response.toolCalls.single.id, 'toolu_01');
      expect(response.toolCalls.single.name, 'library_overview');
      expect(response.toolCalls.single.arguments, {'scope': 'health'});
      expect(response.usage?.totalTokens, 44);
    });

    test('stream 解析 content_block_start/delta/stop 与 message_delta/stop 事件流', () async {
      final client = AnthropicLlmClient(
        apiKey: 'sk-ant-stream',
        model: 'claude-3-5-haiku-latest',
        httpClient: MockClient.streaming((request, _) async {
          return _sseResponse([
            'event: message_start\ndata: ${jsonEncode({'type': 'message_start', 'message': {'usage': {'input_tokens': 25}}})}\n\n',
            'event: content_block_start\ndata: ${jsonEncode({'type': 'content_block_start', 'index': 0, 'content_block': {'type': 'text', 'text': ''}})}\n\n',
            'event: content_block_delta\ndata: ${jsonEncode({'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'text_delta', 'text': '收到，'}})}\n\n',
            'event: content_block_delta\ndata: ${jsonEncode({'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'text_delta', 'text': '马上查看。'}})}\n\n',
            'event: content_block_stop\ndata: ${jsonEncode({'type': 'content_block_stop', 'index': 0})}\n\n',
            'event: content_block_start\ndata: ${jsonEncode({'type': 'content_block_start', 'index': 1, 'content_block': {'type': 'tool_use', 'id': 'toolu_99', 'name': 'search_library', 'input': {}}})}\n\n',
            'event: content_block_delta\ndata: ${jsonEncode({'type': 'content_block_delta', 'index': 1, 'delta': {'type': 'input_json_delta', 'partial_json': '{"genre":'}})}\n\n',
            'event: content_block_delta\ndata: ${jsonEncode({'type': 'content_block_delta', 'index': 1, 'delta': {'type': 'input_json_delta', 'partial_json': '"科幻"}'}})}\n\n',
            'event: content_block_stop\ndata: ${jsonEncode({'type': 'content_block_stop', 'index': 1})}\n\n',
            'event: message_delta\ndata: ${jsonEncode({'type': 'message_delta', 'delta': {'stop_reason': 'tool_use'}, 'usage': {'output_tokens': 19}})}\n\n',
            'event: message_stop\ndata: ${jsonEncode({'type': 'message_stop'})}\n\n',
          ]);
        }),
      );

      final events = await client
          .stream(
            const LlmRequest(
              messages: [LlmMessage(role: LlmRole.user, text: '找科幻片')],
            ),
          )
          .toList();

      expect(
        events.whereType<LlmTextDelta>().map((e) => e.delta).toList(),
        ['收到，', '马上查看。'],
      );
      final toolEvents = events.whereType<LlmToolCallEvent>().toList();
      expect(toolEvents, hasLength(1));
      expect(toolEvents.single.call.id, 'toolu_99');
      expect(toolEvents.single.call.name, 'search_library');
      expect(toolEvents.single.call.arguments, {'genre': '科幻'});

      final done = events.whereType<LlmDone>().single;
      expect(done.response.text, '收到，马上查看。');
      expect(done.response.finishReason, 'tool_use');
      expect(done.response.usage?.inputTokens, 25);
      expect(done.response.usage?.outputTokens, 19);
      expect(done.response.usage?.totalTokens, 44);
    });
  });

  group('统一错误映射、Key 脱敏与取消令牌', () {
    test('401/403 -> auth, 429 -> rateLimit, 400 -> badRequest, 500 -> server 且绝不泄露 API Key', () async {
      const secretKey = 'sk-super-secret-leak-check';

      Future<LlmException> expectError(int statusCode, String rawBody) async {
        final client = OpenAiLlmClient(
          providerId: 'openai',
          apiKey: secretKey,
          baseUrl: 'https://api.openai.com/v1',
          model: 'gpt-4o-mini',
          httpClient: MockClient(
            (_) async => http.Response(rawBody, statusCode),
          ),
        );
        try {
          await client.testConnection();
          fail('Expected LlmException for HTTP $statusCode');
        } on LlmException catch (e) {
          expect(e.message, isNot(contains(secretKey)));
          expect(e.toString(), isNot(contains(secretKey)));
          return e;
        }
      }

      final e401 = await expectError(
        401,
        jsonEncode({'error': {'message': 'Incorrect API key: $secretKey'}}),
      );
      expect(e401.kind, LlmErrorKind.auth);
      expect(e401.statusCode, 401);

      final e403 = await expectError(403, '{}');
      expect(e403.kind, LlmErrorKind.auth);

      final e429 = await expectError(429, '{}');
      expect(e429.kind, LlmErrorKind.rateLimit);

      final e400 = await expectError(
        400,
        jsonEncode({'error': {'message': 'Bad parameter near $secretKey'}}),
      );
      expect(e400.kind, LlmErrorKind.badRequest);
      expect(e400.message, isNot(contains(secretKey)));

      final e503 = await expectError(503, '{}');
      expect(e503.kind, LlmErrorKind.server);
    });

    test('SocketException 映射为 network，TimeoutException 映射为 timeout', () async {
      final netClient = GeminiLlmClient(
        apiKey: 'AIzaNetTest',
        model: 'gemini-2.5-flash',
        httpClient: MockClient((_) async => throw const SocketException('offline')),
      );
      await expectLater(
        () => netClient.testConnection(),
        throwsA(
          isA<LlmException>().having((e) => e.kind, 'kind', LlmErrorKind.network),
        ),
      );

      final timeoutClient = AnthropicLlmClient(
        apiKey: 'sk-ant-timeout',
        model: 'claude-3-5-haiku-latest',
        requestTimeout: const Duration(milliseconds: 30),
        httpClient: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return _jsonResponse({});
        }),
      );
      await expectLater(
        () => timeoutClient.testConnection(),
        throwsA(
          isA<LlmException>().having((e) => e.kind, 'kind', LlmErrorKind.timeout),
        ),
      );
    });

    test('AgentCancellationToken 中途取消 SSE 流时立即结束且不报错', () async {
      final streamController = StreamController<List<int>>();
      final token = AgentCancellationToken();

      final client = OpenAiLlmClient(
        providerId: 'openai',
        apiKey: 'sk-cancel-test',
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o-mini',
        httpClient: MockClient.streaming((request, _) async {
          return http.StreamedResponse(
            streamController.stream,
            200,
            headers: const {'content-type': 'text/event-stream'},
          );
        }),
      );

      final events = <LlmStreamEvent>[];
      final done = Completer<void>();
      final sub = client
          .stream(
            LlmRequest(
              messages: const [LlmMessage(role: LlmRole.user, text: 'hello')],
              cancelToken: token,
            ),
          )
          .listen(
            events.add,
            onError: (Object e) => done.completeError(e),
            onDone: done.complete,
          );

      streamController.add(
        utf8.encode('data: ${jsonEncode({'choices': [{'delta': {'content': '首段'}}]})}\n\n'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      token.cancel();
      await done.future;
      await sub.cancel();
      await streamController.close();

      expect(events.whereType<LlmTextDelta>().single.delta, '首段');
      expect(events.whereType<LlmDone>(), isEmpty);
    });
  });

  group('AgentLoop / AgentSessionNotifier / IntelligentNameRecognizer 集成', () {
    test('AgentLoop 在 stream 未输出前失败时平滑回退 complete()，并在未解锁时返回 notEntitled', () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intel = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intel.close);

      final mediaRepo = MediaRepository(core);
      final progressRepo = PlaybackProgressRepository(core);
      final runRepo = AgentRunRepository(intel);
      final convRepo = AgentConversationRepository(intel);
      final service = MediaAgentService(
        mediaRepository: mediaRepo,
        progressRepository: progressRepo,
        runs: runRepo,
        collections: SmartCollectionRepository(intel),
      );
      await mediaRepo.upsert(
        const Media(
          id: 'm-1',
          title: '银翼杀手 2049',
          year: '2017',
          type: MediaType.movie,
          path: '/movies/br2049.mkv',
        ),
      );
      final registry = AgentToolRegistry(
        mediaRepository: mediaRepo,
        progressRepository: progressRepo,
        agentService: service,
      );

      // 0. 测试 OpenAI 客户端 SSE 流式 + 多轮工具调用在 AgentLoop 中的完整链路
      var round = 0;
      final openAiSseClient = OpenAiLlmClient(
        providerId: 'openai',
        apiKey: 'sk-loop-test',
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o-mini',
        httpClient: MockClient.streaming((request, _) async {
          round++;
          if (round == 1) {
            return _sseResponse([
              'data: ${jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'id': 'call_s', 'function': {'name': 'search_library', 'arguments': '{"query":"银翼杀手"}'}}]}, 'finish_reason': 'tool_calls'}]})}\n\n',
              'data: [DONE]\n\n',
            ]);
          }
          return _sseResponse([
            'data: ${jsonEncode({'choices': [{'delta': {'content': '找到《银翼杀手 2049》。'}}]})}\n\n',
            'data: [DONE]\n\n',
          ]);
        }),
      );
      final sseLoop = AgentLoop(
        registry: registry,
        llmClient: openAiSseClient,
        modeLabel: 'OpenAI · gpt-4o-mini',
      );
      final sseEvents = await sseLoop.runTurn(prompt: '找一下银翼杀手').toList();
      expect(round, 2);
      expect(sseEvents.whereType<AgentToolCallStartEvent>(), hasLength(1));
      expect(sseEvents.whereType<AgentTextDeltaEvent>().map((e) => e.delta).join(), '找到《银翼杀手 2049》。');
      expect(sseEvents.whereType<AgentTurnCompleteEvent>().single.resultItems, hasLength(1));

      // 1. 测试 stream 抛错前未输出 -> 回退 complete
      final fallbackClient = _FallbackLlmClient();
      final loop = AgentLoop(
        registry: registry,
        llmClient: fallbackClient,
        modeLabel: 'OpenAI · gpt-4o-mini',
      );
      final events = await loop.runTurn(prompt: '你好呀').toList();
      expect(fallbackClient.streamCalled, 1);
      expect(fallbackClient.completeCalled, 1);
      final complete = events.whereType<AgentTurnCompleteEvent>().single;
      expect(complete.finalText, '回退成功结果');

      // 2. 测试未解锁 AI Pro 时触发 notEntitled
      final lockedLoop = AgentLoop(
        registry: registry,
        llmClient: fallbackClient,
        isEntitled: false,
      );
      final lockedEvents = await lockedLoop
          .runTurn(prompt: '写一首关于电影的诗')
          .toList();
      final err = lockedEvents.whereType<AgentErrorEvent>().single;
      expect(err.kind, AgentErrorKind.notEntitled);
      expect(fallbackClient.completeCalled, 1); // 绝未发出网络请求

      // 3. 测试 AgentSessionNotifier 传递 errorKind 并支持 retryLastMessage()
      var shouldFail = true;
      final retryLoop = AgentLoop(
        registry: registry,
        llmClient: _ToggleErrorLlmClient(() => shouldFail),
      );
      final depsProvider = Provider<AgentSessionDependencies>(
        (ref) => AgentSessionDependencies(
          conversations: convRepo,
          runs: runRepo,
          resolveLoop: () async => retryLoop,
          resolveAgentService: () async => service,
          hasApiKey: true,
          modeLabel: 'DeepSeek · deepseek-chat',
          activeProviderId: 'deepseek',
          activeModel: 'deepseek-chat',
        ),
      );
      final sessionProvider =
          NotifierProvider<AgentSessionNotifier, AgentSessionState>(
            () => AgentSessionNotifier(depsProvider),
          );
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(sessionProvider.notifier);
      await notifier.sendMessage('推荐两部悬疑电影');
      var session = container.read(sessionProvider);
      expect(session.errorKind, AgentErrorKind.rateLimit);
      expect(session.activeProviderId, 'deepseek');
      expect(session.activeModel, 'deepseek-chat');

      shouldFail = false;
      await notifier.retryLastMessage();
      session = container.read(sessionProvider);
      expect(session.errorKind, isNull);
      expect(session.errorMessage, isNull);
      expect(session.messages.last.content, '重试成功回复');
    });

    test('IntelligentNameRecognizer 未配置或未解锁时静默返回 null，配置后返回解析结果', () async {
      final recognizer = IntelligentNameRecognizer(http.Client());
      final unconfigured = await recognizer.recognize('The.Matrix.1999.mkv');
      expect(unconfigured, isNull);

      final mockLlm = _FixedJsonLlmClient(
        jsonEncode({
          'cleanTitle': 'Stranger Things',
          'mediaType': 'tv',
          'year': '2016',
          'confidence': 0.92,
        }),
      );
      final locked = await recognizer.recognize(
        '怪奇物语.S01E01.1080p.mkv',
        llmClient: mockLlm,
        isEntitled: false,
      );
      expect(locked, isNull);

      final recognized = await recognizer.recognize(
        '怪奇物语.S01E01.1080p.mkv',
        llmClient: mockLlm,
        isEntitled: true,
      );
      expect(recognized, isNotNull);
      expect(recognized!.cleanTitle, 'Stranger Things');
      expect(recognized.mediaType, 'tv');
      expect(recognized.confidence, 0.92);
    });

    test('intelligence_providers 正确计算 AiAccess 状态与多模型切换', () async {
      final fakeGateway = _DummyIapGateway();
      final container = ProviderContainer(
        overrides: [
          tmdbHttpClientProvider.overrideWithValue(
            MockClient((_) async => _jsonResponse({})),
          ),
          inAppPurchaseGatewayProvider.overrideWithValue(fakeGateway),
          configProvider.overrideWithBuild(
            (ref, _) async => const AppConfig(
              llm: LlmSettings(
                activeProviderId: 'ollama',
                providers: {
                  'ollama': LlmProviderCredential(
                    baseUrl: 'http://localhost:11434/v1',
                    model: 'llama3.2',
                  ),
                },
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(configProvider.future);
      expect(container.read(aiAccessProvider), AiAccess.ready);
      expect(container.read(llmClientProvider)?.providerId, 'ollama');

      // 开发者模式模拟未购买 -> aiAccessProvider 立即切换为 locked
      container.read(proEntitlementProvider.notifier).setSimulateLocked(true);
      expect(container.read(aiAccessProvider), AiAccess.locked);
    });

    test('QA 复验：Gemini SSE 上游错误与 400 API_KEY_INVALID 正确抛出 auth 且坏帧不泄密', () async {
      const customSecret = 'my-custom-provider-token-xyz';

      // 1. Gemini HTTP 400 API_KEY_INVALID -> auth
      final geminiBadKey = GeminiLlmClient(
        apiKey: customSecret,
        model: 'gemini-2.5-flash',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'code': 400,
                'message': 'API key not valid. Please pass a valid API key.',
                'status': 'INVALID_ARGUMENT',
                'details': [
                  {'reason': 'API_KEY_INVALID'},
                ],
              },
            }),
            400,
          ),
        ),
      );
      await expectLater(
        () => geminiBadKey.testConnection(),
        throwsA(
          isA<LlmException>()
              .having((e) => e.kind, 'kind', LlmErrorKind.auth)
              .having((e) => e.message, 'message', isNot(contains(customSecret))),
        ),
      );

      // 2. Gemini 单行 SSE data 错误帧不被 catch(_) 吞掉，而是直接映射为 LlmException(auth)
      final geminiSseErr = GeminiLlmClient(
        apiKey: customSecret,
        model: 'gemini-2.5-flash',
        httpClient: MockClient.streaming((_, _) async {
          return _sseResponse([
            'data: ${jsonEncode({'error': {'code': 400, 'message': 'API key not valid. Key=$customSecret'}})}\n\n',
          ]);
        }),
      );
      await expectLater(
        () => geminiSseErr
            .stream(
              const LlmRequest(
                messages: [LlmMessage(role: LlmRole.user, text: 'hi')],
              ),
            )
            .toList(),
        throwsA(
          isA<LlmException>()
              .having((e) => e.kind, 'kind', LlmErrorKind.auth)
              .having((e) => e.message, 'message', isNot(contains(customSecret))),
        ),
      );

      // 3. OpenAI / Anthropic SSE 坏 JSON 帧封装为 LlmException 且不抛出裸 FormatException
      for (final client in <LlmClient>[
        OpenAiLlmClient(
          providerId: 'custom',
          apiKey: customSecret,
          baseUrl: 'https://custom.example.com/v1',
          model: 'my-model',
          httpClient: MockClient.streaming((_, _) async {
            return _sseResponse(['data: {corrupted_json\n\n']);
          }),
        ),
        AnthropicLlmClient(
          apiKey: customSecret,
          model: 'claude-3-5-haiku-latest',
          httpClient: MockClient.streaming((_, _) async {
            return _sseResponse([
              'event: content_block_delta\ndata: {broken_json\n\n',
            ]);
          }),
        ),
      ]) {
        await expectLater(
          () => client
              .stream(
                const LlmRequest(
                  messages: [LlmMessage(role: LlmRole.user, text: 'hi')],
                ),
              )
              .toList(),
          throwsA(
            isA<LlmException>()
                .having((e) => e.kind, 'kind', LlmErrorKind.unknown)
                .having(
                  (e) => e.message,
                  'message',
                  isNot(contains(customSecret)),
                ),
          ),
        );
      }

      // 4. 流底层抛错包含自定义 Key 时也严格脱敏
      final streamErrController = StreamController<List<int>>();
      final streamErrClient = OpenAiLlmClient(
        providerId: 'custom',
        apiKey: customSecret,
        baseUrl: 'https://custom.example.com/v1',
        model: 'my-model',
        httpClient: MockClient.streaming((_, _) async {
          return http.StreamedResponse(
            streamErrController.stream,
            200,
            headers: const {'content-type': 'text/event-stream'},
          );
        }),
      );
      final streamFuture = streamErrClient
          .stream(
            const LlmRequest(
              messages: [LlmMessage(role: LlmRole.user, text: 'hi')],
            ),
          )
          .toList();
      streamErrController.addError(Exception('leak $customSecret'));
      await expectLater(
        streamFuture,
        throwsA(
          isA<LlmException>().having(
            (e) => e.message,
            'message',
            isNot(contains(customSecret)),
          ),
        ),
      );
      await streamErrController.close();
    });

    test('QA 复验：AgentLoop 对自定义 Provider Key 脱敏且 stopGeneration 不挂起 sendMessage', () async {
      const customSecret = 'custom-provider-secret-7788';
      final core = AppDatabase(NativeDatabase.memory());
      final intel = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intel.close);

      final mediaRepo = MediaRepository(core);
      final progressRepo = PlaybackProgressRepository(core);
      final runRepo = AgentRunRepository(intel);
      final convRepo = AgentConversationRepository(intel);
      final service = MediaAgentService(
        mediaRepository: mediaRepo,
        progressRepository: progressRepo,
        runs: runRepo,
        collections: SmartCollectionRepository(intel),
      );
      final registry = AgentToolRegistry(
        mediaRepository: mediaRepo,
        progressRepository: progressRepo,
        agentService: service,
      );

      // 1. AgentLoop 兜底脱敏自定义 Key
      final leakingLoop = AgentLoop(
        registry: registry,
        llmClient: _ThrowingRawClient('raw failure with $customSecret'),
        apiKeyForSanitize: customSecret,
      );
      final errEvents = await leakingLoop.runTurn(prompt: '你好').toList();
      final errEvent = errEvents.whereType<AgentErrorEvent>().single;
      expect(errEvent.message, isNot(contains(customSecret)));

      // 2. stopGeneration() 在流式输出中途被调用时，await notifier.sendMessage() 立即结束不挂起
      final hangingLoop = AgentLoop(
        registry: registry,
        llmClient: _HangingStreamLlmClient(),
      );
      final depsProvider = Provider<AgentSessionDependencies>(
        (ref) => AgentSessionDependencies(
          conversations: convRepo,
          runs: runRepo,
          resolveLoop: () async => hangingLoop,
          resolveAgentService: () async => service,
          hasApiKey: true,
          modeLabel: 'OpenAI · gpt-4o-mini',
        ),
      );
      final sessionProvider =
          NotifierProvider<AgentSessionNotifier, AgentSessionState>(
            () => AgentSessionNotifier(depsProvider),
          );
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(sessionProvider.notifier);
      final sendFuture = notifier.sendMessage('帮我分析媒体库');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(container.read(sessionProvider).isRunning, isTrue);

      notifier.stopGeneration();
      await sendFuture.timeout(const Duration(seconds: 2));
      final stoppedState = container.read(sessionProvider);
      expect(stoppedState.isRunning, isFalse);
      expect(stoppedState.messages.last.content, '部分内容');
    });

    test('QA 复验：LibraryAutoScanService 默认未授权时不调用 LLM，显式授权后才调用', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final mediaRepo = MediaRepository(db);
      final episodeRepo = EpisodeRepository(db);

      await mediaRepo.upsert(
        const Media(
          id: 'm-scan-1',
          title: 'The.Matrix.1999.1080p.mkv',
          year: '1999',
          type: MediaType.movie,
          path: '/movies/The.Matrix.1999.1080p.mkv',
        ),
      );

      var llmRequests = 0;
      final mockHttp = MockClient((request) async {
        if (request.url.host.contains('openai.com')) {
          llmRequests++;
          return _jsonResponse({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'cleanTitle': 'The Matrix',
                    'mediaType': 'movie',
                    'year': '1999',
                    'confidence': 0.95,
                  }),
                },
              },
            ],
          });
        }
        return _jsonResponse({'results': const []});
      });

      final sync = LibraryMetadataSyncService(
        mediaRepo,
        TmdbMetadataService(mockHttp, baseUri: Uri.parse('https://tmdb.test')),
        IntelligentNameRecognizer(mockHttp),
        episodeRepo,
      );
      final autoScan = LibraryAutoScanService(
        LibraryScannerService(mediaRepo, episodeRepo),
        sync,
        mediaRepo,
        episodeRepo,
      );

      const config = AppConfig(
        tmdbApiKey: 'tmdb-key',
        llm: LlmSettings(
          activeProviderId: 'openai',
          providers: {
            'openai': LlmProviderCredential(
              apiKey: 'sk-auto-scan-test',
              baseUrl: 'https://api.openai.com/v1',
              model: 'gpt-4o-mini',
            ),
          },
        ),
      );

      // 默认 aiEntitled=false：绝不触发 LLM 请求
      await autoScan.run(config);
      expect(llmRequests, 0);

      // 显式 aiEntitled=true：触发 LLM 清洗识别
      await autoScan.run(config, aiEntitled: true);
      expect(llmRequests, 1);
    });
  });
}

class _FallbackLlmClient implements LlmClient {
  int streamCalled = 0;
  int completeCalled = 0;

  @override
  String get model => 'gpt-4o-mini';

  @override
  String get providerId => 'openai';

  @override
  Future<LlmResponse> complete(LlmRequest request) async {
    completeCalled++;
    return const LlmResponse(text: '回退成功结果');
  }

  @override
  Stream<LlmStreamEvent> stream(LlmRequest request) async* {
    streamCalled++;
    throw const LlmException(
      kind: LlmErrorKind.server,
      message: '流式通道暂不可用',
    );
  }

  @override
  Future<void> testConnection() async {}
}

class _ToggleErrorLlmClient implements LlmClient {
  _ToggleErrorLlmClient(this._shouldFail);

  final bool Function() _shouldFail;

  @override
  String get model => 'deepseek-chat';

  @override
  String get providerId => 'deepseek';

  @override
  Future<LlmResponse> complete(LlmRequest request) async {
    if (_shouldFail()) {
      throw const LlmException(
        kind: LlmErrorKind.rateLimit,
        message: '请求限流',
        statusCode: 429,
      );
    }
    return const LlmResponse(text: '重试成功回复');
  }

  @override
  Stream<LlmStreamEvent> stream(LlmRequest request) async* {
    if (_shouldFail()) {
      throw const LlmException(
        kind: LlmErrorKind.rateLimit,
        message: '请求限流',
        statusCode: 429,
      );
    }
    yield const LlmTextDelta('重试成功回复');
    yield const LlmDone(LlmResponse(text: '重试成功回复'));
  }

  @override
  Future<void> testConnection() async {}
}

class _FixedJsonLlmClient implements LlmClient {
  _FixedJsonLlmClient(this._text);

  final String _text;

  @override
  String get model => 'qwen-plus';

  @override
  String get providerId => 'qwen';

  @override
  Future<LlmResponse> complete(LlmRequest request) async =>
      LlmResponse(text: _text);

  @override
  Stream<LlmStreamEvent> stream(LlmRequest request) async* {
    yield LlmTextDelta(_text);
    yield LlmDone(LlmResponse(text: _text));
  }

  @override
  Future<void> testConnection() async {}
}

class _DummyIapGateway implements InAppPurchaseGateway {
  @override
  Stream<List<PurchaseDetails>> get purchaseStream => const Stream.empty();

  @override
  Future<bool> isAvailable() async => false;

  @override
  Future<ProductDetailsResponse> queryProductDetails(
    Set<String> identifiers,
  ) async {
    return ProductDetailsResponse(
      productDetails: const [],
      notFoundIDs: identifiers.toList(growable: false),
    );
  }

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async =>
      false;

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {}

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {}
}

class _ThrowingRawClient implements LlmClient {
  _ThrowingRawClient(this.message);

  final String message;

  @override
  String get model => 'custom-model';

  @override
  String get providerId => 'custom';

  @override
  Future<LlmResponse> complete(LlmRequest request) async =>
      throw Exception(message);

  @override
  Stream<LlmStreamEvent> stream(LlmRequest request) async* {
    throw Exception(message);
  }

  @override
  Future<void> testConnection() async {}
}

class _HangingStreamLlmClient implements LlmClient {
  @override
  String get model => 'gpt-4o-mini';

  @override
  String get providerId => 'openai';

  @override
  Future<LlmResponse> complete(LlmRequest request) async =>
      const LlmResponse(text: 'ok');

  @override
  Stream<LlmStreamEvent> stream(LlmRequest request) async* {
    yield const LlmTextDelta('部分内容');
    await Completer<void>().future;
  }

  @override
  Future<void> testConnection() async {}
}
