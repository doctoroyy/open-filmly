import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/agent_conversation_repository.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_asset_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/intelligence/intelligence_search_repository.dart';
import 'package:open_filmly/data/intelligence/media_technical_profile_repository.dart';
import 'package:open_filmly/data/intelligence/smart_collection_repository.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/models/playback_progress.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/services/intelligence/agent_conversation_service.dart';
import 'package:open_filmly/services/intelligence/agent_tools.dart';
import 'package:open_filmly/services/intelligence/content_segment_service.dart';
import 'package:open_filmly/services/intelligence/library_intelligence_indexer.dart';
import 'package:open_filmly/services/intelligence/local_embedding_service.dart';
import 'package:open_filmly/services/intelligence/local_rule_agent_planner.dart';
import 'package:open_filmly/services/intelligence/media_agent_service.dart';
import 'package:open_filmly/services/intelligence/media_probe_service.dart';
import 'package:open_filmly/services/intelligence/offline_media_agent_engine.dart';
import 'package:open_filmly/services/intelligence/semantic_search_service.dart';
import 'package:open_filmly/services/intelligence/subtitle_ingest_service.dart';
import 'package:open_filmly/services/intelligence/transcript_service.dart';

/// Practical Media Agent suite: real fixture library + shipped tools/planner
/// /offline engine / plan lifecycle / durable conversation — no mocked unit SUT.
void main() {
  late AppDatabase core;
  late IntelligenceDatabase intelligence;
  late MediaRepository mediaRepository;
  late PlaybackProgressRepository progressRepository;
  late Directory fixtureDir;
  late File videoWithSub;
  late File videoNoSub;

  setUp(() async {
    core = AppDatabase(NativeDatabase.memory());
    intelligence = IntelligenceDatabase.inMemory();
    mediaRepository = MediaRepository(core);
    progressRepository = PlaybackProgressRepository(core);
    fixtureDir = await Directory.systemTemp.createTemp(
      'filmly-agent-practical-',
    );
    videoWithSub = File('${fixtureDir.path}/Rain.Night.mkv');
    await videoWithSub.writeAsString('video');
    await File('${fixtureDir.path}/Rain.Night.chs.srt').writeAsString('''
1
00:00:01,000 --> 00:00:03,000
他在雨夜的长安城门等待
''');
    videoNoSub = File('${fixtureDir.path}/Silent.Movie.720p.mkv');
    await videoNoSub.writeAsString('video');

    await mediaRepository.upsert(
      Media(
        id: videoWithSub.path,
        title: '雨夜长安',
        year: '2022',
        type: MediaType.movie,
        path: videoWithSub.path,
        fullPath: videoWithSub.path,
        fileHash: 'hash-rain',
        posterPath: '/posters/rain.jpg',
        rating: '8.2',
        overview: '长安雨夜故事',
        genres: const ['悬疑', '古装'],
        detailsJson: '{"genres":["悬疑","古装"]}',
        dateAdded: '2020-01-01T00:00:00.000Z',
      ),
    );
    await mediaRepository.upsert(
      Media(
        id: videoNoSub.path,
        title: 'Silent 720p',
        year: '2021',
        type: MediaType.movie,
        path: videoNoSub.path,
        fullPath: videoNoSub.path,
        fileHash: 'hash-silent',
        detailsJson: '{"genres":["Sci-Fi"]}',
        dateAdded: '2020-01-01T00:00:00.000Z',
      ),
    );
    await mediaRepository.upsert(
      const Media(
        id: 'dup-a',
        title: 'Duplicate A',
        year: '2020',
        type: MediaType.movie,
        path: '/Movies/dup-a.mkv',
        fileHash: 'same-dup',
        detailsJson: '{"genres":["Action"]}',
      ),
    );
    await mediaRepository.upsert(
      const Media(
        id: 'dup-b',
        title: 'Duplicate B',
        year: '2020',
        type: MediaType.movie,
        path: '/Movies/dup-b.mkv',
        fileHash: 'same-dup',
        detailsJson: '{"genres":["Action"]}',
      ),
    );
  });

  tearDown(() async {
    await core.close();
    await intelligence.close();
    if (await fixtureDir.exists()) {
      await fixtureDir.delete(recursive: true);
    }
  });

  test(
    'AgentTools returns grounded stats, health, duplicates, missingSubtitles',
    () async {
      final stats = await AgentTools.execute(
        name: 'get_library_stats',
        arguments: const {},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
      );
      expect(stats['totalCount'], 4);
      expect(stats['movieCount'], 4);
      expect(stats['unwatchedCount'], 4);

      final health = await AgentTools.execute(
        name: 'inspect_metadata_health',
        arguments: const {},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
      );
      expect(health['totalChecked'], 4);
      expect(health['missingPosterCount'], greaterThan(0));
      expect(health['missingOverviewCount'], greaterThan(0));
      expect(health['samples'], isA<List>());

      final duplicates = await AgentTools.execute(
        name: 'inspect_media_issues',
        arguments: const {'issueType': 'duplicates'},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
      );
      expect(duplicates['foundCount'], 1);
      expect(
        ((duplicates['items'] as List).single as Map)['issue'],
        contains('2 个文件'),
      );

      final missingSubs = await AgentTools.execute(
        name: 'inspect_media_issues',
        arguments: const {'issueType': 'missingSubtitles'},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
      );
      expect(missingSubs['foundCount'], greaterThanOrEqualTo(1));
      final titles = (missingSubs['items'] as List)
          .map((item) => (item as Map)['title'])
          .toList();
      expect(titles, contains('Silent 720p'));

      await mediaRepository.upsert(
        const Media(
          id: 'course-lesson',
          title: '01 Array 方法',
          year: '',
          type: MediaType.movie,
          path: '/offline/course/01-array.mp4',
          detailsJson: '{"genres":[]}',
        ),
      );
      final libraryDoctor = await AgentTools.execute(
        name: 'inspect_library_health',
        arguments: const {},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
      );
      expect(libraryDoctor['totalChecked'], 5);
      expect(libraryDoctor['unclassifiedMediaCount'], 1);
      expect(libraryDoctor['confirmedIssueCount'], greaterThanOrEqualTo(2));
      expect(libraryDoctor['candidateCount'], greaterThanOrEqualTo(2));
      expect(libraryDoctor['unavailableCheckCount'], greaterThanOrEqualTo(1));
      expect(libraryDoctor['readOnly'], isTrue);

      final findings = (libraryDoctor['findings'] as List).cast<Map>();
      expect(
        findings.where(
          (item) =>
              item['id'] == 'course-lesson' && item['category'] == 'metadata',
        ),
        isEmpty,
      );
      expect(
        findings.map((item) => item['category']),
        containsAll(['duplicates', 'metadata', 'subtitles', 'quality']),
      );
      expect(
        findings.map((item) => item['evidence']),
        containsAll(['confirmed', 'candidate', 'unavailable']),
      );
      expect(findings.every((item) => !item.containsKey('path')), isTrue);

      final doctorResults = AgentTools.resultItemsFor(
        name: 'inspect_library_health',
        payload: libraryDoctor,
      );
      expect(doctorResults, isNotEmpty);
      expect(
        doctorResults.map((item) => item.evidence),
        contains(AgentResultEvidence.confirmed),
      );
      expect(doctorResults.map((item) => item.category), contains('重复媒体'));
    },
  );

  test(
    'preferred subtitle inspection separates unavailable, image-only, and ready text',
    () async {
      final profiles = MediaTechnicalProfileRepository(intelligence);
      final probe = MediaProbeService(
        assets: IntelligenceAssetRepository(intelligence),
        profiles: profiles,
        runner: (_) async => throw StateError('must remain read-only'),
      );

      final unavailable = await AgentTools.execute(
        name: 'inspect_media_issues',
        arguments: const {
          'issueType': 'missingPreferredTextSubtitles',
          'targetLanguage': 'zh-CN',
          'searchQuery': 'Silent 720p',
        },
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        mediaProbeService: probe,
      );
      expect(unavailable['foundCount'], 1);
      expect(
        ((unavailable['items'] as List).single as Map)['readinessState'],
        'unavailable',
      );
      expect(
        ((unavailable['items'] as List).single as Map)['evidence'],
        'unavailable',
      );

      await profiles.upsert(
        MediaTechnicalProfile(
          id: 'silent-profile',
          assetId: 'silent-profile',
          mediaId: videoNoSub.path,
          status: 'succeeded',
          subtitleTracks: const [
            MediaTechnicalTrack(
              kind: 'subtitle',
              codec: 'hdmv_pgs_subtitle',
              language: 'zho',
            ),
          ],
          probedAt: DateTime.utc(2026, 7, 25),
        ),
      );
      final imageOnly = await AgentTools.execute(
        name: 'inspect_media_issues',
        arguments: const {
          'issueType': 'missingPreferredTextSubtitles',
          'targetLanguage': 'zh-CN',
          'searchQuery': 'Silent 720p',
        },
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        mediaProbeService: probe,
      );
      final imageOnlyItem = (imageOnly['items'] as List).single as Map;
      expect(imageOnlyItem['readinessState'], 'imageOnly');
      expect(imageOnlyItem['evidence'], 'candidate');
      expect(imageOnlyItem['recommendation'], contains('OCR'));
      expect(imageOnlyItem.containsKey('path'), isFalse);

      await profiles.upsert(
        MediaTechnicalProfile(
          id: 'rain-profile',
          assetId: 'rain-profile',
          mediaId: videoWithSub.path,
          status: 'succeeded',
          subtitleTracks: const [
            MediaTechnicalTrack(
              kind: 'subtitle',
              codec: 'ass',
              language: 'zho',
            ),
          ],
          probedAt: DateTime.utc(2026, 7, 25),
        ),
      );
      final ready = await AgentTools.execute(
        name: 'inspect_media_issues',
        arguments: const {
          'issueType': 'missingPreferredTextSubtitles',
          'targetLanguage': 'zh-CN',
          'searchQuery': '雨夜长安',
        },
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        mediaProbeService: probe,
      );
      expect(ready['foundCount'], 0);
      expect(ready['readyCount'], 1);

      final resultItems = AgentTools.resultItemsFor(
        name: 'inspect_media_issues',
        payload: imageOnly,
      );
      expect(resultItems.single.category, '只有图像字幕');
      expect(resultItems.single.evidence, AgentResultEvidence.candidate);
    },
  );

  test(
    'continue watching returns a durable one-click playback result',
    () async {
      await progressRepository.save(
        PlaybackProgress(
          mediaId: videoWithSub.path,
          position: const Duration(minutes: 31, seconds: 8),
          duration: const Duration(minutes: 52),
          updatedAt: DateTime(2026, 7, 24, 20),
        ),
      );

      final payload = await AgentTools.execute(
        name: 'get_continue_watching',
        arguments: const {},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
      );
      final results = AgentTools.resultItemsFor(
        name: 'get_continue_watching',
        payload: payload,
      );

      expect(payload['count'], 1);
      expect(results, hasLength(1));
      expect(results.single.mediaId, videoWithSub.path);
      expect(results.single.action, AgentResultAction.playAt);
      expect(
        results.single.startMs,
        const Duration(minutes: 31, seconds: 8).inMilliseconds,
      );
      expect(results.single.toJson(), isNot(contains('uri')));
      expect(results.single.toJson(), isNot(contains('path')));

      final providerPayload = AgentTools.providerPayloadFor(payload);
      final providerItem = (providerPayload['items'] as List).single as Map;
      expect(providerItem, isNot(contains('id')));
      expect(providerItem, isNot(contains('mediaId')));
      expect(providerItem['title'], '雨夜长安');

      const planner = LocalRuleAgentPlanner();
      expect(
        planner.tryToolIntent('继续看我上次没看完的'),
        isA<LocalToolIntent>().having(
          (intent) => intent.tool,
          'tool',
          'get_continue_watching',
        ),
      );
    },
  );

  test(
    'dialogue search works after real sidecar index; intelligence status is honest',
    () async {
      final transcripts = TranscriptService(intelligence);
      final assets = IntelligenceAssetRepository(intelligence);
      final indexer = LibraryIntelligenceIndexer(
        mediaRepository: mediaRepository,
        assets: assets,
        transcripts: transcripts,
        ingest: SubtitleIngestService(transcripts),
        contentSegments: ContentSegmentService(intelligence, transcripts),
        embeddings: LocalEmbeddingService(intelligence, transcripts),
      );
      await indexer.indexMedia(
        (await mediaRepository.getById(videoWithSub.path))!,
      );

      final semantic = SemanticSearchService(
        mediaRepository: mediaRepository,
        assets: assets,
        transcriptSearch: IntelligenceSearchRepository(intelligence),
        transcripts: transcripts,
        contentSegments: ContentSegmentService(intelligence, transcripts),
        embeddings: LocalEmbeddingService(intelligence, transcripts),
      );

      final scenes = await AgentTools.execute(
        name: 'search_dialogue_scenes',
        arguments: const {'query': '雨夜长安'},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        semanticSearch: semantic,
      );
      expect(scenes['count'], greaterThan(0));
      final first = (scenes['scenes'] as List).first as Map;
      expect(first['snippet']?.toString(), contains('雨夜'));
      expect(first['startMs'], isNotNull);

      final status = await AgentTools.execute(
        name: 'get_intelligence_status',
        arguments: const {},
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        intelligenceIndexer: indexer,
      );
      expect(status['libraryItems'], 4);
      expect(status['assetsWithTranscripts'], greaterThan(0));
    },
  );

  test(
    'offline engine returns read-only findings without fake confirmation',
    () async {
      final agentService = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        planner: const LocalRuleAgentPlanner(),
      );
      final offline = OfflineMediaAgentEngine(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        agentService: agentService,
      );

      final statsTurn = await offline.tryHandle('影视库统计一下');
      expect(statsTurn, isNotNull);
      expect(statsTurn!.toolsUsed, contains('get_library_stats'));
      expect(statsTurn.replyText, contains('总计 4'));

      final doctorTurn = await offline.tryHandle('检查一下我的影视库');
      expect(doctorTurn, isNotNull);
      expect(doctorTurn!.toolsUsed, contains('inspect_library_health'));
      expect(doctorTurn.replyText, contains('Library Doctor'));
      expect(doctorTurn.replyText, contains('不会修改媒体库或文件'));
      expect(doctorTurn.resultItems, isNotEmpty);

      final duplicateTurn = await offline.tryHandle('帮我查重复文件');
      expect(duplicateTurn, isNotNull);
      expect(duplicateTurn!.plan, isNull);
      expect(duplicateTurn.toolsUsed, contains('inspect_media_issues'));
      expect(duplicateTurn.resultItems.length, 1);
      expect(await videoWithSub.exists(), isTrue);
    },
  );

  test(
    'conversation durability links plan and reloads after fresh service',
    () async {
      final runs = AgentRunRepository(intelligence);
      final conversations = AgentConversationRepository(intelligence);
      final agentService = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        runs: runs,
        collections: SmartCollectionRepository(intelligence),
        planner: const LocalRuleAgentPlanner(),
      );
      final offline = OfflineMediaAgentEngine(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        agentService: agentService,
      );

      final service = AgentConversationService(
        conversations: conversations,
        runs: runs,
        responder: ({required userPrompt, required context}) async {
          final result = await offline.tryHandle(userPrompt);
          if (result == null) {
            throw StateError('offline engine missed: $userPrompt');
          }
          return result;
        },
      );

      final turn = await service.send(text: '建一个悬疑智能合集');
      expect(turn.responseMessage.planId, isNotNull);
      expect(turn.responseMessage.toolsUsed, isNotEmpty);

      // Fresh service instance (simulates relaunch).
      final reloaded = AgentConversationService(
        conversations: AgentConversationRepository(intelligence),
        runs: AgentRunRepository(intelligence),
        responder: ({required userPrompt, required context}) async {
          throw StateError('should not call provider on reload');
        },
      );
      final messages = await reloaded.listMessages(turn.conversation.id);
      expect(messages.length, greaterThanOrEqualTo(2));
      expect(messages.last.planId, turn.responseMessage.planId);

      final plan = await runs.getById(turn.responseMessage.planId!);
      expect(plan?.conversationId, turn.conversation.id);
      expect(plan?.status, MediaAgentRunStatus.planned);
    },
  );

  test('LocalRuleAgentPlanner refuses silent delete mapping', () async {
    const planner = LocalRuleAgentPlanner();
    final intent = await planner.plan('删除所有重复文件');
    expect(intent.operation, MediaAgentOperation.findDuplicates);

    final rebuild = await planner.plan('修复唐朝诡事录的 AI 索引');
    expect(rebuild.operation, MediaAgentOperation.rebuildIntelligenceIndex);
    expect(rebuild.query, contains('唐朝诡事录'));
    expect(
      planner.tryToolIntent('查看 AI 索引状态')?.tool,
      'get_intelligence_status',
    );
    expect(planner.tryToolIntent('重新建立 AI 索引'), isNull);

    final rematch = await planner.plan('重新匹配唐朝诡事录的元数据');
    expect(rematch.operation, MediaAgentOperation.rematchMetadata);
    expect(rematch.query, '唐朝诡事录');

    final pgsSubtitlePlan = await planner.plan('给只有 PGS 字幕的片子生成可搜索中文字幕');
    expect(pgsSubtitlePlan.operation, MediaAgentOperation.batchSubtitles);
    expect(pgsSubtitlePlan.query, isEmpty);
    expect(planner.tryToolIntent('给只有 PGS 字幕的片子生成可搜索中文字幕'), isNull);

    final titleSubtitlePlan = await planner.plan('给肖申克的救赎生成字幕');
    expect(titleSubtitlePlan.operation, MediaAgentOperation.batchSubtitles);
    expect(titleSubtitlePlan.query, '肖申克的救赎');
    expect(
      planner.tryToolIntent(
        'Generate searchable Chinese subtitles for Introduction to Kizomba Act 1',
      ),
      isNull,
    );

    final technical = planner.tryToolIntent('检查唐朝诡事录的分辨率和音轨');
    expect(technical?.tool, 'inspect_media_technical');
    expect(technical?.arguments['query'], '唐朝诡事录');

    final englishTechnical = planner.tryToolIntent(
      'Inspect Introduction to Kizomba Act 1 resolution, codec, '
      'audio tracks and embedded subtitles',
    );
    expect(englishTechnical?.tool, 'inspect_media_technical');
    expect(
      englishTechnical?.arguments['query'],
      'Introduction to Kizomba Act 1',
    );

    final playbackProblem = planner.tryToolIntent('为什么肖申克的救赎播放卡顿');
    expect(playbackProblem?.tool, 'inspect_media_technical');
    expect(playbackProblem?.arguments['query'], '肖申克的救赎');
    expect(playbackProblem?.arguments['symptom'], 'stutter');

    final subtitleProblem = planner.tryToolIntent('肖申克的救赎字幕样式错位还有缺字');
    expect(subtitleProblem?.tool, 'inspect_media_technical');
    expect(subtitleProblem?.arguments['query'], '肖申克的救赎');
    expect(subtitleProblem?.arguments['symptom'], 'subtitleRendering');

    final searchableChinese = planner.tryToolIntent('肖申克的救赎没有可搜索的中文字幕');
    expect(searchableChinese?.tool, 'inspect_media_issues');
    expect(
      searchableChinese?.arguments['issueType'],
      'missingPreferredTextSubtitles',
    );
    expect(searchableChinese?.arguments['targetLanguage'], 'zh-CN');
    expect(searchableChinese?.arguments['searchQuery'], '肖申克的救赎');

    final imageOnlySubtitles = planner.tryToolIntent('哪些片子只有 PGS 字幕');
    expect(imageOnlySubtitles?.tool, 'inspect_media_issues');
    expect(
      imageOnlySubtitles?.arguments['issueType'],
      'missingPreferredTextSubtitles',
    );
    expect(imageOnlySubtitles?.arguments.containsKey('searchQuery'), isFalse);

    final englishSubtitleReadiness = planner.tryToolIntent(
      'Inspect Shawshank searchable Chinese subtitles',
    );
    expect(englishSubtitleReadiness?.tool, 'inspect_media_issues');
    expect(englishSubtitleReadiness?.arguments['searchQuery'], 'Shawshank');

    final deepDuplicates = planner.tryToolIntent('用 ffprobe 深度核验重复文件');
    expect(deepDuplicates?.tool, 'inspect_media_issues');
    expect(deepDuplicates?.arguments['issueType'], 'duplicates');
    expect(deepDuplicates?.arguments['verifyWithProbe'], isTrue);
  });

  test(
    'title words like 雨夜 do not steal collection or media-search intents',
    () async {
      const planner = LocalRuleAgentPlanner();

      // Must not route to search_dialogue_scenes merely because the title
      // fragment appears in the utterance.
      expect(planner.tryToolIntent('建一个雨夜智能合集'), isNull);
      final collection = planner.tryMatch('建一个雨夜智能合集');
      expect(collection, isNotNull);
      expect(collection!.operation, MediaAgentOperation.smartCollection);

      final searchTool = planner.tryToolIntent('找雨夜长安');
      expect(searchTool, isNotNull);
      expect(searchTool!.tool, 'search_media');
      expect(searchTool.arguments['searchTerm']?.toString(), contains('雨夜'));

      // Explicit dialogue language still routes to scene search.
      final dialogue = planner.tryToolIntent('搜索雨夜长安的对白');
      expect(dialogue, isNotNull);
      expect(dialogue!.tool, 'search_dialogue_scenes');

      // Offline engine prefers tools first; collection NL must still plan.
      final agentService = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        planner: planner,
      );
      final offline = OfflineMediaAgentEngine(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        agentService: agentService,
        planner: planner,
      );
      final turn = await offline.tryHandle('建一个雨夜智能合集');
      expect(turn, isNotNull);
      expect(turn!.plan, isNotNull);
      expect(turn.plan!.operation, MediaAgentOperation.smartCollection);
      expect(turn.toolsUsed.first, isNot(contains('search_dialogue_scenes')));
    },
  );

  test(
    'smart collection plan can execute and undo without touching media files',
    () async {
      final collections = SmartCollectionRepository(intelligence);
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        runs: AgentRunRepository(intelligence),
        collections: collections,
        planner: const LocalRuleAgentPlanner(),
      );

      final plan = await service.planFromRequest('建一个悬疑智能合集');
      expect(plan.operation, MediaAgentOperation.smartCollection);
      await service.confirm(plan.id);
      final done = await service.execute(plan.id);
      expect(done.status, MediaAgentRunStatus.succeeded);
      final collectionId = done.result['collectionId']?.toString();
      expect(collectionId, isNotNull);
      expect(await collections.getById(collectionId!), isNotNull);

      final undone = await service.undo(plan.id);
      expect(undone.status, MediaAgentRunStatus.undone);
      expect(await collections.getById(collectionId), isNull);
      expect(await videoWithSub.exists(), isTrue);
    },
  );
}
