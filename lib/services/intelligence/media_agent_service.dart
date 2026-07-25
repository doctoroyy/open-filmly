import 'dart:io';

import 'package:path/path.dart' as p;

import '../../data/intelligence/agent_models.dart';
import '../../data/intelligence/agent_run_repository.dart';
import '../../data/intelligence/smart_collection_repository.dart';
import '../../data/models/media.dart';
import '../../data/repositories/media_repository.dart';
import '../../data/repositories/playback_progress_repository.dart';
import '../playback/external_subtitle_finder.dart';
import 'agent_planner.dart';
import 'library_intelligence_indexer.dart';
import 'local_rule_agent_planner.dart';
import 'media_naming_service.dart';
import 'media_probe_service.dart';
import 'subtitle_readiness_service.dart';

typedef AgentSubtitleGenerator = Future<List<String>> Function(Media media);
typedef AgentMetadataCandidateFinder =
    Future<AgentMetadataMatchCandidate?> Function(Media media, String query);
typedef AgentMetadataMatcher =
    Future<bool> Function(String mediaId, int tmdbId, MediaType type);

class AgentMetadataMatchCandidate {
  const AgentMetadataMatchCandidate({
    required this.tmdbId,
    required this.type,
    required this.title,
    required this.year,
    required this.confidence,
  });

  final int tmdbId;
  final MediaType type;
  final String title;
  final String year;
  final String confidence;
}

/// Executes a deliberately small, safe set of local-media automations.
/// Every operation is persisted as a preview first and requires an explicit
/// confirmation before execution. Destructive file operations are not part of
/// this service.
class MediaAgentService {
  static const longUnwatchedDays = 90;
  static const intelligenceRepairBatchLimit = 50;
  static const metadataRematchBatchLimit = 10;

  MediaAgentService({
    required this.mediaRepository,
    required this.progressRepository,
    required this.runs,
    required this.collections,
    this.subtitleGenerator,
    this.metadataCandidateFinder,
    this.metadataMatcher,
    this.intelligenceIndexer,
    this.mediaProbeService,
    this.subtitleTargetLanguage = 'zh-CN',
    this.planner,
  });

  final MediaRepository mediaRepository;
  final PlaybackProgressRepository progressRepository;
  final AgentRunRepository runs;
  final SmartCollectionRepository collections;
  final AgentSubtitleGenerator? subtitleGenerator;
  final AgentMetadataCandidateFinder? metadataCandidateFinder;
  final AgentMetadataMatcher? metadataMatcher;
  final LibraryIntelligenceIndexer? intelligenceIndexer;
  final MediaProbeService? mediaProbeService;
  final String subtitleTargetLanguage;
  final MediaAgentPlanner? planner;

  Future<MediaAgentPlan> planFromRequest(String request) async {
    final agentPlanner = planner;
    if (agentPlanner == null) {
      // Offline fallback so common Chinese library jobs work without Gemini.
      final intent = await const LocalRuleAgentPlanner().plan(request);
      return plan(
        intent.operation,
        query: intent.query,
        collectionName: intent.collectionName,
      );
    }
    final intent = await agentPlanner.plan(request);
    return plan(
      intent.operation,
      query: intent.query,
      collectionName: intent.collectionName,
    );
  }

  Future<MediaAgentPlan> plan(
    MediaAgentOperation operation, {
    String query = '',
    String? collectionName,
  }) async {
    final media = await mediaRepository.browse(deduplicateShows: false);
    final metadataMatches = <Map<String, dynamic>>[];
    final namingProposals = <Map<String, dynamic>>[];
    final candidates = switch (operation) {
      MediaAgentOperation.batchSubtitles => await _subtitleCandidates(
        media,
        query,
      ),
      MediaAgentOperation.findDuplicates => _duplicateCandidates(media),
      MediaAgentOperation.inspectLowQuality =>
        media.where(_isLowQuality).toList(),
      MediaAgentOperation.smartCollection => await _collectionCandidates(
        media,
        query,
      ),
      MediaAgentOperation.rematchMetadata => await _metadataRematchCandidates(
        media,
        query,
        metadataMatches,
      ),
      MediaAgentOperation.rebuildIntelligenceIndex =>
        await _intelligenceRepairCandidates(media, query),
      MediaAgentOperation.listUnwatched => await _unwatchedCandidates(media),
      MediaAgentOperation.customFilter => await _collectionCandidates(
        media,
        query,
      ),
      MediaAgentOperation.libraryReport => media,
      MediaAgentOperation.namingDryRun => _namingCandidates(
        media,
        query,
        namingProposals,
      ),
    };
    final name = collectionName?.trim().isNotEmpty == true
        ? collectionName!.trim()
        : (query.trim().isEmpty ? '智能合集' : query.trim());
    final createdAt = DateTime.now();
    final planId = '${createdAt.microsecondsSinceEpoch}-${operation.name}';
    final metadataByMediaId = {
      for (final match in metadataMatches)
        match['mediaId']?.toString() ?? '': match,
    };
    final namingByMediaId = {
      for (final match in namingProposals)
        match['mediaId']?.toString() ?? '': match,
    };
    final preview = candidates
        .take(50)
        .map(
          (item) => AgentPreviewItem(
            title: item.title,
            detail: operation == MediaAgentOperation.rematchMetadata
                ? _metadataPreviewDetail(item, metadataByMediaId[item.id])
                : operation == MediaAgentOperation.namingDryRun
                ? _namingPreviewDetail(namingByMediaId[item.id])
                : _previewDetail(operation, item),
            mediaId: item.id,
          ),
        )
        .toList(growable: false);
    final plan = MediaAgentPlan(
      id: planId,
      operation: operation,
      title: operation.label,
      description: _description(operation, candidates.length, query, name),
      preview: preview,
      parameters: {
        'mediaIds': candidates.map((item) => item.id).toList(growable: false),
        'excludedMediaIds': const <String>[],
        'snapshotCreatedAt': createdAt.toIso8601String(),
        'snapshotCount': candidates.length,
        if (operation == MediaAgentOperation.smartCollection) ...{
          'query': query.trim(),
          'name': name,
        },
        if (operation == MediaAgentOperation.batchSubtitles) ...{
          'query': query.trim(),
          'targetLanguage': subtitleTargetLanguage,
        },
        if (operation == MediaAgentOperation.rematchMetadata)
          'metadataMatches': metadataMatches,
        if (operation == MediaAgentOperation.namingDryRun) ...{
          'query': query.trim(),
          'writeEnabled': false,
          'namingProposals': namingProposals,
        },
      },
      createdAt: createdAt,
    );
    await runs.create(plan);
    return plan;
  }

  /// Drops a preview row from a planned run before confirmation.
  Future<MediaAgentRun> excludeFromPlan(String planId, String mediaId) async {
    final run = await runs.getById(planId);
    if (run == null) throw StateError('找不到 Agent 计划');
    if (run.status != MediaAgentRunStatus.planned) {
      throw StateError('只有计划中的条目可以排除');
    }
    if (!run.operation.supportsPreviewExclusion) {
      throw StateError('这个计划不支持逐条排除');
    }
    final target = mediaId.trim();
    if (target.isEmpty) throw StateError('缺少要排除的媒体 ID');

    final remainingIds = _stringList(
      run.plan.parameters['mediaIds'],
    ).where((id) => id != target).toList(growable: false);
    final excluded = {
      ..._stringList(run.plan.parameters['excludedMediaIds']),
      target,
    }.toList(growable: false);
    final preview = run.plan.preview
        .where((item) => item.mediaId != target)
        .toList(growable: false);

    final parameters = Map<String, dynamic>.from(run.plan.parameters)
      ..['mediaIds'] = remainingIds
      ..['excludedMediaIds'] = excluded
      ..['snapshotCount'] = remainingIds.length;

    if (run.operation == MediaAgentOperation.namingDryRun) {
      final proposals = _mapList(run.plan.parameters['namingProposals'])
          .where((item) => item['mediaId']?.toString() != target)
          .toList(growable: false);
      parameters['namingProposals'] = proposals;
    }
    if (run.operation == MediaAgentOperation.rematchMetadata) {
      final matches = _mapList(run.plan.parameters['metadataMatches'])
          .where((item) => item['mediaId']?.toString() != target)
          .toList(growable: false);
      parameters['metadataMatches'] = matches;
    }

    final updated = MediaAgentPlan(
      id: run.plan.id,
      operation: run.plan.operation,
      title: run.plan.title,
      description: _description(
        run.plan.operation,
        remainingIds.length,
        run.plan.parameters['query']?.toString() ?? '',
        run.plan.parameters['name']?.toString() ?? '智能合集',
      ),
      preview: preview,
      parameters: parameters,
      createdAt: run.plan.createdAt,
    );
    await runs.replacePlan(updated);
    return (await runs.getById(planId))!;
  }

  Future<MediaAgentRun> confirm(String planId) async {
    final run = await runs.getById(planId);
    if (run == null) throw StateError('找不到 Agent 计划');
    if (run.status != MediaAgentRunStatus.planned) {
      throw StateError('这个计划当前不能确认：${run.status.name}');
    }
    if (run.operation == MediaAgentOperation.namingDryRun) {
      final refreshed = await _reobserveNamingPlan(run);
      if (refreshed.preview.isEmpty) {
        throw StateError('复核后没有仍然有效的命名建议；源文件可能已改名或移走，请重新生成计划');
      }
      await runs.replacePlan(refreshed);
    }
    await runs.setStatus(planId, MediaAgentRunStatus.confirmed);
    return (await runs.getById(planId))!;
  }

  Future<MediaAgentRun> cancel(String planId) async {
    final run = await runs.getById(planId);
    if (run == null) throw StateError('找不到 Agent 计划');
    if (run.status != MediaAgentRunStatus.planned &&
        run.status != MediaAgentRunStatus.confirmed) {
      throw StateError('这个计划当前不能取消：${run.status.name}');
    }
    await runs.setStatus(
      planId,
      MediaAgentRunStatus.cancelled,
      result: {
        'outcome': 'cancelled',
        'summary': '计划已取消，未执行任何操作。',
        'cancelledAt': DateTime.now().toIso8601String(),
      },
    );
    return (await runs.getById(planId))!;
  }

  Future<MediaAgentRun> execute(String planId) async {
    final run = await runs.getById(planId);
    if (run == null) throw StateError('找不到 Agent 计划');
    if (run.status != MediaAgentRunStatus.confirmed) {
      throw StateError('必须先确认计划才能执行');
    }
    await runs.setStatus(planId, MediaAgentRunStatus.running);
    try {
      final result = await _execute(run);
      final outcome = result['outcome']?.toString();
      final status = switch (outcome) {
        'failed' => MediaAgentRunStatus.failed,
        'partial' => MediaAgentRunStatus.partial,
        _ => MediaAgentRunStatus.succeeded,
      };
      await runs.setStatus(
        planId,
        status,
        result: result,
        error: status == MediaAgentRunStatus.failed
            ? result['summary']?.toString()
            : null,
      );
    } catch (error) {
      await runs.setStatus(
        planId,
        MediaAgentRunStatus.failed,
        error: error.toString(),
      );
    }
    return (await runs.getById(planId))!;
  }

  Future<MediaAgentRun> undo(String runId) async {
    final run = await runs.getById(runId);
    if (run == null) throw StateError('找不到 Agent 执行记录');
    if (run.status != MediaAgentRunStatus.succeeded &&
        run.status != MediaAgentRunStatus.partial) {
      throw StateError('只有成功执行的记录可以撤销');
    }
    if (!run.operation.canUndo) {
      throw StateError('这个操作不能完整撤销，因此不会显示虚假的撤销状态');
    }
    final collectionId = run.result['collectionId']?.toString();
    if (collectionId == null || collectionId.isEmpty) {
      throw StateError('找不到可撤销的合集记录');
    }
    await collections.deleteById(collectionId);
    if (await collections.getById(collectionId) != null) {
      throw StateError('撤销后验证失败：合集仍然存在');
    }
    await runs.setStatus(runId, MediaAgentRunStatus.undone);
    return (await runs.getById(runId))!;
  }

  Future<List<MediaAgentRun>> history({int limit = 50}) =>
      runs.list(limit: limit);

  Future<void> recoverInterrupted() => runs.recoverInterrupted();

  Future<Map<String, dynamic>> _execute(MediaAgentRun run) async {
    final ids = _stringList(
      run.plan.parameters['mediaIds'],
    ).toSet().toList(growable: false);
    final verifiedAt = DateTime.now().toIso8601String();
    switch (run.operation) {
      case MediaAgentOperation.batchSubtitles:
        final generator = subtitleGenerator;
        if (generator == null) {
          throw StateError('本地 AI Worker 未配置，无法批量生成字幕');
        }
        final artifacts = <String>[];
        final errors = <Map<String, String>>[];
        final skipped = <Map<String, String>>[];
        var processed = 0;
        var eligible = 0;
        var alreadySatisfied = 0;
        var unavailable = 0;
        for (final id in ids) {
          final media = await mediaRepository.getById(id);
          if (media == null) {
            unavailable++;
            skipped.add({'title': _planTitle(run, id), 'reason': '媒体记录已不存在'});
            continue;
          }
          final path = _mediaPath(media);
          if (path == null || !await File(path).exists()) {
            unavailable++;
            skipped.add({'title': media.title, 'reason': '本地文件当前不可访问'});
            continue;
          }
          final sidecars = await ExternalSubtitleFinder.findFor(path);
          final probe = mediaProbeService;
          final profile = probe == null ? null : await probe.probeMedia(media);
          final targetLanguage =
              run.plan.parameters['targetLanguage']?.toString().trim() ?? '';
          final readiness = const SubtitleReadinessService().assess(
            profile,
            sidecars: sidecars,
            targetLanguage: targetLanguage.isEmpty
                ? subtitleTargetLanguage
                : targetLanguage,
          );
          if (readiness.isSearchReady) {
            alreadySatisfied++;
            skipped.add({'title': media.title, 'reason': readiness.summary});
            continue;
          }
          if (probe != null) {
            if (readiness.state == SubtitleReadinessState.unavailable) {
              unavailable++;
              skipped.add({'title': media.title, 'reason': readiness.summary});
              continue;
            }
          }

          eligible++;
          try {
            final generated = await generator(media);
            final verified = <String>[];
            for (final artifact in generated) {
              if (artifact.trim().isEmpty) continue;
              if (await File(artifact).exists()) verified.add(artifact);
            }
            if (verified.isEmpty) {
              errors.add({'title': media.title, 'reason': '生成器没有留下可验证的字幕文件'});
              continue;
            }
            artifacts.addAll(verified);
            processed++;
          } catch (error) {
            errors.add({'title': media.title, 'reason': error.toString()});
          }
        }

        final outcome =
            errors.isEmpty && unavailable == 0 && processed == eligible
            ? 'succeeded'
            : (processed > 0 || alreadySatisfied > 0 ? 'partial' : 'failed');
        final summary =
            '计划 ${ids.length} 项；生成 $processed 项，已有可搜索文本字幕 '
            '$alreadySatisfied 项，'
            '不可用 $unavailable 项，失败 ${errors.length} 项；'
            '验证到 ${artifacts.length} 个字幕文件。';
        return {
          'outcome': outcome,
          'summary': summary,
          'planned': ids.length,
          'eligible': eligible,
          'processed': processed,
          'alreadySatisfied': alreadySatisfied,
          'unavailable': unavailable,
          'failed': errors.length,
          'errors': errors,
          'skipped': skipped,
          'artifacts': artifacts,
          'verifiedArtifactCount': artifacts.length,
          'verified': outcome == 'succeeded',
          'verifiedAt': verifiedAt,
        };
      case MediaAgentOperation.findDuplicates:
      case MediaAgentOperation.inspectLowQuality:
      case MediaAgentOperation.listUnwatched:
      case MediaAgentOperation.customFilter:
      case MediaAgentOperation.libraryReport:
        final existing = <String>[];
        final missing = <String>[];
        for (final id in ids) {
          if (await mediaRepository.getById(id) == null) {
            missing.add(_planTitle(run, id));
          } else {
            existing.add(id);
          }
        }
        return {
          'outcome': missing.isEmpty ? 'succeeded' : 'partial',
          'summary':
              '重新验证 ${ids.length} 项，仍存在 ${existing.length} 项，'
              '已失效 ${missing.length} 项。本操作只生成报告。',
          'mediaIds': existing,
          'count': existing.length,
          'missingTitles': missing,
          'readOnly': true,
          'verified': true,
          'verifiedAt': verifiedAt,
        };
      case MediaAgentOperation.namingDryRun:
        return _executeNamingDryRun(run, ids: ids, verifiedAt: verifiedAt);
      case MediaAgentOperation.smartCollection:
        final name = run.plan.parameters['name']?.toString() ?? '智能合集';
        final query = run.plan.parameters['query']?.toString() ?? '';
        final existing = <String>[];
        final missing = <String>[];
        for (final id in ids) {
          if (await mediaRepository.getById(id) == null) {
            missing.add(_planTitle(run, id));
          } else {
            existing.add(id);
          }
        }
        if (existing.isEmpty) {
          return {
            'outcome': 'failed',
            'summary': '执行前复核后没有仍然存在的媒体，未创建合集。',
            'planned': ids.length,
            'missingTitles': missing,
            'verified': false,
            'verifiedAt': verifiedAt,
          };
        }
        final collection = await collections.upsert(
          name: name,
          query: query,
          mediaIds: existing,
        );
        final persisted = await collections.getById(collection.id);
        final verified =
            persisted != null &&
            persisted.mediaIds.toSet().containsAll(existing) &&
            existing.toSet().containsAll(persisted.mediaIds);
        return {
          'outcome': verified
              ? (missing.isEmpty ? 'succeeded' : 'partial')
              : 'failed',
          'summary': verified
              ? '已创建并验证“$name”，包含 ${existing.length} 项；'
                    '执行前失效 ${missing.length} 项。'
              : '合集写入后验证失败。',
          'collectionId': collection.id,
          'mediaIds': existing,
          'planned': ids.length,
          'missingTitles': missing,
          'verified': verified,
          'verifiedAt': verifiedAt,
        };
      case MediaAgentOperation.rematchMetadata:
        final matcher = metadataMatcher;
        if (matcher == null) {
          throw StateError('TMDB 元数据匹配服务不可用');
        }
        final matches = _mapList(run.plan.parameters['metadataMatches']);
        var applied = 0;
        var alreadyMatched = 0;
        var stale = 0;
        var unavailable = 0;
        final errors = <Map<String, String>>[];
        final skipped = <Map<String, String>>[];
        for (final match in matches) {
          final id = match['mediaId']?.toString() ?? '';
          final tmdbId = _intValue(match['tmdbId']);
          final type = MediaType.fromString(match['type']?.toString());
          if (!ids.contains(id) || id.isEmpty || tmdbId == null) {
            errors.add({'title': '无效候选', 'reason': '计划中的 TMDB 候选不完整'});
            continue;
          }
          final media = await mediaRepository.getById(id);
          if (media == null) {
            unavailable++;
            skipped.add({'title': _planTitle(run, id), 'reason': '媒体记录已不存在'});
            continue;
          }
          if (_matchesTmdb(media, tmdbId, type)) {
            alreadyMatched++;
            skipped.add({
              'title': media.title,
              'reason': '执行前复核时已匹配到该 TMDB 条目',
            });
            continue;
          }

          final sourceTitle = match['sourceTitle']?.toString() ?? '';
          final sourceYear = match['sourceYear']?.toString() ?? '';
          if (media.title != sourceTitle || media.year != sourceYear) {
            stale++;
            skipped.add({'title': media.title, 'reason': '计划生成后元数据已经变化，未覆盖'});
            continue;
          }

          try {
            final success = await matcher(id, tmdbId, type);
            if (!success) {
              errors.add({'title': media.title, 'reason': 'TMDB 详情获取或写入失败'});
              continue;
            }
            if (!await _verifyMetadataMatch(
              mediaId: id,
              tmdbId: tmdbId,
              type: type,
              candidateTitle: match['title']?.toString() ?? '',
            )) {
              errors.add({'title': media.title, 'reason': '写入后未能验证 TMDB 身份'});
              continue;
            }
            applied++;
          } catch (_) {
            errors.add({'title': media.title, 'reason': '元数据匹配执行失败'});
          }
        }

        final outcome =
            errors.isEmpty &&
                unavailable == 0 &&
                stale == 0 &&
                applied + alreadyMatched == matches.length
            ? 'succeeded'
            : (applied > 0 || alreadyMatched > 0 ? 'partial' : 'failed');
        return {
          'outcome': outcome,
          'summary':
              '计划 ${matches.length} 项；应用并验证 $applied 项，'
              '执行前已匹配 $alreadyMatched 项，计划后变化 $stale 项，'
              '不可用 $unavailable 项，失败 ${errors.length} 项。',
          'planned': matches.length,
          'applied': applied,
          'alreadyMatched': alreadyMatched,
          'stale': stale,
          'unavailable': unavailable,
          'failed': errors.length,
          'errors': errors,
          'skipped': skipped,
          'verified': outcome == 'succeeded',
          'verifiedAt': verifiedAt,
        };
      case MediaAgentOperation.rebuildIntelligenceIndex:
        final indexer = intelligenceIndexer;
        if (indexer == null) {
          throw StateError('Media Intelligence 索引器不可用');
        }
        var repaired = 0;
        var alreadyCurrent = 0;
        var unavailable = 0;
        final errors = <Map<String, String>>[];
        final skipped = <Map<String, String>>[];
        for (final id in ids) {
          final media = await mediaRepository.getById(id);
          if (media == null) {
            unavailable++;
            skipped.add({'title': _planTitle(run, id), 'reason': '媒体记录已不存在'});
            continue;
          }

          final before = await indexer.assessMedia(media);
          if (before.state == IntelligenceIndexState.current) {
            alreadyCurrent++;
            skipped.add({'title': media.title, 'reason': '执行前复核时索引已经完整'});
            continue;
          }
          if (before.state == IntelligenceIndexState.unsupported ||
              before.state == IntelligenceIndexState.unavailable) {
            unavailable++;
            skipped.add({'title': media.title, 'reason': before.reason});
            continue;
          }

          try {
            final indexed = await indexer.indexMedia(media);
            if (indexed == null) {
              unavailable++;
              skipped.add({'title': media.title, 'reason': '本地来源当前不可索引'});
              continue;
            }
            final after = await indexer.assessMedia(media);
            if (after.state != IntelligenceIndexState.current) {
              errors.add({'title': media.title, 'reason': after.reason});
              continue;
            }
            repaired++;
          } catch (_) {
            errors.add({'title': media.title, 'reason': '索引重建失败'});
          }
        }

        final outcome =
            errors.isEmpty &&
                unavailable == 0 &&
                repaired + alreadyCurrent == ids.length
            ? 'succeeded'
            : (repaired > 0 || alreadyCurrent > 0 ? 'partial' : 'failed');
        return {
          'outcome': outcome,
          'summary':
              '计划 ${ids.length} 项；修复并验证 $repaired 项，'
              '执行前已恢复 $alreadyCurrent 项，不可用 $unavailable 项，'
              '失败 ${errors.length} 项。',
          'planned': ids.length,
          'repaired': repaired,
          'alreadyCurrent': alreadyCurrent,
          'unavailable': unavailable,
          'failed': errors.length,
          'errors': errors,
          'skipped': skipped,
          'verified': outcome == 'succeeded',
          'verifiedAt': verifiedAt,
        };
    }
  }

  Future<List<Media>> _unwatchedCandidates(List<Media> media) async {
    final result = <Media>[];
    final cutoff = DateTime.now().subtract(
      const Duration(days: longUnwatchedDays),
    );
    for (final item in media) {
      final progress = await progressRepository.getByMediaId(item.id);
      final addedAt = DateTime.tryParse(item.dateAdded);
      final oldEnough = addedAt == null || addedAt.isBefore(cutoff);
      final lastWatched = progress?.updatedAt;
      final watchedLongAgo =
          lastWatched == null || lastWatched.isBefore(cutoff);
      if (oldEnough &&
          (progress == null ||
              (progress.position <= Duration.zero && watchedLongAgo) ||
              (!progress.completed && watchedLongAgo))) {
        result.add(item);
      }
    }
    return result;
  }

  List<Media> _duplicateCandidates(List<Media> media) {
    final groups = <String, List<Media>>{};
    for (final item in media) {
      final hash = item.fileHash?.trim().toLowerCase();
      if (hash == null || hash.isEmpty) continue;
      groups.putIfAbsent(hash, () => []).add(item);
    }
    return groups.values
        .where((group) => group.length > 1)
        .expand((group) => group)
        .toList(growable: false);
  }

  Future<List<Media>> _collectionCandidates(
    List<Media> media,
    String query,
  ) async {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) return media;

    final requiresUnwatched = RegExp(
      r'未观看|未看|没看|unwatched(?:\s*:\s*true)?',
    ).hasMatch(normalized);
    final normalizedTerms = normalized
        .replaceAll(RegExp(r'未观看|未看|没看|unwatched(?:\s*:\s*true)?'), ' ')
        .replaceAll(RegExp(r'\b(?:and|or)\b|且|以及|并且|genre\s*:'), ' ')
        .split(RegExp(r'\s+'))
        .map((term) => term.trim())
        .where((term) => term.isNotEmpty)
        .toList(growable: false);

    final matches = <Media>[];
    for (final item in media) {
      final haystack = [
        item.title,
        item.overview ?? '',
        item.genres.join(' '),
        item.path,
      ].join(' ').toLowerCase();
      if (!normalizedTerms.every(haystack.contains)) continue;

      if (requiresUnwatched) {
        final progress = await progressRepository.getByMediaId(item.id);
        if (progress != null && progress.position > Duration.zero) continue;
      }
      matches.add(item);
    }
    return matches;
  }

  Future<List<Media>> _subtitleCandidates(
    List<Media> media,
    String query,
  ) async {
    final candidates = <Media>[];
    for (final item in media) {
      if (!_matchesMediaQuery(item, query)) continue;
      final path = _mediaPath(item);
      if (path == null || !_isSupportedVideo(path)) continue;
      if (!await File(path).exists()) continue;
      try {
        final sidecars = await ExternalSubtitleFinder.findFor(path);
        final profile = await mediaProbeService?.profiles.getLatestByMediaId(
          item.id,
        );
        final readiness = const SubtitleReadinessService().assess(
          profile,
          sidecars: sidecars,
          targetLanguage: subtitleTargetLanguage,
        );
        if (readiness.isSearchReady) continue;
        candidates.add(item);
      } catch (_) {
        // An unreadable directory is not a safe write target.
      }
    }
    return candidates;
  }

  Future<List<Media>> _metadataRematchCandidates(
    List<Media> media,
    String query,
    List<Map<String, dynamic>> matches,
  ) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty) {
      throw StateError('修正元数据前，请明确提供影片或剧集名称');
    }
    final finder = metadataCandidateFinder;
    if (finder == null) {
      throw StateError('TMDB 元数据候选服务不可用');
    }

    final candidates = <Media>[];
    for (final item in media) {
      if (!_matchesMetadataQuery(item, normalizedQuery)) continue;
      final candidate = await finder(item, normalizedQuery);
      if (candidate == null) continue;
      candidates.add(item);
      matches.add({
        'mediaId': item.id,
        'sourceTitle': item.title,
        'sourceYear': item.year,
        'tmdbId': candidate.tmdbId,
        'type': candidate.type.value,
        'title': candidate.title,
        'year': candidate.year,
        'confidence': candidate.confidence,
      });
      if (candidates.length >= metadataRematchBatchLimit) break;
    }
    return candidates;
  }

  bool _matchesMetadataQuery(Media item, String query) {
    final terms = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList(growable: false);
    final haystack = [
      item.title,
      item.year,
      item.path,
      item.fullPath ?? '',
    ].join(' ').toLowerCase();
    return terms.every(haystack.contains);
  }

  Future<List<Media>> _intelligenceRepairCandidates(
    List<Media> media,
    String query,
  ) async {
    final indexer = intelligenceIndexer;
    if (indexer == null) {
      throw StateError('Media Intelligence 索引器不可用');
    }
    final candidates = <Media>[];
    for (final item in media) {
      if (!_matchesMediaQuery(item, query)) continue;
      final assessment = await indexer.assessMedia(item);
      if (!assessment.needsRepair) continue;
      candidates.add(item);
      if (candidates.length >= intelligenceRepairBatchLimit) break;
    }
    return candidates;
  }

  bool _matchesMediaQuery(Media item, String query) {
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) return true;
    final terms = normalized
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList(growable: false);
    final haystack = [
      item.title,
      item.year,
      item.type.name,
      item.path,
      item.fullPath ?? '',
      ...item.genres,
    ].join(' ').toLowerCase();
    return terms.every(haystack.contains);
  }

  bool _isSupportedVideo(String path) {
    final extension = p.extension(path).toLowerCase();
    return const {
      '.mp4',
      '.mkv',
      '.mov',
      '.m4v',
      '.avi',
      '.webm',
      '.ts',
      '.m2ts',
    }.contains(extension);
  }

  bool _isLowQuality(Media item) {
    final value = '${item.title} ${item.path} ${item.fullPath ?? ''}';
    return RegExp(
          r'(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])',
          caseSensitive: false,
        ).hasMatch(value) ||
        value.toLowerCase().contains('sd');
  }

  String? _mediaPath(Media item) {
    final raw = (item.fullPath?.trim().isNotEmpty == true)
        ? item.fullPath!.trim()
        : item.path.trim();
    if (raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri?.scheme == 'file') return uri!.toFilePath();
    if (uri?.hasScheme == true) return null;
    return raw;
  }

  String _previewDetail(MediaAgentOperation operation, Media item) =>
      switch (operation) {
        MediaAgentOperation.batchSubtitles => '本地文件 · 缺少已确认的目标语言文本字幕 · 执行前复核',
        MediaAgentOperation.findDuplicates => '文件指纹：${item.fileHash ?? '未记录'}',
        MediaAgentOperation.inspectLowQuality => '文件名/路径包含低分辨率标记',
        MediaAgentOperation.smartCollection => [
          item.year,
          ...item.genres,
        ].where((value) => value.isNotEmpty).join(' · '),
        MediaAgentOperation.rematchMetadata => '等待明确的 TMDB 候选',
        MediaAgentOperation.rebuildIntelligenceIndex => '当前文件的 AI 索引缺失或不完整',
        MediaAgentOperation.listUnwatched => '没有发现观看进度',
        MediaAgentOperation.customFilter => [
          item.year,
          if (item.rating != null) '⭐ ${item.rating}',
          ...item.genres,
        ].where((value) => value.isNotEmpty).join(' · '),
        MediaAgentOperation.libraryReport =>
          '媒体类型: ${item.type.name} · 年份: ${item.year}',
        MediaAgentOperation.namingDryRun => '命名 dry-run · 确认前可排除',
      };

  String _metadataPreviewDetail(Media media, Map<String, dynamic>? match) {
    if (match == null) return '没有可安全确认的 TMDB 候选';
    final candidateTitle = match['title']?.toString() ?? '';
    final candidateYear = match['year']?.toString() ?? '';
    final tmdbId = match['tmdbId']?.toString() ?? '';
    final confidence = match['confidence']?.toString() ?? '';
    final before = [
      media.title,
      if (media.year.isNotEmpty) '(${media.year})',
    ].join(' ');
    final after = [
      candidateTitle,
      if (candidateYear.isNotEmpty) '($candidateYear)',
    ].join(' ');
    return '$before → $after · TMDB #$tmdbId'
        '${confidence.isEmpty ? '' : ' · $confidence'}';
  }

  bool _matchesTmdb(Media media, int tmdbId, MediaType type) =>
      media.tmdbId?.toString() == tmdbId.toString() && media.type == type;

  Future<bool> _verifyMetadataMatch({
    required String mediaId,
    required int tmdbId,
    required MediaType type,
    required String candidateTitle,
  }) async {
    final direct = await mediaRepository.getById(mediaId);
    if (direct != null && _matchesTmdb(direct, tmdbId, type)) return true;

    // TV rematching may consolidate legacy season rows. In that case the
    // original row can disappear, so verify the resulting canonical show.
    final normalizedCandidate = _normalizedTitle(candidateTitle);
    final all = await mediaRepository.browse(deduplicateShows: false);
    return all.any(
      (item) =>
          _matchesTmdb(item, tmdbId, type) &&
          (normalizedCandidate.isEmpty ||
              _normalizedTitle(item.title) == normalizedCandidate),
    );
  }

  String _normalizedTitle(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[\s\-_.:：·/\\()（）\[\]【】]'), '');

  String _planTitle(MediaAgentRun run, String mediaId) {
    for (final item in run.preview) {
      if (item.mediaId == mediaId && item.title.trim().isNotEmpty) {
        return item.title;
      }
    }
    return '已失效媒体';
  }

  String _description(
    MediaAgentOperation operation,
    int count,
    String query,
    String collectionName,
  ) {
    return switch (operation) {
      MediaAgentOperation.batchSubtitles =>
        '将为 $count 个缺少 $subtitleTargetLanguage 可搜索文本字幕的本地视频'
            '生成字幕缓存，不改写原视频文件。',
      MediaAgentOperation.findDuplicates => '发现 $count 个可能重复的媒体条目，只生成报告，不删除文件。',
      MediaAgentOperation.inspectLowQuality =>
        '发现 $count 个疑似低画质媒体，只生成报告，不移动文件。',
      MediaAgentOperation.smartCollection =>
        '将创建“$collectionName”，包含 $count 个媒体条目，规则：${query.trim().isEmpty ? '当前筛选结果' : query.trim()}。',
      MediaAgentOperation.rematchMetadata =>
        '将把 $count 个明确选中的本地条目匹配到预览中的 TMDB 候选；'
            '每批最多 $metadataRematchBatchLimit 项，模糊候选不会进入计划。',
      MediaAgentOperation.rebuildIntelligenceIndex =>
        '将重新建立并验证 $count 个本地媒体的 AI 索引；每批最多 '
            '$intelligenceRepairBatchLimit 项，不修改核心媒体库。',
      MediaAgentOperation.listUnwatched => '发现 $count 个没有观看记录的媒体，只生成清单。',
      MediaAgentOperation.customFilter =>
        '符合筛选条件的媒体共有 $count 项，查询规则：${query.trim().isEmpty ? '默认全库' : query.trim()}。',
      MediaAgentOperation.libraryReport => '媒体库全盘扫描完成，共统计 $count 项媒体数据。',
      MediaAgentOperation.namingDryRun =>
        '将审核 $count 条命名建议（Title (Year) / Show - SxxEyy）。'
            '确认前可逐条排除；确认与执行都会按路径/大小/修改时间复核指纹。'
            '当前为 dry-run：不会改名、移动文件或重写旁车。',
    };
  }

  List<Media> _namingCandidates(
    List<Media> media,
    String query,
    List<Map<String, dynamic>> proposalsOut,
  ) {
    final scoped = query.trim().isEmpty
        ? media
        : media
              .where(
                (item) => item.title.toLowerCase().contains(
                  query.trim().toLowerCase(),
                ),
              )
              .toList(growable: false);
    final naming = const MediaNamingService();
    final proposals = naming.scan(scoped, limit: 50);
    final byId = {for (final item in scoped) item.id: item};
    final candidates = <Media>[];
    for (final proposal in proposals) {
      final mediaItem = byId[proposal.mediaId];
      if (mediaItem == null) continue;
      // Plans only carry actionable renames; blocked rows stay inspect-only.
      if (!proposal.needsRename) continue;
      candidates.add(mediaItem);
      proposalsOut.add({
        ...proposal.toJson(),
        'mediaId': proposal.mediaId,
        'fingerprint': naming.fingerprint(mediaItem, proposal),
      });
    }
    return candidates;
  }

  String _namingPreviewDetail(Map<String, dynamic>? proposal) {
    if (proposal == null) return '命名建议';
    final current = proposal['currentName']?.toString() ?? '';
    final proposed = proposal['proposedName']?.toString() ?? '';
    final rule = proposal['ruleId']?.toString() ?? '';
    final collision = proposal['collisionRisk'] == true ? '冲突风险' : null;
    return [
      if (current.isNotEmpty) current,
      if (proposed.isNotEmpty) '→ $proposed',
      if (rule.isNotEmpty) rule,
      ?collision,
    ].join(' · ');
  }

  Future<MediaAgentPlan> _reobserveNamingPlan(MediaAgentRun run) async {
    final naming = const MediaNamingService();
    final proposals = _mapList(run.plan.parameters['namingProposals']);
    final excluded = _stringList(run.plan.parameters['excludedMediaIds']).toSet();
    final kept = <Map<String, dynamic>>[];
    final stale = <Map<String, dynamic>>[];
    final preview = <AgentPreviewItem>[];

    for (final snapshot in proposals) {
      final mediaId = snapshot['mediaId']?.toString() ?? '';
      if (mediaId.isEmpty || excluded.contains(mediaId)) continue;
      final media = await mediaRepository.getById(mediaId);
      if (media == null) {
        stale.add({
          'mediaId': mediaId,
          'title': snapshot['title']?.toString() ?? mediaId,
          'reason': '媒体记录已不存在',
        });
        continue;
      }
      final live = naming.propose(media);
      if (!live.needsRename) {
        stale.add({
          'mediaId': mediaId,
          'title': media.title,
          'reason': '当前文件名已符合建议或身份不足',
        });
        continue;
      }
      final expected = snapshot['fingerprint']?.toString() ?? '';
      final actual = naming.fingerprint(media, live);
      if (expected.isNotEmpty && expected != actual) {
        stale.add({
          'mediaId': mediaId,
          'title': media.title,
          'reason': '路径、大小或修改时间已变化，需重新观察',
          'currentName': live.currentName,
          'proposedName': live.proposedName,
        });
        continue;
      }
      final refreshed = {
        ...live.toJson(),
        'mediaId': mediaId,
        'fingerprint': actual,
      };
      kept.add(refreshed);
      preview.add(
        AgentPreviewItem(
          title: media.title,
          detail: _namingPreviewDetail(refreshed),
          mediaId: mediaId,
        ),
      );
    }

    final parameters = Map<String, dynamic>.from(run.plan.parameters)
      ..['mediaIds'] = kept
          .map((item) => item['mediaId']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList(growable: false)
      ..['namingProposals'] = kept
      ..['staleOnConfirm'] = stale
      ..['snapshotCount'] = kept.length
      ..['writeEnabled'] = false
      ..['lastReobservedAt'] = DateTime.now().toIso8601String();

    return MediaAgentPlan(
      id: run.plan.id,
      operation: run.plan.operation,
      title: run.plan.title,
      description: _description(
        MediaAgentOperation.namingDryRun,
        kept.length,
        run.plan.parameters['query']?.toString() ?? '',
        '',
      ),
      preview: preview,
      parameters: parameters,
      createdAt: run.plan.createdAt,
    );
  }

  Future<Map<String, dynamic>> _executeNamingDryRun(
    MediaAgentRun run, {
    required List<String> ids,
    required String verifiedAt,
  }) async {
    final naming = const MediaNamingService();
    final proposals = _mapList(run.plan.parameters['namingProposals']);
    final byId = {
      for (final item in proposals)
        if ((item['mediaId']?.toString() ?? '').isNotEmpty)
          item['mediaId']!.toString(): item,
    };
    final journal = <Map<String, dynamic>>[];
    var wouldRename = 0;
    var stale = 0;
    var missing = 0;
    var blocked = 0;

    for (final id in ids) {
      final snapshot = byId[id];
      final media = await mediaRepository.getById(id);
      if (media == null) {
        missing++;
        journal.add({
          'mediaId': id,
          'title': _planTitle(run, id),
          'status': 'missing',
          'action': 'skip',
          'reason': '媒体记录已不存在',
        });
        continue;
      }
      final live = naming.propose(media);
      final expected = snapshot?['fingerprint']?.toString() ?? '';
      final actual = naming.fingerprint(media, live);
      if (expected.isNotEmpty && expected != actual) {
        stale++;
        journal.add({
          'mediaId': id,
          'title': media.title,
          'status': 'stale',
          'action': 'skip',
          'reason': '指纹变化（路径/大小/修改时间）',
          'currentName': live.currentName,
          'proposedName': live.proposedName,
          'fingerprint': actual,
          'sidecars': live.sidecars,
        });
        continue;
      }
      if (live.blocked || !live.needsRename) {
        blocked++;
        journal.add({
          'mediaId': id,
          'title': media.title,
          'status': live.blocked ? 'blocked' : 'alreadyOk',
          'action': 'skip',
          'reason': live.evidence,
          'currentName': live.currentName,
          'proposedName': live.proposedName,
          'fingerprint': actual,
          'sidecars': live.sidecars,
        });
        continue;
      }
      wouldRename++;
      journal.add({
        'mediaId': id,
        'title': media.title,
        'status': 'wouldRename',
        'action': 'stage',
        'reason': 'dry-run 通过；写入仍禁用',
        'currentName': live.currentName,
        'proposedName': live.proposedName,
        'ruleId': live.ruleId,
        'confidence': live.confidence,
        'fingerprint': actual,
        'sidecars': live.sidecars,
        'collisionRisk': live.collisionRisk,
      });
    }

    final excluded = _stringList(run.plan.parameters['excludedMediaIds']);
    final outcome = wouldRename == 0 && (stale > 0 || missing > 0)
        ? 'failed'
        : (stale > 0 || missing > 0 || blocked > 0)
        ? 'partial'
        : 'succeeded';

    return {
      'outcome': outcome,
      'summary':
          '命名 dry-run 完成：将改名 $wouldRename 项，指纹失效 $stale 项，'
          '已排除 ${excluded.length} 项，缺失 $missing 项，拦截 $blocked 项。'
          '未执行任何文件改名或移动。',
      'writeEnabled': false,
      'readOnly': true,
      'planned': ids.length,
      'wouldRename': wouldRename,
      'stale': stale,
      'missing': missing,
      'blocked': blocked,
      'excludedCount': excluded.length,
      'excludedMediaIds': excluded,
      'journal': journal,
      'verified': true,
      'verifiedAt': verifiedAt,
    };
  }

  List<String> _stringList(Object? value) => value is List
      ? value
            .map((item) => item.toString())
            .where((item) => item.isNotEmpty)
            .toList(growable: false)
      : const [];

  List<Map<String, dynamic>> _mapList(Object? value) => value is List
      ? value
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList(growable: false)
      : const [];

  int? _intValue(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }
}
