import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../data/intelligence/agent_models.dart';
import '../data/intelligence/agent_run_repository.dart';
import '../data/intelligence/agent_conversation_repository.dart';
import '../data/intelligence/ai_job_repository.dart';
import '../data/intelligence/intelligence_asset_repository.dart';
import '../data/intelligence/intelligence_database.dart';
import '../data/intelligence/intelligence_search_repository.dart';
import '../data/intelligence/media_technical_profile_repository.dart';
import '../data/intelligence/smart_collection_repository.dart';
import '../data/intelligence/watch_event_repository.dart';
import '../data/models/media.dart';
import '../providers/data_providers.dart';
import '../services/intelligence/agent_loop.dart';
import '../services/intelligence/agent_session_controller.dart';
import '../services/intelligence/agent_tool_registry.dart';
import '../services/intelligence/media_identity_service.dart';
import '../services/intelligence/media_context_service.dart';
import '../services/intelligence/media_agent_service.dart';
import '../services/intelligence/agent_planner.dart';
import '../services/intelligence/conversational_agent_engine.dart';
import '../services/intelligence/agent_conversation_service.dart';
import '../services/intelligence/ai_job_service.dart';
import '../services/intelligence/ai_provider.dart';
import '../services/intelligence/ai_worker_client.dart';
import '../services/intelligence/content_segment_service.dart';
import '../services/intelligence/library_intelligence_indexer.dart';
import '../services/intelligence/local_embedding_service.dart';
import '../services/intelligence/local_rule_agent_planner.dart';
import '../services/intelligence/media_intelligence_service.dart';
import '../services/intelligence/media_probe_service.dart';
import '../services/intelligence/offline_media_agent_engine.dart';
import '../services/intelligence/personal_memory_service.dart';
import '../services/intelligence/semantic_search_service.dart';
import '../services/intelligence/subtitle_generation_service.dart';
import '../services/intelligence/smart_skip_service.dart';
import '../services/intelligence/subtitle_ingest_service.dart';
import '../services/intelligence/transcript_service.dart';
import '../services/metadata/tmdb_metadata_service.dart';

export '../services/intelligence/agent_event.dart';
export '../services/intelligence/agent_loop.dart';
export '../services/intelligence/agent_session_controller.dart';
export '../services/intelligence/agent_tool_registry.dart';

AgentMetadataMatchCandidate? _selectAgentMetadataCandidate(
  Media media,
  String query,
  List<TmdbSearchResult> results,
) {
  final normalizedQuery = _normalizeAgentMetadataTitle(query);
  if (normalizedQuery.isEmpty) return null;
  final exact = results
      .where(
        (item) => _normalizeAgentMetadataTitle(item.title) == normalizedQuery,
      )
      .toList(growable: false);
  if (exact.isEmpty) return null;

  TmdbSearchResult? selected;
  var confidence = '标题唯一匹配';
  if (exact.length == 1) {
    selected = exact.single;
  } else {
    final sourceYear = media.year.trim();
    if (sourceYear.isNotEmpty) {
      final sameYear = exact
          .where((item) => item.releaseDate.startsWith(sourceYear))
          .toList(growable: false);
      if (sameYear.length == 1) {
        selected = sameYear.single;
        confidence = '标题和年份一致';
      }
    }
  }
  if (selected == null) return null;

  return AgentMetadataMatchCandidate(
    tmdbId: selected.id,
    type: selected.type,
    title: selected.title,
    year: selected.releaseDate.length >= 4
        ? selected.releaseDate.substring(0, 4)
        : '',
    confidence: confidence,
  );
}

String _normalizeAgentMetadataTitle(String value) => value
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[\s\-_.:：·/\\()（）\[\]【】]'), '');

final intelligenceDatabaseProvider = Provider<IntelligenceDatabase>((ref) {
  final database = IntelligenceDatabase();
  ref.onDispose(() => unawaited(database.close()));
  return database;
});

final aiJobRepositoryProvider = Provider<AiJobRepository>(
  (ref) => AiJobRepository(ref.watch(intelligenceDatabaseProvider)),
);

final localAiProviderProvider = FutureProvider<AiProvider?>((ref) async {
  final config = await ref.watch(configProvider.future);
  final executable = config.aiWorkerPath.trim();
  if (executable.isEmpty) return null;
  final transport = await ProcessWorkerTransport.start(executable);
  final client = AiWorkerClient(transport);
  ref.onDispose(() => unawaited(client.close()));
  return LocalWorkerProvider(client, modelDirectory: config.aiModelDirectory);
});

final mediaIntelligenceServiceProvider =
    FutureProvider<MediaIntelligenceService?>((ref) async {
      final provider = await ref.watch(localAiProviderProvider.future);
      if (provider == null) return null;
      final jobs = ref.watch(aiJobRepositoryProvider);
      final jobService = AiJobService(jobs);
      await jobService.recoverAfterRestart();
      return MediaIntelligenceService(
        assets: ref.watch(intelligenceAssetRepositoryProvider),
        jobs: jobs,
        jobService: jobService,
        transcripts: ref.watch(transcriptServiceProvider),
        provider: provider,
        contentSegments: ref.watch(contentSegmentServiceProvider),
        embeddings: ref.watch(localEmbeddingServiceProvider),
      );
    });

final intelligenceAssetRepositoryProvider =
    Provider<IntelligenceAssetRepository>(
      (ref) =>
          IntelligenceAssetRepository(ref.watch(intelligenceDatabaseProvider)),
    );

final intelligenceSearchRepositoryProvider =
    Provider<IntelligenceSearchRepository>(
      (ref) =>
          IntelligenceSearchRepository(ref.watch(intelligenceDatabaseProvider)),
    );

final mediaTechnicalProfileRepositoryProvider =
    Provider<MediaTechnicalProfileRepository>(
      (ref) => MediaTechnicalProfileRepository(
        ref.watch(intelligenceDatabaseProvider),
      ),
    );

final mediaProbeServiceProvider = Provider<MediaProbeService>(
  (ref) => MediaProbeService(
    assets: ref.watch(intelligenceAssetRepositoryProvider),
    profiles: ref.watch(mediaTechnicalProfileRepositoryProvider),
  ),
);

final watchEventRepositoryProvider = Provider<WatchEventRepository>(
  (ref) => WatchEventRepository(ref.watch(intelligenceDatabaseProvider)),
);

final agentRunRepositoryProvider = Provider<AgentRunRepository>(
  (ref) => AgentRunRepository(ref.watch(intelligenceDatabaseProvider)),
);

final agentConversationRepositoryProvider =
    Provider<AgentConversationRepository>(
      (ref) =>
          AgentConversationRepository(ref.watch(intelligenceDatabaseProvider)),
    );

final smartCollectionRepositoryProvider = Provider<SmartCollectionRepository>(
  (ref) => SmartCollectionRepository(ref.watch(intelligenceDatabaseProvider)),
);

final personalMemoryServiceProvider = Provider<PersonalMemoryService>((ref) {
  return PersonalMemoryService(
    events: ref.watch(watchEventRepositoryProvider),
    assets: ref.watch(intelligenceAssetRepositoryProvider),
    mediaRepository: ref.watch(mediaRepositoryProvider),
  );
});

final personalMemorySummaryProvider = FutureProvider<PersonalMemorySummary>((
  ref,
) {
  return ref.watch(personalMemoryServiceProvider).summary();
});

final semanticSearchServiceProvider = Provider<SemanticSearchService>((ref) {
  return SemanticSearchService(
    mediaRepository: ref.watch(mediaRepositoryProvider),
    assets: ref.watch(intelligenceAssetRepositoryProvider),
    transcriptSearch: ref.watch(intelligenceSearchRepositoryProvider),
    transcripts: ref.watch(transcriptServiceProvider),
    contentSegments: ref.watch(contentSegmentServiceProvider),
    embeddings: ref.watch(localEmbeddingServiceProvider),
  );
});

final askFilmlyProvider = FutureProvider.family<List<AskFilmlyResult>, String>(
  (ref, query) => ref.watch(semanticSearchServiceProvider).search(query),
);

final mediaIdentityServiceProvider = Provider<MediaIdentityService>(
  (ref) => const MediaIdentityService(),
);

final transcriptServiceProvider = Provider<TranscriptService>(
  (ref) => TranscriptService(ref.watch(intelligenceDatabaseProvider)),
);

final subtitleIngestServiceProvider = Provider<SubtitleIngestService>(
  (ref) => SubtitleIngestService(ref.watch(transcriptServiceProvider)),
);

final contentSegmentServiceProvider = Provider<ContentSegmentService>(
  (ref) => ContentSegmentService(
    ref.watch(intelligenceDatabaseProvider),
    ref.watch(transcriptServiceProvider),
  ),
);

final localEmbeddingServiceProvider = Provider<LocalEmbeddingService>(
  (ref) => LocalEmbeddingService(
    ref.watch(intelligenceDatabaseProvider),
    ref.watch(transcriptServiceProvider),
  ),
);

final libraryIntelligenceIndexerProvider = Provider<LibraryIntelligenceIndexer>(
  (ref) => LibraryIntelligenceIndexer(
    mediaRepository: ref.watch(mediaRepositoryProvider),
    assets: ref.watch(intelligenceAssetRepositoryProvider),
    transcripts: ref.watch(transcriptServiceProvider),
    ingest: ref.watch(subtitleIngestServiceProvider),
    contentSegments: ref.watch(contentSegmentServiceProvider),
    embeddings: ref.watch(localEmbeddingServiceProvider),
  ),
);

final mediaContextServiceProvider = Provider<MediaContextService>((ref) {
  final configAsync = ref.watch(configProvider);
  final apiKey = configAsync.asData?.value.geminiApiKey.trim() ?? '';
  return MediaContextService(
    ref.watch(transcriptServiceProvider),
    contentSegments: ref.watch(contentSegmentServiceProvider),
    modelResponder: apiKey.isEmpty
        ? null
        : GeminiCompanionResponder(apiKey: apiKey).call,
  );
});

final smartSkipServiceProvider = Provider<SmartSkipService>(
  (ref) => SmartSkipService(ref.watch(contentSegmentServiceProvider)),
);

final subtitleGenerationServiceProvider = Provider<SubtitleGenerationService>(
  (ref) => SubtitleGenerationService(ref.watch(transcriptServiceProvider)),
);

final mediaAgentServiceProvider = FutureProvider<MediaAgentService>((
  ref,
) async {
  final config = await ref.watch(configProvider.future);
  final intelligence = await ref.watch(mediaIntelligenceServiceProvider.future);
  final tmdbApiKey = config.tmdbApiKey.trim();
  final service = MediaAgentService(
    mediaRepository: ref.watch(mediaRepositoryProvider),
    progressRepository: ref.watch(playbackProgressRepositoryProvider),
    runs: ref.watch(agentRunRepositoryProvider),
    collections: ref.watch(smartCollectionRepositoryProvider),
    intelligenceIndexer: ref.watch(libraryIntelligenceIndexerProvider),
    mediaProbeService: ref.watch(mediaProbeServiceProvider),
    subtitleTargetLanguage: config.aiTargetLanguage,
    metadataCandidateFinder: tmdbApiKey.isEmpty
        ? null
        : (media, query) async {
            final results = await ref
                .read(tmdbMetadataProvider)
                .searchAll(query, tmdbApiKey);
            return _selectAgentMetadataCandidate(media, query, results);
          },
    metadataMatcher: tmdbApiKey.isEmpty
        ? null
        : (mediaId, tmdbId, type) => ref
              .read(libraryMetadataSyncProvider)
              .manualMatch(
                mediaId: mediaId,
                tmdbId: tmdbId,
                type: type,
                apiKey: tmdbApiKey,
              ),
    planner: CompositeMediaAgentPlanner(
      local: const LocalRuleAgentPlanner(),
      remote: config.geminiApiKey.trim().isEmpty
          ? null
          : GeminiAgentPlanner(apiKey: config.geminiApiKey),
    ),
    subtitleGenerator: intelligence == null
        ? null
        : (media) async {
            final raw = (media.fullPath?.trim().isNotEmpty == true)
                ? media.fullPath!.trim()
                : media.path.trim();
            final parsed = Uri.tryParse(raw);
            final path = parsed?.scheme == 'file' ? parsed!.toFilePath() : raw;
            if (parsed?.hasScheme == true && parsed?.scheme != 'file') {
              throw StateError('网络媒体暂不支持本地批量字幕生成');
            }
            final result = await intelligence.generateSubtitlesForLocalFile(
              path: path,
              model: config.aiModel,
              sourceLanguage: 'auto',
              targetLanguage: config.aiTargetLanguage,
              outputDirectory: config.aiIndexDirectory.trim().isEmpty
                  ? null
                  : Directory(
                      p.join(config.aiIndexDirectory.trim(), 'subtitles'),
                    ),
            );
            return result.artifacts
                .map((artifact) => artifact.file.path)
                .toList(growable: false);
          },
  );
  await service.recoverInterrupted();
  return service;
});

final conversationalAgentEngineProvider =
    FutureProvider<ConversationalAgentEngine?>((ref) async {
      final config = await ref.watch(configProvider.future);
      if (config.geminiApiKey.trim().isEmpty) return null;
      final service = await ref.watch(mediaAgentServiceProvider.future);
      return ConversationalAgentEngine(
        apiKey: config.geminiApiKey,
        mediaRepository: ref.watch(mediaRepositoryProvider),
        progressRepository: ref.watch(playbackProgressRepositoryProvider),
        agentService: service,
        semanticSearch: ref.watch(semanticSearchServiceProvider),
        intelligenceIndexer: ref.watch(libraryIntelligenceIndexerProvider),
        mediaProbeService: ref.watch(mediaProbeServiceProvider),
      );
    });

/// Conversation persistence works offline for common library jobs via
/// [OfflineMediaAgentEngine]. Free-form NL escalates to Gemini when configured.
final agentConversationServiceProvider = Provider<AgentConversationService>((
  ref,
) {
  return AgentConversationService(
    conversations: ref.watch(agentConversationRepositoryProvider),
    runs: ref.watch(agentRunRepositoryProvider),
    responder: ({required userPrompt, required context}) async {
      final service = await ref.read(mediaAgentServiceProvider.future);
      final offline = OfflineMediaAgentEngine(
        mediaRepository: ref.read(mediaRepositoryProvider),
        progressRepository: ref.read(playbackProgressRepositoryProvider),
        agentService: service,
        semanticSearch: ref.read(semanticSearchServiceProvider),
        intelligenceIndexer: ref.read(libraryIntelligenceIndexerProvider),
        mediaProbeService: ref.read(mediaProbeServiceProvider),
      );
      final offlineResult = await offline.tryHandle(userPrompt);
      if (offlineResult != null) return offlineResult;

      final engine = await ref.read(conversationalAgentEngineProvider.future);
      if (engine == null) {
        throw const AgentPlannerException(
          '该请求需要更自由的自然语言理解。请配置 Gemini API Key，或改用：影视库统计 / 健康度 / 查重复 / 未观看 / 智能合集 / 对白场景 / 索引状态',
        );
      }
      return engine.sendUserMessage(userPrompt: userPrompt, context: context);
    },
  );
});

/// Filmly Agent v2 正交工具注册表。
final agentToolRegistryProvider = FutureProvider<AgentToolRegistry>((
  ref,
) async {
  final service = await ref.watch(mediaAgentServiceProvider.future);
  return AgentToolRegistry(
    mediaRepository: ref.watch(mediaRepositoryProvider),
    progressRepository: ref.watch(playbackProgressRepositoryProvider),
    agentService: service,
    personalMemory: ref.watch(personalMemoryServiceProvider),
    semanticSearch: ref.watch(semanticSearchServiceProvider),
    collections: ref.watch(smartCollectionRepositoryProvider),
    intelligenceIndexer: ref.watch(libraryIntelligenceIndexerProvider),
    mediaProbeService: ref.watch(mediaProbeServiceProvider),
  );
});

/// Filmly Agent v2 统一 ReAct 运行时循环（在线共享 Apple 原生网络栈，离线走本地规则，统一 AgentEvent 流）。
final agentLoopProvider = FutureProvider<AgentLoop>((ref) async {
  final config = await ref.watch(configProvider.future);
  final registry = await ref.watch(agentToolRegistryProvider.future);
  return AgentLoop(
    registry: registry,
    geminiApiKey: config.geminiApiKey.trim(),
    httpClient: ref.watch(tmdbHttpClientProvider),
  );
});

final _agentSessionDependenciesProvider = Provider<AgentSessionDependencies>((
  ref,
) {
  final configAsync = ref.watch(configProvider);
  final apiKey = configAsync.asData?.value.geminiApiKey.trim() ?? '';
  final hasApiKey = apiKey.isNotEmpty;
  return AgentSessionDependencies(
    conversations: ref.watch(agentConversationRepositoryProvider),
    runs: ref.watch(agentRunRepositoryProvider),
    resolveLoop: () => ref.read(agentLoopProvider.future),
    resolveAgentService: () => ref.read(mediaAgentServiceProvider.future),
    hasApiKey: hasApiKey,
    modeLabel: hasApiKey ? 'Gemini 2.5 Flash' : '本地模式',
  );
});

/// Filmly Agent 工作台会话与流式状态控制器。
final agentSessionProvider =
    NotifierProvider<AgentSessionNotifier, AgentSessionState>(
      () => AgentSessionNotifier(_agentSessionDependenciesProvider),
    );

/// 按 planId 查询审批计划的最新运行状态。
final agentPlanRunProvider = FutureProvider.family<MediaAgentRun?, String>(
  (ref, planId) => ref.watch(agentRunRepositoryProvider).getById(planId),
);
