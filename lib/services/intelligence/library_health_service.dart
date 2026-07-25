import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../../data/intelligence/media_technical_profile_repository.dart';
import '../../data/models/media.dart';
import '../../data/repositories/media_repository.dart';
import '../playback/external_subtitle_finder.dart';
import 'library_intelligence_indexer.dart';

enum LibraryHealthEvidence {
  confirmed,
  candidate,
  unavailable;

  String get label => switch (this) {
    LibraryHealthEvidence.confirmed => '确定问题',
    LibraryHealthEvidence.candidate => '待确认候选',
    LibraryHealthEvidence.unavailable => '暂时无法检查',
  };
}

enum LibraryHealthCategory {
  duplicates,
  metadata,
  subtitles,
  quality,
  access;

  String get label => switch (this) {
    LibraryHealthCategory.duplicates => '重复媒体',
    LibraryHealthCategory.metadata => '元数据',
    LibraryHealthCategory.subtitles => '字幕',
    LibraryHealthCategory.quality => '画质',
    LibraryHealthCategory.access => '来源可达性',
  };
}

enum DuplicateDiagnosis {
  exactCopy,
  sameSourceAlias,
  scrapeMismatch,
  relatedExtra,
  differentQuality,
  alternateEdition,
  probableCopy,
  needsVerification;

  String get label => switch (this) {
    DuplicateDiagnosis.exactCopy => '相同文件副本',
    DuplicateDiagnosis.sameSourceAlias => '同一资源的双入口',
    DuplicateDiagnosis.scrapeMismatch => '刮削身份错配',
    DuplicateDiagnosis.relatedExtra => '花絮或短片误归正片',
    DuplicateDiagnosis.differentQuality => '同版本不同画质',
    DuplicateDiagnosis.alternateEdition => '不同剪辑版本',
    DuplicateDiagnosis.probableCopy => '很可能是重复副本',
    DuplicateDiagnosis.needsVerification => '需要补充证据',
  };

  String get recommendation => switch (this) {
    DuplicateDiagnosis.exactCopy => '比较位置和质量后再决定保留项，删除前必须确认',
    DuplicateDiagnosis.sameSourceAlias => '优先移除一个媒体库入口，不要删除实际文件',
    DuplicateDiagnosis.scrapeMismatch => '先重新匹配元数据，禁止进入删除计划',
    DuplicateDiagnosis.relatedExtra => '将花絮或短片拆分为独立条目，不要按重复文件删除',
    DuplicateDiagnosis.differentQuality => '比较分辨率、编码、音轨和占用空间后选择保留版本',
    DuplicateDiagnosis.alternateEdition => '保留为不同版本，或由用户明确标注后再整理',
    DuplicateDiagnosis.probableCopy => '核对来源、大小和指纹后再生成去重计划',
    DuplicateDiagnosis.needsVerification => '恢复来源连接或补齐技术画像后再判断',
  };
}

class LibraryHealthFinding {
  const LibraryHealthFinding({
    required this.mediaId,
    required this.title,
    required this.category,
    required this.evidence,
    required this.detail,
    this.groupId,
    this.relatedCount = 1,
    this.duplicateDiagnosis,
  });

  final String mediaId;
  final String title;
  final LibraryHealthCategory category;
  final LibraryHealthEvidence evidence;
  final String detail;
  final String? groupId;
  final int relatedCount;
  final DuplicateDiagnosis? duplicateDiagnosis;

  Map<String, dynamic> toJson() => {
    'id': mediaId,
    'title': title,
    'category': category.name,
    'categoryLabel': category.label,
    'evidence': evidence.name,
    'evidenceLabel': evidence.label,
    'detail': detail,
    if (groupId != null) 'groupId': groupId,
    'relatedCount': relatedCount,
    if (duplicateDiagnosis != null) ...{
      'duplicateDiagnosis': duplicateDiagnosis!.name,
      'duplicateDiagnosisLabel': duplicateDiagnosis!.label,
      'recommendation': duplicateDiagnosis!.recommendation,
    },
  };
}

class LibraryHealthReport {
  const LibraryHealthReport({
    required this.totalChecked,
    required this.findings,
    required this.featuredFindings,
    required this.matchedMetadataCount,
    required this.unmatchedLikelyMediaCount,
    required this.unclassifiedMediaCount,
    required this.indexStatus,
    required this.indexCheckAvailable,
  });

  final int totalChecked;
  final List<LibraryHealthFinding> findings;
  final List<LibraryHealthFinding> featuredFindings;
  final int matchedMetadataCount;
  final int unmatchedLikelyMediaCount;
  final int unclassifiedMediaCount;
  final Map<String, dynamic> indexStatus;
  final bool indexCheckAvailable;

  int get confirmedIssueCount => findings
      .where((item) => item.evidence == LibraryHealthEvidence.confirmed)
      .length;

  int get candidateCount => findings
      .where((item) => item.evidence == LibraryHealthEvidence.candidate)
      .length;

  int get unavailableCheckCount =>
      findings
          .where((item) => item.evidence == LibraryHealthEvidence.unavailable)
          .length +
      (indexCheckAvailable ? 0 : 1);

  int get affectedMediaCount => findings
      .where((item) => item.evidence != LibraryHealthEvidence.unavailable)
      .map((item) => item.mediaId)
      .toSet()
      .length;

  Map<String, int> get categoryCounts => {
    for (final category in LibraryHealthCategory.values)
      category.name: findings.where((item) => item.category == category).length,
  };

  Map<String, dynamic> toPayload() => {
    'totalChecked': totalChecked,
    'totalFindingCount': findings.length,
    'affectedMediaCount': affectedMediaCount,
    'confirmedIssueCount': confirmedIssueCount,
    'candidateCount': candidateCount,
    'unavailableCheckCount': unavailableCheckCount,
    'matchedMetadataCount': matchedMetadataCount,
    'unmatchedLikelyMediaCount': unmatchedLikelyMediaCount,
    'unclassifiedMediaCount': unclassifiedMediaCount,
    'categoryCounts': categoryCounts,
    'indexCheckAvailable': indexCheckAvailable,
    'indexStatus': indexStatus,
    'findings': featuredFindings.map((item) => item.toJson()).toList(),
    'returnedFindingCount': featuredFindings.length,
    'readOnly': true,
  };
}

/// Performs one read-only pass over the core media library.
///
/// The report deliberately distinguishes direct evidence from heuristics.
/// It never claims that a sidecar-free file has no embedded subtitle, or that
/// a filename containing "720p" proves the actual stream resolution.
class LibraryHealthService {
  LibraryHealthService({
    required this.mediaRepository,
    this.intelligenceIndexer,
    this.technicalProfiles,
  });

  final MediaRepository mediaRepository;
  final LibraryIntelligenceIndexer? intelligenceIndexer;
  final MediaTechnicalProfileRepository? technicalProfiles;

  Future<List<LibraryHealthFinding>> inspectDuplicates() async {
    final media = await mediaRepository.browse(deduplicateShows: false);
    final profiles =
        await technicalProfiles?.latestByMediaId() ??
        const <String, MediaTechnicalProfile>{};
    final findings = <LibraryHealthFinding>[];
    _inspectDuplicates(media, findings, profiles);
    return List.unmodifiable(findings);
  }

  Future<LibraryHealthReport> inspect() async {
    final media = await mediaRepository.browse(deduplicateShows: false);
    final findings = <LibraryHealthFinding>[];
    final profiles =
        await technicalProfiles?.latestByMediaId() ??
        const <String, MediaTechnicalProfile>{};

    final metadata = _inspectMetadata(media, findings);
    _inspectDuplicates(media, findings, profiles);
    await _inspectFiles(media, findings, profiles);

    var indexAvailable = false;
    var indexStatus = <String, dynamic>{};
    final indexer = intelligenceIndexer;
    if (indexer != null) {
      try {
        indexStatus = await indexer.statusCounts();
        indexAvailable = true;
      } catch (_) {
        indexStatus = {'status': 'unavailable'};
      }
    } else {
      indexStatus = {'status': 'notConfigured'};
    }

    return LibraryHealthReport(
      totalChecked: media.length,
      findings: List.unmodifiable(findings),
      featuredFindings: List.unmodifiable(_balancedSample(findings, limit: 60)),
      matchedMetadataCount: metadata.matched,
      unmatchedLikelyMediaCount: metadata.unmatchedLikelyMedia,
      unclassifiedMediaCount: metadata.unclassified,
      indexStatus: Map.unmodifiable(indexStatus),
      indexCheckAvailable: indexAvailable,
    );
  }

  _MetadataSummary _inspectMetadata(
    List<Media> media,
    List<LibraryHealthFinding> findings,
  ) {
    var matched = 0;
    var unmatchedLikelyMedia = 0;
    var unclassified = 0;

    for (final item in media) {
      final hasIdentity =
          item.tmdbId != null ||
          (item.posterPath?.trim().isNotEmpty ?? false) ||
          (item.rating?.trim().isNotEmpty ?? false) ||
          (item.overview?.trim().isNotEmpty ?? false) ||
          item.genres.isNotEmpty;
      if (!hasIdentity) {
        final year = int.tryParse(item.year.trim());
        if (year != null && year >= 1888 && year <= 2100) {
          unmatchedLikelyMedia++;
          findings.add(
            LibraryHealthFinding(
              mediaId: item.id,
              title: item.title,
              category: LibraryHealthCategory.metadata,
              evidence: LibraryHealthEvidence.candidate,
              detail: '有可识别年份，但尚未建立 TMDB/媒体身份；需要确认是否为影视内容',
            ),
          );
        } else {
          unclassified++;
        }
        continue;
      }

      matched++;
      final missing = <String>[
        if (item.posterPath == null || item.posterPath!.trim().isEmpty) '海报',
        if (item.rating == null || item.rating!.trim().isEmpty) '评分',
        if (item.overview == null || item.overview!.trim().isEmpty) '简介',
      ];
      if (missing.isEmpty) continue;
      findings.add(
        LibraryHealthFinding(
          mediaId: item.id,
          title: item.title,
          category: LibraryHealthCategory.metadata,
          evidence: LibraryHealthEvidence.confirmed,
          detail: '当前媒体库缺少${missing.join('、')}',
        ),
      );
    }
    return _MetadataSummary(
      matched: matched,
      unmatchedLikelyMedia: unmatchedLikelyMedia,
      unclassified: unclassified,
    );
  }

  void _inspectDuplicates(
    List<Media> media,
    List<LibraryHealthFinding> findings,
    Map<String, MediaTechnicalProfile> profiles,
  ) {
    final exactGroups = <String, List<Media>>{};
    for (final item in media) {
      final hash = item.fileHash?.trim().toLowerCase() ?? '';
      if (hash.isEmpty) continue;
      exactGroups.putIfAbsent(hash, () => []).add(item);
    }

    final exactIds = <String>{};
    for (final entry in exactGroups.entries.where(
      (entry) => entry.value.length > 1,
    )) {
      final group = entry.value;
      for (final item in group) {
        exactIds.add(item.id);
        findings.add(
          LibraryHealthFinding(
            mediaId: item.id,
            title: item.title,
            category: LibraryHealthCategory.duplicates,
            evidence: LibraryHealthEvidence.confirmed,
            detail: '与组内 ${group.length - 1} 项使用相同文件指纹',
            groupId: 'hash:${entry.key}',
            relatedCount: group.length,
            duplicateDiagnosis: DuplicateDiagnosis.exactCopy,
          ),
        );
      }
    }

    final identityGroups = <String, List<Media>>{};
    for (final item in media) {
      if (exactIds.contains(item.id)) continue;
      final identity = _probableIdentity(item);
      if (identity == null) continue;
      identityGroups.putIfAbsent(identity, () => []).add(item);
    }
    final identityIds = <String>{};
    for (final entry in identityGroups.entries.where(
      (entry) => entry.value.length > 1,
    )) {
      final group = entry.value;
      final assessment = _assessIdentityDuplicate(group, profiles);
      for (final item in group) {
        identityIds.add(item.id);
        findings.add(
          LibraryHealthFinding(
            mediaId: item.id,
            title: item.title,
            category: LibraryHealthCategory.duplicates,
            evidence: assessment.diagnosis == DuplicateDiagnosis.sameSourceAlias
                ? LibraryHealthEvidence.confirmed
                : LibraryHealthEvidence.candidate,
            detail: assessment.detail,
            groupId: 'identity:${entry.key}',
            relatedCount: group.length,
            duplicateDiagnosis: assessment.diagnosis,
          ),
        );
      }
    }

    final episodeGroups = <String, List<Media>>{};
    for (final item in media) {
      if (exactIds.contains(item.id) || identityIds.contains(item.id)) continue;
      final identity = _episodeIdentity(item);
      if (identity == null) continue;
      episodeGroups.putIfAbsent(identity.key, () => []).add(item);
    }
    for (final entry in episodeGroups.entries.where(
      (entry) => entry.value.length > 1,
    )) {
      final label = _episodeIdentity(entry.value.first)?.label ?? '同一集';
      for (final item in entry.value) {
        findings.add(
          LibraryHealthFinding(
            mediaId: item.id,
            title: item.title,
            category: LibraryHealthCategory.duplicates,
            evidence: LibraryHealthEvidence.candidate,
            detail: '解析到相同剧集标识 $label；需要确认是否为重复文件或不同版本',
            groupId: 'episode:${entry.key}',
            relatedCount: entry.value.length,
            duplicateDiagnosis: DuplicateDiagnosis.needsVerification,
          ),
        );
      }
    }
  }

  _DuplicateAssessment _assessIdentityDuplicate(
    List<Media> group,
    Map<String, MediaTechnicalProfile> profiles,
  ) {
    if (_isSameSourceAlias(group)) {
      return const _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.sameSourceAlias,
        detail: '同一来源路径同时通过网络地址和本地挂载点进入媒体库；这是双入口，不是两份文件',
      );
    }

    final extraCount = group.where(_looksLikeRelatedExtra).length;
    if (extraCount > 0 && extraCount < group.length) {
      return _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.relatedExtra,
        detail:
            '同一目录中有 $extraCount 项带花絮、短片或特别内容标记；'
            '它们可能继承了正片的 TMDB 身份',
      );
    }

    if (_hasConflictingPartMarkers(group) ||
        group.any(_looksLikeNumberedEpisode)) {
      return const _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.scrapeMismatch,
        detail: '来源名称包含互相冲突的分部编号或纯集数文件；更像刮削身份错配，不应进入删除流程',
      );
    }

    final available = group
        .map((item) => profiles[item.id])
        .whereType<MediaTechnicalProfile>()
        .where((profile) => profile.succeeded && profile.durationMs != null)
        .toList(growable: false);
    if (available.length != group.length) {
      return const _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.needsVerification,
        detail: 'TMDB 媒体身份相同；缺少完整时长画像，暂不能区分编码版与不同剪辑版',
      );
    }

    final durations =
        available.map((profile) => profile.durationMs!).toList(growable: false)
          ..sort();
    final shortest = durations.first;
    final longest = durations.last;
    final delta = longest - shortest;
    final sameEditionTolerance = math.max(120000, shortest * 0.02).round();
    final alternateEditionThreshold = math.max(300000, shortest * 0.05).round();
    if (delta >= alternateEditionThreshold) {
      return _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.alternateEdition,
        detail:
            'TMDB 身份相同，但片长相差 ${_durationLabel(delta)}；'
            '更像不同剪辑版，不应直接当作完全重复',
      );
    }

    final signatures = available
        .map(
          (profile) => [
            profile.videoCodec ?? '',
            profile.width?.toString() ?? '',
            profile.height?.toString() ?? '',
            profile.bitDepth?.toString() ?? '',
          ].join(':'),
        )
        .toSet();
    if (delta <= sameEditionTolerance && signatures.length > 1) {
      return const _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.differentQuality,
        detail: 'TMDB 身份和片长一致，但编码或分辨率不同；可能是同版本的不同画质',
      );
    }
    if (delta <= sameEditionTolerance) {
      return const _DuplicateAssessment(
        diagnosis: DuplicateDiagnosis.probableCopy,
        detail: 'TMDB 身份、片长和主要技术参数一致；很可能是重复副本',
      );
    }
    return const _DuplicateAssessment(
      diagnosis: DuplicateDiagnosis.needsVerification,
      detail: 'TMDB 身份相同，片长接近但不完全一致；需要人工确认版本',
    );
  }

  bool _isSameSourceAlias(List<Media> group) {
    final identities = group
        .map(_normalizedSourceIdentity)
        .where((value) => value.isNotEmpty)
        .toSet();
    return identities.length == 1 && group.length > 1;
  }

  String _normalizedSourceIdentity(Media item) {
    var raw = (item.fullPath?.trim().isNotEmpty == true)
        ? item.fullPath!.trim()
        : item.path.trim();
    if (raw.isEmpty) return '';
    final uri = Uri.tryParse(raw);
    if (uri?.scheme == 'file') {
      raw = uri!.toFilePath();
    } else if (uri?.scheme == 'smb' || uri?.scheme == 'webdav') {
      raw = uri!.path;
    }
    try {
      raw = Uri.decodeFull(raw);
    } catch (_) {
      // Keep malformed-but-stored source text comparable instead of failing
      // the entire read-only library diagnosis.
    }
    raw = raw
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^/Volumes/', caseSensitive: false), '')
        .replaceFirst(RegExp(r'^/+'), '')
        .replaceAll(RegExp(r'/+'), '/')
        .replaceFirst(RegExp(r'/+$'), '');
    return raw.toLowerCase();
  }

  bool _looksLikeRelatedExtra(Media item) {
    final name = p.basenameWithoutExtension(_sourcePath(item)).toLowerCase();
    return RegExp(
      r'(^|[ ._\-])(sp|extra|extras|bonus|sample|featurette|trailer|'
      r'behind[ ._\-]*the[ ._\-]*scenes|花絮|特典|彩蛋)([ ._\-]|$)',
      caseSensitive: false,
    ).hasMatch(name);
  }

  bool _looksLikeNumberedEpisode(Media item) {
    final stem = p.basenameWithoutExtension(_sourcePath(item)).trim();
    return RegExp(r'^\d{1,3}$').hasMatch(stem);
  }

  bool _hasConflictingPartMarkers(List<Media> group) {
    final parts = <int>{};
    for (final item in group) {
      final value = _sourcePath(item).toLowerCase();
      final match = RegExp(
        r'(?:part|pt|chapter)[ ._\-]*(\d{1,2})',
        caseSensitive: false,
      ).firstMatch(value);
      final part = int.tryParse(match?.group(1) ?? '');
      if (part != null) parts.add(part);
    }
    return parts.length > 1;
  }

  String _sourcePath(Media item) => item.fullPath?.trim().isNotEmpty == true
      ? item.fullPath!.trim()
      : item.path.trim();

  ({String key, String label})? _episodeIdentity(Media item) {
    final value = '${item.title} ${item.path} ${item.fullPath ?? ''}';
    final standard = RegExp(
      r'(?:^|[^a-z0-9])s(\d{1,2})[\s._-]*e(\d{1,3})(?:[^a-z0-9]|$)',
      caseSensitive: false,
    ).firstMatch(value);
    final chinese = RegExp(
      r'第?\s*(\d{1,2})\s*季.*?第?\s*(\d{1,3})\s*集',
    ).firstMatch(value);
    final match = standard ?? chinese;
    if (match == null) return null;
    final season = int.tryParse(match.group(1) ?? '');
    final episode = int.tryParse(match.group(2) ?? '');
    if (season == null || episode == null) return null;
    final parent = p.basename(p.dirname(_localPath(item) ?? item.path));
    final show = parent
        .toLowerCase()
        .replaceAll(RegExp(r'season\s*\d+|第?\s*\d+\s*季'), '')
        .replaceAll(RegExp(r'[^a-z0-9\u3400-\u9fff]+'), '');
    if (show.isEmpty) return null;
    final label =
        'S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}';
    return (key: '$show:$season:$episode', label: label);
  }

  String _durationLabel(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    if (duration.inHours > 0) {
      return '${duration.inHours}小时${duration.inMinutes.remainder(60)}分钟';
    }
    if (duration.inMinutes > 0) {
      return '${duration.inMinutes}分${duration.inSeconds.remainder(60)}秒';
    }
    return '${duration.inSeconds}秒';
  }

  Future<void> _inspectFiles(
    List<Media> media,
    List<LibraryHealthFinding> findings,
    Map<String, MediaTechnicalProfile> profiles,
  ) async {
    final byDirectory = <String, List<_LocalMediaFile>>{};

    for (final item in media) {
      final profile = profiles[item.id];
      if (profile?.succeeded == true && profile!.isLowResolution) {
        findings.add(
          LibraryHealthFinding(
            mediaId: item.id,
            title: item.title,
            category: LibraryHealthCategory.quality,
            evidence: LibraryHealthEvidence.confirmed,
            detail: 'ffprobe 确认视频流为 ${profile.resolutionLabel}',
          ),
        );
      } else if (profile?.succeeded != true) {
        final searchableName = '${item.title} ${item.path}'.toLowerCase();
        if (RegExp(
          r'(^|[ ._\-])(144|240|360|480|576|720)p($|[ ._\-])|'
          r'(^|[ ._\-])sd($|[ ._\-])',
        ).hasMatch(searchableName)) {
          findings.add(
            LibraryHealthFinding(
              mediaId: item.id,
              title: item.title,
              category: LibraryHealthCategory.quality,
              evidence: LibraryHealthEvidence.candidate,
              detail: '名称标记为较低分辨率；需要 ffprobe 验证实际视频流',
            ),
          );
        }
      }

      final localPath = _localPath(item);
      if (localPath == null) {
        findings.add(
          LibraryHealthFinding(
            mediaId: item.id,
            title: item.title,
            category: LibraryHealthCategory.access,
            evidence: LibraryHealthEvidence.unavailable,
            detail: '远程来源尚未执行在线可达性与字幕探测',
          ),
        );
        continue;
      }

      final file = File(localPath);
      if (!await file.exists()) {
        findings.add(
          LibraryHealthFinding(
            mediaId: item.id,
            title: item.title,
            category: LibraryHealthCategory.access,
            evidence: LibraryHealthEvidence.unavailable,
            detail: '本地文件当前不可访问',
          ),
        );
        continue;
      }

      byDirectory
          .putIfAbsent(p.dirname(localPath), () => [])
          .add(_LocalMediaFile(media: item, path: localPath));
    }

    for (final entry in byDirectory.entries) {
      final siblings = <String>[];
      try {
        await for (final entity in Directory(
          entry.key,
        ).list(followLinks: false)) {
          if (entity is File) siblings.add(entity.path);
        }
      } catch (_) {
        for (final item in entry.value) {
          findings.add(
            LibraryHealthFinding(
              mediaId: item.media.id,
              title: item.media.title,
              category: LibraryHealthCategory.access,
              evidence: LibraryHealthEvidence.unavailable,
              detail: '可以看到视频文件，但暂时无法读取所在目录',
            ),
          );
        }
        continue;
      }

      for (final item in entry.value) {
        final subtitles = ExternalSubtitleFinder.findAmongSiblings(
          item.path,
          siblings,
        );
        if (subtitles.isNotEmpty) continue;
        final profile = profiles[item.media.id];
        if (profile?.succeeded == true && profile!.hasEmbeddedSubtitles) {
          continue;
        }
        findings.add(
          LibraryHealthFinding(
            mediaId: item.media.id,
            title: item.media.title,
            category: LibraryHealthCategory.subtitles,
            evidence: profile?.succeeded == true
                ? LibraryHealthEvidence.confirmed
                : LibraryHealthEvidence.candidate,
            detail: profile?.succeeded == true
                ? 'ffprobe 未发现内嵌字幕，且同目录没有字幕旁车'
                : '未发现同目录字幕旁车；文件仍可能包含内嵌字幕',
          ),
        );
      }
    }
  }

  String? _probableIdentity(Media item) {
    final tmdbId = item.tmdbId?.toString().trim() ?? '';
    if (tmdbId.isNotEmpty) return '${item.type.name}:tmdb:$tmdbId';
    return null;
  }

  List<LibraryHealthFinding> _balancedSample(
    List<LibraryHealthFinding> findings, {
    required int limit,
  }) {
    const categoryOrder = [
      LibraryHealthCategory.duplicates,
      LibraryHealthCategory.metadata,
      LibraryHealthCategory.subtitles,
      LibraryHealthCategory.quality,
      LibraryHealthCategory.access,
    ];
    final buckets = <LibraryHealthCategory, List<LibraryHealthFinding>>{
      for (final category in categoryOrder)
        category: findings.where((item) => item.category == category).toList()
          ..sort((a, b) => a.evidence.index.compareTo(b.evidence.index)),
    };

    final sample = <LibraryHealthFinding>[];
    var index = 0;
    while (sample.length < limit) {
      var added = false;
      for (final category in categoryOrder) {
        final bucket = buckets[category]!;
        if (index >= bucket.length) continue;
        sample.add(bucket[index]);
        added = true;
        if (sample.length == limit) break;
      }
      if (!added) break;
      index++;
    }
    return sample;
  }

  String? _localPath(Media item) {
    final raw = (item.fullPath?.trim().isNotEmpty == true)
        ? item.fullPath!.trim()
        : item.path.trim();
    if (raw.isEmpty) return null;
    final uri = Uri.tryParse(raw);
    if (uri?.scheme == 'file') return uri!.toFilePath();
    if (uri?.hasScheme == true) return null;
    return raw;
  }
}

class _LocalMediaFile {
  const _LocalMediaFile({required this.media, required this.path});

  final Media media;
  final String path;
}

class _MetadataSummary {
  const _MetadataSummary({
    required this.matched,
    required this.unmatchedLikelyMedia,
    required this.unclassified,
  });

  final int matched;
  final int unmatchedLikelyMedia;
  final int unclassified;
}

class _DuplicateAssessment {
  const _DuplicateAssessment({required this.diagnosis, required this.detail});

  final DuplicateDiagnosis diagnosis;
  final String detail;
}
