import '../../data/intelligence/agent_models.dart';
import '../../data/intelligence/smart_collection_repository.dart';
import '../../data/models/media.dart';
import '../../data/repositories/media_repository.dart';
import '../../data/repositories/playback_progress_repository.dart';
import '../llm/llm_types.dart';
import 'library_health_service.dart';
import 'library_intelligence_indexer.dart';
import 'media_agent_service.dart';
import 'media_probe_service.dart';
import 'personal_memory_service.dart';
import 'playback_compatibility_service.dart';
import 'semantic_search_service.dart';

/// 单个正交工具的执行结果。
class AgentToolExecutionResult {
  const AgentToolExecutionResult({
    required this.success,
    required this.summary,
    this.output = const {},
    this.resultItems = const [],
    this.plan,
  });

  final bool success;
  final String summary;
  final Map<String, dynamic> output;
  final List<AgentResultItem> resultItems;
  final MediaAgentPlan? plan;
}

typedef AgentToolExecutor =
    Future<AgentToolExecutionResult> Function(Map<String, dynamic> arguments);

/// 自描述的原子工具定义，直接导出为 LLM Function Calling Schema。
class AgentToolDefinition {
  const AgentToolDefinition({
    required this.name,
    required this.displayName,
    required this.description,
    required this.parametersSchema,
    required this.execute,
    this.isWriteProposal = false,
  });

  final String name;
  final String displayName;
  final String description;
  final Map<String, dynamic> parametersSchema;
  final AgentToolExecutor execute;
  final bool isWriteProposal;

  Map<String, dynamic> toFunctionDeclaration() => {
    'name': name,
    'description': description,
    'parameters': parametersSchema,
  };

  /// 导出为跨模型统一的 [LlmToolSpec] 工具定义。
  LlmToolSpec toLlmToolSpec() => LlmToolSpec(
    name: name,
    description: description,
    parameters: parametersSchema,
  );
}

/// Filmly Agent v2 正交工具注册表（7 只读工具 + 3 写操作提案工具）。
/// 复用底层媒体库与智能服务，绝不静默修改磁盘或数据库。
class AgentToolRegistry {
  AgentToolRegistry({
    required this.mediaRepository,
    required this.progressRepository,
    required this.agentService,
    this.personalMemory,
    this.semanticSearch,
    this.collections,
    this.intelligenceIndexer,
    this.mediaProbeService,
    this.playbackCompatibility = const PlaybackCompatibilityService(),
    List<AgentToolDefinition>? customTools,
  }) {
    final definitions = customTools ?? _buildDefaultTools();
    for (final tool in definitions) {
      _tools[tool.name] = tool;
    }
  }

  final MediaRepository mediaRepository;
  final PlaybackProgressRepository progressRepository;
  final MediaAgentService agentService;
  final PersonalMemoryService? personalMemory;
  final SemanticSearchService? semanticSearch;
  final SmartCollectionRepository? collections;
  final LibraryIntelligenceIndexer? intelligenceIndexer;
  final MediaProbeService? mediaProbeService;
  final PlaybackCompatibilityService playbackCompatibility;

  final Map<String, AgentToolDefinition> _tools = {};

  List<AgentToolDefinition> get tools => _tools.values.toList(growable: false);

  List<Map<String, dynamic>> get functionDeclarations => _tools.values
      .map((tool) => tool.toFunctionDeclaration())
      .toList(growable: false);

  /// 导出所有工具的跨模型统一规格列表。
  List<LlmToolSpec> get llmToolSpecs =>
      _tools.values.map((tool) => tool.toLlmToolSpec()).toList(growable: false);

  AgentToolDefinition? find(String name) => _tools[name];

  Future<AgentToolExecutionResult> invoke(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    final tool = _tools[name];
    if (tool == null) {
      return AgentToolExecutionResult(
        success: false,
        summary: '未找到工具：$name',
        output: {'error': 'unknown_tool', 'tool': name},
      );
    }
    try {
      return await tool.execute(arguments);
    } catch (error) {
      return AgentToolExecutionResult(
        success: false,
        summary: '${tool.displayName}失败：$error',
        output: {'error': '$error'},
      );
    }
  }

  List<AgentToolDefinition> _buildDefaultTools() => [
    // 1. 只读：检索媒体库
    AgentToolDefinition(
      name: 'search_library',
      displayName: '检索媒体库',
      description: '按关键词、类型、年份区间、最低评分或未观看状态在本地/网络媒体库中检索影片与剧集',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '片名或关键词'},
          'genre': {'type': 'string', 'description': '类型风格，如 科幻、悬疑、动作、动画'},
          'minYear': {'type': 'integer', 'description': '最早上映年份'},
          'maxYear': {'type': 'integer', 'description': '最晚上映年份'},
          'minRating': {'type': 'number', 'description': '最低评分（1-10）'},
          'unwatchedOnly': {'type': 'boolean', 'description': '仅返回未观看内容'},
          'sortBy': {
            'type': 'string',
            'enum': ['relevance', 'recent', 'rating'],
            'description': '排序方式：relevance / recent / rating',
          },
          'limit': {'type': 'integer', 'description': '最多返回条目数，默认 12'},
        },
      },
      execute: _searchLibrary,
    ),

    // 2. 只读：影片详情与技术规格
    AgentToolDefinition(
      name: 'get_media_detail',
      displayName: '查看影片详情',
      description: '查询指定影片或剧集的元数据详情、观看进度，并可选用 ffprobe 诊断编码与播放兼容性',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'mediaId': {'type': 'string', 'description': '影片 ID（可选）'},
          'query': {'type': 'string', 'description': '影片或剧集标题'},
          'checkPlayback': {
            'type': 'boolean',
            'description': '是否使用 ffprobe 检查技术规格与播放兼容性',
          },
          'targetPlatform': {
            'type': 'string',
            'enum': ['ios', 'macos', 'windows', 'android'],
            'description': '播放端平台，默认 ios',
          },
          'symptom': {
            'type': 'string',
            'enum': ['stutter', 'washedOut', 'noAudio', 'subtitleRendering'],
            'description': '可选播放症状（卡顿/发灰/无声/字幕渲染）',
          },
        },
      },
      execute: _getMediaDetail,
    ),

    // 3. 只读：媒体库体检与统计
    AgentToolDefinition(
      name: 'library_overview',
      displayName: '媒体库体检与统计',
      description: '只读统计影视库数量并执行健康度体检，排查缺失元数据、重复候选、缺字幕与低画质问题',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'scope': {
            'type': 'string',
            'enum': ['health', 'stats', 'duplicates', 'lowQuality', 'subtitles'],
            'description': '检查范围，默认 health',
          },
        },
      },
      execute: _libraryOverview,
    ),

    // 4. 只读：读取观看记忆
    AgentToolDefinition(
      name: 'get_watch_memory',
      displayName: '读取观看记忆',
      description: '读取用户最近观看历史、继续播放进度、常看类型偏好与重看统计',
      parametersSchema: {'type': 'object', 'properties': {}},
      execute: _getWatchMemory,
    ),

    // 5. 只读：生成观影推荐
    AgentToolDefinition(
      name: 'recommend_media',
      displayName: '生成观影推荐',
      description: '结合用户的观看偏好、评分与未观看状态，从本地媒体库中挑选推荐片单',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'preference': {
            'type': 'string',
            'description': '可选偏好关键词，如 科幻、轻松、悬疑、高分',
          },
          'limit': {'type': 'integer', 'description': '推荐数量，默认 6'},
        },
      },
      execute: _recommendMedia,
    ),

    // 6. 只读：检索字幕与对白场景
    AgentToolDefinition(
      name: 'search_dialogue',
      displayName: '检索对白与场景',
      description: '在本地已索引的字幕对白与场景片段中搜索台词或情节，返回可跳转时间点',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '台词、人物、场景或主题描述'},
          'limit': {'type': 'integer', 'description': '最多返回结果数，默认 10'},
        },
        'required': ['query'],
      },
      execute: _searchDialogue,
    ),

    // 7. 只读：查看智能合集
    AgentToolDefinition(
      name: 'list_collections',
      displayName: '查看智能合集',
      description: '列出当前已创建的智能影视合集及其包含的影片条目',
      parametersSchema: {'type': 'object', 'properties': {}},
      execute: _listCollections,
    ),

    // 8. 写操作提案：创建智能合集
    AgentToolDefinition(
      name: 'propose_smart_collection',
      displayName: '生成智能合集方案',
      description: '根据主题或筛选词生成可审批的智能合集创建计划，等待用户确认后再落库',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'collectionName': {'type': 'string', 'description': '合集名称'},
          'query': {'type': 'string', 'description': '合集筛选关键词'},
        },
        'required': ['collectionName'],
      },
      isWriteProposal: true,
      execute: _proposeSmartCollection,
    ),

    // 9. 写操作提案：修复元数据匹配
    AgentToolDefinition(
      name: 'propose_fix_metadata',
      displayName: '生成元数据修复方案',
      description: '为指定影片或剧集生成可审批的 TMDB 元数据重新匹配计划，绝不静默覆盖',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '要重新匹配的影片或剧集标题'},
        },
        'required': ['query'],
      },
      isWriteProposal: true,
      execute: _proposeFixMetadata,
    ),

    // 10. 写操作提案：媒体库维护（命名 dry-run / 批量字幕 / 重建索引）
    AgentToolDefinition(
      name: 'propose_library_maintenance',
      displayName: '生成媒体库维护方案',
      description:
          '生成可审批的媒体库维护计划：naming（文件名规范化 dry-run）、subtitles（批量补字幕）、reindex（重建 AI 索引）',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': ['naming', 'subtitles', 'reindex'],
            'description': '维护动作类型',
          },
          'query': {'type': 'string', 'description': '可选标题或筛选词，缩小影响范围'},
        },
        'required': ['action'],
      },
      isWriteProposal: true,
      execute: _proposeLibraryMaintenance,
    ),
  ];

  Future<AgentToolExecutionResult> _searchLibrary(
    Map<String, dynamic> args,
  ) async {
    final query = (args['query'] ?? args['searchTerm'] ?? '').toString().trim();
    final genre = args['genre']?.toString().trim();
    final minYear = _toInt(args['minYear']);
    final maxYear = _toInt(args['maxYear']);
    final minRating = _toDouble(args['minRating']);
    final unwatchedOnly = args['unwatchedOnly'] == true;
    final sortBy = args['sortBy']?.toString().trim() ?? 'relevance';
    final limit = (_toInt(args['limit']) ?? 12).clamp(1, 30);

    List<Media> candidates;
    if (sortBy == 'recent' &&
        query.isEmpty &&
        (genre == null || genre.isEmpty) &&
        minYear == null &&
        maxYear == null &&
        minRating == null) {
      candidates = await mediaRepository.getRecentlyAdded(limit: limit * 2);
    } else {
      candidates = await mediaRepository.queryAdvanced(
        searchTerm: query.isEmpty ? null : query,
        genres: genre != null && genre.isNotEmpty ? [genre] : null,
        minYear: minYear,
        maxYear: maxYear,
        minRating: minRating,
      );
      if (candidates.isEmpty && query.isNotEmpty && genre == null) {
        // 关键词未直接命中标题时，回退到类型匹配
        candidates = await mediaRepository.queryAdvanced(genres: [query]);
      }
    }

    if (sortBy == 'rating') {
      candidates = [...candidates]
        ..sort((a, b) => _ratingValue(b).compareTo(_ratingValue(a)));
    }

    final matched = <Map<String, dynamic>>[];
    final resultItems = <AgentResultItem>[];
    for (final media in candidates) {
      if (matched.length >= limit) break;
      final progress = await progressRepository.getByMediaId(media.id);
      final hasWatched = progress != null && progress.position > Duration.zero;
      if (unwatchedOnly && hasWatched) continue;

      matched.add({
        'id': media.id,
        'title': media.title,
        'year': media.year,
        'type': media.type.name,
        'rating': media.rating,
        'genres': media.genres,
        'hasWatched': hasWatched,
      });
      resultItems.add(_mediaToResultItem(media, hasWatched: hasWatched));
    }

    final summary = matched.isEmpty
        ? (query.isEmpty ? '媒体库中未找到符合条件的影片' : '未找到与“$query”相关的影片')
        : '找到 ${matched.length} 部影片';

    return AgentToolExecutionResult(
      success: true,
      summary: summary,
      output: {'count': matched.length, 'items': matched},
      resultItems: resultItems,
    );
  }

  Future<AgentToolExecutionResult> _getMediaDetail(
    Map<String, dynamic> args,
  ) async {
    final mediaId = args['mediaId']?.toString().trim() ?? '';
    final query = args['query']?.toString().trim() ?? '';
    final checkPlayback = args['checkPlayback'] == true;
    final targetPlatform = PlaybackTarget.fromString(
      args['targetPlatform']?.toString(),
    );
    final symptom = PlaybackSymptom.fromString(args['symptom']?.toString());

    Media? media;
    if (mediaId.isNotEmpty) {
      media = await mediaRepository.getById(mediaId);
    }
    if (media == null && query.isNotEmpty) {
      final hits = await mediaRepository.search(query, limit: 5);
      if (hits.isNotEmpty) media = hits.first;
    }

    if (media == null) {
      return AgentToolExecutionResult(
        success: false,
        summary: '未在媒体库中找到对应影片',
        output: {'error': 'not_found', 'query': query},
      );
    }

    final progress = await progressRepository.getByMediaId(media.id);
    final payload = <String, dynamic>{
      'id': media.id,
      'title': media.title,
      'year': media.year,
      'type': media.type.name,
      'rating': media.rating,
      'genres': media.genres,
      'overview': media.overview ?? '',
      'isFavorite': media.isFavorite,
      if (progress != null) ...{
        'progressLabel': progress.progressLabel,
        'progressPercent': (progress.fractionWatched * 100).round(),
      },
    };

    var summary = '已读取《${media.title}》详情';
    if (checkPlayback && mediaProbeService != null) {
      try {
        final profile = await mediaProbeService!.probeMedia(media);
        if (profile.succeeded) {
          final diagnosis = playbackCompatibility.analyze(
            profile,
            target: targetPlatform,
            symptom: symptom,
          );
          payload['technical'] = {
            'status': profile.status,
            'videoCodec': profile.videoCodec,
            'width': profile.width,
            'height': profile.height,
            'audioTrackCount': profile.audioTracks.length,
            'subtitleTrackCount': profile.subtitleTracks.length,
          };
          payload['playbackDiagnosis'] = diagnosis.toJson();
          summary =
              '已完成《${media.title}》技术画像与 ${targetPlatform.label} 播放诊断（${diagnosis.attentionCount} 条提示）';
        } else {
          payload['technical'] = {
            'status': profile.status,
            'error': profile.error ?? '无法读取技术规格',
          };
          summary = '已读取《${media.title}》详情（未能获取 ffprobe 画像）';
        }
      } on StateError catch (error) {
        payload['technical'] = {'status': 'unavailable', 'error': error.message};
        summary = '已读取《${media.title}》详情（${error.message}）';
      }
    }

    return AgentToolExecutionResult(
      success: true,
      summary: summary,
      output: payload,
      resultItems: [
        _mediaToResultItem(
          media,
          hasWatched: progress != null && progress.position > Duration.zero,
          subtitleOverride: progress != null
              ? '进度 ${progress.progressLabel}'
              : null,
        ),
      ],
    );
  }

  Future<AgentToolExecutionResult> _libraryOverview(
    Map<String, dynamic> args,
  ) async {
    final scope = args['scope']?.toString().trim() ?? 'health';
    final counts = await mediaRepository.countByType();
    final favorites = await mediaRepository.getFavorites();
    final all = await mediaRepository.browse(deduplicateShows: false);
    final mediaById = {for (final item in all) item.id: item};

    var watchedCount = 0;
    for (final media in all) {
      final progress = await progressRepository.getByMediaId(media.id);
      if (progress != null && progress.position > Duration.zero) {
        watchedCount++;
      }
    }

    final stats = <String, dynamic>{
      'totalCount': all.length,
      'movieCount': counts[MediaType.movie] ?? 0,
      'tvCount': counts[MediaType.tv] ?? 0,
      'favoriteCount': favorites.length,
      'watchedCount': watchedCount,
      'unwatchedCount': (all.length - watchedCount).clamp(0, all.length),
    };

    if (scope == 'stats') {
      return AgentToolExecutionResult(
        success: true,
        summary: '媒体库共 ${all.length} 项（电影 ${stats['movieCount']} · 剧集 ${stats['tvCount']}）',
        output: {'scope': 'stats', 'stats': stats},
      );
    }

    final report = await LibraryHealthService(
      mediaRepository: mediaRepository,
      intelligenceIndexer: intelligenceIndexer,
      technicalProfiles: mediaProbeService?.profiles,
    ).inspect();

    final filteredFindings = switch (scope) {
      'duplicates' =>
        report.findings
            .where((item) => item.category == LibraryHealthCategory.duplicates)
            .toList(growable: false),
      'lowQuality' =>
        report.findings
            .where((item) => item.category == LibraryHealthCategory.quality)
            .toList(growable: false),
      'subtitles' =>
        report.findings
            .where((item) => item.category == LibraryHealthCategory.subtitles)
            .toList(growable: false),
      _ => report.featuredFindings,
    };

    final seenIds = <String>{};
    final resultItems = <AgentResultItem>[];
    for (final finding in filteredFindings.take(12)) {
      if (!seenIds.add(finding.mediaId)) continue;
      final media = mediaById[finding.mediaId];
      resultItems.add(
        AgentResultItem(
          action: AgentResultAction.openMedia,
          mediaId: finding.mediaId,
          title: finding.title,
          subtitle: finding.detail,
          category: finding.category.label,
          evidence: _mapHealthEvidence(finding.evidence),
          posterPath: media?.posterPath,
        ),
      );
    }

    final summary =
        '体检 ${report.totalChecked} 项：确定问题 ${report.confirmedIssueCount} · 候选 ${report.candidateCount}';

    return AgentToolExecutionResult(
      success: true,
      summary: summary,
      output: {
        'scope': scope,
        'stats': stats,
        ...report.toPayload(),
      },
      resultItems: resultItems,
    );
  }

  Future<AgentToolExecutionResult> _getWatchMemory(
    Map<String, dynamic> _,
  ) async {
    final continueList = await progressRepository.getContinueWatching(limit: 8);
    final resultItems = <AgentResultItem>[];
    final continuePayload = <Map<String, dynamic>>[];

    for (final progress in continueList) {
      final media = await mediaRepository.getById(progress.mediaId);
      if (media == null) continue;
      continuePayload.add({
        'id': media.id,
        'title': media.title,
        'progressLabel': progress.progressLabel,
        'progressPercent': (progress.fractionWatched * 100).round(),
      });
      resultItems.add(
        AgentResultItem(
          action: AgentResultAction.playAt,
          mediaId: media.id,
          title: media.title,
          subtitle: '继续播放 · ${progress.progressLabel}',
          category: '继续观看',
          posterPath: media.posterPath,
          startMs: progress.position.inMilliseconds,
        ),
      );
    }

    Map<String, dynamic> memoryPayload = const {};
    var topGenres = <String>[];
    var watchedAssets = 0;
    var completedAssets = 0;

    if (personalMemory != null) {
      final summary = await personalMemory!.summary();
      watchedAssets = summary.watchedAssets;
      completedAssets = summary.completedAssets;
      topGenres = summary.topicCounts.keys.take(5).toList(growable: false);
      memoryPayload = {
        'totalEvents': summary.totalEvents,
        'watchedAssets': summary.watchedAssets,
        'completedAssets': summary.completedAssets,
        'repeatAssets': summary.repeatAssets,
        'topGenres': topGenres,
        'recent': summary.recent
            .take(8)
            .map(
              (item) => {
                'title': item.title,
                'kind': item.kind.name,
                'occurredAt': item.occurredAt.toIso8601String(),
              },
            )
            .toList(growable: false),
      };
    }

    if (topGenres.isEmpty) {
      final all = await mediaRepository.browse(deduplicateShows: false);
      final genreCounts = <String, int>{};
      for (final item in all) {
        for (final genre in item.genres) {
          if (genre.trim().isNotEmpty) {
            genreCounts.update(genre.trim(), (c) => c + 1, ifAbsent: () => 1);
          }
        }
      }
      final sorted = genreCounts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      topGenres = sorted.take(5).map((e) => e.key).toList(growable: false);
    }

    final summaryText = continuePayload.isNotEmpty
        ? '读取到 ${continuePayload.length} 部继续观看记录，常看类型：${topGenres.isEmpty ? '暂无' : topGenres.take(3).join('、')}'
        : '已读取观看记忆（累计观看 $watchedAssets 部，看完 $completedAssets 部）';

    return AgentToolExecutionResult(
      success: true,
      summary: summaryText,
      output: {
        'continueWatchingCount': continuePayload.length,
        'continueWatching': continuePayload,
        'topGenres': topGenres,
        if (memoryPayload.isNotEmpty) 'memory': memoryPayload,
      },
      resultItems: resultItems,
    );
  }

  Future<AgentToolExecutionResult> _recommendMedia(
    Map<String, dynamic> args,
  ) async {
    final preference = args['preference']?.toString().trim() ?? '';
    final limit = (_toInt(args['limit']) ?? 6).clamp(1, 12);

    final favoriteGenres = <String>{};
    if (personalMemory != null) {
      final summary = await personalMemory!.summary();
      favoriteGenres.addAll(summary.topicCounts.keys.take(4));
    }

    final all = await mediaRepository.browse(deduplicateShows: true);
    final scored = <({Media media, double score, bool watched, String reason})>[];

    for (final media in all) {
      final progress = await progressRepository.getByMediaId(media.id);
      final watched = progress != null && progress.position > Duration.zero;
      final completed = progress != null && progress.fractionWatched >= 0.9;
      if (completed) continue;

      var score = _ratingValue(media);
      final reasons = <String>[];

      if (preference.isNotEmpty) {
        final lowerPref = preference.toLowerCase();
        final matchesTitle = media.title.toLowerCase().contains(lowerPref);
        final matchesGenre = media.genres.any(
          (g) => g.toLowerCase().contains(lowerPref),
        );
        final matchesOverview = (media.overview ?? '').toLowerCase().contains(
          lowerPref,
        );
        if (matchesTitle || matchesGenre || matchesOverview) {
          score += 6.0;
          reasons.add('贴合“$preference”');
        }
      }

      final matchedFavGenre = media.genres.where(favoriteGenres.contains);
      if (matchedFavGenre.isNotEmpty) {
        score += 3.0;
        reasons.add('常看类型 ${matchedFavGenre.first}');
      }

      if (!watched) {
        score += 1.5;
        reasons.add('尚未观看');
      } else {
        reasons.add('可继续观看');
      }
      if (media.isFavorite) {
        score += 1.0;
      }

      scored.add((
        media: media,
        score: score,
        watched: watched,
        reason: reasons.take(2).join(' · '),
      ));
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final picks = scored.take(limit).toList(growable: false);

    final items = picks
        .map(
          (entry) => _mediaToResultItem(
            entry.media,
            hasWatched: entry.watched,
            subtitleOverride: [
              if (entry.media.year.isNotEmpty) entry.media.year,
              if ((entry.media.rating ?? '').isNotEmpty)
                '★ ${entry.media.rating}',
              if (entry.reason.isNotEmpty) entry.reason,
            ].join(' · '),
          ),
        )
        .toList(growable: false);

    return AgentToolExecutionResult(
      success: true,
      summary: picks.isEmpty
          ? '当前媒体库暂无可推荐的未看影片'
          : '为你挑选了 ${picks.length} 部推荐影片',
      output: {
        'count': picks.length,
        'preference': preference,
        'recommendations': picks
            .map(
              (entry) => {
                'id': entry.media.id,
                'title': entry.media.title,
                'year': entry.media.year,
                'rating': entry.media.rating,
                'genres': entry.media.genres,
                'reason': entry.reason,
              },
            )
            .toList(growable: false),
      },
      resultItems: items,
    );
  }

  Future<AgentToolExecutionResult> _searchDialogue(
    Map<String, dynamic> args,
  ) async {
    final query = args['query']?.toString().trim() ?? '';
    final limit = (_toInt(args['limit']) ?? 10).clamp(1, 20);
    if (query.isEmpty) {
      return const AgentToolExecutionResult(
        success: false,
        summary: '请提供要检索的台词或场景描述',
        output: {'error': 'empty_query'},
      );
    }
    if (semanticSearch == null) {
      return const AgentToolExecutionResult(
        success: false,
        summary: '本地语义与对白检索服务未就绪',
        output: {'error': 'semantic_search_unavailable'},
      );
    }

    final hits = await semanticSearch!.search(query, limit: limit);
    final resultItems = <AgentResultItem>[];
    final scenes = <Map<String, dynamic>>[];

    for (final hit in hits) {
      final mediaId = hit.mediaId ?? '';
      Media? media;
      if (mediaId.isNotEmpty) {
        media = await mediaRepository.getById(mediaId);
      }
      scenes.add({
        'mediaId': mediaId,
        'title': hit.title,
        'snippet': hit.snippet,
        'reason': hit.reason,
        'startMs': hit.startMs,
        'endMs': hit.endMs,
      });
      if (mediaId.isNotEmpty) {
        resultItems.add(
          AgentResultItem(
            action: hit.startMs != null
                ? AgentResultAction.playAt
                : AgentResultAction.openMedia,
            mediaId: mediaId,
            title: hit.title,
            subtitle: hit.snippet.isNotEmpty ? hit.snippet : hit.reason,
            category: hit.startMs != null ? '对白场景' : '匹配影片',
            posterPath: media?.posterPath,
            startMs: hit.startMs,
            endMs: hit.endMs,
          ),
        );
      }
    }

    return AgentToolExecutionResult(
      success: true,
      summary: hits.isEmpty
          ? '未匹配到“$query”相关对白或场景'
          : '匹配到 ${hits.length} 条对白/场景记录',
      output: {'count': scenes.length, 'scenes': scenes},
      resultItems: resultItems,
    );
  }

  Future<AgentToolExecutionResult> _listCollections(
    Map<String, dynamic> _,
  ) async {
    final repo = collections ?? agentService.collections;
    final list = await repo.list();
    final resultItems = <AgentResultItem>[];
    final seenIds = <String>{};

    for (final collection in list) {
      for (final mediaId in collection.mediaIds.take(4)) {
        if (!seenIds.add(mediaId)) continue;
        final media = await mediaRepository.getById(mediaId);
        if (media == null) continue;
        resultItems.add(
          _mediaToResultItem(
            media,
            hasWatched: false,
            categoryOverride: collection.name,
          ),
        );
      }
    }

    return AgentToolExecutionResult(
      success: true,
      summary: list.isEmpty ? '暂无已创建的智能合集' : '共有 ${list.length} 个智能合集',
      output: {
        'count': list.length,
        'collections': list
            .map(
              (item) => {
                'id': item.id,
                'name': item.name,
                'query': item.query,
                'itemCount': item.mediaIds.length,
              },
            )
            .toList(growable: false),
      },
      resultItems: resultItems.take(12).toList(growable: false),
    );
  }

  Future<AgentToolExecutionResult> _proposeSmartCollection(
    Map<String, dynamic> args,
  ) async {
    final collectionName = args['collectionName']?.toString().trim() ?? '';
    final query = args['query']?.toString().trim() ?? collectionName;
    final plan = await agentService.plan(
      MediaAgentOperation.smartCollection,
      query: query,
      collectionName: collectionName.isEmpty ? null : collectionName,
    );
    return AgentToolExecutionResult(
      success: true,
      summary: '已生成「${plan.title}」审批计划（${plan.preview.length} 项）',
      output: {
        'planId': plan.id,
        'operation': plan.operation.name,
        'itemCount': plan.preview.length,
        'requiresApproval': true,
      },
      plan: plan,
    );
  }

  Future<AgentToolExecutionResult> _proposeFixMetadata(
    Map<String, dynamic> args,
  ) async {
    final query = args['query']?.toString().trim() ?? '';
    final plan = await agentService.plan(
      MediaAgentOperation.rematchMetadata,
      query: query,
    );
    return AgentToolExecutionResult(
      success: true,
      summary: '已生成元数据修正审批计划（${plan.preview.length} 项）',
      output: {
        'planId': plan.id,
        'operation': plan.operation.name,
        'itemCount': plan.preview.length,
        'requiresApproval': true,
      },
      plan: plan,
    );
  }

  Future<AgentToolExecutionResult> _proposeLibraryMaintenance(
    Map<String, dynamic> args,
  ) async {
    final action = args['action']?.toString().trim().toLowerCase() ?? 'naming';
    final query = args['query']?.toString().trim() ?? '';
    final operation = switch (action) {
      'subtitles' => MediaAgentOperation.batchSubtitles,
      'reindex' => MediaAgentOperation.rebuildIntelligenceIndex,
      _ => MediaAgentOperation.namingDryRun,
    };
    final plan = await agentService.plan(operation, query: query);
    return AgentToolExecutionResult(
      success: true,
      summary: '已生成「${plan.title}」审批计划（${plan.preview.length} 项）',
      output: {
        'planId': plan.id,
        'operation': plan.operation.name,
        'itemCount': plan.preview.length,
        'requiresApproval': true,
      },
      plan: plan,
    );
  }

  AgentResultItem _mediaToResultItem(
    Media media, {
    required bool hasWatched,
    String? subtitleOverride,
    String? categoryOverride,
  }) {
    final parts = <String>[
      if (media.year.isNotEmpty) media.year,
      if ((media.rating ?? '').isNotEmpty) '★ ${media.rating}',
      if (media.genres.isNotEmpty) media.genres.take(2).join('/'),
      if (hasWatched) '已看',
    ];
    return AgentResultItem(
      action: AgentResultAction.openMedia,
      mediaId: media.id,
      title: media.title,
      subtitle: subtitleOverride ?? parts.join(' · '),
      category: categoryOverride ?? (media.type == MediaType.tv ? '剧集' : '电影'),
      posterPath: media.posterPath,
    );
  }

  AgentResultEvidence _mapHealthEvidence(LibraryHealthEvidence evidence) =>
      switch (evidence) {
        LibraryHealthEvidence.confirmed => AgentResultEvidence.confirmed,
        LibraryHealthEvidence.candidate => AgentResultEvidence.candidate,
        LibraryHealthEvidence.unavailable => AgentResultEvidence.unavailable,
      };

  int? _toInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  double? _toDouble(Object? value) {
    if (value is double) return value;
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '');
  }

  double _ratingValue(Media media) =>
      double.tryParse(media.rating?.trim() ?? '') ?? 0.0;
}
