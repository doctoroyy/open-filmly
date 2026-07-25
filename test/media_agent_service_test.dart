import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:open_filmly/data/database/database.dart';
import 'package:open_filmly/data/intelligence/agent_models.dart';
import 'package:open_filmly/data/intelligence/agent_run_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_asset_repository.dart';
import 'package:open_filmly/data/intelligence/intelligence_database.dart';
import 'package:open_filmly/data/intelligence/media_technical_profile_repository.dart';
import 'package:open_filmly/data/intelligence/smart_collection_repository.dart';
import 'package:open_filmly/data/models/media.dart';
import 'package:open_filmly/data/models/playback_progress.dart';
import 'package:open_filmly/data/repositories/media_repository.dart';
import 'package:open_filmly/data/repositories/playback_progress_repository.dart';
import 'package:open_filmly/services/intelligence/media_agent_service.dart';
import 'package:open_filmly/services/intelligence/media_probe_service.dart';
import 'package:open_filmly/services/intelligence/agent_planner.dart';
import 'package:open_filmly/services/intelligence/content_segment_service.dart';
import 'package:open_filmly/services/intelligence/library_intelligence_indexer.dart';
import 'package:open_filmly/services/intelligence/local_embedding_service.dart';
import 'package:open_filmly/services/intelligence/subtitle_ingest_service.dart';
import 'package:open_filmly/services/intelligence/transcript_service.dart';

void main() {
  test(
    'preflights and verifies subtitle generation without fake undo',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final output = await Directory.systemTemp.createTemp('filmly-agent-');
      addTearDown(core.close);
      addTearDown(intelligence.close);
      addTearDown(() => output.delete(recursive: true));

      final mediaRepository = MediaRepository(core);
      final source = File('${output.path}/Agent.Movie.720p.mp4');
      await source.writeAsString('video');
      await mediaRepository.upsert(
        Media(
          id: 'agent-movie',
          title: 'Agent Movie',
          year: '2026',
          type: MediaType.movie,
          path: source.path,
          fullPath: source.path,
          fileHash: 'hash-agent',
          detailsJson: '{"genres":["Sci-Fi"]}',
        ),
      );
      final generated = File('${output.path}/agent.srt');
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        subtitleGenerator: (media) async {
          await generated.writeAsString(
            '1\n00:00:00,000 --> 00:00:01,000\nHello\n',
          );
          return [generated.path];
        },
      );

      final plan = await service.plan(MediaAgentOperation.batchSubtitles);
      expect(plan.preview, hasLength(1));
      expect(plan.preview.single.path, isNull);
      expect(plan.parameters['snapshotCreatedAt'], isNotNull);
      expect(() => service.execute(plan.id), throwsA(isA<StateError>()));

      await service.confirm(plan.id);
      final completed = await service.execute(plan.id);
      expect(completed.status, MediaAgentRunStatus.succeeded);
      expect(await generated.exists(), isTrue);
      expect(completed.result['verified'], isTrue);
      expect(completed.result['verifiedArtifactCount'], 1);
      expect(completed.result['processed'], 1);

      expect(() => service.undo(plan.id), throwsA(isA<StateError>()));
      expect(await generated.exists(), isTrue);
    },
  );

  test(
    'previews duplicates, low quality, unwatched media and smart collections',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intelligence.close);
      final mediaRepository = MediaRepository(core);
      for (final media in [
        const Media(
          id: 'duplicate-a',
          title: 'A 720p',
          year: '2026',
          type: MediaType.movie,
          path: '/Movies/a.mp4',
          fileHash: 'same-hash',
          detailsJson: '{"genres":["Sci-Fi"]}',
          dateAdded: '2020-01-01T00:00:00.000Z',
        ),
        const Media(
          id: 'duplicate-b',
          title: 'B',
          year: '2026',
          type: MediaType.movie,
          path: '/Movies/b.mp4',
          fileHash: 'same-hash',
          detailsJson: '{"genres":["Sci-Fi"]}',
          dateAdded: '2020-01-01T00:00:00.000Z',
        ),
        const Media(
          id: 'unrelated',
          title: 'Drama',
          year: '2025',
          type: MediaType.movie,
          path: '/Movies/drama.mkv',
          detailsJson: '{"genres":["Drama"]}',
          dateAdded: '2020-01-01T00:00:00.000Z',
        ),
      ]) {
        await mediaRepository.upsert(media);
      }
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
      );

      final duplicates = await service.plan(MediaAgentOperation.findDuplicates);
      expect(
        duplicates.preview.map((item) => item.mediaId),
        containsAll(['duplicate-a', 'duplicate-b']),
      );
      final lowQuality = await service.plan(
        MediaAgentOperation.inspectLowQuality,
      );
      expect(lowQuality.preview.single.mediaId, 'duplicate-a');
      final unwatched = await service.plan(MediaAgentOperation.listUnwatched);
      expect(unwatched.preview, hasLength(3));

      final collection = await service.plan(
        MediaAgentOperation.smartCollection,
        query: 'Sci-Fi',
        collectionName: '科幻片',
      );
      await service.confirm(collection.id);
      final run = await service.execute(collection.id);
      expect(run.status, MediaAgentRunStatus.succeeded);
      expect(
        await SmartCollectionRepository(intelligence).list(),
        hasLength(1),
      );
    },
  );

  test('cancels a confirmed plan without executing it', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    addTearDown(core.close);
    addTearDown(intelligence.close);

    final mediaRepository = MediaRepository(core);
    await mediaRepository.upsert(
      const Media(
        id: 'cancel-target',
        title: 'Cancel Target',
        year: '2026',
        type: MediaType.movie,
        path: '/Movies/cancel-target.mkv',
      ),
    );
    final service = MediaAgentService(
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      runs: AgentRunRepository(intelligence),
      collections: SmartCollectionRepository(intelligence),
    );

    final plan = await service.plan(
      MediaAgentOperation.smartCollection,
      query: 'Cancel Target',
    );
    await service.confirm(plan.id);
    final cancelled = await service.cancel(plan.id);

    expect(cancelled.status, MediaAgentRunStatus.cancelled);
    expect(cancelled.result['outcome'], 'cancelled');
    expect(cancelled.result['summary'], contains('未执行'));
    expect(() => service.execute(plan.id), throwsA(isA<StateError>()));
    expect(await SmartCollectionRepository(intelligence).list(), isEmpty);
  });

  test(
    'previews an unambiguous TMDB candidate and verifies the applied identity',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intelligence.close);

      final mediaRepository = MediaRepository(core);
      await mediaRepository.upsert(
        const Media(
          id: 'wrong-match',
          title: '03年夏天',
          year: '2018',
          type: MediaType.movie,
          path: '/media/唐朝诡事录/03.mkv',
        ),
      );
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        metadataCandidateFinder: (media, query) async {
          expect(query, '唐朝诡事录');
          return const AgentMetadataMatchCandidate(
            tmdbId: 12345,
            type: MediaType.tv,
            title: '唐朝诡事录',
            year: '2022',
            confidence: '标题唯一匹配',
          );
        },
        metadataMatcher: (mediaId, tmdbId, type) async {
          final current = (await mediaRepository.getById(mediaId))!;
          await mediaRepository.upsert(
            current.copyWith(
              title: '唐朝诡事录',
              year: '2022',
              type: type,
              detailsJson: '{"tmdbId":$tmdbId}',
            ),
          );
          return true;
        },
      );

      final plan = await service.planFromRequest('重新匹配唐朝诡事录的元数据');

      expect(plan.operation, MediaAgentOperation.rematchMetadata);
      expect(plan.preview, hasLength(1));
      expect(
        plan.preview.single.detail,
        contains('03年夏天 (2018) → 唐朝诡事录 (2022)'),
      );
      expect(plan.preview.single.detail, contains('TMDB #12345'));
      expect(plan.preview.single.path, isNull);
      expect(plan.parameters.toString(), isNot(contains('/media/')));

      await service.confirm(plan.id);
      final completed = await service.execute(plan.id);

      expect(completed.status, MediaAgentRunStatus.succeeded);
      expect(completed.result['applied'], 1);
      expect(completed.result['verified'], isTrue);
      final repaired = (await mediaRepository.getById('wrong-match'))!;
      expect(repaired.title, '唐朝诡事录');
      expect(repaired.type, MediaType.tv);
      expect(repaired.tmdbId, 12345);
      expect(() => service.undo(plan.id), throwsA(isA<StateError>()));
    },
  );

  test('does not overwrite metadata that changed after plan preview', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    addTearDown(core.close);
    addTearDown(intelligence.close);

    final mediaRepository = MediaRepository(core);
    const original = Media(
      id: 'metadata-preflight',
      title: 'Old title',
      year: '2020',
      type: MediaType.movie,
      path: '/media/Target Film.mkv',
    );
    await mediaRepository.upsert(original);
    var matcherCalls = 0;
    final service = MediaAgentService(
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      runs: AgentRunRepository(intelligence),
      collections: SmartCollectionRepository(intelligence),
      metadataCandidateFinder: (media, query) async =>
          const AgentMetadataMatchCandidate(
            tmdbId: 6789,
            type: MediaType.movie,
            title: 'Target Film',
            year: '2020',
            confidence: '标题唯一匹配',
          ),
      metadataMatcher: (mediaId, tmdbId, type) async {
        matcherCalls++;
        return true;
      },
    );

    final plan = await service.plan(
      MediaAgentOperation.rematchMetadata,
      query: 'Target Film',
    );
    expect(plan.preview, hasLength(1));
    await mediaRepository.upsert(
      original.copyWith(title: 'User corrected title'),
    );

    await service.confirm(plan.id);
    final completed = await service.execute(plan.id);

    expect(completed.status, MediaAgentRunStatus.failed);
    expect(completed.result['stale'], 1);
    expect(matcherCalls, 0);
    expect(
      (await mediaRepository.getById('metadata-preflight'))!.title,
      'User corrected title',
    );
  });

  test(
    'repairs a stale intelligence index then verifies the persisted result',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final fixture = await Directory.systemTemp.createTemp(
        'filmly-index-repair-',
      );
      addTearDown(core.close);
      addTearDown(intelligence.close);
      addTearDown(() => fixture.delete(recursive: true));

      final source = File('${fixture.path}/Index.Movie.mkv');
      await source.writeAsString('video');
      await File('${fixture.path}/Index.Movie.zh.srt').writeAsString('''
1
00:00:01,000 --> 00:00:03,000
需要建立索引的对白
''');
      final mediaRepository = MediaRepository(core);
      await mediaRepository.upsert(
        Media(
          id: 'index-movie',
          title: 'Index Movie',
          year: '2026',
          type: MediaType.movie,
          path: source.path,
          fullPath: source.path,
          fileHash: 'index-hash',
        ),
      );
      final transcripts = TranscriptService(intelligence);
      final indexer = LibraryIntelligenceIndexer(
        mediaRepository: mediaRepository,
        assets: IntelligenceAssetRepository(intelligence),
        transcripts: transcripts,
        ingest: SubtitleIngestService(transcripts),
        contentSegments: ContentSegmentService(intelligence, transcripts),
        embeddings: LocalEmbeddingService(intelligence, transcripts),
      );
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        intelligenceIndexer: indexer,
      );

      final plan = await service.planFromRequest('修复 Index Movie 的 AI 索引');
      expect(plan.operation, MediaAgentOperation.rebuildIntelligenceIndex);
      expect(plan.preview, hasLength(1));
      expect(plan.preview.single.path, isNull);
      expect(plan.description, contains('不修改核心媒体库'));

      await service.confirm(plan.id);
      final completed = await service.execute(plan.id);

      expect(completed.status, MediaAgentRunStatus.succeeded);
      expect(completed.result['repaired'], 1);
      expect(completed.result['verified'], isTrue);
      expect(
        (await indexer.assessMedia(
          (await mediaRepository.getById('index-movie'))!,
        )).state,
        IntelligenceIndexState.current,
      );
      expect(() => service.undo(plan.id), throwsA(isA<StateError>()));

      final noOpPlan = await service.plan(
        MediaAgentOperation.rebuildIntelligenceIndex,
        query: 'Index Movie',
      );
      expect(noOpPlan.preview, isEmpty);
    },
  );

  test(
    'rechecks intelligence repair eligibility immediately before execution',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final fixture = await Directory.systemTemp.createTemp(
        'filmly-index-preflight-',
      );
      addTearDown(core.close);
      addTearDown(intelligence.close);
      addTearDown(() => fixture.delete(recursive: true));

      final source = File('${fixture.path}/Preflight.mkv');
      await source.writeAsString('video');
      final media = Media(
        id: 'preflight-index',
        title: 'Preflight Index',
        year: '2026',
        type: MediaType.movie,
        path: source.path,
        fullPath: source.path,
      );
      final mediaRepository = MediaRepository(core);
      await mediaRepository.upsert(media);
      final transcripts = TranscriptService(intelligence);
      final indexer = LibraryIntelligenceIndexer(
        mediaRepository: mediaRepository,
        assets: IntelligenceAssetRepository(intelligence),
        transcripts: transcripts,
        ingest: SubtitleIngestService(transcripts),
        contentSegments: ContentSegmentService(intelligence, transcripts),
        embeddings: LocalEmbeddingService(intelligence, transcripts),
      );
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        intelligenceIndexer: indexer,
      );

      final plan = await service.plan(
        MediaAgentOperation.rebuildIntelligenceIndex,
      );
      expect(plan.preview, hasLength(1));
      await indexer.indexMedia(media);

      await service.confirm(plan.id);
      final completed = await service.execute(plan.id);

      expect(completed.status, MediaAgentRunStatus.succeeded);
      expect(completed.result['repaired'], 0);
      expect(completed.result['alreadyCurrent'], 1);
    },
  );

  test('rechecks subtitle eligibility after confirmation', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    final output = await Directory.systemTemp.createTemp('filmly-preflight-');
    addTearDown(core.close);
    addTearDown(intelligence.close);
    addTearDown(() => output.delete(recursive: true));

    final source = File('${output.path}/Movie.mkv');
    await source.writeAsString('video');
    final mediaRepository = MediaRepository(core);
    await mediaRepository.upsert(
      Media(
        id: 'movie',
        title: 'Movie',
        year: '2026',
        type: MediaType.movie,
        path: source.path,
        fullPath: source.path,
      ),
    );
    var generatorCalls = 0;
    final service = MediaAgentService(
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      runs: AgentRunRepository(intelligence),
      collections: SmartCollectionRepository(intelligence),
      subtitleGenerator: (media) async {
        generatorCalls++;
        return const [];
      },
    );

    final plan = await service.plan(MediaAgentOperation.batchSubtitles);
    expect(plan.preview, hasLength(1));
    await File('${output.path}/Movie.zh.srt').writeAsString('subtitle');

    await service.confirm(plan.id);
    final completed = await service.execute(plan.id);

    expect(completed.status, MediaAgentRunStatus.succeeded);
    expect(completed.result['processed'], 0);
    expect(completed.result['alreadySatisfied'], 1);
    expect(completed.result['verified'], isTrue);
    expect(generatorCalls, 0);
  });

  test(
    'does not generate a duplicate subtitle when ffprobe finds one',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final output = await Directory.systemTemp.createTemp(
        'filmly-embedded-subtitle-',
      );
      addTearDown(core.close);
      addTearDown(intelligence.close);
      addTearDown(() => output.delete(recursive: true));

      final source = File('${output.path}/Embedded.mkv');
      await source.writeAsString('video');
      final mediaRepository = MediaRepository(core);
      await mediaRepository.upsert(
        Media(
          id: 'embedded-subtitle',
          title: 'Embedded Subtitle',
          year: '2026',
          type: MediaType.movie,
          path: source.path,
          fullPath: source.path,
        ),
      );
      final probe = MediaProbeService(
        assets: IntelligenceAssetRepository(intelligence),
        profiles: MediaTechnicalProfileRepository(intelligence),
        runner: (path) async => {
          'format': {'format_name': 'matroska', 'duration': '90'},
          'streams': [
            {
              'codec_type': 'video',
              'codec_name': 'h264',
              'width': 1920,
              'height': 1080,
            },
            {
              'codec_type': 'subtitle',
              'codec_name': 'ass',
              'tags': {'language': 'zho'},
            },
          ],
        },
      );
      var generatorCalls = 0;
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        mediaProbeService: probe,
        subtitleGenerator: (media) async {
          generatorCalls++;
          return const [];
        },
      );

      final plan = await service.plan(MediaAgentOperation.batchSubtitles);
      expect(plan.preview, hasLength(1));
      await service.confirm(plan.id);
      final completed = await service.execute(plan.id);

      expect(completed.status, MediaAgentRunStatus.succeeded);
      expect(completed.result['alreadySatisfied'], 1);
      expect(completed.result['processed'], 0);
      expect(generatorCalls, 0);
    },
  );

  test(
    'generates searchable text when the only embedded subtitle is PGS',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final output = await Directory.systemTemp.createTemp(
        'filmly-pgs-subtitle-',
      );
      addTearDown(core.close);
      addTearDown(intelligence.close);
      addTearDown(() => output.delete(recursive: true));

      final source = File('${output.path}/Image.Subtitle.mkv');
      await source.writeAsString('video');
      final generated = File('${output.path}/Image.Subtitle.zh-CN.srt');
      final mediaRepository = MediaRepository(core);
      await mediaRepository.upsert(
        Media(
          id: 'pgs-only',
          title: 'Image Subtitle',
          year: '2026',
          type: MediaType.movie,
          path: source.path,
          fullPath: source.path,
        ),
      );
      final probe = MediaProbeService(
        assets: IntelligenceAssetRepository(intelligence),
        profiles: MediaTechnicalProfileRepository(intelligence),
        runner: (path) async => {
          'format': {'format_name': 'matroska', 'duration': '90'},
          'streams': [
            {
              'codec_type': 'video',
              'codec_name': 'h264',
              'width': 1920,
              'height': 1080,
            },
            {
              'codec_type': 'subtitle',
              'codec_name': 'hdmv_pgs_subtitle',
              'tags': {'language': 'zho'},
            },
          ],
        },
      );
      var generatorCalls = 0;
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        mediaProbeService: probe,
        subtitleTargetLanguage: 'zh-CN',
        subtitleGenerator: (media) async {
          generatorCalls++;
          await generated.writeAsString(
            '1\n00:00:00,000 --> 00:00:01,000\n可搜索字幕\n',
          );
          return [generated.path];
        },
      );

      final plan = await service.plan(MediaAgentOperation.batchSubtitles);
      expect(plan.preview, hasLength(1));
      await service.confirm(plan.id);
      final completed = await service.execute(plan.id);

      expect(completed.status, MediaAgentRunStatus.succeeded);
      expect(completed.result['processed'], 1);
      expect(completed.result['alreadySatisfied'], 0);
      expect(completed.result['verifiedArtifactCount'], 1);
      expect(generatorCalls, 1);
    },
  );

  test('subtitle generation query limits the reviewable plan', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    final output = await Directory.systemTemp.createTemp(
      'filmly-subtitle-query-',
    );
    addTearDown(core.close);
    addTearDown(intelligence.close);
    addTearDown(() => output.delete(recursive: true));

    final mediaRepository = MediaRepository(core);
    for (final title in ['Wanted Film', 'Unrelated Film']) {
      final source = File('${output.path}/$title.mkv');
      await source.writeAsString('video');
      await mediaRepository.upsert(
        Media(
          id: title,
          title: title,
          year: '2026',
          type: MediaType.movie,
          path: source.path,
          fullPath: source.path,
        ),
      );
    }
    final service = MediaAgentService(
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      runs: AgentRunRepository(intelligence),
      collections: SmartCollectionRepository(intelligence),
    );

    final plan = await service.plan(
      MediaAgentOperation.batchSubtitles,
      query: 'Wanted',
    );

    expect(plan.preview.map((item) => item.title), ['Wanted Film']);
    expect(plan.parameters['mediaIds'], ['Wanted Film']);
  });

  test('subtitle generation query also matches the source filename', () async {
    final core = AppDatabase(NativeDatabase.memory());
    final intelligence = IntelligenceDatabase.inMemory();
    final output = await Directory.systemTemp.createTemp(
      'filmly-subtitle-filename-query-',
    );
    addTearDown(core.close);
    addTearDown(intelligence.close);
    addTearDown(() => output.delete(recursive: true));

    final source = File('${output.path}/Wall-E.2008.BluRay.mkv');
    await source.writeAsString('video');
    final mediaRepository = MediaRepository(core);
    await mediaRepository.upsert(
      Media(
        id: 'wall-e',
        title: '机器人总动员',
        year: '2008',
        type: MediaType.movie,
        path: source.path,
        fullPath: source.path,
      ),
    );
    final service = MediaAgentService(
      mediaRepository: mediaRepository,
      progressRepository: PlaybackProgressRepository(core),
      runs: AgentRunRepository(intelligence),
      collections: SmartCollectionRepository(intelligence),
    );

    final plan = await service.plan(
      MediaAgentOperation.batchSubtitles,
      query: 'WALL-E',
    );

    expect(plan.preview.map((item) => item.title), ['机器人总动员']);
    expect(plan.parameters['mediaIds'], ['wall-e']);
  });

  test(
    'turns a natural-language request into a normal confirmation plan',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intelligence.close);
      final mediaRepository = MediaRepository(core);
      await mediaRepository.upsert(
        const Media(
          id: 'agent-request-movie',
          title: 'Space Film',
          year: '2026',
          type: MediaType.movie,
          path: '/Movies/space.mkv',
          detailsJson: '{"genres":["Sci-Fi"]}',
        ),
      );
      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
        planner: _FakeAgentPlanner(),
      );

      final plan = await service.planFromRequest('把科幻片整理成合集');

      expect(plan.operation, MediaAgentOperation.smartCollection);
      expect(plan.parameters['query'], 'Sci-Fi');
      expect(plan.preview.single.title, 'Space Film');
    },
  );

  test(
    'matches a Chinese genre and unwatched condition for a smart collection',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      addTearDown(core.close);
      addTearDown(intelligence.close);
      final mediaRepository = MediaRepository(core);
      final progressRepository = PlaybackProgressRepository(core);
      await mediaRepository.upsert(
        const Media(
          id: 'unwatched-scifi',
          title: '未看的科幻片',
          year: '2026',
          type: MediaType.movie,
          path: '/Movies/unwatched-scifi.mkv',
          detailsJson: '{"genres":["科幻"]}',
          dateAdded: '2020-01-01T00:00:00.000Z',
        ),
      );
      await mediaRepository.upsert(
        const Media(
          id: 'watched-scifi',
          title: '看过的科幻片',
          year: '2026',
          type: MediaType.movie,
          path: '/Movies/watched-scifi.mkv',
          detailsJson: '{"genres":["科幻"]}',
          dateAdded: '2020-01-01T00:00:00.000Z',
        ),
      );
      await progressRepository.save(
        PlaybackProgress(
          mediaId: 'watched-scifi',
          position: const Duration(minutes: 45),
          duration: const Duration(hours: 2),
          updatedAt: DateTime.utc(2026, 7, 1),
        ),
      );

      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: progressRepository,
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
      );

      final plan = await service.plan(
        MediaAgentOperation.smartCollection,
        query: '科幻 且 未观看',
        collectionName: '未观看科幻片合集',
      );

      expect(plan.preview.map((item) => item.mediaId), ['unwatched-scifi']);
    },
  );

  test(
    'naming dry-run supports exclude, fingerprint confirm, and journal',
    () async {
      final core = AppDatabase(NativeDatabase.memory());
      final intelligence = IntelligenceDatabase.inMemory();
      final root = await Directory.systemTemp.createTemp('filmly-naming-');
      addTearDown(core.close);
      addTearDown(intelligence.close);
      addTearDown(() => root.delete(recursive: true));

      final mediaRepository = MediaRepository(core);
      final messy = File('${root.path}/WALL.E.2008.1080p.BluRay.x264.mkv');
      await messy.writeAsString('video-bytes');
      final other = File('${root.path}/Same.Title.1999.WEBRip.mkv');
      await other.writeAsString('other');

      await mediaRepository.upsert(
        Media(
          id: 'walle',
          title: 'WALL-E',
          year: '2008',
          type: MediaType.movie,
          path: messy.path,
          fullPath: messy.path,
          detailsJson: '{"tmdbId":10681}',
        ),
      );
      await mediaRepository.upsert(
        Media(
          id: 'same-a',
          title: 'Same Title',
          year: '1999',
          type: MediaType.movie,
          path: other.path,
          fullPath: other.path,
          detailsJson: '{"tmdbId":1}',
        ),
      );

      final service = MediaAgentService(
        mediaRepository: mediaRepository,
        progressRepository: PlaybackProgressRepository(core),
        runs: AgentRunRepository(intelligence),
        collections: SmartCollectionRepository(intelligence),
      );

      final plan = await service.plan(MediaAgentOperation.namingDryRun);
      expect(plan.operation, MediaAgentOperation.namingDryRun);
      expect(plan.preview, isNotEmpty);
      expect(plan.parameters['writeEnabled'], isFalse);
      expect(plan.parameters['namingProposals'], isA<List>());
      expect(
        (plan.parameters['namingProposals'] as List).first['fingerprint'],
        isNotEmpty,
      );

      // Exclude one row before confirm.
      final excludeId = plan.preview.last.mediaId!;
      final afterExclude = await service.excludeFromPlan(plan.id, excludeId);
      expect(
        afterExclude.plan.preview.any((item) => item.mediaId == excludeId),
        isFalse,
      );
      expect(
        _stringList(afterExclude.plan.parameters['excludedMediaIds']),
        contains(excludeId),
      );

      // Confirm re-observes fingerprints without writing files.
      final confirmed = await service.confirm(plan.id);
      expect(confirmed.status, MediaAgentRunStatus.confirmed);
      expect(confirmed.plan.parameters['lastReobservedAt'], isNotNull);

      final executed = await service.execute(plan.id);
      expect(executed.status, isNot(MediaAgentRunStatus.failed));
      expect(executed.result['writeEnabled'], isFalse);
      expect(executed.result['journal'], isA<List>());
      expect(executed.result['verified'], isTrue);
      expect(await messy.exists(), isTrue);
      expect(messy.path.endsWith('WALL.E.2008.1080p.BluRay.x264.mkv'), isTrue);

      // Fingerprint mismatch after source change blocks confirm on a new plan.
      final plan2 = await service.plan(
        MediaAgentOperation.namingDryRun,
        query: 'WALL-E',
      );
      expect(plan2.preview, isNotEmpty);
      await messy.writeAsString('mutated-bytes-for-fingerprint');
      await expectLater(service.confirm(plan2.id), throwsA(isA<StateError>()));
    },
  );
}

List<String> _stringList(Object? value) => value is List
    ? value.map((item) => item.toString()).where((id) => id.isNotEmpty).toList()
    : const [];

class _FakeAgentPlanner implements MediaAgentPlanner {
  @override
  Future<AgentIntent> plan(String request) async => const AgentIntent(
    operation: MediaAgentOperation.smartCollection,
    query: 'Sci-Fi',
    collectionName: '科幻片',
  );
}
