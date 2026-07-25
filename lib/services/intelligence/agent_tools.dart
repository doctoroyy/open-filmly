import 'dart:io';

import '../../data/intelligence/agent_models.dart';
import '../../data/models/media.dart';
import '../../data/repositories/media_repository.dart';
import '../../data/repositories/playback_progress_repository.dart';
import '../playback/external_subtitle_finder.dart';
import 'library_intelligence_indexer.dart';
import 'library_health_service.dart';
import 'media_naming_service.dart';
import 'media_probe_service.dart';
import 'playback_compatibility_service.dart';
import 'semantic_search_service.dart';
import 'subtitle_readiness_service.dart';

/// Function calling declarations and local tool dispatcher for Gemini Agent.
class AgentTools {
  static const List<Map<String, dynamic>> declarations = [
    {
      'name': 'search_media',
      'description': '在本地/网络影视库中，按关键词、风格类型、年份区间、最低评分等条件组合检索影片',
      'parameters': {
        'type': 'object',
        'properties': {
          'searchTerm': {'type': 'string', 'description': '搜索关键词'},
          'genre': {
            'type': 'string',
            'description': '电影/电视剧类型风格，如 科幻、悬疑、动作、动画',
          },
          'minYear': {'type': 'integer', 'description': '最早上映年份，如 2010'},
          'maxYear': {'type': 'integer', 'description': '最晚上映年份，如 2024'},
          'minRating': {'type': 'number', 'description': '最低评分(1-10)'},
          'unwatchedOnly': {'type': 'boolean', 'description': '是否只看未播放过的内容'},
        },
      },
    },
    {
      'name': 'get_library_stats',
      'description': '获取整个媒体库的统计概览（包括总数量、电影/剧集分类数量、未观看统计、收藏数量等）',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'get_continue_watching',
      'description': '获取用户最近看过但尚未看完的影片，并返回可直接从上次进度继续播放的条目',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'get_recently_added',
      'description': '获取最近加入本地媒体库的影片或剧集',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'analyze_viewing_habits',
      'description': '分析用户的影视观看偏好、最常看类型与播放进度完成情况',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'inspect_metadata_health',
      'description': '诊断媒体库健康度（如缺失海报/简介/评分的视听资源）',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'inspect_library_health',
      'description':
          '对整个媒体库执行一次只读体检，区分确定问题、待确认候选和暂时无法检查的项目，并检查元数据、重复候选、字幕旁车、低画质标记、来源可达性与 AI 索引覆盖',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'inspect_media_issues',
      'description': '检查媒体库潜在问题（如重复文件、疑似低画质文件、无字幕本地文件）',
      'parameters': {
        'type': 'object',
        'properties': {
          'issueType': {
            'type': 'string',
            'enum': [
              'duplicates',
              'lowQuality',
              'missingSubtitles',
              'missingPreferredTextSubtitles',
            ],
            'description': '检查问题类型',
          },
          'verifyWithProbe': {
            'type': 'boolean',
            'description': '检查重复项时，是否限量调用 ffprobe 补齐片长与编码证据',
          },
          'targetLanguage': {
            'type': 'string',
            'description': '检查文本字幕就绪度时的目标语言；默认 zh-CN',
          },
          'searchQuery': {
            'type': 'string',
            'description': '可选的影片或剧集标题，避免扫描整个媒体库',
          },
        },
        'required': ['issueType'],
      },
    },
    {
      'name': 'create_smart_collection',
      'description': '生成创建智能影视合集的方案',
      'parameters': {
        'type': 'object',
        'properties': {
          'collectionName': {'type': 'string', 'description': '合集名称'},
          'query': {'type': 'string', 'description': '合集规则关键词'},
        },
        'required': ['collectionName'],
      },
    },
    {
      'name': 'batch_generate_subtitles',
      'description': '生成批量对缺失字幕的视频补充字幕的方案',
      'parameters': {
        'type': 'object',
        'properties': {
          'filterQuery': {'type': 'string', 'description': '要处理的视频的关键词'},
        },
      },
    },
    {
      'name': 'rebuild_intelligence_index',
      'description': '生成修复缺失或不完整的本地 Media Intelligence 索引方案',
      'parameters': {
        'type': 'object',
        'properties': {
          'filterQuery': {'type': 'string', 'description': '可选的影片标题或筛选关键词'},
        },
      },
    },
    {
      'name': 'rematch_metadata',
      'description': '为明确点名的影片或剧集生成可审核的 TMDB 修正匹配方案',
      'parameters': {
        'type': 'object',
        'properties': {
          'searchQuery': {'type': 'string', 'description': '明确的影片或剧集名称'},
        },
        'required': ['searchQuery'],
      },
    },
    {
      'name': 'search_dialogue_scenes',
      'description': '在本地已索引的字幕/对白时间轴中搜索场景，并返回可跳转的时间点',
      'parameters': {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '场景、对白、人物或主题描述'},
        },
        'required': ['query'],
      },
    },
    {
      'name': 'get_intelligence_status',
      'description': '查询 Media Intelligence 索引状态，解释为何对白/场景搜索可能为空',
      'parameters': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'inspect_media_technical',
      'description':
          '用 ffprobe 检查明确影片的真实分辨率、视频编码、音轨和内嵌字幕轨道，并解释播放、HDR、音频输出与字幕兼容风险',
      'parameters': {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '明确的影片或剧集名称'},
          'targetPlatform': {
            'type': 'string',
            'enum': ['macos', 'windows', 'ios', 'android'],
            'description': '要评估的播放端；默认 macOS',
          },
          'targetLanguage': {
            'type': 'string',
            'description': '期望字幕语言；默认 zh-CN',
          },
          'symptom': {
            'type': 'string',
            'enum': ['stutter', 'washedOut', 'noAudio', 'subtitleRendering'],
            'description': '用户正在排查的播放症状',
          },
        },
        'required': ['query'],
      },
    },
    {
      'name': 'inspect_naming_issues',
      'description':
          '只读检查文件名是否符合 Title (Year) / Show - SxxEyy 规范，给出当前名→建议名、规则、置信度与旁车关联；不改名、不移动文件',
      'parameters': {
        'type': 'object',
        'properties': {
          'searchQuery': {
            'type': 'string',
            'description': '可选标题关键词，缩小检查范围；省略则抽样扫描媒体库',
          },
          'limit': {
            'type': 'integer',
            'description': '最多返回多少条命名建议；默认 24，最大 48',
          },
        },
      },
    },
  ];

  static Future<Map<String, dynamic>> execute({
    required String name,
    required Map<String, dynamic> arguments,
    required MediaRepository mediaRepository,
    required PlaybackProgressRepository progressRepository,
    SemanticSearchService? semanticSearch,
    LibraryIntelligenceIndexer? intelligenceIndexer,
    MediaProbeService? mediaProbeService,
  }) async {
    switch (name) {
      case 'search_media':
        final searchTerm = arguments['searchTerm']?.toString();
        final genre = arguments['genre']?.toString();
        final minYear = arguments['minYear'] is int
            ? arguments['minYear'] as int
            : int.tryParse(arguments['minYear']?.toString() ?? '');
        final maxYear = arguments['maxYear'] is int
            ? arguments['maxYear'] as int
            : int.tryParse(arguments['maxYear']?.toString() ?? '');
        final minRating = arguments['minRating'] is num
            ? (arguments['minRating'] as num).toDouble()
            : double.tryParse(arguments['minRating']?.toString() ?? '');
        final unwatchedOnly = arguments['unwatchedOnly'] == true;

        final results = await mediaRepository.queryAdvanced(
          searchTerm: searchTerm,
          genres: genre != null && genre.isNotEmpty ? [genre] : null,
          minYear: minYear,
          maxYear: maxYear,
          minRating: minRating,
        );

        final items = <Map<String, dynamic>>[];
        for (final m in results.take(30)) {
          final progress = await progressRepository.getByMediaId(m.id);
          if (unwatchedOnly &&
              progress != null &&
              progress.position > Duration.zero) {
            continue;
          }
          items.add({
            'id': m.id,
            'title': m.title,
            'year': m.year,
            'type': m.type.name,
            'rating': m.rating,
            'genres': m.genres,
            'isFavorite': m.isFavorite,
            'hasWatched': progress != null && progress.position > Duration.zero,
          });
        }
        return {'count': items.length, 'media': items};

      case 'get_continue_watching':
        final progressItems = await progressRepository.getContinueWatching(
          limit: 12,
        );
        final items = <Map<String, dynamic>>[];
        for (final progress in progressItems) {
          final media = await mediaRepository.getById(progress.mediaId);
          if (media == null) continue;
          items.add({
            'id': media.id,
            'title': media.title,
            'year': media.year,
            'type': media.type.name,
            'positionMs': progress.position.inMilliseconds,
            'durationMs': progress.duration.inMilliseconds,
            'progressLabel': progress.progressLabel,
            'progressPercent': (progress.fractionWatched * 100).round(),
            'updatedAt': progress.updatedAt.toIso8601String(),
          });
        }
        return {'count': items.length, 'items': items};

      case 'get_recently_added':
        final recent = await mediaRepository.getRecentlyAdded(limit: 12);
        return {
          'count': recent.length,
          'media': [
            for (final media in recent)
              {
                'id': media.id,
                'title': media.title,
                'year': media.year,
                'type': media.type.name,
                'rating': media.rating,
                'dateAdded': media.dateAdded,
              },
          ],
        };

      case 'get_library_stats':
        final counts = await mediaRepository.countByType();
        final favorites = await mediaRepository.getFavorites();
        final all = await mediaRepository.browse(deduplicateShows: false);
        var watchedCount = 0;
        for (final m in all) {
          final progress = await progressRepository.getByMediaId(m.id);
          if (progress != null && progress.position > Duration.zero) {
            watchedCount++;
          }
        }
        return {
          'totalCount': all.length,
          'movieCount': counts[MediaType.movie] ?? 0,
          'tvCount': counts[MediaType.tv] ?? 0,
          'favoriteCount': favorites.length,
          'watchedCount': watchedCount,
          'unwatchedCount': (all.length - watchedCount).clamp(0, all.length),
        };

      case 'analyze_viewing_habits':
        final all = await mediaRepository.browse(deduplicateShows: false);
        final genreMap = <String, int>{};
        var watchedCount = 0;

        for (final m in all) {
          for (final g in m.genres) {
            genreMap[g] = (genreMap[g] ?? 0) + 1;
          }
          final progress = await progressRepository.getByMediaId(m.id);
          if (progress != null && progress.position > Duration.zero) {
            watchedCount++;
          }
        }
        final sortedGenres = genreMap.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));

        return {
          'totalMedia': all.length,
          'watchedMedia': watchedCount,
          'topGenres': sortedGenres.take(5).map((e) => e.key).toList(),
        };

      case 'inspect_library_health':
        final report = await LibraryHealthService(
          mediaRepository: mediaRepository,
          intelligenceIndexer: intelligenceIndexer,
          technicalProfiles: mediaProbeService?.profiles,
        ).inspect();
        return report.toPayload();

      case 'inspect_metadata_health':
        final all = await mediaRepository.browse(deduplicateShows: false);
        var missingPoster = 0;
        var missingRating = 0;
        var missingOverview = 0;
        final samples = <Map<String, dynamic>>[];
        for (final m in all) {
          final issues = <String>[];
          if (m.posterPath == null || m.posterPath!.isEmpty) {
            missingPoster++;
            issues.add('poster');
          }
          if (m.rating == null || m.rating!.isEmpty) {
            missingRating++;
            issues.add('rating');
          }
          if (m.overview == null || m.overview!.trim().isEmpty) {
            missingOverview++;
            issues.add('overview');
          }
          if (issues.isNotEmpty && samples.length < 8) {
            samples.add({'id': m.id, 'title': m.title, 'issues': issues});
          }
        }
        return {
          'totalChecked': all.length,
          'missingPosterCount': missingPoster,
          'missingRatingCount': missingRating,
          'missingOverviewCount': missingOverview,
          'samples': samples,
        };

      case 'inspect_media_issues':
        final issueType = arguments['issueType']?.toString() ?? 'duplicates';
        final all = await mediaRepository.browse(deduplicateShows: false);
        final matches = <Map<String, dynamic>>[];

        if (issueType == 'duplicates') {
          final healthService = LibraryHealthService(
            mediaRepository: mediaRepository,
            intelligenceIndexer: intelligenceIndexer,
            technicalProfiles: mediaProbeService?.profiles,
          );
          var findings = await healthService.inspectDuplicates();
          var probeAttemptedCount = 0;
          var probeSucceededCount = 0;
          final verifyWithProbe = arguments['verifyWithProbe'] == true;
          final probe = mediaProbeService;
          if (verifyWithProbe && probe != null) {
            final byId = {for (final media in all) media.id: media};
            final cachedProfiles = await probe.profiles.latestByMediaId();
            var remainingProbeSlots = 12;
            final groups = _duplicateFindingGroups(findings);
            for (final group in groups.values) {
              if (remainingProbeSlots <= 0) break;
              if (group.any(
                (finding) =>
                    finding.evidence == LibraryHealthEvidence.confirmed,
              )) {
                continue;
              }
              if (group.every(
                (finding) =>
                    finding.duplicateDiagnosis != null &&
                    finding.duplicateDiagnosis !=
                        DuplicateDiagnosis.needsVerification,
              )) {
                continue;
              }
              final missing = group
                  .map((finding) => byId[finding.mediaId])
                  .whereType<Media>()
                  .where((media) => cachedProfiles[media.id]?.succeeded != true)
                  .toList(growable: false);
              if (missing.isEmpty || missing.length > remainingProbeSlots) {
                continue;
              }

              final eligible = <Media>[];
              for (final media in missing) {
                final path = _localPath(media);
                if (path == null || !await File(path).exists()) {
                  eligible.clear();
                  break;
                }
                eligible.add(media);
              }
              // Probe a complete group or skip it. Partial technical evidence
              // must never be presented as a complete duplicate comparison.
              if (eligible.length != missing.length) continue;

              remainingProbeSlots -= eligible.length;
              for (final media in eligible) {
                probeAttemptedCount++;
                try {
                  final profile = await probe.probeMedia(media);
                  if (profile.succeeded) probeSucceededCount++;
                } catch (_) {}
              }
            }
            if (probeAttemptedCount > 0) {
              findings = await healthService.inspectDuplicates();
            }
          }

          final seenGroups = <String>{};
          for (final finding in findings) {
            final groupKey = finding.groupId ?? 'media:${finding.mediaId}';
            if (!seenGroups.add(groupKey)) continue;
            matches.add({
              'id': finding.mediaId,
              'title': finding.title,
              'issue': '${finding.detail} · ${finding.relatedCount} 个文件',
              'evidence': finding.evidence.name,
              if (finding.duplicateDiagnosis != null) ...{
                'diagnosis': finding.duplicateDiagnosis!.name,
                'diagnosisLabel': finding.duplicateDiagnosis!.label,
                'recommendation': finding.duplicateDiagnosis!.recommendation,
              },
            });
          }
          final classifiedGroupCount = _duplicateFindingGroups(findings).values
              .where(
                (group) => group.every(
                  (finding) =>
                      finding.duplicateDiagnosis != null &&
                      finding.duplicateDiagnosis !=
                          DuplicateDiagnosis.needsVerification,
                ),
              )
              .length;
          return {
            'issueType': issueType,
            'foundCount': matches.length,
            'affectedFileCount': findings.length,
            'items': matches.take(30).toList(),
            'deepVerification': verifyWithProbe,
            'probeAttemptedCount': probeAttemptedCount,
            'probeSucceededCount': probeSucceededCount,
            'classifiedGroupCount': classifiedGroupCount,
            'unclassifiedGroupCount': matches.length - classifiedGroupCount,
            'readOnly': true,
          };
        } else if (issueType == 'lowQuality') {
          final profiles =
              await mediaProbeService?.profiles.latestByMediaId() ?? const {};
          for (final item in all) {
            final profile = profiles[item.id];
            if (profile?.succeeded == true) {
              if (profile!.isLowResolution) {
                matches.add({
                  'id': item.id,
                  'title': item.title,
                  'issue': 'ffprobe 确认视频流为 ${profile.resolutionLabel}',
                  'evidence': 'confirmed',
                });
              }
              continue;
            }
            final val = '${item.title} ${item.path}'.toLowerCase();
            if (RegExp(
                  r'(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])',
                ).hasMatch(val) ||
                val.contains('sd')) {
              matches.add({
                'id': item.id,
                'title': item.title,
                'issue': '名称包含低分辨率标记，尚未 ffprobe 验证',
                'evidence': 'candidate',
              });
            }
          }
        } else if (issueType == 'missingSubtitles') {
          final profiles =
              await mediaProbeService?.profiles.latestByMediaId() ?? const {};
          for (final item in all) {
            final path = _localPath(item);
            if (path == null) continue;
            final file = File(path);
            if (!await file.exists()) continue;
            final sidecars = await ExternalSubtitleFinder.findFor(path);
            if (sidecars.isEmpty) {
              final profile = profiles[item.id];
              if (profile?.succeeded == true && profile!.hasEmbeddedSubtitles) {
                continue;
              }
              matches.add({
                'id': item.id,
                'title': item.title,
                'issue': profile?.succeeded == true
                    ? 'ffprobe 未发现内嵌字幕，且同目录没有字幕旁车'
                    : '同目录无字幕旁车，内嵌字幕尚未验证',
                'evidence': profile?.succeeded == true
                    ? 'confirmed'
                    : 'candidate',
              });
            }
          }
        } else if (issueType == 'missingPreferredTextSubtitles') {
          final profiles =
              await mediaProbeService?.profiles.latestByMediaId() ?? const {};
          final targetLanguage =
              arguments['targetLanguage']?.toString().trim() ?? '';
          final searchQuery = arguments['searchQuery']?.toString().trim() ?? '';
          final candidates = searchQuery.isEmpty
              ? all
              : await mediaRepository.search(searchQuery, limit: 30);
          var readyCount = 0;
          var unavailableCount = 0;
          var forcedOnlyCount = 0;
          var imageOnlyCount = 0;
          var languageUnverifiedCount = 0;
          var missingCount = 0;

          for (final item in candidates) {
            final path = _localPath(item);
            if (path == null || !await File(path).exists()) continue;
            final sidecars = await ExternalSubtitleFinder.findFor(path);
            final assessment = const SubtitleReadinessService().assess(
              profiles[item.id],
              sidecars: sidecars,
              targetLanguage: targetLanguage.isEmpty ? 'zh-CN' : targetLanguage,
            );
            switch (assessment.state) {
              case SubtitleReadinessState.ready:
                readyCount++;
                continue;
              case SubtitleReadinessState.unavailable:
                unavailableCount++;
              case SubtitleReadinessState.forcedOnly:
                forcedOnlyCount++;
              case SubtitleReadinessState.imageOnly:
                imageOnlyCount++;
              case SubtitleReadinessState.languageUnverified:
                languageUnverifiedCount++;
              case SubtitleReadinessState.missing:
                missingCount++;
            }
            matches.add({
              'id': item.id,
              'title': item.title,
              'issue': assessment.summary,
              'readinessState': assessment.state.name,
              'diagnosisLabel': assessment.state.label,
              'recommendation': assessment.recommendation,
              'evidence': switch (assessment.state) {
                SubtitleReadinessState.missing => 'confirmed',
                SubtitleReadinessState.unavailable => 'unavailable',
                SubtitleReadinessState.forcedOnly ||
                SubtitleReadinessState.imageOnly ||
                SubtitleReadinessState.languageUnverified => 'candidate',
                SubtitleReadinessState.ready => 'confirmed',
              },
            });
          }
          return {
            'issueType': issueType,
            'targetLanguage': targetLanguage.isEmpty ? 'zh-CN' : targetLanguage,
            'checkedCount': candidates.length,
            'foundCount': matches.length,
            'readyCount': readyCount,
            'forcedOnlyCount': forcedOnlyCount,
            'imageOnlyCount': imageOnlyCount,
            'languageUnverifiedCount': languageUnverifiedCount,
            'missingCount': missingCount,
            'unavailableCount': unavailableCount,
            'items': matches.take(30).toList(),
            'readOnly': true,
          };
        }
        return {
          'issueType': issueType,
          'foundCount': matches.length,
          'items': matches.take(30).toList(),
        };

      case 'create_smart_collection':
      case 'batch_generate_subtitles':
      case 'rebuild_intelligence_index':
      case 'rematch_metadata':
        return {'status': 'ready_for_plan_generation', 'args': arguments};

      case 'search_dialogue_scenes':
        final query = arguments['query']?.toString().trim() ?? '';
        if (query.isEmpty) {
          return {'error': 'query is required'};
        }
        if (semanticSearch == null) {
          return {
            'error': 'semantic search is not available',
            'hint': '在 Media Intelligence 中先建立字幕索引',
          };
        }
        final results = await semanticSearch.search(query, limit: 12);
        final scenes = [
          for (final item in results)
            if (item.isScene || item.startMs != null)
              {
                'title': item.title,
                'year': item.year,
                'mediaId': item.mediaId,
                'startMs': item.startMs,
                'endMs': item.endMs,
                'snippet': item.snippet,
                'reason': item.reason,
                'score': item.score,
                'playable': item.isScene,
              },
        ];
        return {
          'count': scenes.length,
          'scenes': scenes,
          if (scenes.isEmpty)
            'hint': '无时间轴命中。请确认已 Index library 且存在字幕旁车或 ASR 结果。',
        };

      case 'get_intelligence_status':
        final indexer = intelligenceIndexer;
        if (indexer == null) {
          return {
            'error': 'intelligence indexer is not available',
            'hint': '打开 Media Intelligence 页面建立索引',
          };
        }
        final counts = await indexer.statusCounts();
        return {
          ...counts,
          'hint': (counts['assetsWithTranscripts'] ?? 0) == 0
              ? '尚未发现对白索引：放入 .srt/.vtt 旁车后点击 Index library。'
              : '已有部分对白索引，可在 Ask Filmly / 对话中搜索场景。',
        };

      case 'inspect_media_technical':
        final query = arguments['query']?.toString().trim() ?? '';
        if (query.isEmpty) return {'error': '请提供明确的影片或剧集名称'};
        final probe = mediaProbeService;
        if (probe == null) {
          return {'error': '本机技术检测服务不可用'};
        }
        final target = PlaybackTarget.fromString(
          arguments['targetPlatform']?.toString(),
        );
        final requestedLanguage =
            arguments['targetLanguage']?.toString().trim() ?? '';
        final symptom = PlaybackSymptom.fromString(
          arguments['symptom']?.toString(),
        );
        final matches = await mediaRepository.search(query, limit: 5);
        final items = <Map<String, dynamic>>[];
        for (final media in matches) {
          try {
            final profile = await probe.probeMedia(media);
            final playbackDiagnosis = const PlaybackCompatibilityService()
                .analyze(
                  profile,
                  target: target,
                  targetLanguage: requestedLanguage.isEmpty
                      ? 'zh-CN'
                      : requestedLanguage,
                  symptom: symptom,
                );
            items.add({
              'id': media.id,
              'title': media.title,
              'status': profile.status,
              'container': profile.container,
              'durationMs': profile.durationMs,
              'videoCodec': profile.videoCodec,
              'videoProfile': profile.videoProfile,
              'videoLevel': profile.videoLevel,
              'width': profile.width,
              'height': profile.height,
              'resolution': profile.resolutionLabel,
              'pixelFormat': profile.pixelFormat,
              'bitDepth': profile.bitDepth,
              'bitRate': profile.bitRate,
              'frameRate': profile.frameRate,
              'hdr': profile.isHdr,
              'audioTrackCount': profile.audioTracks.length,
              'audioLanguages': profile.audioTracks
                  .map((track) => track.language)
                  .where((value) => value.isNotEmpty)
                  .toSet()
                  .toList(growable: false),
              'embeddedSubtitleCount': profile.subtitleTracks.length,
              'embeddedFontCount': profile.embeddedFontCount,
              'subtitleLanguages': profile.subtitleTracks
                  .map((track) => track.language)
                  .where((value) => value.isNotEmpty)
                  .toSet()
                  .toList(growable: false),
              'quality': profile.isLowResolution
                  ? 'confirmed-low-resolution'
                  : 'verified',
              'playbackDiagnosis': playbackDiagnosis.toJson(),
              if (profile.error != null) 'error': profile.error,
            });
          } catch (_) {
            items.add({
              'id': media.id,
              'title': media.title,
              'status': 'unavailable',
              'error': '本地文件当前无法检测',
            });
          }
        }
        return {
          'query': query,
          'count': items.length,
          'items': items,
          if (matches.isEmpty) 'hint': '媒体库中没有找到该标题',
          'readOnly': true,
        };

      case 'inspect_naming_issues':
        final searchQuery = arguments['searchQuery']?.toString().trim() ?? '';
        final requestedLimit = arguments['limit'] is int
            ? arguments['limit'] as int
            : int.tryParse(arguments['limit']?.toString() ?? '') ?? 24;
        final limit = requestedLimit.clamp(1, maxPersistedResultItems);
        final candidates = searchQuery.isEmpty
            ? await mediaRepository.browse(deduplicateShows: false)
            : await mediaRepository.queryAdvanced(searchTerm: searchQuery);
        // Prefer local/mounted paths for sidecar association; remote-only
        // libraries still receive stem proposals from metadata.
        final scoped = candidates.take(200).toList(growable: false);
        final proposals = const MediaNamingService().scan(
          scoped,
          limit: limit,
        );
        final needsRename = proposals.where((item) => item.needsRename).length;
        final blocked = proposals.where((item) => item.blocked).length;
        final collisions = proposals
            .where((item) => item.collisionRisk)
            .length;
        return {
          'searchQuery': searchQuery,
          'checkedCount': scoped.length,
          'foundCount': proposals.length,
          'needsRenameCount': needsRename,
          'blockedCount': blocked,
          'collisionRiskCount': collisions,
          'items': proposals.map((item) => item.toJson()).toList(growable: false),
          'readOnly': true,
          'writeEnabled': false,
          'hint': '本次仅为命名 dry-run：不会改名、移动文件或重写旁车。',
        };

      default:
        return {'error': 'Unknown tool: $name'};
    }
  }

  /// Default number of result rows shown collapsed in the conversation UI.
  static const int collapsedResultLimit = 12;

  /// Upper bound for durable result rows stored on a conversation message.
  ///
  /// The UI collapses to [collapsedResultLimit] and can expand in place when
  /// more matches were persisted.
  static const int maxPersistedResultItems = 48;

  /// Converts raw tool payloads into a compact, persisted action list.
  ///
  /// Raw payloads can contain local paths or temporary playback URLs. Only
  /// stable media ids, display text, and timestamps cross this boundary.
  static List<AgentResultItem> resultItemsFor({
    required String name,
    required Map<String, dynamic> payload,
  }) {
    final results = <AgentResultItem>[];

    if (name == 'search_media' || name == 'get_recently_added') {
      for (final item in _maps(payload['media'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        if (mediaId.isEmpty || title.isEmpty) continue;
        results.add(
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: mediaId,
            title: title,
            subtitle: _detailLine([
              _mediaTypeLabel(item['type']),
              item['year'],
              if (item['rating'] != null &&
                  item['rating'].toString().trim().isNotEmpty)
                '评分 ${item['rating']}',
              if (item['hasWatched'] == true) '有播放记录',
            ]),
          ),
        );
      }
    } else if (name == 'get_continue_watching') {
      for (final item in _maps(payload['items'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        final startMs = _asInt(item['positionMs']);
        if (mediaId.isEmpty || title.isEmpty || startMs == null) continue;
        results.add(
          AgentResultItem(
            action: AgentResultAction.playAt,
            mediaId: mediaId,
            title: title,
            startMs: startMs,
            subtitle: _detailLine([
              item['year'],
              item['progressLabel'],
              if (item['progressPercent'] != null)
                '已看 ${item['progressPercent']}%',
            ]),
          ),
        );
      }
    } else if (name == 'inspect_library_health') {
      for (final item in _maps(payload['findings'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        if (mediaId.isEmpty || title.isEmpty) continue;
        final category =
            item['categoryLabel']?.toString() ??
            _healthCategoryLabel(item['category']?.toString() ?? '');
        final detail = item['detail']?.toString() ?? '';
        results.add(
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: mediaId,
            title: title,
            category: category,
            evidence: _healthEvidence(item['evidence']),
            subtitle: detail,
          ),
        );
      }
    } else if (name == 'inspect_metadata_health') {
      for (final item in _maps(payload['samples'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        if (mediaId.isEmpty || title.isEmpty) continue;
        final issues = item['issues'] is List
            ? (item['issues'] as List)
                  .map((issue) => _metadataIssueLabel(issue.toString()))
                  .join('、')
            : '';
        results.add(
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: mediaId,
            title: title,
            subtitle: issues.isEmpty ? '元数据需要检查' : '缺少 $issues',
          ),
        );
      }
    } else if (name == 'inspect_media_issues') {
      for (final item in _maps(payload['items'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        if (mediaId.isEmpty || title.isEmpty) continue;
        results.add(
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: mediaId,
            title: title,
            category: item['diagnosisLabel']?.toString() ?? '',
            subtitle: _detailLine([
              item['issue'],
              item['recommendation'] == null
                  ? null
                  : '建议：${item['recommendation']}',
            ]),
            evidence: item['evidence'] == null
                ? AgentResultEvidence.info
                : _healthEvidence(item['evidence']),
          ),
        );
      }
    } else if (name == 'search_dialogue_scenes') {
      for (final item in _maps(payload['scenes'])) {
        final mediaId = item['mediaId']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        final startMs = _asInt(item['startMs']);
        if (mediaId.isEmpty || title.isEmpty || startMs == null) continue;
        results.add(
          AgentResultItem(
            action: AgentResultAction.playAt,
            mediaId: mediaId,
            title: title,
            startMs: startMs,
            endMs: _asInt(item['endMs']),
            subtitle: _detailLine([
              _formatMs(startMs),
              item['snippet'],
              item['reason'],
            ]),
          ),
        );
      }
    } else if (name == 'inspect_media_technical') {
      for (final item in _maps(payload['items'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        if (mediaId.isEmpty || title.isEmpty) continue;
        final unavailable = item['status']?.toString() != 'succeeded';
        final diagnosis = item['playbackDiagnosis'] is Map
            ? Map<String, dynamic>.from(item['playbackDiagnosis'] as Map)
            : const <String, dynamic>{};
        final attentionCount = _asInt(diagnosis['attentionCount']) ?? 0;
        final advisoryTitles = _maps(diagnosis['advisories'])
            .map((advisory) => advisory['title']?.toString() ?? '')
            .where((value) => value.isNotEmpty)
            .take(2)
            .join('、');
        results.add(
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: mediaId,
            title: title,
            category: '播放诊断',
            evidence: unavailable
                ? AgentResultEvidence.unavailable
                : attentionCount > 0
                ? AgentResultEvidence.candidate
                : AgentResultEvidence.confirmed,
            subtitle: unavailable
                ? item['error']?.toString() ?? '无法检测'
                : _detailLine([
                    item['resolution'],
                    item['videoCodec'],
                    '音轨 ${item['audioTrackCount'] ?? 0}',
                    '内嵌字幕 ${item['embeddedSubtitleCount'] ?? 0}',
                    item['hdr'] == true ? 'HDR' : null,
                    if (advisoryTitles.isNotEmpty) advisoryTitles,
                  ]),
          ),
        );
      }
    } else if (name == 'inspect_naming_issues') {
      for (final item in _maps(payload['items'])) {
        final mediaId = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        if (mediaId.isEmpty || title.isEmpty) continue;
        final blocked = item['blocked'] == true;
        final collision = item['collisionRisk'] == true;
        final currentName = item['currentName']?.toString() ?? '';
        final proposedName = item['proposedName']?.toString() ?? '';
        results.add(
          AgentResultItem(
            action: AgentResultAction.openMedia,
            mediaId: mediaId,
            title: title,
            category: '命名建议',
            evidence: blocked
                ? AgentResultEvidence.unavailable
                : collision
                ? AgentResultEvidence.candidate
                : AgentResultEvidence.confirmed,
            subtitle: blocked
                ? _detailLine([
                    item['evidence'],
                    item['blockReason'] == null
                        ? null
                        : '原因 ${item['blockReason']}',
                  ])
                : _detailLine([
                    currentName.isEmpty ? null : '当前 $currentName',
                    proposedName.isEmpty ? null : '建议 $proposedName',
                    item['ruleId'],
                    item['evidence'],
                  ]),
          ),
        );
      }
    }

    final seen = <String>{};
    return results
        .where(
          (item) => seen.add(
            '${item.action.name}|${item.mediaId}|${item.startMs ?? -1}|'
            '${item.category}',
          ),
        )
        .take(maxPersistedResultItems)
        .toList(growable: false);
  }

  /// Removes local identities and source details before a tool response is
  /// returned to a cloud model. The local engine has already converted the raw
  /// payload into actionable result items, so the Provider only needs titles,
  /// evidence text, aggregate counts, and timestamps.
  static Map<String, dynamic> providerPayloadFor(Map<String, dynamic> payload) {
    final sanitized = _sanitizeProviderValue(payload);
    return sanitized is Map<String, dynamic> ? sanitized : const {};
  }

  static Object? _sanitizeProviderValue(Object? value) {
    if (value is Map) {
      final result = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (_providerPrivateKeys.contains(key.toLowerCase())) continue;
        result[key] = _sanitizeProviderValue(entry.value);
      }
      return result;
    }
    if (value is List) {
      return value.map(_sanitizeProviderValue).toList(growable: false);
    }
    return value;
  }

  static const _providerPrivateKeys = {
    'id',
    'mediaid',
    'mediaids',
    'assetid',
    'path',
    'fullpath',
    'uri',
    'url',
    'httppheaders',
    'httpheaders',
    'authorization',
    'token',
    'apikey',
    'filehash',
    'artifacts',
  };

  static Iterable<Map<String, dynamic>> _maps(Object? raw) sync* {
    if (raw is! List) return;
    for (final item in raw) {
      if (item is Map) {
        yield item.map((key, value) => MapEntry(key.toString(), value));
      }
    }
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  static String _detailLine(Iterable<Object?> parts) {
    return parts
        .map((value) => value?.toString().trim() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet()
        .join(' · ');
  }

  static String _mediaTypeLabel(Object? value) => switch (value?.toString()) {
    'tv' => '电视剧',
    'movie' => '电影',
    _ => '',
  };

  static String _metadataIssueLabel(String value) => switch (value) {
    'poster' => '海报',
    'rating' => '评分',
    'overview' => '简介',
    _ => value,
  };

  static String _healthCategoryLabel(String value) => switch (value) {
    'duplicates' => '重复媒体',
    'metadata' => '元数据',
    'subtitles' => '字幕',
    'quality' => '画质',
    'access' => '来源可达性',
    _ => value,
  };

  static AgentResultEvidence _healthEvidence(Object? value) =>
      switch (value?.toString()) {
        'confirmed' => AgentResultEvidence.confirmed,
        'candidate' => AgentResultEvidence.candidate,
        'unavailable' => AgentResultEvidence.unavailable,
        _ => AgentResultEvidence.info,
      };

  static String _formatMs(int ms) {
    final duration = Duration(milliseconds: ms);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(duration.inHours)}:'
        '${two(duration.inMinutes.remainder(60))}:'
        '${two(duration.inSeconds.remainder(60))}';
  }

  static String? _localPath(Media item) {
    final raw = (item.fullPath?.trim().isNotEmpty == true)
        ? item.fullPath!.trim()
        : item.path.trim();
    if (raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri?.scheme == 'file') return uri!.toFilePath();
    if (uri?.hasScheme == true) return null;
    return raw;
  }

  static Map<String, List<LibraryHealthFinding>> _duplicateFindingGroups(
    Iterable<LibraryHealthFinding> findings,
  ) {
    final groups = <String, List<LibraryHealthFinding>>{};
    for (final finding in findings) {
      final key = finding.groupId ?? 'media:${finding.mediaId}';
      groups.putIfAbsent(key, () => []).add(finding);
    }
    return groups;
  }
}
