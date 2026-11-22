import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_asset_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/intelligence/smart_collection_repository.dart';
import 'package:open_filmly/data/intelligence/watch_event_repository.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/models/playback_progress.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/services/intelligence/agent_event.dart';
import 'package:open_filmly/services/intelligence/agent_loop.dart';
import 'package:open_filmly/services/intelligence/agent_session_controller.dart';
import 'package:open_filmly/services/intelligence/agent_tool_registry.dart';
import 'package:open_filmly/services/intelligence/media_agent_service.dart';
import 'package:open_filmly/services/intelligence/personal_memory_service.dart';

Future<({
  AppDatabase core,
  IntelligenceDatabase intelligence,
  MediaRepository mediaRepository,
  PlaybackProgressRepository progressRepository,
  AgentConversationRepository conversationRepository,
  AgentRunRepository runRepository,
  SmartCollectionRepository collectionRepository,
  PersonalMemoryService personalMemory,
  MediaAgentService agentService,
  AgentToolRegistry registry,
})> _createFixture() async {
  final core = AppDatabase(NativeDatabase.memory());
  final intelligence = IntelligenceDatabase.inMemory();
  final mediaRepository = MediaRepository(core);
  final progressRepository = PlaybackProgressRepository(core);
  final conversationRepository = AgentConversationRepository(intelligence);
  final runRepository = AgentRunRepository(intelligence);
  final collectionRepository = SmartCollectionRepository(intelligence);
  final personalMemory = PersonalMemoryService(
    events: WatchEventRepository(intelligence),
    assets: IntelligenceAssetRepository(intelligence),
    mediaRepository: mediaRepository,
  );

  await mediaRepository.upsert(
    Media(
      id: 'movie-1',
      title: '星际穿越',
      year: '2014',
      type: MediaType.movie,
      path: '/movies/Interstellar.2014.1080p.mkv',
      fullPath: '/movies/Interstellar.2014.1080p.mkv',
      posterPath: '/poster-interstellar.jpg',
      rating: '9.4',
      genres: const ['科幻', '冒险'],
      overview: '穿越虫洞寻找人类新家园的科幻史诗。',
      detailsJson: jsonEncode({
        'genres': ['科幻', '冒险'],
        'overview': '穿越虫洞寻找人类新家园的科幻史诗。',
      }),
    ),
  );
  await mediaRepository.upsert(
    Media(
      id: 'movie-2',
      title: '盗梦空间',
      year: '2010',
      type: MediaType.movie,
      path: '/movies/Inception.2010.mkv',
      fullPath: '/movies/Inception.2010.mkv',
      posterPath: '/poster-inception.jpg',
      rating: '9.3',
      genres: const ['科幻', '悬疑'],
      overview: '潜入梦境深处植入想法。',
      detailsJson: jsonEncode({
        'genres': ['科幻', '悬疑'],
        'overview': '潜入梦境深处植入想法。',
      }),
    ),
  );
  await progressRepository.save(
    PlaybackProgress(
      mediaId: 'movie-2',
      position: const Duration(minutes: 42),
      duration: const Duration(minutes: 148),
      updatedAt: DateTime(2026, 11, 20, 21),
    ),
  );

  final agentService = MediaAgentService(
    mediaRepository: mediaRepository,
    progressRepository: progressRepository,
    runs: runRepository,
    collections: collectionRepository,
  );
  final registry = AgentToolRegistry(
    mediaRepository: mediaRepository,
    progressRepository: progressRepository,
    agentService: agentService,
    personalMemory: personalMemory,
    collections: collectionRepository,
  );

  return (
    core: core,
    intelligence: intelligence,
    mediaRepository: mediaRepository,
    progressRepository: progressRepository,
    conversationRepository: conversationRepository,
    runRepository: runRepository,
    collectionRepository: collectionRepository,
    personalMemory: personalMemory,
    agentService: agentService,
    registry: registry,
  );
}

void main() {
  group('AgentSlashCommands', () {
    test('解析 6 个标准斜杠命令与参数', () {
      final find = AgentSlashCommands.parse('/find 科幻');
      expect(find?.type, AgentSlashCommandType.find);
      expect(find?.argument, '科幻');

      final audit = AgentSlashCommands.parse('/AUDIT');
      expect(audit?.type, AgentSlashCommandType.audit);
      expect(audit?.argument, '');

      final recommend = AgentSlashCommands.parse('/recommend 悬疑');
      expect(recommend?.type, AgentSlashCommandType.recommend);
      expect(recommend?.argument, '悬疑');

      expect(
        AgentSlashCommands.parse('/rename 星际')?.type,
        AgentSlashCommandType.rename,
      );
      expect(
        AgentSlashCommands.parse('/memory')?.type,
        AgentSlashCommandType.memory,
      );
      expect(
        AgentSlashCommands.parse('/clear')?.type,
        AgentSlashCommandType.clear,
      );
      expect(AgentSlashCommands.parse('/unknown'), isNull);
      expect(AgentSlashCommands.parse('普通提问'), isNull);
    });

    test('按前缀过滤斜杠命令提示列表', () {
      expect(AgentSlashCommands.matchSuggestions('/'), hasLength(6));
      expect(
        AgentSlashCommands.matchSuggestions('/re').map((s) => s.command),
        ['/recommend', '/rename'],
      );
      expect(AgentSlashCommands.matchSuggestions('/find 科幻'), isEmpty);
      expect(AgentSlashCommands.matchSuggestions('科幻'), isEmpty);
    });
  });

  group('AgentToolRegistry', () {
    test('注册 10 个正交工具并产出带 posterPath 的结果与审批提案', () async {
      final fx = await _createFixture();
      addTearDown(fx.core.close);
      addTearDown(fx.intelligence.close);

      expect(fx.registry.tools.map((t) => t.name), [
        'search_library',
        'get_media_detail',
        'library_overview',
        'get_watch_memory',
        'recommend_media',
        'search_dialogue',
        'list_collections',
        'propose_smart_collection',
        'propose_fix_metadata',
        'propose_library_maintenance',
      ]);
      expect(fx.registry.functionDeclarations, hasLength(10));

      final search = await fx.registry.invoke('search_library', {
        'query': '星际',
      });
      expect(search.success, isTrue);
      expect(search.resultItems, hasLength(1));
      expect(search.resultItems.single.mediaId, 'movie-1');
      expect(search.resultItems.single.posterPath, '/poster-interstellar.jpg');

      final proposal = await fx.registry.invoke('propose_smart_collection', {
        'collectionName': '诺兰科幻',
        'query': '科幻',
      });
      expect(proposal.success, isTrue);
      expect(proposal.plan, isNotNull);
      expect(proposal.plan!.operation, MediaAgentOperation.smartCollection);
      // 写操作工具绝不静默落库
      expect(await fx.collectionRepository.list(), isEmpty);
    });
  });

  group('AgentLoop（双引擎统一协议）', () {
    test('本地模式通过斜杠命令与自然语言产出统一 AgentEvent 流', () async {
      final fx = await _createFixture();
      addTearDown(fx.core.close);
      addTearDown(fx.intelligence.close);

      final loop = AgentLoop(registry: fx.registry);
      expect(loop.hasApiKey, isFalse);
      expect(loop.modeLabel, '本地模式');

      final findEvents = await loop.runTurn(prompt: '/find 科幻').toList();
      expect(findEvents.whereType<AgentThinkingEvent>(), isNotEmpty);
      expect(findEvents.whereType<AgentToolCallStartEvent>(), hasLength(1));
      expect(findEvents.whereType<AgentToolCallResultEvent>(), hasLength(1));
      expect(findEvents.whereType<AgentTextDeltaEvent>(), isNotEmpty);
      final complete = findEvents.whereType<AgentTurnCompleteEvent>().single;
      expect(complete.toolTraces, hasLength(1));
      expect(complete.resultItems, hasLength(2));
      expect(complete.plan, isNull);

      // 破坏性删除意图改为只读检查，绝不删文件
      final deleteEvents = await loop
          .runTurn(prompt: '帮我删除所有重复文件')
          .toList();
      final deleteComplete =
          deleteEvents.whereType<AgentTurnCompleteEvent>().single;
      expect(deleteComplete.toolTraces.single.toolName, 'library_overview');
      expect(deleteComplete.finalText, contains('不会静默删除'));

      // 无法识别的自由自然语言引导配置 Key
      final unknownEvents = await loop
          .runTurn(prompt: '给我写一首关于宇宙尽头的十四行诗')
          .toList();
      final errorEvent = unknownEvents.whereType<AgentErrorEvent>().single;
      expect(errorEvent.isMissingKey, isTrue);
    });

    test('在线模式执行多轮 ReAct Function Calling 循环并产出审批计划', () async {
      final fx = await _createFixture();
      addTearDown(fx.core.close);
      addTearDown(fx.intelligence.close);

      var round = 0;
      http.Response jsonOk(Map<String, dynamic> payload) => http.Response.bytes(
        utf8.encode(jsonEncode(payload)),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
      final mockClient = MockClient((request) async {
        round++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(request.headers['x-goog-api-key'], 'test-gemini-key');

        if (round == 1) {
          return jsonOk({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'functionCall': {
                        'name': 'search_library',
                        'args': {'genre': '科幻'},
                      },
                    },
                  ],
                },
              },
            ],
          });
        }

        if (round == 2) {
          final contents = body['contents'] as List;
          expect(contents.last['parts'].first['functionResponse'], isNotNull);
          return jsonOk({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'functionCall': {
                        'name': 'propose_smart_collection',
                        'args': {
                          'collectionName': '高分科幻夜',
                          'query': '科幻',
                        },
                      },
                    },
                  ],
                },
              },
            ],
          });
        }

        return jsonOk({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': '已检索到 2 部高分科幻片，并为你生成「高分科幻夜」合集方案。'},
                ],
              },
            },
          ],
        });
      });

      final loop = AgentLoop(
        registry: fx.registry,
        geminiApiKey: 'test-gemini-key',
        httpClient: mockClient,
      );
      expect(loop.hasApiKey, isTrue);
      expect(loop.modeLabel, 'Gemini 2.5 Flash');

      final events = await loop
          .runTurn(prompt: '帮我找出科幻片并建一个高分科幻夜合集')
          .toList();

      expect(round, 3);
      expect(events.whereType<AgentToolCallStartEvent>(), hasLength(2));
      expect(events.whereType<AgentToolCallResultEvent>(), hasLength(2));
      expect(events.whereType<AgentPlanProposalEvent>(), hasLength(1));
      final complete = events.whereType<AgentTurnCompleteEvent>().single;
      expect(
        complete.toolTraces.map((t) => t.toolName),
        ['search_library', 'propose_smart_collection'],
      );
      expect(complete.resultItems, hasLength(2));
      expect(complete.plan, isNotNull);
      expect(complete.finalText, contains('高分科幻夜'));
    });

    test('支持在中途通过 AgentCancellationToken 优雅停止生成', () async {
      final fx = await _createFixture();
      addTearDown(fx.core.close);
      addTearDown(fx.intelligence.close);

      final neverCompletes = Completer<http.Response>();
      final mockClient = MockClient((_) => neverCompletes.future);

      final loop = AgentLoop(
        registry: fx.registry,
        geminiApiKey: 'test-key',
        httpClient: mockClient,
      );
      final token = AgentCancellationToken();
      final events = <AgentEvent>[];

      final future = loop
          .runTurn(prompt: '帮我分析媒体库', cancelToken: token)
          .listen(events.add)
          .asFuture<void>();

      await Future<void>.delayed(const Duration(milliseconds: 20));
      token.cancel();
      await future;

      expect(events.whereType<AgentErrorEvent>(), isEmpty);
      expect(events.whereType<AgentTurnCompleteEvent>(), isEmpty);
    });
  });

  group('AgentSessionNotifier（会话持久化与审批闭环）', () {
    test('发送消息、持久化 toolTraces、审批执行计划与会话管理', () async {
      final fx = await _createFixture();
      addTearDown(fx.core.close);
      addTearDown(fx.intelligence.close);

      final loop = AgentLoop(registry: fx.registry);
      final depsProvider = Provider<AgentSessionDependencies>(
        (ref) => AgentSessionDependencies(
          conversations: fx.conversationRepository,
          runs: fx.runRepository,
          resolveLoop: () async => loop,
          resolveAgentService: () async => fx.agentService,
          hasApiKey: false,
          modeLabel: '本地模式',
        ),
      );
      final sessionProvider =
          NotifierProvider<AgentSessionNotifier, AgentSessionState>(
            () => AgentSessionNotifier(depsProvider),
          );

      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(sessionProvider.notifier);

      // 1. 发送 /find 并验证持久化 toolTraces 与 posterPath
      await notifier.sendMessage('/find 科幻');
      var state = container.read(sessionProvider);
      expect(state.conversationId, isNotNull);
      expect(state.messages, hasLength(2));
      expect(state.messages.last.toolTraces, hasLength(1));
      expect(state.messages.last.toolTraces.single.toolName, 'search_library');
      expect(state.messages.last.resultItems, hasLength(2));
      expect(
        state.messages.last.resultItems.first.posterPath,
        isNotNull,
      );

      final firstConvId = state.conversationId!;
      await notifier.renameSession(firstConvId, '科幻检索');
      expect(
        container.read(sessionProvider).activeConversation?.title,
        '科幻检索',
      );

      // 2. 生成写操作审批计划并点击批准执行
      await notifier.sendMessage('帮我建一个「科幻精选」智能合集');
      state = container.read(sessionProvider);
      final planId = state.messages.last.planId;
      expect(planId, isNotNull);
      final pendingRun = state.planRuns[planId!];
      expect(pendingRun?.status, MediaAgentRunStatus.planned);
      expect(await fx.collectionRepository.list(), isEmpty);

      await notifier.approvePlan(pendingRun!.plan);
      state = container.read(sessionProvider);
      expect(state.planRuns[planId]?.status, MediaAgentRunStatus.succeeded);
      final savedCollections = await fx.collectionRepository.list();
      expect(savedCollections, hasLength(1));
      expect(savedCollections.single.name, '科幻精选');

      // 3. 切换会话与持久化回放验证
      await notifier.sendMessage('/clear');
      expect(container.read(sessionProvider).conversationId, isNull);
      expect(container.read(sessionProvider).messages, isEmpty);

      await notifier.selectSession(firstConvId);
      state = container.read(sessionProvider);
      expect(state.messages, hasLength(4));
      expect(state.messages[1].toolTraces, hasLength(1));
      expect(state.planRuns[planId]?.status, MediaAgentRunStatus.succeeded);

      // 4. 取消审批计划
      await notifier.sendMessage('/rename');
      final renamePlanId = container.read(sessionProvider).messages.last.planId!;
      final renameRun = container.read(sessionProvider).planRuns[renamePlanId]!;
      await notifier.cancelPlan(renameRun.plan);
      expect(
        container.read(sessionProvider).planRuns[renamePlanId]?.status,
        MediaAgentRunStatus.cancelled,
      );

      // 5. 删除会话
      await notifier.deleteSession(firstConvId);
      expect(container.read(sessionProvider).conversationId, isNull);
      expect(container.read(sessionProvider).conversations, isEmpty);
    });
  });
}
