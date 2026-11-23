import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/models/app_config.dart';
import 'package:open_filmly/features/config/ai_provider_settings_page.dart';
import 'package:open_filmly/features/config/config_page.dart';
import 'package:open_filmly/features/intelligence/ask_filmly_page.dart';
import 'package:open_filmly/features/intelligence/companion_sheet.dart';
import 'package:open_filmly/features/intelligence/media_agent_page.dart';
import 'package:open_filmly/features/intelligence/widgets/agent_markdown_view.dart';
import 'package:open_filmly/providers/data_providers.dart';
import 'package:open_filmly/providers/intelligence_providers.dart';
import 'package:open_filmly/services/intelligence/media_context_service.dart';
import 'package:open_filmly/services/intelligence/semantic_search_service.dart';
import 'package:open_filmly/services/intelligence/transcript_service.dart';
import 'package:open_filmly/services/llm/llm_provider_presets.dart';
import 'package:open_filmly/services/llm/llm_settings.dart';
import 'package:open_filmly/services/llm/llm_types.dart';
import 'package:open_filmly/services/purchase/pro_entitlement_service.dart';

/// 用于在单测中控制流式事件与校验重试/停止行为的假会话控制器。
class _ControllableAgentSessionNotifier extends AgentSessionNotifier {
  _ControllableAgentSessionNotifier(
    super.depsProvider, {
    required this.initialState,
  });

  final AgentSessionState initialState;

  int sendCalls = 0;
  int retryCalls = 0;
  int stopCalls = 0;
  final List<String> sentPrompts = [];

  @override
  AgentSessionState build() => initialState;

  void setTestState(AgentSessionState next) {
    state = next;
  }

  @override
  Future<void> sendMessage(String text) async {
    sendCalls++;
    sentPrompts.add(text);
  }

  @override
  Future<void> retryLastMessage() async {
    retryCalls++;
  }

  @override
  void stopGeneration() {
    stopCalls++;
    state = state.copyWith(isRunning: false, liveThinkingText: null);
  }
}

class _FakeMediaContextService extends MediaContextService {
  _FakeMediaContextService({
    required TranscriptService transcripts,
    required this.onAnswer,
  }) : super(transcripts);

  final Future<CompanionResponse> Function(String question) onAnswer;

  @override
  Future<CompanionResponse> answer({
    required String assetId,
    required String question,
    required int positionMs,
  }) {
    return onAnswer(question);
  }
}

void main() {
  late AppDatabase appDb;
  late IntelligenceDatabase intelligenceDb;

  setUp(() {
    appDb = AppDatabase(NativeDatabase.memory());
    intelligenceDb = IntelligenceDatabase.inMemory();
  });

  tearDown(() async {
    await intelligenceDb.close();
    await appDb.close();
  });

  GoRouter buildTestRouter({
    required Widget home,
    String initialLocation = '/',
    void Function(String)? onVisitedRoute,
  }) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(path: '/', builder: (_, _) => home),
        GoRoute(
          path: '/config',
          builder: (_, _) {
            onVisitedRoute?.call('/config');
            return const ConfigPage();
          },
        ),
        GoRoute(
          path: '/config/ai',
          builder: (_, _) {
            onVisitedRoute?.call('/config/ai');
            return const AiProviderSettingsPage();
          },
        ),
        GoRoute(
          path: '/intelligence',
          builder: (_, _) {
            onVisitedRoute?.call('/intelligence');
            return const Scaffold(body: Text('intelligence'));
          },
        ),
      ],
    );
  }

  group('AiProviderSettingsPage 与 ConfigPage 多模型设置测试', () {
    testWidgets('展示全部 11 个服务商预设，Ollama 免 API Key 提示正确并可切换模型 Chip 与自由输入', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [databaseProvider.overrideWithValue(appDb)],
          child: const MaterialApp(home: AiProviderSettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      // 确认 11 个预设全部渲染
      expect(LlmProviderPresets.all.length, 11);
      for (final preset in LlmProviderPresets.all) {
        expect(
          find.byKey(Key('ai_provider_item_${preset.id}')),
          findsOneWidget,
          reason: '预设 ${preset.displayName} 应显示在服务商列表中',
        );
      }

      // 默认 API Key 为遮罩状态，点击切换明文
      final keyField = tester.widget<TextField>(
        find.byKey(const Key('ai_provider_api_key_input')),
      );
      expect(keyField.obscureText, isTrue);

      await tester.tap(find.byKey(const Key('ai_provider_toggle_obscure')));
      await tester.pumpAndSettle();
      final revealedField = tester.widget<TextField>(
        find.byKey(const Key('ai_provider_api_key_input')),
      );
      expect(revealedField.obscureText, isFalse);

      // 切换到 OpenAI，验证默认 Base URL 与快捷模型 Chip 选择 + 自由文本输入
      await tester.tap(find.byKey(const Key('ai_provider_item_openai')));
      await tester.pumpAndSettle();

      final baseUrlField = tester.widget<TextField>(
        find.byKey(const Key('ai_provider_base_url_input')),
      );
      expect(baseUrlField.controller?.text, LlmProviderPresets.openai.defaultBaseUrl);

      await tester.tap(find.byKey(const Key('ai_provider_model_chip_gpt-4o')));
      await tester.pumpAndSettle();
      final modelFieldAfterChip = tester.widget<TextField>(
        find.byKey(const Key('ai_provider_model_input')),
      );
      expect(modelFieldAfterChip.controller?.text, 'gpt-4o');

      await tester.enterText(
        find.byKey(const Key('ai_provider_model_input')),
        'gpt-4.5-preview',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('ai_provider_model_input')))
            .controller
            ?.text,
        'gpt-4.5-preview',
      );

      // 切换到 Ollama 本地，显示“本地服务无需 API Key”提示
      await tester.tap(find.byKey(const Key('ai_provider_item_ollama')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ai_provider_no_key_notice')), findsOneWidget);
      expect(find.textContaining('本地服务无需 API Key'), findsOneWidget);

      // Ollama 不填 API Key 也能保存并激活
      await tester.tap(find.byKey(const Key('ai_provider_save_button')));
      await tester.pumpAndSettle();

      final saved = await appDb
          .select(appDb.configEntries)
          .get();
      expect(saved, isNotEmpty);
      expect(find.textContaining('已保存并切换至 Ollama 本地'), findsOneWidget);
    });

    testWidgets('测试连接支持展示成功延迟与 401 中文错误提示（不泄露 Key），且保存生效', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var returnUnauthorized = false;
      final mockHttp = MockClient((request) async {
        if (returnUnauthorized) {
          return http.Response(
            jsonEncode({
              'error': {'message': 'Invalid key sk-secret-999999999999'},
            }),
            401,
          );
        }
        return http.Response(
          jsonEncode({
            'id': 'chatcmpl-test',
            'choices': [
              {
                'message': {'role': 'assistant', 'content': 'ok'},
              },
            ],
          }),
          200,
        );
      });

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(appDb),
          tmdbHttpClientProvider.overrideWithValue(mockHttp),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: AiProviderSettingsPage()),
        ),
      );
      await tester.pumpAndSettle();

      // 窄屏 iOS 布局下切换 DeepSeek 并填入测试 Key
      await tester.tap(find.byKey(const Key('ai_provider_item_deepseek')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('ai_provider_api_key_input')),
        'sk-secret-999999999999',
      );
      await tester.pumpAndSettle();

      // 先测试连接成功
      await tester.ensureVisible(
        find.byKey(const Key('ai_provider_test_button')),
      );
      await tester.tap(find.byKey(const Key('ai_provider_test_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ai_provider_test_status')), findsOneWidget);
      expect(find.textContaining('连接成功'), findsOneWidget);
      expect(find.textContaining('ms'), findsOneWidget);

      // 模拟 401 失败并验证中文错误提示与密钥脱敏
      returnUnauthorized = true;
      await tester.tap(find.byKey(const Key('ai_provider_test_button')));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('ai_provider_test_status')),
          matching: find.textContaining('API Key 无效或无访问权限'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('ai_provider_test_status')),
          matching: find.textContaining('sk-secret-999999999999'),
        ),
        findsNothing,
      );

      // 保存并验证激活服务商切换为 deepseek
      await tester.ensureVisible(
        find.byKey(const Key('ai_provider_save_button')),
      );
      await tester.tap(find.byKey(const Key('ai_provider_save_button')));
      await tester.pumpAndSettle();

      final llmSettings = container.read(llmSettingsProvider);
      expect(llmSettings.activeProviderId, 'deepseek');
      expect(llmSettings.isProviderConfigured('deepseek'), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ConfigPage 移除单一 Gemini Key 输入框并替换为 /config/ai 入口与开发者调试开关', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final visited = <String>[];
      final router = buildTestRouter(
        home: const ConfigPage(),
        onVisitedRoute: visited.add,
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            configProvider.overrideWithBuild(
              (ref, _) async => const AppConfig(
                llm: LlmSettings(
                  activeProviderId: 'openai',
                  providers: {
                    'openai': LlmProviderCredential(
                      apiKey: 'sk-openai-test',
                      baseUrl: 'https://api.openai.com/v1',
                      model: 'gpt-4o',
                    ),
                  },
                ),
              ),
            ),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Gemini API Key（可选）'), findsNothing);
      expect(find.byKey(const Key('config_ai_service_entry')), findsOneWidget);
      expect(find.text('OpenAI · gpt-4o'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(const Key('dev_simulate_locked_switch')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.byKey(const Key('dev_simulate_locked_switch')),
        findsOneWidget,
      );

      // 滚回顶部后点击 AI 服务入口进入 /config/ai
      await tester.scrollUntilVisible(
        find.byKey(const Key('config_ai_service_entry')),
        -300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('config_ai_service_entry')));
      await tester.pumpAndSettle();

      expect(visited, contains('/config/ai'));
      expect(find.byType(AiProviderSettingsPage), findsOneWidget);
    });
  });

  group('MediaAgentPage Markdown、切换器、5类错误卡与快捷键测试', () {
    testWidgets('使用 MarkdownBody 完整渲染标题、加粗、列表与代码块，流式未闭合符号不抛异常', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final conversations = AgentConversationRepository(intelligenceDb);
      await conversations.create(id: 'md-chat', title: 'Markdown 测试');
      await conversations.appendMessage(
        conversationId: 'md-chat',
        id: 'md-user',
        role: AgentConversationRole.user,
        content: '总结媒体库',
      );
      await conversations.appendMessage(
        conversationId: 'md-chat',
        id: 'md-model',
        role: AgentConversationRole.model,
        content:
            '# 媒体库报告\n\n包含 **高分科幻片** 与 `4K HDR` 片源：\n- 盗梦空间\n- 星际穿越\n\n```dart\nprint("Filmly");\n```',
      );

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            mediaByIdProvider.overrideWith((ref, id) async => null),
          ],
          child: const MaterialApp(
            home: MediaAgentPage(conversationId: 'md-chat'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 验证使用 MarkdownBody 渲染，保留了结构化排版而非暴力剔除符号
      expect(find.byType(MarkdownBody), findsOneWidget);
      final mdWidget = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      expect(mdWidget.selectable, isTrue);
      expect(find.text('媒体库报告'), findsOneWidget);
      expect(
        find.textContaining('高分科幻片', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('print("Filmly");', findRichText: true),
        findsOneWidget,
      );

      // 直接验证流式未闭合 Markdown 符号容错渲染不抛出异常
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AgentMarkdownView(
              data: '## 流式输出\n**未闭合加粗\n```dart\nfinal x = 1;',
              isStreaming: true,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MarkdownBody), findsOneWidget);
    });

    testWidgets('顶栏 Provider Chip 支持弹出快速切换面板并切换已配置服务商', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await appDb.into(appDb.configEntries).insertOnConflictUpdate(
        ConfigEntriesCompanion.insert(
          key: 'app_config',
          value: jsonEncode(
            const AppConfig(
              llm: LlmSettings(
                activeProviderId: 'gemini',
                providers: {
                  'gemini': LlmProviderCredential(
                    apiKey: 'gm-key',
                    baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
                    model: 'gemini-2.5-flash',
                  ),
                  'openai': LlmProviderCredential(
                    apiKey: 'oa-key',
                    baseUrl: 'https://api.openai.com/v1',
                    model: 'gpt-4o-mini',
                  ),
                },
              ),
            ).toJson(),
          ),
        ),
      );

      final router = buildTestRouter(home: const MediaAgentPage());
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            mediaByIdProvider.overrideWith((ref, id) async => null),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('agent_provider_chip')), findsOneWidget);
      expect(find.text('Gemini · gemini-2.5-flash'), findsOneWidget);

      await tester.tap(find.byKey(const Key('agent_provider_chip')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('agent_provider_switcher')), findsOneWidget);
      expect(find.byKey(const Key('agent_switch_provider_openai')), findsOneWidget);

      await tester.tap(find.byKey(const Key('agent_switch_provider_openai')));
      await tester.pumpAndSettle();

      expect(find.text('OpenAI · gpt-4o-mini'), findsOneWidget);
    });

    testWidgets('5 类 AgentErrorKind 结构化错误卡片与直达按钮交互正确', (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dummyDepsProvider = Provider<AgentSessionDependencies>(
        (ref) => AgentSessionDependencies(
          conversations: AgentConversationRepository(intelligenceDb),
          runs: AgentRunRepository(intelligenceDb),
          resolveLoop: () => throw UnimplementedError(),
          resolveAgentService: () => throw UnimplementedError(),
          hasApiKey: true,
          modeLabel: 'Gemini · gemini-2.5-flash',
        ),
      );

      Future<void> pumpErrorKind(
        AgentErrorKind kind,
        String msg, {
        required Future<void> Function(_ControllableAgentSessionNotifier)
        verify,
      }) async {
        late _ControllableAgentSessionNotifier notifier;
        final router = buildTestRouter(home: const MediaAgentPage());
        addTearDown(router.dispose);

        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [
              databaseProvider.overrideWithValue(appDb),
              intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
              developerUnlockEnabledProvider.overrideWithValue(false),
              agentSessionProvider.overrideWith(() {
                notifier = _ControllableAgentSessionNotifier(
                  dummyDepsProvider,
                  initialState: AgentSessionState(
                    hasApiKey: true,
                    modeLabel: 'Gemini · gemini-2.5-flash',
                    errorKind: kind,
                    errorMessage: msg,
                    isErrorMissingKey: kind == AgentErrorKind.notConfigured,
                  ),
                );
                return notifier;
              }),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('agent_error_card')), findsOneWidget);
        expect(find.byKey(const Key('agent_error_text')), findsOneWidget);
        expect(find.text(msg), findsOneWidget);
        await verify(notifier);
      }

      // 1. auth -> 前往 AI 设置 (/config/ai)
      await pumpErrorKind(
        AgentErrorKind.auth,
        'API Key 无效或无权限',
        verify: (_) async {
          await tester.tap(
            find.byKey(const Key('agent_error_action_settings')),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AiProviderSettingsPage), findsOneWidget);
        },
      );

      // 2. rateLimit -> 重试 + 切换模型
      await pumpErrorKind(
        AgentErrorKind.rateLimit,
        '请求限流，配额耗尽',
        verify: (notifier) async {
          expect(
            find.byKey(const Key('agent_error_action_retry')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('agent_error_action_switch_model')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('agent_error_action_switch_model')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('agent_provider_switcher')),
            findsOneWidget,
          );
          await tester.tap(find.byIcon(Icons.close_rounded).last);
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('agent_error_action_retry')));
          await tester.pumpAndSettle();
          expect(notifier.retryCalls, 1);
        },
      );

      // 3. network & timeout -> 重试
      await pumpErrorKind(
        AgentErrorKind.network,
        '网络不可达',
        verify: (notifier) async {
          await tester.tap(find.byKey(const Key('agent_error_action_retry')));
          await tester.pumpAndSettle();
          expect(notifier.retryCalls, 1);
        },
      );
      await pumpErrorKind(
        AgentErrorKind.timeout,
        '代理超时',
        verify: (notifier) async {
          await tester.tap(find.byKey(const Key('agent_error_action_retry')));
          await tester.pumpAndSettle();
          expect(notifier.retryCalls, 1);
        },
      );

      // 4. notConfigured -> 配置 AI 服务 (/config/ai)
      await pumpErrorKind(
        AgentErrorKind.notConfigured,
        '请前往 AI 设置配置 API Key 或连接本地模型',
        verify: (_) async {
          expect(find.text('配置 AI 服务'), findsOneWidget);
          await tester.tap(
            find.byKey(const Key('agent_error_action_settings')),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AiProviderSettingsPage), findsOneWidget);
        },
      );

      // 5. notEntitled -> 立即解锁 Pro (AiProPaywallSheet)
      await pumpErrorKind(
        AgentErrorKind.notEntitled,
        '尚未解锁 AI Pro',
        verify: (_) async {
          await tester.tap(
            find.byKey(const Key('agent_error_action_unlock_pro')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);
        },
      );
    });

    testWidgets('桌面快捷键支持 Enter 发送、Shift+Enter 换行、Esc 停止生成，以及空态与会话切换', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dummyDepsProvider = Provider<AgentSessionDependencies>(
        (ref) => AgentSessionDependencies(
          conversations: AgentConversationRepository(intelligenceDb),
          runs: AgentRunRepository(intelligenceDb),
          resolveLoop: () => throw UnimplementedError(),
          resolveAgentService: () => throw UnimplementedError(),
          hasApiKey: false,
          modeLabel: '本地模式',
        ),
      );

      late _ControllableAgentSessionNotifier notifier;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            agentSessionProvider.overrideWith(() {
              notifier = _ControllableAgentSessionNotifier(
                dummyDepsProvider,
                initialState: const AgentSessionState(
                  hasApiKey: false,
                  modeLabel: '本地模式',
                ),
              );
              return notifier;
            }),
          ],
          child: const MaterialApp(home: MediaAgentPage()),
        ),
      );
      await tester.pumpAndSettle();

      // 确认空态显示
      expect(find.byKey(const Key('agent_conversation_empty')), findsOneWidget);

      final inputFinder = find.byKey(const Key('agent_request_input'));
      await tester.tap(inputFinder);
      await tester.pump();
      await tester.enterText(inputFinder, '第一行');
      await tester.pump();

      // Shift+Enter 插入换行但不发送
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(notifier.sendCalls, 0);
      final tfAfterShiftEnter = tester.widget<TextField>(inputFinder);
      expect(tfAfterShiftEnter.controller?.text, contains('\n'));

      // 纯 Enter 直接发送并清空输入框
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(notifier.sendCalls, 1);
      expect(notifier.sentPrompts.single, '第一行');
      expect(tester.widget<TextField>(inputFinder).controller?.text, isEmpty);

      // 模拟流式生成态，验证生成脉冲与 Esc 停止生成
      notifier.setTestState(
        AgentSessionState(
          hasApiKey: true,
          modeLabel: 'OpenAI · gpt-4o',
          isRunning: true,
          liveText: '正在输出 **Markdown**',
          messages: [
            AgentConversationMessage(
              id: 'u1',
              conversationId: 'c1',
              role: AgentConversationRole.user,
              content: '你好',
              sequence: 1,
              status: AgentConversationMessageStatus.complete,
              createdAt: DateTime(2026, 11, 23),
            ),
          ],
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const Key('agent_streaming_indicator')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('agent_stop_button')), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(notifier.stopCalls, 1);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('空态与多会话历史之间切换并支持点击新对话返回空态', (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final conversations = AgentConversationRepository(intelligenceDb);
      await conversations.create(id: 'conv-a', title: '科幻片推荐');
      await conversations.appendMessage(
        conversationId: 'conv-a',
        id: 'a-user',
        role: AgentConversationRole.user,
        content: '推荐科幻电影',
      );
      await conversations.appendMessage(
        conversationId: 'conv-a',
        id: 'a-model',
        role: AgentConversationRole.model,
        content: '推荐《星际穿越》。',
      );

      await conversations.create(id: 'conv-b', title: '媒体库体检');
      await conversations.appendMessage(
        conversationId: 'conv-b',
        id: 'b-user',
        role: AgentConversationRole.user,
        content: '/audit',
      );
      await conversations.appendMessage(
        conversationId: 'conv-b',
        id: 'b-model',
        role: AgentConversationRole.model,
        content: '未发现重复文件。',
      );

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            mediaByIdProvider.overrideWith((ref, id) async => null),
          ],
          child: const MaterialApp(home: MediaAgentPage()),
        ),
      );
      await tester.pumpAndSettle();

      // 初始为空态，左侧栏显示两条会话记录
      expect(find.byKey(const Key('agent_conversation_empty')), findsOneWidget);
      expect(find.byKey(const Key('agent_conversation_conv-a')), findsOneWidget);
      expect(find.byKey(const Key('agent_conversation_conv-b')), findsOneWidget);

      // 切换到会话 A
      await tester.tap(find.byKey(const Key('agent_conversation_conv-a')));
      await tester.pumpAndSettle();
      expect(find.text('推荐《星际穿越》。'), findsOneWidget);

      // 切换到会话 B
      await tester.tap(find.byKey(const Key('agent_conversation_conv-b')));
      await tester.pumpAndSettle();
      expect(find.text('未发现重复文件。'), findsOneWidget);

      // 点击新对话回到空态
      await tester.tap(find.byKey(const Key('agent_new_conversation')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('agent_conversation_empty')), findsOneWidget);
    });

    testWidgets('iOS 横竖屏与键盘弹起避让不溢出', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
          ],
          child: const MaterialApp(home: MediaAgentPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 模拟横屏紧凑视口与键盘弹出
      tester.view.physicalSize = const Size(844, 390);
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('agent_request_input')), findsOneWidget);
      expect(find.byKey(const Key('agent_provider_chip')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('CompanionSheet 与 AskFilmlyPage Pro 门控及错误体验测试', () {
    testWidgets('CompanionSheet 未解锁时展示解锁卡片并弹出付费墙；已解锁可区分未配置与异常', (
      tester,
    ) async {
      // 1. 未解锁状态
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            developerUnlockEnabledProvider.overrideWithValue(false),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CompanionSheet(
                assetId: 'asset-1',
                positionMs: 65000,
                title: '星际穿越',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('companion_pro_gate')), findsOneWidget);
      expect(
        find.byKey(const Key('companion_unlock_pro_button')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('companion_unlock_pro_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);

      // 2. 已解锁但未配置 Key，且模拟网络异常
      final transcripts = TranscriptService(intelligenceDb);
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            developerUnlockEnabledProvider.overrideWithValue(true),
            mediaContextServiceProvider.overrideWithValue(
              _FakeMediaContextService(
                transcripts: transcripts,
                onAnswer: (_) => Future<CompanionResponse>.error(
                  const SocketException('network unreachable'),
                ),
              ),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: CompanionSheet(
                assetId: 'asset-1',
                positionMs: 65000,
                title: '星际穿越',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('companion_not_configured_banner')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const Key('companion_question_input')),
        '他是谁？',
      );
      await tester.tap(find.byKey(const Key('companion_send_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('companion_error_card')), findsOneWidget);
      expect(find.textContaining('网络不可达'), findsOneWidget);
      expect(
        find.byKey(const Key('companion_error_retry_button')),
        findsOneWidget,
      );
    });

    testWidgets('AskFilmlyPage 未解锁展示 Pro 门控；已解锁展示错误引导与前往 /config/ai', (
      tester,
    ) async {
      // 1. 未解锁状态
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            developerUnlockEnabledProvider.overrideWithValue(false),
          ],
          child: const MaterialApp(home: AskFilmlyPage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ask_filmly_pro_gate')), findsOneWidget);
      await tester.tap(find.byKey(const Key('ask_filmly_unlock_pro_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ai_pro_paywall_sheet')), findsOneWidget);

      // 2. 已解锁且搜索抛 LlmException(auth) 时显示前往 AI 设置并跳转
      final router = buildTestRouter(
        home: const AskFilmlyPage(initialQuery: '雨夜'),
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(appDb),
            intelligenceDatabaseProvider.overrideWithValue(intelligenceDb),
            developerUnlockEnabledProvider.overrideWithValue(true),
            askFilmlyProvider.overrideWith(
              (ref, query) => Future<List<AskFilmlyResult>>.error(
                const LlmException(
                  kind: LlmErrorKind.auth,
                  statusCode: 401,
                  message: 'API Key 无效，请更新配置',
                ),
              ),
            ),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('ask_filmly_error_card')), findsOneWidget);
      expect(find.text('API Key 无效，请更新配置'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('ask_filmly_error_settings_button')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AiProviderSettingsPage), findsOneWidget);
    });
  });
}
